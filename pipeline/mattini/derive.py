"""Derive runtime game assets from per-tile M5 source caches (`derive`).

Supports two derivation targets from `<source_root>` (default `data/source`, produced by
`source_terrain`, `source_buildings`, `source_photo`, `source_roofs`, `source_surfaces`,
`source_bridges`, and `source_shadows`):

1. **Legacy single-area target (`derive_area`)**:
   Assembles the source tiles of any named world area `<area>` (e.g. the 6 tiles of the legacy
   single-area box) into outputs under `<out_dir>` (`terrain/<area>.f32|.json`,
   `buildings/<tile>.bin|<area>.json`, `photo/<area>.jpg|.jpg.import|.json`, `roofs/<area>.json`,
   `surfaces/<area>.png|.png.import`, `surfaces/<area>-flow.png|-flow.png.import|.json`,
   `bridges/<tile>.bin|<area>.json`, `shadows/<area>.png|.png.import|.json`). Lossless derived
   artifacts (`terrain`, `buildings`, `roofs`, `surfaces`, `shadows`, `bridges`) match the legacy
   M1-M4/v1.0.0 steps byte-for-byte; `photo` decodes the per-tile source JPEGs and encodes
   `photo/<area>.jpg` deterministically with `photo.encode_jpeg`.

2. **Stage 2 mixed-resolution `municipality` target (`derive_municipality`)**:
   - **Valley floor high-res tier** (`boundaries.VALLEY_FLOOR_TILES`, 25 tiles):
     `0.5 m` terrain `.f32` (`2001 x 2001`), `0.2 m` photo `.jpg` (`5000 x 5000`), `0.2 m` surface
     classes `.png` (`5000 x 5000`), `2.0 m` flow `.png` (`500 x 500`), `0.5 m` capture shadows
     `.png` (`2000 x 2000`).
   - **Outer municipality tier** (remaining tiles in `boundaries.touching_tiles`, ~441 tiles):
     deterministic `2.0 m` terrain `.f32` (`501 x 501` via exact 4-stride subsampling keeping shared
     tile and tier boundary vertices bit-identical), `1.0 m` photo `.jpg` (`1000 x 1000` via exact
     5 x 5 round-half-to-even integer block means), `1.0 m` surface classes `.png` (`1000 x 1000`
     via center-texel sampling matching `surfaces.class_grid(..., 1.0)` byte-for-byte), `2.0 m` flow
     `.png` (`500 x 500`), and `2.0 m` shadows `.png` (`500 x 500` via exact 4 x 4 integer mean).
   - **Buildings & roofs**: non-empty per-tile `.bin` chunks and roof-colour JSON records across
     all present sheets, skipping empty/absent chunks cleanly.
   - **Bridges (`FB-004`, v1.0.0)**: non-empty per-tile closed `mesh-f32-u32-le` bridge deck
     `.bin` chunks derived from `swissTLM3D` 3D road and railway polylines.
   - **Surroundings (`60 x 50 km`, E 2595..2655, N 1070..1120)**:
     `50 m` `swissaltiregio` heights (`1201 x 1001`, cutting out vertices strictly inside the
     municipality+2 km tile union as quiet NaN `0x7FC00000`), `10 m` colour (`6000 x 5000` JPEG
     using `farcolour` with Copernicus Sentinel-2 Italian fill and `100 m` altitude-band fallback
     only on nodata/zero pixels), and `10 m` far capture shadows (`6000 x 5000` PNG using `alpine`
     shadow logic zeroed on `absent` cells).
   - Writes `<out_dir>/municipality_derived.json` recording all derived file SHA-256s, tile lists,
     grid index metadata, and tier assignments for Wave 3 `manifest.py` wiring.
"""

from __future__ import annotations

import argparse
import hashlib
import io
import json
import math
import multiprocessing
import os
import re
import sys
from collections.abc import Callable, Collection, Iterable, Mapping, Sequence
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

import numpy as np
from PIL import Image
from rasterio.errors import RasterioError
from rasterio.io import MemoryFile

from mattini import (
    alpine,
    boundaries,
    bridges,
    buildings,
    farcolour,
    infrastructure,
    photo,
    roofs,
    sentinel,
    shadows,
    source_bridges,
    source_buildings,
    source_infrastructure,
    source_shadows,
    source_surfaces,
    source_terrain,
    surfaces,
    surroundings,
)
from mattini.datasets import load_datasets
from mattini.download import (
    BOUNDARIES,
    BUILDINGS,
    FARPHOTO,
    PROVENANCE,
    REGIO,
    REGIO_ORIGIN_M,
    SENTINEL,
    SURFACE,
    TLM,
    _km_cells,
    _regio_corners_km,
    area_sheets,
    area_tiles,
    dataset_of,
    edition_of,
)
from mattini.download import DATASET as ALTI_DATASET
from mattini.download import PHOTO as PHOTO_DATASET
from mattini.lock import LOCK_PATH, LockError, entries_sha256, entry_sha256, load_lock
from mattini.manifest import DEFAULT_OUT
from mattini.terrain import OWNER_AXES, write_terrain
from mattini.world import DEFAULT_PATH as WORLD_DEFAULT_PATH
from mattini.world import REPO, World, load_world, parse_world, read_config_bytes

DEFAULT_SOURCE_ROOT = REPO / "data" / "source"
DEFAULT_RAW_ROOT = REPO / "data" / "raw"

TILE_M = 1000
VALLEY_TERRAIN_SPACING_M = 0.5
OUTER_TERRAIN_SPACING_M = 2.0
VALLEY_TERRAIN_SIDE = 2001
OUTER_TERRAIN_SIDE = 501
TERRAIN_STRIDE = 4

VALLEY_PHOTO_CELL_M = 0.2
OUTER_PHOTO_CELL_M = 1.0
VALLEY_PHOTO_SIDE = 5000
OUTER_PHOTO_SIDE = 1000
PHOTO_DOWNSAMPLE_K = 5

VALLEY_SURFACE_CELL_M = 0.2
OUTER_SURFACE_CELL_M = 1.0
VALLEY_SURFACE_SIDE = 5000
OUTER_SURFACE_SIDE = 1000
SURFACE_FLOW_CELL_M = 2.0
SURFACE_FLOW_SIDE = 500

VALLEY_SHADOW_CELL_M = 0.5
OUTER_SHADOW_CELL_M = 2.0
VALLEY_SHADOW_SIDE = 2000
OUTER_SHADOW_SIDE = 500
SHADOW_DOWNSAMPLE_K = 4

MUNICIPALITY_SURROUNDINGS_BOX = (2_595_000, 2_655_000, 1_070_000, 1_120_000)
SURROUNDINGS_SPACING_M = 50
SURROUNDINGS_COLOUR_CELL_M = 10
SURROUNDINGS_BAND_M = 100
SURROUNDINGS_SHADOWS_CELL_M = 10
SURROUNDINGS_DOWNLOAD_REGIO_CMD = "python -m mattini download regio"
SURROUNDINGS_DOWNLOAD_FARPHOTO_CMD = "python -m mattini download farphoto"

DERIVED_SUMMARY_FILE = "municipality_derived.json"
DERIVED_SCHEMA = 1
DEFAULT_WORKERS = 8

TILE_ID = re.compile(r"([0-9]+)-([0-9]+)")
SHA256_HEX = re.compile(r"[0-9a-f]{64}")

Progress = Callable[[str], None]
IntBox = tuple[int, int, int, int]


class DeriveError(ValueError):
    """Asset derivation from `<source_root>` / `<raw_root>` failed; the message says why."""


# --------------------------------------------------------------------------- shared helpers


def _parse_tile(tile: object) -> tuple[int, int]:
    match = TILE_ID.fullmatch(tile) if isinstance(tile, str) else None
    if match is None:
        raise DeriveError(f"invalid tile id {tile!r}: expected '<e km>-<n km>'")
    return int(match.group(1)), int(match.group(2))


def _tile_sort_key(tile: str) -> tuple[int, int]:
    return _parse_tile(tile)


def _tile_box(tile: str) -> tuple[float, float, float, float]:
    e_km, n_km = _parse_tile(tile)
    return (
        float(e_km * TILE_M),
        float((e_km + 1) * TILE_M),
        float(n_km * TILE_M),
        float((n_km + 1) * TILE_M),
    )


def _box_dict(box: tuple[float, float, float, float] | IntBox) -> dict[str, float]:
    return {
        "e_max": float(box[1]),
        "e_min": float(box[0]),
        "n_max": float(box[3]),
        "n_min": float(box[2]),
    }


def _union_tile_box(tiles: Sequence[str]) -> tuple[float, float, float, float]:
    if not tiles:
        raise DeriveError("at least one tile is required")
    coords = [_parse_tile(t) for t in tiles]
    return (
        float(min(e for e, _ in coords) * TILE_M),
        float((max(e for e, _ in coords) + 1) * TILE_M),
        float(min(n for _, n in coords) * TILE_M),
        float((max(n for _, n in coords) + 1) * TILE_M),
    )


def _grid_index_meta(tiles: Sequence[str]) -> dict[str, int]:
    coords = [_parse_tile(t) for t in tiles]
    e_min_km = min(e for e, _ in coords)
    e_max_km = max(e for e, _ in coords)
    n_min_km = min(n for _, n in coords)
    n_max_km = max(n for _, n in coords)
    return {
        "e_km_max": e_max_km,
        "e_km_min": e_min_km,
        "grid_columns": e_max_km - e_min_km + 1,
        "grid_rows": n_max_km - n_min_km + 1,
        "n_km_max": n_max_km,
        "n_km_min": n_min_km,
    }


def _resolve_workers(workers: int | None) -> int:
    if workers is None:
        return min(DEFAULT_WORKERS, max(1, os.cpu_count() or 1))
    if type(workers) is not int or workers < 1:
        raise DeriveError(f"workers must be a positive integer, found {workers!r}")
    return workers


def _validate_world(world: World, *, area: str | None = None) -> str:
    if world.mapping != OWNER_AXES:
        raise DeriveError(f"{world.path}: derivation supports only the axes x = +e, y = +h, z = -n")
    raw = read_config_bytes(world.path)
    if parse_world(raw, world.path) != world:
        raise DeriveError(f"{world.path}: the world config changed while deriving")
    if area is not None and area not in world.areas:
        raise DeriveError(f"{world.path}: no area named {area!r}")
    return hashlib.sha256(raw).hexdigest()


def _json_bytes(data: dict) -> bytes:
    return (json.dumps(data, indent=2, sort_keys=True, ensure_ascii=False) + "\n").encode("utf-8")


def _replace(path: Path, data: bytes) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    part = path.with_name(f"{path.name}.{os.getpid()}.part")
    part.write_bytes(data)
    os.replace(part, path)


def _cleanup_parts(folder: Path) -> None:
    if not folder.is_dir():
        return
    for path in sorted(folder.glob("*.part")):
        if path.is_file():
            path.unlink()


def _read_json(path: Path, label: str) -> dict:
    try:
        data = json.loads(path.read_bytes().decode("utf-8"))
    except OSError as exc:
        raise DeriveError(f"{path}: cannot read {label}: {exc}") from exc
    except (UnicodeDecodeError, ValueError) as exc:
        raise DeriveError(f"{path}: {label} is not valid JSON: {exc}") from exc
    if not isinstance(data, dict):
        raise DeriveError(f"{path}: {label} must be a JSON object")
    return data


def _sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _read_verified_bytes(path: Path, expected_sha256: str, label: str) -> bytes:
    try:
        data = path.read_bytes()
    except OSError as exc:
        raise DeriveError(f"{path}: cannot read {label}: {exc}") from exc
    actual = _sha256_bytes(data)
    if actual != expected_sha256:
        raise DeriveError(f"{path}: SHA-256 {actual} does not match sidecar {expected_sha256}")
    return data


def _require_lock_dataset(lock: dict, name: str) -> dict:
    datasets_map = lock.get("datasets") if isinstance(lock, dict) else None
    entry = datasets_map.get(name) if isinstance(datasets_map, dict) else None
    if not isinstance(entry, dict):
        raise DeriveError(f"the lock has no {name!r} entry")
    return entry


def _dataset_entry_sha(lock: dict, name: str) -> str:
    try:
        return entry_sha256(_require_lock_dataset(lock, name))
    except LockError as exc:
        raise DeriveError(str(exc)) from exc


def _entries_entry_sha(lock: dict, names: Iterable[str]) -> str:
    for name in names:
        _require_lock_dataset(lock, name)
    try:
        return entries_sha256(lock, names)
    except LockError as exc:
        raise DeriveError(str(exc)) from exc


def _terrain_entry_shas(lock: dict) -> dict[str, str]:
    shas = {ALTI_DATASET: _dataset_entry_sha(lock, ALTI_DATASET)}
    if isinstance(lock.get("datasets"), dict) and REGIO in lock["datasets"]:
        shas[REGIO] = _dataset_entry_sha(lock, REGIO)
    return shas


def _photo_entry_shas(lock: dict) -> dict[str, str]:
    shas = {PHOTO_DATASET: _dataset_entry_sha(lock, PHOTO_DATASET)}
    if isinstance(lock.get("datasets"), dict) and SENTINEL in lock["datasets"]:
        shas[SENTINEL] = _dataset_entry_sha(lock, SENTINEL)
    return shas


