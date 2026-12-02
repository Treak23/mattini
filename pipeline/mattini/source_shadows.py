"""Per-tile 0.5 m capture-shadow masks for M5 source maps (`shadows/<tile>.png` + `.json`).

From the downloaded, locked swissSURFACE3D 0.5 m tiles, builds each 1 km LV95 tile's
`2000 x 2000` L8 PNG capture-shadow mask (`0` lit, `255` shadow) and JSON sidecar under
`<source_root>/shadows/<tile>.png` and `<source_root>/shadows/<tile>.json`.

Uses the exact sun, threshold, 1 m `cell_heights` (max of 2 x 2), ray-marching `cast_shadow`,
central-difference `own_shadow`, 0.5 m `inset`, and zlib-9 filter-0 L8 PNG encoding of
`mattini.shadows`, extended with a sun-corridor halo of adjacent swissSURFACE3D tiles so
ridges and canopies south of a tile border cast shadows seamlessly into it. Absent (Italian)
tiles produce deterministic all-zero `2000 x 2000` masks with `"source": "absent"`.
"""

from __future__ import annotations

import hashlib
import json
import math
import os
from collections import OrderedDict
from collections.abc import Callable, Iterable
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

import numpy as np
from rasterio.errors import RasterioError
from rasterio.io import MemoryFile

from mattini.download import PROVENANCE
from mattini.lock import entry_sha256
from mattini.shadows import (
    CELL_M,
    DATASET,
    FORMAT,
    MARCH_CELL_M,
    SHADOWS_CONFIG_PATH,
    SUN_KEYS,
    ShadowsError,
    _lock_dict,
    _number,
    _surface_config,
    cell_heights,
    load_shadows_config,
    png_mask,
)
from mattini.surfaces import SHA256_HEX, SurfacesError, read_png_l8
from mattini.terrain import OWNER_AXES, check_computed_for
from mattini.trees import SAFE_NAME, TILE_EPSG, TILE_ID, TILE_M, TILE_PIXELS, _raw_dir
from mattini.world import World, parse_world, read_config_bytes

SCHEMA = 1
TILE_MARCH_PIXELS = round(TILE_M / MARCH_CELL_M)
DOWNLOAD_COMMAND = "python -m mattini download surface"
MAX_COLUMN_CHUNK = 8
WORKER_CACHE_TILES = 48
SAFETY_EPS_M = 1e-6

BLOCK_KEYS = frozenset(
    {
        "cell_m",
        "columns",
        "entry_sha256",
        "file",
        "format",
        "halo_tiles",
        "lv95_box",
        "pixels_sha256",
        "rows",
        "sha256",
        "source",
        "sun",
        "threshold_m",
        "tile",
        "world_sha256",
    }
)
OPTIONAL_BLOCK_KEYS = frozenset({"nodata_pixels"})

Box = tuple[float, float, float, float]
Progress = Callable[[str], None]


def tile_coords(tile: str) -> tuple[int, int]:
    """Return `(e_km, n_km)` for a `<e km>-<n km>` tile ID, or raise `ShadowsError`."""
    match = TILE_ID.fullmatch(tile) if isinstance(tile, str) else None
    if match is None:
        raise ShadowsError(f"invalid tile id {tile!r}: expected '<e km>-<n km>'")
    return int(match.group(1)), int(match.group(2))


def tile_box(tile: str) -> Box:
    """LV95 `(e_min, e_max, n_min, n_max)` in metres for a 1 km `<e km>-<n km>` tile."""
    e_km, n_km = tile_coords(tile)
    return (
        float(e_km * TILE_M),
        float((e_km + 1) * TILE_M),
        float(n_km * TILE_M),
        float((n_km + 1) * TILE_M),
    )


def _check_source_shadows_config(data: object, where: Path | str = "the shadows config") -> None:
    """Validate `schema`, `cell_m`, `march_cell_m`, `sun`, and `threshold_m` (and `areas` if set)."""

    def fail(message: str) -> ShadowsError:
        return ShadowsError(f"{where}: {message}")

    required = {"schema", "cell_m", "march_cell_m", "sun", "threshold_m"}
    if not isinstance(data, dict) or not (required <= set(data) <= required | {"areas"}):
        raise fail(f"the top level must have keys {sorted(required)} (plus optional 'areas')")
    if type(data["schema"]) is not int or data["schema"] != SCHEMA:
        raise fail(f"schema must be {SCHEMA}, found {data['schema']!r}")
    for key, wanted in (("cell_m", CELL_M), ("march_cell_m", MARCH_CELL_M)):
        if not (_number(data[key]) and data[key] == wanted):
            raise fail(f"{key} must be {wanted}, found {data[key]!r}")
    if not (_number(data["threshold_m"]) and data["threshold_m"] >= 0):
        raise fail(
            f"threshold_m must be a number of metres, 0 or more, found {data['threshold_m']!r}"
        )
    sun = data["sun"]
    if not isinstance(sun, dict) or set(sun) != SUN_KEYS:
        raise fail(f"sun must have exactly the keys {sorted(SUN_KEYS)}")
    azimuth, elevation = sun["azimuth_grid_deg"], sun["elevation_deg"]
    if not (_number(azimuth) and 0 <= azimuth < 360):
        raise fail(f"sun azimuth_grid_deg must be a number in [0, 360), found {azimuth!r}")
    if not (_number(elevation) and 0 < elevation < 90):
        raise fail(f"sun elevation_deg must be a number in (0, 90), found {elevation!r}")
    if not (isinstance(sun["note"], str) and sun["note"]):
        raise fail(f"sun note must be a non-empty string, found {sun['note']!r}")
    if "areas" in data:
        areas = data["areas"]
        if not isinstance(areas, dict) or not areas:
            raise fail("areas must be a non-empty object when present")
        for name, area in areas.items():
            if not isinstance(area, dict) or "computed_for" not in area:
                raise fail(f"area {name!r} must hold 'computed_for'")
            check_computed_for(area["computed_for"], name, fail)


