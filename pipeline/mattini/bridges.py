"""The bridges step: 3D bridge decks from swissTLM3D road and railway lines (FB-004, 1.0.0).

Reads 3D LineString Z / MultiLineString Z bridge features (`KUNSTBAUTE` in `BRIDGE_KUNSTBAUTE`:
200 Brücke, 300 Brücke mit Galerie, 400 Gedeckte Brücke) from the locked national swissTLM3D
FileGDB zip (`TLM_STRASSE` and `TLM_EISENBAHN`), snaps LV95/LN02 vertices in 64-bit (E/N to 1 mm,
H to 0.1 mm), and extrudes each bridge centreline into a closed, watertight, counter-clockwise
triangle solid (`mesh-f32-u32-le`, identical binary format to `buildings/<tile>.bin`).

- Road/path widths come from `surfaces.WIDTH_MM[OBJEKTART]` (1 m to 10 m, swisstopo TLM classes).
- Railway deck widths use standard gauge/track assumptions (`RAIL_WIDTH_MM`, documented as a
  labelled placeholder width because swissTLM3D gives gauge/track count rather than structural
  deck width).
- Slab thickness is `ROAD_DECK_THICKNESS_M = 0.6` m (road/path) and `RAIL_DECK_THICKNESS_M = 0.9` m
  (rail), also a labelled placeholder.
- Every vertex is converted through `world.to_local(e, n, h)` in 64-bit before rounding once to
  float32 (Hard Rule 4); negative signed volumes are reversed so outward winding holds under any
  axis mapping.

Chunks are partitioned by 1 km tile of each bridge's snapped bounding-box centre and ordered
deterministically by `(layer, uuid)` (Hard Rule 5). `fiona` is imported inside `read_tlm_bridges`
only, never at module import time.
"""

from __future__ import annotations

import hashlib
import json
import math
import os
import re
import zipfile
from collections.abc import Callable, Sequence
from pathlib import Path

import numpy as np

from mattini import surfaces
from mattini.download import PROVENANCE, TLM
from mattini.lock import entry_sha256, fit_problem, shape_problem
from mattini.terrain import (
    AREA_NAME,
    check_computed_for,
    configured_area,
    inputs_refusal,
    world_refusal,
)
from mattini.world import REPO, World, parse_world, read_config_bytes

BRIDGES_CONFIG_PATH = REPO / "config" / "bridges.json"
BRIDGES_CONFIG_NAME = "config/bridges.json"
SCHEMA = 1
FORMAT = "mesh-f32-u32-le"
DATASET = TLM
BRIDGES_COMMAND = "python -m mattini bridges"
DOWNLOAD_COMMAND = "python -m mattini download tlm"
LOCK_COMMAND = "python -m mattini lock tlm"

STRASSE = "TLM_STRASSE"
EISENBAHN = "TLM_EISENBAHN"
# Road: 200 Bruecke, 300 Bruecke mit Galerie, 400 Gedeckte Bruecke.
# Rail: 200 Bruecke, 300 Bruecke mit Galerie, 500 Gedeckte Bruecke (400 is Galerie, excluded).
BRIDGE_KUNSTBAUTE = frozenset({200, 300, 400})
BRIDGE_KUNSTBAUTE_BY_LAYER = {
    STRASSE: BRIDGE_KUNSTBAUTE,
    EISENBAHN: frozenset({200, 300, 500}),
}

# Road widths come directly from swisstopo TLM_STRASSE OBJEKTART classes (surfaces.WIDTH_MM).
ROAD_WIDTH_MM = surfaces.WIDTH_MM
# ASSUMED railway deck widths (mm) by TLM_EISENBAHN OBJEKTART (0 Normalspur, 2 Schmalspur,
# 4 Schmalspur mit Normalspur, 5 Kleinbahn) and track count (ANZAHL_SPUREN == 2 vs single/unknown).
RAIL_SINGLE_WIDTH_MM = {0: 4500, 2: 3500, 4: 4500, 5: 3500}
RAIL_DOUBLE_WIDTH_MM = {0: 8000, 2: 6500, 4: 8000, 5: 6500}
DEFAULT_RAIL_SINGLE_MM = 3500
DEFAULT_RAIL_DOUBLE_MM = 6500

# ASSUMED bridge slab thicknesses (metres), labelled placeholders.
ROAD_DECK_THICKNESS_M = 0.6
RAIL_DECK_THICKNESS_M = 0.9

