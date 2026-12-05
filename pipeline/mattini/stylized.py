"""Stylized low-poly Zermatt map emitter (`--profile stylized_lowpoly`).

Builds deterministic, flat-shaded world assets from the per-tile source cache
(`<source_root>`) and optional 60 x 50 km surroundings (`<surroundings_dir>`) into
`<out_dir>` for `games/air_zermatt/`:

1. Faceted 3-tier regional terrain chunks (`terrain/r_<e5>_<n5>.bin`, `mesh-rgba-f32-u32-le`):
   - 25 valley tiles (`VALLEY_FLOOR_TILES`) subsampled to `5.0 m` (`200 x 200` cells)
   - Iconic alpine ring + peaks (`ICONIC_ALPINE_TILES`) subsampled to `10.0 m` (`100 x 100` cells)
   - Outer municipality tiles subsampled to `20.0 m` (`50 x 50` cells)
   - Carved riverbeds depressed into terrain & collision grids before mesh generation
   - Bit-identical boundary vertices, 2:1 T-junction edge stitching at `5 m / 10 m` and
     `10 m / 20 m` tier transitions, and downward perimeter skirts so zero cracks occur
   - Per-chunk `10.0 m` (`501 x 501` float32) Jolt `HeightMapShape3D` collision grids
     (`terrain/r_<e5>_<n5>_col.f32`)
   - Per-chunk crisp ground albedo PNGs (`terrain/r_<e5>_<n5>_albedo.png`, `4096x4096` for
     valley regions, `1024x1024` for outer regions) with `.png.import` (`importer="keep"`)
2. Stylized `60 x 50 km` surroundings (`stylized_surroundings.bin`, `mesh-rgba-f32-u32-le`):
   - `50 m` surroundings heights decimated by stride `2` to `100.0 m` facets outside the
     municipality NaN cutout, plus cutout perimeter skirts
3. Classic `v0.2.0` buildings (`buildings/r_<e5>_<n5>.bin`, `mesh-rgba-f32-u32-le`),
   `bridges`, `infrastructure` (sparse `>= 35 m` AGL cable markers), flow-directed
   rivers & lakes (`roads_rivers/r_<e5>_<n5>.bin`, `mesh-water-f32-u32-le`),
   `stylized_trees.bin` (0 glacier trees), and `transit` 3D splines.
4. Deterministic SHA-256 `manifest.json` embedding `config/world.json` (`CLAUDE.md` Hard
   Rules 4 and 5).
"""

from __future__ import annotations

import hashlib
import io
import json
import math
import os
import re
import zipfile
from collections.abc import Callable, Sequence
from concurrent.futures import ProcessPoolExecutor
from dataclasses import dataclass
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw, ImageFilter

from mattini import boundaries, bridges, infrastructure, osm_pistes, stylized_transit, surfaces
from mattini.terrain import OWNER_AXES
from mattini.world import DEFAULT_PATH as WORLD_DEFAULT_PATH
from mattini.world import REPO, World, parse_world, read_config_bytes

SCHEMA = 1
PROFILE = "stylized_lowpoly"
MESH_FORMAT = "mesh-rgba-f32-u32-le"
WATER_MESH_FORMAT = "mesh-water-f32-u32-le"
PISTE_MESH_FORMAT = osm_pistes.PISTE_MESH_FORMAT
PISTE_MARKERS_FORMAT = osm_pistes.PISTE_MARKERS_FORMAT
TREES_FORMAT = "stylized-trees-f32x4-le"
TILE_M = 1000
REGION_KM = 5
VALLEY_SPACING_M = 5.0
ICONIC_SPACING_M = 10.0
OUTER_SPACING_M = 20.0
COLLISION_SIDE = 501
COLLISION_SPACING_M = 10.0
ALBEDO_VALLEY_WIDTH = 4096
ALBEDO_OUTER_WIDTH = 1024
ALBEDO_OUTER_PHOTO_WIDTH = 2048
ALBEDO_IMPORT_BYTES = b'[remap]\n\nimporter="keep"\n'
SURROUNDINGS_STRIDE = 2
SURROUNDINGS_SPACING_M = 100.0
TERRAIN_SKIRT_DROP_M = 15.0
SURROUNDINGS_SKIRT_DROP_M = 40.0
TREE_VALLEY_CELL_M = 24.0
TREE_OUTER_CELL_M = 65.0
TREE_ROOT_EMBED_M = 0.35
TREE_MAX_ELEVATION_M = 2280.0
TREE_MIN_NORMAL_Y = 0.78
TREE_PAD_EXCLUSION_M = 38.0
SETTLEMENT_COBBLE_RADIUS_M = 5.5
SETTLEMENT_GRAVEL_RADIUS_M = 9.5
WATER_BANK_HALO_M = 2.5
RIVER_RIBBON_STEP_M = 5.0
WATER_RIBBON_LIFT_M = 0.28
RIVER_CARVE_BANK_TAPER_M = 2.5
RIVER_MAX_RAPIDS_SLOPE = 0.22
CABLE_MIN_SPAN_M = 140.0
CABLE_MARKER_STEP_M = 180.0
CABLE_DEDUP_RADIUS_M = 24.0
CABLE_MIN_AGL_M = 35.0
DEFAULT_WORKERS = 8

DEFAULT_OUT = REPO / "games" / "air_zermatt" / "assets" / "generated"
DEFAULT_SOURCE_ROOT = REPO / "data" / "source"
DEFAULT_SURROUNDINGS_DIR = REPO / "game" / "assets" / "generated" / "surroundings"
DEFAULT_TLM_ZIP = (
    REPO / "data" / "raw" / "swisstlm3d" / "2026-02" / "swisstlm3d_2026-02_2056_5728.gdb.zip"
)
_AUTO_TLM = object()
_AUTO_OSM_PISTES = object()
_SUMMER_TREE_TINTS = (0.06, 0.14, 0.22, 0.30, 0.38, 0.44)

TILE_ID = re.compile(r"([0-9]+)-([0-9]+)")

# Material byte `a` in `<3f4B` for terrain & buildings, and `a` in `<5f4B` for water
MAT_TERRAIN_MATTE = 0
MAT_TERRAIN_GLACIER = 1
MAT_TERRAIN_WATER = 2
MAT_TERRAIN_ROAD = 3
MAT_WATER_RIVER = 2
MAT_WATER_LAKE = 5

# Settlement mask codes
SETTLEMENT_NONE = 0
SETTLEMENT_GRAVEL = 1
SETTLEMENT_COBBLE = 2

# Cable RGBA signatures emitted by `mattini.infra_cableways`
_CABLEWAY_RGBA = (88, 94, 100, 1)
_POWER_CABLE_RGBA = (92, 98, 104, 1)

VERTEX_DTYPE = np.dtype(
    [
        ("x", "<f4"),
        ("y", "<f4"),
        ("z", "<f4"),
        ("r", "u1"),
        ("g", "u1"),
        ("b", "u1"),
        ("a", "u1"),
    ]
)

WATER_VERTEX_DTYPE = np.dtype(
    [
        ("x", "<f4"),
        ("y", "<f4"),
        ("z", "<f4"),
        ("u_bank", "<f4"),
        ("v_flow_m", "<f4"),
        ("r", "u1"),
        ("g", "u1"),
        ("b", "u1"),
        ("a", "u1"),
    ]
)


def _compute_iconic_alpine_tiles() -> frozenset[str]:
    """10 m iconic alpine tiles: 8-neighbor ring around valley + Matterhorn/Gornergrat/Rothorn/Schwarzsee/Gornergletscher."""
    valley = set(boundaries.VALLEY_FLOOR_TILES)
    iconic: set[str] = set()
    # Mandatory 1-ring around every 5 m valley tile so all 5 m boundaries are 2:1 (5 m <-> 10 m)
    for tile in valley:
        e_km, n_km = (int(p) for p in tile.split("-"))
        for de in (-1, 0, 1):
            for dn in (-1, 0, 1):
                nb = f"{e_km + de}-{n_km + dn}"
                if nb not in valley:
                    iconic.add(nb)
    # Iconic Zermatt massif: Matterhorn, Schwarzsee, Klein Matterhorn, Gornergrat, Rothorn, Gornergletscher
    for e_km in range(2616, 2629):
        for n_km in range(1087, 1098):
            t = f"{e_km}-{n_km}"
            if t not in valley:
                iconic.add(t)
    for n_km in range(1089, 1093):
        t = f"2629-{n_km}"
        if t not in valley:
            iconic.add(t)
    return frozenset(iconic)


ICONIC_ALPINE_TILES: frozenset[str] = _compute_iconic_alpine_tiles()

Progress = Callable[[str], None]


class StylizedError(ValueError):
    """Stylized asset generation failed; the message names the file or reason."""


@dataclass(frozen=True)
class _TileSampled:
    tile: str
    e_km: int
    n_km: int
    spacing_m: float
    heights: np.ndarray  # (side, side) float32
    classes: np.ndarray  # (side, side) uint8
    forest: np.ndarray  # (side, side) bool
    settlement: np.ndarray  # (side, side) uint8 (0=none, 1=gravel, 2=cobble)


# --------------------------------------------------------------------------- shared utilities


def _parse_tile(tile: str) -> tuple[int, int]:
    match = TILE_ID.fullmatch(tile) if isinstance(tile, str) else None
    if match is None:
        raise StylizedError(f"invalid tile id {tile!r}: expected '<e km>-<n km>'")
    return int(match.group(1)), int(match.group(2))