def _validate_surface_entry(entry: object, config: dict) -> tuple[dict[str, dict], list[str]]:
    """Validate the lock's `swisssurface3d` entry; return `(pinned_tiles, absent_tiles)`."""
    if not isinstance(entry, dict):
        raise ShadowsError("the lock has no 'swisssurface3d' object")
    required = {"collection", "resolution_m", "tiles"}
    if not (required <= set(entry) <= required | {"absent"}):
        raise ShadowsError(
            f"the lock's swisssurface3d entry has unexpected keys {sorted(set(entry))}"
        )
    if entry.get("collection") != config["collection"]:
        raise ShadowsError(
            f"the lock is for swisssurface3d collection {entry.get('collection')!r}, "
            f"config pins {config['collection']!r}"
        )
    if entry.get("resolution_m") != config["resolution_m"]:
        raise ShadowsError(
            f"the lock is for swisssurface3d resolution_m {entry.get('resolution_m')!r}, "
            f"config pins {config['resolution_m']!r}"
        )
    pinned = entry.get("tiles")
    if not isinstance(pinned, dict):
        raise ShadowsError("the lock's swisssurface3d tiles must be an object")
    editions = set(config["editions"])
    for tile, item in pinned.items():
        tile_coords(tile)
        if not isinstance(item, dict) or set(item) != {"edition", "file", "sha256"}:
            raise ShadowsError(f"lock tile {tile!r} must have keys ['edition', 'file', 'sha256']")
        if item["edition"] not in editions:
            raise ShadowsError(
                f"lock tile {tile!r} has edition {item['edition']!r}, config pins {sorted(editions)}"
            )
        if not (isinstance(item["file"], str) and SAFE_NAME.fullmatch(item["file"])):
            raise ShadowsError(f"lock tile {tile!r} has invalid file {item['file']!r}")
        if not (isinstance(item["sha256"], str) and SHA256_HEX.fullmatch(item["sha256"])):
            raise ShadowsError(f"lock tile {tile!r} has invalid sha256 {item['sha256']!r}")
    absent_raw = entry.get("absent", [])
    if not isinstance(absent_raw, list) or not all(isinstance(t, str) for t in absent_raw):
        raise ShadowsError("the lock's swisssurface3d absent must be a list of tile ids")
    for tile in absent_raw:
        tile_coords(tile)
    if absent_raw != sorted(set(absent_raw)):
        raise ShadowsError("the lock's swisssurface3d absent must be sorted and unique")
    overlap = [t for t in absent_raw if t in pinned]
    if overlap:
        raise ShadowsError(f"lock tiles {overlap[:6]} appear in both tiles and absent")
    if not pinned and not absent_raw:
        raise ShadowsError("the lock's swisssurface3d entry has neither tiles nor absent")
    return pinned, list(absent_raw)


def _check_provenance(
    folder: Path,
    config: dict,
    pinned: dict[str, dict],
    absent: list[str],
    needed_tiles: Iterable[str],
) -> None:
    """Verify `<raw_root>/swisssurface3d/<editions>/provenance.json` against config and lock."""
    path = folder / PROVENANCE

    def fail(message: str) -> ShadowsError:
        return ShadowsError(f"{path}: {message}; `{DOWNLOAD_COMMAND}` downloads what it asks for")

    if not pinned and not path.exists():
        return
    try:
        provenance = json.loads(path.read_bytes().decode("utf-8"))
    except FileNotFoundError as exc:
        raise fail("no download has completed here") from exc
    except OSError as exc:
        raise fail(f"cannot read it: {exc}") from exc
    except (UnicodeDecodeError, ValueError) as exc:
        raise fail(f"not valid JSON: {exc}") from exc
    if not isinstance(provenance, dict):
        raise fail("it is not a JSON object")
    for key in ("dataset", "collection", "editions", "resolution_m"):
        wanted = DATASET if key == "dataset" else config[key]
        if provenance.get(key) != wanted:
            raise fail(f"it lists {key} {provenance.get(key)!r}, config asks for {wanted!r}")
    items = provenance.get("tiles")
    if not isinstance(items, list) or not all(isinstance(item, dict) for item in items):
        raise fail("its tiles are not a list of objects")
    by_tile: dict[str, dict] = {}
    for item in items:
        tile = item.get("tile")
        if isinstance(tile, str):
            by_tile[tile] = item
    for tile in needed_tiles:
        if tile not in by_tile:
            raise fail(f"tile {tile} is missing from provenance.json")
        item = by_tile[tile]
        file_name, sha = item.get("file"), item.get("sha256")
        if not (isinstance(file_name, str) and SAFE_NAME.fullmatch(file_name)):
            raise fail(f"tile {tile}: file {file_name!r} is not a plain file name")
        if not isinstance(sha, str):
            raise fail(f"tile {tile}: no sha256")
        expected = pinned[tile]
        if file_name != expected["file"] or sha.lower() != expected["sha256"]:
            raise fail(
                f"tile {tile}: lists {file_name} with SHA-256 {sha}, the lock pins "
                f"{expected['file']} with SHA-256 {expected['sha256']}"
            )
        if item.get("edition") != expected["edition"]:
            raise fail(
                f"tile {tile}: lists edition {item.get('edition')!r}, the lock pins "
                f"{expected['edition']!r}"
            )
    if "absent" in provenance and provenance["absent"] != absent:
        raise fail("its absent list does not match the lock")


def _k_interval(coef: float, lo_val: float, hi_val: float) -> tuple[float, float] | None:
    """Solve `lo_val <= k * coef <= hi_val` for real `k`."""
    if coef > 0.0:
        return (lo_val / coef, hi_val / coef)
    if coef < 0.0:
        return (hi_val / coef, lo_val / coef)
    return (0.0, math.inf) if lo_val <= 0.0 <= hi_val else None