TILE_M = 1000
EN_STEPS_PER_M = 1000
H_STEPS_PER_M = 10000
SNAP_TOLERANCE_M = 1e-6
MIN_SEGMENT_M = 1e-3
MAX_MITER_RATIO = 2.0
PREFILTER_M = 50  # generous spatial prefilter margin for long viaducts crossing area edges

VERTEX_BYTES = 12
TRIANGLE_BYTES = 12
MAX_INDEX = 2**32 - 1

AREA_CONFIG_KEYS = {"computed_for", "expected_sha256"}
TILE_ID = re.compile(r"[0-9]+-[0-9]+")
SHA256_HEX = re.compile(r"[0-9a-f]{64}")
SAFE_NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]*")
BLOCK_KEYS = {"area", "chunks", "format", "lv95_box", "source", "world_sha256"}
CHUNK_KEYS = {"bridges", "file", "sha256", "tile", "triangles", "vertices"}
BOX_KEYS = {"e_max", "e_min", "n_max", "n_min"}
SOURCE_KEYS = {"attribution", "collection", "dataset", "edition", "file", "sha256"}

Box = tuple[float, float, float, float]  # e_min, e_max, n_min, n_max
Point3D = tuple[float, float, float]  # E, N, H
Progress = Callable[[str], None]


class BridgesError(ValueError):
    """The bridges cannot be read, built, or verified; the message says why."""


# --------------------------------------------------------------------------------- config


def load_bridges_config(path: Path | str = BRIDGES_CONFIG_PATH) -> dict:
    """Read and validate `config/bridges.json`; an error names `path`."""
    path = Path(path)
    try:
        data = json.loads(path.read_bytes().decode("utf-8"))
    except OSError as exc:
        raise BridgesError(f"{path}: cannot read the bridges config: {exc}") from exc
    except (UnicodeDecodeError, ValueError) as exc:
        raise BridgesError(f"{path}: not valid JSON: {exc}") from exc
    check_bridges_config(data, path)
    return data


def check_bridges_config(data: object, where: Path | str = "the bridges config") -> None:
    """Validate schema-1 bridges config with one well-formed area."""

    def fail(message: str) -> BridgesError:
        return BridgesError(f"{where}: {message}")

    if not isinstance(data, dict) or set(data) != {"schema", "areas"}:
        raise fail("the top level must have exactly the keys ['areas', 'schema']")
    if type(data["schema"]) is not int or data["schema"] != SCHEMA:
        raise fail(f"schema must be {SCHEMA}, found {data['schema']!r}")
    areas = data["areas"]
    if not isinstance(areas, dict) or len(areas) != 1:
        found = sorted(areas) if isinstance(areas, dict) else areas
        raise fail(f"areas must hold exactly one area, found {found!r}")
    for name, area in areas.items():
        if not AREA_NAME.fullmatch(name):
            raise fail(f"area name {name!r} must be lower-case letters, digits and '_'")
        if not isinstance(area, dict) or set(area) != AREA_CONFIG_KEYS:
            raise fail(f"area {name!r} must have exactly the keys {sorted(AREA_CONFIG_KEYS)}")
        expected = area["expected_sha256"]
        if expected is not None:
            if not isinstance(expected, dict):
                raise fail(
                    f"area {name!r}: expected_sha256 must be an object or null, found {expected!r}"
                )
            for tile, value in expected.items():
                if not isinstance(tile, str) or not TILE_ID.fullmatch(tile):
                    raise fail(f"area {name!r}: invalid tile id {tile!r}")
                if not isinstance(value, str) or not SHA256_HEX.fullmatch(value):
                    raise fail(
                        f"area {name!r} tile {tile}: expected SHA-256 must be 64 lower-case "
                        f"hex digits, found {value!r}"
                    )
        try:
            check_computed_for(area["computed_for"], where, f"area {name!r}: ")
        except ValueError as exc:
            raise BridgesError(str(exc)) from exc


# ---------------------------------------------------------------------------- snapping & mesh


def snap_point(point: Sequence[float], where: str = "bridge") -> Point3D:
    """Snap one LV95/LN02 3D point `(E, N, H)` to 1 mm E/N and 0.1 mm H in 64-bit."""
    if len(point) < 3:
        raise BridgesError(f"{where}: expected 3D vertex (E, N, H), found {len(point)} coordinates")
    coords: list[float] = []
    for raw, steps, axis in zip(
        (point[0], point[1], point[2]),
        (EN_STEPS_PER_M, EN_STEPS_PER_M, H_STEPS_PER_M),
        ("E", "N", "H"),
        strict=True,
    ):
        val = float(raw)
        if not math.isfinite(val):
            raise BridgesError(f"{where}: non-finite {axis} coordinate {raw!r}")
        snapped = round(val * steps) / steps
        if abs(val - snapped) >= SNAP_TOLERANCE_M:
            raise BridgesError(
                f"{where}: {axis} coordinate {val!r} is more than {SNAP_TOLERANCE_M} m "
                f"off the {1.0 / steps:g} m storage grid"
            )
        coords.append(snapped)
    return coords[0], coords[1], coords[2]


