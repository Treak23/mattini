"""Per-tile 0.2 m photo builder for M5 municipality caching (`source_photo`).

Builds `<source_root>/photo/<tile>.jpg` (5000 × 5000 at 0.2 m, matching `photo.py`
byte-for-byte on Swiss tiles) and `<source_root>/photo/<tile>.json` for each requested
1 km LV95 tile.

- Swiss tiles (pinned in `lock["datasets"]["swissimage"]["tiles"]`) read the SHA-256-verified
  0.1 m GeoTIFF in 100 m strips, compute exact integer round-half-to-even 2 × 2 box means via
  `photo._block_means`, and encode deterministic baseline 4:2:0 JPEG bytes via
  `photo.encode_jpeg`.
- `absent` tiles (Italian tiles in `lock["datasets"]["swissimage"]["absent"]`) resample the
  SHA-256-verified Copernicus Sentinel-2A L2A 10 m TCI mosaic (`sentinel.py`) onto the tile's
  0.2 m grid using alpha-normalized bilinear reprojection, falling back on genuine
  nodata/zero `(0, 0, 0)` pixels only to 100 m altitude-band means (when altitude-band
  heights/colours are supplied or available) or `NEUTRAL_RGB = (128, 128, 128)`.
"""

from __future__ import annotations

import hashlib
import json
import math
import multiprocessing
import os
import re
from collections.abc import Callable, Iterable
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

import numpy as np
import rasterio
from rasterio.crs import CRS
from rasterio.errors import RasterioError
from rasterio.io import MemoryFile
from rasterio.transform import Affine

from mattini import photo as photo_step
from mattini import sentinel as sentinel_step
from mattini.download import PROVENANCE
from mattini.lock import SHA256_HEX, entry_sha256
from mattini.world import World, parse_world, read_config_bytes

TILE_M = photo_step.TILE_M
SOURCE_M = photo_step.SOURCE_M
DEFAULT_CELL_M = 0.2
BAND_M = 100
NEUTRAL_RGB = (128, 128, 128)
DEFAULT_WORKERS = 8
SENTINEL_SOURCE = sentinel_step.DATASET
SWISSIMAGE_SOURCE = photo_step.DATASET
SOURCES = frozenset({SWISSIMAGE_SOURCE, SENTINEL_SOURCE})
TILE_ID = re.compile(r"([0-9]+)-([0-9]+)")
SIDECAR_KEYS = frozenset(
    {
        "tile",
        "cell_m",
        "columns",
        "rows",
        "source",
        "pixels_sha256",
        "sha256",
        "world_sha256",
        "entry_sha256",
    }
)

Progress = Callable[[str], None]


class SourcePhotoError(ValueError):
    """Per-tile source photo generation or validation failed; the message says why."""


def tile_sort_key(tile: str) -> tuple[int, int]:
    """Sort key (east km outer, north km inner) matching `download.area_tiles`."""
    match = TILE_ID.fullmatch(tile) if isinstance(tile, str) else None
    if match is None:
        raise SourcePhotoError(f"invalid tile id {tile!r}: expected '<e km>-<n km>'")
    return int(match.group(1)), int(match.group(2))


def tile_box(tile: str) -> tuple[float, float, float, float]:
    """The LV95 box `(e_min, e_max, n_min, n_max)` in metres for a 1 km tile."""
    e_km, n_km = tile_sort_key(tile)
    return (
        float(e_km * TILE_M),
        float((e_km + 1) * TILE_M),
        float(n_km * TILE_M),
        float((n_km + 1) * TILE_M),
    )


