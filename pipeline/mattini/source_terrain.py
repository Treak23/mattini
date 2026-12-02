"""Per-tile 0.5 m source terrain grids for the M5 municipality pipeline.

Builds per-1 km-tile `0.5 m` little-endian float32 height grids (`2001 x 2001` vertices covering
`[E, E + 1000] x [N, N + 1000]` inclusive of boundaries, rows north to south, columns west to
east) under `<source_root>/terrain/<tile>.f32` alongside deterministic JSON sidecars
`<source_root>/terrain/<tile>.json`.

Cell alignment matches `mattini.terrain.resample` at `0.5 m` spacing exactly:
- Each vertex `(E + 0.5*c, N + 1000 - 0.5*r)` averages the available 0.5 m `swissalti3d` pixels
  in the 2 x 2 window centred on that vertex (taking shared border strips and corners from
  neighboring Swiss tiles present in the lock, or clipping/edge-clamping when a neighbor is
  absent or unprovided), sums in 64-bit, subtracts `world.height_offset` in 64-bit, and rounds
  once to float32.
- Tiles recorded in `swissalti3d`'s `absent` list (Italy) are built by exact bilinear
  interpolation over `swissaltiregio` 10 m XYZ zip samples (`surroundings.regio_tile_samples`),
  also computed with integer weights in 64-bit and rounded once to float32.

Supports multiprocess tile generation (`workers=...`) and deterministic skip-if-up-to-date
verification via sidecar SHA-256 (`tile`, `spacing_m`, `columns`, `rows`, `source`, `sha256`,
`world_sha256`, `entry_sha256`).
"""

from __future__ import annotations

import hashlib
import json
import os
import re
from collections.abc import Callable, Iterable
from concurrent.futures import ProcessPoolExecutor
from dataclasses import dataclass
from pathlib import Path

import numpy as np
from rasterio.errors import RasterioError
from rasterio.io import MemoryFile

from mattini.download import (
    DATASET as ALTI_DATASET,
)
from mattini.download import (
    PROVENANCE,
    REGIO_TILE_M,
    TILE_M,
    DownloadError,
    area_tiles,
    dataset_of,
    edition_of,
)
from mattini.download import (
    REGIO as REGIO_DATASET,
)
from mattini.lock import entry_sha256
from mattini.surroundings import (
    SurroundingsError,
    regio_config,
    regio_tile_bytes,
    regio_tile_samples,
)
from mattini.terrain import OWNER_AXES
from mattini.world import World, WorldConfigError, parse_world, read_config_bytes

SPACING_M = 0.5
TILE_PIXELS = round(TILE_M / SPACING_M)  # 2000 source pixels per 1 km tile side
VERTEX_GRID_SIZE = TILE_PIXELS + 1  # 2001 vertices inclusive of both borders
TILE_EPSG = 2056
DEFAULT_WORKERS = 8
EXPECTED_F32_BYTES = VERTEX_GRID_SIZE * VERTEX_GRID_SIZE * 4

SOURCE_ALTI = ALTI_DATASET
SOURCE_REGIO = REGIO_DATASET
TILE_ID = re.compile(r"([0-9]+)-([0-9]+)")
SHA256_HEX = re.compile(r"[0-9a-f]{64}")
SAFE_NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]*")

SIDECAR_KEYS = frozenset(
    {
        "columns",
        "entry_sha256",
        "rows",
        "sha256",
        "source",
        "spacing_m",
        "tile",
        "world_sha256",
    }
)

Progress = Callable[[str], None]


class SourceTerrainError(ValueError):
    """Per-tile source terrain cannot be built or verified; the message says why."""


@dataclass(frozen=True)
class _TileBorders:
    """The 1-pixel outer strips (2000 float32 values each) of one 2000 x 2000 Swiss tile."""

    top: np.ndarray
    bottom: np.ndarray
    left: np.ndarray
    right: np.ndarray