def _roofs_entry_shas(lock: dict) -> frozenset[str]:
    base = _entries_entry_sha(lock, (BUILDINGS, PHOTO_DATASET))
    if isinstance(lock.get("datasets"), dict) and SENTINEL in lock["datasets"]:
        return frozenset({base, _entries_entry_sha(lock, (SENTINEL, BUILDINGS, PHOTO_DATASET))})
    return frozenset({base})


def _bridges_entry_sha(lock: dict) -> str:
    return _dataset_entry_sha(lock, TLM)


def _infrastructure_entry_sha(lock: dict) -> str:
    return _dataset_entry_sha(lock, TLM)


def _check_sidecar_entry_sha256(
    where: object,
    sidecar: dict,
    expected_entry_sha256: str | Collection[str] | Mapping[str, str] | None,
) -> None:
    if expected_entry_sha256 is None:
        return
    actual = sidecar.get("entry_sha256")
    if isinstance(expected_entry_sha256, Mapping):
        source_name = sidecar.get("source")
        if source_name not in expected_entry_sha256:
            raise DeriveError(f"{where}: unexpected source {source_name!r} for active lock")
        wanted = expected_entry_sha256[source_name]
        if actual != wanted:
            raise DeriveError(f"{where}: built for lock entry {actual}, expected {wanted}")
        return
    if isinstance(expected_entry_sha256, str):
        if actual != expected_entry_sha256:
            raise DeriveError(
                f"{where}: built for lock entry {actual}, expected {expected_entry_sha256}"
            )
        return
    if actual not in expected_entry_sha256:
        raise DeriveError(
            f"{where}: built for lock entry {actual}, expected one of "
            f"{sorted(expected_entry_sha256)}"
        )


def _read_source_terrain_tile(
    source_root: Path,
    tile: str,
    *,
    expected_world_sha256: str | None = None,
    expected_entry_sha256: Mapping[str, str] | str | None = None,
) -> tuple[np.ndarray, dict]:
    """Read and SHA-256-verify `<source_root>/terrain/<tile>.f32` and `<tile>.json`."""
    _parse_tile(tile)
    terrain_dir = source_root / "terrain"
    json_path = terrain_dir / f"{tile}.json"
    f32_path = terrain_dir / f"{tile}.f32"
    sidecar = _read_json(json_path, f"source terrain sidecar for {tile}")
    if set(sidecar) != source_terrain.SIDECAR_KEYS:
        raise DeriveError(
            f"{json_path}: expected keys {sorted(source_terrain.SIDECAR_KEYS)}, "
            f"found {sorted(sidecar)}"
        )
    if sidecar["tile"] != tile or float(sidecar["spacing_m"]) != VALLEY_TERRAIN_SPACING_M:
        raise DeriveError(f"{json_path}: unexpected tile or spacing_m")
    if (sidecar["columns"], sidecar["rows"]) != (VALLEY_TERRAIN_SIDE, VALLEY_TERRAIN_SIDE):
        raise DeriveError(f"{json_path}: expected {VALLEY_TERRAIN_SIDE} x {VALLEY_TERRAIN_SIDE}")
    if expected_world_sha256 is not None and sidecar["world_sha256"] != expected_world_sha256:
        raise DeriveError(
            f"{json_path}: built for world {sidecar['world_sha256']}, "
            f"expected {expected_world_sha256}"
        )
    _check_sidecar_entry_sha256(json_path, sidecar, expected_entry_sha256)
    try:
        raw = f32_path.read_bytes()
    except OSError as exc:
        raise DeriveError(f"{f32_path}: cannot read source terrain tile: {exc}") from exc
    if len(raw) != source_terrain.EXPECTED_F32_BYTES:
        raise DeriveError(
            f"{f32_path}: expected {source_terrain.EXPECTED_F32_BYTES} bytes, found {len(raw)}"
        )
    actual = _sha256_bytes(raw)
    if actual != sidecar["sha256"]:
        raise DeriveError(
            f"{f32_path}: SHA-256 {actual} does not match sidecar {sidecar['sha256']}"
        )
    arr = np.frombuffer(raw, dtype="<f4").reshape(VALLEY_TERRAIN_SIDE, VALLEY_TERRAIN_SIDE).copy()
    return arr, sidecar


def _read_source_photo_tile(
    source_root: Path,
    tile: str,
    *,
    expected_world_sha256: str | None = None,
    expected_entry_sha256: Mapping[str, str] | str | None = None,
) -> tuple[bytes, np.ndarray, dict]:
    """Read, verify, and decode `<source_root>/photo/<tile>.jpg` and `<tile>.json`."""
    _parse_tile(tile)
    photo_dir = source_root / "photo"
    json_path = photo_dir / f"{tile}.json"
    jpg_path = photo_dir / f"{tile}.jpg"
    sidecar = _read_json(json_path, f"source photo sidecar for {tile}")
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
    if set(sidecar) != required:
        raise DeriveError(f"{json_path}: unexpected sidecar keys {sorted(sidecar)}")
    if sidecar["tile"] != tile or float(sidecar["cell_m"]) != VALLEY_PHOTO_CELL_M:
        raise DeriveError(f"{json_path}: unexpected tile or cell_m")
    if (sidecar["columns"], sidecar["rows"]) != (VALLEY_PHOTO_SIDE, VALLEY_PHOTO_SIDE):
        raise DeriveError(f"{json_path}: expected {VALLEY_PHOTO_SIDE} x {VALLEY_PHOTO_SIDE}")
    if expected_world_sha256 is not None and sidecar["world_sha256"] != expected_world_sha256:
        raise DeriveError(
            f"{json_path}: built for world {sidecar['world_sha256']}, "
            f"expected {expected_world_sha256}"
        )
    _check_sidecar_entry_sha256(json_path, sidecar, expected_entry_sha256)
    jpg_bytes = _read_verified_bytes(jpg_path, sidecar["sha256"], "source photo JPEG")
    try:
        with Image.open(io.BytesIO(jpg_bytes)) as img:
            pixels = np.ascontiguousarray(np.asarray(img.convert("RGB"), dtype=np.uint8))
    except (OSError, ValueError) as exc:
        raise DeriveError(f"{jpg_path}: cannot decode JPEG: {exc}") from exc
    if pixels.shape != (VALLEY_PHOTO_SIDE, VALLEY_PHOTO_SIDE, 3):
        raise DeriveError(
            f"{jpg_path}: decoded shape {pixels.shape}, expected "
            f"({VALLEY_PHOTO_SIDE}, {VALLEY_PHOTO_SIDE}, 3)"
        )
    return jpg_bytes, pixels, sidecar


def _read_source_roofs_tile(
    source_root: Path,
    tile: str,
    *,
    expected_world_sha256: str | None = None,
    expected_entry_sha256: Collection[str] | str | None = None,
) -> dict:
    _parse_tile(tile)
    json_path = source_root / "roofs" / f"{tile}.json"
    doc = _read_json(json_path, f"source roofs sidecar for {tile}")
    required = {
        "tile",
        "format",
        "lv95_box",
        "buildings",
        "source",
        "world_sha256",
        "entry_sha256",
    }
    if set(doc) != required:
        raise DeriveError(f"{json_path}: unexpected sidecar keys {sorted(doc)}")
    if doc["tile"] != tile or doc["format"] != roofs.FORMAT:
        raise DeriveError(f"{json_path}: unexpected tile or format")
    if expected_world_sha256 is not None and doc["world_sha256"] != expected_world_sha256:
        raise DeriveError(
            f"{json_path}: built for world {doc['world_sha256']}, expected {expected_world_sha256}"
        )
    _check_sidecar_entry_sha256(json_path, doc, expected_entry_sha256)
    return doc


def _read_source_bridges_tile(
    source_root: Path,
    tile: str,
    *,
    expected_world_sha256: str | None = None,
    expected_entry_sha256: str | None = None,
) -> tuple[bytes | None, dict]:
    _parse_tile(tile)
    bridges_dir = source_root / "bridges"
    json_path = bridges_dir / f"{tile}.json"
    sidecar = _read_json(json_path, f"source bridges sidecar for {tile}")
    if set(sidecar) != source_bridges.SIDECAR_KEYS:
        raise DeriveError(
            f"{json_path}: expected keys {sorted(source_bridges.SIDECAR_KEYS)}, "
            f"found {sorted(sidecar)}"
        )
    if sidecar["tile"] != tile or sidecar["format"] != source_bridges.FORMAT:
        raise DeriveError(f"{json_path}: unexpected tile or format")
    if expected_world_sha256 is not None and sidecar["world_sha256"] != expected_world_sha256:
        raise DeriveError(
            f"{json_path}: built for world {sidecar['world_sha256']}, "
            f"expected {expected_world_sha256}"
        )
    _check_sidecar_entry_sha256(json_path, sidecar, expected_entry_sha256)
    count = sidecar["bridges"]
    if type(count) is not int or count < 0:
        raise DeriveError(f"{json_path}: bridges must be a non-negative integer, found {count!r}")
    if count == 0:
        return None, sidecar
    bin_path = bridges_dir / f"{tile}.bin"
    try:
        data = bin_path.read_bytes()
    except OSError as exc:
        raise DeriveError(f"{bin_path}: cannot read source bridges bin: {exc}") from exc
    expected_bytes = (
        sidecar["vertices"] * bridges.VERTEX_BYTES + sidecar["triangles"] * bridges.TRIANGLE_BYTES
    )
    if len(data) != expected_bytes:
        raise DeriveError(f"{bin_path}: byte length {len(data)} != {expected_bytes}")
    actual = _sha256_bytes(data)
    if actual != sidecar["sha256"]:
        raise DeriveError(
            f"{bin_path}: SHA-256 {actual} does not match sidecar {sidecar['sha256']}"
        )
    return data, sidecar


def _read_source_infrastructure_tile(
    source_root: Path,
    tile: str,
    *,
    expected_world_sha256: str | None = None,
    expected_entry_sha256: str | None = None,
) -> tuple[bytes | None, dict]:
    _parse_tile(tile)
    infra_dir = source_root / "infrastructure"
    json_path = infra_dir / f"{tile}.json"
    sidecar = _read_json(json_path, f"source infrastructure sidecar for {tile}")
    if set(sidecar) != source_infrastructure.SIDECAR_KEYS:
        raise DeriveError(
            f"{json_path}: expected keys {sorted(source_infrastructure.SIDECAR_KEYS)}, "
            f"found {sorted(sidecar)}"
        )
    if sidecar["tile"] != tile or sidecar["format"] != source_infrastructure.FORMAT:
        raise DeriveError(f"{json_path}: unexpected tile or format")
    if expected_world_sha256 is not None and sidecar["world_sha256"] != expected_world_sha256:
        raise DeriveError(
            f"{json_path}: built for world {sidecar['world_sha256']}, "
            f"expected {expected_world_sha256}"
        )
    _check_sidecar_entry_sha256(json_path, sidecar, expected_entry_sha256)
    verts = sidecar["vertices"]
    tris = sidecar["triangles"]
    if type(verts) is not int or verts < 0 or type(tris) is not int or tris < 0:
        raise DeriveError(
            f"{json_path}: vertices and triangles must be non-negative integers, "
            f"found {verts!r}/{tris!r}"
        )
    counts = sidecar["counts"]
    if (
        not isinstance(counts, dict)
        or set(counts) != set(infrastructure.COUNT_KEYS)
        or not all(type(counts[k]) is int and counts[k] >= 0 for k in infrastructure.COUNT_KEYS)
    ):
        raise DeriveError(f"{json_path}: invalid counts {counts!r}")
    if not isinstance(sidecar["landmarks"], list):
        raise DeriveError(f"{json_path}: landmarks must be a list")
    if verts == 0:
        return None, sidecar
    bin_path = infra_dir / f"{tile}.bin"
    try:
        data = bin_path.read_bytes()
    except OSError as exc:
        raise DeriveError(f"{bin_path}: cannot read source infrastructure bin: {exc}") from exc
    expected_bytes = verts * infrastructure.VERTEX_BYTES + tris * infrastructure.TRIANGLE_BYTES
    if len(data) != expected_bytes:
        raise DeriveError(f"{bin_path}: byte length {len(data)} != {expected_bytes}")
    actual = _sha256_bytes(data)
    if actual != sidecar["sha256"]:
        raise DeriveError(
            f"{bin_path}: SHA-256 {actual} does not match sidecar {sidecar['sha256']}"
        )
    return data, sidecar


def _surface_tile_source(datasets: dict, lock: dict) -> dict:
    tlm = dataset_of(datasets, TLM)
    entry = lock["datasets"][TLM]
    return {
        "attribution": tlm["attribution"],
        "collection": tlm["collection"],
        "dataset": TLM,
        "edition": tlm["edition"],
        "file": entry["file"],
        "sha256": entry["sha256"],
    }


# --------------------------------------------------------------------------- legacy single-area target