def _bridge_width_and_thickness(layer: str, attributes: dict) -> tuple[float, float] | None:
    """Return `(width_m, thickness_m)` for a bridge feature, or None if excluded."""
    kunstbaute = attributes.get("KUNSTBAUTE")
    allowed = BRIDGE_KUNSTBAUTE_BY_LAYER.get(layer, frozenset())
    if type(kunstbaute) is not int or kunstbaute not in allowed:
        return None
    objektart = attributes.get("OBJEKTART")
    if layer == STRASSE:
        if type(objektart) is not int or objektart not in ROAD_WIDTH_MM:
            return None
        return ROAD_WIDTH_MM[objektart] / 1000.0, ROAD_DECK_THICKNESS_M
    if layer == EISENBAHN:
        if type(objektart) is not int:
            return None
        tracks = attributes.get("ANZAHL_SPUREN")
        if type(tracks) is int and tracks >= 2 and tracks < 100:
            width_mm = RAIL_DOUBLE_WIDTH_MM.get(objektart, DEFAULT_RAIL_DOUBLE_MM)
        else:
            width_mm = RAIL_SINGLE_WIDTH_MM.get(objektart, DEFAULT_RAIL_SINGLE_MM)
        return width_mm / 1000.0, RAIL_DECK_THICKNESS_M
    return None


def _clean_polyline(points: Sequence[Point3D]) -> list[Point3D]:
    """Drop consecutive points closer than `MIN_SEGMENT_M` in horizontal distance."""
    cleaned: list[Point3D] = []
    for pt in points:
        if not cleaned:
            cleaned.append(pt)
            continue
        prev = cleaned[-1]
        if math.hypot(pt[0] - prev[0], pt[1] - prev[1]) >= MIN_SEGMENT_M:
            cleaned.append(pt)
    return cleaned


def _horizontal_left_normals(pts: Sequence[Point3D]) -> list[tuple[float, float]]:
    """Compute clamped miter left-hand horizontal offset vectors `(nx, ny)` per vertex."""
    seg_normals: list[tuple[float, float]] = []
    for i in range(len(pts) - 1):
        de = pts[i + 1][0] - pts[i][0]
        dn = pts[i + 1][1] - pts[i][1]
        length = math.hypot(de, dn)
        seg_normals.append((-dn / length, de / length))

    out: list[tuple[float, float]] = [seg_normals[0]]
    for i in range(1, len(pts) - 1):
        n0 = seg_normals[i - 1]
        n1 = seg_normals[i]
        bx = n0[0] + n1[0]
        by = n0[1] + n1[1]
        blen = math.hypot(bx, by)
        if blen < 1e-6:
            out.append(n1)
            continue
        bx /= blen
        by /= blen
        cos_half = bx * n1[0] + by * n1[1]
        scale = min(MAX_MITER_RATIO, 1.0 / max(cos_half, 1.0 / MAX_MITER_RATIO))
        out.append((bx * scale, by * scale))
    out.append(seg_normals[-1])
    return out


def _signed_volume_64(
    vertices: Sequence[tuple[float, float, float]], triangles: Sequence[tuple[int, int, int]]
) -> float:
    """6× signed volume in 64-bit shifted by vertex 0 (matches `buildings.py`)."""
    v0 = vertices[0]
    total = 0.0
    for ia, ib, ic in triangles:
        ax, ay, az = vertices[ia][0] - v0[0], vertices[ia][1] - v0[1], vertices[ia][2] - v0[2]
        bx, by, bz = vertices[ib][0] - v0[0], vertices[ib][1] - v0[1], vertices[ib][2] - v0[2]
        cx, cy, cz = vertices[ic][0] - v0[0], vertices[ic][1] - v0[1], vertices[ic][2] - v0[2]
        total += ax * (by * cz - bz * cy) + ay * (bz * cx - bx * cz) + az * (bx * cy - by * cx)
    return total