def build_source_terrain(
    world: World,
    datasets: dict,
    lock: dict,
    raw_root: Path | str,
    source_root: Path | str,
    *,
    tiles: Iterable[str] | None = None,
    area: str | None = None,
    workers: int | None = None,
    progress: Progress | None = None,
) -> dict:
    """Build per-tile 0.5 m `.f32` grids and `.json` sidecars under `<source_root>/terrain/`.

    Returns `{"built": [...], "skipped": [...], "tiles": [sidecar, ...]}` in tile order.
    """
    say = progress or (lambda message: None)
    resolved_workers = _resolve_workers(workers)
    world_sha256 = _validate_world(world)
    alti_cfg, _alti_entry, alti_tiles, alti_absent, alti_entry_sha = _validate_alti_lock(
        datasets, lock
    )
    tile_list = _resolve_tiles(world, alti_tiles, alti_absent, tiles, area)
    if not tile_list:
        return {"built": [], "skipped": [], "tiles": []}

    needs_regio = any(tile in alti_absent for tile in tile_list)
    regio_cfg: dict | None = None
    regio_tiles: dict[str, dict] = {}
    regio_entry_sha = ""
    if needs_regio:
        regio_cfg, _regio_entry, regio_tiles, regio_entry_sha = _validate_regio_lock(datasets, lock)

    terrain_dir = Path(source_root) / "terrain"
    sidecars_by_tile: dict[str, dict] = {}
    to_build: list[str] = []
    skipped: list[str] = []

    for tile in tile_list:
        is_absent = tile in alti_absent
        expected_source = SOURCE_REGIO if is_absent else SOURCE_ALTI
        expected_entry_sha = regio_entry_sha if is_absent else alti_entry_sha
        existing = _up_to_date_sidecar(
            terrain_dir, tile, expected_source, world_sha256, expected_entry_sha
        )
        if existing is not None:
            sidecars_by_tile[tile] = existing
            skipped.append(tile)
        else:
            to_build.append(tile)

    if to_build:
        terrain_dir.mkdir(parents=True, exist_ok=True)
        raw_root_path = Path(raw_root)

        swiss_to_build = [tile for tile in to_build if tile in alti_tiles]
        if swiss_to_build:
            built_swiss = _build_swiss_tiles(
                swiss_to_build=swiss_to_build,
                alti_cfg=alti_cfg,
                alti_tiles=alti_tiles,
                raw_root=raw_root_path,
                terrain_dir=terrain_dir,
                height_offset=world.height_offset,
                world_sha256=world_sha256,
                entry_sha=alti_entry_sha,
                workers=resolved_workers,
                say=say,
            )
            sidecars_by_tile.update(built_swiss)

        absent_to_build = [tile for tile in to_build if tile in alti_absent]
        if absent_to_build:
            assert regio_cfg is not None
            built_absent = _build_absent_tiles(
                absent_to_build=absent_to_build,
                regio_cfg=regio_cfg,
                regio_tiles=regio_tiles,
                raw_root=raw_root_path,
                terrain_dir=terrain_dir,
                height_offset=world.height_offset,
                world_sha256=world_sha256,
                entry_sha=regio_entry_sha,
                workers=resolved_workers,
                say=say,
            )
            sidecars_by_tile.update(built_absent)

        _cleanup_parts(terrain_dir)

    return {
        "built": to_build,
        "skipped": skipped,
        "tiles": [sidecars_by_tile[tile] for tile in tile_list],
    }


def _resolve_workers(workers: int | None) -> int:
    """Validate and resolve the worker count for multiprocess execution."""
    if workers is None:
        return min(DEFAULT_WORKERS, max(1, os.cpu_count() or 1))
    if type(workers) is not int or workers < 1:
        raise SourceTerrainError(f"workers must be a positive integer, found {workers!r}")
    return workers


def _parse_tile_id(tile: object) -> tuple[int, int]:
    """Parse a `<e_km>-<n_km>` tile id into integer kilometre coordinates."""
    match = TILE_ID.fullmatch(tile) if isinstance(tile, str) else None
    if match is None:
        raise SourceTerrainError(f"invalid tile id {tile!r}: expected '<e km>-<n km>'")
    return int(match.group(1)), int(match.group(2))


def _validate_world(world: World) -> str:
    """Verify owner axes and world config integrity; return `world_sha256`."""
    if world.mapping != OWNER_AXES:
        raise SourceTerrainError(
            f"{world.path}: source terrain supports only the axes x = +e, y = +h, z = -n"
        )
    try:
        raw = read_config_bytes(world.path)
        parsed = parse_world(raw, world.path)
    except WorldConfigError as exc:
        raise SourceTerrainError(str(exc)) from exc
    if parsed != world:
        raise SourceTerrainError(f"{world.path}: the world config changed while building terrain")
    return hashlib.sha256(raw).hexdigest()


def _validate_tile_map(raw_tiles: object, dataset: str) -> dict[str, dict]:
    """Validate a lock entry's `tiles` mapping."""
    if not isinstance(raw_tiles, dict):
        raise SourceTerrainError(f"the lock's {dataset!r} entry has no valid 'tiles' mapping")
    validated: dict[str, dict] = {}
    for tile, meta in raw_tiles.items():
        _parse_tile_id(tile)
        if not isinstance(meta, dict):
            raise SourceTerrainError(f"lock {dataset} tile {tile}: expected an object")
        name, sha = meta.get("file"), meta.get("sha256")
        if not (isinstance(name, str) and SAFE_NAME.fullmatch(name)):
            raise SourceTerrainError(f"lock {dataset} tile {tile}: invalid file name {name!r}")
        if not (isinstance(sha, str) and SHA256_HEX.fullmatch(sha)):
            raise SourceTerrainError(f"lock {dataset} tile {tile}: invalid sha256 {sha!r}")
        validated[tile] = meta
    return validated


