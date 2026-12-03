"""Stylized low-poly Zermatt map emitter (`--profile stylized_lowpoly`).

Builds deterministic, flat-shaded world assets from the per-tile source cache
(`<source_root>`) and optional 60 x 50 km surroundings (`<surroundings_dir>`) into
`<out_dir>` for `games/air_zermatt/`:

1. Faceted 3-tier regional terrain chunks (`terrain/r_<e5>_<n5>.bin`, `mesh-rgba-f32-u32-le`):
   - 25 valley tiles (`VALLEY_FLOOR_TILES`) subsampled to `5.0 m` (`200 x 200` cells)
   - Iconic alpine ring + peaks (`ICONIC_ALPINE_TILES`) subsampled to `10.0 m` (`100 x 100` cells)
   - Outer municipality tiles subsampled to `20.0 m` (`50 x 50` cells)
   - Bit-identical boundary vertices, 2:1 T-junction edge stitching at `5 m / 10 m` and
     `10 m / 20 m` tier transitions, and downward perimeter skirts so zero cracks occur
   - Per-chunk `10.0 m` (`501 x 501` float32) Jolt `HeightMapShape3D` collision grids
     (`terrain/r_<e5>_<n5>_col.f32`)
   - Dry inner-Alpine Valais palette + settlement cobble/gravel settlement mask from
     `TLM_VERKEHRSAREAL`, `TLM_NUTZUNGSAREAL`, and dilated `swissBUILDINGS3D` footprints
2. Stylized `60 x 50 km` surroundings (`stylized_surroundings.bin`, `mesh-rgba-f32-u32-le`):
   - `50 m` surroundings heights decimated by stride `2` to `100.0 m` facets outside the
     municipality NaN cutout, plus cutout perimeter skirts
3. Extended Walliser chalets (`buildings/r_<e5>_<n5>.bin`, `mesh-chalet-f32-u32-le`,
   24 bytes/vert `<5f4B` with `u_m`, `h_rel_m`, archetype `a` and pitched `Steinplatten`
   overhanging gable roofs on flat-roofed chalets), `bridges`, `infrastructure`,
   `roads_rivers`, `stylized_trees.bin` (0 glacier trees), and `transit` 3D splines.
4. Deterministic SHA-256 `manifest.json` embedding `config/world.json` (`CLAUDE.md` Hard
   Rules 4 and 5).
"""

from __future__ import annotations

import hashlib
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
from PIL import Image

from mattini import boundaries, bridges, infrastructure, stylized_transit, surfaces
from mattini.terrain import OWNER_AXES
from mattini.world import DEFAULT_PATH as WORLD_DEFAULT_PATH
from mattini.world import REPO, World, parse_world, read_config_bytes

SCHEMA = 1
PROFILE = "stylized_lowpoly"
MESH_FORMAT = "mesh-rgba-f32-u32-le"
CHALET_MESH_FORMAT = "mesh-chalet-f32-u32-le"
TREES_FORMAT = "stylized-trees-f32x4-le"
TILE_M = 1000
REGION_KM = 5
VALLEY_SPACING_M = 5.0
ICONIC_SPACING_M = 10.0
OUTER_SPACING_M = 20.0
COLLISION_SIDE = 501
COLLISION_SPACING_M = 10.0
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
ROAD_RIBBON_STEP_M = 5.0
ROAD_RIBBON_LIFT_M = 0.16
WATER_RIBBON_LIFT_M = 0.14
CABLE_MIN_SPAN_M = 25.0
CABLE_MARKER_STEP_M = 75.0
CABLE_DEDUP_RADIUS_M = 6.0
DEFAULT_WORKERS = 8

DEFAULT_OUT = REPO / "games" / "air_zermatt" / "assets" / "generated"
DEFAULT_SOURCE_ROOT = REPO / "data" / "source"
DEFAULT_SURROUNDINGS_DIR = REPO / "game" / "assets" / "generated" / "surroundings"
DEFAULT_TLM_ZIP = (
    REPO / "data" / "raw" / "swisstlm3d" / "2026-02" / "swisstlm3d_2026-02_2056_5728.gdb.zip"
)
_AUTO_TLM = object()
_SUMMER_TREE_TINTS = (0.06, 0.14, 0.22, 0.30, 0.38, 0.44)

TILE_ID = re.compile(r"([0-9]+)-([0-9]+)")

# Material byte `a` in `<3f4B` for terrain & roads
MAT_TERRAIN_MATTE = 0
MAT_TERRAIN_GLACIER = 1
MAT_TERRAIN_WATER = 2
MAT_TERRAIN_ROAD = 3

# Settlement mask codes
SETTLEMENT_NONE = 0
SETTLEMENT_GRAVEL = 1
SETTLEMENT_COBBLE = 2

# Chalet archetype / roof sentinel byte `a` in `<5f4B` (`mesh-chalet-f32-u32-le`)
CHALET_ARCH_TIMBER = 0
CHALET_ARCH_GRAND_HOTEL = 1
CHALET_ARCH_MAZOT = 2
CHALET_ROOF_SENTINEL = 10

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

