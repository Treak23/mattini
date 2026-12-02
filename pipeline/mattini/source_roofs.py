"""Per-tile roof colour builder for M5 municipality caching (`source_roofs`).

For each requested 1 km LV95 tile, extracts the buildings from `swissbuildings3d` whose
snapped bounding-box centre lies in `[E, E + 1000) × [N, N + 1000)` (exact `buildings.py`
/ `roofs.py` rule), samples their roof triangles against raw 0.1 m `swissimage` tiles
(or `<source_root>/photo/<tile>.jpg` 0.2 m tiles / `absent` handling), and writes
`<source_root>/roofs/<tile>.json` matching `roofs.py`'s per-building schema and lower-median
colour determinism.

Each needed photo tile is decoded at most once and evaluated only against buildings whose
roof bounding box intersects that photo tile, so buildings straddling tile borders receive
exact cross-tile pixel counts matching `roofs.py`, while tiles with zero buildings or
`absent` sheets emit deterministic empty `buildings: []` records without touching imagery.
"""

from __future__ import annotations

import hashlib
import io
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
from PIL import Image
from rasterio.errors import RasterioError
from rasterio.io import MemoryFile

from mattini import photo as photo_step
from mattini import roofs as roofs_step
from mattini import sheets as sheets_step
from mattini.buildings import (
    BuildingsError,
    _check_solid,
    _signed_volume,
    _snapped,
    _weld,
    read_sheet,
)
from mattini.download import PROVENANCE
from mattini.lock import SHA256_HEX, LockError, entries_sha256, entry_sha256
from mattini.world import World, parse_world, read_config_bytes

TILE_M = roofs_step.TILE_M
UNITS_PER_M = roofs_step.UNITS_PER_M
TILE_UNITS = TILE_M * UNITS_PER_M
BUILDINGS_DATASET = roofs_step.BUILDINGS
PHOTO_DATASET = roofs_step.PHOTO
SENTINEL_DATASET = "sentinel2_l2a"
FORMAT = roofs_step.FORMAT
DEFAULT_WORKERS = 8
PHOTO_MODES = frozenset({"auto", "raw", "source_photo"})
TILE_ID = re.compile(r"([0-9]+)-([0-9]+)")
SIDECAR_KEYS = frozenset(
    {"tile", "format", "lv95_box", "buildings", "source", "world_sha256", "entry_sha256"}
)

Progress = Callable[[str], None]
_DEFAULT_READ_SHEET = read_sheet


class SourceRoofsError(ValueError):
    """Per-tile source roof colour generation or validation failed; the message says why."""


def tile_sort_key(tile: str) -> tuple[int, int]:
    """Sort key (east km outer, north km inner) matching `download.area_tiles`."""
    match = TILE_ID.fullmatch(tile) if isinstance(tile, str) else None
    if match is None:
        raise SourceRoofsError(f"invalid tile id {tile!r}: expected '<e km>-<n km>'")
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