def _validate_alti_lock(
    datasets: dict, lock: object
) -> tuple[dict, dict, dict[str, dict], set[str], str]:
    """Validate `swissalti3d` config and lock entry."""
    try:
        cfg = dataset_of(datasets, SOURCE_ALTI)
        edition = edition_of(datasets, SOURCE_ALTI)
    except DownloadError as exc:
        raise SourceTerrainError(str(exc)) from exc
    if cfg.get("resolution_m") != SPACING_M:
        raise SourceTerrainError(
            f"source terrain requires {SPACING_M} m {SOURCE_ALTI}, datasets config pins "
            f"{cfg.get('resolution_m')!r}"
        )
    locked = lock.get("datasets") if isinstance(lock, dict) else None
    entry = locked.get(SOURCE_ALTI) if isinstance(locked, dict) else None
    if not isinstance(entry, dict):
        raise SourceTerrainError(f"the lock has no {SOURCE_ALTI!r} entry")
    for key, expected in (
        ("collection", cfg.get("collection")),
        ("edition", edition),
        ("resolution_m", cfg.get("resolution_m")),
    ):
        if entry.get(key) != expected:
            raise SourceTerrainError(
                f"the lock {SOURCE_ALTI} {key} is {entry.get(key)!r}, config pins {expected!r}"
            )
    tiles = _validate_tile_map(entry.get("tiles"), SOURCE_ALTI)
    absent_set: set[str] = set()
    if "absent" in entry:
        absent_raw = entry["absent"]
        if not isinstance(absent_raw, list) or not all(isinstance(t, str) for t in absent_raw):
            raise SourceTerrainError(f"the lock's {SOURCE_ALTI!r} absent field must be a list")
        for tile in absent_raw:
            _parse_tile_id(tile)
            if tile in absent_set:
                raise SourceTerrainError(
                    f"the lock's {SOURCE_ALTI!r} absent list duplicates {tile!r}"
                )
            if tile in tiles:
                raise SourceTerrainError(
                    f"the lock's {SOURCE_ALTI!r} entry lists {tile!r} as both present and absent"
                )
            absent_set.add(tile)
    return cfg, entry, tiles, absent_set, entry_sha256(entry)


def _validate_regio_lock(datasets: dict, lock: object) -> tuple[dict, dict, dict[str, dict], str]:
    """Validate `swissaltiregio` config and lock entry."""
    try:
        cfg = regio_config(datasets, SourceTerrainError)
    except SurroundingsError as exc:
        raise SourceTerrainError(str(exc)) from exc
    locked = lock.get("datasets") if isinstance(lock, dict) else None
    entry = locked.get(SOURCE_REGIO) if isinstance(locked, dict) else None
    if not isinstance(entry, dict):
        raise SourceTerrainError(f"the lock has no {SOURCE_REGIO!r} entry for absent tiles")
    for key in ("collection", "edition", "resolution_m"):
        if entry.get(key) != cfg[key]:
            raise SourceTerrainError(
                f"the lock {SOURCE_REGIO} {key} is {entry.get(key)!r}, config pins {cfg[key]!r}"
            )
    tiles = _validate_tile_map(entry.get("tiles"), SOURCE_REGIO)
    return cfg, entry, tiles, entry_sha256(entry)


def _resolve_tiles(
    world: World,
    alti_tiles: dict[str, dict],
    alti_absent: set[str],
    tiles: Iterable[str] | None,
    area: str | None,
) -> list[str]:
    """Determine and validate the ordered list of target tiles."""
    if tiles is None:
        if area is not None:
            try:
                tile_list = area_tiles(world, area)
            except (DownloadError, WorldConfigError) as exc:
                raise SourceTerrainError(str(exc)) from exc
        else:
            tile_list = sorted([*alti_tiles, *alti_absent])
    else:
        tile_list = list(tiles)

    seen: set[str] = set()
    for tile in tile_list:
        _parse_tile_id(tile)
        if tile in seen:
            raise SourceTerrainError(f"duplicate tile {tile!r} in requested tiles")
        seen.add(tile)
        if tile not in alti_tiles and tile not in alti_absent:
            raise SourceTerrainError(
                f"tile {tile}: not present or absent in the lock's {SOURCE_ALTI!r} entry"
            )
    return tile_list


def _validate_provenance(
    raw_dir: Path,
    dataset: str,
    cfg: dict,
    locked_tiles: dict[str, dict],
    needed_tiles: Iterable[str],
) -> dict[str, dict]:
    """Verify `provenance.json` matches config and lock for all `needed_tiles`."""
    path = raw_dir / PROVENANCE
    try:
        provenance = json.loads(path.read_bytes().decode("utf-8"))
    except FileNotFoundError as exc:
        raise SourceTerrainError(f"{path}: no download has completed here") from exc
    except OSError as exc:
        raise SourceTerrainError(f"{path}: cannot read provenance.json: {exc}") from exc
    except (UnicodeDecodeError, ValueError) as exc:
        raise SourceTerrainError(f"{path}: not valid JSON: {exc}") from exc
    if not isinstance(provenance, dict):
        raise SourceTerrainError(f"{path}: provenance.json must be a JSON object")
    for key in ("dataset", "collection", "edition", "resolution_m"):
        wanted = dataset if key == "dataset" else cfg[key]
        if provenance.get(key) != wanted:
            raise SourceTerrainError(
                f"{path}: lists {key} {provenance.get(key)!r}, config pins {wanted!r}"
            )
    entries = provenance.get("tiles")
    if not isinstance(entries, list) or not all(isinstance(e, dict) for e in entries):
        raise SourceTerrainError(f"{path}: 'tiles' must be a list of objects")
    by_tile: dict[str, dict] = {}
    for entry in entries:
        tid = entry.get("tile")
        if isinstance(tid, str):
            by_tile[tid] = entry
    for tile in needed_tiles:
        entry = by_tile.get(tile)
        if entry is None:
            raise SourceTerrainError(f"{path}: missing required tile {tile!r}")
        name, sha = entry.get("file"), entry.get("sha256")
        if not (isinstance(name, str) and SAFE_NAME.fullmatch(name)):
            raise SourceTerrainError(f"{path}: tile {tile}: invalid file name {name!r}")
        pinned = locked_tiles[tile]
        if name != pinned["file"] or sha != pinned["sha256"]:
            raise SourceTerrainError(
                f"{path}: tile {tile}: lists {name!r} ({sha!r}), lock pins "
                f"{pinned['file']!r} ({pinned['sha256']!r})"
            )
    return by_tile