def _corridor_k_range(
    target_e: int, target_n: int, other_e: int, other_n: int, sin_a: float, cos_a: float
) -> tuple[int, int] | None:
    """Return `(k_min, k_max)` where rays from target+1m-border sample `other`, or None."""
    side = TILE_MARCH_PIXELS
    u_c0 = (other_e - target_e) * side
    u_c1 = u_c0 + side - 1
    u_r0 = (target_n - other_n) * side
    u_r1 = u_r0 + side - 1
    ix = _k_interval(sin_a, u_c0 - (side + 1), u_c1 + 2.0)
    if ix is None:
        return None
    iy = _k_interval(-cos_a, u_r0 - (side + 1), u_r1 + 2.0)
    if iy is None:
        return None
    k_lo = max(1.0, ix[0], iy[0])
    k_hi = min(ix[1], iy[1])
    if k_lo > k_hi:
        return None
    k_min = max(1, math.ceil(k_lo))
    k_max = math.floor(k_hi) if math.isfinite(k_hi) else 1 << 60
    return (k_min, k_max) if k_min <= k_max else None


def _geometric_corridor_tiles(
    target_tile: str, available_tiles: Iterable[str], azimuth_grid_deg: float
) -> list[str]:
    """Sorted tiles from `available_tiles` in the 3x3 neighborhood or geometric sun corridor."""
    te, tn = tile_coords(target_tile)
    sin_a = math.sin(math.radians(azimuth_grid_deg))
    cos_a = math.cos(math.radians(azimuth_grid_deg))
    selected: list[str] = []
    for tile in available_tiles:
        ue, un = tile_coords(tile)
        if (abs(ue - te) <= 1 and abs(un - tn) <= 1) or _corridor_k_range(
            te, tn, ue, un, sin_a, cos_a
        ) is not None:
            selected.append(tile)
    return sorted(set(selected))


def corridor_tiles(
    target_tile: str,
    available_tiles: Iterable[str],
    azimuth_grid_deg: float,
    elevation_deg: float,
    threshold_m: float,
    tile_bounds: dict[str, tuple[float, float]] | None = None,
) -> list[str]:
    """Return sorted halo tiles from `available_tiles` that can affect `target_tile`.

    Always includes `target_tile` and any present 3x3 immediate neighbors (for `own_shadow` and
    0.5 m `inset` across tile boundaries), plus any geometric sun-corridor tile whose max
    elevation can cast above `min_target + k_min * tan(elevation) + threshold_m`.
    """
    te, tn = tile_coords(target_tile)
    available = list(available_tiles)
    candidates = _geometric_corridor_tiles(target_tile, available, azimuth_grid_deg)
    if tile_bounds is None:
        return candidates
    base = [
        t
        for t in candidates
        if abs(tile_coords(t)[0] - te) <= 1 and abs(tile_coords(t)[1] - tn) <= 1
    ]
    if not base:
        return []
    min_target = min(tile_bounds[t][0] for t in base)
    sin_a = math.sin(math.radians(azimuth_grid_deg))
    cos_a = math.cos(math.radians(azimuth_grid_deg))
    tan_e = math.tan(math.radians(elevation_deg))
    kept = list(base)
    base_set = set(base)
    for tile in candidates:
        if tile in base_set:
            continue
        ue, un = tile_coords(tile)
        k_range = _corridor_k_range(te, tn, ue, un, sin_a, cos_a)
        if k_range is None:
            continue
        k_min, _ = k_range
        _, u_max = tile_bounds[tile]
        if u_max > min_target + k_min * tan_e + threshold_m - SAFETY_EPS_M:
            kept.append(tile)
    return sorted(kept)


def _read_tile_cell_heights(path: Path, tile: str, expected_sha256: str) -> tuple[np.ndarray, int]:
    """Verify SHA-256 and GeoTIFF of `tile`; return `(1000 x 1000 float32 1 m heights, nodata_count)`."""
    try:
        raw = path.read_bytes()
    except OSError as exc:
        raise ShadowsError(
            f"{DATASET} tile {tile}: cannot read {path}: {exc}; `{DOWNLOAD_COMMAND}` fetches it again"
        ) from exc
    actual = hashlib.sha256(raw).hexdigest()
    if actual != expected_sha256:
        raise ShadowsError(
            f"{DATASET} tile {tile}: {path} has SHA-256 {actual}, provenance.json and the lock "
            f"pin {expected_sha256}; `{DOWNLOAD_COMMAND}` fetches it again"
        )
    e_km, n_km = tile_coords(tile)
    west, north = e_km * TILE_M, (n_km + 1) * TILE_M

    def fail(message: str) -> ShadowsError:
        return ShadowsError(f"{DATASET} tile {tile}: {path}: {message}")

    try:
        with MemoryFile(raw) as memory, memory.open() as ds:
            epsg = ds.crs.to_epsg() if ds.crs is not None else None
            if epsg != TILE_EPSG:
                raise fail(f"its CRS is {ds.crs}, expected EPSG:{TILE_EPSG}")
            if (ds.width, ds.height, ds.count) != (TILE_PIXELS, TILE_PIXELS, 1):
                raise fail(
                    f"it is {ds.width} × {ds.height} pixels in {ds.count} bands, expected "
                    f"{TILE_PIXELS} × {TILE_PIXELS} in 1"
                )
            if ds.dtypes[0] != "float32":
                raise fail(f"its pixels are {ds.dtypes[0]}, expected float32")
            t = ds.transform
            if (t.a, t.b, t.c, t.d, t.e, t.f) != (CELL_M, 0.0, west, 0.0, -CELL_M, north):
                raise fail(
                    f"its top-left corner is ({t.c}, {t.f}) with {t.a} × {-t.e} m pixels, "
                    f"its id says ({west}, {north}) with {CELL_M} m pixels"
                )
            nodata = ds.nodata
            data = ds.read(1)
    except RasterioError as exc:
        raise fail(f"cannot read it as a GeoTIFF: {exc}") from exc

    bad = ~np.isfinite(data)
    if nodata is not None:
        bad |= data == np.float32(nodata)
    nodata_count = int(bad.sum())
    if nodata_count:
        data = data.copy()
        data[bad] = np.nan
    return cell_heights(data).astype(np.float32), nodata_count