def build_source_roofs(
    world: World,
    datasets: dict,
    lock: dict,
    raw_root: Path | str,
    source_root: Path | str,
    *,
    tiles: Iterable[str] | None = None,
    workers: int | None = None,
    force: bool = False,
    photo_mode: str = "auto",
    progress: Progress | None = None,
) -> list[dict]:
    """Build `<source_root>/roofs/<tile>.json` for every requested 1 km tile.

    `photo_mode`:
    - `"auto"` (default): sample raw 0.1 m `swissimage` for Swiss tiles (exact parity with
      `roofs.py`), and `<source_root>/photo/<tile>.jpg` (upsampled 2×2 to 0.1 m) for `absent`
      tiles (requiring `source_photo` to be built first).
    - `"raw"`: sample raw 0.1 m `swissimage` only (skip `absent` photo tiles).
    - `"source_photo"`: sample `<source_root>/photo/<tile>.jpg` for all tiles.
    """
    say = progress or (lambda _: None)
    if photo_mode not in PHOTO_MODES:
        raise SourceRoofsError(
            f"photo_mode must be one of {sorted(PHOTO_MODES)}, found {photo_mode!r}"
        )
    resolved_workers = _resolve_workers(workers)

    world_raw = read_config_bytes(world.path)
    if parse_world(world_raw, world.path) != world:
        raise SourceRoofsError(
            f"{world.path}: the world config changed while building source roofs"
        )
    world_sha256 = hashlib.sha256(world_raw).hexdigest()

    buildings_cfg = _dataset(datasets, BUILDINGS_DATASET)
    swissimage_cfg = _swissimage_config(datasets)
    buildings_entry = _checked_buildings_entry(lock, buildings_cfg)
    photo_entry = _checked_photo_entry(lock, swissimage_cfg)

    target_tiles = _resolve_tiles(tiles, photo_entry)
    base_entry_sha = entries_sha256(lock, (BUILDINGS_DATASET, PHOTO_DATASET))
    sentinel_entry_sha = (
        entries_sha256(lock, (SENTINEL_DATASET, BUILDINGS_DATASET, PHOTO_DATASET))
        if SENTINEL_DATASET in lock["datasets"]
        else base_entry_sha
    )

    raw_root_path = Path(raw_root)
    source_root_path = Path(source_root)
    roofs_dir = source_root_path / "roofs"
    photo_cache_dir = source_root_path / "photo"
    roofs_dir.mkdir(parents=True, exist_ok=True)

    results_by_tile: dict[str, dict] = {}
    stale_tiles: list[str] = []
    for tile in target_tiles:
        if not force:
            cached = _load_up_to_date_tile(
                roofs_dir / f"{tile}.json",
                tile,
                world_sha256,
                buildings_cfg,
                swissimage_cfg,
                buildings_entry,
                photo_entry,
                {base_entry_sha, sentinel_entry_sha},
            )
            if cached is not None:
                results_by_tile[tile] = cached
                continue
        stale_tiles.append(tile)

    if stale_tiles:
        stale_set = set(stale_tiles)
        present_sheets = buildings_entry["sheets"]
        absent_sheets = set(buildings_entry.get("absent", ()))

        needed_sheets_by_tile: dict[str, list[str]] = {}
        all_needed_sheets: set[str] = set()
        for tile in stale_tiles:
            near = sheets_step.sheets_near(tile_box(tile))
            for sheet in near:
                if sheet not in present_sheets and sheet not in absent_sheets:
                    raise SourceRoofsError(
                        f"tile {tile}: needed sheet {sheet!r} is neither in the lock's "
                        f"{BUILDINGS_DATASET} sheets nor in absent; `python -m mattini lock buildings` "
                        "updates the lock"
                    )
            needed_sheets_by_tile[tile] = [s for s in near if s in present_sheets]
            all_needed_sheets.update(needed_sheets_by_tile[tile])

        ordered_sheets = sorted(all_needed_sheets)
        raw_buildings_dir = raw_root_path / BUILDINGS_DATASET / buildings_cfg["edition"]
        if ordered_sheets:
            _check_buildings_provenance(
                raw_buildings_dir / PROVENANCE, buildings_cfg, buildings_entry, ordered_sheets
            )

        features = _read_all_sheets(
            ordered_sheets, raw_buildings_dir, present_sheets, resolved_workers, say
        )
        buildings_by_tile, all_buildings = _prepare_buildings(features, stale_set)
        del features

        # Determine which 1 km photo tiles intersect at least one prepared building's roof.
        buildings_per_photo_tile: dict[str, list[int]] = {}
        photo_tiles_per_building_tile: dict[str, set[str]] = {t: set() for t in stale_tiles}
        for idx, b in enumerate(all_buildings):
            if not b["roof_triangles"]:
                continue
            for ptile in _intersecting_photo_tiles(b["roof_bounds"]):
                buildings_per_photo_tile.setdefault(ptile, []).append(idx)
                photo_tiles_per_building_tile[b["tile"]].add(ptile)

        needed_photo_tiles = sorted(buildings_per_photo_tile, key=tile_sort_key)
        present_photo_tiles = photo_entry["tiles"]
        absent_photo_tiles = set(photo_entry.get("absent", ()))

        raw_photo_dir = raw_root_path / PHOTO_DATASET / swissimage_cfg["edition"]
        raw_needed = [
            pt
            for pt in needed_photo_tiles
            if photo_mode in ("auto", "raw") and pt in present_photo_tiles
        ]
        if raw_needed:
            _check_photo_provenance(
                raw_photo_dir / PROVENANCE, swissimage_cfg, photo_entry, raw_needed
            )

        counts = np.zeros((len(all_buildings), 3, 256), dtype=np.int64)
        pixel_totals = np.zeros(len(all_buildings), dtype=np.int64)
        used_absent_fallback_by_tile: dict[str, bool] = {t: False for t in stale_tiles}
        sampled_raw_tiles_by_building_tile: dict[str, set[str]] = {t: set() for t in stale_tiles}

        swiss_photo_entry_sha = entry_sha256(photo_entry)
        sentinel_photo_entry_sha: str | None = None
        if SENTINEL_DATASET in lock["datasets"]:
            try:
                sentinel_photo_entry_sha = entry_sha256(lock["datasets"][SENTINEL_DATASET])
            except LockError as exc:
                raise SourceRoofsError(str(exc)) from exc

        photo_tasks: list[tuple] = []
        for ptile in needed_photo_tiles:
            b_indices = buildings_per_photo_tile[ptile]
            subset = [(idx, all_buildings[idx]["roof_triangles"]) for idx in b_indices]
            if photo_mode in ("auto", "raw") and ptile in present_photo_tiles:
                meta = present_photo_tiles[ptile]
                photo_tasks.append(
                    ("raw", ptile, str(raw_photo_dir / meta["file"]), meta["sha256"], subset)
                )
            elif photo_mode in ("auto", "source_photo"):
                if ptile not in present_photo_tiles and ptile not in absent_photo_tiles:
                    # Outside lock domain (e.g. a roof overhanging outside locked area): skip cleanly
                    continue
                if ptile in present_photo_tiles:
                    expected_source = PHOTO_DATASET
                    expected_entry_sha = swiss_photo_entry_sha
                else:
                    if sentinel_photo_entry_sha is None:
                        raise SourceRoofsError(
                            f"tile {ptile}: lock has no {SENTINEL_DATASET!r} entry for absent photo "
                            "tile; build source_photo first"
                        )
                    expected_source = SENTINEL_DATASET
                    expected_entry_sha = sentinel_photo_entry_sha
                jpg_path = photo_cache_dir / f"{ptile}.jpg"
                if not jpg_path.is_file():
                    raise SourceRoofsError(
                        f"tile {ptile}: missing source photo {jpg_path}; build source_photo first"
                    )
                expected_sha = _verify_source_photo_sidecar(
                    photo_cache_dir / f"{ptile}.json",
                    ptile,
                    expected_source=expected_source,
                    world_sha256=world_sha256,
                    expected_entry_sha=expected_entry_sha,
                )
                photo_tasks.append(("source_photo", ptile, str(jpg_path), expected_sha, subset))
            else:
                # photo_mode == "raw" and ptile is absent/outside lock: skip cleanly
                continue

        if photo_tasks:
            say(f"sampling {len(photo_tasks)} photo tiles ({resolved_workers} workers)")
            if resolved_workers == 1 or len(photo_tasks) == 1:
                sampled = [_sample_photo_tile_task(task) for task in photo_tasks]
            else:
                ctx = multiprocessing.get_context("spawn")
                with ProcessPoolExecutor(max_workers=resolved_workers, mp_context=ctx) as pool:
                    sampled = list(pool.map(_sample_photo_tile_task, photo_tasks))

            for kind, ptile, deltas in sampled:
                for b_idx in buildings_per_photo_tile[ptile]:
                    btile = all_buildings[b_idx]["tile"]
                    if kind == "raw":
                        sampled_raw_tiles_by_building_tile[btile].add(ptile)
                    else:
                        used_absent_fallback_by_tile[btile] = True
                for b_idx, c_delta, p_delta in deltas:
                    counts[b_idx] += c_delta
                    pixel_totals[b_idx] += p_delta

        for tile in stale_tiles:
            b_indices = buildings_by_tile.get(tile, [])
            buildings_out = [
                {
                    "roof": roofs_step._lower_median(counts[b_idx], int(pixel_totals[b_idx])),
                    "roof_pixels": int(pixel_totals[b_idx]),
                    "triangles": all_buildings[b_idx]["triangles"],
                    "uuid": all_buildings[b_idx]["uuid"],
                    "vertices": all_buildings[b_idx]["vertices"],
                }
                for b_idx in b_indices
            ]
            e_min, e_max, n_min, n_max = tile_box(tile)
            tile_raw_photos = sorted(sampled_raw_tiles_by_building_tile[tile], key=tile_sort_key)
            entry_sha = sentinel_entry_sha if used_absent_fallback_by_tile[tile] else base_entry_sha
            doc = {
                "buildings": buildings_out,
                "entry_sha256": entry_sha,
                "format": FORMAT,
                "lv95_box": {
                    "e_max": e_max,
                    "e_min": e_min,
                    "n_max": n_max,
                    "n_min": n_min,
                },
                "source": {
                    "buildings": {
                        "attribution": buildings_cfg["attribution"],
                        "collection": buildings_cfg["collection"],
                        "dataset": BUILDINGS_DATASET,
                        "edition": buildings_cfg["edition"],
                        "sheets": [
                            {"sha256": present_sheets[s]["sha256"], "sheet": s}
                            for s in needed_sheets_by_tile[tile]
                        ],
                    },
                    "photo": {
                        "attribution": swissimage_cfg["attribution"],
                        "collection": swissimage_cfg["collection"],
                        "dataset": PHOTO_DATASET,
                        "edition": swissimage_cfg["edition"],
                        "resolution_m": swissimage_cfg["resolution_m"],
                        "tiles": [
                            {"sha256": present_photo_tiles[pt]["sha256"], "tile": pt}
                            for pt in tile_raw_photos
                        ],
                    },
                },
                "tile": tile,
                "world_sha256": world_sha256,
            }
            _replace(roofs_dir / f"{tile}.json", _json_bytes(doc))
            results_by_tile[tile] = doc

    _cleanup_parts(roofs_dir)
    return [results_by_tile[tile] for tile in target_tiles]