def _up_to_date_sidecar(
    terrain_dir: Path,
    tile: str,
    expected_source: str,
    world_sha256: str,
    expected_entry_sha256: str,
) -> dict | None:
    """Return validated sidecar dict if `<tile>.json` and `<tile>.f32` match, else None."""
    json_path = terrain_dir / f"{tile}.json"
    f32_path = terrain_dir / f"{tile}.f32"
    if not json_path.is_file() or not f32_path.is_file():
        return None
    try:
        sidecar = json.loads(json_path.read_bytes().decode("utf-8"))
    except (OSError, UnicodeDecodeError, ValueError):
        return None
    if not isinstance(sidecar, dict) or set(sidecar) != SIDECAR_KEYS:
        return None
    if sidecar["tile"] != tile or sidecar["source"] != expected_source:
        return None
    if type(sidecar["spacing_m"]) not in (int, float) or float(sidecar["spacing_m"]) != SPACING_M:
        return None
    if (
        type(sidecar["columns"]) is not int
        or sidecar["columns"] != VERTEX_GRID_SIZE
        or type(sidecar["rows"]) is not int
        or sidecar["rows"] != VERTEX_GRID_SIZE
    ):
        return None
    if sidecar["world_sha256"] != world_sha256 or sidecar["entry_sha256"] != expected_entry_sha256:
        return None
    sha = sidecar["sha256"]
    if not (isinstance(sha, str) and SHA256_HEX.fullmatch(sha)):
        return None
    try:
        if f32_path.stat().st_size != EXPECTED_F32_BYTES:
            return None
        if _sha256_of(f32_path) != sha:
            return None
    except OSError:
        return None
    return sidecar


def _build_swiss_tiles(
    *,
    swiss_to_build: list[str],
    alti_cfg: dict,
    alti_tiles: dict[str, dict],
    raw_root: Path,
    terrain_dir: Path,
    height_offset: float,
    world_sha256: str,
    entry_sha: str,
    workers: int,
    say: Progress,
) -> dict[str, dict]:
    """Build all requested Swiss tiles from `swissalti3d` GeoTIFFs and neighbor borders."""
    raw_dir = raw_root / SOURCE_ALTI / alti_cfg["edition"]
    needed_swiss: set[str] = set(swiss_to_build)
    for tile in swiss_to_build:
        e_km, n_km = _parse_tile_id(tile)
        for de in (-1, 0, 1):
            for dn in (-1, 0, 1):
                nb = f"{e_km + de}-{n_km + dn}"
                if nb in alti_tiles:
                    needed_swiss.add(nb)

    sorted_needed = sorted(needed_swiss)
    _validate_provenance(raw_dir, SOURCE_ALTI, alti_cfg, alti_tiles, sorted_needed)

    border_tasks = [
        (tile, raw_dir / alti_tiles[tile]["file"], alti_tiles[tile]["sha256"])
        for tile in sorted_needed
    ]
    say(f"reading borders for {len(border_tasks)} swissalti3d tiles")
    borders_by_tile: dict[str, _TileBorders] = {}
    if workers > 1 and len(border_tasks) > 1:
        with ProcessPoolExecutor(max_workers=min(workers, len(border_tasks))) as pool:
            for tile, borders in pool.map(_read_swiss_borders_task, border_tasks):
                borders_by_tile[tile] = borders
    else:
        for task in border_tasks:
            tile, borders = _read_swiss_borders_task(task)
            borders_by_tile[tile] = borders

    build_tasks = []
    for tile in swiss_to_build:
        e_km, n_km = _parse_tile_id(tile)
        nb_borders: dict[tuple[int, int], _TileBorders] = {}
        for de in (-1, 0, 1):
            for dn in (-1, 0, 1):
                if de == 0 and dn == 0:
                    continue
                nb = f"{e_km + de}-{n_km + dn}"
                if nb in borders_by_tile:
                    nb_borders[(de, dn)] = borders_by_tile[nb]
        build_tasks.append(
            (
                tile,
                raw_dir / alti_tiles[tile]["file"],
                alti_tiles[tile]["sha256"],
                nb_borders,
                height_offset,
                world_sha256,
                entry_sha,
                terrain_dir,
            )
        )

    say(f"building {len(build_tasks)} swissalti3d source terrain tiles")
    results: dict[str, dict] = {}
    if workers > 1 and len(build_tasks) > 1:
        with ProcessPoolExecutor(max_workers=min(workers, len(build_tasks))) as pool:
            for sidecar in pool.map(_build_swiss_tile_task, build_tasks):
                results[sidecar["tile"]] = sidecar
    else:
        for task in build_tasks:
            sidecar = _build_swiss_tile_task(task)
            results[sidecar["tile"]] = sidecar
    return results


