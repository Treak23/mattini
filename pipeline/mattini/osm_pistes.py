"""Matterhorn Ski Paradise OSM downhill pistes (`pistes/r_<e5>_<n5>.bin` & `piste_markers.bin`).

Queries Overpass API for `way["piste:type"="downhill"]` across the Zermatt/Cervinia domain,
caches raw JSON in `data/raw/osm_pistes/zermatt_downhill.json`, reprojects `(lon, lat)` to
LV95 (`EPSG:2056`) via `rasterio.warp.transform`, samples terrain elevation & slope normal
(`ny >= 0.58`), extrudes `16-26 m` groomed ribbons (`mesh-piste-f32-u32-le`), and emits
alternating left/right Swiss edge marker poles (`stylized-piste-markers-f32x4-le`).
"""

from __future__ import annotations

import hashlib
import json
import math
import os
import urllib.parse
import urllib.request
from collections.abc import Callable, Sequence
from dataclasses import dataclass
from pathlib import Path
from typing import Protocol

import numpy as np

from mattini import bridges
from mattini.world import REPO, World

PISTE_MESH_FORMAT = "mesh-piste-f32-u32-le"
PISTE_MARKERS_FORMAT = "stylized-piste-markers-f32x4-le"
SWISSTOPO_ATTRIBUTION = "© swisstopo"
OSM_ATTRIBUTION = "© OpenStreetMap contributors"
COMBINED_ATTRIBUTION = f"{SWISSTOPO_ATTRIBUTION} · {OSM_ATTRIBUTION}"

OVERPASS_BBOX = (45.8975, 7.5417, 46.0875, 7.9428)
OVERPASS_QUERY = (
    'way["piste:type"="downhill"](45.8975,7.5417,46.0875,7.9428); (._;>;); out body;'
)
OVERPASS_ENDPOINTS = (
    "https://overpass-api.de/api/interpreter",
    "https://overpass.kumi.systems/api/interpreter",
    "https://maps.mail.ru/osm/tools/overpass/api/interpreter",
)
OVERPASS_USER_AGENT = (
    "mattini-air-zermatt/1.0 (+https://github.com/mattini; offline geodata cache)"
)
DEFAULT_CACHE_PATH = REPO / "data" / "raw" / "osm_pistes" / "zermatt_downhill.json"

TILE_M = 1000
REGION_KM = 5
PISTE_STEP_M = 10.0
PISTE_LIFT_M = 0.20
PISTE_MIN_NORMAL_Y = 0.58
PISTE_MARKER_SPACING_M = 90.0
PISTE_POLYLINE_DECIMATE_M = 35.0
PISTE_MIN_LENGTH_M = 15.0

DIFFICULTY_EASY = 0
DIFFICULTY_INTERMEDIATE = 1
DIFFICULTY_ADVANCED = 2
DIFFICULTY_FREERIDE = 3

DIFFICULTY_SPECS: dict[int, tuple[str, float, tuple[int, int, int]]] = {
    DIFFICULTY_EASY: ("easy", 26.0, (40, 120, 235)),
    DIFFICULTY_INTERMEDIATE: ("intermediate", 22.0, (225, 52, 48)),
    DIFFICULTY_ADVANCED: ("advanced", 18.0, (35, 38, 45)),
    DIFFICULTY_FREERIDE: ("freeride", 16.0, (240, 196, 32)),
}

PISTE_VERTEX_DTYPE = np.dtype(
    [
        ("x", "<f4"),
        ("y", "<f4"),
        ("z", "<f4"),
        ("u_edge", "<f4"),
        ("v_dist_m", "<f4"),
        ("r", "u1"),
        ("g", "u1"),
        ("b", "u1"),
        ("a", "u1"),
    ]
)

PISTE_MARKER_DTYPE = np.dtype(
    [
        ("x", "<f4"),
        ("y", "<f4"),
        ("z", "<f4"),
        ("difficulty", "<f4"),
    ]
)

Progress = Callable[[str], None]


class OsmPistesError(ValueError):
    """OSM piste fetch, parsing, or geometry build failed."""


class TerrainSampler(Protocol):
    """Protocol returning `(local_y, normal_y)` at LV95 `(e, n)` or `None` if out of bounds."""

    def sample_en(self, e: float, n: float) -> tuple[float, float] | None: ...


