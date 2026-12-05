"""Transit spline extraction (`rail_routes`, `pendelbahn_routes`, `tricable_3s_routes`,
`gondola_routes`, `chairlift_routes`) from swissTLM3D.

Reads 3D polylines from `TLM_EISENBAHN` (excluding `KUNSTBAUTE == 800` tunnels and
`STANDSEILBAHN == 2` underground/funicular shuttles) and `TLM_UEBRIGE_BAHN` (excluding
`OBJEKTART == 7` underground lifts and `BETRIEBSBAHN == 2` utility cableways) inside
the selected Zermatt tile set, converts coordinates to Godot world-local space via 64-bit
`world.to_local`, and returns the `manifest.json["transit"]` block.
"""

from __future__ import annotations

import math
import re
import zipfile
from collections import defaultdict
from collections.abc import Sequence
from pathlib import Path

from mattini import infrastructure
from mattini.world import World

TILE_M = 1000
TUNNEL_KUNSTBAUTE = 800
TLM_TRUE = 2
PENDELBAHN_OBJEKTART = 0  # Luftseilbahn (large reversible Pendelbahn)
GONDOLA_OBJEKTART = 1  # Gondelbahn (circulating gondola & 3S tricable)
CHAIRLIFT_OBJEKTART = 2  # Sesselbahn (chairlift)
UNDERGROUND_LIFT_OBJEKTART = 7
RAIL_MIN_COMPONENT_M = 400.0
CABLEWAY_MIN_LENGTH_M = 50.0
ENDPOINT_SNAP_SCALE = 2.0  # 0.5 m endpoint snap for railway graph stitching


class TransitError(ValueError):
    """Transit spline extraction failed; the message names the file or reason."""


def _gdb_folder_name(zip_path: Path) -> str:
    with zipfile.ZipFile(zip_path) as zf:
        gdb_names = sorted(
            {
                parts[0]
                for name in zf.namelist()
                for parts in (name.replace("\\", "/").split("/"),)
                if len(parts) > 1 and parts[0].lower().endswith(".gdb")
            }
        )
    if len(gdb_names) != 1:
        raise TransitError(
            f"{zip_path}: expected one .gdb folder inside swisstlm3d zip, found {gdb_names!r}"
        )
    return gdb_names[0]


def _slugify(text: str) -> str:
    slug = re.sub(r"[^a-z0-9]+", "_", text.lower()).strip("_")
    return slug or "route"


def _polyline_length_3d(pts: Sequence[Sequence[float]]) -> float:
    total = 0.0
    for i in range(len(pts) - 1):
        a, b = pts[i], pts[i + 1]
        total += math.sqrt((b[0] - a[0]) ** 2 + (b[1] - a[1]) ** 2 + (b[2] - a[2]) ** 2)
    return total


def _clean_3d_part(raw_part: Sequence[Sequence[float]]) -> list[tuple[float, float, float]]:
    pts: list[tuple[float, float, float]] = []
    for coord in raw_part:
        if len(coord) < 3:
            continue
        e, n, h = float(coord[0]), float(coord[1]), float(coord[2])
        if not (math.isfinite(e) and math.isfinite(n) and math.isfinite(h)):
            continue
        if not pts or math.dist((e, n, h), pts[-1]) >= 0.05:
            pts.append((e, n, h))
    return pts


def _line_parts(geom) -> list:
    if geom is None:
        return []
    if geom.type == "LineString":
        return [geom.coordinates]
    if geom.type == "MultiLineString":
        return list(geom.coordinates)
    return []


def _touches_tiles(pts: Sequence[tuple[float, float, float]], tile_set: set[str]) -> bool:
    for e, n, _ in pts:
        if f"{math.floor(e / TILE_M)}-{math.floor(n / TILE_M)}" in tile_set:
            return True
    return False


def _to_local_points(
    pts_en_h: Sequence[tuple[float, float, float]], world: World
) -> list[list[float]]:
    out: list[list[float]] = []
    for e, n, h in pts_en_h:
        lx, ly, lz = world.to_local(e, n, h)
        out.append([round(float(lx), 3), round(float(ly), 3), round(float(lz), 3)])
    return out


def _snap_node_key(pt: tuple[float, float, float]) -> tuple[int, int]:
    return (round(pt[0] * ENDPOINT_SNAP_SCALE), round(pt[1] * ENDPOINT_SNAP_SCALE))