def _read_swiss_geotiff(tile: str, path: Path, expected_sha256: str) -> np.ndarray:
    """Read, SHA-256-verify, and validate one 2000 x 2000 0.5 m LV95 GeoTIFF."""
    e_km, n_km = _parse_tile_id(tile)
    west, north = e_km * TILE_M, (n_km + 1) * TILE_M
    try:
        raw = path.read_bytes()
    except OSError as exc:
        raise SourceTerrainError(f"tile {tile}: cannot read {path}: {exc}") from exc
    actual = hashlib.sha256(raw).hexdigest()
    if actual != expected_sha256:
        raise SourceTerrainError(
            f"tile {tile}: {path} has SHA-256 {actual}, expected {expected_sha256}"
        )
    try:
        with MemoryFile(raw) as memory, memory.open() as ds:
            epsg = ds.crs.to_epsg() if ds.crs is not None else None
            if epsg != TILE_EPSG:
                raise SourceTerrainError(
                    f"tile {tile}: {path}: CRS is {ds.crs}, expected EPSG:{TILE_EPSG}"
                )
            if (ds.width, ds.height, ds.count) != (TILE_PIXELS, TILE_PIXELS, 1):
                raise SourceTerrainError(
                    f"tile {tile}: {path}: shape is {ds.width} × {ds.height} × {ds.count}, "
                    f"expected {TILE_PIXELS} × {TILE_PIXELS} × 1"
                )
            if ds.dtypes[0] != "float32":
                raise SourceTerrainError(
                    f"tile {tile}: {path}: dtype is {ds.dtypes[0]}, expected float32"
                )
            t = ds.transform
            if (t.a, t.b, t.c, t.d, t.e, t.f) != (SPACING_M, 0.0, west, 0.0, -SPACING_M, north):
                raise SourceTerrainError(
                    f"tile {tile}: {path}: transform {(t.a, t.b, t.c, t.d, t.e, t.f)} does not "
                    f"match ({west}, {north}) at {SPACING_M} m"
                )
            nodata = ds.nodata
            data = ds.read(1)
    except RasterioError as exc:
        raise SourceTerrainError(f"tile {tile}: {path}: cannot read GeoTIFF: {exc}") from exc

    bad = ~np.isfinite(data)
    if nodata is not None:
        bad |= data == np.float32(nodata)
    if bad.any():
        i, j = (int(v) for v in np.argwhere(bad)[0])
        raise SourceTerrainError(
            f"tile {tile}: {path}: pixel ({i}, {j}) is invalid ({data[i, j]!r}, nodata {nodata!r})"
        )
    return data


def _read_swiss_borders_task(task: tuple[str, Path, str]) -> tuple[str, _TileBorders]:
    tile, path, expected_sha256 = task
    data = _read_swiss_geotiff(tile, path, expected_sha256)
    return tile, _TileBorders(
        top=data[0, :].copy(),
        bottom=data[-1, :].copy(),
        left=data[:, 0].copy(),
        right=data[:, -1].copy(),
    )


def _build_swiss_tile_task(
    task: tuple[str, Path, str, dict[tuple[int, int], _TileBorders], float, str, str, Path],
) -> dict:
    (
        tile,
        path,
        expected_sha256,
        nb_borders,
        height_offset,
        world_sha256,
        entry_sha,
        terrain_dir,
    ) = task
    center = _read_swiss_geotiff(tile, path, expected_sha256)
    heights = _resample_swiss_tile(center, nb_borders, height_offset)
    return _write_tile_files(
        terrain_dir=terrain_dir,
        tile=tile,
        heights=heights,
        source=SOURCE_ALTI,
        world_sha256=world_sha256,
        entry_sha=entry_sha,
    )