def extrude_bridge_polyline(
    points: Sequence[Point3D],
    width_m: float,
    thickness_m: float,
    world: World,
) -> tuple[np.ndarray, np.ndarray] | None:
    """Extrude one snapped 3D polyline into a closed counter-clockwise local mesh.

    Returns `(vertices_f32 (V, 3), triangles_u32 (T, 3))` or None if degenerate (< 2 distinct pts).
    """
    pts = _clean_polyline(points)
    if len(pts) < 2:
        return None
    half_w = width_m * 0.5
    normals = _horizontal_left_normals(pts)

    local_64: list[tuple[float, float, float]] = []
    for (e, n, h), (nx, ny) in zip(pts, normals, strict=True):
        le, ln = e + nx * half_w, n + ny * half_w
        re_, rn = e - nx * half_w, n - ny * half_w
        # Ring order at each station: 0=LT, 1=RT, 2=RB, 3=LB
        local_64.append(world.to_local(le, ln, h))
        local_64.append(world.to_local(re_, rn, h))
        local_64.append(world.to_local(re_, rn, h - thickness_m))
        local_64.append(world.to_local(le, ln, h - thickness_m))

    tris: list[tuple[int, int, int]] = []
    # Start cap (station 0, outward normal backward)
    tris.append((0, 3, 2))
    tris.append((0, 2, 1))
    # Side, top, and bottom quads along each segment i -> i+1
    for i in range(len(pts) - 1):
        a = 4 * i
        b = 4 * (i + 1)
        # Top face (LT0, RT0, RT1, LT1)
        tris.append((a + 0, a + 1, b + 1))
        tris.append((a + 0, b + 1, b + 0))
        # Bottom face (LB0, LB1, RB1, RB0)
        tris.append((a + 3, b + 3, b + 2))
        tris.append((a + 3, b + 2, a + 2))
        # Left face (LT0, LT1, LB1, LB0)
        tris.append((a + 0, b + 0, b + 3))
        tris.append((a + 0, b + 3, a + 3))
        # Right face (RT0, RB0, RB1, RT1)
        tris.append((a + 1, a + 2, b + 2))
        tris.append((a + 1, b + 2, b + 1))
    # End cap (last station, outward normal forward)
    last = 4 * (len(pts) - 1)
    tris.append((last + 0, last + 1, last + 2))
    tris.append((last + 0, last + 2, last + 3))

    vol = _signed_volume_64(local_64, tris)
    if vol == 0.0:
        return None
    if vol < 0.0:
        tris = [(a, c, b) for a, b, c in tris]

    verts = np.asarray(local_64, dtype=np.float32)
    indices = np.asarray(tris, dtype=np.uint32)
    return verts, indices


def pack_chunk(meshes: Sequence[tuple[np.ndarray, np.ndarray]]) -> tuple[bytes, int, int]:
    """Pack `(vertices_f32, triangles_u32)` solids into `mesh-f32-u32-le` bytes."""
    vertex_parts: list[np.ndarray] = []
    index_parts: list[np.ndarray] = []
    offset = 0
    for verts, tris in meshes:
        if offset + len(verts) > MAX_INDEX:
            raise BridgesError("bridge chunk exceeds uint32 vertex index limit")
        vertex_parts.append(np.ascontiguousarray(verts, dtype="<f4"))
        index_parts.append(np.ascontiguousarray(tris.astype("<u4") + np.uint32(offset)))
        offset += len(verts)
    if not vertex_parts:
        return b"", 0, 0
    all_verts = np.concatenate(vertex_parts, axis=0)
    all_tris = np.concatenate(index_parts, axis=0)
    return all_verts.tobytes() + all_tris.tobytes(), len(all_verts), len(all_tris)


# --------------------------------------------------------------------------- TLM reading


def _feature_parts_3d(feature, layer: str, uuid: str) -> list[list[Point3D]]:
    """Extract snapped 3D polylines from one fiona feature or synthetic feature dict."""
    if isinstance(feature, dict):
        geom = feature.get("geometry")
        kind = geom.get("type") if isinstance(geom, dict) else None
        coords = geom.get("coordinates") if isinstance(geom, dict) else None
    else:
        geom = feature.geometry
        kind = geom.type if geom is not None else None
        coords = geom.coordinates if geom is not None else None
    if kind == "LineString":
        parts = [coords]
    elif kind == "MultiLineString":
        parts = list(coords)
    else:
        raise BridgesError(
            f"{layer} {uuid}: expected LineString or MultiLineString, found {kind!r}"
        )
    out: list[list[Point3D]] = []
    for part in parts:
        if not part:
            continue
        out.append([snap_point(pt, f"{layer} {uuid}") for pt in part])
    return out