def _resolve_workers(workers: int | None) -> int:
    if workers is None:
        return max(1, min(DEFAULT_WORKERS, os.cpu_count() or 1))
    if type(workers) is not int or workers < 1:
        raise SourceRoofsError(f"workers must be a positive integer, found {workers!r}")
    return workers


def _dataset(datasets: dict, name: str) -> dict:
    if not isinstance(datasets, dict) or name not in datasets:
        raise SourceRoofsError(
            f"config/datasets.json has no {name!r} dataset: its collection, edition and "
            "attribution are read from there"
        )
    return datasets[name]


def _swissimage_config(datasets: dict) -> dict:
    try:
        return photo_step.swissimage_dataset(datasets)
    except photo_step.PhotoError as exc:
        raise SourceRoofsError(str(exc)) from exc


def _checked_buildings_entry(lock: object, buildings_cfg: dict) -> dict:
    if not isinstance(lock, dict) or not isinstance(lock.get("datasets"), dict):
        raise SourceRoofsError(
            "the lock has no 'datasets' mapping; run `python -m mattini lock buildings`"
        )
    entry = lock["datasets"].get(BUILDINGS_DATASET)
    if not isinstance(entry, dict):
        raise SourceRoofsError(
            f"the lock has no {BUILDINGS_DATASET!r} entry; run `python -m mattini lock buildings`"
        )
    for key in ("collection", "edition"):
        if entry.get(key) != buildings_cfg.get(key):
            raise SourceRoofsError(
                f"the lock's {BUILDINGS_DATASET} {key} is {entry.get(key)!r}, config pins "
                f"{buildings_cfg.get(key)!r}; run `python -m mattini lock buildings`"
            )
    sheets = entry.get("sheets")
    if not isinstance(sheets, dict):
        raise SourceRoofsError(
            f"the lock's {BUILDINGS_DATASET} entry has no sheets; run `python -m mattini lock buildings`"
        )
    for sheet, meta in sheets.items():
        if not isinstance(sheet, str) or not sheets_step.SHEET_ID.fullmatch(sheet):
            raise SourceRoofsError(f"lock {BUILDINGS_DATASET}: invalid sheet id {sheet!r}")
        if not isinstance(meta, dict) or set(meta) != {"file", "sha256"}:
            raise SourceRoofsError(
                f"lock {BUILDINGS_DATASET} sheet {sheet!r} must have keys ['file', 'sha256']"
            )
        if not isinstance(meta["sha256"], str) or not SHA256_HEX.fullmatch(meta["sha256"]):
            raise SourceRoofsError(f"lock {BUILDINGS_DATASET} sheet {sheet!r}: invalid sha256")
    absent = entry.get("absent", [])
    if not isinstance(absent, list) or absent != sorted(set(absent)):
        raise SourceRoofsError(
            f"lock {BUILDINGS_DATASET} absent must be a sorted list of distinct sheet ids"
        )
    for sheet in absent:
        if not isinstance(sheet, str) or not sheets_step.SHEET_ID.fullmatch(sheet):
            raise SourceRoofsError(f"lock {BUILDINGS_DATASET} absent: invalid sheet id {sheet!r}")
        if sheet in sheets:
            raise SourceRoofsError(
                f"lock {BUILDINGS_DATASET} sheet {sheet!r} cannot be in both sheets and absent"
            )
    if not sheets and not absent:
        raise SourceRoofsError(
            f"the lock's {BUILDINGS_DATASET} entry has neither sheets nor absent"
        )
    return entry