def _resample_swiss_tile(
    center: np.ndarray,
    nb_borders: dict[tuple[int, int], _TileBorders],
    height_offset: float,
) -> np.ndarray:
    """Compute exact 2001 x 2001 0.5 m vertex heights from a 2000 x 2000 tile and neighbor strips.

    Vertices on shared borders average all available pixels across the border (matching
    `terrain.resample` byte-for-byte); edges without a neighbor clip the 2 x 2 window to the
    available pixels (identical in IEEE-754 float64/float32 to edge-clamping).
    """
    grid = np.zeros((TILE_PIXELS + 2, TILE_PIXELS + 2), dtype=np.float32)
    present = np.zeros((TILE_PIXELS + 2, TILE_PIXELS + 2), dtype=bool)
    grid[1 : TILE_PIXELS + 1, 1 : TILE_PIXELS + 1] = center
    present[1 : TILE_PIXELS + 1, 1 : TILE_PIXELS + 1] = True

    if (0, 1) in nb_borders:
        grid[0, 1 : TILE_PIXELS + 1] = nb_borders[(0, 1)].bottom
        present[0, 1 : TILE_PIXELS + 1] = True
    if (0, -1) in nb_borders:
        grid[TILE_PIXELS + 1, 1 : TILE_PIXELS + 1] = nb_borders[(0, -1)].top
        present[TILE_PIXELS + 1, 1 : TILE_PIXELS + 1] = True
    if (-1, 0) in nb_borders:
        grid[1 : TILE_PIXELS + 1, 0] = nb_borders[(-1, 0)].right
        present[1 : TILE_PIXELS + 1, 0] = True
    if (1, 0) in nb_borders:
        grid[1 : TILE_PIXELS + 1, TILE_PIXELS + 1] = nb_borders[(1, 0)].left
        present[1 : TILE_PIXELS + 1, TILE_PIXELS + 1] = True

    if (-1, 1) in nb_borders:
        grid[0, 0] = nb_borders[(-1, 1)].bottom[-1]
        present[0, 0] = True
    if (1, 1) in nb_borders:
        grid[0, TILE_PIXELS + 1] = nb_borders[(1, 1)].bottom[0]
        present[0, TILE_PIXELS + 1] = True
    if (-1, -1) in nb_borders:
        grid[TILE_PIXELS + 1, 0] = nb_borders[(-1, -1)].top[-1]
        present[TILE_PIXELS + 1, 0] = True
    if (1, -1) in nb_borders:
        grid[TILE_PIXELS + 1, TILE_PIXELS + 1] = nb_borders[(1, -1)].top[0]
        present[TILE_PIXELS + 1, TILE_PIXELS + 1] = True

    total = np.zeros((VERTEX_GRID_SIZE, VERTEX_GRID_SIZE), dtype=np.float64)
    count = np.zeros((VERTEX_GRID_SIZE, VERTEX_GRID_SIZE), dtype=np.float64)
    for di in range(2):
        for dj in range(2):
            total += grid[di : di + VERTEX_GRID_SIZE, dj : dj + VERTEX_GRID_SIZE]
            count += present[di : di + VERTEX_GRID_SIZE, dj : dj + VERTEX_GRID_SIZE]
    return (total / count - float(height_offset)).astype("<f4")


def _build_absent_tiles(
    *,
    absent_to_build: list[str],
    regio_cfg: dict,
    regio_tiles: dict[str, dict],
    raw_root: Path,
    terrain_dir: Path,
    height_offset: float,
    world_sha256: str,
    entry_sha: str,
    workers: int,
    say: Progress,
) -> dict[str, dict]:
    """Build absent (Italian) tiles via exact bilinear interpolation from `swissaltiregio`."""
    res = int(regio_cfg["resolution_m"])
    raw_dir = raw_root / SOURCE_REGIO / regio_cfg["edition"]

    regio_boxes = {
        rtile: (
            re_km * TILE_M,
            re_km * TILE_M + REGIO_TILE_M,
            rn_km * TILE_M,
            rn_km * TILE_M + REGIO_TILE_M,
        )
        for rtile in regio_tiles
        for re_km, rn_km in (_parse_tile_id(rtile),)
    }

    overlaps: dict[str, list[str]] = {}
    needed_regio_set: set[str] = set()
    half_res = res / 2.0
    for tile in absent_to_build:
        e_km, n_km = _parse_tile_id(tile)
        e0, n0 = e_km * TILE_M, n_km * TILE_M
        e1, n1 = e0 + TILE_M, n0 + TILE_M
        matched = [
            rtile
            for rtile, (rx0, rx1, ry0, ry1) in regio_boxes.items()
            if rx0 <= e1 + half_res
            and rx1 >= e0 - half_res
            and ry0 <= n1 + half_res
            and ry1 >= n0 - half_res
        ]
        if not matched:
            raise SourceTerrainError(
                f"tile {tile}: no {SOURCE_REGIO} tile in lock overlaps "
                f"[{e0 - half_res}, {e1 + half_res}] x [{n0 - half_res}, {n1 + half_res}]"
            )
        overlaps[tile] = sorted(matched)
        needed_regio_set.update(matched)

    needed_regio = sorted(needed_regio_set)
    _validate_provenance(raw_dir, SOURCE_REGIO, regio_cfg, regio_tiles, needed_regio)

    regio_tasks = [
        (rtile, raw_dir / regio_tiles[rtile]["file"], regio_tiles[rtile]["sha256"], res)
        for rtile in needed_regio
    ]
    say(f"reading {len(regio_tasks)} swissaltiregio tiles for {len(absent_to_build)} absent tiles")
    regio_grids: dict[str, tuple[np.ndarray, np.ndarray]] = {}
    if workers > 1 and len(regio_tasks) > 1:
        with ProcessPoolExecutor(max_workers=min(workers, len(regio_tasks))) as pool:
            for rtile, cents_grid, valid_grid in pool.map(_read_regio_grid_task, regio_tasks):
                regio_grids[rtile] = (cents_grid, valid_grid)
    else:
        for task in regio_tasks:
            rtile, cents_grid, valid_grid = _read_regio_grid_task(task)
            regio_grids[rtile] = (cents_grid, valid_grid)

    absent_tasks = []
    for tile in absent_to_build:
        e_km, n_km = _parse_tile_id(tile)
        sub_cents, sub_valid, kx_start, ky_start = _extract_regio_patch(
            e_km * TILE_M, n_km * TILE_M, res, overlaps[tile], regio_grids
        )
        absent_tasks.append(
            (
                tile,
                e_km * TILE_M,
                n_km * TILE_M,
                res,
                sub_cents,
                sub_valid,
                kx_start,
                ky_start,
                height_offset,
                world_sha256,
                entry_sha,
                terrain_dir,
            )
        )

    say(f"interpolating {len(absent_tasks)} absent source terrain tiles from swissaltiregio")
    results: dict[str, dict] = {}
    if workers > 1 and len(absent_tasks) > 1:
        with ProcessPoolExecutor(max_workers=min(workers, len(absent_tasks))) as pool:
            for sidecar in pool.map(_build_absent_tile_task, absent_tasks):
                results[sidecar["tile"]] = sidecar
    else:
        for task in absent_tasks:
            sidecar = _build_absent_tile_task(task)
            results[sidecar["tile"]] = sidecar
    return results