@dataclass(frozen=True)
class _CollisionChunk:
    re_km: int
    rn_km: int
    side: int
    spacing_m: float
    center_h: float
    heights_abs: np.ndarray  # (side, side) float64
    ny: np.ndarray  # (side, side) float32
    valid: np.ndarray  # (side, side) bool


class CollisionTerrainSampler:
    """Fast terrain height & normal sampler backed by `terrain/r_*_col.f32` grids."""

    def __init__(self, chunks: dict[str, _CollisionChunk], world: World) -> None:
        self._chunks = chunks
        self._world = world

    @classmethod
    def from_manifest(
        cls,
        generated_dir: Path,
        terrain_chunks: Sequence[dict],
        world: World,
    ) -> CollisionTerrainSampler:
        chunks: dict[str, _CollisionChunk] = {}
        for entry in terrain_chunks:
            region = str(entry["region"])
            _prefix, re_s, rn_s = region.split("_")
            re_km, rn_km = int(re_s), int(rn_s)
            side = int(entry.get("col_side", 501))
            spacing_m = float(entry.get("col_spacing_m", 10.0))
            col_path = generated_dir / str(entry["col_file"])
            raw = col_path.read_bytes()
            expected = side * side * 4
            if len(raw) != expected:
                raise OsmPistesError(
                    f"{col_path}: expected {expected} collision bytes, found {len(raw)}"
                )
            cx, cy, cz = (float(v) for v in entry["col_center_local"])
            center_h = float(world.to_lv95(cx, cy, cz)[2])
            col_rel = np.frombuffer(raw, dtype="<f4").reshape(side, side).astype(np.float64)
            heights_abs = col_rel + center_h

            # Detect out-of-coverage fallback cells (`fallback_h = min_h - 50.0` in stylized.py)
            min_val = float(heights_abs.min())
            above = heights_abs[heights_abs > min_val + 0.5]
            if above.size > 0 and float(above.min()) - min_val >= 49.0:
                valid = heights_abs > (min_val + 0.5)
            else:
                valid = np.ones((side, side), dtype=bool)

            ny = _compute_grid_normal_y(heights_abs, spacing_m)
            chunks[region] = _CollisionChunk(
                re_km=re_km,
                rn_km=rn_km,
                side=side,
                spacing_m=spacing_m,
                center_h=center_h,
                heights_abs=heights_abs,
                ny=ny,
                valid=valid,
            )
        return cls(chunks, world)

    def sample_en(self, e: float, n: float) -> tuple[float, float] | None:
        re_km = (math.floor(e / TILE_M) // REGION_KM) * REGION_KM
        rn_km = (math.floor(n / TILE_M) // REGION_KM) * REGION_KM
        chunk = self._chunks.get(f"r_{re_km}_{rn_km}")
        if chunk is None:
            return None
        fx = (e - chunk.re_km * TILE_M) / chunk.spacing_m
        fz = ((chunk.rn_km + REGION_KM) * TILE_M - n) / chunk.spacing_m
        cells = chunk.side - 1
        if fx < 0.0 or fx > float(cells) or fz < 0.0 or fz > float(cells):
            return None
        c = min(math.floor(fx), cells - 1)
        r = min(math.floor(fz), cells - 1)
        if not (
            chunk.valid[r, c]
            and chunk.valid[r, c + 1]
            and chunk.valid[r + 1, c]
            and chunk.valid[r + 1, c + 1]
        ):
            return None
        u = fx - c
        v = fz - r
        h = chunk.heights_abs
        h_nw = float(h[r, c])
        h_ne = float(h[r, c + 1])
        h_sw = float(h[r + 1, c])
        h_se = float(h[r + 1, c + 1])
        if u >= v:
            h_interp = h_nw + u * (h_ne - h_nw) + v * (h_se - h_ne)
        else:
            h_interp = h_nw + v * (h_sw - h_nw) + u * (h_se - h_sw)

        ny_g = chunk.ny
        ny_interp = (
            (1.0 - v) * ((1.0 - u) * float(ny_g[r, c]) + u * float(ny_g[r, c + 1]))
            + v * ((1.0 - u) * float(ny_g[r + 1, c]) + u * float(ny_g[r + 1, c + 1]))
        )
        local_y = float(self._world.to_local(chunk.re_km * TILE_M, chunk.rn_km * TILE_M, h_interp)[1])
        return local_y, ny_interp


class SampledTerrainSampler:
    """Exact terrain sampler backed by in-memory `stylized._TileSampled` & `normals_by_tile`."""

    def __init__(
        self,
        sampled: dict,
        normals_by_tile: dict[str, tuple[np.ndarray, np.ndarray, np.ndarray]],
        world: World,
    ) -> None:
        self._sampled = sampled
        self._normals_by_tile = normals_by_tile
        self._world = world

    def sample_en(self, e: float, n: float) -> tuple[float, float] | None:
        e_km = math.floor(e / TILE_M)
        n_km = math.floor(n / TILE_M)
        tile_key = f"{e_km}-{n_km}"
        item = self._sampled.get(tile_key)
        if item is None:
            return None
        lx, _, lz = self._world.to_local(e, n, self._world.height_offset)
        x_west, _, z_south = self._world.to_local(
            item.e_km * TILE_M, item.n_km * TILE_M, self._world.height_offset
        )
        x_east, _, z_north = self._world.to_local(
            (item.e_km + 1) * TILE_M, (item.n_km + 1) * TILE_M, self._world.height_offset
        )
        min_x = min(x_west, x_east)
        min_z = min(z_south, z_north)
        side = item.heights.shape[0]
        cells = side - 1
        fx = (lx - min_x) / item.spacing_m
        fz = (lz - min_z) / item.spacing_m
        if fx < 0.0 or fx > float(cells) or fz < 0.0 or fz > float(cells):
            return None
        c = min(math.floor(fx), cells - 1)
        r = min(math.floor(fz), cells - 1)
        u = fx - c
        v = fz - r
        h = item.heights
        h_nw = float(h[r, c])
        h_ne = float(h[r, c + 1])
        h_sw = float(h[r + 1, c])
        h_se = float(h[r + 1, c + 1])
        if u >= v:
            h_interp = h_nw + u * (h_ne - h_nw) + v * (h_se - h_ne)
        else:
            h_interp = h_nw + v * (h_sw - h_nw) + u * (h_se - h_sw)

        ny_g = self._normals_by_tile[tile_key][1]
        ny_interp = (
            (1.0 - v) * ((1.0 - u) * float(ny_g[r, c]) + u * float(ny_g[r, c + 1]))
            + v * ((1.0 - u) * float(ny_g[r + 1, c]) + u * float(ny_g[r + 1, c + 1]))
        )
        local_y = float(
            self._world.to_local(item.e_km * TILE_M, item.n_km * TILE_M, h_interp)[1]
        )
        return local_y, ny_interp


def _compute_grid_normal_y(heights: np.ndarray, spacing_m: float) -> np.ndarray:
    h64 = heights.astype(np.float64)
    dh_dx = np.empty_like(h64)
    dh_dz = np.empty_like(h64)
    dh_dx[:, 1:-1] = (h64[:, 2:] - h64[:, :-2]) / (2.0 * spacing_m)
    dh_dx[:, 0] = (h64[:, 1] - h64[:, 0]) / spacing_m
    dh_dx[:, -1] = (h64[:, -1] - h64[:, -2]) / spacing_m
    dh_dz[1:-1, :] = (h64[2:, :] - h64[:-2, :]) / (2.0 * spacing_m)
    dh_dz[0, :] = (h64[1, :] - h64[0, :]) / spacing_m
    dh_dz[-1, :] = (h64[-1, :] - h64[-2, :]) / spacing_m
    inv_len = 1.0 / np.sqrt(1.0 + dh_dx * dh_dx + dh_dz * dh_dz)
    return inv_len.astype(np.float32)


def _sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _replace(path: Path, data: bytes) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    part = path.with_name(f"{path.name}.{os.getpid()}.part")
    part.write_bytes(data)
    os.replace(part, path)


def _prune_stale_bins(folder: Path, expected_names: set[str]) -> None:
    if not folder.is_dir():
        return
    for path in sorted(folder.iterdir()):
        if path.is_file() and (path.name.endswith(".part") or path.name not in expected_names):
            path.unlink()


def _region_id(e_km: int, n_km: int) -> str:
    re_km = (e_km // REGION_KM) * REGION_KM
    rn_km = (n_km // REGION_KM) * REGION_KM
    return f"r_{re_km}_{rn_km}"


def _bounds_dict(verts: np.ndarray) -> dict[str, list[float]]:
    if len(verts) == 0:
        return {"min": [0.0, 0.0, 0.0], "max": [0.0, 0.0, 0.0]}
    return {
        "min": [float(verts["x"].min()), float(verts["y"].min()), float(verts["z"].min())],
        "max": [float(verts["x"].max()), float(verts["y"].max()), float(verts["z"].max())],
    }


def fetch_overpass_pistes(
    cache_path: Path = DEFAULT_CACHE_PATH,
    *,
    force_refresh: bool = False,
    timeout_s: float = 60.0,
    endpoints: Sequence[str] = OVERPASS_ENDPOINTS,
    progress: Progress | None = None,
) -> dict:
    """Load cached Overpass OSM downhill pistes JSON, or fetch & cache from Overpass API."""
    say = progress or (lambda _msg: None)
    cache_path = Path(cache_path)
    if cache_path.is_file() and not force_refresh:
        try:
            data = json.loads(cache_path.read_bytes().decode("utf-8"))
        except (OSError, UnicodeDecodeError, ValueError) as exc:
            raise OsmPistesError(f"{cache_path}: invalid cached Overpass JSON: {exc}") from exc
        if isinstance(data, dict) and isinstance(data.get("elements"), list):
            return data
        raise OsmPistesError(f"{cache_path}: Overpass JSON missing 'elements' list")

    ql_payload = f"[out:json][timeout:{int(timeout_s)}];{OVERPASS_QUERY}"
    body = urllib.parse.urlencode({"data": ql_payload}).encode("utf-8")
    headers = {
        "User-Agent": OVERPASS_USER_AGENT,
        "Content-Type": "application/x-www-form-urlencoded",
    }
    errors: list[str] = []
    for url in endpoints:
        say(f"osm_pistes: querying {url}...")
        req = urllib.request.Request(url, data=body, headers=headers, method="POST")
        try:
            with urllib.request.urlopen(req, timeout=timeout_s) as resp:
                raw = resp.read()
            parsed = json.loads(raw.decode("utf-8"))
            if not isinstance(parsed, dict) or not isinstance(parsed.get("elements"), list):
                raise OsmPistesError(f"{url}: unexpected Overpass response schema")
            _replace(cache_path, raw)
            say(f"osm_pistes: cached {len(raw)} bytes to {cache_path}")
            return parsed
        except Exception as exc:  # noqa: BLE001
            errors.append(f"{url}: {exc}")

    raise OsmPistesError("failed to fetch Overpass pistes: " + "; ".join(errors))


def load_cached_pistes(cache_path: Path) -> dict:
    """Read an offline Overpass JSON file without touching the network."""
    try:
        data = json.loads(Path(cache_path).read_bytes().decode("utf-8"))
    except (OSError, UnicodeDecodeError, ValueError) as exc:
        raise OsmPistesError(f"{cache_path}: cannot read OSM pistes JSON: {exc}") from exc
    if not isinstance(data, dict) or not isinstance(data.get("elements"), list):
        raise OsmPistesError(f"{cache_path}: Overpass JSON missing 'elements' list")
    return data


def classify_piste_difficulty(tags: dict) -> int:
    """Map OSM `piste:difficulty` / `colour` tags to `0..3` (blue/red/black/yellow)."""
    raw_diff = str(tags.get("piste:difficulty") or "").strip().lower()
    if raw_diff in ("novice", "easy"):
        return DIFFICULTY_EASY
    if raw_diff == "intermediate":
        return DIFFICULTY_INTERMEDIATE
    if raw_diff in ("advanced", "expert"):
        return DIFFICULTY_ADVANCED
    if raw_diff in ("freeride", "extreme"):
        return DIFFICULTY_FREERIDE

    raw_col = str(tags.get("colour") or tags.get("color") or "").strip().lower()
    if raw_col == "blue":
        return DIFFICULTY_EASY
    if raw_col == "black":
        return DIFFICULTY_ADVANCED
    if raw_col in ("yellow", "orange"):
        return DIFFICULTY_FREERIDE
    return DIFFICULTY_INTERMEDIATE


def parse_overpass_ways_lv95(overpass_data: dict) -> list[dict]:
    """Parse Overpass elements into deterministic LV95 `(E, N)` piste dicts."""
    elements = overpass_data.get("elements")
    if not isinstance(elements, list):
        raise OsmPistesError("Overpass JSON missing 'elements' list")

    nodes_lonlat: dict[int, tuple[float, float]] = {}
    ways_raw: list[dict] = []
    for el in elements:
        if not isinstance(el, dict):
            continue
        etype = el.get("type")
        if etype == "node":
            nid = el.get("id")
            lon = el.get("lon")
            lat = el.get("lat")
            if nid is not None and lon is not None and lat is not None:
                lon_f, lat_f = float(lon), float(lat)
                if math.isfinite(lon_f) and math.isfinite(lat_f):
                    nodes_lonlat[int(nid)] = (lon_f, lat_f)
        elif etype == "way":
            tags = el.get("tags") or {}
            if tags.get("piste:type") not in (None, "downhill"):
                continue
            ways_raw.append(el)

    ways_raw.sort(key=lambda w: int(w.get("id", 0)))

    # Collect referenced node IDs once for vectorized EPSG:4326 -> EPSG:2056 reprojection
    used_ids: list[int] = []
    seen_ids: set[int] = set()
    for way in ways_raw:
        for nid in way.get("nodes") or ():
            nid_int = int(nid)
            if nid_int in nodes_lonlat and nid_int not in seen_ids:
                seen_ids.add(nid_int)
                used_ids.append(nid_int)

    nodes_lv95: dict[int, tuple[float, float]] = {}
    if used_ids:
        import rasterio.warp

        lons = [nodes_lonlat[nid][0] for nid in used_ids]
        lats = [nodes_lonlat[nid][1] for nid in used_ids]
        es, ns = rasterio.warp.transform("EPSG:4326", "EPSG:2056", lons, lats)
        for nid, e_val, n_val in zip(used_ids, es, ns, strict=True):
            if math.isfinite(e_val) and math.isfinite(n_val):
                nodes_lv95[nid] = (float(e_val), float(n_val))

    out: list[dict] = []
    for way in ways_raw:
        tags = way.get("tags") or {}
        pts_en: list[tuple[float, float]] = []
        for nid in way.get("nodes") or ():
            pt = nodes_lv95.get(int(nid))
            if pt is not None and (
                not pts_en or math.hypot(pt[0] - pts_en[-1][0], pt[1] - pts_en[-1][1]) >= 0.5
            ):
                pts_en.append(pt)
        if len(pts_en) < 2:
            continue
        diff = classify_piste_difficulty(tags)
        name = str(tags.get("name") or tags.get("piste:name") or tags.get("ref") or "").strip()
        if not name:
            label = DIFFICULTY_SPECS[diff][0].title()
            name = f"Piste ({label})"
        out.append(
            {
                "difficulty": diff,
                "name": name,
                "osm_id": int(way.get("id", 0)),
                "pts_en": pts_en,
            }
        )
    return out


def _resample_en(pts_en: Sequence[tuple[float, float]], max_step_m: float) -> list[tuple[float, float]]:
    if len(pts_en) < 2:
        return []
    out: list[tuple[float, float]] = [pts_en[0]]
    for i in range(len(pts_en) - 1):
        e0, n0 = pts_en[i]
        e1, n1 = pts_en[i + 1]
        dist = math.hypot(e1 - e0, n1 - n0)
        if dist < 0.25:
            continue
        steps = max(1, math.ceil(dist / max_step_m))
        for k in range(1, steps + 1):
            t = k / steps
            out.append((e0 + t * (e1 - e0), n0 + t * (n1 - n0)))
    return out


def _decimate_local_polyline(
    pts_local: Sequence[tuple[float, float, float]], min_step_m: float
) -> list[list[float]]:
    if len(pts_local) < 2:
        return []
    kept: list[tuple[float, float, float]] = [pts_local[0]]
    for pt in pts_local[1:-1]:
        prev = kept[-1]
        if math.hypot(pt[0] - prev[0], pt[2] - prev[2]) >= min_step_m:
            kept.append(pt)
    if (
        len(kept) == 1
        or math.hypot(pts_local[-1][0] - kept[-1][0], pts_local[-1][2] - kept[-1][2]) >= 1.0
    ):
        kept.append(pts_local[-1])
    if len(kept) < 2:
        return []
    return [[round(p[0], 2), round(p[1], 2), round(p[2], 2)] for p in kept]


def build_pistes_from_overpass(
    overpass_data: dict,
    sampler: TerrainSampler,
    world: World,
    out_dir: Path,
    progress: Progress | None = None,
) -> tuple[dict, dict, bool]:
    """Extrude OSM pistes into `pistes/r_*.bin` + `piste_markers.bin`.

    Returns `(pistes_block, piste_markers_block, has_pistes)`.
    """
    say = progress or (lambda _msg: None)
    ways = parse_overpass_ways_lv95(overpass_data)

    by_region_v: dict[str, list[np.ndarray]] = {}
    by_region_t: dict[str, list[np.ndarray]] = {}
    by_region_offset: dict[str, int] = {}
    markers: list[tuple[float, float, float, float]] = []
    map_polylines: list[dict] = []

    for way in ways:
        pts_en = _resample_en(way["pts_en"], PISTE_STEP_M)
        if len(pts_en) < 2:
            continue
        diff = int(way["difficulty"])
        _label, width_m, (cr, cg, cb) = DIFFICULTY_SPECS[diff]
        half_w = width_m * 0.5

        cum_dist = [0.0] * len(pts_en)
        for i in range(1, len(pts_en)):
            cum_dist[i] = cum_dist[i - 1] + math.hypot(
                pts_en[i][0] - pts_en[i - 1][0], pts_en[i][1] - pts_en[i - 1][1]
            )
        if cum_dist[-1] < PISTE_MIN_LENGTH_M:
            continue

        normals = bridges._horizontal_left_normals([(e, n, 0.0) for e, n in pts_en])

        # Sample terrain elevation & normal at every station; cliff/outside stations become None
        stations: list[
            tuple[
                tuple[float, float, float],
                tuple[float, float, float],
                tuple[float, float, float],
                float,
                float,
                float,
                float,
            ]
            | None
        ] = []
        center_local_pts: list[tuple[float, float, float]] = []
        next_marker_dist = PISTE_MARKER_SPACING_M * 0.5
        marker_side = -1  # alternate -1 (left) and +1 (right)

        for idx, ((e, n), (nx_l, ny_l)) in enumerate(zip(pts_en, normals, strict=True)):
            c_samp = sampler.sample_en(e, n)
            if c_samp is None or c_samp[1] < PISTE_MIN_NORMAL_Y:
                stations.append(None)
                continue
            yc, _ny = c_samp
            le, ln = e + nx_l * half_w, n + ny_l * half_w
            re_, rn = e - nx_l * half_w, n - ny_l * half_w
            l_samp = sampler.sample_en(le, ln)
            r_samp = sampler.sample_en(re_, rn)
            yl = l_samp[0] if l_samp is not None else yc
            yr = r_samp[0] if r_samp is not None else yc

            lx, _, lz = world.to_local(le, ln, world.height_offset)
            cx, _, cz = world.to_local(e, n, world.height_offset)
            rx, _, rz = world.to_local(re_, rn, world.height_offset)

            stations.append(
                (
                    (lx, yl + PISTE_LIFT_M, lz),
                    (cx, yc + PISTE_LIFT_M, cz),
                    (rx, yr + PISTE_LIFT_M, rz),
                    cum_dist[idx],
                    yl,
                    yr,
                    float(diff),
                )
            )
            center_local_pts.append((cx, yc, cz))

            if cum_dist[idx] >= next_marker_dist:
                if marker_side < 0:
                    markers.append((lx, yl, lz, float(diff)))
                else:
                    markers.append((rx, yr, rz, float(diff)))
                while next_marker_dist <= cum_dist[idx]:
                    next_marker_dist += PISTE_MARKER_SPACING_M
                marker_side *= -1

        decimated = _decimate_local_polyline(center_local_pts, PISTE_POLYLINE_DECIMATE_M)
        if decimated:
            map_polylines.append(
                {
                    "difficulty": diff,
                    "name": way["name"],
                    "points": decimated,
                }
            )

        # Group contiguous valid segments per regional chunk so every chunk is self-contained
        seg_regions: list[tuple[str, int]] = []
        for idx in range(len(stations) - 1):
            if stations[idx] is None or stations[idx + 1] is None:
                continue
            me = 0.5 * (pts_en[idx][0] + pts_en[idx + 1][0])
            mn = 0.5 * (pts_en[idx][1] + pts_en[idx + 1][1])
            reg = _region_id(math.floor(me / TILE_M), math.floor(mn / TILE_M))
            seg_regions.append((reg, idx))

        # Partition contiguous runs of the same region & consecutive station indices
        runs: list[tuple[str, list[int]]] = []
        for reg, idx in seg_regions:
            if runs and runs[-1][0] == reg and runs[-1][1][-1] == idx:
                runs[-1][1].append(idx + 1)
            else:
                runs.append((reg, [idx, idx + 1]))

        for reg, st_indices in runs:
            v_rows: list[tuple[float, float, float, float, float, int, int, int, int]] = []
            t_rows: list[tuple[int, int, int]] = []
            base_off = by_region_offset.get(reg, 0)
            for local_i, st_i in enumerate(st_indices):
                st = stations[st_i]
                assert st is not None
                p_l, p_c, p_r, v_dist, _yl, _yr, _df = st
                v_rows.append((p_l[0], p_l[1], p_l[2], -1.0, v_dist, cr, cg, cb, diff))
                v_rows.append((p_c[0], p_c[1], p_c[2], 0.0, v_dist, cr, cg, cb, diff))
                v_rows.append((p_r[0], p_r[1], p_r[2], 1.0, v_dist, cr, cg, cb, diff))
                if local_i > 0:
                    a = base_off + (local_i - 1) * 3
                    b = base_off + local_i * 3
                    t_rows.extend(
                        [
                            (a + 0, a + 1, b + 1),
                            (a + 0, b + 1, b + 0),
                            (a + 1, a + 2, b + 2),
                            (a + 1, b + 2, b + 1),
                        ]
                    )
            if t_rows:
                v_arr = np.asarray(v_rows, dtype=PISTE_VERTEX_DTYPE)
                t_arr = np.asarray(t_rows, dtype="<u4")
                by_region_v.setdefault(reg, []).append(v_arr)
                by_region_t.setdefault(reg, []).append(t_arr)
                by_region_offset[reg] = base_off + len(v_arr)

    pistes_dir = out_dir / "pistes"
    pistes_dir.mkdir(parents=True, exist_ok=True)
    expected: set[str] = set()
    chunk_entries: list[dict] = []

    for region in sorted(by_region_v):
        verts = np.ascontiguousarray(np.concatenate(by_region_v[region]), dtype=PISTE_VERTEX_DTYPE)
        tris = np.ascontiguousarray(np.concatenate(by_region_t[region]), dtype="<u4")
        payload = verts.tobytes() + tris.tobytes()
        filename = f"{region}.bin"
        expected.add(filename)
        _replace(pistes_dir / filename, payload)
        chunk_entries.append(
            {
                "bounds_local": _bounds_dict(verts),
                "file": f"pistes/{filename}",
                "region": region,
                "sha256": _sha256_bytes(payload),
                "triangles": len(tris),
                "vertices": len(verts),
            }
        )

    _prune_stale_bins(pistes_dir, expected)

    markers.sort(key=lambda m: (m[0], m[2], m[1], m[3]))
    if markers:
        m_arr = np.asarray(markers, dtype=PISTE_MARKER_DTYPE)
        m_payload = np.ascontiguousarray(m_arr).tobytes()
    else:
        m_payload = b""
    marker_file = "piste_markers.bin"
    _replace(out_dir / marker_file, m_payload)

    has_pistes = bool(chunk_entries or markers or map_polylines)
    say(
        f"osm_pistes: wrote {len(chunk_entries)} piste chunks, "
        f"{len(map_polylines)} polylines, {len(markers)} markers"
    )
    pistes_block = {
        "chunks": chunk_entries,
        "format": PISTE_MESH_FORMAT,
        "map_polylines": map_polylines,
    }
    markers_block = {
        "count": len(markers),
        "file": marker_file,
        "format": PISTE_MARKERS_FORMAT,
        "sha256": _sha256_bytes(m_payload),
    }
    return pistes_block, markers_block, has_pistes