def _checked_photo_entry(lock: object, swissimage_cfg: dict) -> dict:
    assert isinstance(lock, dict) and isinstance(lock.get("datasets"), dict)
    entry = lock["datasets"].get(PHOTO_DATASET)
    if not isinstance(entry, dict):
        raise SourceRoofsError(
            f"the lock has no {PHOTO_DATASET!r} entry; run `python -m mattini lock photo`"
        )
    for key in ("collection", "edition", "resolution_m"):
        if entry.get(key) != swissimage_cfg.get(key):
            raise SourceRoofsError(
                f"the lock's {PHOTO_DATASET} {key} is {entry.get(key)!r}, config pins "
                f"{swissimage_cfg.get(key)!r}; run `python -m mattini lock photo`"
            )
    tiles = entry.get("tiles")
    if not isinstance(tiles, dict):
        raise SourceRoofsError(
            f"the lock's {PHOTO_DATASET} entry has no tiles; run `python -m mattini lock photo`"
        )
    for tile, meta in tiles.items():
        tile_sort_key(tile)
        if not isinstance(meta, dict) or set(meta) != {"file", "sha256"}:
            raise SourceRoofsError(
                f"lock {PHOTO_DATASET} tile {tile!r} must have keys ['file', 'sha256']"
            )
        if not isinstance(meta["sha256"], str) or not SHA256_HEX.fullmatch(meta["sha256"]):
            raise SourceRoofsError(f"lock {PHOTO_DATASET} tile {tile!r}: invalid sha256")
    absent = entry.get("absent", [])
    if not isinstance(absent, list) or absent != sorted(set(absent)):
        raise SourceRoofsError(
            f"lock {PHOTO_DATASET} absent must be a sorted list of distinct tile ids"
        )
    for tile in absent:
        tile_sort_key(tile)
        if tile in tiles:
            raise SourceRoofsError(
                f"lock {PHOTO_DATASET} tile {tile!r} cannot be in both tiles and absent"
            )
    if not tiles and not absent:
        raise SourceRoofsError(f"the lock's {PHOTO_DATASET} entry has neither tiles nor absent")
    return entry