def _read_regio_grid_task(task: tuple[str, Path, str, int]) -> tuple[str, np.ndarray, np.ndarray]:
    """Read, SHA-256-verify, and rasterize one 10 km `swissaltiregio` XYZ zip into dense arrays."""
    rtile, path, expected_sha256, res = task
    try:
        data = regio_tile_bytes(path, rtile)
    except SurroundingsError as exc:
        raise SourceTerrainError(str(exc)) from exc
    actual = hashlib.sha256(data).hexdigest()
    if actual != expected_sha256:
        raise SourceTerrainError(
            f"tile {rtile}: {path} has SHA-256 {actual}, expected {expected_sha256}"
        )
    try:
        x, y, cents = regio_tile_samples(data, rtile, path, res)
    except SurroundingsError as exc:
        raise SourceTerrainError(str(exc)) from exc

    re_km, rn_km = _parse_tile_id(rtile)
    west, south = re_km * TILE_M, rn_km * TILE_M
    cells = REGIO_TILE_M // res
    ix = (2 * (x - west) - res) // (2 * res)
    iy = (2 * (y - south) - res) // (2 * res)
    cents_grid = np.zeros((cells, cells), dtype=np.int64)
    valid_grid = np.zeros((cells, cells), dtype=bool)
    cents_grid[iy, ix] = cents
    valid_grid[iy, ix] = True
    return rtile, cents_grid, valid_grid


def _extract_regio_patch(
    e_min: int,
    n_min: int,
    res: int,
    overlapping_rtiles: list[str],
    regio_grids: dict[str, tuple[np.ndarray, np.ndarray]],
) -> tuple[np.ndarray, np.ndarray, int, int]:
    """Extract the local `(ny, nx)` regio sample patch covering `[e_min, e_min+1000]`."""
    kx_start = (2 * e_min - res) // (2 * res)
    kx_end = (2 * (e_min + TILE_M) - res) // (2 * res) + 1
    ky_start = (2 * n_min - res) // (2 * res)
    ky_end = (2 * (n_min + TILE_M) - res) // (2 * res) + 1
    nx = kx_end - kx_start + 1
    ny = ky_end - ky_start + 1
    patch_cents = np.zeros((ny, nx), dtype=np.int64)
    patch_valid = np.zeros((ny, nx), dtype=bool)

    cells = REGIO_TILE_M // res
    for rtile in overlapping_rtiles:
        re_km, rn_km = _parse_tile_id(rtile)
        tile_kx0 = (2 * (re_km * TILE_M)) // (2 * res)
        tile_ky0 = (2 * (rn_km * TILE_M)) // (2 * res)
        tile_kx1 = tile_kx0 + cells - 1
        tile_ky1 = tile_ky0 + cells - 1

        ox0 = max(kx_start, tile_kx0)
        ox1 = min(kx_end, tile_kx1)
        oy0 = max(ky_start, tile_ky0)
        oy1 = min(ky_end, tile_ky1)
        if ox0 > ox1 or oy0 > oy1:
            continue

        grid_cents, grid_valid = regio_grids[rtile]
        src_y = slice(oy0 - tile_ky0, oy1 - tile_ky0 + 1)
        src_x = slice(ox0 - tile_kx0, ox1 - tile_kx0 + 1)
        dst_y = slice(oy0 - ky_start, oy1 - ky_start + 1)
        dst_x = slice(ox0 - kx_start, ox1 - kx_start + 1)
        mask = grid_valid[src_y, src_x]
        patch_cents[dst_y, dst_x][mask] = grid_cents[src_y, src_x][mask]
        patch_valid[dst_y, dst_x][mask] = True

    return patch_cents, patch_valid, kx_start, ky_start