def _cells_bounds(cells: np.ndarray) -> tuple[float, float]:
    """Return `(min_h, max_h)` over finite cells, or `(inf, -inf)` if all cells are NaN."""
    finite = np.isfinite(cells)
    if not finite.any():
        return (math.inf, -math.inf)
    valid_cells = cells[finite]
    return (float(valid_cells.min()), float(valid_cells.max()))


def _scan_tile_bounds(args: tuple[Path, str, str]) -> tuple[str, tuple[float, float]]:
    """Pre-pass worker: verify tile and return `(tile, (min_h, max_h))`."""
    path, tile, expected_sha = args
    cells, _ = _read_tile_cell_heights(path, tile, expected_sha)
    return tile, _cells_bounds(cells)


def _cast_shadow_slice(
    heights: np.ndarray,
    valid: np.ndarray,
    r0: int,
    r1: int,
    c0: int,
    c1: int,
    azimuth_grid_deg: float,
    elevation_deg: float,
    threshold_m: float,
) -> np.ndarray:
    """Vectorized ray-marching over target slice `[r0:r1, c0:c1]` inside `heights` (`NaN` where invalid).

    Produces the exact same boolean values as `shadows.cast_shadow` on the target slice,
    using preallocated buffers and 1D row-bound horizon pruning.
    """
    nr_t, nc_t = r1 - r0, c1 - c0
    own = np.ascontiguousarray(heights[r0:r1, c0:c1])
    own_valid = valid[r0:r1, c0:c1]
    if not own_valid.any():
        return np.zeros((nr_t, nc_t), dtype=bool)
    min_own = float(np.min(own[own_valid]))
    max_h = float(np.max(heights[valid]))
    tan_e = math.tan(math.radians(elevation_deg))
    steps = math.ceil((max_h - min_own) / tan_e)
    shadow = np.zeros((nr_t, nc_t), dtype=bool)
    if steps <= 0:
        return shadow

    azimuth = math.radians(azimuth_grid_deg)
    sin_a, cos_a = math.sin(azimuth), math.cos(azimuth)

    # Bound source columns touched across k = 1 .. steps to keep row_max tight.
    min_dx = min(0.0, steps * sin_a)
    max_dx = max(0.0, steps * sin_a)
    src_c_lo = max(0, c0 + math.floor(min_dx))
    src_c_hi = min(heights.shape[1], c1 + math.floor(max_dx) + 2)
    src_slice = heights[:, src_c_lo:src_c_hi]
    src_valid = valid[:, src_c_lo:src_c_hi]
    row_has_valid = src_valid.any(axis=1)
    row_max = np.full(heights.shape[0], -np.inf, dtype=np.float64)
    if row_has_valid.any():
        masked = np.where(src_valid[row_has_valid], src_slice[row_has_valid], -np.inf)
        row_max[row_has_valid] = masked.max(axis=1)

    row_min_own = np.full(nr_t, np.inf, dtype=np.float64)
    own_row_valid = own_valid.any(axis=1)
    if own_row_valid.any():
        masked_own = np.where(own_valid[own_row_valid], own[own_row_valid], np.inf)
        row_min_own[own_row_valid] = masked_own.min(axis=1)

    buf_n = np.empty((nr_t, nc_t), dtype=np.float64)
    buf_s = np.empty((nr_t, nc_t), dtype=np.float64)
    buf_t = np.empty((nr_t, nc_t), dtype=np.float64)
    buf_b = np.empty((nr_t, nc_t), dtype=bool)

    m_rows, m_cols = heights.shape
    for k in range(1, steps + 1):
        dx = k * sin_a
        dy = -(k * cos_a)
        i0, j0 = math.floor(dx), math.floor(dy)
        fx, fy = dx - i0, dy - j0
        wide, tall = fx > 0, fy > 0
        tr_lo = max(0, -(r0 + j0))
        tr_hi = min(nr_t - 1, m_rows - 1 - (r0 + j0) - tall)
        tc_lo = max(0, -(c0 + i0))
        tc_hi = min(nc_t - 1, m_cols - 1 - (c0 + i0) - wide)
        if tr_lo > tr_hi or tc_lo > tc_hi:
            continue

        rs0 = r0 + tr_lo + j0
        n_check = tr_hi - tr_lo + 1
        rmax = row_max[rs0 : rs0 + n_check]
        if tall:
            rmax = np.fmax(rmax, row_max[rs0 + 1 : rs0 + 1 + n_check])
        can = rmax > row_min_own[tr_lo : tr_hi + 1] + k * tan_e + threshold_m - SAFETY_EPS_M
        if not can.any():
            continue
        idx = np.flatnonzero(can)
        tr_lo_a = tr_lo + int(idx[0])
        tr_hi_a = tr_lo + int(idx[-1])

        rs = r0 + tr_lo_a + j0
        cs = c0 + tc_lo + i0
        nr = tr_hi_a - tr_lo_a + 1
        nc = tc_hi - tc_lo + 1

        bn = buf_n[:nr, :nc]
        bt = buf_t[:nr, :nc]
        if wide:
            np.multiply(heights[rs : rs + nr, cs : cs + nc], 1.0 - fx, out=bn)
            np.multiply(heights[rs : rs + nr, cs + 1 : cs + 1 + nc], fx, out=bt)
            bn += bt
        else:
            np.copyto(bn, heights[rs : rs + nr, cs : cs + nc])
        if tall:
            bs = buf_s[:nr, :nc]
            if wide:
                np.multiply(heights[rs + 1 : rs + 1 + nr, cs : cs + nc], 1.0 - fx, out=bs)
                np.multiply(heights[rs + 1 : rs + 1 + nr, cs + 1 : cs + 1 + nc], fx, out=bt)
                bs += bt
            else:
                np.copyto(bs, heights[rs + 1 : rs + 1 + nr, cs : cs + nc])
            bn *= 1.0 - fy
            bs *= fy
            bn += bs

        np.add(own[tr_lo_a : tr_hi_a + 1, tc_lo : tc_hi + 1], k * tan_e, out=bt)
        bt += threshold_m
        bb = buf_b[:nr, :nc]
        np.greater(bn, bt, out=bb)
        shadow[tr_lo_a : tr_hi_a + 1, tc_lo : tc_hi + 1] |= bb
    return shadow