def _resolve_tiles(tiles: Iterable[str] | None, photo_entry: dict) -> list[str]:
    if tiles is None:
        all_tiles = set(photo_entry["tiles"]) | set(photo_entry.get("absent", ()))
        return sorted(all_tiles, key=tile_sort_key)
    seen: set[str] = set()
    ordered: list[str] = []
    for tile in tiles:
        tile_sort_key(tile)
        if tile not in seen:
            seen.add(tile)
            ordered.append(tile)
    return ordered


def _load_up_to_date_tile(
    path: Path,
    tile: str,
    world_sha256: str,
    buildings_cfg: dict,
    swissimage_cfg: dict,
    buildings_entry: dict,
    photo_entry: dict,
    valid_entry_shas: set[str],
) -> dict | None:
    if not path.is_file():
        return None
    try:
        doc = json.loads(path.read_bytes().decode("utf-8"))
    except (OSError, UnicodeDecodeError, ValueError):
        return None
    if not isinstance(doc, dict) or set(doc) != SIDECAR_KEYS:
        return None
    if (
        doc.get("tile") != tile
        or doc.get("format") != FORMAT
        or doc.get("world_sha256") != world_sha256
        or doc.get("entry_sha256") not in valid_entry_shas
    ):
        return None
    e_min, e_max, n_min, n_max = tile_box(tile)
    if doc.get("lv95_box") != {"e_max": e_max, "e_min": e_min, "n_max": n_max, "n_min": n_min}:
        return None
    source = doc.get("source")
    if not isinstance(source, dict) or set(source) != {"buildings", "photo"}:
        return None
    b_src, p_src = source["buildings"], source["photo"]
    if not isinstance(b_src, dict) or set(b_src) != roofs_step.BUILDINGS_SOURCE_KEYS:
        return None
    if not isinstance(p_src, dict) or set(p_src) != roofs_step.PHOTO_SOURCE_KEYS:
        return None
    if (
        b_src.get("dataset") != BUILDINGS_DATASET
        or b_src.get("edition") != buildings_cfg["edition"]
        or b_src.get("collection") != buildings_cfg["collection"]
        or b_src.get("attribution") != buildings_cfg["attribution"]
    ):
        return None
    if (
        p_src.get("dataset") != PHOTO_DATASET
        or p_src.get("edition") != swissimage_cfg["edition"]
        or p_src.get("collection") != swissimage_cfg["collection"]
        or p_src.get("attribution") != swissimage_cfg["attribution"]
        or p_src.get("resolution_m") != swissimage_cfg["resolution_m"]
    ):
        return None
    for item in b_src["sheets"]:
        if not isinstance(item, dict) or set(item) != roofs_step.SHEET_KEYS:
            return None
        pinned = buildings_entry["sheets"].get(item["sheet"])
        if pinned is None or item["sha256"] != pinned["sha256"]:
            return None
    for item in p_src["tiles"]:
        if not isinstance(item, dict) or set(item) != roofs_step.TILE_KEYS:
            return None
        pinned = photo_entry["tiles"].get(item["tile"])
        if pinned is None or item["sha256"] != pinned["sha256"]:
            return None
    try:
        roofs_step._check_chunks([{"tile": tile, "buildings": doc["buildings"]}], SourceRoofsError)
    except SourceRoofsError:
        return None
    return doc