def build_source_photo(
    world: World,
    datasets: dict,
    lock: dict,
    raw_root: Path | str,
    source_root: Path | str,
    *,
    tiles: Iterable[str] | None = None,
    cell_m: float = DEFAULT_CELL_M,
    workers: int | None = None,
    force: bool = False,
    band_means: dict[int, tuple[int, int, int]] | None = None,
    progress: Progress | None = None,
) -> list[dict]:
    """Build `<source_root>/photo/<tile>.jpg` and `<tile>.json` for every requested 1 km tile.

    Returns the sidecar dictionaries in tile order (east outer, north inner). Existing tiles
    whose sidecar and `.jpg` match the current world config, lock entry, and parameters are
    skipped unless `force=True`.
    """
    say = progress or (lambda _: None)
    k = _checked_cell(cell_m)
    cell = float(cell_m)
    side_pixels = round(TILE_M / cell)
    resolved_workers = _resolve_workers(workers)

    world_raw = read_config_bytes(world.path)
    if parse_world(world_raw, world.path) != world:
        raise SourcePhotoError(
            f"{world.path}: the world config changed while building source photo"
        )
    world_sha256 = hashlib.sha256(world_raw).hexdigest()

    swissimage = _swissimage_config(datasets)
    photo_entry = _checked_photo_entry(lock, swissimage)
    present_tiles = photo_entry["tiles"]
    absent_tiles = set(photo_entry.get("absent", ()))

    target_tiles = _resolve_tiles(tiles, present_tiles, absent_tiles)
    swiss_targets = [t for t in target_tiles if t in present_tiles]
    absent_targets = [t for t in target_tiles if t in absent_tiles]

    raw_root_path = Path(raw_root)
    source_root_path = Path(source_root)
    photo_dir = source_root_path / "photo"
    photo_dir.mkdir(parents=True, exist_ok=True)

    if swiss_targets:
        raw_photo_dir = raw_root_path / SWISSIMAGE_SOURCE / swissimage["edition"]
        _check_photo_provenance(raw_photo_dir / PROVENANCE, swissimage, photo_entry, swiss_targets)
    else:
        raw_photo_dir = raw_root_path / SWISSIMAGE_SOURCE / swissimage["edition"]

    swiss_entry_sha = entry_sha256(photo_entry)
    sentinel_entry_sha = ""
    scene_paths: list[tuple[str, Path, str]] = []
    if absent_targets:
        sentinel_cfg, sentinel_entry, scene_paths = _prepare_sentinel(datasets, lock, raw_root_path)
        sentinel_entry_sha = entry_sha256(sentinel_entry)
    else:
        sentinel_cfg = None

    normalized_bands = _normalize_band_means(band_means)
    regio_info = _optional_regio_info(datasets, lock, raw_root_path) if normalized_bands else None

    results_by_tile: dict[str, dict] = {}
    tasks: list[tuple] = []

    for tile in target_tiles:
        is_swiss = tile in present_tiles
        source_name = SWISSIMAGE_SOURCE if is_swiss else SENTINEL_SOURCE
        expected_entry_sha = swiss_entry_sha if is_swiss else sentinel_entry_sha
        if not force:
            cached = _load_up_to_date_sidecar(
                photo_dir,
                tile,
                cell,
                side_pixels,
                source_name,
                world_sha256,
                expected_entry_sha,
            )
            if cached is not None:
                results_by_tile[tile] = cached
                continue

        if is_swiss:
            tile_meta = present_tiles[tile]
            tasks.append(
                (
                    "swiss",
                    tile,
                    str(raw_photo_dir / tile_meta["file"]),
                    tile_meta["sha256"],
                    str(photo_dir),
                    cell,
                    k,
                    side_pixels,
                    world_sha256,
                    swiss_entry_sha,
                )
            )
        else:
            assert sentinel_cfg is not None
            tasks.append(
                (
                    "absent",
                    tile,
                    [(s, str(p), sha) for s, p, sha in scene_paths],
                    float(sentinel_cfg["resolution_m"]),
                    str(photo_dir),
                    cell,
                    side_pixels,
                    world_sha256,
                    sentinel_entry_sha,
                    normalized_bands,
                    regio_info,
                )
            )

    if tasks:
        say(f"building {len(tasks)} source photo tiles ({resolved_workers} workers)")
        if resolved_workers == 1 or len(tasks) == 1:
            for task in tasks:
                sidecar = _run_tile_task(task)
                results_by_tile[sidecar["tile"]] = sidecar
        else:
            ctx = multiprocessing.get_context("spawn")
            with ProcessPoolExecutor(max_workers=resolved_workers, mp_context=ctx) as pool:
                for sidecar in pool.map(_run_tile_task, tasks):
                    results_by_tile[sidecar["tile"]] = sidecar

    _cleanup_parts(photo_dir)
    return [results_by_tile[tile] for tile in target_tiles]