def _extract_mainline_path_in_component(
    edges: list[tuple[tuple[int, int], tuple[int, int], list[tuple[float, float, float]], float]],
    name: str,
) -> list[tuple[float, float, float]]:
    """Extract the clean main-line path between extreme ends without doubling back on loops."""
    if not edges:
        return []
    import heapq

    adj: dict[tuple[int, int], list[int]] = defaultdict(list)
    node_pos: dict[tuple[int, int], tuple[float, float, float]] = {}
    for idx, (u, v, pts, _) in enumerate(edges):
        adj[u].append(idx)
        adj[v].append(idx)
        node_pos.setdefault(u, pts[0])
        node_pos.setdefault(v, pts[-1])

    # Choose extreme start & end nodes along the corridor axis (H for GGB, N for MGB)
    if name == "Gornergratbahn":
        start = min(node_pos, key=lambda k: (node_pos[k][2], -node_pos[k][1], node_pos[k][0]))
        goal = max(node_pos, key=lambda k: (node_pos[k][2], -node_pos[k][1], node_pos[k][0]))
    else:
        start = min(node_pos, key=lambda k: (node_pos[k][1], node_pos[k][0]))
        goal = max(node_pos, key=lambda k: (node_pos[k][1], node_pos[k][0]))

    if start == goal:
        return list(edges[0][2])

    # Shortest path from start to goal naturally traverses a single track through passing loops
    dist: dict[tuple[int, int], float] = {start: 0.0}
    prev: dict[tuple[int, int], tuple[tuple[int, int], int, bool]] = {}
    heap: list[tuple[float, tuple[int, int]]] = [(0.0, start)]
    while heap:
        d, u = heapq.heappop(heap)
        if u == goal:
            break
        if d > dist.get(u, float("inf")):
            continue
        for e_idx in adj[u]:
            eu, ev, _pts, w = edges[e_idx]
            v = ev if u == eu else eu
            rev = u == ev
            nd = d + w
            if nd < dist.get(v, float("inf")):
                dist[v] = nd
                prev[v] = (u, e_idx, rev)
                heapq.heappush(heap, (nd, v))

    if goal not in prev:
        return list(edges[0][2])

    chain: list[tuple[int, bool]] = []
    cur = goal
    while cur != start:
        pu, e_idx, rev = prev[cur]
        chain.append((e_idx, rev))
        cur = pu
    chain.reverse()

    merged: list[tuple[float, float, float]] = []
    for e_idx, rev in chain:
        pts = edges[e_idx][2]
        ordered = list(reversed(pts)) if rev else pts
        if not merged:
            merged.extend(ordered)
        elif math.dist(merged[-1], ordered[0]) < 1.0:
            merged.extend(ordered[1:])
        else:
            merged.extend(ordered)
    return merged


def _stitch_rail_routes(
    rail_segments: list[tuple[str, bool, list[tuple[float, float, float]]]],
    world: World,
) -> list[dict]:
    """Group railway segments into connected open-air main lines (`Gornergratbahn`, `MGB`)."""
    grouped: dict[tuple[str, bool], list[tuple[tuple[int, int], tuple[int, int], list[tuple[float, float, float]], float]]] = defaultdict(list)
    for name, is_cog, pts in rail_segments:
        length_m = _polyline_length_3d(pts)
        if length_m < 1.0:
            continue
        grouped[(name, is_cog)].append((_snap_node_key(pts[0]), _snap_node_key(pts[-1]), pts, length_m))

    routes: list[dict] = []
    counters: dict[str, int] = defaultdict(int)
    for (name, is_cog) in sorted(grouped):
        edges = grouped[(name, is_cog)]
        adj: dict[tuple[int, int], list[int]] = defaultdict(list)
        for idx, (u, v, _, _) in enumerate(edges):
            adj[u].append(idx)
            adj[v].append(idx)

        visited: set[int] = set()
        components: list[list[tuple[tuple[int, int], tuple[int, int], list[tuple[float, float, float]], float]]] = []
        for idx in range(len(edges)):
            if idx in visited:
                continue
            stack = [idx]
            visited.add(idx)
            comp_ids: list[int] = []
            while stack:
                cur = stack.pop()
                comp_ids.append(cur)
                u, v, _, _ = edges[cur]
                for node in (u, v):
                    for nb in adj[node]:
                        if nb not in visited:
                            visited.add(nb)
                            stack.append(nb)
            components.append([edges[i] for i in sorted(comp_ids)])

        # Extract longest simple path per component and sort deterministically
        extracted: list[list[tuple[float, float, float]]] = []
        for comp in components:
            path_pts = _extract_mainline_path_in_component(comp, name)
            if _polyline_length_3d(path_pts) < RAIL_MIN_COMPONENT_M:
                continue
            # Orient uphill (for Gornergratbahn) or south-to-north (for MGB)
            if name == "Gornergratbahn":
                if path_pts[-1][2] < path_pts[0][2]:
                    path_pts = list(reversed(path_pts))
            else:
                if path_pts[-1][1] < path_pts[0][1]:
                    path_pts = list(reversed(path_pts))
            extracted.append(path_pts)

        extracted.sort(key=lambda p: (-_polyline_length_3d(p), p[0][1], p[0][0]))
        prefix = "ggb" if name == "Gornergratbahn" else "mgb"
        for path_pts in extracted:
            counters[prefix] += 1
            local_pts = _to_local_points(path_pts, world)
            length_m = round(_polyline_length_3d(local_pts), 2)
            routes.append(
                {
                    "id": f"{prefix}_{counters[prefix]:02d}",
                    "is_cog": is_cog,
                    "length_m": length_m,
                    "name": name,
                    "points": local_pts,
                }
            )
    routes.sort(key=lambda r: r["id"])
    return routes