def _own_shadow_slice(
    heights: np.ndarray,
    valid: np.ndarray,
    r0: int,
    r1: int,
    c0: int,
    c1: int,
    azimuth_grid_deg: float,
    elevation_deg: float,
) -> np.ndarray:
    """`shadows.own_shadow` over `[r0:r1, c0:c1]`, falling back to one-sided diff next to `~valid`."""
    pr0, pr1 = max(0, r0 - 1), min(heights.shape[0], r1 + 1)
    pc0, pc1 = max(0, c0 - 1), min(heights.shape[1], c1 + 1)
    hs = np.where(valid[pr0:pr1, pc0:pc1], heights[pr0:pr1, pc0:pc1], 0.0)
    vs = valid[pr0:pr1, pc0:pc1]

    has_left = np.pad(vs[:, :-1], ((0, 0), (1, 0)), constant_values=False)
    has_right = np.pad(vs[:, 1:], ((0, 0), (0, 1)), constant_values=False)
    h_left = np.pad(hs[:, :-1], ((0, 0), (1, 0)), constant_values=0.0)
    h_right = np.pad(hs[:, 1:], ((0, 0), (0, 1)), constant_values=0.0)
    gx = np.zeros_like(hs)
    both_x = has_left & has_right
    gx[both_x] = (h_right[both_x] - h_left[both_x]) / 2
    only_right = (~has_left) & has_right
    gx[only_right] = h_right[only_right] - hs[only_right]
    only_left = has_left & (~has_right)
    gx[only_left] = hs[only_left] - h_left[only_left]

    has_up = np.pad(vs[:-1, :], ((1, 0), (0, 0)), constant_values=False)
    has_down = np.pad(vs[1:, :], ((0, 1), (0, 0)), constant_values=False)
    h_up = np.pad(hs[:-1, :], ((1, 0), (0, 0)), constant_values=0.0)
    h_down = np.pad(hs[1:, :], ((0, 1), (0, 0)), constant_values=0.0)
    gy = np.zeros_like(hs)
    both_y = has_up & has_down
    gy[both_y] = (h_up[both_y] - h_down[both_y]) / 2
    only_down = (~has_up) & has_down
    gy[only_down] = hs[only_down] - h_down[only_down]
    only_up = has_up & (~has_down)
    gy[only_up] = h_up[only_up] - hs[only_up]

    a, e = math.radians(azimuth_grid_deg), math.radians(elevation_deg)
    ux, uy, uz = math.cos(e) * math.sin(a), math.cos(e) * math.cos(a), math.sin(e)
    own = vs & ((((-gx) * ux - gy * uy) + uz) <= 0)
    return own[r0 - pr0 : r1 - pr0, c0 - pc0 : c1 - pc0]


def _inset_valid(shadow: np.ndarray, valid: np.ndarray) -> np.ndarray:
    """`shadows.inset` on a boolean `shadow` grid where `~valid` neighbours count as outside-grid."""
    eff = shadow | (~valid)
    padded = np.pad(eff, 1, constant_values=True)
    kept = (
        shadow & valid & padded[:-2, 1:-1] & padded[2:, 1:-1] & padded[1:-1, :-2] & padded[1:-1, 2:]
    )
    return np.where(kept, np.uint8(255), np.uint8(0))


def capture_mask_with_halo(
    heights: np.ndarray,
    valid: np.ndarray,
    row_slice: slice,
    col_slice: slice,
    azimuth_grid_deg: float,
    elevation_deg: float,
    threshold_m: float,
) -> np.ndarray:
    """Compute the 0.5 m `uint8` (`0`/`255`) mask for `[row_slice, col_slice]` inside `heights`."""
    h = np.asarray(heights, dtype=np.float64)
    v = np.asarray(valid, dtype=bool)
    r_start, r_stop, _ = row_slice.indices(h.shape[0])
    c_start, c_stop, _ = col_slice.indices(h.shape[1])

    # Include a 1-cell (1 m) border around the target slice so 0.5 m `inset` sees real neighbours.
    br0 = max(0, r_start - 1)
    br1 = min(h.shape[0], r_stop + 1)
    bc0 = max(0, c_start - 1)
    bc1 = min(h.shape[1], c_stop + 1)

    shadow = _cast_shadow_slice(
        h, v, br0, br1, bc0, bc1, azimuth_grid_deg, elevation_deg, threshold_m
    )
    shadow |= _own_shadow_slice(h, v, br0, br1, bc0, bc1, azimuth_grid_deg, elevation_deg)
    fine_shadow = np.repeat(np.repeat(shadow, 2, axis=0), 2, axis=1)
    fine_valid = np.repeat(np.repeat(v[br0:br1, bc0:bc1], 2, axis=0), 2, axis=1)
    mask_bordered = _inset_valid(fine_shadow, fine_valid)

    off_r = 2 * (r_start - br0)
    off_c = 2 * (c_start - bc0)
    rows_05 = 2 * (r_stop - r_start)
    cols_05 = 2 * (c_stop - c_start)
    return np.ascontiguousarray(mask_bordered[off_r : off_r + rows_05, off_c : off_c + cols_05])


def _json_bytes(data: dict) -> bytes:
    return (json.dumps(data, indent=2, sort_keys=True, ensure_ascii=False) + "\n").encode("utf-8")