def _checked_cell(cell_m: float) -> int:
    try:
        return photo_step._block_size(cell_m)
    except photo_step.PhotoError as exc:
        raise SourcePhotoError(str(exc)) from exc


def _resolve_workers(workers: int | None) -> int:
    if workers is None:
        return max(1, min(DEFAULT_WORKERS, os.cpu_count() or 1))
    if type(workers) is not int or workers < 1:
        raise SourcePhotoError(f"workers must be a positive integer, found {workers!r}")
    return workers


def _swissimage_config(datasets: dict) -> dict:
    try:
        return photo_step.swissimage_dataset(datasets)
    except photo_step.PhotoError as exc:
        raise SourcePhotoError(str(exc)) from exc


def _checked_photo_entry(lock: object, swissimage: dict) -> dict:
    if not isinstance(lock, dict) or not isinstance(lock.get("datasets"), dict):
        raise SourcePhotoError(
            "the lock has no 'datasets' mapping; run `python -m mattini lock photo`"
        )
    entry = lock["datasets"].get(SWISSIMAGE_SOURCE)
    if not isinstance(entry, dict):
        raise SourcePhotoError(
            f"the lock has no {SWISSIMAGE_SOURCE!r} entry; run `{photo_step.DOWNLOAD_COMMAND}` "
            "after `python -m mattini lock photo`"
        )
    for key in ("collection", "edition", "resolution_m"):
        if entry.get(key) != swissimage.get(key):
            raise SourcePhotoError(
                f"the lock's {SWISSIMAGE_SOURCE} {key} is {entry.get(key)!r}, config pins "
                f"{swissimage.get(key)!r}; run `python -m mattini lock photo`"
            )
    tiles = entry.get("tiles")
    if not isinstance(tiles, dict) or not tiles:
        raise SourcePhotoError(
            f"the lock's {SWISSIMAGE_SOURCE} entry has no tiles; run `python -m mattini lock photo`"
        )
    for tile, item in tiles.items():
        tile_sort_key(tile)
        if not isinstance(item, dict) or set(item) != {"file", "sha256"}:
            raise SourcePhotoError(
                f"lock {SWISSIMAGE_SOURCE} tile {tile!r} must have exactly keys ['file', 'sha256']"
            )
        if not isinstance(item["file"], str) or not photo_step.SAFE_NAME.fullmatch(item["file"]):
            raise SourcePhotoError(f"lock {SWISSIMAGE_SOURCE} tile {tile!r}: invalid file name")
        if not isinstance(item["sha256"], str) or not SHA256_HEX.fullmatch(item["sha256"]):
            raise SourcePhotoError(f"lock {SWISSIMAGE_SOURCE} tile {tile!r}: invalid sha256")
    absent = entry.get("absent", [])
    if not isinstance(absent, list) or absent != sorted(set(absent)):
        raise SourcePhotoError(
            f"lock {SWISSIMAGE_SOURCE} absent must be a sorted list of distinct tile ids"
        )
    for tile in absent:
        tile_sort_key(tile)
        if tile in tiles:
            raise SourcePhotoError(
                f"lock {SWISSIMAGE_SOURCE} tile {tile!r} cannot be in both tiles and absent"
            )
    return entry


def _resolve_tiles(
    tiles: Iterable[str] | None, present_tiles: dict, absent_tiles: set[str]
) -> list[str]:
    if tiles is None:
        all_tiles = set(present_tiles) | absent_tiles
        return sorted(all_tiles, key=tile_sort_key)
    seen: set[str] = set()
    ordered: list[str] = []
    for tile in tiles:
        tile_sort_key(tile)
        if tile not in present_tiles and tile not in absent_tiles:
            raise SourcePhotoError(
                f"tile {tile!r} is neither in the lock's {SWISSIMAGE_SOURCE} tiles nor in absent"
            )
        if tile not in seen:
            seen.add(tile)
            ordered.append(tile)
    return ordered