def derive_area(
    world: World,
    datasets: dict,
    lock: dict,
    source_root: Path | str = DEFAULT_SOURCE_ROOT,
    out_dir: Path | str = DEFAULT_OUT,
    *,
    area: str,
    shadows_config: dict | None = None,
    progress: Progress | None = None,
) -> dict:
    """Derive legacy single-area outputs under `<out_dir>` for `area` from `<source_root>`."""
    say = progress or (lambda _msg: None)
    world_sha256 = _validate_world(world, area=area)
    src = Path(source_root)
    out = Path(out_dir)
    box = world.area(area)
    tiles = area_tiles(world, area)
    if not tiles:
        raise DeriveError(f"{world.path}: area {area!r} touches no tiles")

    # Stitch 0.5 m terrain
    say(f"deriving terrain for {area} from {len(tiles)} source tiles")
    terrain_block = _derive_area_terrain(
        world, datasets, lock, src, out, area, box, tiles, world_sha256
    )

    # Buildings
    say(f"deriving buildings for {area} from {len(tiles)} source tiles")
    buildings_block = _derive_area_buildings(
        world, datasets, lock, src, out, area, box, tiles, world_sha256
    )

    # Bridges
    say(f"deriving bridges for {area} from {len(tiles)} source tiles")
    bridges_block = _derive_area_bridges(datasets, lock, src, out, area, box, tiles, world_sha256)

    # Infrastructure
    say(f"deriving infrastructure for {area} from {len(tiles)} source tiles")
    infrastructure_block = _derive_area_infrastructure(
        datasets, lock, src, out, area, box, tiles, world_sha256
    )

    # Photo
    say(f"deriving photo for {area} from {len(tiles)} source tiles")
    photo_block = _derive_area_photo(datasets, lock, src, out, area, box, tiles, world_sha256)

    # Roofs
    say(f"deriving roofs for {area} from {len(tiles)} source tiles")
    roofs_block = _derive_area_roofs(
        world, datasets, lock, src, out, area, box, tiles, world_sha256
    )

    # Surfaces (classes + flow)
    say(f"deriving surfaces for {area} from {len(tiles)} source tiles")
    surfaces_block = _derive_area_surfaces(datasets, lock, src, out, area, box, tiles, world_sha256)

    # Shadows
    say(f"deriving shadows for {area} from {len(tiles)} source tiles")
    cfg = (
        shadows.load_shadows_config(shadows.SHADOWS_CONFIG_PATH)
        if shadows_config is None
        else shadows_config
    )
    shadows_block = _derive_area_shadows(
        datasets, lock, cfg, src, out, area, box, tiles, world_sha256
    )

    return {
        "area": area,
        "bridges": bridges_block,
        "buildings": buildings_block,
        "infrastructure": infrastructure_block,
        "lv95_box": _box_dict(box),
        "photo": photo_block,
        "roofs": roofs_block,
        "shadows": shadows_block,
        "surfaces": surfaces_block,
        "target": "area",
        "terrain": terrain_block,
        "tiles": tiles,
        "world_sha256": world_sha256,
    }


def _stitch_box_bounds(tiles: Sequence[str]) -> tuple[int, int, int, int]:
    coords = [_parse_tile(t) for t in tiles]
    return (
        min(e for e, _ in coords),
        max(e for e, _ in coords),
        min(n for _, n in coords),
        max(n for _, n in coords),
    )


def _derive_area_terrain(
    world: World,
    datasets: dict,
    lock: dict,
    src: Path,
    out: Path,
    area: str,
    box: tuple[float, float, float, float],
    tiles: list[str],
    world_sha256: str,
) -> dict:
    e0_km, e1_km, n0_km, n1_km = _stitch_box_bounds(tiles)
    mosaic_rows = (n1_km - n0_km + 1) * (VALLEY_TERRAIN_SIDE - 1) + 1
    mosaic_cols = (e1_km - e0_km + 1) * (VALLEY_TERRAIN_SIDE - 1) + 1
    mosaic = np.full((mosaic_rows, mosaic_cols), np.nan, dtype=np.float32)

    terrain_entry_shas = _terrain_entry_shas(lock)
    step = VALLEY_TERRAIN_SIDE - 1  # 2000
    for tile in tiles:
        arr, _ = _read_source_terrain_tile(
            src,
            tile,
            expected_world_sha256=world_sha256,
            expected_entry_sha256=terrain_entry_shas,
        )
        e_km, n_km = _parse_tile(tile)
        r0 = (n1_km - n_km) * step
        c0 = (e_km - e0_km) * step
        mosaic[r0 : r0 + VALLEY_TERRAIN_SIDE, c0 : c0 + VALLEY_TERRAIN_SIDE] = arr

    e_min, e_max, n_min, n_max = box
    m_west = e0_km * TILE_M
    m_north = (n1_km + 1) * TILE_M
    r_start = round((m_north - n_max) / VALLEY_TERRAIN_SPACING_M)
    r_stop = round((m_north - n_min) / VALLEY_TERRAIN_SPACING_M) + 1
    c_start = round((e_min - m_west) / VALLEY_TERRAIN_SPACING_M)
    c_stop = round((e_max - m_west) / VALLEY_TERRAIN_SPACING_M) + 1
    heights = np.ascontiguousarray(mosaic[r_start:r_stop, c_start:c_stop], dtype=np.float32)
    if not np.isfinite(heights).all():
        raise DeriveError(f"area {area!r}: source terrain tiles {tiles} leave gaps in box")

    alti = dataset_of(datasets, ALTI_DATASET)
    locked_alti = lock["datasets"][ALTI_DATASET]["tiles"]
    source = {
        "attribution": alti["attribution"],
        "collection": alti["collection"],
        "dataset": ALTI_DATASET,
        "edition": edition_of(datasets, ALTI_DATASET),
        "resolution_m": alti["resolution_m"],
        "tiles": [{"sha256": locked_alti[t]["sha256"], "tile": t} for t in tiles],
    }
    return write_terrain(out, area, heights, box, VALLEY_TERRAIN_SPACING_M, world_sha256, source)


def _derive_area_buildings(
    world: World,
    datasets: dict,
    lock: dict,
    src: Path,
    out: Path,
    area: str,
    box: tuple[float, float, float, float],
    tiles: list[str],
    world_sha256: str,
) -> dict:
    e_min, e_max, n_min, n_max = box
    expected_b_entry_sha = _dataset_entry_sha(lock, BUILDINGS)
    chunks: list[dict] = []
    for tile in sorted(tiles):
        sidecar, data = source_buildings.read_source_tile(src, tile)
        if sidecar.get("world_sha256") != world_sha256:
            raise DeriveError(
                f"source building tile {tile}: built for world {sidecar.get('world_sha256')}, "
                f"expected {world_sha256}"
            )
        _check_sidecar_entry_sha256(f"source building tile {tile}", sidecar, expected_b_entry_sha)
        b_list = sidecar.get("buildings", [])
        if not b_list:
            continue
        # Verify whether all buildings in the tile lie inside [e_min, e_max) x [n_min, n_max)
        if all(
            e_min <= b["centre_lv95"]["e"] < e_max and n_min <= b["centre_lv95"]["n"] < n_max
            for b in b_list
        ):
            chunks.append(
                {
                    "tile": tile,
                    "buildings": sidecar["building_count"],
                    "vertices": sidecar["vertex_count"],
                    "triangles": sidecar["triangle_count"],
                    "data": data,
                }
            )
        else:
            kept = [
                b
                for b in b_list
                if e_min <= b["centre_lv95"]["e"] < e_max and n_min <= b["centre_lv95"]["n"] < n_max
            ]
            if not kept:
                continue
            v_count_total = sidecar["vertex_count"]
            positions = np.frombuffer(
                data[: v_count_total * buildings.VERTEX_BYTES], dtype="<f4"
            ).reshape(v_count_total, 3)
            indices = np.frombuffer(
                data[v_count_total * buildings.VERTEX_BYTES :], dtype="<u4"
            ).reshape(sidecar["triangle_count"], 3)
            sub_pos = []
            sub_idx = []
            v_off = 0
            for b in kept:
                vs, vc = b["vertex_start"], b["vertex_count"]
                fs, fc = b["face_start"], b["face_count"]
                sub_pos.append(positions[vs : vs + vc])
                sub_idx.append(indices[fs : fs + fc] - np.uint32(vs) + np.uint32(v_off))
                v_off += vc
            pos_arr = np.ascontiguousarray(np.concatenate(sub_pos), dtype="<f4")
            idx_arr = np.ascontiguousarray(np.concatenate(sub_idx), dtype="<u4")
            chunks.append(
                {
                    "tile": tile,
                    "buildings": len(kept),
                    "vertices": int(pos_arr.shape[0]),
                    "triangles": int(idx_arr.shape[0]),
                    "data": pos_arr.tobytes() + idx_arr.tobytes(),
                }
            )

    b_cfg = dataset_of(datasets, BUILDINGS)
    sheets = area_sheets(world, area)
    locked_sheets = lock["datasets"][BUILDINGS]["sheets"]
    source = {
        "attribution": b_cfg["attribution"],
        "collection": b_cfg["collection"],
        "dataset": BUILDINGS,
        "edition": edition_of(datasets, BUILDINGS),
        "sheets": [
            {"sha256": locked_sheets[s]["sha256"], "sheet": s} for s in sheets if s in locked_sheets
        ],
    }
    return buildings.write_buildings(out, area, chunks, box, world_sha256, source)


def _derive_area_photo(
    datasets: dict,
    lock: dict,
    src: Path,
    out: Path,
    area: str,
    box: tuple[float, float, float, float],
    tiles: list[str],
    world_sha256: str,
) -> dict:
    e0_km, e1_km, n0_km, n1_km = _stitch_box_bounds(tiles)
    full_rows = (n1_km - n0_km + 1) * VALLEY_PHOTO_SIDE
    full_cols = (e1_km - e0_km + 1) * VALLEY_PHOTO_SIDE
    mosaic = np.zeros((full_rows, full_cols, 3), dtype=np.uint8)
    photo_entry_shas = _photo_entry_shas(lock)
    for tile in tiles:
        _, tile_rgb, _ = _read_source_photo_tile(
            src,
            tile,
            expected_world_sha256=world_sha256,
            expected_entry_sha256=photo_entry_shas,
        )
        e_km, n_km = _parse_tile(tile)
        r0 = (n1_km - n_km) * VALLEY_PHOTO_SIDE
        c0 = (e_km - e0_km) * VALLEY_PHOTO_SIDE
        mosaic[r0 : r0 + VALLEY_PHOTO_SIDE, c0 : c0 + VALLEY_PHOTO_SIDE] = tile_rgb

    e_min, e_max, n_min, n_max = box
    m_west = e0_km * TILE_M
    m_north = (n1_km + 1) * TILE_M
    r_start = round((m_north - n_max) / VALLEY_PHOTO_CELL_M)
    r_stop = round((m_north - n_min) / VALLEY_PHOTO_CELL_M)
    c_start = round((e_min - m_west) / VALLEY_PHOTO_CELL_M)
    c_stop = round((e_max - m_west) / VALLEY_PHOTO_CELL_M)
    pixels = np.ascontiguousarray(mosaic[r_start:r_stop, c_start:c_stop], dtype=np.uint8)

    p_cfg = dataset_of(datasets, PHOTO_DATASET)
    locked_photo = lock["datasets"][PHOTO_DATASET]["tiles"]
    source = {
        "attribution": p_cfg["attribution"],
        "collection": p_cfg["collection"],
        "dataset": PHOTO_DATASET,
        "edition": edition_of(datasets, PHOTO_DATASET),
        "resolution_m": p_cfg["resolution_m"],
        "tiles": [{"sha256": locked_photo[t]["sha256"], "tile": t} for t in tiles],
    }
    return photo.write_photo(out, area, pixels, box, VALLEY_PHOTO_CELL_M, world_sha256, source)


def _derive_area_roofs(
    world: World,
    datasets: dict,
    lock: dict,
    src: Path,
    out: Path,
    area: str,
    box: tuple[float, float, float, float],
    tiles: list[str],
    world_sha256: str,
) -> dict:
    roofs_entry_shas = _roofs_entry_shas(lock)
    chunks: list[dict] = []
    for tile in sorted(tiles):
        doc = _read_source_roofs_tile(
            src,
            tile,
            expected_world_sha256=world_sha256,
            expected_entry_sha256=roofs_entry_shas,
        )
        if doc["buildings"]:
            chunks.append({"buildings": doc["buildings"], "tile": tile})

    b_cfg = dataset_of(datasets, BUILDINGS)
    p_cfg = dataset_of(datasets, PHOTO_DATASET)
    sheets = area_sheets(world, area)
    locked_sheets = lock["datasets"][BUILDINGS]["sheets"]
    locked_photo = lock["datasets"][PHOTO_DATASET]["tiles"]
    source = {
        "buildings": {
            "attribution": b_cfg["attribution"],
            "collection": b_cfg["collection"],
            "dataset": BUILDINGS,
            "edition": edition_of(datasets, BUILDINGS),
            "sheets": [
                {"sha256": locked_sheets[s]["sha256"], "sheet": s}
                for s in sheets
                if s in locked_sheets
            ],
        },
        "photo": {
            "attribution": p_cfg["attribution"],
            "collection": p_cfg["collection"],
            "dataset": PHOTO_DATASET,
            "edition": edition_of(datasets, PHOTO_DATASET),
            "resolution_m": p_cfg["resolution_m"],
            "tiles": [
                {"sha256": locked_photo[t]["sha256"], "tile": t} for t in tiles if t in locked_photo
            ],
        },
    }
    return roofs.write_roofs(out, area, chunks, box, world_sha256, source)