def _replace(path: Path, data: bytes) -> None:
    part = path.with_name(path.name + ".part")
    part.write_bytes(data)
    os.replace(part, path)


def _sidecar_dict(
    tile: str,
    mask: np.ndarray,
    png: bytes,
    *,
    source: str,
    halo_tiles: list[str],
    sun: dict,
    threshold_m: float,
    entry_sha: str,
    world_sha256: str,
    nodata_pixels: int = 0,
) -> dict:
    e_min, e_max, n_min, n_max = tile_box(tile)
    sidecar: dict = {
        "cell_m": float(CELL_M),
        "columns": TILE_PIXELS,
        "entry_sha256": entry_sha,
        "file": f"shadows/{tile}.png",
        "format": FORMAT,
        "halo_tiles": list(halo_tiles),
        "lv95_box": {"e_max": e_max, "e_min": e_min, "n_max": n_max, "n_min": n_min},
        "pixels_sha256": hashlib.sha256(np.ascontiguousarray(mask)).hexdigest(),
        "rows": TILE_PIXELS,
        "sha256": hashlib.sha256(png).hexdigest(),
        "source": source,
        "sun": dict(sun),
        "threshold_m": float(threshold_m),
        "tile": tile,
        "world_sha256": world_sha256,
    }
    if nodata_pixels > 0:
        sidecar["nodata_pixels"] = nodata_pixels
    return sidecar


def _has_valid_sidecar_keys(meta: object, *, is_absent: bool) -> bool:
    if not isinstance(meta, dict):
        return False
    extra = set(meta) - BLOCK_KEYS
    if not (BLOCK_KEYS <= set(meta)) or not (extra <= OPTIONAL_BLOCK_KEYS):
        return False
    if "nodata_pixels" in meta:
        nodata_pixels = meta["nodata_pixels"]
        if is_absent or type(nodata_pixels) is not int or nodata_pixels < 1:
            return False
    return True


def _is_up_to_date(
    shadows_dir: Path,
    tile: str,
    *,
    source: str,
    halo_tiles: list[str] | None,
    sun: dict,
    threshold_m: float,
    entry_sha: str,
    world_sha256: str,
) -> dict | None:
    """Return existing valid sidecar if `<tile>.json` and `<tile>.png` match all inputs."""
    json_path = shadows_dir / f"{tile}.json"
    png_path = shadows_dir / f"{tile}.png"
    if not (json_path.is_file() and png_path.is_file()):
        return None
    try:
        meta = json.loads(json_path.read_bytes().decode("utf-8"))
    except (OSError, UnicodeDecodeError, ValueError):
        return None
    if not _has_valid_sidecar_keys(meta, is_absent=(source == "absent")):
        return None
    e_min, e_max, n_min, n_max = tile_box(tile)
    expected_box = {"e_max": e_max, "e_min": e_min, "n_max": n_max, "n_min": n_min}
    checks = {
        "cell_m": float(CELL_M),
        "columns": TILE_PIXELS,
        "entry_sha256": entry_sha,
        "file": f"shadows/{tile}.png",
        "format": FORMAT,
        "lv95_box": expected_box,
        "rows": TILE_PIXELS,
        "source": source,
        "sun": dict(sun),
        "threshold_m": float(threshold_m),
        "tile": tile,
        "world_sha256": world_sha256,
    }
    for key, wanted in checks.items():
        if meta.get(key) != wanted:
            return None
    if halo_tiles is not None and meta.get("halo_tiles") != halo_tiles:
        return None
    try:
        png_bytes = png_path.read_bytes()
    except OSError:
        return None
    if hashlib.sha256(png_bytes).hexdigest() != meta.get("sha256"):
        return None
    return meta


def _build_tile_from_cache(
    tile: str,
    halo: list[str],
    cache: OrderedDict[str, tuple[np.ndarray, int]],
    raw_dir: Path,
    pinned: dict[str, dict],
    shadows_dir: Path,
    sun: dict,
    threshold_m: float,
    entry_sha: str,
    world_sha256: str,
) -> dict:
    """Assemble the halo mosaic from `cache` (loading missing tiles), march, and write outputs."""
    coords = {t: tile_coords(t) for t in halo}
    e_min_km = min(e for e, _ in coords.values())
    e_max_km = max(e for e, _ in coords.values())
    n_min_km = min(n for _, n in coords.values())
    n_max_km = max(n for _, n in coords.values())

    side = TILE_MARCH_PIXELS
    rows = (n_max_km - n_min_km + 1) * side
    cols = (e_max_km - e_min_km + 1) * side
    heights = np.full((rows, cols), np.nan, dtype=np.float64)
    valid = np.zeros((rows, cols), dtype=bool)
    tile_nodata_pixels = 0

    for htile in halo:
        if htile in cache:
            cache.move_to_end(htile)
            cells, nodata_count = cache[htile]
        else:
            item = pinned[htile]
            cells, nodata_count = _read_tile_cell_heights(
                raw_dir / item["file"], htile, item["sha256"]
            )
            cache[htile] = (cells, nodata_count)
            if len(cache) > WORKER_CACHE_TILES:
                cache.popitem(last=False)
        if htile == tile:
            tile_nodata_pixels = nodata_count
        ue, un = coords[htile]
        r0 = (n_max_km - un) * side
        c0 = (ue - e_min_km) * side
        heights[r0 : r0 + side, c0 : c0 + side] = cells
        valid[r0 : r0 + side, c0 : c0 + side] = np.isfinite(cells)

    te, tn = coords[tile]
    tr0 = (n_max_km - tn) * side
    tc0 = (te - e_min_km) * side
    mask = capture_mask_with_halo(
        heights,
        valid,
        slice(tr0, tr0 + side),
        slice(tc0, tc0 + side),
        sun["azimuth_grid_deg"],
        sun["elevation_deg"],
        threshold_m,
    )
    del heights, valid
    png = png_mask(mask)
    sidecar = _sidecar_dict(
        tile,
        mask,
        png,
        source=DATASET,
        halo_tiles=halo,
        sun=sun,
        threshold_m=threshold_m,
        entry_sha=entry_sha,
        world_sha256=world_sha256,
        nodata_pixels=tile_nodata_pixels,
    )
    _replace(shadows_dir / f"{tile}.png", png)
    _replace(shadows_dir / f"{tile}.json", _json_bytes(sidecar))
    return sidecar