def _check_photo_provenance(
    path: Path, swissimage: dict, entry: dict, needed_tiles: list[str]
) -> None:
    def fail(message: str) -> SourcePhotoError:
        return SourcePhotoError(
            f"{path}: {message}; `{photo_step.DOWNLOAD_COMMAND}` downloads what it asks for"
        )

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
    for key in ("dataset", "collection", "edition", "resolution_m"):
        wanted = SWISSIMAGE_SOURCE if key == "dataset" else swissimage.get(key)
        if provenance.get(key) != wanted:
            raise fail(f"it lists {key} {provenance.get(key)!r}, the config asks for {wanted!r}")
    entries = provenance.get("tiles")
    if not isinstance(entries, list) or not all(isinstance(item, dict) for item in entries):
        raise fail("its tiles are not a list of objects")
    by_tile: dict[str, dict] = {}
    for item in entries:
        tile = item.get("tile")
        if not isinstance(tile, str) or tile in by_tile:
            raise fail(f"invalid or duplicate tile entry {tile!r} in provenance.json")
        by_tile[tile] = item
    locked_tiles = entry["tiles"]
    for tile in needed_tiles:
        if tile not in by_tile:
            raise fail(f"tile {tile} is missing from provenance.json")
        item = by_tile[tile]
        pinned = locked_tiles[tile]
        if item.get("file") != pinned["file"] or item.get("sha256") != pinned["sha256"]:
            raise fail(
                f"tile {tile}: provenance.json lists {item.get('file')!r} with SHA-256 "
                f"{item.get('sha256')!r}, lock pins {pinned['file']!r} with SHA-256 "
                f"{pinned['sha256']!r}"
            )


def _prepare_sentinel(
    datasets: dict, lock: dict, raw_root: Path
) -> tuple[dict, dict, list[tuple[str, Path, str]]]:
    try:
        cfg = sentinel_step.check_sentinel_config(datasets, fail=SourcePhotoError)
        problem = sentinel_step.fit_problem(lock, datasets)
        if problem:
            raise SourcePhotoError(problem)
        entry = lock["datasets"][SENTINEL_SOURCE]
        sentinel_step.check_lock_entry(entry, fail=SourcePhotoError)
        folder = raw_root / SENTINEL_SOURCE / cfg["edition"]
        sentinel_step.check_provenance(folder / PROVENANCE, cfg, entry, fail=SourcePhotoError)
    except sentinel_step.SentinelError as exc:
        raise SourcePhotoError(str(exc)) from exc

    resolution_m = float(cfg["resolution_m"])
    scene_paths: list[tuple[str, Path, str]] = []
    for scene_id in sorted(entry["scenes"]):
        meta = entry["scenes"][scene_id]
        path = folder / meta["file"]
        try:
            actual = _sha256_of(path)
        except OSError as exc:
            raise SourcePhotoError(
                f"scene {scene_id}: {path}: cannot read it: {exc}; "
                f"`{sentinel_step.DOWNLOAD_COMMAND}` fetches it"
            ) from exc
        if actual != meta["sha256"]:
            raise SourcePhotoError(
                f"scene {scene_id}: {path}: it has SHA-256 {actual}, lock pins {meta['sha256']}; "
                f"`{sentinel_step.DOWNLOAD_COMMAND}` fetches it again"
            )
        try:
            with rasterio.open(path) as ds:
                if ds.crs is None:
                    raise SourcePhotoError(f"scene {scene_id}: {path}: missing CRS")
                if ds.count != sentinel_step.BANDS or any(dt != "uint8" for dt in ds.dtypes):
                    raise SourcePhotoError(
                        f"scene {scene_id}: {path}: expected {sentinel_step.BANDS} uint8 bands, "
                        f"found {ds.count} bands {list(ds.dtypes)}"
                    )
                px_w, px_h = abs(ds.transform.a), abs(ds.transform.e)
                if not (
                    math.isclose(px_w, resolution_m, rel_tol=1e-6)
                    and math.isclose(px_h, resolution_m, rel_tol=1e-6)
                ):
                    raise SourcePhotoError(
                        f"scene {scene_id}: {path}: expected {resolution_m} m pixels, "
                        f"found {px_w} × {px_h} m"
                    )
        except RasterioError as exc:
            raise SourcePhotoError(f"scene {scene_id}: {path}: cannot read GeoTIFF: {exc}") from exc
        scene_paths.append((scene_id, path, meta["sha256"]))
    return cfg, entry, scene_paths