def extract_transit_from_features(
    rail_features: Sequence[dict],
    cableway_features: Sequence[dict],
    world: World,
    selected_tiles: Sequence[str],
) -> dict[str, list[dict]]:
    """Build `manifest["transit"]` from pre-parsed `TLM_EISENBAHN` & `TLM_UEBRIGE_BAHN` dicts.

    Separated from Fiona FileGDB opening so unit tests can exercise all filtering,
    stitching, classification, and local-coordinate transformation deterministically.
    """
    tile_set = set(selected_tiles)
    rail_segments: list[tuple[str, bool, list[tuple[float, float, float]]]] = []

    for feat in rail_features:
        props = feat.get("properties") or {}
        if props.get("KUNSTBAUTE") == TUNNEL_KUNSTBAUTE:
            continue
        if props.get("STANDSEILBAHN") == TLM_TRUE:
            continue
        if props.get("AUSSER_BETRIEB") == TLM_TRUE:
            continue
        is_cog = props.get("ZAHNRADBAHN") == TLM_TRUE
        raw_name = props.get("NAME")
        for raw_part in feat.get("parts") or ():
            pts = _clean_3d_part(raw_part)
            if len(pts) < 2 or not _touches_tiles(pts, tile_set):
                continue
            mean_n = sum(p[1] for p in pts) / len(pts)
            mean_h = sum(p[2] for p in pts) / len(pts)
            if isinstance(raw_name, str) and raw_name.strip():
                route_name = raw_name.strip()
            elif is_cog and mean_n < 1097050.0 and mean_h >= 1595.0:
                route_name = "Gornergratbahn"
            elif not is_cog and mean_n < 1095500.0 and mean_h > 2000.0:
                # Riffelalp tram spur -> exclude or keep as Gornergratbahn branch; skip tiny tram
                continue
            else:
                route_name = "MGB"
            rail_segments.append((route_name, is_cog, pts))

    rail_routes = _stitch_rail_routes(rail_segments, world)

    pendelbahn_raw: list[tuple[str, float, list[list[float]]]] = []
    tricable_3s_raw: list[tuple[str, float, list[list[float]]]] = []
    gondola_raw: list[tuple[str, float, list[list[float]]]] = []
    chairlift_raw: list[tuple[str, float, list[list[float]]]] = []
    for feat in cableway_features:
        props = feat.get("properties") or {}
        obj = props.get("OBJEKTART")
        if obj == UNDERGROUND_LIFT_OBJEKTART:
            continue
        if props.get("BETRIEBSBAHN") == TLM_TRUE:
            continue
        if obj not in (PENDELBAHN_OBJEKTART, GONDOLA_OBJEKTART, CHAIRLIFT_OBJEKTART):
            continue
        if props.get("AUSSER_BETRIEB") == TLM_TRUE:
            continue
        raw_name = props.get("NAME")
        name = raw_name.strip() if isinstance(raw_name, str) and raw_name.strip() else "Cableway"
        for raw_part in feat.get("parts") or ():
            pts = _clean_3d_part(raw_part)
            if len(pts) < 2 or not _touches_tiles(pts, tile_set):
                continue
            local_pts = _to_local_points(pts, world)
            length_m = round(_polyline_length_3d(local_pts), 2)
            if length_m < CABLEWAY_MIN_LENGTH_M:
                continue
            if obj == PENDELBAHN_OBJEKTART:
                pendelbahn_raw.append((name, length_m, local_pts))
            elif obj == GONDOLA_OBJEKTART:
                if "3s" in name.lower():
                    tricable_3s_raw.append((name, length_m, local_pts))
                else:
                    gondola_raw.append((name, length_m, local_pts))
            else:
                chairlift_raw.append((name, length_m, local_pts))

    def _finalize_cableways(
        items: list[tuple[str, float, list[list[float]]]], kind_prefix: str
    ) -> list[dict]:
        items_sorted = sorted(items, key=lambda x: (x[0], -x[1], x[2][0][0], x[2][0][2]))
        seen_ids: dict[str, int] = defaultdict(int)
        out: list[dict] = []
        for name, length_m, local_pts in items_sorted:
            base = f"{kind_prefix}_{_slugify(name)}"
            seen_ids[base] += 1
            rid = base if seen_ids[base] == 1 else f"{base}_{seen_ids[base]}"
            out.append(
                {
                    "id": rid,
                    "length_m": length_m,
                    "name": name,
                    "points": local_pts,
                }
            )
        return out

    return {
        "chairlift_routes": _finalize_cableways(chairlift_raw, "chairlift"),
        "gondola_routes": _finalize_cableways(gondola_raw, "gondola"),
        "pendelbahn_routes": _finalize_cableways(pendelbahn_raw, "pendelbahn"),
        "rail_routes": rail_routes,
        "tricable_3s_routes": _finalize_cableways(tricable_3s_raw, "tricable_3s"),
    }