def _derive_area_surfaces(
    datasets: dict,
    lock: dict,
    src: Path,
    out: Path,
    area: str,
    box: tuple[float, float, float, float],
    tiles: list[str],
    world_sha256: str,
) -> dict:
    e0_km, e1_km, n0_km, n1_km = _stitch_box_bounds(tiles)
    c_mosaic = np.zeros(
        ((n1_km - n0_km + 1) * VALLEY_SURFACE_SIDE, (e1_km - e0_km + 1) * VALLEY_SURFACE_SIDE),
        dtype=np.uint8,
    )
    f_mosaic = np.zeros(
        ((n1_km - n0_km + 1) * SURFACE_FLOW_SIDE, (e1_km - e0_km + 1) * SURFACE_FLOW_SIDE),
        dtype=np.uint8,
    )
    expected_tlm_entry_sha = _dataset_entry_sha(lock, TLM)
    for tile in tiles:
        t_classes, t_flow, sidecar = source_surfaces.read_tile_surfaces(src, tile)
        if sidecar.get("world_sha256") != world_sha256:
            raise DeriveError(
                f"source surfaces tile {tile}: built for world {sidecar.get('world_sha256')}, "
                f"expected {world_sha256}"
            )
        _check_sidecar_entry_sha256(f"source surfaces tile {tile}", sidecar, expected_tlm_entry_sha)
        e_km, n_km = _parse_tile(tile)
        cr0 = (n1_km - n_km) * VALLEY_SURFACE_SIDE
        cc0 = (e_km - e0_km) * VALLEY_SURFACE_SIDE
        c_mosaic[cr0 : cr0 + VALLEY_SURFACE_SIDE, cc0 : cc0 + VALLEY_SURFACE_SIDE] = t_classes
        fr0 = (n1_km - n_km) * SURFACE_FLOW_SIDE
        fc0 = (e_km - e0_km) * SURFACE_FLOW_SIDE
        f_mosaic[fr0 : fr0 + SURFACE_FLOW_SIDE, fc0 : fc0 + SURFACE_FLOW_SIDE] = t_flow

    e_min, e_max, n_min, n_max = box
    m_west = e0_km * TILE_M
    m_north = (n1_km + 1) * TILE_M
    classes = np.ascontiguousarray(
        c_mosaic[
            round((m_north - n_max) / VALLEY_SURFACE_CELL_M) : round(
                (m_north - n_min) / VALLEY_SURFACE_CELL_M
            ),
            round((e_min - m_west) / VALLEY_SURFACE_CELL_M) : round(
                (e_max - m_west) / VALLEY_SURFACE_CELL_M
            ),
        ],
        dtype=np.uint8,
    )
    flow = np.ascontiguousarray(
        f_mosaic[
            round((m_north - n_max) / SURFACE_FLOW_CELL_M) : round(
                (m_north - n_min) / SURFACE_FLOW_CELL_M
            ),
            round((e_min - m_west) / SURFACE_FLOW_CELL_M) : round(
                (e_max - m_west) / SURFACE_FLOW_CELL_M
            ),
        ],
        dtype=np.uint8,
    )
    return surfaces.write_surfaces(
        out,
        area,
        classes,
        box,
        VALLEY_SURFACE_CELL_M,
        world_sha256,
        _surface_tile_source(datasets, lock),
        flow,
        SURFACE_FLOW_CELL_M,
    )


def _derive_area_bridges(
    datasets: dict,
    lock: dict,
    src: Path,
    out: Path,
    area: str,
    box: tuple[float, float, float, float],
    tiles: list[str],
    world_sha256: str,
) -> dict:
    bridges_entry_sha = _bridges_entry_sha(lock)
    chunks: list[dict] = []
    for tile in sorted(tiles):
        data, sidecar = _read_source_bridges_tile(
            src,
            tile,
            expected_world_sha256=world_sha256,
            expected_entry_sha256=bridges_entry_sha,
        )
        if data is not None and sidecar["bridges"] > 0:
            chunks.append(
                {
                    "tile": tile,
                    "bridges": sidecar["bridges"],
                    "vertices": sidecar["vertices"],
                    "triangles": sidecar["triangles"],
                    "data": data,
                    "sha256": sidecar["sha256"],
                }
            )
    source = bridges._tlm_source(datasets, lock["datasets"][TLM])
    return bridges.write_bridges(out, area, chunks, box, world_sha256, source)


def _derive_area_infrastructure(
    datasets: dict,
    lock: dict,
    src: Path,
    out: Path,
    area: str,
    box: tuple[float, float, float, float],
    tiles: list[str],
    world_sha256: str,
) -> dict:
    infra_entry_sha = _infrastructure_entry_sha(lock)
    chunks: list[dict] = []
    totals = infrastructure.empty_counts()
    all_landmarks: list[dict] = []
    for tile in sorted(tiles):
        data, sidecar = _read_source_infrastructure_tile(
            src,
            tile,
            expected_world_sha256=world_sha256,
            expected_entry_sha256=infra_entry_sha,
        )
        for key in infrastructure.COUNT_KEYS:
            totals[key] += sidecar["counts"][key]
        all_landmarks.extend(sidecar["landmarks"])
        if data is not None and sidecar["vertices"] > 0:
            chunks.append(
                {
                    "tile": tile,
                    "vertices": sidecar["vertices"],
                    "triangles": sidecar["triangles"],
                    "data": data,
                    "sha256": sidecar["sha256"],
                }
            )
    source = infrastructure._tlm_source(datasets, lock["datasets"][TLM])
    return infrastructure.write_infrastructure(
        out, area, chunks, totals, all_landmarks, box, world_sha256, source
    )


def _derive_area_shadows(
    datasets: dict,
    lock: dict,
    shadows_config: dict,
    src: Path,
    out: Path,
    area: str,
    box: tuple[float, float, float, float],
    tiles: list[str],
    world_sha256: str,
) -> dict:
    e0_km, e1_km, n0_km, n1_km = _stitch_box_bounds(tiles)
    mosaic = np.zeros(
        ((n1_km - n0_km + 1) * VALLEY_SHADOW_SIDE, (e1_km - e0_km + 1) * VALLEY_SHADOW_SIDE),
        dtype=np.uint8,
    )
    expected_surf_entry_sha = _dataset_entry_sha(lock, SURFACE)
    for tile in tiles:
        tile_mask, sidecar = source_shadows.read_source_shadow_tile(src, tile)
        if sidecar.get("world_sha256") != world_sha256:
            raise DeriveError(
                f"source shadow tile {tile}: built for world {sidecar.get('world_sha256')}, "
                f"expected {world_sha256}"
            )
        _check_sidecar_entry_sha256(f"source shadow tile {tile}", sidecar, expected_surf_entry_sha)
        e_km, n_km = _parse_tile(tile)
        r0 = (n1_km - n_km) * VALLEY_SHADOW_SIDE
        c0 = (e_km - e0_km) * VALLEY_SHADOW_SIDE
        mosaic[r0 : r0 + VALLEY_SHADOW_SIDE, c0 : c0 + VALLEY_SHADOW_SIDE] = tile_mask

    e_min, e_max, n_min, n_max = box
    m_west = e0_km * TILE_M
    m_north = (n1_km + 1) * TILE_M
    mask = np.ascontiguousarray(
        mosaic[
            round((m_north - n_max) / VALLEY_SHADOW_CELL_M) : round(
                (m_north - n_min) / VALLEY_SHADOW_CELL_M
            ),
            round((e_min - m_west) / VALLEY_SHADOW_CELL_M) : round(
                (e_max - m_west) / VALLEY_SHADOW_CELL_M
            ),
        ],
        dtype=np.uint8,
    )

    surf_cfg = dataset_of(datasets, SURFACE)
    surf_entry = lock["datasets"][SURFACE]
    source = {
        "attribution": surf_cfg["attribution"],
        "collection": surf_cfg["collection"],
        "dataset": SURFACE,
        "editions": list(surf_cfg["editions"]),
        "entry_sha256": entry_sha256(surf_entry),
    }
    return shadows.write_shadows(
        out, area, mask, box, world_sha256, source, dict(shadows_config["sun"])
    )


# --------------------------------------------------------------------------- municipality target


def downsample_terrain_2m(heights_05: np.ndarray) -> np.ndarray:
    """Downsample `2001 x 2001` 0.5 m vertex heights to `501 x 501` 2.0 m via 4-stride subsampling."""
    if heights_05.shape != (VALLEY_TERRAIN_SIDE, VALLEY_TERRAIN_SIDE):
        raise DeriveError(
            f"expected ({VALLEY_TERRAIN_SIDE}, {VALLEY_TERRAIN_SIDE}) 0.5 m heights, "
            f"found {heights_05.shape}"
        )
    return np.ascontiguousarray(heights_05[::TERRAIN_STRIDE, ::TERRAIN_STRIDE], dtype="<f4")


def downsample_photo_1m(pixels_02: np.ndarray) -> np.ndarray:
    """Downsample `5000 x 5000 x 3` 0.2 m RGB pixels to `1000 x 1000 x 3` 1.0 m via `photo._block_means`."""
    if pixels_02.shape != (VALLEY_PHOTO_SIDE, VALLEY_PHOTO_SIDE, 3):
        raise DeriveError(
            f"expected ({VALLEY_PHOTO_SIDE}, {VALLEY_PHOTO_SIDE}, 3) 0.2 m pixels, "
            f"found {pixels_02.shape}"
        )
    return photo._block_means(pixels_02, PHOTO_DOWNSAMPLE_K)


def downsample_surfaces_1m(classes_02: np.ndarray) -> np.ndarray:
    """Downsample `5000 x 5000` 0.2 m classes to `1000 x 1000` 1.0 m at exact 1.0 m pixel centres."""
    if classes_02.shape != (VALLEY_SURFACE_SIDE, VALLEY_SURFACE_SIDE):
        raise DeriveError(
            f"expected ({VALLEY_SURFACE_SIDE}, {VALLEY_SURFACE_SIDE}) 0.2 m classes, "
            f"found {classes_02.shape}"
        )
    return np.ascontiguousarray(classes_02[2::5, 2::5], dtype=np.uint8)