def _normalize_band_means(
    band_means: dict[int, tuple[int, int, int]] | None,
) -> dict[int, tuple[int, int, int]] | None:
    if not band_means:
        return None
    normalized: dict[int, tuple[int, int, int]] = {}
    for band, rgb in band_means.items():
        if type(band) is not int:
            raise SourcePhotoError(f"altitude band key must be an int, found {band!r}")
        if len(rgb) != 3 or any(not (0 <= int(c) <= 255) for c in rgb):
            raise SourcePhotoError(f"band {band}: RGB must be 3 uint8 values, found {rgb!r}")
        normalized[band] = (int(rgb[0]), int(rgb[1]), int(rgb[2]))
    return normalized


def _optional_regio_info(
    datasets: dict, lock: dict, raw_root: Path
) -> tuple[str, int, dict[str, tuple[str, str]]] | None:
    if "swissaltiregio" not in datasets or "swissaltiregio" not in lock.get("datasets", {}):
        return None
    regio_cfg = datasets["swissaltiregio"]
    regio_entry = lock["datasets"]["swissaltiregio"]
    edition = regio_cfg.get("edition")
    resolution_m = regio_cfg.get("resolution_m")
    if not isinstance(edition, str) or type(resolution_m) is not int:
        return None
    folder = raw_root / "swissaltiregio" / edition
    if not (folder / PROVENANCE).is_file():
        return None
    tiles = {
        t: (str(folder / meta["file"]), meta["sha256"])
        for t, meta in regio_entry.get("tiles", {}).items()
    }
    return str(folder), resolution_m, tiles


def _load_up_to_date_sidecar(
    photo_dir: Path,
    tile: str,
    cell: float,
    side_pixels: int,
    expected_source: str,
    world_sha256: str,
    expected_entry_sha: str,
) -> dict | None:
    json_path = photo_dir / f"{tile}.json"
    jpg_path = photo_dir / f"{tile}.jpg"
    if not (json_path.is_file() and jpg_path.is_file()):
        return None
    try:
        data = json.loads(json_path.read_bytes().decode("utf-8"))
    except (OSError, UnicodeDecodeError, ValueError):
        return None
    if not isinstance(data, dict) or set(data) != SIDECAR_KEYS:
        return None
    if (
        data.get("tile") != tile
        or data.get("cell_m") != cell
        or data.get("columns") != side_pixels
        or data.get("rows") != side_pixels
        or data.get("source") != expected_source
        or data.get("world_sha256") != world_sha256
        or data.get("entry_sha256") != expected_entry_sha
    ):
        return None
    for key in ("pixels_sha256", "sha256"):
        if not (isinstance(data.get(key), str) and SHA256_HEX.fullmatch(data[key])):
            return None
    try:
        actual_jpg_sha = _sha256_of(jpg_path)
    except OSError:
        return None
    if actual_jpg_sha != data["sha256"]:
        return None
    return data


def _run_tile_task(task: tuple) -> dict:
    kind = task[0]
    if kind == "swiss":
        _, tile, tif_path, expected_sha, photo_dir, cell, k, side_pixels, world_sha, entry_sha = (
            task
        )
        return _build_swiss_tile(
            tile,
            Path(tif_path),
            expected_sha,
            Path(photo_dir),
            cell,
            k,
            side_pixels,
            world_sha,
            entry_sha,
        )
    (
        _,
        tile,
        scene_paths,
        resolution_m,
        photo_dir,
        cell,
        side_pixels,
        world_sha,
        entry_sha,
        band_means,
        regio_info,
    ) = task
    return _build_absent_tile(
        tile,
        [(s, Path(p), sha) for s, p, sha in scene_paths],
        resolution_m,
        Path(photo_dir),
        cell,
        side_pixels,
        world_sha,
        entry_sha,
        band_means,
        regio_info,
    )