CHALET_VERTEX_DTYPE = np.dtype(
    [
        ("x", "<f4"),
        ("y", "<f4"),
        ("z", "<f4"),
        ("u_m", "<f4"),
        ("h_rel_m", "<f4"),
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
    """Populate `settlement` cobble/gravel mask per tile from buildings + TLM areal plazas."""
    b_dir = source_root / "buildings"
    building_pts_by_tile: dict[str, tuple[np.ndarray, np.ndarray]] = {}
    if b_dir.is_dir():
        for tile in sorted(sampled):
            j_path = b_dir / f"{tile}.json"
            if not j_path.is_file():
                continue
            meta = _read_json(j_path, f"buildings sidecar {tile}")
            if meta.get("world_sha256") != world_sha256:
                continue
            vc = int(meta.get("vertex_count", 0))
            tc = int(meta.get("triangle_count", 0))
            if vc <= 0 or tc <= 0:
                continue
            raw = (b_dir / f"{tile}.bin").read_bytes()
            xyz = np.frombuffer(raw[: vc * 12], dtype="<f4").reshape(vc, 3)
            tris = np.frombuffer(raw[vc * 12 :], dtype="<u4").reshape(tc, 3)
            # Sample footprint points: vertices + triangle centroids + edge midpoints
            c_xyz = xyz[tris].mean(axis=1)
            m01 = 0.5 * (xyz[tris[:, 0]] + xyz[tris[:, 1]])
            m12 = 0.5 * (xyz[tris[:, 1]] + xyz[tris[:, 2]])
            m20 = 0.5 * (xyz[tris[:, 2]] + xyz[tris[:, 0]])
            all_xyz = np.vstack([xyz, c_xyz, m01, m12, m20])
            # Convert local (x, z) -> LV95 (E, N) (axes x=+e, z=-n)
            be = world.origin_e + all_xyz[:, 0].astype(np.float64)
            bn = world.origin_n - all_xyz[:, 2].astype(np.float64)
            building_pts_by_tile[tile] = (be, bn)

    cobble_r2 = SETTLEMENT_COBBLE_RADIUS_M * SETTLEMENT_COBBLE_RADIUS_M
    gravel_r2 = SETTLEMENT_GRAVEL_RADIUS_M * SETTLEMENT_GRAVEL_RADIUS_M

    for tile, item in sorted(sampled.items()):
        side = item.heights.shape[0]
        s = item.spacing_m
        e_vec = item.e_km * TILE_M + np.arange(side, dtype=np.float64) * s
        n_vec = (item.n_km + 1) * TILE_M - np.arange(side, dtype=np.float64) * s
        e_coords, n_coords = np.meshgrid(e_vec, n_vec)

        # Dilate building footprints from self + 8 neighbors
        be_parts: list[np.ndarray] = []
        bn_parts: list[np.ndarray] = []
        for de in (-1, 0, 1):
            for dn in (-1, 0, 1):
                nb_pts = building_pts_by_tile.get(f"{item.e_km + de}-{item.n_km + dn}")
                if nb_pts is not None:
                    be_parts.append(nb_pts[0])
                    bn_parts.append(nb_pts[1])
        if be_parts:
            be_all = np.concatenate(be_parts)
            bn_all = np.concatenate(bn_parts)
            tile_e0 = item.e_km * TILE_M - SETTLEMENT_GRAVEL_RADIUS_M
            tile_e1 = (item.e_km + 1) * TILE_M + SETTLEMENT_GRAVEL_RADIUS_M
            tile_n0 = item.n_km * TILE_M - SETTLEMENT_GRAVEL_RADIUS_M
            tile_n1 = (item.n_km + 1) * TILE_M + SETTLEMENT_GRAVEL_RADIUS_M
            in_box = (be_all >= tile_e0) & (be_all <= tile_e1) & (bn_all >= tile_n0) & (bn_all <= tile_n1)
            be_loc = be_all[in_box]
            bn_loc = bn_all[in_box]
            if len(be_loc) > 0:
                # Spatial bucket at 10 m cells so distance queries stay O(N) even in dense Zermatt
                cell_sz = 10.0
                buckets: dict[tuple[int, int], list[int]] = {}
                gx_b = np.floor(be_loc / cell_sz).astype(np.int32)
                gy_b = np.floor(bn_loc / cell_sz).astype(np.int32)
                for idx_b in range(len(be_loc)):
                    buckets.setdefault((int(gx_b[idx_b]), int(gy_b[idx_b])), []).append(idx_b)
                bucket_arr = {k: np.asarray(v, dtype=np.int32) for k, v in buckets.items()}
                for (bx, by), idxs in bucket_arr.items():
                    pts_e = be_loc[idxs]
                    pts_n = bn_loc[idxs]
                    c0 = max(0, math.floor((bx * cell_sz - SETTLEMENT_GRAVEL_RADIUS_M - item.e_km * TILE_M) / s))
                    c1 = min(side, math.ceil(((bx + 1) * cell_sz + SETTLEMENT_GRAVEL_RADIUS_M - item.e_km * TILE_M) / s) + 1)
                    r0 = max(0, math.floor(((item.n_km + 1) * TILE_M - ((by + 1) * cell_sz + SETTLEMENT_GRAVEL_RADIUS_M)) / s))
                    r1 = min(side, math.ceil(((item.n_km + 1) * TILE_M - (by * cell_sz - SETTLEMENT_GRAVEL_RADIUS_M)) / s) + 1)
                    if r0 >= r1 or c0 >= c1:
                        continue
                    sub_e = e_coords[r0:r1, c0:c1]
                    sub_n = n_coords[r0:r1, c0:c1]
                    d2 = (sub_e[..., None] - pts_e[None, None, :]) ** 2 + (
                        sub_n[..., None] - pts_n[None, None, :]
                    ) ** 2
                    min_d2 = d2.min(axis=2)
                    sub_v = item.settlement[r0:r1, c0:c1]
                    sub_v[min_d2 <= gravel_r2] = np.maximum(sub_v[min_d2 <= gravel_r2], SETTLEMENT_GRAVEL)
                    sub_v[min_d2 <= cobble_r2] = SETTLEMENT_COBBLE

    # Overlay TLM_VERKEHRSAREAL + TLM_NUTZUNGSAREAL polygons
    if tlm_zip is not None:
        areal_polys = _extract_tlm_areal_polygons(tlm_zip, sampled)
        for zone, (re0, re1, rn0, rn1), rings in areal_polys:
            e_k0 = math.floor(re0 / TILE_M)
            e_k1 = math.floor(re1 / TILE_M)
            n_k0 = math.floor(rn0 / TILE_M)
            n_k1 = math.floor(rn1 / TILE_M)
            for ek in range(e_k0, e_k1 + 1):
                for nk in range(n_k0, n_k1 + 1):
                    item = sampled.get(f"{ek}-{nk}")
                    if item is None:
                        continue
                    side = item.heights.shape[0]
                    s = item.spacing_m
                    c0 = max(0, math.floor((re0 - ek * TILE_M) / s))
                    c1 = min(side, math.ceil((re1 - ek * TILE_M) / s) + 1)
                    r0 = max(0, math.floor(((nk + 1) * TILE_M - rn1) / s))
                    r1 = min(side, math.ceil(((nk + 1) * TILE_M - rn0) / s) + 1)
                    if r0 >= r1 or c0 >= c1:
                        continue
                    e_sub = ek * TILE_M + np.arange(c0, c1, dtype=np.float64) * s
                    n_sub = (nk + 1) * TILE_M - np.arange(r0, r1, dtype=np.float64) * s
                    eg, ng = np.meshgrid(e_sub, n_sub)
                    mask = _points_in_rings_grid(eg, ng, rings)
                    if np.any(mask):
                        sub_v = item.settlement[r0:r1, c0:c1]
                        sub_v[mask] = np.maximum(sub_v[mask], zone)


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
) -> tuple[np.ndarray, np.ndarray, np.ndarray, np.ndarray]:
    """Compute dry inner-Alpine Valais sRGB vertex colors `(r, g, b, a)` for `(R, C)` grid."""
    rows, cols = heights.shape
    r = np.zeros((rows, cols), dtype=np.float32)
    g = np.zeros((rows, cols), dtype=np.float32)
    b = np.zeros((rows, cols), dtype=np.float32)
    mat = np.full((rows, cols), MAT_TERRAIN_MATTE, dtype=np.uint8)

    # Deterministic subtle facet tone jitter (-3.5..+3.5 RGB) from quantized 5 m world coords
    cell_hash = (
        (np.rint(e_coords / 5.0).astype(np.int64) * 73856093)
        ^ (np.rint(n_coords / 5.0).astype(np.int64) * 19349663)
    ) & 7
    jitter = cell_hash.astype(np.float32) - 3.5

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

    # 2. Explicit swissTLM3D surface classes (roads/paths & steep creeks live in `roads_rivers`)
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

    # Class 2: Flat valley water / lake beds only (steep hillside creeks excluded -> `roads_rivers`)
    c2_flat = (classes == surfaces.WATER) & (normal_y >= 0.92)
    r = np.where(c2_flat, 46.0, r)
    g = np.where(c2_flat, 166.0, g)
    b = np.where(c2_flat, 188.0, b)
    mat = np.where(c2_flat, MAT_TERRAIN_WATER, mat)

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


def _build_tile_mesh_part(
    tile: str,
    sampled: dict[str, _TileSampled],
    normals_by_tile: dict[str, tuple[np.ndarray, np.ndarray, np.ndarray]],
    world: World,
    region_tiles: set[str],
    base_offset: int,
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


def _build_terrain_chunks(
    sampled: dict[str, _TileSampled],
    normals_by_tile: dict[str, tuple[np.ndarray, np.ndarray, np.ndarray]],
    world: World,
    out_dir: Path,
    progress: Progress,
) -> dict:
    """Group terrain tiles into regional 5 km x 5 km `mesh-rgba-f32-u32-le` + `10 m` collision chunks."""
    regions: dict[str, list[str]] = {}
    for tile in sorted(sampled):
        e_km, n_km = _parse_tile(tile)
        regions.setdefault(_region_id(e_km, n_km), []).append(tile)

    terrain_dir = out_dir / "terrain"
    terrain_dir.mkdir(parents=True, exist_ok=True)
    expected_files: set[str] = set()
    chunk_entries: list[dict] = []

    progress(f"stylized: writing {len(regions)} regional terrain + collision chunks...")
    for region in sorted(regions):
        tiles = sorted(regions[region])
        region_set = set(tiles)
        v_parts: list[np.ndarray] = []
        t_parts: list[np.ndarray] = []
        offset = 0
        for tile in tiles:
            tv, tt, offset = _build_tile_mesh_part(
                tile, sampled, normals_by_tile, world, region_set, offset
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

        chunk_entries.append(
            {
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
    return {
        "bounds_local": _bounds_dict(verts),
        "file": filename,
        "format": MESH_FORMAT,
        "sha256": _sha256_bytes(payload),
        "spacing_m": spacing,
        "triangles": len(tris),
        "vertices": len(verts),
    }


# --------------------------------------------------------------------------- buildings & bridges


_CHALET_TIMBER_PALETTE = (
    (164, 118, 76),  # warm alpine larch timber
    (148, 102, 66),  # weathered Valais timber
    (178, 134, 88),  # sunlit larch chalet
)
_CHALET_HOTEL_PALETTE = (
    (214, 206, 192),  # Bahnhofstrasse Grand Hotel limestone
    (204, 196, 182),  # warm alpine plaster
    (222, 214, 200),  # bright stucco hotel
)
_CHALET_MAZOT_PALETTE = (
    (94, 68, 48),   # dark sun-burned Hinterdorf larch
    (82, 58, 42),   # aged dark Valais mazot
    (108, 78, 54),  # smoked barn timber
)
_STEINPLATTEN_ROOF_PALETTE = (
    (106, 112, 120),  # silver-quartzite Steinplatten
    (96, 102, 110),   # dark Valais gneiss slab
    (118, 122, 128),  # bright silver-quartzite
    (88, 94, 102),    # weathered slate shingle
)


def _pack_chalet_mesh(verts: np.ndarray, tris: np.ndarray) -> bytes:
    v_arr = np.ascontiguousarray(verts, dtype=CHALET_VERTEX_DTYPE)
    t_arr = np.ascontiguousarray(tris, dtype="<u4")
    return v_arr.tobytes() + t_arr.tobytes()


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


def _connected_building_slices(
    xyz: np.ndarray, tris: np.ndarray
) -> list[tuple[np.ndarray, np.ndarray]]:
    """Split a raw building mesh into per-building `(xyz, tris)` slices when sidecar lacks metadata."""
    n_v = len(xyz)
    parent = list(range(n_v))

    def _find(x: int) -> int:
        while parent[x] != x:
            parent[x] = parent[parent[x]]
            x = parent[x]
        return x

    for a, b, c in tris.tolist():
        ra, rb, rc = _find(a), _find(b), _find(c)
        if ra != rb:
            parent[rb] = ra
        if ra != rc:
            parent[rc] = ra

    groups: dict[int, list[int]] = {}
    for t_idx, (a, _, _) in enumerate(tris.tolist()):
        groups.setdefault(_find(a), []).append(t_idx)

    out: list[tuple[np.ndarray, np.ndarray]] = []
    for root in sorted(groups):
        t_sub = tris[groups[root]]
        u_vids, inv = np.unique(t_sub, return_inverse=True)
        out.append((xyz[u_vids], inv.reshape(-1, 3).astype(np.uint32)))
    return out


def _add_pitched_gable_roof(
    b_xyz: np.ndarray, b_tris: np.ndarray
) -> tuple[np.ndarray, np.ndarray, np.ndarray] | None:
    """Build an overhanging Steinplatten gable roof + gable infill walls if building is flat-roofed."""
    ny = _triangle_normals_y(b_xyz, b_tris)
    roof_mask = ny > 0.2
    if not np.any(roof_mask) or not np.all(ny[roof_mask] > 0.97):
        return None

    roof_vids = np.unique(b_tris[roof_mask].ravel())
    roof_pts = b_xyz[roof_vids].astype(np.float64)
    xz = roof_pts[:, [0, 2]]
    if len(xz) < 3:
        return None
    y_roof = float(roof_pts[:, 1].max())
    center = xz.mean(axis=0)
    rel = xz - center
    cov = np.cov(rel.T) if len(rel) >= 3 else np.eye(2)
    eigvals, eigvecs = np.linalg.eigh(cov)
    major = eigvecs[:, int(np.argmax(eigvals))]
    ux, uz = float(major[0]), float(major[1])
    norm_u = math.hypot(ux, uz)
    if norm_u < 1e-8:
        ux, uz = 1.0, 0.0
    else:
        ux, uz = ux / norm_u, uz / norm_u
    # w_axis x u_axis == +Y -> wx = -uz, wz = ux
    wx, wz = -uz, ux

    u_proj = rel[:, 0] * ux + rel[:, 1] * uz
    w_proj = rel[:, 0] * wx + rel[:, 1] * wz
    u_min, u_max = float(u_proj.min()), float(u_proj.max())
    w_min, w_max = float(w_proj.min()), float(w_proj.max())
    span_u = u_max - u_min
    span_w = w_max - w_min
    if span_u < 2.0 or span_w < 2.0:
        return None

    overhang_m = 0.70
    slab_t = 0.26
    ridge_h = max(1.0, min(4.0, span_w * 0.5 * 0.42))
    u0, u1 = u_min - overhang_m, u_max + overhang_m
    w0, w1 = w_min - overhang_m, w_max + overhang_m
    w_mid = 0.5 * (w0 + w1)
    y_eave = y_roof - 0.16
    y_ridge = y_roof + ridge_h

    def _pt(u: float, y: float, w: float) -> list[float]:
        return [
            float(center[0] + u * ux + w * wx),
            float(y),
            float(center[1] + u * uz + w * wz),
        ]

    # 12 roof slab vertices (0..5 top, 6..11 soffit) + 6 gable infill vertices (12..17)
    verts_list = [
        _pt(u0, y_eave, w0),         # 0
        _pt(u1, y_eave, w0),         # 1
        _pt(u1, y_ridge, w_mid),     # 2
        _pt(u0, y_ridge, w_mid),     # 3
        _pt(u1, y_eave, w1),         # 4
        _pt(u0, y_eave, w1),         # 5
        _pt(u0, y_eave - slab_t, w0),     # 6
        _pt(u1, y_eave - slab_t, w0),     # 7
        _pt(u1, y_ridge - slab_t, w_mid), # 8
        _pt(u0, y_ridge - slab_t, w_mid), # 9
        _pt(u1, y_eave - slab_t, w1),     # 10
        _pt(u0, y_eave - slab_t, w1),     # 11
        # Gable infill walls flush with building ends u_min, u_max
        _pt(u_min, y_roof, w_min),        # 12
        _pt(u_min, y_roof, w_max),        # 13
        _pt(u_min, y_ridge - 0.08, w_mid),  # 14
        _pt(u_max, y_roof, w_min),        # 15
        _pt(u_max, y_roof, w_max),        # 16
        _pt(u_max, y_ridge - 0.08, w_mid),  # 17
    ]
    roof_tris = [
        # Top slopes (CCW upward)
        (0, 3, 2), (0, 2, 1),
        (3, 5, 4), (3, 4, 2),
        # Bottom soffits (CCW downward)
        (6, 8, 9), (6, 7, 8),
        (9, 10, 11), (9, 8, 10),
        # Perimeter fascia & bargeboard (CCW outward around 0 -> 3 -> 5 -> 4 -> 2 -> 1 -> 0)
        (0, 6, 9), (0, 9, 3),
        (3, 9, 11), (3, 11, 5),
        (5, 11, 10), (5, 10, 4),
        (4, 10, 8), (4, 8, 2),
        (2, 8, 7), (2, 7, 1),
        (1, 7, 6), (1, 6, 0),
        # Gable wall infills (CCW outward)
        (12, 13, 14),
        (16, 15, 17),
    ]
    is_roof_flag = np.asarray([True] * 20 + [False, False], dtype=bool)
    return (
        np.asarray(verts_list, dtype="<f4"),
        np.asarray(roof_tris, dtype="<u4"),
        is_roof_flag,
    )


def _encode_chalet_building(
    b_xyz: np.ndarray, b_tris: np.ndarray
) -> tuple[np.ndarray, np.ndarray]:
    """Convert one building mesh to `mesh-chalet-f32-u32-le` vertices & triangles."""
    b_y_min = float(b_xyz[:, 1].min())
    b_y_max = float(b_xyz[:, 1].max())
    dx = float(b_xyz[:, 0].max() - b_xyz[:, 0].min())
    dz = float(b_xyz[:, 2].max() - b_xyz[:, 2].min())
    dy = b_y_max - b_y_min
    area_approx = dx * dz
    b_cx = float(b_xyz[:, 0].mean())
    b_cz = float(b_xyz[:, 2].mean())

    seed = (
        (round(b_cx / 4.0) * 73856093) ^ (round(b_cz / 4.0) * 19349663)
    ) & 0x7FFFFFFF

    if area_approx >= 320.0 or dy >= 14.5:
        arch = CHALET_ARCH_GRAND_HOTEL
        wall_rgb = _CHALET_HOTEL_PALETTE[seed % len(_CHALET_HOTEL_PALETTE)]
    elif (area_approx < 75.0 and dy < 9.0) or (area_approx < 110.0 and (seed % 4 == 0)):
        arch = CHALET_ARCH_MAZOT
        wall_rgb = _CHALET_MAZOT_PALETTE[seed % len(_CHALET_MAZOT_PALETTE)]
    else:
        arch = CHALET_ARCH_TIMBER
        wall_rgb = _CHALET_TIMBER_PALETTE[seed % len(_CHALET_TIMBER_PALETTE)]

    roof_rgb = _STEINPLATTEN_ROOF_PALETTE[seed % len(_STEINPLATTEN_ROOF_PALETTE)]

    added = _add_pitched_gable_roof(b_xyz, b_tris)
    if added is not None:
        r_xyz, r_tris, r_flag = added
        base_vc = len(b_xyz)
        xyz = np.vstack([b_xyz, r_xyz])
        tris = np.vstack([b_tris, r_tris + base_vc])
        ny = _triangle_normals_y(xyz, tris)
        is_roof = np.concatenate([ny[: len(b_tris)] >= 0.45, r_flag])
    else:
        xyz = b_xyz
        tris = b_tris
        ny = _triangle_normals_y(xyz, tris)
        is_roof = ny >= 0.45

    a_pts = xyz[tris[:, 0]].astype(np.float64)
    b_pts = xyz[tris[:, 1]].astype(np.float64)
    c_pts = xyz[tris[:, 2]].astype(np.float64)
    cross = np.cross(b_pts - a_pts, c_pts - a_pts)
    horiz_len = np.hypot(cross[:, 0], cross[:, 2])
    safe_h = np.where(horiz_len > 1e-6, horiz_len, 1.0)
    # Tangent along wall face in XZ: (-nz, nx) / hypot(nx, nz)
    tx = np.where(horiz_len > 1e-6, -cross[:, 2] / safe_h, 0.0)
    tz = np.where(horiz_len > 1e-6, cross[:, 0] / safe_h, 0.0)

    tc = len(tris)
    corner_v = np.empty(tc * 3, dtype=CHALET_VERTEX_DTYPE)
    vids = tris.ravel()
    vx = xyz[vids, 0]
    vy = xyz[vids, 1]
    vz = xyz[vids, 2]
    corner_v["x"] = vx
    corner_v["y"] = vy
    corner_v["z"] = vz

    tri_is_roof = np.repeat(is_roof, 3)
    tri_tx = np.repeat(tx, 3)
    tri_tz = np.repeat(tz, 3)
    u_vals = np.where(
        tri_is_roof,
        0.0,
        (vx.astype(np.float64) - b_cx) * tri_tx + (vz.astype(np.float64) - b_cz) * tri_tz,
    ).astype(np.float32)
    h_rel_vals = np.where(
        tri_is_roof,
        -1.0,
        np.maximum(0.0, vy.astype(np.float64) - b_y_min),
    ).astype(np.float32)

    corner_v["u_m"] = np.round(u_vals, 3)
    corner_v["h_rel_m"] = np.round(h_rel_vals, 3)
    corner_v["r"] = np.where(tri_is_roof, roof_rgb[0], wall_rgb[0]).astype(np.uint8)
    corner_v["g"] = np.where(tri_is_roof, roof_rgb[1], wall_rgb[1]).astype(np.uint8)
    corner_v["b"] = np.where(tri_is_roof, roof_rgb[2], wall_rgb[2]).astype(np.uint8)
    corner_v["a"] = np.where(tri_is_roof, CHALET_ROOF_SENTINEL, arch).astype(np.uint8)

    uniq_v, inverse = np.unique(corner_v, return_inverse=True)
    return uniq_v, inverse.reshape(tc, 3).astype(np.uint32)


def _build_buildings(
    source_root: Path,
    selected_tiles: Sequence[str],
    world_sha256: str,
    out_dir: Path,
    progress: Progress,
) -> dict:
    """Emit regional stylized Walliser chalet `mesh-chalet-f32-u32-le` chunks."""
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

            b_records = meta.get("buildings")
            if isinstance(b_records, list) and b_records:
                slices: list[tuple[np.ndarray, np.ndarray]] = []
                for rec in b_records:
                    vs = int(rec["vertex_start"])
                    vc_b = int(rec["vertex_count"])
                    fs = int(rec["face_start"])
                    fc_b = int(rec["face_count"])
                    if vc_b <= 0 or fc_b <= 0:
                        continue
                    slices.append((xyz[vs : vs + vc_b], tris[fs : fs + fc_b] - vs))
            else:
                slices = _connected_building_slices(xyz, tris)

            for b_xyz, b_tris in slices:
                sv, st = _encode_chalet_building(b_xyz, b_tris)
                v_parts.append(sv)
                t_parts.append(st + offset)
                offset += len(sv)
            b_total += int(meta["building_count"])

        verts = np.concatenate(v_parts)
        tris = np.concatenate(t_parts)
        payload = _pack_chalet_mesh(verts, tris)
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
    progress(f"stylized: wrote {len(entries)} regional chalet building chunks")
    return {"chunks": entries, "format": CHALET_MESH_FORMAT}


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


def _extract_cable_markers_from_verts(verts: np.ndarray) -> list[tuple[float, float, float]]:
    """Sample aerial aviation marker positions along contiguous 3-ring cable runs."""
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
    markers: list[tuple[float, float, float]] = []
    for run in np.split(idx, splits):
        if len(run) < 6 or len(run) % 3 != 0:
            continue
        pts = np.column_stack([verts["x"][run], verts["y"][run], verts["z"][run]]).reshape(
            -1, 3, 3
        ).mean(axis=1)
        for i in range(len(pts) - 1):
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


def _build_infrastructure(
    source_root: Path,
    selected_tiles: Sequence[str],
    world_sha256: str,
    out_dir: Path,
    progress: Progress,
) -> tuple[dict, list[dict]]:
    """Emit regional infrastructure chunks, cable marker positions, and sorted landmarks."""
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
            raw_markers.extend(_extract_cable_markers_from_verts(verts))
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


# --------------------------------------------------------------------------- 3D road & river ribbons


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


def _extrude_draped_ribbon(
    pts_en: Sequence[tuple[float, float]],
    width_m: float,
    lift_m: float,
    rgba: tuple[int, int, int, int],
    sampled: dict[str, _TileSampled],
    world: World,
) -> tuple[np.ndarray, np.ndarray, str] | None:
    """Drape a 3-point cross-section ribbon `(L, C, R)` onto stylized terrain facets."""
    if len(pts_en) < 2:
        return None
    pts_3d = [(e, n, 0.0) for e, n in pts_en]
    normals = bridges._horizontal_left_normals(pts_3d)
    half_w = width_m * 0.5

    station_verts: list[tuple[tuple[float, float, float], tuple[float, float, float], tuple[float, float, float]] | None] = []
    region_hits: list[str] = []
    for (e, n), (nx_l, ny_l) in zip(pts_en, normals, strict=True):
        yc = _barycentric_terrain_y_at_lv95(sampled, world, e, n)
        if yc is None:
            station_verts.append(None)
            continue
        e_km = math.floor(e / TILE_M)
        n_km = math.floor(n / TILE_M)
        region_hits.append(_region_id(e_km, n_km))
        le, ln = e + nx_l * half_w, n + ny_l * half_w
        re_, rn = e - nx_l * half_w, n - ny_l * half_w
        yl = _barycentric_terrain_y_at_lv95(sampled, world, le, ln)
        yr = _barycentric_terrain_y_at_lv95(sampled, world, re_, rn)
        yl_use = (yl if yl is not None else yc) + lift_m
        yc_use = yc + lift_m
        yr_use = (yr if yr is not None else yc) + lift_m
        lx, _, lz = world.to_local(le, ln, world.height_offset)
        cx, _, cz = world.to_local(e, n, world.height_offset)
        rx, _, rz = world.to_local(re_, rn, world.height_offset)
        station_verts.append(((lx, yl_use, lz), (cx, yc_use, cz), (rx, yr_use, rz)))

    if not region_hits:
        return None
    # Deterministic region assignment: first valid station's region
    region = region_hits[0]

    verts_list: list[tuple[float, float, float, int, int, int, int]] = []
    tris_list: list[tuple[int, int, int]] = []
    st_idx: dict[int, int] = {}
    for idx, st in enumerate(station_verts):
        if st is None:
            continue
        st_idx[idx] = len(verts_list)
        for vx, vy, vz in st:
            verts_list.append((vx, vy, vz, rgba[0], rgba[1], rgba[2], rgba[3]))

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
    v_arr = np.asarray(verts_list, dtype=VERTEX_DTYPE)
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
    """Triangulate and drape an alpine lake polygon at `_barycentric_terrain_y + 0.14`."""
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

    # Subdivide large lake triangles so interior vertices conform across terrain facets
    work_pts = list(pts)
    edge_mid: dict[tuple[int, int], int] = {}

    def _mid(ia: int, ib: int) -> int:
        key = (ia, ib) if ia < ib else (ib, ia)
        if key not in edge_mid:
            ea, na = work_pts[ia]
            eb, nb = work_pts[ib]
            edge_mid[key] = len(work_pts)
            work_pts.append((0.5 * (ea + eb), 0.5 * (na + nb)))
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

    # Drape onto terrain
    verts_list: list[tuple[float, float, float, int, int, int, int]] = []
    remap: dict[int, int] = {}
    region_hits: list[str] = []
    for idx, (e, n) in enumerate(work_pts):
        yc = _barycentric_terrain_y_at_lv95(sampled, world, e, n)
        if yc is None:
            continue
        remap[idx] = len(verts_list)
        region_hits.append(_region_id(math.floor(e / TILE_M), math.floor(n / TILE_M)))
        lx, _, lz = world.to_local(e, n, world.height_offset)
        verts_list.append((lx, yc + WATER_RIBBON_LIFT_M, lz, 42, 158, 184, MAT_TERRAIN_WATER))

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
        np.asarray(verts_list, dtype=VERTEX_DTYPE),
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


def _extract_tlm_roads_rivers(
    zip_path: Path,
    sampled: dict[str, _TileSampled],
    normals_by_tile: dict[str, tuple[np.ndarray, np.ndarray, np.ndarray]],
    world: World,
) -> dict[str, list[tuple[np.ndarray, np.ndarray]]]:
    """Read 3D road/trail ribbons, rivers, and lakes from `zip_path` into regional meshes."""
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
    by_region: dict[str, list[tuple[np.ndarray, np.ndarray]]] = {}

    excluded_kb = surfaces.NOT_DRAWN | bridges.BRIDGE_KUNSTBAUTE

    def _line_parts(geom) -> list:
        if geom is None:
            return []
        if geom.type == "LineString":
            return [geom.coordinates]
        if geom.type == "MultiLineString":
            return list(geom.coordinates)
        return []

    # 1. Streets, roads & alpine trails from TLM_STRASSE
    if surfaces.STRASSE in available:
        road_feats: list[tuple[str, dict, list]] = []
        with fiona.open(vsi, layer=surfaces.STRASSE) as src:
            for feat in src.filter(bbox=bbox):
                props = feat.properties
                obj = props.get("OBJEKTART")
                kb = props.get("KUNSTBAUTE")
                if type(obj) is not int or obj not in surfaces.WIDTH_MM:
                    continue
                if type(kb) is not int or kb in excluded_kb or kb == 999998:
                    continue
                uuid = str(props.get("UUID") or "")
                parts = _line_parts(feat.geometry)
                if parts:
                    road_feats.append((uuid, dict(props), parts))
        road_feats.sort(key=lambda item: item[0])
        for _uuid, props, parts in road_feats:
            raw_w = surfaces.WIDTH_MM[int(props["OBJEKTART"])] / 1000.0
            is_paved = props.get("BELAGSART") == surfaces.BELAGSART_ROAD
            width_m = max(2.8, raw_w) if is_paved else max(1.8, raw_w)
            rgba = (84, 88, 96, MAT_TERRAIN_ROAD) if is_paved else (164, 142, 110, MAT_TERRAIN_MATTE)
            for part in parts:
                resamp = _resample_polyline_en(part, ROAD_RIBBON_STEP_M)
                built = _extrude_draped_ribbon(
                    resamp, width_m, ROAD_RIBBON_LIFT_M, rgba, sampled, world
                )
                if built is not None:
                    v_arr, t_arr, region = built
                    by_region.setdefault(region, []).append((v_arr, t_arr))

    # 2. Valley rivers & major streams from TLM_FLIESSGEWAESSER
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
            name = props.get("NAME")
            has_name = isinstance(name, str) and bool(name.strip())
            for part in parts:
                resamp = _resample_polyline_en(part, ROAD_RIBBON_STEP_M)
                if len(resamp) < 2:
                    continue
                if not has_name:
                    # Keep unnamed streams only on valley floor (ny >= 0.90)
                    me, mn = resamp[len(resamp) // 2]
                    tile_key = f"{math.floor(me / TILE_M)}-{math.floor(mn / TILE_M)}"
                    t_item = sampled.get(tile_key)
                    if t_item is None:
                        continue
                    ny_grid = normals_by_tile[tile_key][1]
                    side = t_item.heights.shape[0]
                    col = min(side - 1, max(0, round((me - t_item.e_km * TILE_M) / t_item.spacing_m)))
                    row = min(side - 1, max(0, round(((t_item.n_km + 1) * TILE_M - mn) / t_item.spacing_m)))
                    if float(ny_grid[row, col]) < 0.90:
                        continue
                    width_m = 2.4
                elif "Vispa" in name:
                    width_m = 10.0
                elif name in ("Gornera", "Findelbach", "Zmuttbach", "Täschbach", "Triftbach") or props.get("OBJEKTART") == 0:
                    width_m = 5.5
                else:
                    width_m = 3.5
                built = _extrude_draped_ribbon(
                    resamp,
                    width_m,
                    WATER_RIBBON_LIFT_M,
                    (46, 168, 190, MAT_TERRAIN_WATER),
                    sampled,
                    world,
                )
                if built is not None:
                    v_arr, t_arr, region = built
                    by_region.setdefault(region, []).append((v_arr, t_arr))

    # 3. Alpine lakes from TLM_BODENBEDECKUNG OBJEKTART == 10 (and Polygon TLM_STEHENDES_GEWAESSER if any)
    lake_rings: list[tuple[str, list]] = []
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
                    lake_rings.append((uuid, geom.coordinates[0]))
                elif geom.type == "MultiPolygon":
                    for poly in geom.coordinates:
                        lake_rings.append((uuid, poly[0]))
    if "TLM_STEHENDES_GEWAESSER" in available:
        with fiona.open(vsi, layer="TLM_STEHENDES_GEWAESSER") as src:
            for feat in src.filter(bbox=bbox):
                geom = feat.geometry
                if geom is None:
                    continue
                uuid = str(feat.properties.get("UUID") or "")
                if geom.type == "Polygon":
                    lake_rings.append((uuid, geom.coordinates[0]))
                elif geom.type == "MultiPolygon":
                    for poly in geom.coordinates:
                        lake_rings.append((uuid, poly[0]))

    lake_rings.sort(key=lambda item: item[0])
    for _uuid, ring in lake_rings:
        built_lake = _triangulate_lake_polygon(ring, sampled, world)
        if built_lake is not None:
            v_arr, t_arr, region = built_lake
            by_region.setdefault(region, []).append((v_arr, t_arr))

    return by_region


def _fallback_surfaces_roads_rivers(
    sampled: dict[str, _TileSampled],
    normals_by_tile: dict[str, tuple[np.ndarray, np.ndarray, np.ndarray]],
    world: World,
) -> dict[str, list[tuple[np.ndarray, np.ndarray]]]:
    """Emit subdivided `surfaces` class 4 & flat class 2 overlay quads when `tlm_zip` is absent."""
    by_region: dict[str, list[tuple[np.ndarray, np.ndarray]]] = {}
    for tile in sorted(sampled):
        item = sampled[tile]
        ny = normals_by_tile[tile][1]
        s = item.spacing_m
        region = _region_id(item.e_km, item.n_km)

        c4 = item.classes == surfaces.ROAD
        c2_flat = (item.classes == surfaces.WATER) & (ny >= 0.92)
        road_cells = (c4[:-1, :-1] | c4[:-1, 1:] | c4[1:, :-1] | c4[1:, 1:])
        water_cells = (~road_cells) & (c2_flat[:-1, :-1] | c2_flat[:-1, 1:] | c2_flat[1:, :-1] | c2_flat[1:, 1:])

        verts_list: list[tuple[float, float, float, int, int, int, int]] = []
        tris_list: list[tuple[int, int, int]] = []

        for mask, lift_m, rgba in (
            (road_cells, ROAD_RIBBON_LIFT_M, (84, 88, 96, MAT_TERRAIN_ROAD)),
            (water_cells, WATER_RIBBON_LIFT_M, (46, 168, 190, MAT_TERRAIN_WATER)),
        ):
            sr, sc = np.nonzero(mask)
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
                            yv = (yt if yt is not None else float(item.heights[rr, cc] - world.height_offset)) + lift_m
                            verts_list.append((lx, yv, lz, rgba[0], rgba[1], rgba[2], rgba[3]))
                        # 0=NW, 1=NE, 2=SW, 3=SE -> CCW upward: (0, 3, 1), (0, 2, 3)
                        tris_list.append((base + 0, base + 3, base + 1))
                        tris_list.append((base + 0, base + 2, base + 3))

        if tris_list:
            by_region.setdefault(region, []).append(
                (np.asarray(verts_list, dtype=VERTEX_DTYPE), np.asarray(tris_list, dtype=np.uint32))
            )
    return by_region


def _build_roads_rivers(
    sampled: dict[str, _TileSampled],
    normals_by_tile: dict[str, tuple[np.ndarray, np.ndarray, np.ndarray]],
    world: World,
    out_dir: Path,
    tlm_zip: Path | None,
    progress: Progress,
) -> dict:
    """Emit regional 3D street & valley-river ribbon chunks (`roads_rivers/r_<e5>_<n5>.bin`)."""
    if tlm_zip is not None:
        by_region = _extract_tlm_roads_rivers(tlm_zip, sampled, normals_by_tile, world)
    else:
        by_region = _fallback_surfaces_roads_rivers(sampled, normals_by_tile, world)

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
        payload = _pack_mesh(verts, tris)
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
    progress(f"stylized: wrote {len(entries)} regional roads_rivers chunks")
    return {"chunks": entries, "format": MESH_FORMAT}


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

    infra_block, landmarks = _build_infrastructure(src, selected, world_sha256, out, say)
    pad_xz = [
        (float(lm["local"][0]), float(lm["local"][2]))
        for lm in landmarks
        if lm["kind"] in ("heliport", "hut")
    ]
    normals_by_tile = {tile: _compute_tile_normals(tile, sampled) for tile in sampled}
    blocked_by_tile = {
        tile: _blocked_water_glacier_3x3(item.classes) for tile, item in sampled.items()
    }
    _populate_settlement_masks(sampled, src, world, world_sha256, resolved_tlm)
    raw_surfaces_cache = _populate_forest_masks(
        sampled, normals_by_tile, blocked_by_tile, pad_xz, src, world, world_sha256
    )

    terrain_block = _build_terrain_chunks(sampled, normals_by_tile, world, out, say)
    roads_rivers_block = _build_roads_rivers(
        sampled, normals_by_tile, world, out, resolved_tlm, say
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

    manifest = {
        "attribution": "© swisstopo",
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
    manifest_path = out / "manifest.json"
    _replace(manifest_path, _json_bytes(manifest))
    say(f"stylized: wrote {manifest_path}")
    return manifest_path