def read_tlm_bridges(zip_path: Path, box: Box) -> list[dict]:
    """Read 3D bridge features from the locked `swisstlm3d` FileGDB zip intersecting `box`."""
    import fiona

    with zipfile.ZipFile(zip_path) as zf:
        gdb_names = sorted(
            {
                parts[0]
                for n in zf.namelist()
                for parts in (n.replace("\\", "/").split("/"),)
                if len(parts) > 1 and parts[0].lower().endswith(".gdb")
            }
        )
        if len(gdb_names) != 1:
            raise BridgesError(
                f"{zip_path}: expected one .gdb folder inside swisstlm3d zip, found {gdb_names!r}"
            )
        gdb = gdb_names[0]

    vsi = f"/vsizip/{zip_path.resolve().as_posix()}/{gdb}"
    bbox = (
        box[0] - PREFILTER_M,
        box[2] - PREFILTER_M,
        box[1] + PREFILTER_M,
        box[3] + PREFILTER_M,
    )
    available = set(fiona.listlayers(vsi))
    features: list[dict] = []
    for layer in (STRASSE, EISENBAHN):
        if layer not in available:
            raise BridgesError(f"{zip_path}: missing required layer {layer}")
        allowed_kb = BRIDGE_KUNSTBAUTE_BY_LAYER.get(layer, frozenset())
        with fiona.open(vsi, layer=layer) as src:
            for feat in src.filter(bbox=bbox):
                props = feat.properties
                kb = props.get("KUNSTBAUTE")
                if type(kb) is not int or kb not in allowed_kb:
                    continue
                uuid = props.get("UUID")
                if not isinstance(uuid, str) or not uuid:
                    raise BridgesError(f"{layer}: bridge feature without UUID")
                attrs: dict[str, int] = {"KUNSTBAUTE": kb}
                obj = props.get("OBJEKTART")
                if type(obj) is int:
                    attrs["OBJEKTART"] = obj
                if layer == EISENBAHN:
                    sp = props.get("ANZAHL_SPUREN")
                    if type(sp) is int:
                        attrs["ANZAHL_SPUREN"] = sp
                if _bridge_width_and_thickness(layer, attrs) is None:
                    continue
                parts = _feature_parts_3d(feat, layer, uuid)
                if not parts:
                    continue
                features.append(
                    {
                        "layer": layer,
                        "uuid": uuid,
                        "attributes": attrs,
                        "parts": parts,
                    }
                )
    features.sort(key=lambda f: (f["layer"], f["uuid"]))
    return features


def build_bridge_chunks(
    features: Sequence[dict],
    box: Box,
    world: World,
) -> list[dict]:
    """Select bridges whose bounding-box centre lies in `box` and pack deterministic 1 km chunks."""
    e_min, e_max, n_min, n_max = box
    seen_uuids: set[tuple[str, str]] = set()
    by_tile: dict[str, list[tuple[str, str, list[tuple[np.ndarray, np.ndarray]]]]] = {}

    for feat in sorted(features, key=lambda f: (f["layer"], f["uuid"])):
        layer = feat["layer"]
        uuid = feat["uuid"]
        key = (layer, uuid)
        if key in seen_uuids:
            raise BridgesError(f"{layer}: duplicate bridge UUID {uuid}")
        seen_uuids.add(key)

        dims = _bridge_width_and_thickness(layer, feat["attributes"])
        if dims is None:
            continue
        width_m, thickness_m = dims

        parts = feat["parts"]
        all_pts = [pt for part in parts for pt in part]
        if not all_pts:
            continue
        ce = (min(p[0] for p in all_pts) + max(p[0] for p in all_pts)) * 0.5
        cn = (min(p[1] for p in all_pts) + max(p[1] for p in all_pts)) * 0.5
        if not (e_min <= ce < e_max and n_min <= cn < n_max):
            continue

        solids: list[tuple[np.ndarray, np.ndarray]] = []
        for part in parts:
            mesh = extrude_bridge_polyline(part, width_m, thickness_m, world)
            if mesh is not None:
                solids.append(mesh)
        if not solids:
            continue

        tile = f"{math.floor(ce / TILE_M)}-{math.floor(cn / TILE_M)}"
        by_tile.setdefault(tile, []).append((layer, uuid, solids))

    chunks: list[dict] = []
    for tile in sorted(by_tile):
        items = by_tile[tile]
        flat_solids = [solid for _, _, solids in items for solid in solids]
        data, vcount, tcount = pack_chunk(flat_solids)
        if not data:
            continue
        chunks.append(
            {
                "tile": tile,
                "bridges": len(items),
                "vertices": vcount,
                "triangles": tcount,
                "data": data,
                "sha256": hashlib.sha256(data).hexdigest(),
            }
        )
    return chunks


# --------------------------------------------------------------------------- step & inspection