def _build_swiss_tile(
    tile: str,
    tif_path: Path,
    expected_sha256: str,
    photo_dir: Path,
    cell: float,
    k: int,
    side_pixels: int,
    world_sha256: str,
    entry_sha256_hex: str,
) -> dict:
    item = photo_step.PhotoTile(tile=tile, path=tif_path, sha256=expected_sha256)
    try:
        raw = photo_step._verified_bytes(item)
    except photo_step.PhotoError as exc:
        raise SourcePhotoError(str(exc)) from exc

    strip_rows = max(1, round(photo_step.STRIP_M / cell))
    grid = np.empty((side_pixels, side_pixels, photo_step.TILE_BANDS), dtype=np.uint8)
    try:
        with (
            rasterio.Env(GDAL_CACHEMAX=photo_step.GDAL_CACHE_MB),
            MemoryFile(raw) as memory,
            memory.open() as ds,
        ):
            photo_step._check_tile(ds, item)
            for first in range(0, side_pixels, strip_rows):
                last = min(side_pixels, first + strip_rows)
                r0, r1 = first * k, last * k
                window = rasterio.windows.Window(0, r0, photo_step.TILE_PIXELS, r1 - r0)
                part = ds.read(window=window)
                mosaic = np.ascontiguousarray(part.transpose(1, 2, 0))
                grid[first:last] = photo_step._block_means(mosaic, k)
    except photo_step.PhotoError as exc:
        raise SourcePhotoError(str(exc)) from exc
    except RasterioError as exc:
        raise SourcePhotoError(f"tile {tile}: {tif_path}: cannot read GeoTIFF: {exc}") from exc
    finally:
        del raw

    return _write_tile_outputs(
        photo_dir,
        tile,
        grid,
        cell,
        SWISSIMAGE_SOURCE,
        world_sha256,
        entry_sha256_hex,
    )


def _build_absent_tile(
    tile: str,
    scene_paths: list[tuple[str, Path, str]],
    resolution_m: float,
    photo_dir: Path,
    cell: float,
    side_pixels: int,
    world_sha256: str,
    entry_sha256_hex: str,
    band_means: dict[int, tuple[int, int, int]] | None,
    regio_info: tuple[str, int, dict[str, tuple[str, str]]] | None,
) -> dict:
    e_km, n_km = tile_sort_key(tile)
    e_min, n_min = e_km * TILE_M, n_km * TILE_M
    e_max, n_max = e_min + TILE_M, n_min + TILE_M
    box = (e_min, e_max, n_min, n_max)
    target_crs = CRS.from_epsg(sentinel_step.TARGET_EPSG)
    target_transform = Affine(cell, 0.0, float(e_min), 0.0, -cell, float(n_max))

    mosaic_rgb = np.zeros((side_pixels, side_pixels, sentinel_step.BANDS), dtype=np.uint8)
    mosaic_valid = np.zeros((side_pixels, side_pixels), dtype=bool)

    for scene_id, path, _expected_sha in scene_paths:
        try:
            with rasterio.Env(GDAL_CACHEMAX=photo_step.GDAL_CACHE_MB), rasterio.open(path) as ds:
                window = sentinel_step._intersecting_window(ds, target_crs, box)
                if window is None:
                    continue
                src = ds.read([1, 2, 3], window=window)
                src_transform = ds.window_transform(window)
                src_crs = ds.crs
        except RasterioError as exc:
            raise SourcePhotoError(
                f"scene {scene_id}: {path}: cannot read GeoTIFF ({resolution_m} m): {exc}"
            ) from exc

        scene_rgb, scene_valid = sentinel_step._reproject_scene(
            src,
            src_transform,
            src_crs,
            target_transform,
            target_crs,
            side_pixels,
            side_pixels,
        )
        take = scene_valid & ~mosaic_valid
        if np.any(take):
            mosaic_rgb[take] = scene_rgb[take]
            mosaic_valid[take] = True

    if not np.all(mosaic_valid):
        _fill_invalid_pixels(mosaic_rgb, mosaic_valid, tile, cell, band_means, regio_info)

    return _write_tile_outputs(
        photo_dir,
        tile,
        mosaic_rgb,
        cell,
        SENTINEL_SOURCE,
        world_sha256,
        entry_sha256_hex,
    )