def extract_transit_routes(
    tlm_zip: Path | None,
    world: World,
    selected_tiles: Sequence[str],
) -> dict[str, list[dict]]:
    """Extract Zermatt rail, pendelbahn, 3S tricable, gondola, and chairlift 3D routes."""
    if tlm_zip is None or not selected_tiles:
        return {
            "chairlift_routes": [],
            "gondola_routes": [],
            "pendelbahn_routes": [],
            "rail_routes": [],
            "tricable_3s_routes": [],
        }

    import fiona

    zip_path = Path(tlm_zip)
    if not zip_path.is_file():
        raise TransitError(f"{zip_path}: swissTLM3D zip not found")
    gdb = _gdb_folder_name(zip_path)
    vsi = f"/vsizip/{zip_path.resolve().as_posix()}/{gdb}"
    available = set(fiona.listlayers(vsi))

    e_vals = [int(t.split("-")[0]) for t in selected_tiles]
    n_vals = [int(t.split("-")[1]) for t in selected_tiles]
    bbox = (
        min(e_vals) * TILE_M - 50.0,
        min(n_vals) * TILE_M - 50.0,
        (max(e_vals) + 1) * TILE_M + 50.0,
        (max(n_vals) + 1) * TILE_M + 50.0,
    )

    rail_features: list[dict] = []
    if infrastructure.EISENBAHN in available:
        with fiona.open(vsi, layer=infrastructure.EISENBAHN) as src:
            for feat in src.filter(bbox=bbox):
                parts = _line_parts(feat.geometry)
                if parts:
                    rail_features.append(
                        {
                            "parts": parts,
                            "properties": dict(feat.properties),
                            "uuid": str(feat.properties.get("UUID") or ""),
                        }
                    )
        rail_features.sort(key=lambda item: item["uuid"])

    cableway_features: list[dict] = []
    if infrastructure.UEBRIGE_BAHN in available:
        with fiona.open(vsi, layer=infrastructure.UEBRIGE_BAHN) as src:
            for feat in src.filter(bbox=bbox):
                parts = _line_parts(feat.geometry)
                if parts:
                    cableway_features.append(
                        {
                            "parts": parts,
                            "properties": dict(feat.properties),
                            "uuid": str(feat.properties.get("UUID") or ""),
                        }
                    )
        cableway_features.sort(key=lambda item: item["uuid"])

    return extract_transit_from_features(rail_features, cableway_features, world, selected_tiles)