def _tlm_source(datasets: dict, lock_entry: dict) -> dict:
    ds = datasets[DATASET]
    return {
        "attribution": ds["attribution"],
        "collection": ds["collection"],
        "dataset": DATASET,
        "edition": lock_entry["edition"],
        "file": lock_entry["file"],
        "sha256": lock_entry["sha256"],
    }


def _verify_raw_tlm(raw_root: Path, datasets: dict, lock_entry: dict) -> Path:
    ds = datasets[DATASET]
    folder = Path(raw_root) / DATASET / ds["edition"]
    prov_path = folder / PROVENANCE
    if not prov_path.is_file():
        raise BridgesError(
            f"{prov_path}: swisstlm3d has not been downloaded: run `{DOWNLOAD_COMMAND}`"
        )
    try:
        prov = json.loads(prov_path.read_bytes().decode("utf-8"))
    except (OSError, UnicodeDecodeError, ValueError) as exc:
        raise BridgesError(f"{prov_path}: cannot read provenance: {exc}") from exc
    if not isinstance(prov, dict):
        raise BridgesError(
            f"{prov_path}: provenance must be a JSON object; run `{DOWNLOAD_COMMAND}`"
        )
    wanted = {
        "dataset": DATASET,
        "collection": ds["collection"],
        "edition": lock_entry["edition"],
        "file": lock_entry["file"],
        "sha256": lock_entry["sha256"],
    }
    for key, value in wanted.items():
        found = prov.get(key)
        if isinstance(found, str) and key == "sha256":
            found = found.lower()
        if found != value:
            raise BridgesError(
                f"{prov_path}: lists {key} {prov.get(key)!r}, config and lock ask for {value!r}; "
                f"run `{DOWNLOAD_COMMAND}`"
            )
    size_bytes = prov.get("size_bytes")
    if type(size_bytes) is not int or size_bytes < 1:
        raise BridgesError(
            f"{prov_path}: size_bytes {size_bytes!r} is not a positive integer; "
            f"run `{DOWNLOAD_COMMAND}`"
        )
    zip_path = folder / lock_entry["file"]
    if not zip_path.is_file():
        raise BridgesError(f"{zip_path}: missing swisstlm3d zip; run `{DOWNLOAD_COMMAND}`")
    if zip_path.stat().st_size != size_bytes:
        raise BridgesError(f"{zip_path}: size does not match provenance; run `{DOWNLOAD_COMMAND}`")
    h = hashlib.sha256()
    with zip_path.open("rb") as fh:
        for block in iter(lambda: fh.read(1 << 20), b""):
            h.update(block)
    if h.hexdigest() != lock_entry["sha256"]:
        raise BridgesError(f"{zip_path}: SHA-256 mismatch; run `{DOWNLOAD_COMMAND}`")
    return zip_path


def write_bridges(
    out_dir: Path | str,
    area: str,
    chunks: Sequence[dict],
    box: Box,
    world_sha256: str,
    source: dict,
) -> dict:
    """Write `bridges/<tile>.bin` chunks and `bridges/<area>.json` atomically."""
    out = Path(out_dir) / "bridges"
    out.mkdir(parents=True, exist_ok=True)
    written: set[str] = set()
    chunk_meta: list[dict] = []
    for chunk in chunks:
        name = f"{chunk['tile']}.bin"
        target = out / name
        part = out / f"{name}.{os.getpid()}.part"
        part.write_bytes(chunk["data"])
        os.replace(part, target)
        written.add(name)
        chunk_meta.append(
            {
                "bridges": chunk["bridges"],
                "file": f"bridges/{name}",
                "sha256": chunk["sha256"],
                "tile": chunk["tile"],
                "triangles": chunk["triangles"],
                "vertices": chunk["vertices"],
            }
        )
    block = {
        "area": area,
        "chunks": chunk_meta,
        "format": FORMAT,
        "lv95_box": {
            "e_max": float(box[1]),
            "e_min": float(box[0]),
            "n_max": float(box[3]),
            "n_min": float(box[2]),
        },
        "source": source,
        "world_sha256": world_sha256,
    }
    desc_path = out / f"{area}.json"
    desc_part = out / f"{area}.json.{os.getpid()}.part"
    desc_part.write_bytes(
        (json.dumps(block, indent=2, sort_keys=True, ensure_ascii=False) + "\n").encode("utf-8")
    )
    os.replace(desc_part, desc_path)
    for stale in out.iterdir():
        if stale.suffix == ".bin" and stale.name not in written or stale.suffix == ".part":
            stale.unlink()
    return block