def downsample_shadows_2m(mask_05: np.ndarray) -> np.ndarray:
    """Downsample `2000 x 2000` 0.5 m shadow mask (`0`/`255`) to `500 x 500` 2.0 m via 4x4 mean."""
    if mask_05.shape != (VALLEY_SHADOW_SIDE, VALLEY_SHADOW_SIDE):
        raise DeriveError(
            f"expected ({VALLEY_SHADOW_SIDE}, {VALLEY_SHADOW_SIDE}) 0.5 m shadow mask, "
            f"found {mask_05.shape}"
        )
    sums = mask_05.reshape(
        OUTER_SHADOW_SIDE, SHADOW_DOWNSAMPLE_K, OUTER_SHADOW_SIDE, SHADOW_DOWNSAMPLE_K
    ).sum(axis=(1, 3), dtype=np.uint32)
    count = SHADOW_DOWNSAMPLE_K * SHADOW_DOWNSAMPLE_K  # 16
    return np.ascontiguousarray(((sums + count // 2) // count).astype(np.uint8))


def bilinear_height_2m(
    heights_2m: np.ndarray, tile: str, eastings: np.ndarray, northings: np.ndarray
) -> np.ndarray:
    """Exact 64-bit bilinear interpolation on a tile's `501 x 501` 2.0 m terrain vertex grid."""
    if heights_2m.shape != (OUTER_TERRAIN_SIDE, OUTER_TERRAIN_SIDE):
        raise DeriveError(
            f"tile {tile}: expected ({OUTER_TERRAIN_SIDE}, {OUTER_TERRAIN_SIDE}) 2.0 m terrain, "
            f"found {heights_2m.shape}"
        )
    e_km, n_km = _parse_tile(tile)
    e0 = float(e_km * TILE_M)
    n1 = float((n_km + 1) * TILE_M)
    u = (np.asarray(eastings, dtype=np.float64) - e0) / OUTER_TERRAIN_SPACING_M
    v = (n1 - np.asarray(northings, dtype=np.float64)) / OUTER_TERRAIN_SPACING_M
    tol = 1e-4
    max_idx = float(OUTER_TERRAIN_SIDE - 1)
    if (
        np.any(u < -tol)
        or np.any(u > max_idx + tol)
        or np.any(v < -tol)
        or np.any(v > max_idx + tol)
    ):
        raise DeriveError(f"tile {tile}: query point lies outside the 1 km tile bounds")
    u = np.clip(u, 0.0, max_idx)
    v = np.clip(v, 0.0, max_idx)
    c0 = np.clip(np.floor(u).astype(np.int64), 0, OUTER_TERRAIN_SIDE - 2)
    r0 = np.clip(np.floor(v).astype(np.int64), 0, OUTER_TERRAIN_SIDE - 2)
    fx = u - c0
    fy = v - r0
    h00 = heights_2m[r0, c0].astype(np.float64)
    h10 = heights_2m[r0, c0 + 1].astype(np.float64)
    h01 = heights_2m[r0 + 1, c0].astype(np.float64)
    h11 = heights_2m[r0 + 1, c0 + 1].astype(np.float64)
    y = (1.0 - fy) * ((1.0 - fx) * h00 + fx * h10) + fy * ((1.0 - fx) * h01 + fx * h11)
    return y.astype("<f4")


def cutout_mask_for_tiles(box: IntBox, spacing_m: int, cut_tiles: Iterable[str]) -> np.ndarray:
    """Boolean cutout mask (`rows x columns`): True at vertices strictly inside `cut_tiles` union.

    Vertices on the outer boundary of the union remain False (finite height) so `SurroundingsLoader`
    draws every quad outside the municipality footprint without gaps and skips every quad inside.
    """
    e_min, e_max, n_min, n_max = box
    columns = (e_max - e_min) // spacing_m + 1
    rows = (n_max - n_min) // spacing_m + 1
    tile_coords = {_parse_tile(t) for t in cut_tiles}
    eastings = e_min + spacing_m * np.arange(columns, dtype=np.int64)
    northings = n_max - spacing_m * np.arange(rows, dtype=np.int64)

    e_lo = np.floor_divide(eastings - 1, TILE_M)
    e_hi = np.floor_divide(eastings, TILE_M)
    n_lo = np.floor_divide(northings - 1, TILE_M)
    n_hi = np.floor_divide(northings, TILE_M)

    e_pair = np.stack([e_lo, e_hi], axis=1)
    n_pair = np.stack([n_lo, n_hi], axis=1)
    # Four touching tiles for every (r, c): (e_lo, n_lo), (e_lo, n_hi), (e_hi, n_lo), (e_hi, n_hi)
    cut = np.ones((rows, columns), dtype=bool)
    if not tile_coords:
        return np.zeros((rows, columns), dtype=bool)

    e_km_min = min(e for e, _ in tile_coords)
    e_km_max = max(e for e, _ in tile_coords)
    n_km_min = min(n for _, n in tile_coords)
    n_km_max = max(n for _, n in tile_coords)
    span_e = e_km_max - e_km_min + 1
    span_n = n_km_max - n_km_min + 1
    occ = np.zeros((span_e, span_n), dtype=bool)
    for e_km, n_km in tile_coords:
        occ[e_km - e_km_min, n_km - n_km_min] = True

    def lookup(e_idx: np.ndarray, n_idx: np.ndarray) -> np.ndarray:
        ei = e_idx[None, :] - e_km_min
        ni = n_idx[:, None] - n_km_min
        valid = (ei >= 0) & (ei < span_e) & (ni >= 0) & (ni < span_n)
        out = np.zeros((rows, columns), dtype=bool)
        if valid.any():
            r_v, c_v = np.nonzero(valid)
            out[r_v, c_v] = occ[ei[0, c_v], ni[r_v, 0]]
        return out

    for e_sel in (e_pair[:, 0], e_pair[:, 1]):
        for n_sel in (n_pair[:, 0], n_pair[:, 1]):
            cut &= lookup(e_sel, n_sel)
    return cut


def far_capture_shadows(
    heights_m: np.ndarray,
    box: IntBox,
    cell_m: int,
    absent_tiles: Iterable[str],
    azimuth_grid_deg: float,
    elevation_deg: float,
    threshold_m: float,
) -> np.ndarray:
    """Compute `10 m` far capture-shadow mask using `alpine` shadow logic, zeroed on `absent` cells."""
    h = np.asarray(heights_m, dtype=np.float64)
    rows, columns = h.shape
    step_m = float(cell_m)
    azimuth = math.radians(azimuth_grid_deg)
    sin_a, cos_a = math.sin(azimuth), math.cos(azimuth)
    tan_e = math.tan(math.radians(elevation_deg))
    span = float(np.max(h)) - float(np.min(h))
    steps = math.ceil(span / (step_m * tan_e))
    shadow = np.zeros((rows, columns), dtype=bool)

    if steps > 0:
        row_max = h.max(axis=1)
        row_min = h.min(axis=1)
        buf_n = np.empty((rows, columns), dtype=np.float64)
        buf_s = np.empty((rows, columns), dtype=np.float64)
        buf_t = np.empty((rows, columns), dtype=np.float64)
        buf_b = np.empty((rows, columns), dtype=bool)
        for k in range(1, steps + 1):
            dx = k * sin_a
            dy = -(k * cos_a)
            i0, j0 = math.floor(dx), math.floor(dy)
            fx, fy = dx - i0, dy - j0
            wide, tall = fx > 0, fy > 0
            r_lo = max(0, -j0)
            r_hi = min(rows - 1, rows - 1 - j0 - tall)
            c_lo = max(0, -i0)
            c_hi = min(columns - 1, columns - 1 - i0 - wide)
            if r_lo > r_hi or c_lo > c_hi:
                continue

            rs0 = r_lo + j0
            n_check = r_hi - r_lo + 1
            rmax = row_max[rs0 : rs0 + n_check]
            if tall:
                rmax = np.fmax(rmax, row_max[rs0 + 1 : rs0 + 1 + n_check])
            k_rise = k * step_m * tan_e
            can = rmax > row_min[r_lo : r_hi + 1] + k_rise + threshold_m - 1e-6
            if not can.any():
                continue
            idx = np.flatnonzero(can)
            r_lo_a = r_lo + int(idx[0])
            r_hi_a = r_lo + int(idx[-1])
            rs = r_lo_a + j0
            cs = c_lo + i0
            nr = r_hi_a - r_lo_a + 1
            nc = c_hi - c_lo + 1

            bn = buf_n[:nr, :nc]
            bt = buf_t[:nr, :nc]
            if wide:
                np.multiply(h[rs : rs + nr, cs : cs + nc], 1.0 - fx, out=bn)
                np.multiply(h[rs : rs + nr, cs + 1 : cs + 1 + nc], fx, out=bt)
                bn += bt
            else:
                np.copyto(bn, h[rs : rs + nr, cs : cs + nc])
            if tall:
                bs = buf_s[:nr, :nc]
                if wide:
                    np.multiply(h[rs + 1 : rs + 1 + nr, cs : cs + nc], 1.0 - fx, out=bs)
                    np.multiply(h[rs + 1 : rs + 1 + nr, cs + 1 : cs + 1 + nc], fx, out=bt)
                    bs += bt
                else:
                    np.copyto(bs, h[rs + 1 : rs + 1 + nr, cs : cs + nc])
                bn *= 1.0 - fy
                bs *= fy
                bn += bs

            np.add(h[r_lo_a : r_hi_a + 1, c_lo : c_hi + 1], k_rise, out=bt)
            bt += threshold_m
            bb = buf_b[:nr, :nc]
            np.greater(bn, bt, out=bb)
            shadow[r_lo_a : r_hi_a + 1, c_lo : c_hi + 1] |= bb

    shadow |= alpine._far_own_shadow(h, azimuth_grid_deg, elevation_deg, step_m)
    mask = shadows.inset(shadow)

    side = TILE_M // cell_m
    e_min, _, _, n_max = box
    for tile in absent_tiles:
        e_km, n_km = _parse_tile(tile)
        west, north = e_km * TILE_M, (n_km + 1) * TILE_M
        r0 = (n_max - north) // cell_m
        c0 = (west - e_min) // cell_m
        top, bottom = max(r0, 0), min(r0 + side, rows)
        left, right = max(c0, 0), min(c0 + side, columns)
        if top < bottom and left < right:
            mask[top:bottom, left:right] = 0
    return np.ascontiguousarray(mask, dtype=np.uint8)


def _derive_terrain_tier_task(task: tuple) -> dict:
    (
        tile,
        tier,
        src_str,
        out_str,
        world_sha256,
        expected_entry_shas,
        alti_meta,
        regio_meta,
    ) = task
    src = Path(src_str)
    out = Path(out_str)
    heights_05, src_sidecar = _read_source_terrain_tile(
        src,
        tile,
        expected_world_sha256=world_sha256,
        expected_entry_sha256=expected_entry_shas,
    )
    if tier == "valley":
        heights = heights_05
        spacing = VALLEY_TERRAIN_SPACING_M
    else:
        heights = downsample_terrain_2m(heights_05)
        spacing = OUTER_TERRAIN_SPACING_M
    del heights_05

    data = np.ascontiguousarray(heights, dtype="<f4").tobytes()
    sha = _sha256_bytes(data)
    _replace(out / "terrain" / f"{tile}.f32", data)

    src_name = src_sidecar["source"]
    tile_source = (
        {
            "dataset": ALTI_DATASET,
            "edition": alti_meta["edition"],
            "tile_sha256": alti_meta["tiles"][tile]["sha256"],
        }
        if src_name == ALTI_DATASET and tile in alti_meta["tiles"]
        else {"dataset": REGIO, "edition": regio_meta["edition"] if regio_meta else ""}
    )
    e_km, n_km = _parse_tile(tile)
    return {
        "columns": int(heights.shape[1]),
        "e_km": e_km,
        "file": f"terrain/{tile}.f32",
        "lv95_box": _box_dict(_tile_box(tile)),
        "n_km": n_km,
        "rows": int(heights.shape[0]),
        "sha256": sha,
        "source": tile_source,
        "spacing_m": float(spacing),
        "tier": tier,
        "tile": tile,
    }


def _derive_photo_tier_task(task: tuple) -> dict:
    tile, tier, src_str, out_str, world_sha256, expected_entry_shas = task
    src = Path(src_str)
    out = Path(out_str)
    jpg_bytes_02, pixels_02, src_sidecar = _read_source_photo_tile(
        src,
        tile,
        expected_world_sha256=world_sha256,
        expected_entry_sha256=expected_entry_shas,
    )
    if tier == "valley":
        pixels = pixels_02
        jpg_bytes = jpg_bytes_02
        cell = VALLEY_PHOTO_CELL_M
        pixels_sha = src_sidecar["pixels_sha256"]
    else:
        pixels = downsample_photo_1m(pixels_02)
        jpg_bytes = photo.encode_jpeg(pixels)
        cell = OUTER_PHOTO_CELL_M
        pixels_sha = _sha256_bytes(np.ascontiguousarray(pixels).tobytes())
    del pixels_02

    sha = _sha256_bytes(jpg_bytes)
    dest = out / "photo" / f"{tile}.jpg"
    _replace(dest, jpg_bytes)
    _replace(dest.with_name(dest.name + ".import"), photo.KEEP_IMPORT)
    e_km, n_km = _parse_tile(tile)
    return {
        "cell_m": float(cell),
        "columns": int(pixels.shape[1]),
        "e_km": e_km,
        "file": f"photo/{tile}.jpg",
        "lv95_box": _box_dict(_tile_box(tile)),
        "n_km": n_km,
        "pixels_sha256": pixels_sha,
        "rows": int(pixels.shape[0]),
        "sha256": sha,
        "source": src_sidecar["source"],
        "tier": tier,
        "tile": tile,
    }


def _derive_surfaces_tier_task(task: tuple) -> dict:
    tile, tier, src_str, out_str, world_sha256, expected_tlm_entry_sha = task
    src = Path(src_str)
    out = Path(out_str)
    classes_02, flow_20, src_sidecar = source_surfaces.read_tile_surfaces(src, tile)
    if src_sidecar.get("world_sha256") != world_sha256:
        raise DeriveError(
            f"source surfaces tile {tile}: built for world {src_sidecar.get('world_sha256')}, "
            f"expected {world_sha256}"
        )
    _check_sidecar_entry_sha256(f"source surfaces tile {tile}", src_sidecar, expected_tlm_entry_sha)
    if tier == "valley":
        classes = classes_02
        classes_png = _read_verified_bytes(
            src / "surfaces" / f"{tile}_classes.png",
            src_sidecar["classes_sha256"],
            "source surfaces classes PNG",
        )
        cell = VALLEY_SURFACE_CELL_M
        classes_pixels_sha = src_sidecar["classes_pixels_sha256"]
    else:
        classes = downsample_surfaces_1m(classes_02)
        classes_png = surfaces.png_l8(classes, surfaces.MAX_CLASS, what="classes")
        cell = OUTER_SURFACE_CELL_M
        classes_pixels_sha = _sha256_bytes(np.ascontiguousarray(classes).tobytes())
    flow_png = _read_verified_bytes(
        src / "surfaces" / f"{tile}_flow.png",
        src_sidecar["flow_sha256"],
        "source surfaces flow PNG",
    )

    classes_dest = out / "surfaces" / f"{tile}_classes.png"
    flow_dest = out / "surfaces" / f"{tile}_flow.png"
    _replace(classes_dest, classes_png)
    _replace(classes_dest.with_name(classes_dest.name + ".import"), surfaces.KEEP)
    _replace(flow_dest, flow_png)
    _replace(flow_dest.with_name(flow_dest.name + ".import"), surfaces.KEEP)
    e_km, n_km = _parse_tile(tile)
    return {
        "cell_m": float(cell),
        "classes_file": f"surfaces/{tile}_classes.png",
        "classes_pixels_sha256": classes_pixels_sha,
        "classes_sha256": _sha256_bytes(classes_png),
        "columns": int(classes.shape[1]),
        "e_km": e_km,
        "flow_cell_m": float(SURFACE_FLOW_CELL_M),
        "flow_columns": int(flow_20.shape[1]),
        "flow_file": f"surfaces/{tile}_flow.png",
        "flow_pixels_sha256": src_sidecar["flow_pixels_sha256"],
        "flow_rows": int(flow_20.shape[0]),
        "flow_sha256": _sha256_bytes(flow_png),
        "lv95_box": _box_dict(_tile_box(tile)),
        "n_km": n_km,
        "rows": int(classes.shape[0]),
        "tier": tier,
        "tile": tile,
    }


def _derive_shadows_tier_task(task: tuple) -> dict:
    tile, tier, src_str, out_str, world_sha256, expected_surface_entry_sha = task
    src = Path(src_str)
    out = Path(out_str)
    mask_05, src_sidecar = source_shadows.read_source_shadow_tile(src, tile)
    if src_sidecar.get("world_sha256") != world_sha256:
        raise DeriveError(
            f"source shadow tile {tile}: built for world {src_sidecar.get('world_sha256')}, "
            f"expected {world_sha256}"
        )
    _check_sidecar_entry_sha256(
        f"source shadow tile {tile}", src_sidecar, expected_surface_entry_sha
    )
    if tier == "valley":
        mask = mask_05
        png_bytes = _read_verified_bytes(
            src / "shadows" / f"{tile}.png",
            src_sidecar["sha256"],
            "source shadow PNG",
        )
        cell = VALLEY_SHADOW_CELL_M
        pixels_sha = src_sidecar["pixels_sha256"]
    else:
        mask = downsample_shadows_2m(mask_05)
        png_bytes = surfaces.png_l8(mask, 255, what="shadows")
        cell = OUTER_SHADOW_CELL_M
        pixels_sha = _sha256_bytes(np.ascontiguousarray(mask).tobytes())

    dest = out / "shadows" / f"{tile}.png"
    _replace(dest, png_bytes)
    _replace(dest.with_name(dest.name + ".import"), shadows.KEEP)
    e_km, n_km = _parse_tile(tile)
    return {
        "cell_m": float(cell),
        "columns": int(mask.shape[1]),
        "e_km": e_km,
        "file": f"shadows/{tile}.png",
        "lv95_box": _box_dict(_tile_box(tile)),
        "n_km": n_km,
        "pixels_sha256": pixels_sha,
        "rows": int(mask.shape[0]),
        "sha256": _sha256_bytes(png_bytes),
        "source": src_sidecar["source"],
        "tier": tier,
        "tile": tile,
    }


def _run_parallel_or_serial(fn, tasks: list[tuple], workers: int) -> list[dict]:
    if not tasks:
        return []
    if workers == 1 or len(tasks) == 1:
        return [fn(t) for t in tasks]
    ctx = multiprocessing.get_context("spawn")
    with ProcessPoolExecutor(max_workers=min(workers, len(tasks)), mp_context=ctx) as pool:
        return list(pool.map(fn, tasks))


def _resolve_municipality_tiles(
    datasets: dict,
    lock: dict,
    raw_root: Path,
    tiles: Iterable[str] | None,
) -> list[str]:
    if tiles is not None:
        resolved = sorted({_parse_tile(t): t for t in tiles}.values(), key=_tile_sort_key)
        if not resolved:
            raise DeriveError("municipality tiles list must not be empty")
        return resolved

    b_cfg = dataset_of(datasets, BOUNDARIES)
    edition = edition_of(datasets, BOUNDARIES)
    locked = lock.get("datasets", {}).get(BOUNDARIES)
    if not isinstance(locked, dict):
        raise DeriveError(
            "the lock has no 'swissboundaries3d' entry; run `python -m mattini lock boundaries`"
        )
    raw_dir = raw_root / BOUNDARIES / edition
    prov = _read_json(raw_dir / PROVENANCE, "swissboundaries3d provenance.json")
    if prov.get("sha256") != locked.get("sha256") or prov.get("file") != locked.get("file"):
        raise DeriveError(f"{raw_dir / PROVENANCE}: provenance does not match lock")
    gdb_path = raw_dir / locked["file"]
    if not gdb_path.is_file():
        raise DeriveError(f"{gdb_path}: missing swissBOUNDARIES3D archive")
    with gdb_path.open("rb") as gdb_file:
        actual_sha = hashlib.file_digest(gdb_file, "sha256").hexdigest()
    if actual_sha != locked["sha256"]:
        raise DeriveError(
            f"{gdb_path}: SHA-256 {actual_sha} does not match lock {locked['sha256']}"
        )
    if prov.get("collection") != b_cfg.get("collection"):
        raise DeriveError(f"{raw_dir / PROVENANCE}: collection mismatch")
    boundary = boundaries.read_municipality_boundary(gdb_path, boundaries.ZERMATT_BFS)
    return boundaries.touching_tiles(boundary)


def _derive_municipality_surroundings(
    world: World,
    datasets: dict,
    lock: dict,
    shadows_config: dict,
    raw_root: Path,
    out_dir: Path,
    *,
    cut_tiles: list[str],
    surroundings_box: IntBox,
    sentinel_input: farcolour.SentinelInput,
    world_sha256: str,
    say: Progress,
) -> dict:
    """Derive 60 x 50 km 50 m heights, 10 m Sentinel-filled colour, and 10 m far capture shadows."""
    e_min, e_max, n_min, n_max = surroundings_box
    spacing = SURROUNDINGS_SPACING_M
    cell = SURROUNDINGS_COLOUR_CELL_M
    shd_cell = SURROUNDINGS_SHADOWS_CELL_M
    if (e_max - e_min) % spacing or (n_max - n_min) % spacing:
        raise DeriveError(f"surroundings_box {surroundings_box} not divisible by {spacing} m")
    if (e_max - e_min) % cell or (n_max - n_min) % cell:
        raise DeriveError(f"surroundings_box {surroundings_box} not divisible by {cell} m")

    h_cols = (e_max - e_min) // spacing + 1
    h_rows = (n_max - n_min) // spacing + 1
    c_cols = (e_max - e_min) // cell
    c_rows = (n_max - n_min) // cell

    regio_cfg = surroundings.regio_config(datasets, lambda msg: DeriveError(msg))
    regio_res = int(regio_cfg["resolution_m"])
    if regio_res != cell:
        raise DeriveError(f"swissaltiregio resolution_m must be {cell}, found {regio_res}")
    regio_entry = lock["datasets"][REGIO]
    regio_locked = regio_entry["tiles"]
    regio_dir = raw_root / REGIO / regio_cfg["edition"]

    half_s = spacing / 2.0
    r_east = _regio_corners_km(e_min - half_s, e_max + half_s, REGIO_ORIGIN_M[0])
    r_north = _regio_corners_km(n_min - half_s, n_max + half_s, REGIO_ORIGIN_M[1])
    needed_regio = [f"{e:04d}-{n:04d}" for e in r_east for n in r_north]
    missing_regio = [t for t in needed_regio if t not in regio_locked]
    if missing_regio:
        raise DeriveError(
            f"lock swissaltiregio is missing {len(missing_regio)} tiles for surroundings "
            f"(first: {missing_regio[0]}); `{SURROUNDINGS_DOWNLOAD_REGIO_CMD}`"
        )
    regio_listed = surroundings.regio_provenance_tiles(
        regio_dir / PROVENANCE, regio_cfg, sorted(regio_locked), regio_locked
    )

    sums_50 = np.zeros((h_rows, h_cols), dtype=np.int64)
    counts_50 = np.zeros((h_rows, h_cols), dtype=np.int64)
    cents_10 = np.zeros((c_rows, c_cols), dtype=np.int64)
    found_10 = np.zeros((c_rows, c_cols), dtype=bool)

    say(f"reading {len(needed_regio)} swissaltiregio tiles for {surroundings_box} surroundings")
    for rtile in needed_regio:
        path = regio_dir / regio_listed[rtile]["file"]
        raw = surroundings.regio_tile_bytes(path, rtile)
        actual = _sha256_bytes(raw)
        if actual != regio_locked[rtile]["sha256"]:
            raise DeriveError(
                f"swissaltiregio tile {rtile}: {path} has SHA-256 {actual}, "
                f"expected {regio_locked[rtile]['sha256']}"
            )
        x, y, cents = surroundings.regio_tile_samples(
            data=raw, tile=rtile, path=path, resolution=regio_res
        )
        del raw
        # 50 m half-open square accumulation
        col50 = (2 * (x - e_min) + spacing) // (2 * spacing)
        row50 = (2 * (n_max - y) + spacing - 1) // (2 * spacing)
        in50 = (col50 >= 0) & (col50 < h_cols) & (row50 >= 0) & (row50 < h_rows)
        np.add.at(sums_50, (row50[in50], col50[in50]), cents[in50])
        np.add.at(counts_50, (row50[in50], col50[in50]), 1)
        # 10 m pixel-centre accumulation
        col10, off_x = np.divmod(2 * (x - e_min) - cell, 2 * cell)
        row10, off_y = np.divmod(2 * (n_max - y) - cell, 2 * cell)
        on10 = (
            (off_x == 0)
            & (off_y == 0)
            & (col10 >= 0)
            & (col10 < c_cols)
            & (row10 >= 0)
            & (row10 < c_rows)
        )
        cents_10[row10[on10], col10[on10]] = cents[on10]
        found_10[row10[on10], col10[on10]] = True

    cut_mask = cutout_mask_for_tiles(surroundings_box, spacing, cut_tiles)
    missing_h = np.argwhere((counts_50 == 0) & ~cut_mask)
    if len(missing_h):
        r, c = (int(v) for v in missing_h[0])
        raise DeriveError(
            f"surroundings vertex ({r}, {c}) at LV95 ({e_min + c * spacing}, "
            f"{n_max - r * spacing}) has no swissaltiregio sample"
        )
    missing_10 = np.argwhere(~found_10)
    if len(missing_10):
        r, c = (int(v) for v in missing_10[0])
        raise DeriveError(f"surroundings 10 m cell ({r}, {c}) has no swissaltiregio sample")

    mean_50 = sums_50 / (100.0 * np.maximum(counts_50, 1))
    heights_50 = (mean_50 - float(world.height_offset)).astype("<f4")
    heights_50.view("<u4")[cut_mask] = surroundings.NAN_BITS
    heights_bytes = heights_50.tobytes()
    del sums_50, counts_50, mean_50, heights_50

    # Far colour: swissimage_far 2 m -> 10 m + Sentinel-2 Italian fill + 100 m band fallback on nodata
    far_cfg = dataset_of(datasets, FARPHOTO)
    far_entry = lock["datasets"][FARPHOTO]
    far_locked = far_entry["tiles"]
    far_absent = set(far_entry.get("absent", ()))
    far_dir = raw_root / FARPHOTO / far_cfg["edition"]
    far_res = int(far_cfg["resolution_m"])
    per_cell = TILE_M // cell  # 100

    needed_far_cells = _km_cells(*surroundings_box)
    missing_far = [c for c in needed_far_cells if c not in far_locked and c not in far_absent]
    if missing_far:
        raise DeriveError(
            f"lock swissimage_far neither pins nor marks absent {len(missing_far)} cells "
            f"(first: {missing_far[0]})"
        )
    present_far_cells = [c for c in needed_far_cells if c in far_locked]
    absent_far_cells = [c for c in needed_far_cells if c in far_absent]
    if present_far_cells:
        _check_far_provenance_subset(far_dir / PROVENANCE, far_cfg, far_entry, present_far_cells)

    pixels = np.zeros((c_rows, c_cols, 3), dtype=np.uint8)
    covered = np.zeros((c_rows, c_cols), dtype=bool)
    say(f"reading {len(present_far_cells)} swissimage_far tiles for {c_cols} x {c_rows} far colour")
    for ftile in present_far_cells:
        path = far_dir / far_locked[ftile]["file"]
        raw = path.read_bytes()
        actual = _sha256_bytes(raw)
        if actual != far_locked[ftile]["sha256"]:
            raise DeriveError(
                f"swissimage_far tile {ftile}: SHA-256 {actual} does not match lock "
                f"{far_locked[ftile]['sha256']}"
            )
        try:
            with MemoryFile(raw) as mem, mem.open() as ds:
                west, north = farcolour._check_tile(ds, ftile, path, far_res)
                data = ds.read()
        except (RasterioError, farcolour.FarColourError) as exc:
            raise DeriveError(f"swissimage_far tile {ftile}: {exc}") from exc
        del raw
        means = farcolour._block_means(np.ascontiguousarray(data.transpose(1, 2, 0)), per_cell)
        del data
        farcolour._place(pixels, covered, means, (n_max - north) // cell, (west - e_min) // cell)

    sentinel_mosaic: sentinel.SentinelMosaic | None = None
    sentinel_attribution: str | None = None
    if sentinel_input is True:
        s_cfg = sentinel.check_sentinel_config(datasets, fail=DeriveError)
        sentinel_attribution = s_cfg["attribution"]
        if np.any(~covered):
            sentinel_mosaic = sentinel.load_sentinel_mosaic(
                datasets, lock, raw_root, surroundings_box, cell, progress=say
            )
    elif sentinel_input is not None and sentinel_input is not False:
        if isinstance(sentinel_input, sentinel.SentinelMosaic):
            sentinel_mosaic = sentinel_input
        elif isinstance(sentinel_input, tuple) and len(sentinel_input) == 2:
            sentinel_mosaic = sentinel.SentinelMosaic(
                pixels=sentinel_input[0], valid=sentinel_input[1]
            )
        else:
            raise DeriveError(f"unsupported sentinel argument: {sentinel_input!r}")
        sentinel_attribution = sentinel_mosaic.attribution

    if sentinel_mosaic is not None:
        has_colour = farcolour.fill_with_sentinel(
            pixels,
            covered,
            cents_10,
            SURROUNDINGS_BAND_M,
            sentinel_mosaic.pixels,
            sentinel_mosaic.valid,
            say=say,
        )
    else:
        farcolour._fill(pixels, covered, cents_10, SURROUNDINGS_BAND_M)
        has_colour = covered

    total_px = c_rows * c_cols
    band_filled = total_px - int(np.count_nonzero(has_colour))
    sentinel_filled = int(np.count_nonzero(has_colour & ~covered))
    colour_pixels_sha = _sha256_bytes(np.ascontiguousarray(pixels).tobytes())
    colour_jpg = photo.encode_jpeg(pixels)
    del pixels

    # Far capture shadows over 60 x 50 km at 10 m, zeroed on absent cells
    say(f"computing {c_cols} x {c_rows} far capture shadows at {shd_cell} m")
    sun = shadows_config["sun"]
    threshold_m = float(shadows_config["threshold_m"])
    far_heights_m = cents_10 / 100.0
    del cents_10, found_10
    far_shadow_mask = far_capture_shadows(
        far_heights_m,
        surroundings_box,
        shd_cell,
        absent_far_cells,
        sun["azimuth_grid_deg"],
        sun["elevation_deg"],
        threshold_m,
    )
    del far_heights_m
    far_shadow_pixels_sha = _sha256_bytes(np.ascontiguousarray(far_shadow_mask).tobytes())
    far_shadow_png = shadows.png_mask(far_shadow_mask)
    del far_shadow_mask

    sur_dir = out_dir / "surroundings"
    sur_dir.mkdir(parents=True, exist_ok=True)

    _replace(sur_dir / "municipality.f32", heights_bytes)
    colour_jpg_path = sur_dir / "municipality_colour.jpg"
    _replace(colour_jpg_path, colour_jpg)
    _replace(colour_jpg_path.with_name(colour_jpg_path.name + ".import"), photo.KEEP_IMPORT)
    shadow_png_path = sur_dir / "municipality_shadows.png"
    _replace(shadow_png_path, far_shadow_png)
    _replace(shadow_png_path.with_name(shadow_png_path.name + ".import"), shadows.KEEP)

    cut_box = _union_tile_box(cut_tiles)
    heights_block = {
        "area": "municipality",
        "columns": h_cols,
        "cut_box": _box_dict(cut_box),
        "cut_tiles": list(cut_tiles),
        "file": "surroundings/municipality.f32",
        "format": surroundings.FORMAT,
        "lv95_box": _box_dict(surroundings_box),
        "rows": h_rows,
        "sha256": _sha256_bytes(heights_bytes),
        "source": {
            "attribution": regio_cfg["attribution"],
            "collection": regio_cfg["collection"],
            "dataset": REGIO,
            "edition": regio_cfg["edition"],
            "entry_sha256": entry_sha256(regio_entry),
        },
        "spacing_m": float(spacing),
        "world_sha256": world_sha256,
    }
    colour_attribution = (
        f"{far_cfg['attribution']}; {sentinel_attribution}"
        if sentinel_attribution and sentinel_filled > 0
        else far_cfg["attribution"]
    )
    colour_block = {
        "colour_cell_m": float(cell),
        "colour_columns": c_cols,
        "colour_file": "surroundings/municipality_colour.jpg",
        "colour_format": farcolour.FORMAT,
        "colour_pixels_sha256": colour_pixels_sha,
        "colour_rows": c_rows,
        "colour_sha256": _sha256_bytes(colour_jpg),
        "colour_source": {
            "attribution": colour_attribution,
            "collection": far_cfg["collection"],
            "dataset": FARPHOTO,
            "edition": far_cfg["edition"],
        },
        "filled_fraction": band_filled / total_px,
        "sentinel_filled_fraction": sentinel_filled / total_px,
    }
    shadows_block = {
        "area": "municipality",
        "cell_m": float(shd_cell),
        "columns": c_cols,
        "file": "surroundings/municipality_shadows.png",
        "format": shadows.FORMAT,
        "lv95_box": _box_dict(surroundings_box),
        "pixels_sha256": far_shadow_pixels_sha,
        "rows": c_rows,
        "sha256": _sha256_bytes(far_shadow_png),
        "source": {
            "heights": heights_block["source"],
            "photo": colour_block["colour_source"],
        },
        "sun": dict(sun),
        "threshold_m": threshold_m,
        "world_sha256": world_sha256,
    }

    _replace(sur_dir / "municipality.json", _json_bytes(heights_block))
    _replace(sur_dir / "municipality_colour.json", _json_bytes(colour_block))
    _replace(sur_dir / "municipality_shadows.json", _json_bytes(shadows_block))
    _cleanup_parts(sur_dir)

    return {
        "colour": colour_block,
        "heights": heights_block,
        "shadows": shadows_block,
    }


def _check_far_provenance_subset(
    path: Path, far_cfg: dict, far_entry: dict, needed_tiles: list[str]
) -> None:
    prov = _read_json(path, "swissimage_far provenance.json")
    for key in ("dataset", "collection", "edition", "resolution_m"):
        wanted = FARPHOTO if key == "dataset" else far_cfg[key]
        if prov.get(key) != wanted:
            raise DeriveError(f"{path}: lists {key} {prov.get(key)!r}, expected {wanted!r}")
    entries = prov.get("tiles")
    if not isinstance(entries, list):
        raise DeriveError(f"{path}: 'tiles' must be a list")
    by_tile = {item.get("tile"): item for item in entries if isinstance(item, dict)}
    for tile in needed_tiles:
        item = by_tile.get(tile)
        if item is None:
            raise DeriveError(f"{path}: missing tile {tile!r}")
        pinned = far_entry["tiles"][tile]
        if item.get("file") != pinned["file"] or item.get("sha256") != pinned["sha256"]:
            raise DeriveError(f"{path}: tile {tile} does not match lock")


def derive_municipality(
    world: World,
    datasets: dict,
    lock: dict,
    source_root: Path | str = DEFAULT_SOURCE_ROOT,
    raw_root: Path | str = DEFAULT_RAW_ROOT,
    out_dir: Path | str = DEFAULT_OUT,
    *,
    tiles: Iterable[str] | None = None,
    valley_tiles: Iterable[str] | None = None,
    shadows_config: dict | None = None,
    sentinel_input: farcolour.SentinelInput = True,
    surroundings_box: IntBox = MUNICIPALITY_SURROUNDINGS_BOX,
    workers: int | None = None,
    progress: Progress | None = None,
) -> dict:
    """Derive Stage 2 mixed-res `municipality` assets and write `municipality_derived.json`."""
    say = progress or (lambda _msg: None)
    resolved_workers = _resolve_workers(workers)
    world_sha256 = _validate_world(world)
    src = Path(source_root)
    raw = Path(raw_root)
    out = Path(out_dir)

    shd_cfg = (
        shadows.load_shadows_config(shadows.SHADOWS_CONFIG_PATH)
        if shadows_config is None
        else shadows_config
    )
    all_tiles = _resolve_municipality_tiles(datasets, lock, raw, tiles)
    valley_set = set(valley_tiles if valley_tiles is not None else boundaries.VALLEY_FLOOR_TILES)
    valley_list = [t for t in all_tiles if t in valley_set]
    outer_list = [t for t in all_tiles if t not in valley_set]
    tier_of = {t: ("valley" if t in valley_set else "outer") for t in all_tiles}
    full_box = _union_tile_box(all_tiles)
    grid_index = _grid_index_meta(all_tiles)

    terrain_entry_shas = _terrain_entry_shas(lock)
    photo_entry_shas = _photo_entry_shas(lock)
    tlm_entry_sha = _dataset_entry_sha(lock, TLM)
    surface_entry_sha = _dataset_entry_sha(lock, SURFACE)

    alti_meta = {
        "edition": edition_of(datasets, ALTI_DATASET),
        "tiles": lock["datasets"][ALTI_DATASET]["tiles"],
    }
    regio_meta = (
        {"edition": edition_of(datasets, REGIO)} if REGIO in lock.get("datasets", {}) else None
    )

    say(
        f"deriving municipality terrain ({len(valley_list)} valley @ 0.5m, "
        f"{len(outer_list)} outer @ 2.0m)"
    )
    terrain_tasks = [
        (t, tier_of[t], str(src), str(out), world_sha256, terrain_entry_shas, alti_meta, regio_meta)
        for t in all_tiles
    ]
    terrain_entries = _run_parallel_or_serial(
        _derive_terrain_tier_task, terrain_tasks, resolved_workers
    )
    terrain_block = {
        "area": "municipality",
        "format": "float32-le",
        "grid_index": grid_index,
        "lv95_box": _box_dict(full_box),
        "tiers": {
            "outer": {
                "columns": OUTER_TERRAIN_SIDE,
                "rows": OUTER_TERRAIN_SIDE,
                "spacing_m": OUTER_TERRAIN_SPACING_M,
                "tiles": outer_list,
            },
            "valley": {
                "columns": VALLEY_TERRAIN_SIDE,
                "rows": VALLEY_TERRAIN_SIDE,
                "spacing_m": VALLEY_TERRAIN_SPACING_M,
                "tiles": valley_list,
            },
        },
        "tiles": terrain_entries,
        "world_sha256": world_sha256,
    }
    _replace(out / "terrain" / "municipality.json", _json_bytes(terrain_block))
    _cleanup_parts(out / "terrain")

    say(f"deriving municipality photos ({len(all_tiles)} tiles)")
    photo_tasks = [
        (t, tier_of[t], str(src), str(out), world_sha256, photo_entry_shas) for t in all_tiles
    ]
    photo_entries = _run_parallel_or_serial(_derive_photo_tier_task, photo_tasks, resolved_workers)
    photo_block = {
        "area": "municipality",
        "format": photo.FORMAT,
        "grid_index": grid_index,
        "jpeg": dict(photo.JPEG_SETTINGS),
        "lv95_box": _box_dict(full_box),
        "tiers": {
            "outer": {
                "cell_m": OUTER_PHOTO_CELL_M,
                "columns": OUTER_PHOTO_SIDE,
                "rows": OUTER_PHOTO_SIDE,
                "tiles": outer_list,
            },
            "valley": {
                "cell_m": VALLEY_PHOTO_CELL_M,
                "columns": VALLEY_PHOTO_SIDE,
                "rows": VALLEY_PHOTO_SIDE,
                "tiles": valley_list,
            },
        },
        "tiles": photo_entries,
        "world_sha256": world_sha256,
    }
    _replace(out / "photo" / "municipality.json", _json_bytes(photo_block))
    _cleanup_parts(out / "photo")

    say(f"deriving municipality surfaces ({len(all_tiles)} tiles)")
    surface_tasks = [
        (t, tier_of[t], str(src), str(out), world_sha256, tlm_entry_sha) for t in all_tiles
    ]
    surface_entries = _run_parallel_or_serial(
        _derive_surfaces_tier_task, surface_tasks, resolved_workers
    )
    surfaces_block = {
        "area": "municipality",
        "classes": dict(surfaces.CLASSES),
        "flow_cell_m": float(SURFACE_FLOW_CELL_M),
        "flow_encoding": surfaces.FLOW_ENCODING,
        "format": surfaces.FORMAT,
        "grid_index": grid_index,
        "lv95_box": _box_dict(full_box),
        "source": _surface_tile_source(datasets, lock),
        "tiers": {
            "outer": {
                "cell_m": OUTER_SURFACE_CELL_M,
                "columns": OUTER_SURFACE_SIDE,
                "flow_cell_m": SURFACE_FLOW_CELL_M,
                "flow_columns": SURFACE_FLOW_SIDE,
                "flow_rows": SURFACE_FLOW_SIDE,
                "rows": OUTER_SURFACE_SIDE,
                "tiles": outer_list,
            },
            "valley": {
                "cell_m": VALLEY_SURFACE_CELL_M,
                "columns": VALLEY_SURFACE_SIDE,
                "flow_cell_m": SURFACE_FLOW_CELL_M,
                "flow_columns": SURFACE_FLOW_SIDE,
                "flow_rows": SURFACE_FLOW_SIDE,
                "rows": VALLEY_SURFACE_SIDE,
                "tiles": valley_list,
            },
        },
        "tiles": surface_entries,
        "world_sha256": world_sha256,
    }
    _replace(out / "surfaces" / "municipality.json", _json_bytes(surfaces_block))
    _cleanup_parts(out / "surfaces")

    say(f"deriving municipality shadows ({len(all_tiles)} tiles)")
    shadow_tasks = [
        (t, tier_of[t], str(src), str(out), world_sha256, surface_entry_sha) for t in all_tiles
    ]
    shadow_entries = _run_parallel_or_serial(
        _derive_shadows_tier_task, shadow_tasks, resolved_workers
    )
    shadows_block = {
        "area": "municipality",
        "format": shadows.FORMAT,
        "grid_index": grid_index,
        "lv95_box": _box_dict(full_box),
        "sun": dict(shd_cfg["sun"]),
        "tiers": {
            "outer": {
                "cell_m": OUTER_SHADOW_CELL_M,
                "columns": OUTER_SHADOW_SIDE,
                "rows": OUTER_SHADOW_SIDE,
                "tiles": outer_list,
            },
            "valley": {
                "cell_m": VALLEY_SHADOW_CELL_M,
                "columns": VALLEY_SHADOW_SIDE,
                "rows": VALLEY_SHADOW_SIDE,
                "tiles": valley_list,
            },
        },
        "tiles": shadow_entries,
        "world_sha256": world_sha256,
    }
    _replace(out / "shadows" / "municipality.json", _json_bytes(shadows_block))
    _cleanup_parts(out / "shadows")

    # Buildings & roofs (skip empty chunks cleanly)
    say("deriving municipality buildings and roofs")
    buildings_block, _roofs_block = _derive_municipality_buildings_and_roofs(
        datasets, lock, src, out, full_box, all_tiles, world_sha256
    )

    # Bridges (skip empty tiles cleanly)
    say("deriving municipality bridges")
    bridges_block = _derive_municipality_bridges(
        datasets, lock, src, out, full_box, all_tiles, world_sha256
    )

    # Infrastructure (skip empty chunks cleanly, keep all counts & landmarks)
    say("deriving municipality infrastructure")
    infrastructure_block = _derive_municipality_infrastructure(
        datasets, lock, src, out, full_box, all_tiles, world_sha256
    )

    # 60 x 50 km Surroundings (50 m heights with tile cutout, 10 m Sentinel colour, 10 m far shadows)
    sur_blocks = _derive_municipality_surroundings(
        world,
        datasets,
        lock,
        shd_cfg,
        raw,
        out,
        cut_tiles=all_tiles,
        surroundings_box=surroundings_box,
        sentinel_input=sentinel_input,
        world_sha256=world_sha256,
        say=say,
    )

    # Build deterministic file SHA-256 inventory and summary
    files = _collect_file_sha256s(
        terrain_entries=terrain_entries,
        photo_entries=photo_entries,
        surface_entries=surface_entries,
        shadow_entries=shadow_entries,
        buildings_block=buildings_block,
        bridges_block=bridges_block,
        infrastructure_block=infrastructure_block,
        sur_blocks=sur_blocks,
        out=out,
    )
    summary = {
        "area": "municipality",
        "files": files,
        "grid_index": grid_index,
        "lv95_box": _box_dict(full_box),
        "outer_tiles": outer_list,
        "schema": DERIVED_SCHEMA,
        "subsystems": {
            "bridges": "bridges/municipality.json",
            "buildings": "buildings/municipality.json",
            "infrastructure": "infrastructure/municipality.json",
            "photo": "photo/municipality.json",
            "roofs": "roofs/municipality.json",
            "shadows": "shadows/municipality.json",
            "surfaces": "surfaces/municipality.json",
            "surroundings_colour": "surroundings/municipality_colour.json",
            "surroundings_heights": "surroundings/municipality.json",
            "surroundings_shadows": "surroundings/municipality_shadows.json",
            "terrain": "terrain/municipality.json",
        },
        "target": "municipality",
        "tiers": tier_of,
        "tiles": all_tiles,
        "valley_tiles": valley_list,
        "world_sha256": world_sha256,
    }
    _replace(out / DERIVED_SUMMARY_FILE, _json_bytes(summary))
    return summary


def _derive_municipality_buildings_and_roofs(
    datasets: dict,
    lock: dict,
    src: Path,
    out: Path,
    full_box: tuple[float, float, float, float],
    all_tiles: list[str],
    world_sha256: str,
) -> tuple[dict, dict]:
    b_cfg = dataset_of(datasets, BUILDINGS)
    p_cfg = dataset_of(datasets, PHOTO_DATASET)
    locked_sheets = lock["datasets"][BUILDINGS]["sheets"]
    locked_photo = lock["datasets"][PHOTO_DATASET]["tiles"]

    b_chunks: list[dict] = []
    r_chunks: list[dict] = []
    used_sheets: set[str] = set()
    used_photo_tiles: set[str] = set()

    buildings_dir = out / "buildings"
    buildings_dir.mkdir(parents=True, exist_ok=True)

    buildings_entry_sha = _dataset_entry_sha(lock, BUILDINGS)
    roofs_entry_shas = _roofs_entry_shas(lock)
    for tile in sorted(all_tiles):
        b_sidecar, b_data = source_buildings.read_source_tile(src, tile)
        if b_sidecar.get("world_sha256") != world_sha256:
            raise DeriveError(
                f"source building tile {tile}: built for world {b_sidecar.get('world_sha256')}, "
                f"expected {world_sha256}"
            )
        _check_sidecar_entry_sha256(f"source building tile {tile}", b_sidecar, buildings_entry_sha)
        r_doc = _read_source_roofs_tile(
            src,
            tile,
            expected_world_sha256=world_sha256,
            expected_entry_sha256=roofs_entry_shas,
        )
        if b_sidecar["building_count"] == 0:
            if r_doc["buildings"]:
                raise DeriveError(f"tile {tile}: roofs present with zero buildings")
            continue

        _replace(buildings_dir / f"{tile}.bin", b_data)
        b_chunks.append(
            {
                "buildings": b_sidecar["building_count"],
                "file": f"buildings/{tile}.bin",
                "sha256": _sha256_bytes(b_data),
                "tile": tile,
                "triangles": b_sidecar["triangle_count"],
                "vertices": b_sidecar["vertex_count"],
            }
        )
        r_chunks.append({"buildings": r_doc["buildings"], "tile": tile})
        used_sheets.update(b_sidecar.get("sheets", ()))
        for pt in r_doc["source"]["photo"].get("tiles", ()):
            used_photo_tiles.add(pt["tile"])

    sorted_sheets = sorted(s for s in used_sheets if s in locked_sheets)
    sorted_photo_tiles = sorted(
        (t for t in used_photo_tiles if t in locked_photo), key=_tile_sort_key
    )
    b_source = {
        "attribution": b_cfg["attribution"],
        "collection": b_cfg["collection"],
        "dataset": BUILDINGS,
        "edition": edition_of(datasets, BUILDINGS),
        "sheets": [{"sha256": locked_sheets[s]["sha256"], "sheet": s} for s in sorted_sheets],
    }
    p_source = {
        "attribution": p_cfg["attribution"],
        "collection": p_cfg["collection"],
        "dataset": PHOTO_DATASET,
        "edition": edition_of(datasets, PHOTO_DATASET),
        "resolution_m": p_cfg["resolution_m"],
        "tiles": [{"sha256": locked_photo[t]["sha256"], "tile": t} for t in sorted_photo_tiles],
    }
    b_block = {
        "area": "municipality",
        "chunks": b_chunks,
        "format": buildings.FORMAT,
        "lv95_box": _box_dict(full_box),
        "source": b_source,
        "world_sha256": world_sha256,
    }
    r_block = {
        "area": "municipality",
        "chunks": r_chunks,
        "format": roofs.FORMAT,
        "lv95_box": _box_dict(full_box),
        "source": {"buildings": b_source, "photo": p_source},
        "world_sha256": world_sha256,
    }
    _replace(buildings_dir / "municipality.json", _json_bytes(b_block))
    _cleanup_parts(buildings_dir)
    _replace(out / "roofs" / "municipality.json", _json_bytes(r_block))
    _cleanup_parts(out / "roofs")
    return b_block, r_block


def _derive_municipality_bridges(
    datasets: dict,
    lock: dict,
    src: Path,
    out: Path,
    full_box: tuple[float, float, float, float],
    all_tiles: list[str],
    world_sha256: str,
) -> dict:
    bridges_dir = out / "bridges"
    bridges_dir.mkdir(parents=True, exist_ok=True)
    chunks: list[dict] = []
    bridges_entry_sha = _bridges_entry_sha(lock)
    for tile in sorted(all_tiles):
        data, sidecar = _read_source_bridges_tile(
            src,
            tile,
            expected_world_sha256=world_sha256,
            expected_entry_sha256=bridges_entry_sha,
        )
        if data is None or sidecar["bridges"] == 0:
            continue
        _replace(bridges_dir / f"{tile}.bin", data)
        chunks.append(
            {
                "bridges": sidecar["bridges"],
                "file": f"bridges/{tile}.bin",
                "sha256": sidecar["sha256"],
                "tile": tile,
                "triangles": sidecar["triangles"],
                "vertices": sidecar["vertices"],
            }
        )
    source = bridges._tlm_source(datasets, lock["datasets"][TLM])
    block = {
        "area": "municipality",
        "chunks": chunks,
        "format": bridges.FORMAT,
        "lv95_box": _box_dict(full_box),
        "source": source,
        "world_sha256": world_sha256,
    }
    _replace(bridges_dir / "municipality.json", _json_bytes(block))
    _cleanup_parts(bridges_dir)
    return block


def _derive_municipality_infrastructure(
    datasets: dict,
    lock: dict,
    src: Path,
    out: Path,
    full_box: tuple[float, float, float, float],
    all_tiles: list[str],
    world_sha256: str,
) -> dict:
    infra_dir = out / "infrastructure"
    infra_dir.mkdir(parents=True, exist_ok=True)
    chunks: list[dict] = []
    totals = infrastructure.empty_counts()
    all_landmarks: list[dict] = []
    written: set[str] = set()
    infra_entry_sha = _infrastructure_entry_sha(lock)
    for tile in sorted(all_tiles):
        data, sidecar = _read_source_infrastructure_tile(
            src,
            tile,
            expected_world_sha256=world_sha256,
            expected_entry_sha256=infra_entry_sha,
        )
        for key in infrastructure.COUNT_KEYS:
            totals[key] += sidecar["counts"][key]
        all_landmarks.extend(sidecar["landmarks"])
        if data is None or sidecar["vertices"] == 0:
            continue
        _replace(infra_dir / f"{tile}.bin", data)
        written.add(f"{tile}.bin")
        chunks.append(
            {
                "file": f"infrastructure/{tile}.bin",
                "sha256": sidecar["sha256"],
                "tile": tile,
                "triangles": sidecar["triangles"],
                "vertices": sidecar["vertices"],
            }
        )
    ordered_landmarks = sorted(
        all_landmarks, key=lambda x: (x["kind"], x["name"], x["elevation_m"], x["local"])
    )
    source = infrastructure._tlm_source(datasets, lock["datasets"][TLM])
    block = {
        "area": "municipality",
        "chunks": chunks,
        "counts": {k: int(totals.get(k, 0)) for k in infrastructure.COUNT_KEYS},
        "format": infrastructure.FORMAT,
        "landmarks": ordered_landmarks,
        "lv95_box": _box_dict(full_box),
        "source": source,
        "world_sha256": world_sha256,
    }
    _replace(infra_dir / "municipality.json", _json_bytes(block))
    for stale in infra_dir.iterdir():
        if stale.suffix == ".bin" and stale.name not in written:
            stale.unlink()
    _cleanup_parts(infra_dir)
    return block


def _collect_file_sha256s(
    *,
    terrain_entries: list[dict],
    photo_entries: list[dict],
    surface_entries: list[dict],
    shadow_entries: list[dict],
    buildings_block: dict,
    bridges_block: dict,
    infrastructure_block: dict,
    sur_blocks: dict,
    out: Path,
) -> dict[str, str]:
    files: dict[str, str] = {}
    for entry in terrain_entries:
        files[entry["file"]] = entry["sha256"]
    for entry in photo_entries:
        files[entry["file"]] = entry["sha256"]
    for entry in surface_entries:
        files[entry["classes_file"]] = entry["classes_sha256"]
        files[entry["flow_file"]] = entry["flow_sha256"]
    for entry in shadow_entries:
        files[entry["file"]] = entry["sha256"]
    for chunk in buildings_block["chunks"]:
        files[chunk["file"]] = chunk["sha256"]
    for chunk in bridges_block["chunks"]:
        files[chunk["file"]] = chunk["sha256"]
    for chunk in infrastructure_block["chunks"]:
        files[chunk["file"]] = chunk["sha256"]

    files[sur_blocks["heights"]["file"]] = sur_blocks["heights"]["sha256"]
    files[sur_blocks["colour"]["colour_file"]] = sur_blocks["colour"]["colour_sha256"]
    files[sur_blocks["shadows"]["file"]] = sur_blocks["shadows"]["sha256"]

    for sidecar_rel in (
        "terrain/municipality.json",
        "photo/municipality.json",
        "surfaces/municipality.json",
        "shadows/municipality.json",
        "buildings/municipality.json",
        "bridges/municipality.json",
        "infrastructure/municipality.json",
        "roofs/municipality.json",
        "surroundings/municipality.json",
        "surroundings/municipality_colour.json",
        "surroundings/municipality_shadows.json",
    ):
        files[sidecar_rel] = _sha256_bytes((out / sidecar_rel).read_bytes())

    return dict(sorted(files.items()))


# --------------------------------------------------------------------------- CLI


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        prog="python -m mattini.derive",
        description="Derive single-area or mixed-resolution municipality game assets.",
    )
    parser.add_argument(
        "--target",
        choices=("area", "municipality"),
        required=True,
        help="Derivation target ('area' or 'municipality')",
    )
    parser.add_argument(
        "--area",
        default=None,
        help="Area name from world.json (required when --target area)",
    )
    parser.add_argument(
        "--source-root",
        default=str(DEFAULT_SOURCE_ROOT),
        help="Per-tile source cache root (default: data/source)",
    )
    parser.add_argument(
        "--raw-root",
        default=str(DEFAULT_RAW_ROOT),
        help="Raw download root for boundaries/surroundings (default: data/raw)",
    )
    parser.add_argument(
        "--out",
        default=str(DEFAULT_OUT),
        help="Output directory (default: game/assets/generated)",
    )
    parser.add_argument(
        "--world",
        default=str(WORLD_DEFAULT_PATH),
        help="Path to world.json (default: config/world.json)",
    )
    parser.add_argument(
        "--workers",
        type=int,
        default=None,
        help="Worker process count for parallel tile derivation",
    )
    args = parser.parse_args(argv)

    def progress(msg: str) -> None:
        print(msg, file=sys.stderr, flush=True)

    try:
        world = load_world(args.world)
        datasets = load_datasets()
        lock = load_lock(LOCK_PATH)
        if args.target == "area":
            if not args.area:
                raise DeriveError("--area is required when --target area")
            result = derive_area(
                world,
                datasets,
                lock,
                args.source_root,
                args.out,
                area=args.area,
                progress=progress,
            )
            print(json.dumps({"target": "area", "area": result["area"]}, indent=2))
        else:
            result = derive_municipality(
                world,
                datasets,
                lock,
                args.source_root,
                args.raw_root,
                args.out,
                workers=args.workers,
                progress=progress,
            )
            print(Path(args.out) / DERIVED_SUMMARY_FILE)
    except (DeriveError, ValueError, OSError) as exc:
        print(f"mattini.derive: error: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