def _worker_batch(
    batch: list[tuple[str, list[str]]],
    raw_dir: Path,
    pinned: dict[str, dict],
    shadows_dir: Path,
    sun: dict,
    threshold_m: float,
    entry_sha: str,
    world_sha256: str,
) -> list[dict]:
    """Process a contiguous column chunk of Swiss tiles with a bounded per-worker LRU cache."""
    cache: OrderedDict[str, tuple[np.ndarray, int]] = OrderedDict()
    results = []
    for tile, halo in batch:
        results.append(
            _build_tile_from_cache(
                tile,
                halo,
                cache,
                raw_dir,
                pinned,
                shadows_dir,
                sun,
                threshold_m,
                entry_sha,
                world_sha256,
            )
        )
    return results


def _column_batches(tasks: list[tuple[str, list[str]]]) -> list[list[tuple[str, list[str]]]]:
    """Group `(tile, halo)` tasks by `e_km` column and split large columns for load balance."""
    by_col: dict[int, list[tuple[str, list[str]]]] = {}
    for item in tasks:
        e_km, _ = tile_coords(item[0])
        by_col.setdefault(e_km, []).append(item)
    batches: list[list[tuple[str, list[str]]]] = []
    for e_km in sorted(by_col):
        col_items = sorted(by_col[e_km], key=lambda pair: tile_coords(pair[0])[1])
        for start in range(0, len(col_items), MAX_COLUMN_CHUNK):
            batches.append(col_items[start : start + MAX_COLUMN_CHUNK])
    return batches


def build_source_shadows(
    datasets: dict,
    lock: dict | Path | str,
    raw_root: Path | str,
    source_root: Path | str,
    *,
    shadows_config: dict | None = None,
    world: World | None = None,
    tiles: Iterable[str] | None = None,
    workers: int | None = None,
    force: bool = False,
    progress: Progress | None = None,
) -> list[dict]:
    """Build per-tile 0.5 m capture-shadow masks under `<source_root>/shadows/`.

    Returns the list of per-tile sidecar dicts in `target_tiles` order.
    """
    say = progress or (lambda _msg: None)
    cfg = load_shadows_config(SHADOWS_CONFIG_PATH) if shadows_config is None else shadows_config
    _check_source_shadows_config(cfg)
    if workers is not None and (type(workers) is not int or workers < 1):
        raise ShadowsError(f"workers must be a positive integer, found {workers!r}")

    world_sha256 = ""
    if world is not None:
        if world.mapping != OWNER_AXES:
            raise ShadowsError(
                f"{world.path}: the shadows support only the axes x = +e, y = +h, z = -n"
            )
        world_raw = read_config_bytes(world.path)
        if parse_world(world_raw, world.path) != world:
            raise ShadowsError(f"{world.path}: the world config changed while shadows were built")
        world_sha256 = hashlib.sha256(world_raw).hexdigest()

    surface_cfg = _surface_config(datasets)
    lock_dict = _lock_dict(lock)
    entry = lock_dict.get("datasets", {}).get(DATASET) if isinstance(lock_dict, dict) else None
    pinned, absent_list = _validate_surface_entry(entry, surface_cfg)
    absent_set = set(absent_list)
    entry_sha = entry_sha256(entry)

    if tiles is None:
        target_tiles = sorted(set(pinned) | absent_set)
    else:
        target_tiles = list(dict.fromkeys(tiles))
        for tile in target_tiles:
            tile_coords(tile)
            if tile not in pinned and tile not in absent_set:
                raise ShadowsError(
                    f"{DATASET} tile {tile}: not present in the lock (tiles or absent)"
                )

    sun = cfg["sun"]
    threshold_m = float(cfg["threshold_m"])
    raw_dir = _raw_dir(raw_root, DATASET, surface_cfg)

    needed_for_prov = sorted(
        {
            htile
            for tile in target_tiles
            if tile in pinned
            for htile in _geometric_corridor_tiles(tile, pinned, sun["azimuth_grid_deg"])
        }
    )
    _check_provenance(raw_dir, surface_cfg, pinned, absent_list, needed_for_prov)
    for tile in needed_for_prov:
        path = raw_dir / pinned[tile]["file"]
        if not path.is_file():
            raise ShadowsError(
                f"{DATASET} tile {tile}: {path} is missing; `{DOWNLOAD_COMMAND}` fetches it"
            )

    shadows_dir = Path(source_root) / "shadows"
    results_by_tile: dict[str, dict] = {}
    absent_todo: list[str] = []
    swiss_todo: list[str] = []

    for tile in target_tiles:
        is_absent = tile in absent_set
        source = "absent" if is_absent else DATASET
        existing = (
            None
            if force
            else _is_up_to_date(
                shadows_dir,
                tile,
                source=source,
                halo_tiles=[] if is_absent else None,
                sun=sun,
                threshold_m=threshold_m,
                entry_sha=entry_sha,
                world_sha256=world_sha256,
            )
        )
        if existing is not None:
            results_by_tile[tile] = existing
        elif is_absent:
            absent_todo.append(tile)
        else:
            swiss_todo.append(tile)

    if absent_todo or swiss_todo:
        shadows_dir.mkdir(parents=True, exist_ok=True)

    if absent_todo:
        say(f"writing {len(absent_todo)} absent all-zero shadow masks")
        zero_mask = np.zeros((TILE_PIXELS, TILE_PIXELS), dtype=np.uint8)
        zero_png = png_mask(zero_mask)
        for tile in absent_todo:
            sidecar = _sidecar_dict(
                tile,
                zero_mask,
                zero_png,
                source="absent",
                halo_tiles=[],
                sun=sun,
                threshold_m=threshold_m,
                entry_sha=entry_sha,
                world_sha256=world_sha256,
            )
            _replace(shadows_dir / f"{tile}.png", zero_png)
            _replace(shadows_dir / f"{tile}.json", _json_bytes(sidecar))
            results_by_tile[tile] = sidecar

    if swiss_todo:
        needed_raw = sorted(
            {
                htile
                for tile in swiss_todo
                for htile in _geometric_corridor_tiles(tile, pinned, sun["azimuth_grid_deg"])
            }
        )
        resolved_workers = (
            max(1, min(os.cpu_count() or 1, max(len(swiss_todo), 1)))
            if workers is None
            else workers
        )
        say(f"scanning {len(needed_raw)} surface tiles for {len(swiss_todo)} shadow masks")

        tile_bounds: dict[str, tuple[float, float]] = {}
        cache: OrderedDict[str, tuple[np.ndarray, int]] = OrderedDict()
        if resolved_workers == 1 or len(needed_raw) <= 2:
            for htile in needed_raw:
                item = pinned[htile]
                cells, nodata_count = _read_tile_cell_heights(
                    raw_dir / item["file"], htile, item["sha256"]
                )
                tile_bounds[htile] = _cells_bounds(cells)
                if resolved_workers == 1 and len(needed_raw) <= WORKER_CACHE_TILES:
                    cache[htile] = (cells, nodata_count)
        else:
            scan_args = [
                (raw_dir / pinned[htile]["file"], htile, pinned[htile]["sha256"])
                for htile in needed_raw
            ]
            with ProcessPoolExecutor(max_workers=min(resolved_workers, len(scan_args))) as pool:
                for htile, bounds in pool.map(_scan_tile_bounds, scan_args):
                    tile_bounds[htile] = bounds

        tasks = [
            (
                tile,
                corridor_tiles(
                    tile,
                    pinned,
                    sun["azimuth_grid_deg"],
                    sun["elevation_deg"],
                    threshold_m,
                    tile_bounds,
                ),
            )
            for tile in swiss_todo
        ]

        if resolved_workers == 1 or len(tasks) == 1:
            for tile, halo in tasks:
                results_by_tile[tile] = _build_tile_from_cache(
                    tile,
                    halo,
                    cache,
                    raw_dir,
                    pinned,
                    shadows_dir,
                    sun,
                    threshold_m,
                    entry_sha,
                    world_sha256,
                )
        else:
            batches = _column_batches(tasks)
            pool_workers = min(resolved_workers, len(batches))
            with ProcessPoolExecutor(max_workers=pool_workers) as pool:
                futures = [
                    pool.submit(
                        _worker_batch,
                        batch,
                        raw_dir,
                        pinned,
                        shadows_dir,
                        sun,
                        threshold_m,
                        entry_sha,
                        world_sha256,
                    )
                    for batch in batches
                ]
                for future in futures:
                    for sidecar in future.result():
                        results_by_tile[sidecar["tile"]] = sidecar

    if shadows_dir.is_dir():
        for leftover in shadows_dir.glob("*.part"):
            leftover.unlink()

    return [results_by_tile[tile] for tile in target_tiles]