def build_bridges(
    world: World,
    datasets: dict,
    lock: dict,
    bridges_config: dict,
    raw_root: Path | str,
    out_dir: Path | str,
    *,
    progress: Progress | None = None,
) -> dict:
    """Build single-area bridges from locked `swisstlm3d` and verify against `config/bridges.json`."""
    say = progress or (lambda _msg: None)
    raw_world = read_config_bytes(world.path)
    if parse_world(raw_world, world.path) != world:
        raise BridgesError(f"{world.path}: the world config changed while building bridges")
    world_sha256 = hashlib.sha256(raw_world).hexdigest()

    area = configured_area(bridges_config)
    settings = bridges_config["areas"][area]
    problem = world_refusal(BRIDGES_CONFIG_NAME, settings["computed_for"], world_sha256)
    if problem:
        raise BridgesError(f"area {area!r}: {problem}")
    if area not in world.areas:
        raise BridgesError(f"{world.path}: no area named {area!r}")
    fit = fit_problem(lock, datasets, world, area, DATASET)
    if fit:
        raise BridgesError(fit)
    shape = shape_problem(lock)
    if shape:
        raise BridgesError(shape)
    lock_entry = lock["datasets"][DATASET]
    inp = inputs_refusal(BRIDGES_CONFIG_NAME, settings["computed_for"], DATASET, lock_entry)
    if inp:
        raise BridgesError(f"area {area!r}: {inp}")

    zip_path = _verify_raw_tlm(Path(raw_root), datasets, lock_entry)
    box = world.areas[area]
    say(f"reading swisstlm3d bridges for {area}")
    features = read_tlm_bridges(zip_path, box)
    chunks = build_bridge_chunks(features, box, world)

    expected = settings["expected_sha256"]
    if expected is not None:
        actual_map = {c["tile"]: c["sha256"] for c in chunks}
        if actual_map != expected:
            raise BridgesError(
                f"area {area!r}: built bridge chunks {actual_map} do not match "
                f"{BRIDGES_CONFIG_NAME} expected_sha256 {expected}"
            )
    source = _tlm_source(datasets, lock_entry)
    block = write_bridges(out_dir, area, chunks, box, world_sha256, source)
    say(
        f"bridges {area}: {sum(c['bridges'] for c in chunks)} bridges in {len(chunks)} chunks, "
        f"{sum(c['triangles'] for c in chunks)} triangles"
    )
    return block