def _fill_invalid_pixels(
    rgb: np.ndarray,
    valid: np.ndarray,
    tile: str,
    cell: float,
    band_means: dict[int, tuple[int, int, int]] | None,
    regio_info: tuple[str, int, dict[str, tuple[str, str]]] | None,
) -> None:
    """Fill `~valid` pixels via 100 m altitude bands if available, else neutral RGB."""
    invalid = ~valid
    if band_means and regio_info is not None:
        heights = _regio_heights_for_tile(tile, cell, rgb.shape[0], regio_info)
        if heights is not None:
            from mattini.farcolour import _donor_band

            sorted_bands = sorted(band_means)
            bands = np.floor(heights[invalid] / BAND_M).astype(np.int64)
            unique_bands, inverse = np.unique(bands, return_inverse=True)
            palette = np.array(
                [band_means[_donor_band(int(b), sorted_bands)] for b in unique_bands],
                dtype=np.uint8,
            ).reshape(len(unique_bands), 3)
            rgb[invalid] = palette[inverse]
            return
    rgb[invalid] = np.array(NEUTRAL_RGB, dtype=np.uint8)


def _regio_heights_for_tile(
    tile: str,
    cell: float,
    side_pixels: int,
    regio_info: tuple[str, int, dict[str, tuple[str, str]]],
) -> np.ndarray | None:
    """Bilinearly interpolate swissALTIRegio 10 m heights onto the tile's pixel centres."""
    from mattini.download import REGIO_ORIGIN_M, REGIO_TILE_M
    from mattini.surroundings import regio_tile_bytes, regio_tile_samples

    _, resolution_m, regio_tiles = regio_info
    e_km, n_km = tile_sort_key(tile)
    e_min, n_min = e_km * TILE_M, n_km * TILE_M
    e_max, n_max = e_min + TILE_M, n_min + TILE_M

    origin_e, origin_n = REGIO_ORIGIN_M
    half_r = resolution_m / 2.0
    first_re = math.floor((e_min - half_r - origin_e) / REGIO_TILE_M)
    last_re = math.floor((e_max + half_r - origin_e) / REGIO_TILE_M)
    first_rn = math.floor((n_min - half_r - origin_n) / REGIO_TILE_M)
    last_rn = math.floor((n_max + half_r - origin_n) / REGIO_TILE_M)

    # Sample centres lie at W + resolution/2 + resolution * i (half-cell shifted from km lines).
    g_e0 = e_min - half_r
    g_n0 = n_min - half_r
    cols_c = (e_max - e_min) // resolution_m + 2
    rows_c = (n_max - n_min) // resolution_m + 2
    coarse = np.full((rows_c, cols_c), np.nan, dtype=np.float64)

    for re_idx in range(first_re, last_re + 1):
        for rn_idx in range(first_rn, last_rn + 1):
            rtile = (
                f"{(origin_e + re_idx * REGIO_TILE_M) // 1000}-"
                f"{(origin_n + rn_idx * REGIO_TILE_M) // 1000}"
            )
            if rtile not in regio_tiles:
                continue
            rpath_str, expected_sha = regio_tiles[rtile]
            rpath = Path(rpath_str)
            data = regio_tile_bytes(rpath, rtile)
            if hashlib.sha256(data).hexdigest() != expected_sha:
                raise SourcePhotoError(f"regio tile {rtile}: SHA-256 mismatch at {rpath}")
            xs, ys, cents = regio_tile_samples(data, rtile, rpath, resolution_m)
            ci, rem_x = np.divmod(2 * (xs - e_min) + resolution_m, 2 * resolution_m)
            ri, rem_y = np.divmod(2 * (ys - n_min) + resolution_m, 2 * resolution_m)
            mask = (
                (rem_x == 0) & (rem_y == 0) & (ci >= 0) & (ci < cols_c) & (ri >= 0) & (ri < rows_c)
            )
            coarse[ri[mask], ci[mask]] = cents[mask].astype(np.float64) / 100.0

    if not np.all(np.isfinite(coarse[1:-1, 1:-1])):
        return None
    # Edge-clamp the 1-sample outer halo if a neighbouring regio tile was outside the lock.
    coarse[0, 1:-1] = np.where(np.isfinite(coarse[0, 1:-1]), coarse[0, 1:-1], coarse[1, 1:-1])
    coarse[-1, 1:-1] = np.where(np.isfinite(coarse[-1, 1:-1]), coarse[-1, 1:-1], coarse[-2, 1:-1])
    coarse[:, 0] = np.where(np.isfinite(coarse[:, 0]), coarse[:, 0], coarse[:, 1])
    coarse[:, -1] = np.where(np.isfinite(coarse[:, -1]), coarse[:, -1], coarse[:, -2])

    # Pixel centres: e = e_min + cell/2 + cell*col, n = n_max - cell/2 - cell*row
    e_centres = e_min + cell * (np.arange(side_pixels, dtype=np.float64) + 0.5)
    n_centres = n_max - cell * (np.arange(side_pixels, dtype=np.float64) + 0.5)
    u = (e_centres - g_e0) / resolution_m
    v = (n_centres - g_n0) / resolution_m
    c0 = np.clip(np.floor(u).astype(np.int64), 0, cols_c - 2)
    r0 = np.clip(np.floor(v).astype(np.int64), 0, rows_c - 2)
    du = (u - c0)[None, :]
    dv = (v - r0)[:, None]
    z00 = coarse[r0[:, None], c0[None, :]]
    z10 = coarse[r0[:, None], (c0 + 1)[None, :]]
    z01 = coarse[(r0 + 1)[:, None], c0[None, :]]
    z11 = coarse[(r0 + 1)[:, None], (c0 + 1)[None, :]]
    return (1.0 - dv) * ((1.0 - du) * z00 + du * z10) + dv * ((1.0 - du) * z01 + du * z11)