def read_source_shadow_tile(source_root: Path | str, tile: str) -> tuple[np.ndarray, dict]:
    """Read and verify `<source_root>/shadows/<tile>.png` and `.json`; return `(mask, sidecar)`."""
    tile_coords(tile)
    shadows_dir = Path(source_root) / "shadows"
    json_path = shadows_dir / f"{tile}.json"
    png_path = shadows_dir / f"{tile}.png"
    try:
        meta = json.loads(json_path.read_bytes().decode("utf-8"))
    except OSError as exc:
        raise ShadowsError(f"{json_path}: cannot read source shadow sidecar: {exc}") from exc
    except (UnicodeDecodeError, ValueError) as exc:
        raise ShadowsError(f"{json_path}: not valid JSON: {exc}") from exc
    if not _has_valid_sidecar_keys(
        meta, is_absent=(isinstance(meta, dict) and meta.get("source") == "absent")
    ):
        raise ShadowsError(
            f"{json_path}: sidecar must have keys {sorted(BLOCK_KEYS)} "
            f"(optional {sorted(OPTIONAL_BLOCK_KEYS)})"
        )
    if meta["tile"] != tile or meta["file"] != f"shadows/{tile}.png":
        raise ShadowsError(
            f"{json_path}: unexpected tile {meta['tile']!r} or file {meta['file']!r}"
        )
    try:
        png_bytes = png_path.read_bytes()
    except OSError as exc:
        raise ShadowsError(f"{png_path}: cannot read source shadow PNG: {exc}") from exc
    actual_png_sha = hashlib.sha256(png_bytes).hexdigest()
    if actual_png_sha != meta["sha256"]:
        raise ShadowsError(
            f"{png_path}: SHA-256 {actual_png_sha} does not match sidecar {meta['sha256']}"
        )
    try:
        pixels = read_png_l8(png_bytes)
    except SurfacesError as exc:
        raise ShadowsError(f"{png_path}: {exc}") from exc
    if pixels.shape != (TILE_PIXELS, TILE_PIXELS):
        raise ShadowsError(
            f"{png_path}: shape {pixels.shape[1]} x {pixels.shape[0]}, "
            f"expected {TILE_PIXELS} x {TILE_PIXELS}"
        )
    if not np.isin(pixels, (0, 255)).all():
        raise ShadowsError(f"{png_path}: mask holds values besides 0 and 255")
    actual_pix_sha = hashlib.sha256(np.ascontiguousarray(pixels)).hexdigest()
    if actual_pix_sha != meta["pixels_sha256"]:
        raise ShadowsError(
            f"{png_path}: pixels SHA-256 {actual_pix_sha} does not match sidecar "
            f"{meta['pixels_sha256']}"
        )
    return pixels, meta