def built_bridges_block(
    out_dir: Path | str,
    bridges_config: dict,
    world: World,
    world_sha256: str,
    datasets: dict,
    lock: dict,
) -> dict | None:
    """Validate an already-built `bridges/<area>.json` and its chunk files, or return None."""
    area = configured_area(bridges_config)
    out = Path(out_dir)
    desc_path = out / "bridges" / f"{area}.json"
    if not desc_path.is_file():
        return None
    settings = bridges_config["areas"][area]
    problem = world_refusal(BRIDGES_CONFIG_NAME, settings["computed_for"], world_sha256)
    if problem:
        raise BridgesError(f"area {area!r}: {problem}")
    if area not in world.areas:
        raise BridgesError(f"{desc_path}: area {area!r} is not in {world.path}")
    fit = fit_problem(lock, datasets, world, area, DATASET)
    if fit:
        raise BridgesError(fit)
    shape = shape_problem(lock)
    if shape:
        raise BridgesError(shape)
    lock_entry = lock["datasets"][DATASET]
    inp = inputs_refusal(BRIDGES_CONFIG_NAME, settings["computed_for"], DATASET, lock_entry)
    if inp:
        raise BridgesError(f"area {area!r}: {inp}")
    try:
        block = json.loads(desc_path.read_bytes().decode("utf-8"))
    except (OSError, UnicodeDecodeError, ValueError) as exc:
        raise BridgesError(
            f"{desc_path}: cannot read bridges description: {exc}; run `{BRIDGES_COMMAND}`"
        ) from exc
    if not isinstance(block, dict) or set(block) != BLOCK_KEYS:
        raise BridgesError(
            f"{desc_path}: keys must be {sorted(BLOCK_KEYS)}; run `{BRIDGES_COMMAND}`"
        )
    if block["area"] != area:
        raise BridgesError(
            f"{desc_path}: area {block['area']!r} != {area!r}; run `{BRIDGES_COMMAND}`"
        )
    if block["format"] != FORMAT:
        raise BridgesError(
            f"{desc_path}: format {block['format']!r} != {FORMAT!r}; run `{BRIDGES_COMMAND}`"
        )
    if block["world_sha256"] != world_sha256:
        raise BridgesError(
            f"{desc_path}: world_sha256 {block['world_sha256']} != {world_sha256}; "
            f"run `{BRIDGES_COMMAND}`"
        )
    box = world.areas[area]
    expected_box = {
        "e_min": float(box[0]),
        "e_max": float(box[1]),
        "n_min": float(box[2]),
        "n_max": float(box[3]),
    }
    if block["lv95_box"] != expected_box:
        raise BridgesError(
            f"{desc_path}: lv95_box differs from {world.path}; run `{BRIDGES_COMMAND}`"
        )
    if block["source"] != _tlm_source(datasets, lock_entry):
        raise BridgesError(
            f"{desc_path}: source differs from datasets/lock; run `{BRIDGES_COMMAND}`"
        )

    chunks = block["chunks"]
    if not isinstance(chunks, list):
        raise BridgesError(f"{desc_path}: chunks must be a list; run `{BRIDGES_COMMAND}`")
    seen_tiles: set[str] = set()
    actual_map: dict[str, str] = {}
    for entry in chunks:
        if not isinstance(entry, dict) or set(entry) != CHUNK_KEYS:
            raise BridgesError(
                f"{desc_path}: chunk keys must be {sorted(CHUNK_KEYS)}; run `{BRIDGES_COMMAND}`"
            )
        tile = entry["tile"]
        if not isinstance(tile, str) or not TILE_ID.fullmatch(tile) or tile in seen_tiles:
            raise BridgesError(
                f"{desc_path}: invalid or duplicate chunk tile {tile!r}; run `{BRIDGES_COMMAND}`"
            )
        seen_tiles.add(tile)
        rel = entry["file"]
        if rel != f"bridges/{tile}.bin":
            raise BridgesError(
                f"{desc_path}: unexpected chunk path {rel!r}; run `{BRIDGES_COMMAND}`"
            )
        chunk_path = out / rel
        if not chunk_path.is_file():
            raise BridgesError(f"{chunk_path}: missing bridge chunk; run `{BRIDGES_COMMAND}`")
        raw = chunk_path.read_bytes()
        expected_bytes = entry["vertices"] * VERTEX_BYTES + entry["triangles"] * TRIANGLE_BYTES
        if len(raw) != expected_bytes:
            raise BridgesError(
                f"{chunk_path}: size {len(raw)} != {expected_bytes}; run `{BRIDGES_COMMAND}`"
            )
        digest = hashlib.sha256(raw).hexdigest()
        if digest != entry["sha256"]:
            raise BridgesError(
                f"{chunk_path}: sha256 {digest} != {entry['sha256']}; run `{BRIDGES_COMMAND}`"
            )
        actual_map[tile] = digest

    expected_sha = bridges_config["areas"][area]["expected_sha256"]
    if expected_sha is not None and actual_map != expected_sha:
        raise BridgesError(
            f"{desc_path}: chunks {actual_map} do not match {BRIDGES_CONFIG_NAME} {expected_sha}; "
            f"run `{BRIDGES_COMMAND}`"
        )
    return block


def inspect_bridges_elevation(
    zip_path: Path,
    box: Box,
    dtm_sampler: Callable[[float, float], float | None] | None = None,
) -> dict:
    """Measure real swissTLM3D bridge counts and optional `H_tlm - H_dtm` elevation stats.

    Used on the desktop PC (`python -m mattini bridges --inspect`) to verify Zermatt's
    measured bridge deck heights against swissALTI3D before pinning final release hashes.
    """
    features = read_tlm_bridges(zip_path, box)
    road_count = sum(1 for f in features if f["layer"] == STRASSE)
    rail_count = sum(1 for f in features if f["layer"] == EISENBAHN)
    deltas: list[float] = []
    if dtm_sampler is not None:
        for feat in features:
            for part in feat["parts"]:
                for e, n, h in part:
                    dtm_h = dtm_sampler(e, n)
                    if dtm_h is not None and math.isfinite(dtm_h):
                        deltas.append(h - dtm_h)
    summary: dict[str, object] = {
        "bridges": len(features),
        "road_bridges": road_count,
        "rail_bridges": rail_count,
        "sampled_vertices": len(deltas),
    }
    if deltas:
        arr = np.asarray(deltas, dtype=np.float64)
        summary["delta_min_m"] = float(arr.min())
        summary["delta_median_m"] = float(np.median(arr))
        summary["delta_max_m"] = float(arr.max())
        summary["below_dtm_vertices"] = int(np.sum(arr < -0.5))
    return summary


# Keep unused helper imports explicit for lock verification parity.
_ = (entry_sha256, shape_problem)