def _build_absent_tile_task(
    task: tuple[str, int, int, int, np.ndarray, np.ndarray, int, int, float, str, str, Path],
) -> dict:
    (
        tile,
        e_min,
        n_min,
        res,
        patch_cents,
        patch_valid,
        kx_start,
        ky_start,
        height_offset,
        world_sha256,
        entry_sha,
        terrain_dir,
    ) = task
    heights = _bilinear_regio_tile(
        tile, e_min, n_min, res, patch_cents, patch_valid, kx_start, ky_start, height_offset
    )
    return _write_tile_files(
        terrain_dir=terrain_dir,
        tile=tile,
        heights=heights,
        source=SOURCE_REGIO,
        world_sha256=world_sha256,
        entry_sha=entry_sha,
    )


def _bilinear_regio_tile(
    tile: str,
    e_min: int,
    n_min: int,
    res: int,
    patch_cents: np.ndarray,
    patch_valid: np.ndarray,
    kx_start: int,
    ky_start: int,
    height_offset: float,
) -> np.ndarray:
    """Bilinearly interpolate a `2001 x 2001` 0.5 m grid from `swissaltiregio` samples."""
    c_idx = np.arange(VERTEX_GRID_SIZE, dtype=np.int64)
    e2 = 2 * e_min + c_idx
    kx0 = (e2 - res) // (2 * res) - kx_start
    dx = e2 - (res + 2 * res * (kx0 + kx_start))
    wx0 = 2 * res - dx
    wx1 = dx

    r_idx = np.arange(VERTEX_GRID_SIZE, dtype=np.int64)
    n2 = 2 * (n_min + TILE_M) - r_idx
    ky0 = (n2 - res) // (2 * res) - ky_start
    dy = n2 - (res + 2 * res * (ky0 + ky_start))
    wy0 = 2 * res - dy
    wy1 = dy

    v00 = patch_valid[ky0[:, None], kx0[None, :]]
    v10 = patch_valid[ky0[:, None], kx0[None, :] + 1]
    v01 = patch_valid[ky0[:, None] + 1, kx0[None, :]]
    v11 = patch_valid[ky0[:, None] + 1, kx0[None, :] + 1]

    w00 = np.where(v00, wy0[:, None] * wx0[None, :], 0)
    w10 = np.where(v10, wy0[:, None] * wx1[None, :], 0)
    w01 = np.where(v01, wy1[:, None] * wx0[None, :], 0)
    w11 = np.where(v11, wy1[:, None] * wx1[None, :], 0)

    w_sum = w00 + w10 + w01 + w11
    if (w_sum == 0).any():
        bad_r, bad_c = (int(v) for v in np.argwhere(w_sum == 0)[0])
        raise SourceTerrainError(
            f"tile {tile}: vertex (row {bad_r}, col {bad_c}) at LV95 "
            f"({e_min + 0.5 * bad_c}, {n_min + TILE_M - 0.5 * bad_r}) has no {SOURCE_REGIO} sample"
        )

    c00 = patch_cents[ky0[:, None], kx0[None, :]]
    c10 = patch_cents[ky0[:, None], kx0[None, :] + 1]
    c01 = patch_cents[ky0[:, None] + 1, kx0[None, :]]
    c11 = patch_cents[ky0[:, None] + 1, kx0[None, :] + 1]

    weighted_cents = w00 * c00 + w10 * c10 + w01 * c01 + w11 * c11
    return (weighted_cents / (100.0 * w_sum) - float(height_offset)).astype("<f4")


def _write_tile_files(
    *,
    terrain_dir: Path,
    tile: str,
    heights: np.ndarray,
    source: str,
    world_sha256: str,
    entry_sha: str,
) -> dict:
    """Atomically write `<tile>.f32` and `<tile>.json` under `terrain_dir`; return sidecar."""
    data = np.ascontiguousarray(heights, dtype="<f4").tobytes()
    sidecar = {
        "columns": int(heights.shape[1]),
        "entry_sha256": entry_sha,
        "rows": int(heights.shape[0]),
        "sha256": hashlib.sha256(data).hexdigest(),
        "source": source,
        "spacing_m": float(SPACING_M),
        "tile": tile,
        "world_sha256": world_sha256,
    }
    _replace(terrain_dir / f"{tile}.f32", data)
    _replace(terrain_dir / f"{tile}.json", _json_bytes(sidecar))
    return sidecar


def _cleanup_parts(terrain_dir: Path) -> None:
    for path in sorted(terrain_dir.glob("*.part")):
        if path.is_file():
            path.unlink()


def _sha256_of(path: Path) -> str:
    with open(path, "rb") as file:
        return hashlib.file_digest(file, "sha256").hexdigest()


def _json_bytes(data: dict) -> bytes:
    return (json.dumps(data, indent=2, sort_keys=True, ensure_ascii=False) + "\n").encode("utf-8")


def _replace(path: Path, data: bytes) -> None:
    part = path.with_name(f"{path.name}.{os.getpid()}.part")
    part.write_bytes(data)
    os.replace(part, path)