def _write_tile_outputs(
    photo_dir: Path,
    tile: str,
    pixels: np.ndarray,
    cell: float,
    source_name: str,
    world_sha256: str,
    entry_sha256_hex: str,
) -> dict:
    contiguous = np.ascontiguousarray(pixels)
    pixels_sha256 = hashlib.sha256(contiguous).hexdigest()
    try:
        jpeg_bytes = photo_step.encode_jpeg(contiguous)
    except photo_step.PhotoError as exc:
        raise SourcePhotoError(str(exc)) from exc
    jpeg_sha256 = hashlib.sha256(jpeg_bytes).hexdigest()

    sidecar = {
        "tile": tile,
        "cell_m": float(cell),
        "columns": int(contiguous.shape[1]),
        "rows": int(contiguous.shape[0]),
        "source": source_name,
        "pixels_sha256": pixels_sha256,
        "sha256": jpeg_sha256,
        "world_sha256": world_sha256,
        "entry_sha256": entry_sha256_hex,
    }
    jpg_path = photo_dir / f"{tile}.jpg"
    json_path = photo_dir / f"{tile}.json"
    _replace(jpg_path, jpeg_bytes)
    _replace(json_path, _json_bytes(sidecar))
    return sidecar


def _cleanup_parts(folder: Path) -> None:
    for path in folder.glob("*.part"):
        if path.is_file():
            path.unlink(missing_ok=True)


def _sha256_of(path: Path) -> str:
    with open(path, "rb") as file:
        return hashlib.file_digest(file, "sha256").hexdigest()


def _json_bytes(data: dict) -> bytes:
    return (json.dumps(data, indent=2, sort_keys=True, ensure_ascii=False) + "\n").encode("utf-8")


def _replace(path: Path, data: bytes) -> None:
    part = path.with_name(f"{path.name}.{os.getpid()}.part")
    part.write_bytes(data)
    os.replace(part, path)