def _region_id(e_km: int, n_km: int) -> str:
    re_km = (e_km // REGION_KM) * REGION_KM
    rn_km = (n_km // REGION_KM) * REGION_KM
    return f"r_{re_km}_{rn_km}"


def _sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _json_bytes(data: dict) -> bytes:
    return (json.dumps(data, indent=2, sort_keys=True, ensure_ascii=False) + "\n").encode("utf-8")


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


def _read_json(path: Path, label: str) -> dict:
    try:
        data = json.loads(path.read_bytes().decode("utf-8"))
    except OSError as exc:
        raise StylizedError(f"{path}: cannot read {label}: {exc}") from exc
    except (UnicodeDecodeError, ValueError) as exc:
        raise StylizedError(f"{path}: {label} is not valid JSON: {exc}") from exc
    if not isinstance(data, dict):
        raise StylizedError(f"{path}: {label} must be a JSON object")
    return data


def _bounds_dict(verts: np.ndarray) -> dict[str, list[float]]:
    if len(verts) == 0:
        return {"min": [0.0, 0.0, 0.0], "max": [0.0, 0.0, 0.0]}
    return {
        "min": [float(verts["x"].min()), float(verts["y"].min()), float(verts["z"].min())],
        "max": [float(verts["x"].max()), float(verts["y"].max()), float(verts["z"].max())],
    }


def _pack_mesh(verts: np.ndarray, tris: np.ndarray) -> bytes:
    v_arr = np.ascontiguousarray(verts, dtype=VERTEX_DTYPE)
    t_arr = np.ascontiguousarray(tris, dtype="<u4")
    return v_arr.tobytes() + t_arr.tobytes()


def _pack_water_mesh(verts: np.ndarray, tris: np.ndarray) -> bytes:
    v_arr = np.ascontiguousarray(verts, dtype=WATER_VERTEX_DTYPE)
    t_arr = np.ascontiguousarray(tris, dtype="<u4")
    return v_arr.tobytes() + t_arr.tobytes()


# --------------------------------------------------------------------------- terrain sampling & color


def _pool_surface_classes(
    classes_img: np.ndarray,
    side: int,
    spacing_m: float,
    cell_m: float,
) -> np.ndarray:
    """Sample surface class at each `(side, side)` terrain vertex with linear feature dilation."""
    h_px, w_px = classes_img.shape
    out = np.zeros((side, side), dtype=np.uint8)
    step_px = spacing_m / cell_m
    lin_r = max(1, round(3.0 / cell_m))
    area_r = max(1, round(1.0 / cell_m))

    rows = np.rint(np.arange(side) * step_px).astype(np.int32)
    cols = np.rint(np.arange(side) * step_px).astype(np.int32)
    rows = np.clip(rows, 0, h_px - 1)
    cols = np.clip(cols, 0, w_px - 1)

    for ri, r_px in enumerate(rows):
        r0_l = max(0, r_px - lin_r)
        r1_l = min(h_px, r_px + lin_r + 1)
        r0_a = max(0, r_px - area_r)
        r1_a = min(h_px, r_px + area_r + 1)
        strip_l = classes_img[r0_l:r1_l, :]
        strip_a = classes_img[r0_a:r1_a, :]
        for ci, c_px in enumerate(cols):
            c0_l = max(0, c_px - lin_r)
            c1_l = min(w_px, c_px + lin_r + 1)
            win_l = strip_l[:, c0_l:c1_l]
            if np.any(win_l == 4):
                out[ri, ci] = 4
                continue
            if np.any(win_l == 2):
                out[ri, ci] = 2
                continue
            if np.any(win_l == 3):
                out[ri, ci] = 3
                continue
            c0_a = max(0, c_px - area_r)
            c1_a = min(w_px, c_px + area_r + 1)
            win_a = strip_a[:, c0_a:c1_a]
            if np.any(win_a == 5):
                out[ri, ci] = 5
            elif np.any(win_a == 1):
                out[ri, ci] = 1
    return out


def _tier_spacing_for_tile(tile: str) -> float:
    if tile in boundaries.VALLEY_FLOOR_TILES:
        return VALLEY_SPACING_M
    if tile in ICONIC_ALPINE_TILES:
        return ICONIC_SPACING_M
    return OUTER_SPACING_M


def _sample_single_tile(args: tuple[str, Path, Path, bool | float, str]) -> _TileSampled:
    tile, source_root, world_path_unused, tier_arg, world_sha256 = args
    del world_path_unused
    e_km, n_km = _parse_tile(tile)
    terrain_dir = source_root / "terrain"
    t_json = _read_json(terrain_dir / f"{tile}.json", f"terrain sidecar {tile}")
    if t_json.get("world_sha256") != world_sha256:
        raise StylizedError(
            f"{terrain_dir / f'{tile}.json'}: world_sha256 {t_json.get('world_sha256')} "
            f"!= {world_sha256}"
        )
    src_cols = int(t_json["columns"])
    src_rows = int(t_json["rows"])
    src_spacing = float(t_json["spacing_m"])
    if src_cols != src_rows or src_cols < 2:
        raise StylizedError(f"{terrain_dir / f'{tile}.json'}: invalid grid {src_cols}x{src_rows}")

    raw_f32 = (terrain_dir / f"{tile}.f32").read_bytes()
    expected_bytes = src_cols * src_rows * 4
    if len(raw_f32) != expected_bytes:
        raise StylizedError(
            f"{terrain_dir / f'{tile}.f32'}: expected {expected_bytes} bytes, found {len(raw_f32)}"
        )
    if _sha256_bytes(raw_f32) != t_json.get("sha256"):
        raise StylizedError(f"{terrain_dir / f'{tile}.f32'}: SHA-256 mismatch against sidecar")

    arr = np.frombuffer(raw_f32, dtype="<f4").reshape(src_rows, src_cols)
    if isinstance(tier_arg, bool):
        target_spacing = VALLEY_SPACING_M if tier_arg else _tier_spacing_for_tile(tile)
    else:
        target_spacing = float(tier_arg)
    stride = round(target_spacing / src_spacing)
    if stride < 1 or (src_cols - 1) % stride != 0:
        raise StylizedError(
            f"{tile}: source spacing {src_spacing} m does not divide {target_spacing} m cleanly"
        )
    heights = np.ascontiguousarray(arr[::stride, ::stride], dtype=np.float32)
    side = heights.shape[0]

    # Surfaces class sampling
    surf_json_path = source_root / "surfaces" / f"{tile}.json"
    if surf_json_path.is_file():
        s_json = _read_json(surf_json_path, f"surfaces sidecar {tile}")
        if s_json.get("world_sha256") != world_sha256:
            raise StylizedError(f"{surf_json_path}: world_sha256 mismatch")
        c_path = source_root / "surfaces" / s_json["classes_file"]
        c_bytes = c_path.read_bytes()
        if _sha256_bytes(c_bytes) != s_json.get("classes_sha256"):
            raise StylizedError(f"{c_path}: SHA-256 mismatch")
        with Image.open(c_path) as img:
            c_img = np.asarray(img.convert("L"), dtype=np.uint8)
        classes = _pool_surface_classes(c_img, side, target_spacing, float(s_json["cell_m"]))
    else:
        classes = np.zeros((side, side), dtype=np.uint8)

    return _TileSampled(
        tile=tile,
        e_km=e_km,
        n_km=n_km,
        spacing_m=target_spacing,
        heights=heights,
        classes=classes,
        forest=np.zeros((side, side), dtype=bool),
        settlement=np.zeros((side, side), dtype=np.uint8),
    )


def _blocked_water_glacier_3x3(classes: np.ndarray) -> np.ndarray:
    """Return boolean mask True where any cell in a 3x3 window is water (2) or glacier (5)."""
    bad = (classes == surfaces.WATER) | (classes == surfaces.GLACIER)
    out = bad.copy()
    out[1:, :] |= bad[:-1, :]
    out[:-1, :] |= bad[1:, :]
    out[:, 1:] |= bad[:, :-1]
    out[:, :-1] |= bad[:, 1:]
    out[1:, 1:] |= bad[:-1, :-1]
    out[1:, :-1] |= bad[:-1, 1:]
    out[:-1, 1:] |= bad[1:, :-1]
    out[:-1, :-1] |= bad[1:, 1:]
    return out


def _barycentric_terrain_y_batch(
    item: _TileSampled, world: World, xs: np.ndarray, zs: np.ndarray
) -> np.ndarray:
    """Vectorized exact triangle elevation on `item`'s stylized mesh at local `(xs, zs)`."""
    x_west, _, z_south = world.to_local(item.e_km * TILE_M, item.n_km * TILE_M, world.height_offset)
    x_east, _, z_north = world.to_local(
        (item.e_km + 1) * TILE_M, (item.n_km + 1) * TILE_M, world.height_offset
    )
    min_x = min(x_west, x_east)
    min_z = min(z_south, z_north)
    side = item.heights.shape[0]
    cells = side - 1
    fx = (xs.astype(np.float64) - min_x) / item.spacing_m
    fz = (zs.astype(np.float64) - min_z) / item.spacing_m
    inside = (fx >= 0.0) & (fx <= float(cells)) & (fz >= 0.0) & (fz <= float(cells))
    c = np.clip(np.floor(fx).astype(np.int32), 0, cells - 1)
    r = np.clip(np.floor(fz).astype(np.int32), 0, cells - 1)
    u = fx - c
    v = fz - r
    h = item.heights
    h_nw = h[r, c].astype(np.float64)
    h_ne = h[r, c + 1].astype(np.float64)
    h_sw = h[r + 1, c].astype(np.float64)
    h_se = h[r + 1, c + 1].astype(np.float64)
    upper = u >= v
    h_interp = np.where(
        upper,
        h_nw + u * (h_ne - h_nw) + v * (h_se - h_ne),
        h_nw + v * (h_sw - h_nw) + u * (h_se - h_sw),
    )
    y_snapped = (h_interp - world.height_offset).astype(np.float32)
    return np.where(inside, y_snapped, np.nan)


def _read_raw_surface_classes(
    source_root: Path, tile: str, world_sha256: str
) -> tuple[np.ndarray, float] | None:
    """Read full-resolution `surfaces/<tile>_classes.png` and `cell_m` when present."""
    surf_json_path = source_root / "surfaces" / f"{tile}.json"
    if not surf_json_path.is_file():
        return None
    s_json = _read_json(surf_json_path, f"surfaces sidecar {tile}")
    if s_json.get("world_sha256") != world_sha256:
        raise StylizedError(f"{surf_json_path}: world_sha256 mismatch")
    c_path = source_root / "surfaces" / s_json["classes_file"]
    with Image.open(c_path) as img:
        c_img = np.asarray(img.convert("L"), dtype=np.uint8)
    return c_img, float(s_json["cell_m"])


def _filter_tree_points(
    pts: np.ndarray,
    item: _TileSampled,
    world: World,
    ny: np.ndarray,
    blocked_3x3: np.ndarray,
    pad_xz: Sequence[tuple[float, float]],
    raw_surfaces: tuple[np.ndarray, float] | None = None,
) -> tuple[np.ndarray, np.ndarray, np.ndarray, np.ndarray]:
    """Filter candidate trees for treeline, surface class, 0 glacier/water, cobble, cliffs, and pads."""
    x_west, _, z_south = world.to_local(item.e_km * TILE_M, item.n_km * TILE_M, world.height_offset)
    x_east, _, z_north = world.to_local(
        (item.e_km + 1) * TILE_M, (item.n_km + 1) * TILE_M, world.height_offset
    )
    min_x = min(x_west, x_east)
    min_z = min(z_south, z_north)
    side = item.heights.shape[0]
    tx = pts[:, 0].astype(np.float64)
    ty = pts[:, 1].astype(np.float32)
    tz = pts[:, 2].astype(np.float64)

    col = np.clip(np.rint((tx - min_x) / item.spacing_m).astype(np.int32), 0, side - 1)
    row = np.clip(np.rint((tz - min_z) / item.spacing_m).astype(np.int32), 0, side - 1)
    snapped_y = _barycentric_terrain_y_batch(item, world, tx, tz)
    y_out = np.where(np.isfinite(snapped_y), snapped_y - TREE_ROOT_EMBED_M, ty)

    valid = (
        (y_out <= TREE_MAX_ELEVATION_M)
        & (item.classes[row, col] == 0)
        & (~blocked_3x3[row, col])
        & (item.settlement[row, col] != SETTLEMENT_COBBLE)
        & (ny[row, col] >= TREE_MIN_NORMAL_Y)
    )
    if raw_surfaces is not None and np.any(valid):
        c_img, cell_m = raw_surfaces
        h_px, w_px = c_img.shape
        e_coords = world.origin_e + tx
        n_coords = world.origin_n - tz
        px_c = np.clip(np.floor((e_coords - item.e_km * TILE_M) / cell_m).astype(np.int32), 0, w_px - 1)
        px_r = np.clip(np.floor(((item.n_km + 1) * TILE_M - n_coords) / cell_m).astype(np.int32), 0, h_px - 1)
        glac_r = max(1, round(4.0 / cell_m))
        wat_r = max(1, round(2.0 / cell_m))
        for idx in np.flatnonzero(valid):
            rr = int(px_r[idx])
            cc = int(px_c[idx])
            if int(c_img[rr, cc]) != 0:
                valid[idx] = False
                continue
            r0g, r1g = max(0, rr - glac_r), min(h_px, rr + glac_r + 1)
            c0g, c1g = max(0, cc - glac_r), min(w_px, cc + glac_r + 1)
            if np.any(c_img[r0g:r1g, c0g:c1g] == surfaces.GLACIER):
                valid[idx] = False
                continue
            r0w, r1w = max(0, rr - wat_r), min(h_px, rr + wat_r + 1)
            c0w, c1w = max(0, cc - wat_r), min(w_px, cc + wat_r + 1)
            if np.any(c_img[r0w:r1w, c0w:c1w] == surfaces.WATER):
                valid[idx] = False

    if pad_xz:
        r2 = TREE_PAD_EXCLUSION_M * TREE_PAD_EXCLUSION_M
        for px, pz in pad_xz:
            dx = tx - px
            dz = tz - pz
            valid &= (dx * dx + dz * dz) >= r2
    return valid, row, col, y_out


def _populate_forest_masks(
    sampled: dict[str, _TileSampled],
    normals_by_tile: dict[str, tuple[np.ndarray, np.ndarray, np.ndarray]],
    blocked_by_tile: dict[str, np.ndarray],
    pad_xz: Sequence[tuple[float, float]],
    source_root: Path,
    world: World,
    world_sha256: str,
) -> dict[str, tuple[np.ndarray, float] | None]:
    """Populate `forest` boolean grid per tile from filtered `<source_root>/trees/<tile>.bin`."""
    raw_surfaces_cache: dict[str, tuple[np.ndarray, float] | None] = {}
    for tile, item in sorted(sampled.items()):
        t_json_path = source_root / "trees" / f"{tile}.json"
        if not t_json_path.is_file():
            continue
        t_json = _read_json(t_json_path, f"trees sidecar {tile}")
        count = int(t_json.get("tree_count", 0))
        if count <= 0:
            continue
        tr_raw = (source_root / "trees" / f"{tile}.bin").read_bytes()
        pts = np.frombuffer(tr_raw, dtype="<f4").reshape(-1, 5)
        raw_surf = _read_raw_surface_classes(source_root, tile, world_sha256)
        raw_surfaces_cache[tile] = raw_surf
        ny = normals_by_tile[tile][1]
        blocked = blocked_by_tile[tile]
        valid, row, col, _ = _filter_tree_points(
            pts, item, world, ny, blocked, pad_xz, raw_surfaces=raw_surf
        )
        if not np.any(valid):
            continue
        item.forest[row[valid], col[valid]] = True
        # Dilate 1 cell so forest floor feels continuous under canopies, then clamp out hazards
        f_orig = item.forest.copy()
        item.forest[1:, :] |= f_orig[:-1, :]
        item.forest[:-1, :] |= f_orig[1:, :]
        item.forest[:, 1:] |= f_orig[:, :-1]
        item.forest[:, :-1] |= f_orig[:, 1:]
        item.forest[:, :] &= (
            (item.classes == 0)
            & (~blocked)
            & (item.settlement == SETTLEMENT_NONE)
            & (ny >= TREE_MIN_NORMAL_Y)
            & ((item.heights - world.height_offset) <= TREE_MAX_ELEVATION_M)
        )
    return raw_surfaces_cache


def _points_in_rings_grid(
    e_coords: np.ndarray, n_coords: np.ndarray, rings: Sequence[np.ndarray]
) -> np.ndarray:
    """Vectorized even-odd point-in-polygon mask over 2D `(e_coords, n_coords)` grid."""
    inside = np.zeros(e_coords.shape, dtype=bool)
    px = e_coords
    py = n_coords
    for ring in rings:
        x1 = ring[:-1, 0]
        y1 = ring[:-1, 1]
        x2 = ring[1:, 0]
        y2 = ring[1:, 1]
        for i in range(len(x1)):
            yi, yj = float(y1[i]), float(y2[i])
            xi, xj = float(x1[i]), float(x2[i])
            across = (yi > py) != (yj > py)
            if not np.any(across):
                continue
            x_int = xi + (py[across] - yi) * (xj - xi) / (yj - yi)
            inside[across] ^= px[across] < x_int
    return inside


def _extract_tlm_areal_polygons(
    zip_path: Path, sampled: dict[str, _TileSampled]
) -> list[tuple[int, tuple[float, float, float, float], tuple[np.ndarray, ...]]]:
    """Read `TLM_VERKEHRSAREAL` and `TLM_NUTZUNGSAREAL` settlement plaza/courtyard rings."""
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
            return []
        gdb = gdb_names[0]

    e_min = min(item.e_km for item in sampled.values()) * TILE_M
    e_max = (max(item.e_km for item in sampled.values()) + 1) * TILE_M
    n_min = min(item.n_km for item in sampled.values()) * TILE_M
    n_max = (max(item.n_km for item in sampled.values()) + 1) * TILE_M
    bbox = (e_min - 20.0, n_min - 20.0, e_max + 20.0, n_max + 20.0)
    vsi = f"/vsizip/{zip_path.resolve().as_posix()}/{gdb}"
    available = set(fiona.listlayers(vsi))

    out: list[tuple[int, tuple[float, float, float, float], tuple[np.ndarray, ...]]] = []
    for layer in (infrastructure.VERKEHRSAREAL, "TLM_NUTZUNGSAREAL"):
        if layer not in available:
            continue
        with fiona.open(vsi, layer=layer) as src:
            for feat in src.filter(bbox=bbox):
                props = feat.properties
                obj = props.get("OBJEKTART")
                if layer == "TLM_NUTZUNGSAREAL":
                    if obj == 16:  # Botanical / glacial parks stay natural green
                        continue
                    zone = SETTLEMENT_COBBLE if obj in (0, 19) else SETTLEMENT_GRAVEL
                else:
                    zone = SETTLEMENT_COBBLE
                geom = feat.geometry
                if geom is None:
                    continue
                polygons = [geom.coordinates] if geom.type == "Polygon" else (
                    list(geom.coordinates) if geom.type == "MultiPolygon" else []
                )
                for poly in polygons:
                    rings: list[np.ndarray] = []
                    for raw_ring in poly:
                        arr = np.asarray(raw_ring, dtype=np.float64)
                        if arr.ndim != 2 or len(arr) < 4:
                            continue
                        pts = np.ascontiguousarray(arr[:, :2])
                        if not np.array_equal(pts[0], pts[-1]):
                            pts = np.vstack([pts, pts[0:1]])
                        rings.append(pts)
                    if not rings:
                        continue
                    outer = rings[0]
                    rbox = (
                        float(outer[:, 0].min()),
                        float(outer[:, 0].max()),
                        float(outer[:, 1].min()),
                        float(outer[:, 1].max()),
                    )
                    out.append((zone, rbox, tuple(rings)))
    return out


def _populate_settlement_masks(
    sampled: dict[str, _TileSampled],
    source_root: Path,
    world: World,
    world_sha256: str,
    tlm_zip: Path | None,
) -> None:
    """Keep `settlement` mask zeroed everywhere (no fake concrete/gravel halos around buildings)."""
    _ = (source_root, world, world_sha256, tlm_zip)
    for item in sampled.values():
        item.settlement.fill(SETTLEMENT_NONE)


def _color_terrain_grid(
    heights: np.ndarray,
    classes: np.ndarray,
    forest: np.ndarray,
    normal_y: np.ndarray,
    e_coords: np.ndarray,
    n_coords: np.ndarray,
    normal_x: np.ndarray | None = None,
    normal_z: np.ndarray | None = None,
    settlement: np.ndarray | None = None,
    *,
    water_bank: np.ndarray | None = None,
    paint_roads_trails: bool = False,
    jitter_cell_m: float = 5.0,
) -> tuple[np.ndarray, np.ndarray, np.ndarray, np.ndarray]:
    """Compute dry inner-Alpine Valais sRGB colors `(r, g, b, a)` for `(R, C)` grid."""
    rows, cols = heights.shape
    r = np.zeros((rows, cols), dtype=np.float32)
    g = np.zeros((rows, cols), dtype=np.float32)
    b = np.zeros((rows, cols), dtype=np.float32)
    mat = np.full((rows, cols), MAT_TERRAIN_MATTE, dtype=np.uint8)

    if jitter_cell_m > 0.0:
        cell_hash = (
            (np.rint(e_coords / jitter_cell_m).astype(np.int64) * 73856093)
            ^ (np.rint(n_coords / jitter_cell_m).astype(np.int64) * 19349663)
        ) & 7
        jitter = cell_hash.astype(np.float32) - 3.5
    else:
        cell_hash = (
            (np.rint(e_coords).astype(np.int64) * 73856093)
            ^ (np.rint(n_coords).astype(np.int64) * 19349663)
        ) & 7
        jitter = np.zeros((rows, cols), dtype=np.float32)

    # Stratified elevation + aspect granite/gneiss shading (cool slate shadow vs sunlit Valais)
    nx = normal_x if normal_x is not None else np.zeros_like(normal_y)
    nz = normal_z if normal_z is not None else np.zeros_like(normal_y)
    sun_aspect = np.clip(nx * 0.55 + nz * 0.83, -1.0, 1.0)
    strata = np.sin(heights.astype(np.float32) * (2.0 * math.pi / 115.0))
    rock_base = 114.0 + 18.0 * sun_aspect + 7.0 * strata
    warm_shift = np.where(sun_aspect >= 0.0, 7.0 * sun_aspect, 8.0 * sun_aspect)
    rock_r = np.clip(rock_base + warm_shift, 56.0, 168.0)
    rock_g = np.clip(rock_base + 2.0 * sun_aspect, 60.0, 164.0)
    rock_b = np.clip(rock_base - warm_shift + 4.0, 66.0, 174.0)

    # 1. Base natural biome (class 0) calibrated to dry inner-Alpine Valais hues
    slope_steep = normal_y < TREE_MIN_NORMAL_Y  # > ~38.7 deg
    slope_cliff = normal_y < 0.65  # > ~49.5 deg

    # Valley floor (< 1850 m): dry Valais summer meadow centered on rgb(84, 118, 64)
    valley = heights < 1850.0
    t_val = np.clip((heights - 1550.0) / 300.0, 0.0, 1.0)
    r = np.where(valley, 80.0 + 14.0 * t_val, r)
    g = np.where(valley, 116.0 + 4.0 * t_val, g)
    b = np.where(valley, 62.0 + 6.0 * t_val, b)

    # Upper alpine summer pasture (1850..2350 m): blends cleanly into rgb(116, 122, 80)
    pasture = (heights >= 1850.0) & (heights < 2350.0)
    t_pas = np.clip((heights - 1850.0) / 500.0, 0.0, 1.0)
    r = np.where(pasture, 94.0 + 24.0 * t_pas, r)
    g = np.where(pasture, 120.0 + 2.0 * t_pas, g)
    b = np.where(pasture, 68.0 + 14.0 * t_pas, b)

    # Dry alpine tundra & mineral scree (2350..2950 m)
    tundra = (heights >= 2350.0) & (heights < 2950.0)
    t_tun = np.clip((heights - 2350.0) / 600.0, 0.0, 1.0)
    r = np.where(tundra, 118.0 + 10.0 * t_tun, r)
    g = np.where(tundra, 122.0 - 2.0 * t_tun, g)
    b = np.where(tundra, 84.0 + 30.0 * t_tun, b)

    # High alpine granite ridges (>= 2950 m) + snow cornices (>= 3050 m)
    high = heights >= 2950.0
    high_snow = (heights >= 3050.0) & (normal_y >= 0.84)
    high_rock = high & ~high_snow
    r = np.where(high_rock, rock_r - 8.0, r)
    g = np.where(high_rock, rock_g - 6.0, g)
    b = np.where(high_rock, rock_b - 2.0, b)
    r = np.where(high_snow, 234.0, r)
    g = np.where(high_snow, 242.0, g)
    b = np.where(high_snow, 250.0, b)
    mat = np.where(high_snow, MAT_TERRAIN_GLACIER, mat)

    # Dry Valais pine-moss & shaded forest floor centered on rgb(46, 72, 46)
    summer_forest = forest & (heights <= TREE_MAX_ELEVATION_M) & ~slope_steep
    moss_dark = summer_forest & ((cell_hash & 1) == 0)
    canopy_green = summer_forest & ~moss_dark
    r = np.where(moss_dark, 42.0, r)
    g = np.where(moss_dark, 66.0, g)
    b = np.where(moss_dark, 42.0, b)
    r = np.where(canopy_green, 50.0, r)
    g = np.where(canopy_green, 78.0, g)
    b = np.where(canopy_green, 50.0, b)

    # Settlement cobble/granite plazas rgb(148, 144, 136) & gravel terraces rgb(134, 130, 120)
    if settlement is not None:
        v_flat = (classes == 0) & (normal_y >= 0.84)
        gravel_m = v_flat & (settlement == SETTLEMENT_GRAVEL)
        cobble_m = v_flat & (settlement == SETTLEMENT_COBBLE)
        r = np.where(gravel_m, 134.0, r)
        g = np.where(gravel_m, 130.0, g)
        b = np.where(gravel_m, 120.0, b)
        r = np.where(cobble_m, 148.0, r)
        g = np.where(cobble_m, 144.0, g)
        b = np.where(cobble_m, 136.0, b)

    # Steep granite cliffs override vegetation & plazas
    cliff_mask = slope_steep & ~high_snow
    cliff_darken = np.where(slope_cliff, -12.0, 0.0)
    r = np.where(cliff_mask, np.clip(rock_r + cliff_darken, 52.0, 170.0), r)
    g = np.where(cliff_mask, np.clip(rock_g + cliff_darken, 56.0, 166.0), g)
    b = np.where(cliff_mask, np.clip(rock_b + cliff_darken, 62.0, 176.0), b)

    # 2. Explicit swissTLM3D surface classes
    # Class 1: Rock / scree with stratified gneiss contrast + snow cornices >= 3050 m
    c1 = classes == surfaces.ROCK
    snow_on_rock = c1 & (heights >= 3050.0) & (normal_y >= 0.86)
    r = np.where(c1 & ~snow_on_rock, rock_r, r)
    g = np.where(c1 & ~snow_on_rock, rock_g, g)
    b = np.where(c1 & ~snow_on_rock, rock_b, b)
    r = np.where(snow_on_rock, 232.0, r)
    g = np.where(snow_on_rock, 241.0, g)
    b = np.where(snow_on_rock, 250.0, b)
    mat = np.where(snow_on_rock, MAT_TERRAIN_GLACIER, mat)

    # Class 5: Glacier / permanent snowfield (crisp white-blue glacial tint)
    c5 = classes == surfaces.GLACIER
    glacier_steep = c5 & (normal_y < 0.80)
    r = np.where(c5, np.where(glacier_steep, 178.0, 226.0), r)
    g = np.where(c5, np.where(glacier_steep, 208.0, 240.0), g)
    b = np.where(c5, np.where(glacier_steep, 236.0, 252.0), b)
    mat = np.where(c5, MAT_TERRAIN_GLACIER, mat)

    # Pale river gravel 2.5 m bank halo around water beds (zero cyan anywhere)
    if water_bank is not None:
        bank_m = water_bank & (classes != surfaces.WATER) & (classes != surfaces.GLACIER)
        if paint_roads_trails:
            bank_m &= (classes != surfaces.ROAD) & (classes != surfaces.PATH)
        r = np.where(bank_m, 124.0, r)
        g = np.where(bank_m, 122.0, g)
        b = np.where(bank_m, 116.0, b)

    # Class 2: Wet dark glacial river-cobble bed rgb(68, 72, 74)
    c2 = classes == surfaces.WATER
    r = np.where(c2, 68.0, r)
    g = np.where(c2, 72.0, g)
    b = np.where(c2, 74.0, b)
    mat = np.where(c2, MAT_TERRAIN_WATER, mat)

    # Crisp roads & hiking trails (used in per-region ground albedo PNGs)
    if paint_roads_trails:
        c3 = classes == surfaces.PATH
        r = np.where(c3, 156.0, r)
        g = np.where(c3, 136.0, g)
        b = np.where(c3, 106.0, b)

        c4 = classes == surfaces.ROAD
        r = np.where(c4, 84.0, r)
        g = np.where(c4, 88.0, g)
        b = np.where(c4, 96.0, b)
        mat = np.where(c4, MAT_TERRAIN_ROAD, mat)

    r_u8 = np.clip(np.rint(r + jitter), 0, 255).astype(np.uint8)
    g_u8 = np.clip(np.rint(g + jitter), 0, 255).astype(np.uint8)
    b_u8 = np.clip(np.rint(b + jitter), 0, 255).astype(np.uint8)
    return r_u8, g_u8, b_u8, mat


def _compute_tile_normals(
    tile: str,
    sampled: dict[str, _TileSampled],
) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
    """Compute central-difference surface normal `(nx, ny, nz)` using adjacent tiles."""
    item = sampled[tile]
    h = item.heights.astype(np.float64)
    side = h.shape[0]
    s = item.spacing_m

    # Pad 1 ring around `h` using neighbor tiles when available
    padded = np.empty((side + 2, side + 2), dtype=np.float64)
    padded[1:-1, 1:-1] = h

    def _neighbor_line(de: int, dn: int, getter: Callable[[np.ndarray], np.ndarray]) -> np.ndarray | None:
        nb = sampled.get(f"{item.e_km + de}-{item.n_km + dn}")
        if nb is None:
            return None
        line = getter(nb.heights.astype(np.float64))
        if len(line) == side:
            return line
        if len(line) == 2 * side - 1:
            return line[::2]
        if 2 * len(line) - 1 == side:
            out = np.empty(side, dtype=np.float64)
            out[::2] = line
            out[1::2] = 0.5 * (line[:-1] + line[1:])
            return out
        return np.interp(
            np.linspace(0.0, 1.0, side), np.linspace(0.0, 1.0, len(line)), line
        )

    north = _neighbor_line(0, 1, lambda nh: nh[-2, :])
    south = _neighbor_line(0, -1, lambda nh: nh[1, :])
    west = _neighbor_line(-1, 0, lambda nh: nh[:, -2])
    east = _neighbor_line(1, 0, lambda nh: nh[:, 1])

    padded[0, 1:-1] = north if north is not None else h[0, :]
    padded[-1, 1:-1] = south if south is not None else h[-1, :]
    padded[1:-1, 0] = west if west is not None else h[:, 0]
    padded[1:-1, -1] = east if east is not None else h[:, -1]
    padded[0, 0] = padded[0, 1]
    padded[0, -1] = padded[0, -2]
    padded[-1, 0] = padded[-1, 1]
    padded[-1, -1] = padded[-1, -2]

    dx_span = np.full((side, side), 2.0 * s, dtype=np.float64)
    dz_span = np.full((side, side), 2.0 * s, dtype=np.float64)
    if north is None:
        dz_span[0, :] = s
    if south is None:
        dz_span[-1, :] = s
    if west is None:
        dx_span[:, 0] = s
    if east is None:
        dx_span[:, -1] = s

    dh_dx = (padded[1:-1, 2:] - padded[1:-1, :-2]) / dx_span
    dh_dz = (padded[2:, 1:-1] - padded[:-2, 1:-1]) / dz_span
    inv_len = 1.0 / np.sqrt(1.0 + dh_dx * dh_dx + dh_dz * dh_dz)
    nx = (-dh_dx * inv_len).astype(np.float32)
    ny = inv_len.astype(np.float32)
    nz = (-dh_dz * inv_len).astype(np.float32)
    return nx, ny, nz


def _compute_tile_normal_y(
    tile: str,
    sampled: dict[str, _TileSampled],
) -> np.ndarray:
    """Compute central-difference surface normal_y using adjacent tiles across borders."""
    return _compute_tile_normals(tile, sampled)[1]


def _world_local_grid(
    world: World, e_coords: np.ndarray, n_coords: np.ndarray, heights: np.ndarray
) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
    """Convert `(e, n, h)` grids through `world.to_local` in 64-bit before float32 rounding."""
    rows, cols = heights.shape
    src = [
        e_coords.astype(np.float64) - world.origin_e,
        n_coords.astype(np.float64) - world.origin_n,
        heights.astype(np.float64) - world.height_offset,
    ]
    axes = [
        (sign * src[idx]).astype(np.float32) for sign, idx in world.mapping
    ]
    return (
        axes[0].reshape(rows, cols),
        axes[1].reshape(rows, cols),
        axes[2].reshape(rows, cols),
    )


def _emit_perimeter_skirts(
    vert_chunks: list[np.ndarray],
    tri_chunks: list[np.ndarray],
    base_offset: int,
    grid_x: np.ndarray,
    grid_y: np.ndarray,
    grid_z: np.ndarray,
    r_u8: np.ndarray,
    g_u8: np.ndarray,
    b_u8: np.ndarray,
    mat: np.ndarray,
    idx_grid: np.ndarray,
    drop_m: float,
    sides: tuple[bool, bool, bool, bool],
) -> int:
    """Emit downward vertical skirts along requested `(north, south, west, east)` edges."""
    rows, cols = grid_x.shape
    edges: list[tuple[np.ndarray, np.ndarray]] = []
    # CCW boundary traversal looking from outside:
    # North (r=0): East -> West
    if sides[0]:
        c_idx = np.arange(cols - 1, -1, -1)
        edges.append((np.zeros(cols, dtype=np.int32), c_idx))
    # South (r=rows-1): West -> East
    if sides[1]:
        c_idx = np.arange(cols, dtype=np.int32)
        edges.append((np.full(cols, rows - 1, dtype=np.int32), c_idx))
    # West (c=0): North -> South
    if sides[2]:
        r_idx = np.arange(rows, dtype=np.int32)
        edges.append((r_idx, np.zeros(rows, dtype=np.int32)))
    # East (c=cols-1): South -> North
    if sides[3]:
        r_idx = np.arange(rows - 1, -1, -1)
        edges.append((r_idx, np.full(rows, cols - 1, dtype=np.int32)))

    offset = base_offset
    for rs, cs in edges:
        n_pts = len(rs)
        if n_pts < 2:
            continue
        bot_v = np.empty(n_pts, dtype=VERTEX_DTYPE)
        bot_v["x"] = grid_x[rs, cs]
        bot_v["y"] = (grid_y[rs, cs].astype(np.float64) - drop_m).astype(np.float32)
        bot_v["z"] = grid_z[rs, cs]
        bot_v["r"] = r_u8[rs, cs]
        bot_v["g"] = g_u8[rs, cs]
        bot_v["b"] = b_u8[rs, cs]
        bot_v["a"] = mat[rs, cs]
        vert_chunks.append(bot_v)

        top_ids = idx_grid[rs, cs]
        bot_ids = offset + np.arange(n_pts, dtype=np.uint32)
        offset += n_pts

        p0 = top_ids[:-1]
        p1 = top_ids[1:]
        b0 = bot_ids[:-1]
        b1 = bot_ids[1:]
        t1 = np.column_stack([p0, b0, b1]).astype(np.uint32)
        t2 = np.column_stack([p0, b1, p1]).astype(np.uint32)
        tri_chunks.append(t1)
        tri_chunks.append(t2)
    return offset


def _srgb_to_linear(srgb: np.ndarray) -> np.ndarray:
    """Convert normalized `[0, 1]` sRGB values to linear RGB."""
    return np.where(srgb <= 0.04045, srgb / 12.92, np.power((srgb + 0.055) / 1.055, 2.4))


def _linear_to_srgb(lin: np.ndarray) -> np.ndarray:
    """Convert linear RGB values to `[0, 1]` sRGB."""
    clipped = np.clip(lin, 0.0, 1.0)
    return np.where(
        clipped <= 0.0031308,
        clipped * 12.92,
        1.055 * np.power(clipped, 1.0 / 2.4) - 0.055,
    )


def _apply_capture_shadow_lift(rgb_u8: np.ndarray, shadow_mask: np.ndarray) -> np.ndarray:
    """Lift baked SWISSIMAGE capture shadows in linear RGB and return sRGB uint8."""
    srgb = rgb_u8.astype(np.float32) / 255.0
    lin = _srgb_to_linear(srgb)
    lin = np.clip(lin * (1.0 + 1.80 * shadow_mask[..., None]), 0.0, 1.0)
    lifted = _linear_to_srgb(lin)
    return np.clip(np.rint(lifted * 255.0), 0, 255).astype(np.uint8)


def _box_sum_2d(arr: np.ndarray, radius: int) -> np.ndarray:
    """Exact 2D zero-padded box sum over `(2*radius+1)^2` window for `(H, W, C)` float32."""
    h, w, _ = arr.shape
    k = 2 * radius + 1
    padded = np.pad(arr, ((radius, radius), (radius, radius), (0, 0)), mode="constant")
    cs = np.cumsum(padded, axis=0, dtype=np.float64)
    cs = np.pad(cs, ((1, 0), (0, 0), (0, 0)), mode="constant")
    vsum = cs[k : k + h] - cs[:h]
    cs2 = np.cumsum(vsum, axis=1, dtype=np.float64)
    cs2 = np.pad(cs2, ((0, 0), (1, 0), (0, 0)), mode="constant")
    return (cs2[:, k : k + w] - cs2[:, :w]).astype(np.float32)


def _sample_satellite_rgb_grid(
    sat_rgb: np.ndarray,
    e_vec: np.ndarray,
    n_vec: np.ndarray,
    e_min: float,
    e_max: float,
    n_min: float,
    n_max: float,
) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
    """Bilinearly sample `(H, W, 3)` RGB image at 1D LV95 axes `e_vec` and `n_vec`."""
    sh, sw, _ = sat_rgb.shape
    cell_e = (e_max - e_min) / float(sw)
    cell_n = (n_max - n_min) / float(sh)
    fx = np.clip((e_vec - e_min) / cell_e - 0.5, 0.0, float(sw - 1))
    fz = np.clip((n_max - n_vec) / cell_n - 0.5, 0.0, float(sh - 1))
    r = np.clip(
        np.rint(_bilinear_sample_grid(sat_rgb[:, :, 0].astype(np.float32), fx, fz)), 0, 255
    ).astype(np.uint8)
    g = np.clip(
        np.rint(_bilinear_sample_grid(sat_rgb[:, :, 1].astype(np.float32), fx, fz)), 0, 255
    ).astype(np.uint8)
    b = np.clip(
        np.rint(_bilinear_sample_grid(sat_rgb[:, :, 2].astype(np.float32), fx, fz)), 0, 255
    ).astype(np.uint8)
    return r, g, b


def _sample_satellite_rgb_points(
    sat_rgb: np.ndarray,
    e_pts: np.ndarray,
    n_pts: np.ndarray,
    e_min: float,
    e_max: float,
    n_min: float,
    n_max: float,
) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
    """Bilinearly sample `(H, W, 3)` RGB image at 1D arrays of `(e_pts, n_pts)` coordinates."""
    sh, sw, _ = sat_rgb.shape
    cell_e = (e_max - e_min) / float(sw)
    cell_n = (n_max - n_min) / float(sh)
    fx = np.clip((e_pts - e_min) / cell_e - 0.5, 0.0, float(sw - 1))
    fz = np.clip((n_max - n_pts) / cell_n - 0.5, 0.0, float(sh - 1))
    c0 = np.floor(fx).astype(np.int32)
    r0 = np.floor(fz).astype(np.int32)
    c1 = np.minimum(c0 + 1, sw - 1)
    r1 = np.minimum(r0 + 1, sh - 1)
    tc = (fx - c0)[:, None]
    tr = (fz - r0)[:, None]
    rgb = (
        sat_rgb[r0, c0].astype(np.float32) * (1.0 - tr) * (1.0 - tc)
        + sat_rgb[r0, c1].astype(np.float32) * (1.0 - tr) * tc
        + sat_rgb[r1, c0].astype(np.float32) * tr * (1.0 - tc)
        + sat_rgb[r1, c1].astype(np.float32) * tr * tc
    )
    out = np.clip(np.rint(rgb), 0, 255).astype(np.uint8)
    return out[:, 0], out[:, 1], out[:, 2]


def _paint_tile_from_satellite_photo(
    tile: str,
    source_root: Path,
    world: World,
    world_sha256: str,
    out_side: int = 1000,
) -> np.ndarray | None:
    """Paint `out_side x out_side` RGB ground texture from cached SWISSIMAGE photo + shadow lift + roof inpainting."""
    photo_jpg = source_root / "photo" / f"{tile}.jpg"
    photo_json = source_root / "photo" / f"{tile}.json"
    if not photo_jpg.is_file() or not photo_json.is_file():
        return None
    p_meta = _read_json(photo_json, f"photo sidecar {tile}")
    if p_meta.get("world_sha256") != world_sha256:
        raise StylizedError(f"{photo_json}: world_sha256 mismatch")

    work_side = 1000
    with Image.open(photo_jpg) as im:
        photo_1k = im.convert("RGB").resize((work_side, work_side), Image.Resampling.BOX)
    photo_arr = np.asarray(photo_1k, dtype=np.uint8)

    # Lift baked SWISSIMAGE capture shadows in linear RGB
    shadow_png = source_root / "shadows" / f"{tile}.png"
    if shadow_png.is_file():
        shadow_json = source_root / "shadows" / f"{tile}.json"
        if shadow_json.is_file():
            s_meta = _read_json(shadow_json, f"shadows sidecar {tile}")
            if s_meta.get("world_sha256") != world_sha256:
                raise StylizedError(f"{shadow_json}: world_sha256 mismatch")
        with Image.open(shadow_png) as sh_im:
            sh_1k = sh_im.convert("L").resize((work_side, work_side), Image.Resampling.BOX)
        shadow_mask = np.asarray(sh_1k, dtype=np.float32) / 255.0
        photo_arr = _apply_capture_shadow_lift(photo_arr, shadow_mask)

    # Rasterize building footprints onto 1 m grid and inpaint 2D roof ghosts + cast shadows
    b_dir = source_root / "buildings"
    e_km, n_km = _parse_tile(tile)
    if b_dir.is_dir():
        mask_img = Image.new("L", (work_side, work_side), 0)
        draw = ImageDraw.Draw(mask_img)
        has_tris = False
        for de in (-1, 0, 1):
            for dn in (-1, 0, 1):
                nb_tile = f"{e_km + de}-{n_km + dn}"
                b_json = b_dir / f"{nb_tile}.json"
                b_bin = b_dir / f"{nb_tile}.bin"
                if not b_json.is_file() or not b_bin.is_file():
                    continue
                b_meta = _read_json(b_json, f"buildings sidecar {nb_tile}")
                if b_meta.get("world_sha256") != world_sha256:
                    continue
                vc = int(b_meta.get("vertex_count", 0))
                tc = int(b_meta.get("triangle_count", 0))
                if vc <= 0 or tc <= 0:
                    continue
                raw_b = b_bin.read_bytes()
                xyz = np.frombuffer(raw_b[: vc * 12], dtype="<f4").reshape(vc, 3)
                tris = np.frombuffer(raw_b[vc * 12 :], dtype="<u4").reshape(tc, 3)
                px = (world.origin_e + xyz[:, 0].astype(np.float64)) - e_km * TILE_M
                py = (n_km + 1) * TILE_M - (world.origin_n - xyz[:, 2].astype(np.float64))
                pts = np.stack([px, py], axis=-1)[tris]
                in_tile = (
                    (pts[..., 0].max(axis=1) >= -16.0)
                    & (pts[..., 0].min(axis=1) <= work_side + 16.0)
                    & (pts[..., 1].max(axis=1) >= -16.0)
                    & (pts[..., 1].min(axis=1) <= work_side + 16.0)
                )
                area2 = np.abs(
                    (pts[:, 1, 0] - pts[:, 0, 0]) * (pts[:, 2, 1] - pts[:, 0, 1])
                    - (pts[:, 2, 0] - pts[:, 0, 0]) * (pts[:, 1, 1] - pts[:, 0, 1])
                )
                pts = pts[in_tile & (area2 > 1e-3)]
                if len(pts) > 0:
                    has_tris = True
                    for tri in pts.tolist():
                        draw.polygon([tuple(tri[0]), tuple(tri[1]), tuple(tri[2])], fill=255)
        if has_tris:
            dilated_3m = np.asarray(mask_img.filter(ImageFilter.MaxFilter(7)), dtype=np.uint8) > 0
            near_7m = np.asarray(mask_img.filter(ImageFilter.MaxFilter(15)), dtype=np.uint8) > 0
            luma = (
                0.2126 * photo_arr[..., 0].astype(np.float32)
                + 0.7152 * photo_arr[..., 1].astype(np.float32)
                + 0.0722 * photo_arr[..., 2].astype(np.float32)
            ) / 255.0
            inpaint_mask = dilated_3m | (near_7m & (luma < 0.24))
            valid = ~inpaint_mask
            if np.any(inpaint_mask) and np.any(valid):
                cur_rgb = np.where(valid[..., None], photo_arr.astype(np.float32), 0.0)
                cur_w = valid.astype(np.float32)
                for radius in (3, 7, 15, 31):
                    need = cur_w < 0.5
                    if not np.any(need):
                        break
                    pack = np.concatenate([cur_rgb, cur_w[..., None]], axis=-1)
                    summed = _box_sum_2d(pack, radius)
                    w_sum = summed[..., 3]
                    fill = need & (w_sum > 1e-4)
                    if np.any(fill):
                        cur_rgb[fill] = summed[..., :3][fill] / w_sum[fill, None]
                        cur_w[fill] = 1.0
                still = cur_w < 0.5
                if np.any(still):
                    cur_rgb[still] = photo_arr[valid].mean(axis=0)
                photo_arr = np.clip(np.rint(cur_rgb), 0, 255).astype(np.uint8)

    # Lift dark tree-canopy shadow speckles toward 9 m local neighborhood + light painterly blur
    painted_img = Image.fromarray(photo_arr, mode="RGB")
    local_bg = np.asarray(painted_img.filter(ImageFilter.BoxBlur(5)), dtype=np.float32)
    arr_f = photo_arr.astype(np.float32)
    luma_px = (0.2126 * arr_f[..., 0] + 0.7152 * arr_f[..., 1] + 0.0722 * arr_f[..., 2]) / 255.0
    luma_bg = (
        0.2126 * local_bg[..., 0] + 0.7152 * local_bg[..., 1] + 0.0722 * local_bg[..., 2]
    ) / 255.0
    darkness = np.clip((luma_bg - luma_px) / np.maximum(luma_bg, 0.08), 0.0, 1.0)
    speckle_t = np.clip((0.28 - luma_px) / 0.28, 0.0, 1.0) * darkness * 0.75
    lifted_arr = np.clip(np.rint(arr_f + (local_bg - arr_f) * speckle_t[..., None]), 0, 255).astype(
        np.uint8
    )
    painted_img = Image.fromarray(lifted_arr, mode="RGB").filter(ImageFilter.GaussianBlur(radius=1.0))
    if out_side != work_side:
        painted_img = painted_img.resize((out_side, out_side), Image.Resampling.BILINEAR)
    return np.asarray(painted_img, dtype=np.uint8)


def _build_tile_mesh_part(
    tile: str,
    sampled: dict[str, _TileSampled],
    normals_by_tile: dict[str, tuple[np.ndarray, np.ndarray, np.ndarray]],
    world: World,
    region_tiles: set[str],
    base_offset: int,
    sat_tiles: dict[str, np.ndarray | None] | None = None,
) -> tuple[np.ndarray, np.ndarray, int]:
    """Build vertices & CCW-outward triangles for one terrain tile inside a regional chunk."""
    item = sampled[tile]
    side = item.heights.shape[0]
    cells = side - 1
    s = item.spacing_m

    e_vec = item.e_km * TILE_M + np.arange(side, dtype=np.float64) * s
    n_vec = (item.n_km + 1) * TILE_M - np.arange(side, dtype=np.float64) * s
    e_coords, n_coords = np.meshgrid(e_vec, n_vec)

    nx, ny, nz = normals_by_tile[tile]
    r_u8, g_u8, b_u8, mat = _color_terrain_grid(
        item.heights, item.classes, item.forest, ny, e_coords, n_coords, nx, nz, item.settlement
    )
    sat_rgb = sat_tiles.get(tile) if sat_tiles is not None else None
    if sat_rgb is not None:
        sr, sg, sb = _sample_satellite_rgb_grid(
            sat_rgb,
            e_vec,
            n_vec,
            float(item.e_km * TILE_M),
            float((item.e_km + 1) * TILE_M),
            float(item.n_km * TILE_M),
            float((item.n_km + 1) * TILE_M),
        )
        c2 = item.classes == surfaces.WATER
        r_u8 = np.where(c2, np.uint8(68), sr)
        g_u8 = np.where(c2, np.uint8(72), sg)
        b_u8 = np.where(c2, np.uint8(74), sb)
    gx, gy, gz = _world_local_grid(world, e_coords, n_coords, item.heights)

    base_v = np.empty(side * side, dtype=VERTEX_DTYPE)
    base_v["x"] = gx.ravel()
    base_v["y"] = gy.ravel()
    base_v["z"] = gz.ravel()
    base_v["r"] = r_u8.ravel()
    base_v["g"] = g_u8.ravel()
    base_v["b"] = b_u8.ravel()
    base_v["a"] = mat.ravel()

    vert_chunks = [base_v]
    tri_chunks: list[np.ndarray] = []
    idx_grid = (base_offset + np.arange(side * side, dtype=np.uint32)).reshape(side, side)
    offset = base_offset + side * side

    # Check if this tile borders a 2x finer tile (e.g. 10 m <-> 5 m, or 20 m <-> 10 m) for T-junction stitching
    nb_n = sampled.get(f"{item.e_km}-{item.n_km + 1}")
    nb_s = sampled.get(f"{item.e_km}-{item.n_km - 1}")
    nb_w = sampled.get(f"{item.e_km - 1}-{item.n_km}")
    nb_e = sampled.get(f"{item.e_km + 1}-{item.n_km}")

    for nb_label, nb in (("N", nb_n), ("S", nb_s), ("W", nb_w), ("E", nb_e)):
        if (
            nb is not None
            and item.spacing_m > nb.spacing_m
            and not math.isclose(item.spacing_m, 2.0 * nb.spacing_m)
        ):
            raise StylizedError(
                f"{tile}: {nb_label} neighbor {nb.tile} spacing {nb.spacing_m} m "
                f"is not exact 2:1 with {item.spacing_m} m"
            )

    stitch_n = nb_n is not None and math.isclose(item.spacing_m, 2.0 * nb_n.spacing_m)
    stitch_s = nb_s is not None and math.isclose(item.spacing_m, 2.0 * nb_s.spacing_m)
    stitch_w = nb_w is not None and math.isclose(item.spacing_m, 2.0 * nb_w.spacing_m)
    stitch_e = nb_e is not None and math.isclose(item.spacing_m, 2.0 * nb_e.spacing_m)

    mid_n_ids: np.ndarray | None = None
    mid_s_ids: np.ndarray | None = None
    mid_w_ids: np.ndarray | None = None
    mid_e_ids: np.ndarray | None = None

    def _add_edge_midpoints(
        nb_item: _TileSampled, edge_type: str
    ) -> np.ndarray:
        nonlocal offset
        nb_nx, nb_ny, nb_nz = normals_by_tile[nb_item.tile]
        if edge_type == "N":
            h_mid = nb_item.heights[-1, 1::2]
            e_m = item.e_km * TILE_M + (np.arange(cells, dtype=np.float64) + 0.5) * s
            n_m = np.full(cells, float((item.n_km + 1) * TILE_M), dtype=np.float64)
            c_m = nb_item.classes[-1, 1::2]
            f_m = nb_item.forest[-1, 1::2]
            v_m = nb_item.settlement[-1, 1::2]
            nx_m, ny_m, nz_m = nb_nx[-1, 1::2], nb_ny[-1, 1::2], nb_nz[-1, 1::2]
        elif edge_type == "S":
            h_mid = nb_item.heights[0, 1::2]
            e_m = item.e_km * TILE_M + (np.arange(cells, dtype=np.float64) + 0.5) * s
            n_m = np.full(cells, float(item.n_km * TILE_M), dtype=np.float64)
            c_m = nb_item.classes[0, 1::2]
            f_m = nb_item.forest[0, 1::2]
            v_m = nb_item.settlement[0, 1::2]
            nx_m, ny_m, nz_m = nb_nx[0, 1::2], nb_ny[0, 1::2], nb_nz[0, 1::2]
        elif edge_type == "W":
            h_mid = nb_item.heights[1::2, -1]
            e_m = np.full(cells, float(item.e_km * TILE_M), dtype=np.float64)
            n_m = (item.n_km + 1) * TILE_M - (np.arange(cells, dtype=np.float64) + 0.5) * s
            c_m = nb_item.classes[1::2, -1]
            f_m = nb_item.forest[1::2, -1]
            v_m = nb_item.settlement[1::2, -1]
            nx_m, ny_m, nz_m = nb_nx[1::2, -1], nb_ny[1::2, -1], nb_nz[1::2, -1]
        else:
            h_mid = nb_item.heights[1::2, 0]
            e_m = np.full(cells, float((item.e_km + 1) * TILE_M), dtype=np.float64)
            n_m = (item.n_km + 1) * TILE_M - (np.arange(cells, dtype=np.float64) + 0.5) * s
            c_m = nb_item.classes[1::2, 0]
            f_m = nb_item.forest[1::2, 0]
            v_m = nb_item.settlement[1::2, 0]
            nx_m, ny_m, nz_m = nb_nx[1::2, 0], nb_ny[1::2, 0], nb_nz[1::2, 0]

        rm, gm, bm, mm = _color_terrain_grid(
            h_mid[None, :],
            c_m[None, :],
            f_m[None, :],
            ny_m[None, :],
            e_m[None, :],
            n_m[None, :],
            nx_m[None, :],
            nz_m[None, :],
            v_m[None, :],
        )
        nb_sat = sat_tiles.get(nb_item.tile) if sat_tiles is not None else None
        if nb_sat is not None:
            srm, sgm, sbm = _sample_satellite_rgb_points(
                nb_sat,
                e_m,
                n_m,
                float(nb_item.e_km * TILE_M),
                float((nb_item.e_km + 1) * TILE_M),
                float(nb_item.n_km * TILE_M),
                float((nb_item.n_km + 1) * TILE_M),
            )
            c2_m = c_m == surfaces.WATER
            rm = np.where(c2_m, np.uint8(68), srm)[None, :]
            gm = np.where(c2_m, np.uint8(72), sgm)[None, :]
            bm = np.where(c2_m, np.uint8(74), sbm)[None, :]
        mx, my, mz = _world_local_grid(world, e_m[None, :], n_m[None, :], h_mid[None, :])
        ev = np.empty(cells, dtype=VERTEX_DTYPE)
        ev["x"] = mx.ravel()
        ev["y"] = my.ravel()
        ev["z"] = mz.ravel()
        ev["r"] = rm.ravel()
        ev["g"] = gm.ravel()
        ev["b"] = bm.ravel()
        ev["a"] = mm.ravel()
        vert_chunks.append(ev)
        ids = offset + np.arange(cells, dtype=np.uint32)
        offset += cells
        return ids

    if stitch_n and nb_n is not None:
        mid_n_ids = _add_edge_midpoints(nb_n, "N")
    if stitch_s and nb_s is not None:
        mid_s_ids = _add_edge_midpoints(nb_s, "S")
    if stitch_w and nb_w is not None:
        mid_w_ids = _add_edge_midpoints(nb_w, "W")
    if stitch_e and nb_e is not None:
        mid_e_ids = _add_edge_midpoints(nb_e, "E")

    # Vectorized interior cells (and un-stitched cells)
    stitched_mask = np.zeros((cells, cells), dtype=bool)
    if stitch_n:
        stitched_mask[0, :] = True
    if stitch_s:
        stitched_mask[-1, :] = True
    if stitch_w:
        stitched_mask[:, 0] = True
    if stitch_e:
        stitched_mask[:, -1] = True

    nw = idx_grid[:-1, :-1]
    ne = idx_grid[:-1, 1:]
    sw = idx_grid[1:, :-1]
    se = idx_grid[1:, 1:]

    plain = ~stitched_mask
    if np.any(plain):
        t1 = np.column_stack([nw[plain], se[plain], ne[plain]]).astype(np.uint32)
        t2 = np.column_stack([nw[plain], sw[plain], se[plain]]).astype(np.uint32)
        tri_chunks.append(t1)
        tri_chunks.append(t2)

    if np.any(stitched_mask):
        extra_tris: list[tuple[int, int, int]] = []
        extra_centers: list[np.ndarray] = []
        sr, sc = np.nonzero(stitched_mask)
        for rr, cc in zip(sr.tolist(), sc.tolist(), strict=True):
            i_nw = int(nw[rr, cc])
            i_ne = int(ne[rr, cc])
            i_sw = int(sw[rr, cc])
            i_se = int(se[rr, cc])
            mn = int(mid_n_ids[cc]) if (stitch_n and rr == 0 and mid_n_ids is not None) else None
            ms = (
                int(mid_s_ids[cc])
                if (stitch_s and rr == cells - 1 and mid_s_ids is not None)
                else None
            )
            mw = int(mid_w_ids[rr]) if (stitch_w and cc == 0 and mid_w_ids is not None) else None
            me = (
                int(mid_e_ids[rr])
                if (stitch_e and cc == cells - 1 and mid_e_ids is not None)
                else None
            )
            mids = [m for m in (mn, ms, mw, me) if m is not None]
            if len(mids) == 1:
                if mn is not None:
                    extra_tris.extend([(i_sw, i_se, i_ne), (i_sw, i_ne, mn), (i_sw, mn, i_nw)])
                elif ms is not None:
                    extra_tris.extend([(i_nw, i_sw, ms), (i_nw, ms, i_se), (i_nw, i_se, i_ne)])
                elif mw is not None:
                    extra_tris.extend([(i_ne, i_nw, mw), (i_ne, mw, i_sw), (i_ne, i_sw, i_se)])
                elif me is not None:
                    extra_tris.extend([(i_nw, i_sw, i_se), (i_nw, i_se, me), (i_nw, me, i_ne)])
            else:
                # 2+ subdivided edges (corner cell): fan around cell center vertex
                ring = [i_nw]
                if mw is not None:
                    ring.append(mw)
                ring.append(i_sw)
                if ms is not None:
                    ring.append(ms)
                ring.append(i_se)
                if me is not None:
                    ring.append(me)
                ring.append(i_ne)
                if mn is not None:
                    ring.append(mn)
                cv = np.empty(1, dtype=VERTEX_DTYPE)
                cv["x"] = 0.25 * (
                    gx[rr, cc] + gx[rr, cc + 1] + gx[rr + 1, cc] + gx[rr + 1, cc + 1]
                )
                cv["y"] = 0.25 * (
                    gy[rr, cc] + gy[rr, cc + 1] + gy[rr + 1, cc] + gy[rr + 1, cc + 1]
                )
                cv["z"] = 0.25 * (
                    gz[rr, cc] + gz[rr, cc + 1] + gz[rr + 1, cc] + gz[rr + 1, cc + 1]
                )
                cv["r"] = r_u8[rr, cc]
                cv["g"] = g_u8[rr, cc]
                cv["b"] = b_u8[rr, cc]
                cv["a"] = mat[rr, cc]
                extra_centers.append(cv)
                cid = offset
                offset += 1
                for k in range(len(ring)):
                    extra_tris.append((cid, ring[k], ring[(k + 1) % len(ring)]))
        if extra_centers:
            vert_chunks.extend(extra_centers)
        if extra_tris:
            tri_chunks.append(np.asarray(extra_tris, dtype=np.uint32))

    # Perimeter skirts on edges not adjoining another tile in the same regional chunk
    skirt_n = f"{item.e_km}-{item.n_km + 1}" not in region_tiles
    skirt_s = f"{item.e_km}-{item.n_km - 1}" not in region_tiles
    skirt_w = f"{item.e_km - 1}-{item.n_km}" not in region_tiles
    skirt_e = f"{item.e_km + 1}-{item.n_km}" not in region_tiles
    if skirt_n or skirt_s or skirt_w or skirt_e:
        offset = _emit_perimeter_skirts(
            vert_chunks,
            tri_chunks,
            offset,
            gx,
            gy,
            gz,
            r_u8,
            g_u8,
            b_u8,
            mat,
            idx_grid,
            TERRAIN_SKIRT_DROP_M,
            (skirt_n, skirt_s, skirt_w, skirt_e),
        )

    return np.concatenate(vert_chunks), np.concatenate(tri_chunks), offset


def _build_region_collision_grid(
    region: str,
    sampled: dict[str, _TileSampled],
    world: World,
) -> tuple[bytes, list[float]]:
    """Build `501 x 501` little-endian `float32` 10 m heightmap relative to chunk `center_local`."""
    _prefix, re_s, rn_s = region.split("_")
    re_km, rn_km = int(re_s), int(rn_s)
    col_abs = np.full((COLLISION_SIDE, COLLISION_SIDE), np.nan, dtype=np.float64)

    for de in range(REGION_KM):
        for dn in range(REGION_KM):
            item = sampled.get(f"{re_km + de}-{rn_km + dn}")
            if item is None:
                continue
            h = item.heights.astype(np.float64)
            if math.isclose(item.spacing_m, 5.0):
                sub = h[::2, ::2]
            elif math.isclose(item.spacing_m, 10.0):
                sub = h
            elif math.isclose(item.spacing_m, 20.0):
                sub = np.empty((101, 101), dtype=np.float64)
                sub[0::2, 0::2] = h
                sub[0::2, 1::2] = 0.5 * (h[:, :-1] + h[:, 1:])
                sub[1::2, 0::2] = 0.5 * (h[:-1, :] + h[1:, :])
                sub[1::2, 1::2] = 0.25 * (h[:-1, :-1] + h[:-1, 1:] + h[1:, :-1] + h[1:, 1:])
            else:
                raise StylizedError(f"{item.tile}: unsupported spacing {item.spacing_m} for collision grid")
            r0 = (REGION_KM - 1 - dn) * 100
            c0 = de * 100
            col_abs[r0 : r0 + 101, c0 : c0 + 101] = sub

    finite = np.isfinite(col_abs)
    valid_vals = col_abs[finite]
    min_h = float(np.min(valid_vals))
    max_h = float(np.max(valid_vals))
    center_h = round(0.5 * (min_h + max_h), 3)
    fallback_h = min_h - 50.0
    col_filled = np.where(finite, col_abs, fallback_h)

    center_e = (re_km + REGION_KM * 0.5) * TILE_M
    center_n = (rn_km + REGION_KM * 0.5) * TILE_M
    cx, cy, cz = world.to_local(center_e, center_n, center_h)
    col_rel = np.ascontiguousarray((col_filled - center_h).astype("<f4"))
    return col_rel.tobytes(), [float(cx), float(cy), float(cz)]


def _compute_dem_normals(
    h: np.ndarray, spacing_m: float
) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
    """Compute central-difference surface normals `(nx, ny, nz)` on a `(R, C)` DEM grid."""
    h64 = h.astype(np.float64)
    dh_dx = np.empty_like(h64)
    dh_dz = np.empty_like(h64)
    dh_dx[:, 1:-1] = (h64[:, 2:] - h64[:, :-2]) / (2.0 * spacing_m)
    dh_dx[:, 0] = (h64[:, 1] - h64[:, 0]) / spacing_m
    dh_dx[:, -1] = (h64[:, -1] - h64[:, -2]) / spacing_m
    dh_dz[1:-1, :] = (h64[2:, :] - h64[:-2, :]) / (2.0 * spacing_m)
    dh_dz[0, :] = (h64[1, :] - h64[0, :]) / spacing_m
    dh_dz[-1, :] = (h64[-1, :] - h64[-2, :]) / spacing_m
    inv_len = 1.0 / np.sqrt(1.0 + dh_dx * dh_dx + dh_dz * dh_dz)
    return (
        (-dh_dx * inv_len).astype(np.float32),
        inv_len.astype(np.float32),
        (-dh_dz * inv_len).astype(np.float32),
    )


def _bilinear_sample_grid(arr: np.ndarray, fx: np.ndarray, fz: np.ndarray) -> np.ndarray:
    """Bilinearly sample `(R, C)` array at 1D axis coordinates `fx` (cols) and `fz` (rows)."""
    rows, cols = arr.shape
    c0 = np.clip(np.floor(fx).astype(np.int32), 0, cols - 2)
    r0 = np.clip(np.floor(fz).astype(np.int32), 0, rows - 2)
    u = np.clip(fx - c0, 0.0, 1.0).astype(np.float32)[None, :]
    v = np.clip(fz - r0, 0.0, 1.0).astype(np.float32)[:, None]
    r_idx = r0[:, None]
    c_idx = c0[None, :]
    v00 = arr[r_idx, c_idx]
    v01 = arr[r_idx, c_idx + 1]
    v10 = arr[r_idx + 1, c_idx]
    v11 = arr[r_idx + 1, c_idx + 1]
    return ((1.0 - v) * ((1.0 - u) * v00 + u * v01) + v * ((1.0 - u) * v10 + u * v11)).astype(
        np.float32
    )


# Priority order matching `surfaces`: 0 none < 5 glacier < 1 rock < 2 water < 3 path < 4 road
_SURFACE_PRIO_LUT = np.array([0, 3, 4, 5, 6, 2], dtype=np.uint8)
_SURFACE_INV_LUT = np.array([0, 0, 5, 1, 2, 3, 4], dtype=np.uint8)


def _pool_classes_to_grid(
    c_img: np.ndarray,
    cell_m: float,
    e_edges_local: np.ndarray,
    n_edges_from_north: np.ndarray,
) -> np.ndarray:
    """Priority-pool high-res `surfaces` classes onto pixel intervals `[0..1000]`."""
    h_px, w_px = c_img.shape
    p = _SURFACE_PRIO_LUT[np.clip(c_img, 0, 5)]
    c0 = np.clip(np.floor(e_edges_local[:-1] / cell_m).astype(np.int32), 0, w_px - 1)
    c1 = np.clip(np.ceil(e_edges_local[1:] / cell_m).astype(np.int32), 1, w_px)
    c1 = np.maximum(c1, c0 + 1)
    r0 = np.clip(np.floor(n_edges_from_north[:-1] / cell_m).astype(np.int32), 0, h_px - 1)
    r1 = np.clip(np.ceil(n_edges_from_north[1:] / cell_m).astype(np.int32), 1, h_px)
    r1 = np.maximum(r1, r0 + 1)

    if len(r0) > 1 and np.all(r0[1:] > r0[:-1]):
        row_max = np.maximum.reduceat(p, r0, axis=0)
        row_max = np.maximum(row_max, p[r1 - 1, :])
    else:
        row_max = p[r0, :].copy()
        for off in range(1, int((r1 - r0).max())):
            row_max = np.maximum(row_max, p[np.minimum(r0 + off, r1 - 1), :])

    if len(c0) > 1 and np.all(c0[1:] > c0[:-1]):
        col_max = np.maximum.reduceat(row_max, c0, axis=1)
        col_max = np.maximum(col_max, row_max[:, c1 - 1])
    else:
        col_max = row_max[:, c0].copy()
        for off in range(1, int((c1 - c0).max())):
            col_max = np.maximum(col_max, row_max[:, np.minimum(c0 + off, c1 - 1)])

    return _SURFACE_INV_LUT[col_max]


def _dilate_disk_mask(mask: np.ndarray, radius_px: int) -> np.ndarray:
    """Binary Euclidean disk dilation of `mask` by `radius_px` pixels."""
    if radius_px <= 0 or not np.any(mask):
        return mask.copy()
    rows, cols = mask.shape
    out = mask.copy()
    r2 = radius_px * radius_px
    for dr in range(-radius_px, radius_px + 1):
        for dc in range(-radius_px, radius_px + 1):
            if (dr == 0 and dc == 0) or (dr * dr + dc * dc > r2):
                continue
            src_r0 = max(0, -dr)
            src_r1 = min(rows, rows - dr)
            dst_r0 = max(0, dr)
            dst_r1 = min(rows, rows + dr)
            src_c0 = max(0, -dc)
            src_c1 = min(cols, cols - dc)
            dst_c0 = max(0, dc)
            dst_c1 = min(cols, cols + dc)
            out[dst_r0:dst_r1, dst_c0:dst_c1] |= mask[src_r0:src_r1, src_c0:src_c1]
    return out


def _build_region_albedo_png(
    region: str,
    tiles: Sequence[str],
    sampled: dict[str, _TileSampled],
    source_root: Path,
    world: World,
    world_sha256: str,
    sat_tiles: dict[str, np.ndarray | None] | None = None,
) -> tuple[bytes, int, list[float]]:
    """Generate seamless per-region RGB ground albedo PNG (`4096` valley / `2048` photo outer / `1024` fallback)."""
    _prefix, re_s, rn_s = region.split("_")
    re_km, rn_km = int(re_s), int(rn_s)
    is_valley = any(t in boundaries.VALLEY_FLOOR_TILES for t in tiles)
    local_sat: dict[str, np.ndarray | None] = {}
    for tile in tiles:
        if sat_tiles is not None and tile in sat_tiles:
            local_sat[tile] = sat_tiles[tile]
        else:
            local_sat[tile] = _paint_tile_from_satellite_photo(
                tile, source_root, world, world_sha256, 1000
            )
    has_photo = any(v is not None for v in local_sat.values())
    width = (
        ALBEDO_VALLEY_WIDTH
        if is_valley
        else (ALBEDO_OUTER_PHOTO_WIDTH if has_photo else ALBEDO_OUTER_WIDTH)
    )
    px_m = (REGION_KM * TILE_M) / float(width)

    reg_h = np.zeros((width, width), dtype=np.float32)
    reg_nx = np.zeros((width, width), dtype=np.float32)
    reg_ny = np.ones((width, width), dtype=np.float32)
    reg_nz = np.zeros((width, width), dtype=np.float32)
    reg_cls = np.zeros((width, width), dtype=np.uint8)
    reg_forest = np.zeros((width, width), dtype=bool)
    reg_settle = np.zeros((width, width), dtype=np.uint8)
    reg_valid = np.zeros((width, width), dtype=bool)

    col_idx = np.arange(width, dtype=np.float64)
    row_idx = np.arange(width, dtype=np.float64)
    e_vec = re_km * TILE_M + (col_idx + 0.5) * px_m
    n_vec = (rn_km + REGION_KM) * TILE_M - (row_idx + 0.5) * px_m
    e_edge_all = np.arange(width + 1, dtype=np.float64) * px_m
    n_edge_all = np.arange(width + 1, dtype=np.float64) * px_m

    for tile in sorted(tiles):
        item = sampled[tile]
        de = item.e_km - re_km
        dn = item.n_km - rn_km
        c_ids = np.flatnonzero((e_vec >= item.e_km * TILE_M) & (e_vec < (item.e_km + 1) * TILE_M))
        r_ids = np.flatnonzero((n_vec >= item.n_km * TILE_M) & (n_vec < (item.n_km + 1) * TILE_M))
        if len(c_ids) == 0 or len(r_ids) == 0:
            continue
        c0, c1 = int(c_ids[0]), int(c_ids[-1]) + 1
        r0, r1 = int(r_ids[0]), int(r_ids[-1]) + 1

        t_json = _read_json(source_root / "terrain" / f"{tile}.json", f"terrain sidecar {tile}")
        src_cols = int(t_json["columns"])
        src_rows = int(t_json["rows"])
        src_spacing = float(t_json["spacing_m"])
        dem = np.frombuffer(
            (source_root / "terrain" / f"{tile}.f32").read_bytes(), dtype="<f4"
        ).reshape(src_rows, src_cols)
        if not is_valley and src_spacing < 1.5:
            dem_stride = max(1, round(2.0 / src_spacing))
            dem = np.ascontiguousarray(dem[::dem_stride, ::dem_stride])
            dem_spacing = src_spacing * dem_stride
        else:
            dem_spacing = src_spacing

        tnx, tny, tnz = _compute_dem_normals(dem, dem_spacing)
        fx_dem = (e_vec[c0:c1] - item.e_km * TILE_M) / dem_spacing
        fz_dem = ((item.n_km + 1) * TILE_M - n_vec[r0:r1]) / dem_spacing
        reg_h[r0:r1, c0:c1] = _bilinear_sample_grid(dem, fx_dem, fz_dem)
        reg_nx[r0:r1, c0:c1] = _bilinear_sample_grid(tnx, fx_dem, fz_dem)
        reg_ny[r0:r1, c0:c1] = _bilinear_sample_grid(tny, fx_dem, fz_dem)
        reg_nz[r0:r1, c0:c1] = _bilinear_sample_grid(tnz, fx_dem, fz_dem)

        raw_surf = _read_raw_surface_classes(source_root, tile, world_sha256)
        if raw_surf is not None:
            c_img, cell_m = raw_surf
            e_edges_tile = np.clip(e_edge_all[c0 : c1 + 1] - de * TILE_M, 0.0, float(TILE_M))
            dn_north = REGION_KM - 1 - dn
            n_edges_tile = np.clip(
                n_edge_all[r0 : r1 + 1] - dn_north * TILE_M, 0.0, float(TILE_M)
            )
            reg_cls[r0:r1, c0:c1] = _pool_classes_to_grid(
                c_img, cell_m, e_edges_tile, n_edges_tile
            )

        s_side = item.heights.shape[0]
        fc_s = np.clip(
            np.rint((e_vec[c0:c1] - item.e_km * TILE_M) / item.spacing_m).astype(np.int32),
            0,
            s_side - 1,
        )
        fr_s = np.clip(
            np.rint(((item.n_km + 1) * TILE_M - n_vec[r0:r1]) / item.spacing_m).astype(np.int32),
            0,
            s_side - 1,
        )
        reg_forest[r0:r1, c0:c1] = item.forest[fr_s[:, None], fc_s[None, :]]
        reg_settle[r0:r1, c0:c1] = item.settlement[fr_s[:, None], fc_s[None, :]]
        reg_valid[r0:r1, c0:c1] = True

    bank_radius_px = max(1, round(WATER_BANK_HALO_M / px_m))
    water_bank = _dilate_disk_mask(reg_cls == surfaces.WATER, bank_radius_px)
    e_coords, n_coords = np.meshgrid(e_vec, n_vec)
    r_u8, g_u8, b_u8, _ = _color_terrain_grid(
        reg_h,
        reg_cls,
        reg_forest,
        reg_ny,
        e_coords,
        n_coords,
        reg_nx,
        reg_nz,
        reg_settle,
        water_bank=water_bank,
        paint_roads_trails=False,
        jitter_cell_m=0.0,
    )

    for tile in sorted(tiles):
        sat_rgb = local_sat.get(tile)
        if sat_rgb is None:
            continue
        item = sampled[tile]
        c_ids = np.flatnonzero((e_vec >= item.e_km * TILE_M) & (e_vec < (item.e_km + 1) * TILE_M))
        r_ids = np.flatnonzero((n_vec >= item.n_km * TILE_M) & (n_vec < (item.n_km + 1) * TILE_M))
        if len(c_ids) == 0 or len(r_ids) == 0:
            continue
        c0, c1 = int(c_ids[0]), int(c_ids[-1]) + 1
        r0, r1 = int(r_ids[0]), int(r_ids[-1]) + 1
        sr, sg, sb = _sample_satellite_rgb_grid(
            sat_rgb,
            e_vec[c0:c1],
            n_vec[r0:r1],
            float(item.e_km * TILE_M),
            float((item.e_km + 1) * TILE_M),
            float(item.n_km * TILE_M),
            float((item.n_km + 1) * TILE_M),
        )
        c2_sub = reg_cls[r0:r1, c0:c1] == surfaces.WATER
        r_u8[r0:r1, c0:c1] = np.where(c2_sub, np.uint8(68), sr)
        g_u8[r0:r1, c0:c1] = np.where(c2_sub, np.uint8(72), sg)
        b_u8[r0:r1, c0:c1] = np.where(c2_sub, np.uint8(74), sb)

    if not np.all(reg_valid):
        # Bleed valid tile edge colors outward by 3 px so bilinear filtering never samples black
        valid_cur = reg_valid.copy()
        for _ in range(3):
            for dr, dc in ((-1, 0), (1, 0), (0, -1), (0, 1)):
                sr0, sr1 = max(0, -dr), min(width, width - dr)
                dr0, dr1 = max(0, dr), min(width, width + dr)
                sc0, sc1 = max(0, -dc), min(width, width - dc)
                dc0, dc1 = max(0, dc), min(width, width + dc)
                fill = (~valid_cur[dr0:dr1, dc0:dc1]) & valid_cur[sr0:sr1, sc0:sc1]
                if np.any(fill):
                    r_u8[dr0:dr1, dc0:dc1][fill] = r_u8[sr0:sr1, sc0:sc1][fill]
                    g_u8[dr0:dr1, dc0:dc1][fill] = g_u8[sr0:sr1, sc0:sc1][fill]
                    b_u8[dr0:dr1, dc0:dc1][fill] = b_u8[sr0:sr1, sc0:sc1][fill]
                    valid_cur[dr0:dr1, dc0:dc1] |= fill
        still_bad = ~valid_cur
        if np.any(still_bad):
            r_u8[still_bad] = 114
            g_u8[still_bad] = 114
            b_u8[still_bad] = 116

    rgb = np.stack([r_u8, g_u8, b_u8], axis=-1)
    buf = io.BytesIO()
    Image.fromarray(rgb, mode="RGB").save(buf, format="PNG", compress_level=3)
    x_min, _, z_min = world.to_local(
        re_km * TILE_M, (rn_km + REGION_KM) * TILE_M, world.height_offset
    )
    rect_local = [float(x_min), float(z_min), float(REGION_KM * TILE_M), float(REGION_KM * TILE_M)]
    return buf.getvalue(), width, rect_local


def _build_terrain_chunks(
    sampled: dict[str, _TileSampled],
    normals_by_tile: dict[str, tuple[np.ndarray, np.ndarray, np.ndarray]],
    source_root: Path,
    world: World,
    world_sha256: str,
    out_dir: Path,
    progress: Progress,
) -> dict:
    """Group terrain tiles into regional 5 km x 5 km meshes, `10 m` collision grids, and albedo PNGs."""
    regions: dict[str, list[str]] = {}
    for tile in sorted(sampled):
        e_km, n_km = _parse_tile(tile)
        regions.setdefault(_region_id(e_km, n_km), []).append(tile)

    terrain_dir = out_dir / "terrain"
    terrain_dir.mkdir(parents=True, exist_ok=True)
    expected_files: set[str] = set()
    chunk_entries: list[dict] = []

    progress(f"stylized: writing {len(regions)} regional terrain + collision + albedo chunks...")
    sat_cache: dict[str, np.ndarray | None] = {}

    def _get_sat(t_id: str) -> np.ndarray | None:
        if t_id not in sat_cache:
            sat_cache[t_id] = _paint_tile_from_satellite_photo(
                t_id, source_root, world, world_sha256, 1000
            )
        return sat_cache[t_id]

    for region in sorted(regions):
        tiles = sorted(regions[region])
        region_set = set(tiles)
        for tile in tiles:
            _get_sat(tile)
            item = sampled[tile]
            for de, dn in ((0, 1), (0, -1), (-1, 0), (1, 0)):
                nb_id = f"{item.e_km + de}-{item.n_km + dn}"
                nb = sampled.get(nb_id)
                if nb is not None and math.isclose(item.spacing_m, 2.0 * nb.spacing_m):
                    _get_sat(nb_id)

        v_parts: list[np.ndarray] = []
        t_parts: list[np.ndarray] = []
        offset = 0
        for tile in tiles:
            tv, tt, offset = _build_tile_mesh_part(
                tile, sampled, normals_by_tile, world, region_set, offset, sat_tiles=sat_cache
            )
            v_parts.append(tv)
            t_parts.append(tt)

        verts = np.concatenate(v_parts)
        tris = np.concatenate(t_parts)
        payload = _pack_mesh(verts, tris)
        filename = f"{region}.bin"
        expected_files.add(filename)
        _replace(terrain_dir / filename, payload)

        col_payload, col_center = _build_region_collision_grid(region, sampled, world)
        col_filename = f"{region}_col.f32"
        expected_files.add(col_filename)
        _replace(terrain_dir / col_filename, col_payload)

        albedo_payload, albedo_width, albedo_rect = _build_region_albedo_png(
            region, tiles, sampled, source_root, world, world_sha256, sat_tiles=sat_cache
        )
        albedo_filename = f"{region}_albedo.png"
        albedo_import_filename = f"{albedo_filename}.import"
        expected_files.add(albedo_filename)
        expected_files.add(albedo_import_filename)
        _replace(terrain_dir / albedo_import_filename, ALBEDO_IMPORT_BYTES)
        _replace(terrain_dir / albedo_filename, albedo_payload)

        chunk_entries.append(
            {
                "albedo_file": f"terrain/{albedo_filename}",
                "albedo_rect_local": albedo_rect,
                "albedo_sha256": _sha256_bytes(albedo_payload),
                "albedo_width": albedo_width,
                "bounds_local": _bounds_dict(verts),
                "col_center_local": col_center,
                "col_file": f"terrain/{col_filename}",
                "col_sha256": _sha256_bytes(col_payload),
                "col_side": COLLISION_SIDE,
                "col_spacing_m": COLLISION_SPACING_M,
                "file": f"terrain/{filename}",
                "region": region,
                "sha256": _sha256_bytes(payload),
                "triangles": len(tris),
                "vertices": len(verts),
            }
        )

    _prune_stale_bins(terrain_dir, expected_files)
    return {
        "chunks": chunk_entries,
        "format": MESH_FORMAT,
        "iconic_spacing_m": ICONIC_SPACING_M,
        "outer_spacing_m": OUTER_SPACING_M,
        "valley_spacing_m": VALLEY_SPACING_M,
    }


# --------------------------------------------------------------------------- surroundings


def _build_surroundings(
    surroundings_dir: Path | None,
    world: World,
    world_sha256: str,
    out_dir: Path,
    progress: Progress,
) -> dict | None:
    """Emit decimated `stylized_surroundings.bin` (`200 m` facets outside municipality)."""
    if surroundings_dir is None:
        return None
    meta_path = surroundings_dir / "municipality.json"
    if not meta_path.is_file() and (surroundings_dir / "surroundings" / "municipality.json").is_file():
        surroundings_dir = surroundings_dir / "surroundings"
        meta_path = surroundings_dir / "municipality.json"
    if not meta_path.is_file():
        raise StylizedError(f"{meta_path}: surroundings metadata missing")
    meta = _read_json(meta_path, "surroundings metadata")
    if meta.get("world_sha256") != world_sha256:
        raise StylizedError(
            f"{meta_path}: world_sha256 {meta.get('world_sha256')} != {world_sha256}"
        )
    f32_path = surroundings_dir / Path(meta["file"]).name
    raw = f32_path.read_bytes()
    cols = int(meta["columns"])
    rows = int(meta["rows"])
    if len(raw) != cols * rows * 4:
        raise StylizedError(f"{f32_path}: expected {cols * rows * 4} bytes, found {len(raw)}")
    if _sha256_bytes(raw) != meta.get("sha256"):
        raise StylizedError(f"{f32_path}: SHA-256 mismatch against {meta_path}")

    arr = np.frombuffer(raw, dtype="<f4").reshape(rows, cols)
    sub = np.ascontiguousarray(arr[::SURROUNDINGS_STRIDE, ::SURROUNDINGS_STRIDE], dtype=np.float32)
    s_rows, s_cols = sub.shape
    spacing = float(meta["spacing_m"]) * SURROUNDINGS_STRIDE
    box = meta["lv95_box"]
    e_vec = float(box["e_min"]) + np.arange(s_cols, dtype=np.float64) * spacing
    n_vec = float(box["n_max"]) - np.arange(s_rows, dtype=np.float64) * spacing
    e_coords, n_coords = np.meshgrid(e_vec, n_vec)

    # Convert stored y = H - height_offset back to LN02 H for world.to_local
    h_abs = sub.astype(np.float64) + world.height_offset
    finite = np.isfinite(h_abs)

    # Central difference normals across finite neighbors
    h_fill = np.where(finite, h_abs, 0.0)
    nx = np.zeros((s_rows, s_cols), dtype=np.float32)
    ny = np.ones((s_rows, s_cols), dtype=np.float32)
    nz = np.zeros((s_rows, s_cols), dtype=np.float32)
    valid_mid = (
        finite[1:-1, 1:-1]
        & finite[1:-1, :-2]
        & finite[1:-1, 2:]
        & finite[:-2, 1:-1]
        & finite[2:, 1:-1]
    )
    dh_dx = np.where(valid_mid, (h_fill[1:-1, 2:] - h_fill[1:-1, :-2]) / (2.0 * spacing), 0.0)
    dh_dz = np.where(valid_mid, (h_fill[2:, 1:-1] - h_fill[:-2, 1:-1]) / (2.0 * spacing), 0.0)
    inv_len = 1.0 / np.sqrt(1.0 + dh_dx * dh_dx + dh_dz * dh_dz)
    nx[1:-1, 1:-1] = (-dh_dx * inv_len).astype(np.float32)
    ny[1:-1, 1:-1] = inv_len.astype(np.float32)
    nz[1:-1, 1:-1] = (-dh_dz * inv_len).astype(np.float32)

    classes = np.zeros((s_rows, s_cols), dtype=np.uint8)
    forest = np.zeros((s_rows, s_cols), dtype=bool)
    r_u8, g_u8, b_u8, mat = _color_terrain_grid(
        np.where(finite, h_abs, 2000.0).astype(np.float32),
        classes,
        forest,
        ny,
        e_coords,
        n_coords,
        nx,
        nz,
    )
    sur_albedo_meta: dict = {}
    colour_jpg_path = surroundings_dir / "municipality_colour.jpg"
    if colour_jpg_path.is_file():
        with Image.open(colour_jpg_path) as cim:
            sur_rgb = np.asarray(cim.convert("RGB"), dtype=np.uint8)
        c_rows, c_cols, _ = sur_rgb.shape
        sh_png_path = surroundings_dir / "municipality_shadows.png"
        if sh_png_path.is_file():
            with Image.open(sh_png_path) as shim:
                sh_img = shim.convert("L")
                if sh_img.size != (c_cols, c_rows):
                    sh_img = sh_img.resize((c_cols, c_rows), Image.Resampling.BOX)
                sh_mask = np.asarray(sh_img, dtype=np.float32) / 255.0
            sur_rgb = _apply_capture_shadow_lift(sur_rgb, sh_mask)

        e_min_b, e_max_b = float(box["e_min"]), float(box["e_max"])
        n_min_b, n_max_b = float(box["n_min"]), float(box["n_max"])
        r_u8, g_u8, b_u8 = _sample_satellite_rgb_grid(
            sur_rgb, e_vec, n_vec, e_min_b, e_max_b, n_min_b, n_max_b
        )
        alb_img = Image.fromarray(sur_rgb, mode="RGB")
        if max(c_cols, c_rows) > ALBEDO_VALLEY_WIDTH:
            scale = ALBEDO_VALLEY_WIDTH / float(max(c_cols, c_rows))
            new_size = (max(1, round(c_cols * scale)), max(1, round(c_rows * scale)))
            alb_img = alb_img.resize(new_size, Image.Resampling.BOX)
        alb_buf = io.BytesIO()
        alb_img.save(alb_buf, format="JPEG", quality=90)
        alb_bytes = alb_buf.getvalue()
        alb_filename = "stylized_surroundings_albedo.jpg"
        _replace(out_dir / alb_filename, alb_bytes)
        _replace(out_dir / f"{alb_filename}.import", ALBEDO_IMPORT_BYTES)
        x_min_s, _, z_min_s = world.to_local(e_min_b, n_max_b, world.height_offset)
        sur_albedo_meta = {
            "albedo_file": alb_filename,
            "albedo_rect_local": [
                float(x_min_s),
                float(z_min_s),
                float(e_max_b - e_min_b),
                float(n_max_b - n_min_b),
            ],
            "albedo_sha256": _sha256_bytes(alb_bytes),
            "albedo_width": alb_img.width,
        }
    gx, gy, gz = _world_local_grid(world, e_coords, n_coords, np.where(finite, h_abs, 0.0))

    # Compact finite vertices only
    fin_idx = np.full((s_rows, s_cols), -1, dtype=np.int32)
    fin_mask = finite.ravel()
    fin_count = int(np.sum(fin_mask))
    fin_idx.ravel()[fin_mask] = np.arange(fin_count, dtype=np.int32)

    base_v = np.empty(fin_count, dtype=VERTEX_DTYPE)
    base_v["x"] = gx.ravel()[fin_mask]
    base_v["y"] = gy.ravel()[fin_mask]
    base_v["z"] = gz.ravel()[fin_mask]
    base_v["r"] = r_u8.ravel()[fin_mask]
    base_v["g"] = g_u8.ravel()[fin_mask]
    base_v["b"] = b_u8.ravel()[fin_mask]
    base_v["a"] = mat.ravel()[fin_mask]

    nw = fin_idx[:-1, :-1]
    ne = fin_idx[:-1, 1:]
    sw = fin_idx[1:, :-1]
    se = fin_idx[1:, 1:]

    m1 = (nw >= 0) & (se >= 0) & (ne >= 0)
    m2 = (nw >= 0) & (sw >= 0) & (se >= 0)
    t1 = np.column_stack([nw[m1], se[m1], ne[m1]]).astype(np.uint32)
    t2 = np.column_stack([nw[m2], sw[m2], se[m2]]).astype(np.uint32)
    tri_parts = [t1, t2]
    vert_parts = [base_v]

    # Build downward skirts on boundary edges of valid triangles bordering NaN
    edge_pairs: list[tuple[int, int]] = []
    for rr in range(s_rows):
        for cc in range(s_cols - 1):
            a = int(fin_idx[rr, cc])
            b = int(fin_idx[rr, cc + 1])
            if a < 0 or b < 0:
                continue
            above_ok = rr > 0 and fin_idx[rr - 1, cc] >= 0 and fin_idx[rr - 1, cc + 1] >= 0
            below_ok = (
                rr < s_rows - 1 and fin_idx[rr + 1, cc] >= 0 and fin_idx[rr + 1, cc + 1] >= 0
            )
            if above_ok and not below_ok:
                edge_pairs.append((a, b))
            elif below_ok and not above_ok:
                edge_pairs.append((b, a))
    for rr in range(s_rows - 1):
        for cc in range(s_cols):
            a = int(fin_idx[rr, cc])
            b = int(fin_idx[rr + 1, cc])
            if a < 0 or b < 0:
                continue
            left_ok = cc > 0 and fin_idx[rr, cc - 1] >= 0 and fin_idx[rr + 1, cc - 1] >= 0
            right_ok = (
                cc < s_cols - 1 and fin_idx[rr, cc + 1] >= 0 and fin_idx[rr + 1, cc + 1] >= 0
            )
            if left_ok and not right_ok:
                edge_pairs.append((b, a))
            elif right_ok and not left_ok:
                edge_pairs.append((a, b))

    if edge_pairs:
        ep = np.asarray(edge_pairs, dtype=np.int32)
        unique_top = np.unique(ep.ravel())
        remap = np.empty(fin_count, dtype=np.uint32)
        remap[unique_top] = fin_count + np.arange(len(unique_top), dtype=np.uint32)
        skirt_v = base_v[unique_top].copy()
        skirt_v["y"] = (skirt_v["y"].astype(np.float64) - SURROUNDINGS_SKIRT_DROP_M).astype(
            np.float32
        )
        vert_parts.append(skirt_v)
        p0 = ep[:, 0].astype(np.uint32)
        p1 = ep[:, 1].astype(np.uint32)
        b0 = remap[p0]
        b1 = remap[p1]
        tri_parts.append(np.column_stack([p0, b0, b1]).astype(np.uint32))
        tri_parts.append(np.column_stack([p0, b1, p1]).astype(np.uint32))

    verts = np.concatenate(vert_parts)
    tris = np.concatenate(tri_parts)
    payload = _pack_mesh(verts, tris)
    filename = "stylized_surroundings.bin"
    _replace(out_dir / filename, payload)
    progress(f"stylized: wrote {filename} ({len(verts)} verts, {len(tris)} tris)")
    out_meta = {
        "bounds_local": _bounds_dict(verts),
        "file": filename,
        "format": MESH_FORMAT,
        "sha256": _sha256_bytes(payload),
        "spacing_m": spacing,
        "triangles": len(tris),
        "vertices": len(verts),
    }
    out_meta.update(sur_albedo_meta)
    return out_meta


# --------------------------------------------------------------------------- buildings & bridges


_WALL_PALETTE = (
    (168, 120, 76, MAT_TERRAIN_MATTE),  # warm alpine larch timber
    (184, 138, 88, MAT_TERRAIN_MATTE),  # golden weathered chalet wood
    (132, 94, 62, MAT_TERRAIN_MATTE),   # aged Valais dark timber
    (212, 204, 190, MAT_TERRAIN_MATTE), # warm Swiss lime plaster / stone
)
_ROOF_PALETTE = (
    (56, 60, 68, MAT_TERRAIN_ROAD),     # dark alpine slate
    (66, 70, 78, MAT_TERRAIN_ROAD),     # charcoal stone shingle
    (78, 76, 74, MAT_TERRAIN_ROAD),     # weathered grey slate
)


def _triangle_normals_y(xyz: np.ndarray, tris: np.ndarray) -> np.ndarray:
    a = xyz[tris[:, 0]].astype(np.float64)
    b = xyz[tris[:, 1]].astype(np.float64)
    c = xyz[tris[:, 2]].astype(np.float64)
    cross = np.cross(b - a, c - a)
    norms = np.linalg.norm(cross, axis=1)
    safe = np.where(norms > 1e-12, norms, 1.0)
    return (cross[:, 1] / safe).astype(np.float32)


def _split_colored_mesh(
    xyz: np.ndarray, tris: np.ndarray, tri_rgba: np.ndarray
) -> tuple[np.ndarray, np.ndarray]:
    """Duplicate vertices only when shared across triangles with distinct RGBA colors."""
    if len(tris) == 0:
        return np.empty(0, dtype=VERTEX_DTYPE), np.empty((0, 3), dtype=np.uint32)
    packed_rgba = (
        tri_rgba[:, 0].astype(np.uint32)
        | (tri_rgba[:, 1].astype(np.uint32) << 8)
        | (tri_rgba[:, 2].astype(np.uint32) << 16)
        | (tri_rgba[:, 3].astype(np.uint32) << 24)
    )
    corner_vid = tris.ravel().astype(np.uint64)
    corner_col = np.repeat(packed_rgba, 3).astype(np.uint64)
    keys = (corner_vid << 32) | corner_col
    uniq_keys, inverse = np.unique(keys, return_inverse=True)

    u_vid = (uniq_keys >> 32).astype(np.uint32)
    u_col = (uniq_keys & 0xFFFFFFFF).astype(np.uint32)
    verts = np.empty(len(uniq_keys), dtype=VERTEX_DTYPE)
    verts["x"] = xyz[u_vid, 0]
    verts["y"] = xyz[u_vid, 1]
    verts["z"] = xyz[u_vid, 2]
    verts["r"] = (u_col & 0xFF).astype(np.uint8)
    verts["g"] = ((u_col >> 8) & 0xFF).astype(np.uint8)
    verts["b"] = ((u_col >> 16) & 0xFF).astype(np.uint8)
    verts["a"] = ((u_col >> 24) & 0xFF).astype(np.uint8)
    new_tris = inverse.reshape(-1, 3).astype(np.uint32)
    return verts, new_tris


def _build_buildings(
    source_root: Path,
    selected_tiles: Sequence[str],
    world_sha256: str,
    out_dir: Path,
    progress: Progress,
) -> dict:
    """Emit regional stylized chalet `mesh-rgba-f32-u32-le` chunks."""
    b_dir = source_root / "buildings"
    regions: dict[str, list[str]] = {}
    for tile in sorted(selected_tiles):
        j_path = b_dir / f"{tile}.json"
        if not j_path.is_file():
            continue
        meta = _read_json(j_path, f"buildings sidecar {tile}")
        if meta.get("world_sha256") != world_sha256:
            raise StylizedError(f"{j_path}: world_sha256 mismatch")
        if int(meta.get("triangle_count", 0)) == 0:
            continue
        e_km, n_km = _parse_tile(tile)
        regions.setdefault(_region_id(e_km, n_km), []).append(tile)

    out_b = out_dir / "buildings"
    out_b.mkdir(parents=True, exist_ok=True)
    expected: set[str] = set()
    entries: list[dict] = []
    wall_pal = np.asarray(_WALL_PALETTE, dtype=np.uint8)
    roof_pal = np.asarray(_ROOF_PALETTE, dtype=np.uint8)

    for region in sorted(regions):
        v_parts: list[np.ndarray] = []
        t_parts: list[np.ndarray] = []
        offset = 0
        b_total = 0
        for tile in sorted(regions[region]):
            meta = _read_json(b_dir / f"{tile}.json", f"buildings sidecar {tile}")
            vc = int(meta["vertex_count"])
            tc = int(meta["triangle_count"])
            raw = (b_dir / f"{tile}.bin").read_bytes()
            if len(raw) != vc * 12 + tc * 12:
                raise StylizedError(f"{b_dir / f'{tile}.bin'}: unexpected byte length")
            if _sha256_bytes(raw) != meta.get("sha256"):
                raise StylizedError(f"{b_dir / f'{tile}.bin'}: SHA-256 mismatch")
            xyz = np.frombuffer(raw[: vc * 12], dtype="<f4").reshape(vc, 3)
            tris = np.frombuffer(raw[vc * 12 :], dtype="<u4").reshape(tc, 3)

            ny = _triangle_normals_y(xyz, tris)
            is_roof = ny >= 0.5
            # Deterministic tone hash from triangle first-vertex XZ quantized to 4 m
            tri_c = xyz[tris[:, 0]]
            seed = (
                (np.rint(tri_c[:, 0] / 4.0).astype(np.int64) * 73856093)
                ^ (np.rint(tri_c[:, 2] / 4.0).astype(np.int64) * 19349663)
            ) & 0x7FFFFFFF
            tri_rgba = np.empty((tc, 4), dtype=np.uint8)
            tri_rgba[~is_roof] = wall_pal[seed[~is_roof] % len(_WALL_PALETTE)]
            tri_rgba[is_roof] = roof_pal[seed[is_roof] % len(_ROOF_PALETTE)]

            sv, st = _split_colored_mesh(xyz, tris, tri_rgba)
            v_parts.append(sv)
            t_parts.append(st + offset)
            offset += len(sv)
            b_total += int(meta["building_count"])

        verts = np.concatenate(v_parts)
        tris = np.concatenate(t_parts)
        payload = _pack_mesh(verts, tris)
        filename = f"{region}.bin"
        expected.add(filename)
        _replace(out_b / filename, payload)
        entries.append(
            {
                "bounds_local": _bounds_dict(verts),
                "buildings": b_total,
                "file": f"buildings/{filename}",
                "region": region,
                "sha256": _sha256_bytes(payload),
                "triangles": len(tris),
                "vertices": len(verts),
            }
        )

    _prune_stale_bins(out_b, expected)
    progress(f"stylized: wrote {len(entries)} regional building chunks")
    return {"chunks": entries, "format": MESH_FORMAT}


def _build_bridges(
    source_root: Path,
    selected_tiles: Sequence[str],
    world_sha256: str,
    out_dir: Path,
    progress: Progress,
) -> dict:
    """Emit regional stylized bridge `mesh-rgba-f32-u32-le` chunks."""
    br_dir = source_root / "bridges"
    regions: dict[str, list[str]] = {}
    for tile in sorted(selected_tiles):
        j_path = br_dir / f"{tile}.json"
        if not j_path.is_file():
            continue
        meta = _read_json(j_path, f"bridges sidecar {tile}")
        if meta.get("world_sha256") != world_sha256:
            raise StylizedError(f"{j_path}: world_sha256 mismatch")
        if int(meta.get("bridges", 0)) == 0:
            continue
        e_km, n_km = _parse_tile(tile)
        regions.setdefault(_region_id(e_km, n_km), []).append(tile)

    out_br = out_dir / "bridges"
    out_br.mkdir(parents=True, exist_ok=True)
    expected: set[str] = set()
    entries: list[dict] = []

    for region in sorted(regions):
        v_parts: list[np.ndarray] = []
        t_parts: list[np.ndarray] = []
        offset = 0
        br_total = 0
        for tile in sorted(regions[region]):
            meta = _read_json(br_dir / f"{tile}.json", f"bridges sidecar {tile}")
            vc = int(meta["vertices"])
            tc = int(meta["triangles"])
            raw = (br_dir / f"{tile}.bin").read_bytes()
            if len(raw) != vc * 12 + tc * 12:
                raise StylizedError(f"{br_dir / f'{tile}.bin'}: unexpected byte length")
            if _sha256_bytes(raw) != meta.get("sha256"):
                raise StylizedError(f"{br_dir / f'{tile}.bin'}: SHA-256 mismatch")
            xyz = np.frombuffer(raw[: vc * 12], dtype="<f4").reshape(vc, 3)
            tris = np.frombuffer(raw[vc * 12 :], dtype="<u4").reshape(tc, 3)

            ny = _triangle_normals_y(xyz, tris)
            tri_rgba = np.empty((tc, 4), dtype=np.uint8)
            is_deck = ny >= 0.5
            tri_rgba[is_deck] = (92, 96, 104, MAT_TERRAIN_ROAD)
            tri_rgba[~is_deck] = (168, 164, 156, MAT_TERRAIN_MATTE)

            sv, st = _split_colored_mesh(xyz, tris, tri_rgba)
            v_parts.append(sv)
            t_parts.append(st + offset)
            offset += len(sv)
            br_total += int(meta["bridges"])

        verts = np.concatenate(v_parts)
        tris = np.concatenate(t_parts)
        payload = _pack_mesh(verts, tris)
        filename = f"{region}.bin"
        expected.add(filename)
        _replace(out_br / filename, payload)
        entries.append(
            {
                "bounds_local": _bounds_dict(verts),
                "bridges": br_total,
                "file": f"bridges/{filename}",
                "region": region,
                "sha256": _sha256_bytes(payload),
                "triangles": len(tris),
                "vertices": len(verts),
            }
        )

    _prune_stale_bins(out_br, expected)
    progress(f"stylized: wrote {len(entries)} regional bridge chunks")
    return {"chunks": entries, "format": MESH_FORMAT}


# --------------------------------------------------------------------------- infrastructure & markers


def _extract_cable_markers_from_verts(
    verts: np.ndarray, tris: np.ndarray | None = None
) -> list[tuple[float, float, float]]:
    """Sample aerial aviation marker positions along connected 3-ring cable runs."""
    is_cable = (
        (verts["r"] == _CABLEWAY_RGBA[0])
        & (verts["g"] == _CABLEWAY_RGBA[1])
        & (verts["b"] == _CABLEWAY_RGBA[2])
        & (verts["a"] == _CABLEWAY_RGBA[3])
    ) | (
        (verts["r"] == _POWER_CABLE_RGBA[0])
        & (verts["g"] == _POWER_CABLE_RGBA[1])
        & (verts["b"] == _POWER_CABLE_RGBA[2])
        & (verts["a"] == _POWER_CABLE_RGBA[3])
    )
    idx = np.flatnonzero(is_cable)
    if len(idx) == 0:
        return []
    splits = np.flatnonzero(np.diff(idx) != 1) + 1
    runs = [run for run in np.split(idx, splits) if len(run) >= 6 and len(run) % 3 == 0]
    if not runs:
        return []

    connected_rings: set[int] | None = None
    if tris is not None and len(tris) > 0:
        ring_id = np.full(len(verts), -1, dtype=np.int32)
        next_ring = 0
        for run in runs:
            n_r = len(run) // 3
            ring_id[run] = np.repeat(np.arange(next_ring, next_ring + n_r, dtype=np.int32), 3)
            next_ring += n_r
        ra = ring_id[tris[:, 0]]
        rb = ring_id[tris[:, 1]]
        rc = ring_id[tris[:, 2]]
        lo = np.minimum(ra, np.minimum(rb, rc))
        hi = np.maximum(ra, np.maximum(rb, rc))
        connected_rings = set(lo[(lo >= 0) & (hi == lo + 1)].tolist())

    markers: list[tuple[float, float, float]] = []
    ring_base = 0
    for run in runs:
        n_r = len(run) // 3
        pts = np.column_stack([verts["x"][run], verts["y"][run], verts["z"][run]]).reshape(
            -1, 3, 3
        ).mean(axis=1)
        for i in range(n_r - 1):
            if connected_rings is not None and (ring_base + i) not in connected_rings:
                continue
            p0 = pts[i]
            p1 = pts[i + 1]
            span = float(np.linalg.norm(p1 - p0))
            if span < CABLE_MIN_SPAN_M:
                continue
            n_markers = max(1, round(span / CABLE_MARKER_STEP_M))
            for k in range(n_markers):
                t = (k + 1.0) / (n_markers + 1.0)
                pos = p0 + t * (p1 - p0)
                markers.append((float(pos[0]), float(pos[1]), float(pos[2])))
        ring_base += n_r
    return markers


def _dedup_markers(
    raw_markers: Sequence[tuple[float, float, float]], radius_m: float
) -> list[list[float]]:
    """Deterministically deduplicate parallel-cable markers within `radius_m`."""
    sorted_pts = sorted(raw_markers)
    kept: list[tuple[float, float, float]] = []
    grid: dict[tuple[int, int], list[tuple[float, float, float]]] = {}
    r2 = radius_m * radius_m
    cell = radius_m
    for pt in sorted_pts:
        gx = math.floor(pt[0] / cell)
        gz = math.floor(pt[2] / cell)
        too_close = False
        for dx in (-1, 0, 1):
            for dz in (-1, 0, 1):
                for other in grid.get((gx + dx, gz + dz), ()):
                    ddx = pt[0] - other[0]
                    ddy = pt[1] - other[1]
                    ddz = pt[2] - other[2]
                    if ddx * ddx + ddy * ddy + ddz * ddz <= r2:
                        too_close = True
                        break
                if too_close:
                    break
            if too_close:
                break
        if not too_close:
            kept.append(pt)
            grid.setdefault((gx, gz), []).append(pt)
    return [[round(p[0], 3), round(p[1], 3), round(p[2], 3)] for p in kept]


def _filter_markers_min_agl(
    markers: Sequence[tuple[float, float, float]],
    sampled: dict[str, _TileSampled],
    world: World,
    min_agl_m: float = CABLE_MIN_AGL_M,
) -> list[tuple[float, float, float]]:
    """Keep only cable markers whose clearance above `_barycentric_terrain_y_at_lv95` >= `min_agl_m`."""
    kept: list[tuple[float, float, float]] = []
    for mx, my, mz in markers:
        e = world.origin_e + mx
        n = world.origin_n - mz
        ty = _barycentric_terrain_y_at_lv95(sampled, world, e, n)
        if ty is not None and (my - ty) >= min_agl_m:
            kept.append((mx, my, mz))
    return kept


def _build_infrastructure(
    source_root: Path,
    selected_tiles: Sequence[str],
    world_sha256: str,
    out_dir: Path,
    progress: Progress,
    sampled: dict[str, _TileSampled] | None = None,
    world: World | None = None,
) -> tuple[dict, list[dict]]:
    """Emit regional infrastructure chunks, sparse `>= 35 m` AGL cable markers, and landmarks."""
    inf_dir = source_root / "infrastructure"
    regions: dict[str, list[str]] = {}
    landmarks: list[dict] = []
    raw_markers: list[tuple[float, float, float]] = []

    for tile in sorted(selected_tiles):
        j_path = inf_dir / f"{tile}.json"
        if not j_path.is_file():
            continue
        meta = _read_json(j_path, f"infrastructure sidecar {tile}")
        if meta.get("world_sha256") != world_sha256:
            raise StylizedError(f"{j_path}: world_sha256 mismatch")
        for lm in meta.get("landmarks", []):
            landmarks.append(
                {
                    "elevation_m": int(lm["elevation_m"]),
                    "kind": str(lm["kind"]),
                    "local": [float(v) for v in lm["local"]],
                    "name": str(lm["name"]),
                }
            )
        if int(meta.get("vertices", 0)) == 0:
            continue
        e_km, n_km = _parse_tile(tile)
        regions.setdefault(_region_id(e_km, n_km), []).append(tile)

    out_inf = out_dir / "infrastructure"
    out_inf.mkdir(parents=True, exist_ok=True)
    expected: set[str] = set()
    entries: list[dict] = []

    for region in sorted(regions):
        v_parts: list[np.ndarray] = []
        t_parts: list[np.ndarray] = []
        offset = 0
        for tile in sorted(regions[region]):
            meta = _read_json(inf_dir / f"{tile}.json", f"infrastructure sidecar {tile}")
            vc = int(meta["vertices"])
            tc = int(meta["triangles"])
            raw = (inf_dir / f"{tile}.bin").read_bytes()
            if len(raw) != vc * 16 + tc * 12:
                raise StylizedError(f"{inf_dir / f'{tile}.bin'}: unexpected byte length")
            if _sha256_bytes(raw) != meta.get("sha256"):
                raise StylizedError(f"{inf_dir / f'{tile}.bin'}: SHA-256 mismatch")
            verts = np.frombuffer(raw[: vc * 16], dtype=VERTEX_DTYPE)
            tris = np.frombuffer(raw[vc * 16 :], dtype="<u4").reshape(tc, 3)
            raw_markers.extend(_extract_cable_markers_from_verts(verts, tris))
            v_parts.append(verts)
            t_parts.append(tris + offset)
            offset += vc

        m_verts = np.concatenate(v_parts)
        m_tris = np.concatenate(t_parts)
        payload = _pack_mesh(m_verts, m_tris)
        filename = f"{region}.bin"
        expected.add(filename)
        _replace(out_inf / filename, payload)
        entries.append(
            {
                "bounds_local": _bounds_dict(m_verts),
                "file": f"infrastructure/{filename}",
                "region": region,
                "sha256": _sha256_bytes(payload),
                "triangles": len(m_tris),
                "vertices": len(m_verts),
            }
        )

    _prune_stale_bins(out_inf, expected)
    if sampled is not None and world is not None:
        raw_markers = _filter_markers_min_agl(raw_markers, sampled, world, CABLE_MIN_AGL_M)
    dedup_markers = _dedup_markers(raw_markers, CABLE_DEDUP_RADIUS_M)
    landmarks.sort(
        key=lambda lm: (
            lm["kind"],
            lm["name"],
            lm["elevation_m"],
            lm["local"][0],
            lm["local"][1],
            lm["local"][2],
        )
    )
    progress(
        f"stylized: wrote {len(entries)} regional infra chunks, "
        f"{len(dedup_markers)} cable markers, {len(landmarks)} landmarks"
    )
    return {
        "cable_marker_positions": dedup_markers,
        "chunks": entries,
        "format": MESH_FORMAT,
    }, landmarks


# --------------------------------------------------------------------------- 3D carved rivers & lakes


def _barycentric_terrain_y_at_lv95(
    sampled: dict[str, _TileSampled], world: World, e: float, n: float
) -> float | None:
    """Evaluate exact terrain mesh Y at LV95 `(e, n)` across any sampled tile."""
    e_km = math.floor(e / TILE_M)
    n_km = math.floor(n / TILE_M)
    item = sampled.get(f"{e_km}-{n_km}")
    if item is None:
        return None
    lx, _, lz = world.to_local(e, n, world.height_offset)
    return _barycentric_terrain_y(item, world, lx, lz)


def _resample_polyline_en(
    pts: Sequence[Sequence[float]], max_step_m: float
) -> list[tuple[float, float]]:
    """Resample a 2D/3D polyline in LV95 `(E, N)` so every segment is `<= max_step_m`."""
    cleaned: list[tuple[float, float]] = []
    for raw in pts:
        e = float(raw[0])
        n = float(raw[1])
        if not (math.isfinite(e) and math.isfinite(n)):
            continue
        if not cleaned or math.hypot(e - cleaned[-1][0], n - cleaned[-1][1]) >= 0.05:
            cleaned.append((e, n))
    if len(cleaned) < 2:
        return []
    out: list[tuple[float, float]] = [cleaned[0]]
    for i in range(len(cleaned) - 1):
        e0, n0 = cleaned[i]
        e1, n1 = cleaned[i + 1]
        dist = math.hypot(e1 - e0, n1 - n0)
        if dist < 0.05:
            continue
        steps = max(1, math.ceil(dist / max_step_m))
        for k in range(1, steps + 1):
            t = k / steps
            out.append((e0 + t * (e1 - e0), n0 + t * (n1 - n0)))
    return out


def _extrude_water_ribbon(
    pts_en: Sequence[tuple[float, float]],
    width_m: float,
    sampled: dict[str, _TileSampled],
    world: World,
) -> tuple[np.ndarray, np.ndarray, str] | None:
    """Extrude a monotonic, flow-directed 3-point river ribbon (`mesh-water-f32-u32-le`)."""
    if len(pts_en) < 2:
        return None
    pts_3d = [(e, n, 0.0) for e, n in pts_en]
    normals = bridges._horizontal_left_normals(pts_3d)
    half_w = width_m * 0.5

    n_st = len(pts_en)
    cum_dist = [0.0] * n_st
    for i in range(1, n_st):
        cum_dist[i] = cum_dist[i - 1] + math.hypot(
            pts_en[i][0] - pts_en[i - 1][0], pts_en[i][1] - pts_en[i - 1][1]
        )

    bed_y: list[float | None] = []
    prev_y: float | None = None
    for e, n in pts_en:
        yc = _barycentric_terrain_y_at_lv95(sampled, world, e, n)
        if yc is None:
            bed_y.append(None)
            continue
        if prev_y is not None:
            yc = min(yc, prev_y)
        prev_y = yc
        bed_y.append(yc)

    station_verts: list[
        tuple[tuple[float, float, float, float], tuple[float, float, float, float], tuple[float, float, float, float], float, int]
        | None
    ] = []
    region_hits: list[str] = []
    for idx, ((e, n), (nx_l, ny_l)) in enumerate(zip(pts_en, normals, strict=True)):
        yb = bed_y[idx]
        if yb is None:
            station_verts.append(None)
            continue
        region_hits.append(_region_id(math.floor(e / TILE_M), math.floor(n / TILE_M)))

        # Compute local downstream slope >= 0 using monotonic bed elevation
        y_up, d_up = yb, cum_dist[idx]
        if idx > 0 and bed_y[idx - 1] is not None:
            y_up, d_up = bed_y[idx - 1], cum_dist[idx - 1]
        y_dn, d_dn = yb, cum_dist[idx]
        if idx + 1 < n_st and bed_y[idx + 1] is not None:
            y_dn, d_dn = bed_y[idx + 1], cum_dist[idx + 1]
        ds = d_dn - d_up
        slope = max(0.0, (y_up - y_dn) / ds) if ds > 1e-3 else 0.0
        rapids_u8 = round(min(1.0, max(0.0, slope / RIVER_MAX_RAPIDS_SLOPE)) * 255.0)

        y_surf = yb + WATER_RIBBON_LIFT_M
        le, ln = e + nx_l * half_w, n + ny_l * half_w
        re_, rn = e - nx_l * half_w, n - ny_l * half_w
        lx, _, lz = world.to_local(le, ln, world.height_offset)
        cx, _, cz = world.to_local(e, n, world.height_offset)
        rx, _, rz = world.to_local(re_, rn, world.height_offset)
        station_verts.append(
            (
                (lx, y_surf, lz, -1.0),
                (cx, y_surf, cz, 0.0),
                (rx, y_surf, rz, 1.0),
                cum_dist[idx],
                rapids_u8,
            )
        )

    if not region_hits:
        return None
    region = region_hits[0]

    verts_list: list[tuple[float, float, float, float, float, int, int, int, int]] = []
    tris_list: list[tuple[int, int, int]] = []
    st_idx: dict[int, int] = {}
    for idx, st in enumerate(station_verts):
        if st is None:
            continue
        p_l, p_c, p_r, v_flow, rapids_u8 = st
        st_idx[idx] = len(verts_list)
        for vx, vy, vz, u_bank in (p_l, p_c, p_r):
            verts_list.append(
                (vx, vy, vz, u_bank, v_flow, rapids_u8, 68, 74, MAT_WATER_RIVER)
            )

    for idx in range(len(station_verts) - 1):
        a = st_idx.get(idx)
        b = st_idx.get(idx + 1)
        if a is None or b is None:
            continue
        # Station offsets: +0=L, +1=C, +2=R; CCW upward triangles
        tris_list.extend(
            [
                (a + 0, a + 1, b + 1),
                (a + 0, b + 1, b + 0),
                (a + 1, a + 2, b + 2),
                (a + 1, b + 2, b + 1),
            ]
        )

    if not tris_list:
        return None
    v_arr = np.asarray(verts_list, dtype=WATER_VERTEX_DTYPE)
    t_arr = np.asarray(tris_list, dtype=np.uint32)
    return v_arr, t_arr, region


def _simplify_ring_en(ring: Sequence[Sequence[float]], min_step_m: float = 3.5) -> list[tuple[float, float]]:
    """Simplify a closed LV95 polygon ring to consecutive vertices `>= min_step_m` apart."""
    out: list[tuple[float, float]] = []
    for raw in ring:
        e, n = float(raw[0]), float(raw[1])
        if not (math.isfinite(e) and math.isfinite(n)):
            continue
        if not out or math.hypot(e - out[-1][0], n - out[-1][1]) >= min_step_m:
            out.append((e, n))
    while len(out) > 1 and math.hypot(out[0][0] - out[-1][0], out[0][1] - out[-1][1]) < min_step_m:
        out.pop()
    return out


def _triangulate_lake_polygon(
    ring: Sequence[Sequence[float]],
    sampled: dict[str, _TileSampled],
    world: World,
) -> tuple[np.ndarray, np.ndarray, str] | None:
    """Triangulate and drape an alpine lake polygon (`mesh-water-f32-u32-le`, `a=5`)."""
    pts = _simplify_ring_en(ring, min_step_m=3.5)
    if len(pts) < 3:
        return None
    area2 = sum(
        pts[i][0] * pts[(i + 1) % len(pts)][1] - pts[(i + 1) % len(pts)][0] * pts[i][1]
        for i in range(len(pts))
    )
    if abs(area2) < 1.0:
        return None
    if area2 < 0.0:
        pts.reverse()

    tri_idx = infrastructure.triangulate_ccw_ring_2d([(e, n, 0.0) for e, n in pts])
    if not tri_idx:
        return None

    # Track shore-ring vs interior vertices during subdivision (`0.0` interior -> `0.92` shore ring)
    work_pts = list(pts)
    is_shore: list[bool] = [True] * len(pts)
    shore_edges: set[tuple[int, int]] = {
        (min(i, (i + 1) % len(pts)), max(i, (i + 1) % len(pts))) for i in range(len(pts))
    }
    edge_mid: dict[tuple[int, int], int] = {}

    def _mid(ia: int, ib: int) -> int:
        key = (ia, ib) if ia < ib else (ib, ia)
        if key not in edge_mid:
            ea, na = work_pts[ia]
            eb, nb = work_pts[ib]
            m_idx = len(work_pts)
            edge_mid[key] = m_idx
            work_pts.append((0.5 * (ea + eb), 0.5 * (na + nb)))
            on_shore = key in shore_edges
            is_shore.append(on_shore)
            if on_shore:
                shore_edges.add((min(ia, m_idx), max(ia, m_idx)))
                shore_edges.add((min(ib, m_idx), max(ib, m_idx)))
        return edge_mid[key]

    cur_tris = list(tri_idx)
    for _level in range(3):
        next_tris: list[tuple[int, int, int]] = []
        changed = False
        for ia, ib, ic in cur_tris:
            ea, na = work_pts[ia]
            eb, nb = work_pts[ib]
            ec, nc = work_pts[ic]
            max_e = max(
                math.hypot(eb - ea, nb - na),
                math.hypot(ec - eb, nc - nb),
                math.hypot(ea - ec, na - nc),
            )
            if max_e > 12.0:
                mab = _mid(ia, ib)
                mbc = _mid(ib, ic)
                mca = _mid(ic, ia)
                next_tris.extend([(ia, mab, mca), (mab, ib, mbc), (mca, mbc, ic), (mab, mbc, mca)])
                changed = True
            else:
                next_tris.append((ia, ib, ic))
        cur_tris = next_tris
        if not changed:
            break

    # Ensure small ponds get at least an interior vertex (`u_bank = 0.0`) inside shore ring
    if cur_tris and all(is_shore):
        cent_tris: list[tuple[int, int, int]] = []
        for ia, ib, ic in cur_tris:
            ce = (work_pts[ia][0] + work_pts[ib][0] + work_pts[ic][0]) / 3.0
            cn = (work_pts[ia][1] + work_pts[ib][1] + work_pts[ic][1]) / 3.0
            cid = len(work_pts)
            work_pts.append((ce, cn))
            is_shore.append(False)
            cent_tris.extend([(ia, ib, cid), (ib, ic, cid), (ic, ia, cid)])
        cur_tris = cent_tris

    verts_list: list[tuple[float, float, float, float, float, int, int, int, int]] = []
    remap: dict[int, int] = {}
    region_hits: list[str] = []
    for idx, (e, n) in enumerate(work_pts):
        yc = _barycentric_terrain_y_at_lv95(sampled, world, e, n)
        if yc is None:
            continue
        remap[idx] = len(verts_list)
        region_hits.append(_region_id(math.floor(e / TILE_M), math.floor(n / TILE_M)))
        lx, _, lz = world.to_local(e, n, world.height_offset)
        u_bank = 0.92 if is_shore[idx] else 0.0
        verts_list.append(
            (lx, yc + WATER_RIBBON_LIFT_M, lz, u_bank, 0.0, 0, 68, 74, MAT_WATER_LAKE)
        )

    kept_tris: list[tuple[int, int, int]] = []
    for ia, ib, ic in cur_tris:
        ra, rb, rc = remap.get(ia), remap.get(ib), remap.get(ic)
        if ra is None or rb is None or rc is None:
            continue
        va, vb, vc = verts_list[ra], verts_list[rb], verts_list[rc]
        cross_y = (vb[2] - va[2]) * (vc[0] - va[0]) - (vb[0] - va[0]) * (vc[2] - va[2])
        if cross_y < 0.0:
            kept_tris.append((ra, rc, rb))
        elif cross_y > 0.0:
            kept_tris.append((ra, rb, rc))

    if not kept_tris or not region_hits:
        return None
    return (
        np.asarray(verts_list, dtype=WATER_VERTEX_DTYPE),
        np.asarray(kept_tris, dtype=np.uint32),
        region_hits[0],
    )


def _resolve_tlm_zip(tlm_zip: Path | str | None | object, source_root: Path) -> Path | None:
    if tlm_zip is _AUTO_TLM:
        sibling = (
            source_root.parent
            / "raw"
            / "swisstlm3d"
            / "2026-02"
            / "swisstlm3d_2026-02_2056_5728.gdb.zip"
        )
        if sibling.is_file():
            return sibling
        if DEFAULT_TLM_ZIP.is_file():
            return DEFAULT_TLM_ZIP
        return None
    if tlm_zip is None:
        return None
    p = Path(tlm_zip)
    if not p.is_file():
        raise StylizedError(f"{p}: swissTLM3D zip not found")
    return p


def _extract_tlm_water_features(
    zip_path: Path,
    sampled: dict[str, _TileSampled],
    normals_by_tile: dict[str, tuple[np.ndarray, np.ndarray, np.ndarray]],
) -> tuple[list[tuple[list[tuple[float, float]], float, float]], list[list]]:
    """Read directed rivers `(pts_en, width_m, carve_depth_m)` and lake rings from `zip_path`."""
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
            raise StylizedError(
                f"{zip_path}: expected one .gdb folder inside swisstlm3d zip, found {gdb_names!r}"
            )
        gdb = gdb_names[0]

    e_min = min(item.e_km for item in sampled.values()) * TILE_M
    e_max = (max(item.e_km for item in sampled.values()) + 1) * TILE_M
    n_min = min(item.n_km for item in sampled.values()) * TILE_M
    n_max = (max(item.n_km for item in sampled.values()) + 1) * TILE_M
    bbox = (e_min - 20.0, n_min - 20.0, e_max + 20.0, n_max + 20.0)

    vsi = f"/vsizip/{zip_path.resolve().as_posix()}/{gdb}"
    available = set(fiona.listlayers(vsi))

    def _line_parts(geom) -> list:
        if geom is None:
            return []
        if geom.type == "LineString":
            return [geom.coordinates]
        if geom.type == "MultiLineString":
            return list(geom.coordinates)
        return []

    rivers: list[tuple[list[tuple[float, float]], float, float]] = []
    if surfaces.FLIESSGEWAESSER in available:
        river_feats: list[tuple[str, dict, list]] = []
        with fiona.open(vsi, layer=surfaces.FLIESSGEWAESSER) as src:
            for feat in src.filter(bbox=bbox):
                props = feat.properties
                obj = props.get("OBJEKTART")
                ver = props.get("VERLAUF")
                if obj not in (0, surfaces.STREAM_OBJEKTART) or ver not in surfaces.STREAM_VERLAUF:
                    continue
                uuid = str(props.get("UUID") or "")
                parts = _line_parts(feat.geometry)
                if parts:
                    river_feats.append((uuid, dict(props), parts))
        river_feats.sort(key=lambda item: item[0])
        for _uuid, props, parts in river_feats:
            name = (props.get("NAME") or "").strip() if isinstance(props.get("NAME"), str) else ""
            obj = props.get("OBJEKTART")
            for part in parts:
                resamp = _resample_polyline_en(part, RIVER_RIBBON_STEP_M)
                if len(resamp) < 2:
                    continue
                if "Vispa" in name:
                    width_m, carve_depth_m = 11.0, 0.95
                elif name in ("Gornera", "Zmuttbach", "Findelbach", "Täschbach", "Triftbach") or obj == 0:
                    width_m, carve_depth_m = 6.0, 0.65
                else:
                    ny_vals: list[float] = []
                    for se, sn in resamp:
                        tile_key = f"{math.floor(se / TILE_M)}-{math.floor(sn / TILE_M)}"
                        t_item = sampled.get(tile_key)
                        if t_item is None:
                            continue
                        ny_grid = normals_by_tile[tile_key][1]
                        side = t_item.heights.shape[0]
                        col = min(side - 1, max(0, round((se - t_item.e_km * TILE_M) / t_item.spacing_m)))
                        row = min(side - 1, max(0, round(((t_item.n_km + 1) * TILE_M - sn) / t_item.spacing_m)))
                        ny_vals.append(float(ny_grid[row, col]))
                    if not ny_vals or float(np.median(ny_vals)) < 0.55:
                        continue
                    width_m, carve_depth_m = 2.8, 0.40
                rivers.append((resamp, width_m, carve_depth_m))

    lake_items: list[tuple[str, list]] = []
    if surfaces.BODENBEDECKUNG in available:
        with fiona.open(vsi, layer=surfaces.BODENBEDECKUNG) as src:
            for feat in src.filter(bbox=bbox):
                props = feat.properties
                if props.get("OBJEKTART") != 10:
                    continue
                geom = feat.geometry
                uuid = str(props.get("UUID") or "")
                if geom is None:
                    continue
                if geom.type == "Polygon":
                    lake_items.append((uuid, geom.coordinates[0]))
                elif geom.type == "MultiPolygon":
                    for poly in geom.coordinates:
                        lake_items.append((uuid, poly[0]))
    if "TLM_STEHENDES_GEWAESSER" in available:
        with fiona.open(vsi, layer="TLM_STEHENDES_GEWAESSER") as src:
            for feat in src.filter(bbox=bbox):
                geom = feat.geometry
                if geom is None:
                    continue
                uuid = str(feat.properties.get("UUID") or "")
                if geom.type == "Polygon":
                    lake_items.append((uuid, geom.coordinates[0]))
                elif geom.type == "MultiPolygon":
                    for poly in geom.coordinates:
                        lake_items.append((uuid, poly[0]))

    lake_items.sort(key=lambda item: item[0])
    return rivers, [ring for _uuid, ring in lake_items]


def _carve_rivers_into_sampled(
    sampled: dict[str, _TileSampled],
    rivers: Sequence[tuple[Sequence[tuple[float, float]], float, float]],
) -> None:
    """Depress riverbeds into `sampled[tile].heights` symmetrically across tile boundaries."""
    segs_by_tile: dict[str, list[tuple[float, float, float, float, float, float, float]]] = {}
    for pts_en, width_m, carve_depth_m in rivers:
        if len(pts_en) < 2 or carve_depth_m <= 0.0:
            continue
        half_w = width_m * 0.5
        outer_r = half_w + RIVER_CARVE_BANK_TAPER_M
        for i in range(len(pts_en) - 1):
            e0, n0 = pts_en[i]
            e1, n1 = pts_en[i + 1]
            ek0 = math.floor((min(e0, e1) - outer_r) / TILE_M)
            ek1 = math.floor((max(e0, e1) + outer_r) / TILE_M)
            nk0 = math.floor((min(n0, n1) - outer_r) / TILE_M)
            nk1 = math.floor((max(n0, n1) + outer_r) / TILE_M)
            seg = (e0, n0, e1, n1, half_w, outer_r, carve_depth_m)
            for ek in range(ek0, ek1 + 1):
                for nk in range(nk0, nk1 + 1):
                    tk = f"{ek}-{nk}"
                    if tk in sampled:
                        segs_by_tile.setdefault(tk, []).append(seg)

    for tile, segs in segs_by_tile.items():
        item = sampled[tile]
        side = item.heights.shape[0]
        s = item.spacing_m
        e_vec = item.e_km * TILE_M + np.arange(side, dtype=np.float64) * s
        n_vec = (item.n_km + 1) * TILE_M - np.arange(side, dtype=np.float64) * s
        max_carve = np.zeros((side, side), dtype=np.float64)
        for e0, n0, e1, n1, half_w, outer_r, carve_depth_m in segs:
            c0 = max(0, math.floor((min(e0, e1) - outer_r - item.e_km * TILE_M) / s))
            c1 = min(side, math.ceil((max(e0, e1) + outer_r - item.e_km * TILE_M) / s) + 1)
            r0 = max(0, math.floor(((item.n_km + 1) * TILE_M - (max(n0, n1) + outer_r)) / s))
            r1 = min(side, math.ceil(((item.n_km + 1) * TILE_M - (min(n0, n1) - outer_r)) / s) + 1)
            if r0 >= r1 or c0 >= c1:
                continue
            sub_e = e_vec[c0:c1][None, :]
            sub_n = n_vec[r0:r1][:, None]
            de = e1 - e0
            dn = n1 - n0
            seg_len2 = de * de + dn * dn
            if seg_len2 > 1e-9:
                t = np.clip(((sub_e - e0) * de + (sub_n - n0) * dn) / seg_len2, 0.0, 1.0)
            else:
                t = 0.0
            dist = np.hypot(sub_e - (e0 + t * de), sub_n - (n0 + t * dn))
            frac = np.clip(
                1.0 - np.maximum(0.0, dist - half_w) / RIVER_CARVE_BANK_TAPER_M, 0.0, 1.0
            )
            carve = np.where(dist <= outer_r, carve_depth_m * frac, 0.0)
            max_carve[r0:r1, c0:c1] = np.maximum(max_carve[r0:r1, c0:c1], carve)
        item.heights[:, :] = (item.heights.astype(np.float64) - max_carve).astype(np.float32)


def _fallback_surfaces_water(
    sampled: dict[str, _TileSampled],
    normals_by_tile: dict[str, tuple[np.ndarray, np.ndarray, np.ndarray]],
    world: World,
) -> dict[str, list[tuple[np.ndarray, np.ndarray]]]:
    """Emit subdivided `surfaces` class 2 water quads (`mesh-water-f32-u32-le`) when `tlm_zip` is absent."""
    by_region: dict[str, list[tuple[np.ndarray, np.ndarray]]] = {}
    for tile in sorted(sampled):
        item = sampled[tile]
        ny = normals_by_tile[tile][1]
        s = item.spacing_m
        region = _region_id(item.e_km, item.n_km)

        c2_flat = (item.classes == surfaces.WATER) & (ny >= 0.92)
        water_cells = c2_flat[:-1, :-1] | c2_flat[:-1, 1:] | c2_flat[1:, :-1] | c2_flat[1:, 1:]

        verts_list: list[tuple[float, float, float, float, float, int, int, int, int]] = []
        tris_list: list[tuple[int, int, int]] = []

        sr, sc = np.nonzero(water_cells)
        for rr, cc in zip(sr.tolist(), sc.tolist(), strict=True):
            e0 = item.e_km * TILE_M + cc * s
            n0 = (item.n_km + 1) * TILE_M - rr * s
            sub = 2
            sub_s = s / sub
            for dr in range(sub):
                for dc in range(sub):
                    se0 = e0 + dc * sub_s
                    se1 = se0 + sub_s
                    sn0 = n0 - dr * sub_s
                    sn1 = sn0 - sub_s
                    corners = ((se0, sn0), (se1, sn0), (se0, sn1), (se1, sn1))
                    base = len(verts_list)
                    for ce, cn in corners:
                        lx, _, lz = world.to_local(ce, cn, world.height_offset)
                        yt = _barycentric_terrain_y(item, world, lx, lz)
                        yv = (
                            yt
                            if yt is not None
                            else float(item.heights[rr, cc] - world.height_offset)
                        ) + WATER_RIBBON_LIFT_M
                        verts_list.append((lx, yv, lz, 0.0, 0.0, 0, 68, 74, MAT_WATER_RIVER))
                    # 0=NW, 1=NE, 2=SW, 3=SE -> CCW upward: (0, 3, 1), (0, 2, 3)
                    tris_list.append((base + 0, base + 3, base + 1))
                    tris_list.append((base + 0, base + 2, base + 3))

        if tris_list:
            by_region.setdefault(region, []).append(
                (np.asarray(verts_list, dtype=WATER_VERTEX_DTYPE), np.asarray(tris_list, dtype=np.uint32))
            )
    return by_region


def _build_roads_rivers(
    sampled: dict[str, _TileSampled],
    normals_by_tile: dict[str, tuple[np.ndarray, np.ndarray, np.ndarray]],
    world: World,
    out_dir: Path,
    tlm_zip: Path | None,
    progress: Progress,
    water_features: tuple[list[tuple[list[tuple[float, float]], float, float]], list[list]] | None = None,
) -> dict:
    """Emit regional 3D carved river & alpine lake chunks (`roads_rivers/r_<e5>_<n5>.bin`)."""
    by_region: dict[str, list[tuple[np.ndarray, np.ndarray]]] = {}
    if tlm_zip is not None:
        rivers, lake_rings = (
            water_features
            if water_features is not None
            else _extract_tlm_water_features(tlm_zip, sampled, normals_by_tile)
        )
        for resamp, width_m, _carve_depth_m in rivers:
            built = _extrude_water_ribbon(resamp, width_m, sampled, world)
            if built is not None:
                v_arr, t_arr, region = built
                by_region.setdefault(region, []).append((v_arr, t_arr))
        for ring in lake_rings:
            built_lake = _triangulate_lake_polygon(ring, sampled, world)
            if built_lake is not None:
                v_arr, t_arr, region = built_lake
                by_region.setdefault(region, []).append((v_arr, t_arr))
    else:
        by_region = _fallback_surfaces_water(sampled, normals_by_tile, world)

    out_rr = out_dir / "roads_rivers"
    out_rr.mkdir(parents=True, exist_ok=True)
    expected: set[str] = set()
    entries: list[dict] = []

    for region in sorted(by_region):
        parts = by_region[region]
        v_parts: list[np.ndarray] = []
        t_parts: list[np.ndarray] = []
        offset = 0
        for v_arr, t_arr in parts:
            if len(v_arr) == 0 or len(t_arr) == 0:
                continue
            v_parts.append(v_arr)
            t_parts.append(t_arr + offset)
            offset += len(v_arr)
        if not t_parts:
            continue
        verts = np.concatenate(v_parts)
        tris = np.concatenate(t_parts)
        payload = _pack_water_mesh(verts, tris)
        filename = f"{region}.bin"
        expected.add(filename)
        _replace(out_rr / filename, payload)
        entries.append(
            {
                "bounds_local": _bounds_dict(verts),
                "file": f"roads_rivers/{filename}",
                "region": region,
                "sha256": _sha256_bytes(payload),
                "triangles": len(tris),
                "vertices": len(verts),
            }
        )

    _prune_stale_bins(out_rr, expected)
    progress(f"stylized: wrote {len(entries)} regional water (rivers/lakes) chunks")
    return {"chunks": entries, "format": WATER_MESH_FORMAT}


# --------------------------------------------------------------------------- trees


def _barycentric_terrain_y(
    item: _TileSampled, world: World, x: float, z: float
) -> float | None:
    """Evaluate exact triangle height on `item`'s stylized terrain mesh at local `(x, z)`."""
    x_west, _, z_south = world.to_local(item.e_km * TILE_M, item.n_km * TILE_M, world.height_offset)
    x_east, _, z_north = world.to_local(
        (item.e_km + 1) * TILE_M, (item.n_km + 1) * TILE_M, world.height_offset
    )
    min_x = min(x_west, x_east)
    min_z = min(z_south, z_north)
    side = item.heights.shape[0]
    cells = side - 1
    fx = (x - min_x) / item.spacing_m
    fz = (z - min_z) / item.spacing_m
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
        # Upper-right triangle (NW, SE, NE): P = NW + u*(NE-NW) + v*(SE-NE)
        h_interp = h_nw + u * (h_ne - h_nw) + v * (h_se - h_ne)
    else:
        # Lower-left triangle (NW, SW, SE): P = NW + v*(SW-NW) + u*(SE-SW)
        h_interp = h_nw + v * (h_sw - h_nw) + u * (h_se - h_sw)
    return float(world.to_local(item.e_km * TILE_M, item.n_km * TILE_M, h_interp)[1])


def _build_trees(
    source_root: Path,
    sampled: dict[str, _TileSampled],
    normals_by_tile: dict[str, tuple[np.ndarray, np.ndarray, np.ndarray]],
    blocked_by_tile: dict[str, np.ndarray],
    pad_xz: Sequence[tuple[float, float]],
    world: World,
    world_sha256: str,
    out_dir: Path,
    progress: Progress,
    raw_surfaces_cache: dict[str, tuple[np.ndarray, float] | None] | None = None,
) -> dict:
    """Subsample filtered summer trees into `stylized_trees.bin` (`<4f`: `x, y, z, scale_and_tint`)."""
    tr_dir = source_root / "trees"
    kept: list[tuple[float, float, float, float]] = []

    for tile in sorted(sampled):
        j_path = tr_dir / f"{tile}.json"
        if not j_path.is_file():
            continue
        meta = _read_json(j_path, f"trees sidecar {tile}")
        if meta.get("world_sha256") != world_sha256:
            raise StylizedError(f"{j_path}: world_sha256 mismatch")
        count = int(meta.get("tree_count", 0))
        if count <= 0:
            continue
        bin_path = tr_dir / f"{tile}.bin"
        raw = bin_path.read_bytes()
        if len(raw) != count * 20:
            raise StylizedError(f"{bin_path}: expected {count * 20} bytes, found {len(raw)}")
        if _sha256_bytes(raw) != meta.get("sha256"):
            raise StylizedError(f"{bin_path}: SHA-256 mismatch")

        arr = np.frombuffer(raw, dtype="<f4").reshape(count, 5)
        item = sampled[tile]
        raw_surf = (
            raw_surfaces_cache.get(tile)
            if raw_surfaces_cache is not None and tile in raw_surfaces_cache
            else _read_raw_surface_classes(source_root, tile, world_sha256)
        )
        valid, _row, _col, y_out_all = _filter_tree_points(
            arr, item, world, normals_by_tile[tile][1], blocked_by_tile[tile], pad_xz,
            raw_surfaces=raw_surf,
        )
        if not np.any(valid):
            continue
        arr = arr[valid]
        y_out_arr = y_out_all[valid]

        cell = TREE_VALLEY_CELL_M if tile in boundaries.VALLEY_FLOOR_TILES else TREE_OUTER_CELL_M
        gx = np.floor(arr[:, 0] / cell).astype(np.int32)
        gz = np.floor(arr[:, 2] / cell).astype(np.int32)
        # Sort by (gx, gz, -height, x, z) so tallest valid tree per cell wins deterministically
        order = np.lexsort((arr[:, 2], arr[:, 0], -arr[:, 3], gz, gx))
        sorted_arr = arr[order]
        sorted_y = y_out_arr[order]
        s_gx = gx[order]
        s_gz = gz[order]
        cell_keys = (s_gx.astype(np.int64) << 32) | (s_gz.astype(np.int64) & 0xFFFFFFFF)
        _, first_idx = np.unique(cell_keys, return_index=True)

        for row, y_val in zip(sorted_arr[first_idx], sorted_y[first_idx], strict=True):
            tx = float(row[0])
            tz = float(row[2])
            height_m = float(row[3])
            y_out = float(y_val)

            h_int = max(3, min(40, round(height_m)))
            # Pure summer green palette: tint strictly in [0.05, 0.45] (< 0.5)
            h_hash = math.floor(tx * 7.0) * 73856093 ^ math.floor(tz * 7.0) * 19349663
            tint_frac = _SUMMER_TREE_TINTS[h_hash % len(_SUMMER_TREE_TINTS)]
            scale_and_tint = float(np.float32(h_int + tint_frac))
            kept.append((tx, y_out, tz, scale_and_tint))

    kept.sort(key=lambda t: (t[0], t[2], t[1], t[3]))
    if kept:
        out_arr = np.asarray(kept, dtype="<f4")
        payload = out_arr.tobytes()
    else:
        payload = b""
    filename = "stylized_trees.bin"
    _replace(out_dir / filename, payload)
    progress(f"stylized: wrote {filename} ({len(kept)} trees)")
    return {
        "count": len(kept),
        "file": filename,
        "format": TREES_FORMAT,
        "sha256": _sha256_bytes(payload),
    }


# --------------------------------------------------------------------------- top-level entry


def _resolve_osm_pistes_path(
    osm_pistes_path: Path | str | None | object, source_root: Path
) -> Path | None:
    if osm_pistes_path is _AUTO_OSM_PISTES:
        sibling = source_root.parent / "raw" / "osm_pistes" / "zermatt_downhill.json"
        if sibling.is_file():
            return sibling
        if osm_pistes.DEFAULT_CACHE_PATH.is_file():
            return osm_pistes.DEFAULT_CACHE_PATH
        return None
    if osm_pistes_path is None:
        return None
    p = Path(osm_pistes_path)
    if not p.is_file():
        raise StylizedError(f"{p}: OSM pistes JSON not found")
    return p


def build_stylized(
    *,
    world_path: Path | str = WORLD_DEFAULT_PATH,
    source_root: Path | str = DEFAULT_SOURCE_ROOT,
    surroundings_dir: Path | str | None = DEFAULT_SURROUNDINGS_DIR,
    out_dir: Path | str = DEFAULT_OUT,
    profile: str = PROFILE,
    tiles: Sequence[str] | None = None,
    workers: int | None = None,
    tlm_zip: Path | str | None | object = _AUTO_TLM,
    osm_pistes_path: Path | str | None | object = _AUTO_OSM_PISTES,
    progress: Progress | None = None,
) -> Path:
    """Build all stylized low-poly map chunks, trees, landmarks, and `manifest.json`."""
    if profile != PROFILE:
        raise StylizedError(f"unsupported profile {profile!r}, expected {PROFILE!r}")
    say = progress or (lambda _msg: None)
    w_path = Path(world_path)
    world_raw = read_config_bytes(w_path)
    world = parse_world(world_raw, w_path)
    if world.mapping != OWNER_AXES:
        raise StylizedError(f"{w_path}: stylized profile requires axes x=+e, y=+h, z=-n")
    world_sha256 = _sha256_bytes(world_raw)
    world_json = json.loads(world_raw.decode("utf-8"))

    src = Path(source_root)
    resolved_tlm = _resolve_tlm_zip(tlm_zip, src)
    resolved_pistes = _resolve_osm_pistes_path(osm_pistes_path, src)
    out = Path(out_dir)
    out.mkdir(parents=True, exist_ok=True)
    terrain_dir = src / "terrain"
    if not terrain_dir.is_dir():
        raise StylizedError(f"{terrain_dir}: source terrain directory missing")

    if tiles is not None:
        selected = sorted(set(tiles))
    else:
        selected = sorted(p.stem for p in terrain_dir.glob("*.json"))
    if not selected:
        raise StylizedError(f"{terrain_dir}: no terrain tiles found")

    tasks = [(t, src, w_path, _tier_spacing_for_tile(t), world_sha256) for t in selected]
    worker_count = min(DEFAULT_WORKERS, max(1, os.cpu_count() or 1)) if workers is None else workers
    if worker_count < 1:
        raise StylizedError(f"workers must be >= 1, found {worker_count!r}")

    say(f"stylized: sampling {len(tasks)} tiles (workers={worker_count})...")
    sampled: dict[str, _TileSampled] = {}
    if worker_count > 1 and len(tasks) > 16:
        with ProcessPoolExecutor(max_workers=worker_count) as pool:
            for item in pool.map(_sample_single_tile, tasks):
                sampled[item.tile] = item
    else:
        for task in tasks:
            item = _sample_single_tile(task)
            sampled[item.tile] = item

    initial_normals = {tile: _compute_tile_normals(tile, sampled) for tile in sampled}
    water_features = (
        _extract_tlm_water_features(resolved_tlm, sampled, initial_normals)
        if resolved_tlm is not None
        else None
    )
    if water_features is not None and water_features[0]:
        say(f"stylized: carving {len(water_features[0])} river channels into terrain...")
        _carve_rivers_into_sampled(sampled, water_features[0])
    normals_by_tile = {tile: _compute_tile_normals(tile, sampled) for tile in sampled}

    infra_block, landmarks = _build_infrastructure(
        src, selected, world_sha256, out, say, sampled=sampled, world=world
    )
    pad_xz = [
        (float(lm["local"][0]), float(lm["local"][2]))
        for lm in landmarks
        if lm["kind"] in ("heliport", "hut")
    ]
    blocked_by_tile = {
        tile: _blocked_water_glacier_3x3(item.classes) for tile, item in sampled.items()
    }
    _populate_settlement_masks(sampled, src, world, world_sha256, resolved_tlm)
    raw_surfaces_cache = _populate_forest_masks(
        sampled, normals_by_tile, blocked_by_tile, pad_xz, src, world, world_sha256
    )

    terrain_block = _build_terrain_chunks(
        sampled, normals_by_tile, src, world, world_sha256, out, say
    )
    roads_rivers_block = _build_roads_rivers(
        sampled,
        normals_by_tile,
        world,
        out,
        resolved_tlm,
        say,
        water_features=water_features,
    )
    sur_dir = Path(surroundings_dir) if surroundings_dir is not None else None
    surroundings_block = _build_surroundings(sur_dir, world, world_sha256, out, say)
    buildings_block = _build_buildings(src, selected, world_sha256, out, say)
    bridges_block = _build_bridges(src, selected, world_sha256, out, say)
    trees_block = _build_trees(
        src,
        sampled,
        normals_by_tile,
        blocked_by_tile,
        pad_xz,
        world,
        world_sha256,
        out,
        say,
        raw_surfaces_cache=raw_surfaces_cache,
    )
    transit_block = stylized_transit.extract_transit_routes(resolved_tlm, world, selected)

    pistes_block: dict | None = None
    piste_markers_block: dict | None = None
    has_pistes = False
    if resolved_pistes is not None:
        overpass_data = osm_pistes.load_cached_pistes(resolved_pistes)
        sampler = osm_pistes.SampledTerrainSampler(sampled, normals_by_tile, world)
        pistes_block, piste_markers_block, has_pistes = osm_pistes.build_pistes_from_overpass(
            overpass_data, sampler, world, out, progress=say
        )

    attribution = (
        osm_pistes.COMBINED_ATTRIBUTION if has_pistes else osm_pistes.SWISSTOPO_ATTRIBUTION
    )
    manifest = {
        "attribution": attribution,
        "bridges": bridges_block,
        "buildings": buildings_block,
        "infrastructure": infra_block,
        "landmarks": landmarks,
        "profile": PROFILE,
        "roads_rivers": roads_rivers_block,
        "schema": SCHEMA,
        "surroundings": surroundings_block,
        "terrain": terrain_block,
        "transit": transit_block,
        "trees": trees_block,
        "world": world_json,
        "world_sha256": world_sha256,
    }
    if has_pistes and pistes_block is not None and piste_markers_block is not None:
        manifest["piste_markers"] = piste_markers_block
        manifest["pistes"] = pistes_block
    manifest_path = out / "manifest.json"
    _replace(manifest_path, _json_bytes(manifest))
    say(f"stylized: wrote {manifest_path}")
    return manifest_path