def _check_buildings_provenance(
    path: Path, buildings_cfg: dict, entry: dict, needed_sheets: list[str]
) -> None:
    def fail(message: str) -> SourceRoofsError:
        return SourceRoofsError(
            f"{path}: {message}; `{roofs_step.DOWNLOAD_BUILDINGS_COMMAND}` downloads what it asks for"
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
    for key in ("dataset", "collection", "edition"):
        wanted = BUILDINGS_DATASET if key == "dataset" else buildings_cfg.get(key)
        if provenance.get(key) != wanted:
            raise fail(f"it lists {key} {provenance.get(key)!r}, the config asks for {wanted!r}")
    entries = provenance.get("sheets")
    if not isinstance(entries, list) or not all(isinstance(item, dict) for item in entries):
        raise fail("its sheets are not a list of objects")
    by_sheet: dict[str, dict] = {}
    for item in entries:
        sheet = item.get("sheet")
        if not isinstance(sheet, str) or sheet in by_sheet:
            raise fail(f"invalid or duplicate sheet entry {sheet!r} in provenance.json")
        by_sheet[sheet] = item
    locked_sheets = entry["sheets"]
    for sheet in needed_sheets:
        if sheet not in by_sheet:
            raise fail(f"sheet {sheet} is missing from provenance.json")
        item = by_sheet[sheet]
        pinned = locked_sheets[sheet]
        if item.get("file") != pinned["file"] or item.get("sha256") != pinned["sha256"]:
            raise fail(
                f"sheet {sheet}: provenance.json lists {item.get('file')!r} with SHA-256 "
                f"{item.get('sha256')!r}, lock pins {pinned['file']!r} with SHA-256 "
                f"{pinned['sha256']!r}"
            )


def _check_photo_provenance(
    path: Path, swissimage_cfg: dict, entry: dict, needed_tiles: list[str]
) -> None:
    def fail(message: str) -> SourceRoofsError:
        return SourceRoofsError(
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
        wanted = PHOTO_DATASET if key == "dataset" else swissimage_cfg.get(key)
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


def _read_sheet_task(task: tuple[str, str, str]) -> list[dict]:
    sheet, path_str, expected_sha = task
    path = Path(path_str)
    try:
        data = path.read_bytes()
    except OSError as exc:
        raise SourceRoofsError(
            f"sheet {sheet}: cannot read {path}: {exc}; `{roofs_step.DOWNLOAD_BUILDINGS_COMMAND}` "
            "fetches it again"
        ) from exc
    actual = hashlib.sha256(data).hexdigest()
    if actual != expected_sha:
        raise SourceRoofsError(
            f"sheet {sheet}: {path} has SHA-256 {actual}, provenance.json and the lock pin "
            f"{expected_sha}; `{roofs_step.DOWNLOAD_BUILDINGS_COMMAND}` fetches it again"
        )
    try:
        features = read_sheet(data, sheet)
    except BuildingsError as exc:
        raise SourceRoofsError(str(exc)) from exc
    return [dict(feature, sheet=sheet) for feature in features]


def _read_all_sheets(
    ordered_sheets: list[str],
    raw_buildings_dir: Path,
    present_sheets: dict,
    workers: int,
    say: Progress,
) -> list[dict]:
    if not ordered_sheets:
        return []
    tasks = [
        (
            sheet,
            str(raw_buildings_dir / present_sheets[sheet]["file"]),
            present_sheets[sheet]["sha256"],
        )
        for sheet in ordered_sheets
    ]
    for sheet, path_str, _ in tasks:
        say(f"reading {path_str}")
    if workers == 1 or len(tasks) == 1 or read_sheet is not _DEFAULT_READ_SHEET:
        features: list[dict] = []
        for task in tasks:
            features.extend(_read_sheet_task(task))
        return features
    ctx = multiprocessing.get_context("spawn")
    features = []
    with ProcessPoolExecutor(max_workers=workers, mp_context=ctx) as pool:
        for read in pool.map(_read_sheet_task, tasks):
            features.extend(read)
    return features


def _prepare_buildings(
    features: list[dict], target_tile_set: set[str]
) -> tuple[dict[str, list[int]], list[dict]]:
    """Select buildings whose centroid falls in `target_tile_set`, check solids, extract roofs."""
    candidates: list[tuple[dict, list, str]] = []
    for feature in features:
        try:
            snapped = _snapped(feature)
        except BuildingsError as exc:
            raise SourceRoofsError(str(exc)) from exc
        es = [point[0] for triangle in snapped for point in triangle]
        ns = [point[1] for triangle in snapped for point in triangle]
        centre_e = (min(es) + max(es)) / 2
        centre_n = (min(ns) + max(ns)) / 2
        tile = f"{math.floor(centre_e / TILE_M)}-{math.floor(centre_n / TILE_M)}"
        if tile in target_tile_set:
            candidates.append((feature, snapped, tile))

    seen: dict[str, int] = {}
    for feature, _, _ in candidates:
        seen[feature["uuid"]] = seen.get(feature["uuid"], 0) + 1
    for feature, _, _ in candidates:
        if seen[feature["uuid"]] > 1:
            sheet = feature.get("sheet")
            where = f"sheet {sheet}, UUID {feature['uuid']}" if sheet else f"UUID {feature['uuid']}"
            raise SourceRoofsError(
                f"{where}: the UUID is selected {seen[feature['uuid']]} times; "
                "a building is in one place"
            )

    prepared: list[dict] = []
    for feature, snapped, tile in candidates:
        try:
            vertices, triangles = _weld(snapped)
            _check_solid(feature, triangles)
            if _signed_volume(feature, vertices, triangles) < 0:
                triangles = [(a, c, b) for a, b, c in triangles]
        except BuildingsError as exc:
            raise SourceRoofsError(str(exc)) from exc
        units = [tuple(round(value * UNITS_PER_M) for value in vertex) for vertex in vertices]
        roofs = [
            plan
            for a, b, c in triangles
            if (plan := roofs_step._roof_triangle(units[a], units[b], units[c])) is not None
        ]
        if roofs:
            r_es = [pt[0] for tri in roofs for pt in tri]
            r_ns = [pt[1] for tri in roofs for pt in tri]
            roof_bounds = (min(r_es), max(r_es), min(r_ns), max(r_ns))
        else:
            roof_bounds = None
        prepared.append(
            {
                "tile": tile,
                "uuid": feature["uuid"],
                "vertices": len(vertices),
                "triangles": len(triangles),
                "roof_triangles": roofs,
                "roof_bounds": roof_bounds,
            }
        )

    prepared.sort(key=lambda b: (tile_sort_key(b["tile"]), b["uuid"]))
    by_tile: dict[str, list[int]] = {}
    for idx, b in enumerate(prepared):
        by_tile.setdefault(b["tile"], []).append(idx)
    return by_tile, prepared


def _intersecting_photo_tiles(bounds: tuple[int, int, int, int]) -> list[str]:
    """Every 1 km tile `[e_km, e_km+1) × [n_km, n_km+1)` whose 0.1 m pixel centres can meet `bounds`."""
    min_e, max_e, min_n, max_n = bounds
    first_e = math.floor(min_e / TILE_UNITS)
    last_e = math.floor(max_e / TILE_UNITS)
    first_n = math.floor(min_n / TILE_UNITS)
    last_n = math.floor(max_n / TILE_UNITS)
    return [f"{e}-{n}" for e in range(first_e, last_e + 1) for n in range(first_n, last_n + 1)]


def _sample_photo_tile_task(
    task: tuple[str, str, str, str | None, list[tuple[int, list]]],
) -> tuple[str, str, list[tuple[int, np.ndarray, int]]]:
    kind, ptile, path_str, expected_sha, subset = task
    e_km, n_km = tile_sort_key(ptile)
    west_dm = e_km * TILE_M * 10
    north_dm = (n_km + 1) * TILE_M * 10
    path = Path(path_str)

    if kind == "raw":
        assert expected_sha is not None
        item = photo_step.PhotoTile(tile=ptile, path=path, sha256=expected_sha)
        try:
            raw = photo_step._verified_bytes(item)
            with (
                rasterio.Env(GDAL_CACHEMAX=photo_step.GDAL_CACHE_MB),
                MemoryFile(raw) as memory,
                memory.open() as ds,
            ):
                w_dm, n_dm = photo_step._check_tile(ds, item)
                data = ds.read()
        except photo_step.PhotoError as exc:
            raise SourceRoofsError(str(exc)) from exc
        except RasterioError as exc:
            raise SourceRoofsError(f"tile {ptile}: {path}: cannot read GeoTIFF: {exc}") from exc
        del raw
        image = np.ascontiguousarray(data.transpose(1, 2, 0))
        del data
        assert w_dm == west_dm and n_dm == north_dm
    else:
        assert expected_sha is not None
        try:
            raw_jpg = path.read_bytes()
        except OSError as exc:
            raise SourceRoofsError(f"tile {ptile}: {path}: cannot read source JPEG: {exc}") from exc
        actual_sha = hashlib.sha256(raw_jpg).hexdigest()
        if actual_sha != expected_sha:
            raise SourceRoofsError(
                f"tile {ptile}: {path}: SHA-256 {actual_sha} does not match sidecar {expected_sha}"
            )
        try:
            with Image.open(io.BytesIO(raw_jpg)) as img:
                rgb = np.asarray(img.convert("RGB"), dtype=np.uint8)
        except (OSError, ValueError) as exc:
            raise SourceRoofsError(f"tile {ptile}: {path}: cannot read source JPEG: {exc}") from exc
        del raw_jpg
        expected_side = TILE_M * 5  # 5000 pixels at 0.2 m
        if rgb.shape != (expected_side, expected_side, 3):
            raise SourceRoofsError(
                f"tile {ptile}: {path}: expected {expected_side}×{expected_side}×3 RGB, "
                f"found {rgb.shape}"
            )
        image = np.ascontiguousarray(np.repeat(np.repeat(rgb, 2, axis=0), 2, axis=1))
        del rgb

    deltas: list[tuple[int, np.ndarray, int]] = []
    pix_buf = np.zeros(1, dtype=np.int64)
    for b_idx, roof_triangles in subset:
        b_counts = np.zeros((3, 256), dtype=np.int64)
        pix_buf[0] = 0
        roofs_step._count_pixels(
            {"roof_triangles": roof_triangles},
            west_dm,
            north_dm,
            image,
            b_counts,
            pix_buf,
            0,
        )
        p_count = int(pix_buf[0])
        if p_count > 0:
            deltas.append((b_idx, b_counts, p_count))
    del image
    return kind, ptile, deltas


def _verify_source_photo_sidecar(
    json_path: Path,
    ptile: str,
    *,
    expected_source: str,
    world_sha256: str,
    expected_entry_sha: str,
) -> str:
    """Verify `<source_root>/photo/<ptile>.json` against world and lock; return JPEG sha256."""
    required = {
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
    try:
        doc = json.loads(json_path.read_bytes().decode("utf-8"))
    except OSError as exc:
        raise SourceRoofsError(
            f"tile {ptile}: missing or unreadable source photo sidecar {json_path}: {exc}; "
            "build source_photo first"
        ) from exc
    except (UnicodeDecodeError, ValueError) as exc:
        raise SourceRoofsError(
            f"tile {ptile}: {json_path}: invalid JSON: {exc}; build source_photo first"
        ) from exc
    if not isinstance(doc, dict) or set(doc) != required:
        raise SourceRoofsError(f"tile {ptile}: {json_path}: unexpected sidecar keys")
    if (
        doc["tile"] != ptile
        or float(doc["cell_m"]) != 0.2
        or (doc["columns"], doc["rows"])
        != (
            5000,
            5000,
        )
    ):
        raise SourceRoofsError(f"tile {ptile}: {json_path}: unexpected tile or dimensions")
    if doc["source"] != expected_source:
        raise SourceRoofsError(
            f"tile {ptile}: {json_path}: source {doc['source']!r}, expected {expected_source!r}"
        )
    if doc["world_sha256"] != world_sha256:
        raise SourceRoofsError(
            f"tile {ptile}: {json_path}: built for world {doc['world_sha256']}, "
            f"expected {world_sha256}"
        )
    if doc["entry_sha256"] != expected_entry_sha:
        raise SourceRoofsError(
            f"tile {ptile}: {json_path}: built for lock entry {doc['entry_sha256']}, "
            f"expected {expected_entry_sha}"
        )
    sha = doc["sha256"]
    if not (isinstance(sha, str) and SHA256_HEX.fullmatch(sha)) or not (
        isinstance(doc["pixels_sha256"], str) and SHA256_HEX.fullmatch(doc["pixels_sha256"])
    ):
        raise SourceRoofsError(f"tile {ptile}: {json_path}: malformed sha256")
    return sha


def _cleanup_parts(folder: Path) -> None:
    for path in folder.glob("*.part"):
        if path.is_file():
            path.unlink(missing_ok=True)


def _json_bytes(data: dict) -> bytes:
    return (json.dumps(data, indent=2, sort_keys=True, ensure_ascii=False) + "\n").encode("utf-8")


def _replace(path: Path, data: bytes) -> None:
    part = path.with_name(f"{path.name}.{os.getpid()}.part")
    part.write_bytes(data)
    os.replace(part, path)
