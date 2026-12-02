"""Per-tile tree placement with a 1 km halo for the M5 source map.

For each 1 km LV95 tile `<e km>-<n km>`, computes trees over a 3 km × 3 km (1-tile) halo
from `swisssurface3d`, `swissalti3d` (falling back to `swissaltiregio` bilinear interpolation
when a neighbor tile is absent), `swissbuildings3d` footprints (skipping absent sheets), and
`swisstlm3d` exclusions (`TLM_GEBAEUDE_FOOTPRINT` and `TLM_BODENBEDECKUNG` rock).

The 1 km halo reproduces `mattini.trees` exact rule seamlessly across tile borders:
- 5 × 5 binomial canopy smoothing and window local maxima (`3 + floor(S / 10 m)`) with
  global raster-order tie-breaking, preventing border duplicates or dropped edge peaks;
- `2.0 m` building footprint margin (`di² + dj² <= 16`) across tile edges;
- `STEPS_PER_M = 1 << 13` exact canopy quantization, `3..40 m` height and `< 60°` slope cuts;
- nearest-tree spacing `d` across tile borders for `crown_radius = clamp(min(d / 2, h / 4), 1, 6)`.

Outputs per tile under `<source_root>/trees/`:
- `<tile>.bin`: `trees-f32x5-le` records `(x, y, z, height, radius)` in raster order (0 bytes
  when `tree_count == 0`).
- `<tile>.json`: canonical sidecar recording tile metadata, `source` (`"swisssurface3d"` or
  `"absent"`), `tree_count`, per-tree records, and `sha256`s.
"""

from __future__ import annotations

import hashlib
import json
import math
import multiprocessing
import os
from collections.abc import Callable, Iterable
from concurrent.futures import ProcessPoolExecutor
from dataclasses import dataclass
from pathlib import Path

import numpy as np
from rasterio.errors import RasterioError
from rasterio.io import MemoryFile

from mattini import buildings as buildings_mod
from mattini import lock as lock_mod
from mattini import surfaces as surfaces_mod
from mattini import surroundings as surroundings_mod
from mattini import trees as trees_mod
from mattini.download import PROVENANCE
from mattini.sheets import sheets_near
from mattini.terrain import OWNER_AXES
from mattini.world import World, parse_world, read_config_bytes

SCHEMA = 1
FORMAT = trees_mod.FORMAT
SOURCE_M = trees_mod.SOURCE_M
TILE_M = trees_mod.TILE_M
TILE_PIXELS = trees_mod.TILE_PIXELS
TILE_EPSG = trees_mod.TILE_EPSG
RECORD = trees_mod.RECORD
DATASETS = trees_mod.DATASETS
REGIO_DATASET = "swissaltiregio"
REGIO_TILE_M = 10_000
REGIO_ORIGIN_M = (5_000, 4_000)
REGIO_RESOLUTION_M = 10
REGIO_CELLS = REGIO_TILE_M // REGIO_RESOLUTION_M
PARAMETERS = trees_mod.PARAMETERS
TILE_ID = trees_mod.TILE_ID
SAFE_NAME = trees_mod.SAFE_NAME
SHA256_HEX = trees_mod.SHA256_HEX
FOOTPRINT_LAYER = trees_mod.FOOTPRINT_LAYER
COVER_LAYER = trees_mod.COVER_LAYER
TLM_LAYERS = trees_mod.TLM_LAYERS
UNDERGROUND = trees_mod.UNDERGROUND
ROCK = trees_mod.ROCK
WINDOW_M = trees_mod.WINDOW_M
SIDECAR_KEYS = frozenset(
    {
        "entry_sha256",
        "file",
        "format",
        "lv95_box",
        "parameters",
        "sha256",
        "source",
        "tile",
        "tree_count",
        "trees",
        "world_sha256",
    }
)
OPTIONAL_SIDECAR_KEYS = frozenset({"surface_nodata_filled"})
BOX_KEYS = frozenset({"e_max", "e_min", "n_max", "n_min"})

Box = tuple[float, float, float, float]
Progress = Callable[[str], None]
_BBoxFeature = tuple[dict, float, float, float, float]


class SourceTreesError(trees_mod.TreesError):
    """Per-tile source trees cannot be built or verified; the message names what failed."""


@dataclass(frozen=True)
class _RegioWindow:
    """Compact 10 m swissALTIRegio grid (metres) covering one tile's 3 km × 3 km halo."""

    kx_min: int
    ky_min: int
    heights_m: np.ndarray  # float64 (ny, nx), NaN where uncovered


@dataclass(frozen=True)
class _TileTask:
    """Self-contained, picklable unit of work for one non-absent target tile."""

    tile: str
    world: World
    world_sha256: str
    entry_sha256: str
    raw_root: Path
    source_root: Path
    alti_dir: Path
    surface_dir: Path
    alti_items: dict[str, dict]
    surface_items: dict[str, dict]
    buildings: list[dict]
    footprints: list[dict]
    land_cover: list[dict]
    regio_window: _RegioWindow | None


# ---------------------------------------------------------------------------- tile geometry


def parse_tile_id(tile: object) -> tuple[int, int]:
    """Parse `<e km>-<n km>` into `(e_km, n_km)`; invalid ids raise SourceTreesError."""
    if not isinstance(tile, str):
        raise SourceTreesError(f"invalid tile id {tile!r}: expected '<e km>-<n km>'")
    match = TILE_ID.fullmatch(tile)
    if match is None:
        raise SourceTreesError(f"invalid tile id {tile!r}: expected '<e km>-<n km>'")
    return int(match.group(1)), int(match.group(2))


def tile_box(tile: str) -> Box:
    """The 1 km LV95 box `(e_min, e_max, n_min, n_max)` in metres for `tile`."""
    e_km, n_km = parse_tile_id(tile)
    return (
        float(e_km * TILE_M),
        float((e_km + 1) * TILE_M),
        float(n_km * TILE_M),
        float((n_km + 1) * TILE_M),
    )


def halo_box_for_tile(tile: str, halo_tiles: int = 1) -> Box:
    """The LV95 box of `tile` grown by `halo_tiles` × 1 km on every side."""
    if type(halo_tiles) is not int or halo_tiles < 0:
        raise SourceTreesError(f"halo_tiles must be a non-negative integer, found {halo_tiles!r}")
    e_km, n_km = parse_tile_id(tile)
    return (
        float((e_km - halo_tiles) * TILE_M),
        float((e_km + 1 + halo_tiles) * TILE_M),
        float((n_km - halo_tiles) * TILE_M),
        float((n_km + 1 + halo_tiles) * TILE_M),
    )


# --------------------------------------------------------------------------- core tree rule


def build_tile_trees(
    tile: str,
    dsm: np.ndarray,
    dtm: np.ndarray,
    buildings: list[dict],
    footprints: list[dict],
    land_cover: list[dict],
    world: World,
    *,
    halo_box: Box | None = None,
) -> tuple[bytes, list[dict]]:
    """Run `trees.py`'s exact rule on `halo_box` and return `(bin_bytes, tree_records)` for `tile`.

    `dsm` and `dtm` are float32 arrays at 0.5 m covering `halo_box` (default: 1-tile / 1 km
    halo around `tile`, `6000 × 6000`). Nearest-tree distance `d` is computed over all kept
    trees in `halo_box` before filtering to `tile` so crown radii are exact across borders.
    """
    e_km, n_km = parse_tile_id(tile)
    target = tile_box(tile)
    box = halo_box if halo_box is not None else halo_box_for_tile(tile)
    if box[0] > target[0] or box[1] < target[1] or box[2] > target[2] or box[3] < target[3]:
        raise SourceTreesError(
            f"tile {tile}: halo_box {box!r} does not contain tile box {target!r}"
        )
    return _place_tile_trees(e_km, n_km, box, dsm, dtm, buildings, footprints, land_cover, world)


def _vertex_heights(dtm: np.ndarray, r: np.ndarray, c: np.ndarray, offset: float) -> np.ndarray:
    """Exact 0.5 m terrain vertex heights at interior vertices `(r, c)`, matching `terrain.resample`."""
    total = np.zeros(len(r), dtype=np.float64)
    for di in (-1, 0):
        for dj in (-1, 0):
            total += dtm[r + di, c + dj]
    return (total / 4.0 - float(offset)).astype(np.float32)


def _place_tile_trees(
    e_km: int,
    n_km: int,
    box: Box,
    dsm: np.ndarray,
    dtm: np.ndarray,
    buildings: list[dict],
    footprints: list[dict],
    land_cover: list[dict],
    world: World,
) -> tuple[bytes, list[dict]]:
    """Execute the exact `trees.py` placement rule on `box` and slice kept trees to `(e_km, n_km)`."""
    if world.mapping != OWNER_AXES:
        raise SourceTreesError(
            f"{world.path}: the trees support only the axes x = +e, y = +h, z = -n: the base "
            f"height comes from the terrain grid, which has no other"
        )
    try:
        frame = surfaces_mod._Frame(box, SOURCE_M)
    except surfaces_mod.SurfacesError as exc:
        raise SourceTreesError(f"tile {e_km}-{n_km}: {exc}") from exc

    rows, columns = frame.rows, frame.columns
    for name, raster in (("surface", dsm), ("terrain", dtm)):
        if not isinstance(raster, np.ndarray) or raster.dtype != np.float32 or raster.ndim != 2:
            raise SourceTreesError(
                f"the {name} model must be a two-dimensional array of 32-bit floats"
            )
        if raster.shape != (rows, columns):
            raise SourceTreesError(
                f"the {name} model is {raster.shape[1]} × {raster.shape[0]} pixels, halo box "
                f"at {SOURCE_M} m needs {columns} × {rows}"
            )
        bad = np.argwhere(~np.isfinite(raster))
        if len(bad):
            i, j = (int(v) for v in bad[0])
            raise SourceTreesError(
                f"the {name} model holds {float(raster[i, j])!r} at row {i}, column {j}, "
                f"not a height"
            )

    try:
        footprint_spans = [trees_mod._triangle_spans(frame, trees_mod._triangles(frame, buildings))]
        for feature in footprints:
            if feature.get("objektart") != UNDERGROUND:
                footprint_spans.append(
                    trees_mod._polygon_feature_spans(frame, feature, FOOTPRINT_LAYER)
                )
        covered = trees_mod._mask(frame, footprint_spans)
        del footprint_spans
        margin = trees_mod._grown(covered)
        del covered
        rock_spans = [
            trees_mod._polygon_feature_spans(frame, feature, COVER_LAYER)
            for feature in land_cover
            if feature.get("objektart") in ROCK
        ]
        rock = trees_mod._mask(frame, rock_spans)
        del rock_spans
        canopy = trees_mod._canopy(frame, dsm, dtm, margin)
    except trees_mod.TreesError as exc:
        raise SourceTreesError(str(exc)) from exc

    excluded = margin
    excluded |= rock
    del rock

    reach = 3 + (256 * int(canopy.max())) // WINDOW_M
    padded = np.full((rows + 2 * reach, columns + 2 * reach), -1, dtype=np.int64)
    trees_mod._smooth(canopy, padded[reach : reach + rows, reach : reach + columns])
    del canopy

    tops = trees_mod._tops(padded, reach, rows, columns, excluded)
    del padded, excluded
    stats: dict[str, int] = {}
    kept, height = trees_mod._kept(dsm, dtm, tops[0], tops[1], stats)
    ti, tj, height = tops[0][kept], tops[1][kept], height[kept]
    if not len(ti):
        return b"", []

    nearest = trees_mod._nearest(ti, tj)
    h_e_min, _, _, h_n_max = box
    row_off = round((h_n_max - (n_km + 1) * TILE_M) / SOURCE_M)
    col_off = round((e_km * TILE_M - h_e_min) / SOURCE_M)
    in_tile = (
        (ti >= row_off)
        & (ti < row_off + TILE_PIXELS)
        & (tj >= col_off)
        & (tj < col_off + TILE_PIXELS)
    )
    if not in_tile.any():
        return b"", []

    ti = ti[in_tile]
    tj = tj[in_tile]
    height = height[in_tile]
    nearest = nearest[in_tile]

    distance = np.where(
        nearest >= 0, SOURCE_M * np.sqrt(np.maximum(nearest, 0).astype(float)), np.inf
    )
    radius = np.clip(np.minimum(distance / 2, height / 4), 1.0, 6.0)

    offset = world.height_offset
    corners = (
        _vertex_heights(dtm, ti, tj, offset).astype(np.float64)
        + _vertex_heights(dtm, ti, tj + 1, offset)
        + _vertex_heights(dtm, ti + 1, tj, offset)
        + _vertex_heights(dtm, ti + 1, tj + 1, offset)
    )
    east = h_e_min + SOURCE_M / 2 + SOURCE_M * tj
    north = h_n_max - SOURCE_M / 2 - SOURCE_M * ti
    local = [world.to_local(e, n, 0.0) for e, n in zip(east.tolist(), north.tolist(), strict=True)]

    records = np.empty(len(ti), dtype=[(name, "<f4") for name in "xyzhr"])
    records["x"] = [x for x, _, _ in local]
    records["y"] = corners / 4
    records["z"] = [z for _, _, z in local]
    records["h"] = height
    records["r"] = radius

    tree_rows = (ti - row_off).tolist()
    tree_cols = (tj - col_off).tolist()
    east_list = east.tolist()
    north_list = north.tolist()
    tree_records = [
        {
            "column": int(col),
            "easting": float(e_val),
            "height": float(rec["h"]),
            "northing": float(n_val),
            "radius": float(rec["r"]),
            "row": int(row),
            "x": float(rec["x"]),
            "y": float(rec["y"]),
            "z": float(rec["z"]),
        }
        for rec, row, col, e_val, n_val in zip(
            records, tree_rows, tree_cols, east_list, north_list, strict=True
        )
    ]
    return records.tobytes(), tree_records


# ------------------------------------------------------------------ validation & provenance


def _check_world(world: World) -> str:
    if world.mapping != OWNER_AXES:
        raise SourceTreesError(
            f"{world.path}: the trees support only the axes x = +e, y = +h, z = -n: the base "
            f"height comes from the terrain grid, which has no other"
        )
    world_raw = read_config_bytes(world.path)
    if parse_world(world_raw, world.path) != world:
        raise SourceTreesError(f"{world.path}: the world config changed while the trees were built")
    return hashlib.sha256(world_raw).hexdigest()


def _lock_dict(lock: dict | Path | str) -> dict:
    if not isinstance(lock, str | os.PathLike):
        if not isinstance(lock, dict):
            raise SourceTreesError(
                f"the lock must be a JSON object or path, found {type(lock).__name__}"
            )
        return lock
    path = Path(lock)
    try:
        return json.loads(path.read_bytes().decode("utf-8"))
    except OSError as exc:
        raise SourceTreesError(f"{path}: cannot read the lock: {exc}") from exc
    except (UnicodeDecodeError, ValueError) as exc:
        raise SourceTreesError(f"{path}: the lock is not valid JSON: {exc}") from exc


def _check_configs(datasets: dict, has_regio: bool) -> dict:
    try:
        configs = trees_mod._configs(datasets)
    except trees_mod.TreesError as exc:
        raise SourceTreesError(str(exc)) from exc
    if has_regio:
        try:
            configs[REGIO_DATASET] = surroundings_mod.regio_config(
                datasets, lambda msg: SourceTreesError(msg)
            )
        except surroundings_mod.SurroundingsError as exc:
            raise SourceTreesError(str(exc)) from exc
    return configs


def _check_lock_entries(lock: dict, configs: dict) -> dict:
    problem = lock_mod.shape_problem(lock)
    if problem:
        raise SourceTreesError(problem)
    entries = lock["datasets"]
    for name in DATASETS:
        if name not in entries:
            raise SourceTreesError(f"the lock has no {name!r} entry")
    check_names = [*DATASETS, REGIO_DATASET] if REGIO_DATASET in entries else list(DATASETS)
    for name in check_names:
        entry = entries[name]
        config = configs[name]
        if entry.get("collection") != config["collection"]:
            raise SourceTreesError(
                f"the lock's {name} collection is {entry.get('collection')!r}, "
                f"config/datasets.json pins {config['collection']!r}"
            )
        if name == "swisssurface3d":
            if entry.get("resolution_m") != config["resolution_m"]:
                raise SourceTreesError(
                    f"the lock's {name} resolution_m is {entry.get('resolution_m')!r}, "
                    f"config/datasets.json pins {config['resolution_m']!r}"
                )
            for tile, item in entry["tiles"].items():
                if item["edition"] not in config["editions"]:
                    raise SourceTreesError(
                        f"the lock pins {name} tile {tile} in edition {item['edition']!r}, "
                        f"not in {config['editions']!r}"
                    )
        else:
            if entry.get("edition") != config["edition"]:
                raise SourceTreesError(
                    f"the lock's {name} edition is {entry.get('edition')!r}, "
                    f"config/datasets.json pins {config['edition']!r}"
                )
            if "resolution_m" in config and entry.get("resolution_m") != config["resolution_m"]:
                raise SourceTreesError(
                    f"the lock's {name} resolution_m is {entry.get('resolution_m')!r}, "
                    f"config/datasets.json pins {config['resolution_m']!r}"
                )
    return {name: entries[name] for name in check_names}


def _check_provenance(raw_root: Path, name: str, config: dict, entry: dict) -> dict:
    """Validate `provenance.json` for `name` against `config` and `entry` (including `absent`)."""
    path = trees_mod._raw_dir(raw_root, name, config) / PROVENANCE
    command = trees_mod.DOWNLOAD_COMMANDS.get(name, f"python -m mattini download {name}")

    def fail(message: str) -> SourceTreesError:
        return SourceTreesError(f"{path}: {message}; `{command}` downloads what it asks for")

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

    keys = ["dataset", "collection", "editions" if name == "swisssurface3d" else "edition"]
    if name in ("swissalti3d", "swisssurface3d", REGIO_DATASET):
        keys.append("resolution_m")
    for key in keys:
        wanted = name if key == "dataset" else config[key]
        if provenance.get(key) != wanted:
            raise fail(f"it lists {key} {provenance.get(key)!r}, the config asks for {wanted!r}")

    if name == "swisstlm3d":
        for key in ("file", "sha256"):
            found = provenance.get(key)
            if isinstance(found, str) and key == "sha256":
                found = found.lower()
            if found != entry[key]:
                raise fail(f"it lists {key} {provenance.get(key)!r}, the lock pins {entry[key]!r}")
        size = provenance.get("size_bytes")
        if type(size) is not int or size < 1:
            raise fail(f"its size_bytes {size!r} is not a positive whole number")
        return provenance

    parts_key, id_key = ("sheets", "sheet") if name == "swissbuildings3d" else ("tiles", "tile")
    pinned = entry[parts_key]
    expected_ids = sorted(pinned)
    items = provenance.get(parts_key)
    if not isinstance(items, list) or not all(isinstance(item, dict) for item in items):
        raise fail(f"its {parts_key} are not a list of objects")
    listed = [item.get(id_key) for item in items]
    if listed != expected_ids:
        raise fail(f"it lists {len(listed)} {parts_key}, the lock pins {len(expected_ids)}")
    for item in items:
        part = item[id_key]
        file, sha256 = item.get("file"), item.get("sha256")
        if not (isinstance(file, str) and SAFE_NAME.fullmatch(file)):
            raise fail(f"{id_key} {part}: file {file!r} is not a plain file name")
        if not isinstance(sha256, str):
            raise fail(f"{id_key} {part}: no sha256")
        if file != pinned[part]["file"] or sha256.lower() != pinned[part]["sha256"]:
            raise fail(
                f"{id_key} {part}: it lists {file} with SHA-256 {sha256}, the lock pins "
                f"{pinned[part]['file']} with SHA-256 {pinned[part]['sha256']}"
            )
        if name == "swisssurface3d" and item.get("edition") != pinned[part]["edition"]:
            raise fail(
                f"tile {part}: it lists edition {item.get('edition')!r}, the lock pins "
                f"{pinned[part]['edition']!r}"
            )

    lock_absent = entry.get("absent")
    prov_absent = provenance.get("absent")
    if (lock_absent is not None or prov_absent is not None) and (
        (lock_absent or []) != (prov_absent or [])
    ):
        raise fail(f"it lists absent {prov_absent!r}, the lock records absent {lock_absent!r}")
    return {item[id_key]: item for item in items}


def _verified_bytes(path: Path, what: str, sha256: str, name: str) -> bytes:
    command = trees_mod.DOWNLOAD_COMMANDS.get(name, f"python -m mattini download {name}")
    try:
        data = path.read_bytes()
    except OSError as exc:
        raise SourceTreesError(
            f"{what}: cannot read {path}: {exc}; `{command}` fetches it again"
        ) from exc
    actual = hashlib.sha256(data).hexdigest()
    if actual != sha256:
        raise SourceTreesError(
            f"{what}: {path} has SHA-256 {actual}, provenance.json and the lock pin {sha256}; "
            f"`{command}` fetches it again"
        )
    return data


# --------------------------------------------------------------- shared input readers


def _bbox_of_polygons(polygons: list) -> tuple[float, float, float, float]:
    e_min = math.inf
    e_max = -math.inf
    n_min = math.inf
    n_max = -math.inf
    for polygon in polygons:
        for ring in polygon:
            for e, n in ring:
                e_min = min(e_min, e)
                e_max = max(e_max, e)
                n_min = min(n_min, n)
                n_max = max(n_max, n)
    return (e_min, e_max, n_min, n_max)


def _read_tlm_indexed(
    raw_root: Path, config: dict, entry: dict, listed: dict, box: Box
) -> tuple[list[_BBoxFeature], list[_BBoxFeature]]:
    """Verify and read swissTLM3D once over `box`; return bbox-indexed `(footprints, land_cover)`."""
    path = trees_mod._raw_dir(raw_root, "swisstlm3d", config) / entry["file"]
    command = trees_mod.DOWNLOAD_COMMANDS["swisstlm3d"]

    def signature() -> tuple[int, int, int]:
        try:
            status = path.stat()
        except OSError as exc:
            raise SourceTreesError(f"cannot read {path}: {exc}; `{command}` downloads it") from exc
        return status.st_size, status.st_mtime_ns, status.st_ino

    seen = signature()
    size = listed["size_bytes"]
    if seen[0] != size:
        raise SourceTreesError(
            f"{path} is {seen[0]} bytes, its provenance.json lists {size}; `{command}` fetches it again"
        )
    try:
        with open(path, "rb") as file:
            actual = hashlib.file_digest(file, "sha256").hexdigest()
    except OSError as exc:
        raise SourceTreesError(
            f"cannot read {path}: {exc}; `{command}` downloads it again"
        ) from exc
    if actual != entry["sha256"]:
        raise SourceTreesError(
            f"{path} has SHA-256 {actual}, provenance.json and the lock pin {entry['sha256']}; "
            f"`{command}` fetches it again"
        )
    try:
        read = surfaces_mod.read_tlm(path, TLM_LAYERS, box)
    except surfaces_mod.SurfacesError as exc:
        raise SourceTreesError(str(exc)) from exc
    if signature() != seen:
        raise SourceTreesError(
            f"{path} changed while it was read (size, modification time or inode); "
            f"`{command}` fetches it again"
        )

    def adapt(features: list[dict], predicate) -> list[_BBoxFeature]:
        result: list[_BBoxFeature] = []
        for f in features:
            objektart = f["attributes"]["OBJEKTART"]
            if not predicate(objektart):
                continue
            polygons = [
                [[[e / 1000, n / 1000] for e, n in ring] for ring in polygon]
                for polygon in f["geometry"]["coordinates"]
            ]
            item = {"uuid": f["uuid"], "objektart": objektart, "polygons": polygons}
            b_e0, b_e1, b_n0, b_n1 = _bbox_of_polygons(polygons)
            result.append((item, b_e0, b_e1, b_n0, b_n1))
        return result

    footprints = adapt(read[FOOTPRINT_LAYER], lambda obj: obj != UNDERGROUND)
    land_cover = adapt(read[COVER_LAYER], lambda obj: obj in ROCK)
    return footprints, land_cover


def _read_buildings_indexed(
    raw_root: Path,
    config: dict,
    listed_sheets: dict,
    needed_sheets: list[str],
    overall_box: Box,
) -> list[_BBoxFeature]:
    """Read each needed present building sheet once and index buildings overlapping `overall_box`."""
    folder = trees_mod._raw_dir(raw_root, "swissbuildings3d", config)
    o_e0, o_e1, o_n0, o_n1 = overall_box
    margin = 0.001
    indexed: list[_BBoxFeature] = []
    for sheet in needed_sheets:
        item = listed_sheets.get(sheet)
        if item is None:
            continue
        data = _verified_bytes(
            folder / item["file"], f"sheet {sheet}", item["sha256"].lower(), "swissbuildings3d"
        )
        try:
            features = buildings_mod.read_sheet(data, sheet)
        except ValueError as exc:
            raise SourceTreesError(str(exc)) from exc
        del data
        for feature in features:
            points = np.asarray(feature["triangles"], dtype=np.float64).reshape(-1, 3)
            e, n = points[:, 0], points[:, 1]
            b_e0, b_e1 = float(e.min()), float(e.max())
            b_n0, b_n1 = float(n.min()), float(n.max())
            if b_e1 < o_e0 - margin or b_e0 > o_e1 + margin:
                continue
            if b_n1 < o_n0 - margin or b_n0 > o_n1 + margin:
                continue
            indexed.append((dict(feature, sheet=sheet), b_e0, b_e1, b_n0, b_n1))
    return indexed


def _filter_indexed(indexed: list[_BBoxFeature], box: Box, *, margin: float = 0.0) -> list[dict]:
    """Features from `indexed` whose bounding box meets `box` (grown by `margin`)."""
    e0, e1, n0, n1 = box
    return [
        feature
        for feature, b_e0, b_e1, b_n0, b_n1 in indexed
        if b_e1 >= e0 - margin
        and b_e0 <= e1 + margin
        and b_n1 >= n0 - margin
        and b_n0 <= n1 + margin
    ]


# --------------------------------------------------------------- swissALTIRegio fallback


def _regio_tile_for_point(e_m: float, n_m: float) -> str:
    """The 10 km `swissaltiregio` tile `<e km>-<n km>` holding `(e_m, n_m)`."""
    e_km = (
        math.floor((e_m - REGIO_ORIGIN_M[0]) / REGIO_TILE_M) * (REGIO_TILE_M // 1000)
        + REGIO_ORIGIN_M[0] // 1000
    )
    n_km = (
        math.floor((n_m - REGIO_ORIGIN_M[1]) / REGIO_TILE_M) * (REGIO_TILE_M // 1000)
        + REGIO_ORIGIN_M[1] // 1000
    )
    return f"{e_km}-{n_km}"


def _regio_tiles_for_box(box: Box) -> list[str]:
    """Every 10 km `swissaltiregio` tile whose samples are needed to bilinearly interpolate `box`."""
    e0, e1, n0, n1 = box
    # 10 m sample centres sit at E = 5 + 10*k, N = 5 + 10*m; bilinear needs +-10 m margin.
    kx0 = math.floor((e0 - 5.0) / REGIO_RESOLUTION_M)
    kx1 = math.floor((e1 - 5.0) / REGIO_RESOLUTION_M) + 1
    ky0 = math.floor((n0 - 5.0) / REGIO_RESOLUTION_M)
    ky1 = math.floor((n1 - 5.0) / REGIO_RESOLUTION_M) + 1
    e_min_s = 5.0 + REGIO_RESOLUTION_M * kx0
    e_max_s = 5.0 + REGIO_RESOLUTION_M * kx1
    n_min_s = 5.0 + REGIO_RESOLUTION_M * ky0
    n_max_s = 5.0 + REGIO_RESOLUTION_M * ky1

    first_e_idx = math.floor((e_min_s - REGIO_ORIGIN_M[0]) / REGIO_TILE_M)
    last_e_idx = math.floor((e_max_s - REGIO_ORIGIN_M[0]) / REGIO_TILE_M)
    first_n_idx = math.floor((n_min_s - REGIO_ORIGIN_M[1]) / REGIO_TILE_M)
    last_n_idx = math.floor((n_max_s - REGIO_ORIGIN_M[1]) / REGIO_TILE_M)

    tiles = []
    for ei in range(first_e_idx, last_e_idx + 1):
        e_km = REGIO_ORIGIN_M[0] // 1000 + ei * (REGIO_TILE_M // 1000)
        for ni in range(first_n_idx, last_n_idx + 1):
            n_km = REGIO_ORIGIN_M[1] // 1000 + ni * (REGIO_TILE_M // 1000)
            tiles.append(f"{e_km}-{n_km}")
    return sorted(tiles)


def _read_regio_grids(
    raw_root: Path,
    config: dict,
    entry: dict,
    listed: dict,
    needed_tiles: Iterable[str],
) -> dict[str, np.ndarray]:
    """Read each needed 10 km `swissaltiregio` zip once into a `(1000, 1000)` float64 grid (metres)."""
    folder = trees_mod._raw_dir(raw_root, REGIO_DATASET, config)
    locked = entry["tiles"]
    grids: dict[str, np.ndarray] = {}
    for tile in sorted(set(needed_tiles)):
        if tile not in locked:
            continue
        path = folder / listed[tile]["file"]
        try:
            data = surroundings_mod.regio_tile_bytes(path, tile)
            actual = hashlib.sha256(data).hexdigest()
            if actual != locked[tile]["sha256"]:
                raise SourceTreesError(
                    f"swissaltiregio tile {tile}: {path} has SHA-256 {actual}, provenance.json "
                    f"and the lock pin {locked[tile]['sha256']}; "
                    f"`{surroundings_mod.DOWNLOAD_COMMAND}` fetches it again"
                )
            x, y, cents = surroundings_mod.regio_tile_samples(
                data, tile, path, config["resolution_m"]
            )
        except surroundings_mod.SurroundingsError as exc:
            raise SourceTreesError(str(exc)) from exc
        del data
        e_km, n_km = parse_tile_id(tile)
        west, south = e_km * TILE_M, n_km * TILE_M
        ix = (x - west - REGIO_RESOLUTION_M // 2) // REGIO_RESOLUTION_M
        iy = (y - south - REGIO_RESOLUTION_M // 2) // REGIO_RESOLUTION_M
        grid = np.full((REGIO_CELLS, REGIO_CELLS), np.nan, dtype=np.float64)
        grid[iy, ix] = cents / 100.0
        grids[tile] = grid
    return grids


def _extract_regio_window(regio_grids: dict[str, np.ndarray], halo_box: Box) -> _RegioWindow | None:
    """Slice only the `10 m` regio samples covering `halo_box` (with 1-sample interpolation border)."""
    if not regio_grids:
        return None
    e0, e1, n0, n1 = halo_box
    kx0 = math.floor((e0 - 5.0) / REGIO_RESOLUTION_M)
    kx1 = math.floor((e1 - 5.0) / REGIO_RESOLUTION_M) + 1
    ky0 = math.floor((n0 - 5.0) / REGIO_RESOLUTION_M)
    ky1 = math.floor((n1 - 5.0) / REGIO_RESOLUTION_M) + 1
    nx = kx1 - kx0 + 1
    ny = ky1 - ky0 + 1
    window = np.full((ny, nx), np.nan, dtype=np.float64)
    has_any = False

    kx_all = np.arange(kx0, kx1 + 1, dtype=np.int64)
    ky_all = np.arange(ky0, ky1 + 1, dtype=np.int64)
    e_m_all = 5 + REGIO_RESOLUTION_M * kx_all
    n_m_all = 5 + REGIO_RESOLUTION_M * ky_all
    tile_ei = np.floor_divide(e_m_all - REGIO_ORIGIN_M[0], REGIO_TILE_M)
    tile_ni = np.floor_divide(n_m_all - REGIO_ORIGIN_M[1], REGIO_TILE_M)

    for ei in np.unique(tile_ei):
        e_km = REGIO_ORIGIN_M[0] // 1000 + int(ei) * (REGIO_TILE_M // 1000)
        west = e_km * TILE_M
        cx = tile_ei == ei
        ix = (e_m_all[cx] - west - REGIO_RESOLUTION_M // 2) // REGIO_RESOLUTION_M
        for ni in np.unique(tile_ni):
            n_km = REGIO_ORIGIN_M[1] // 1000 + int(ni) * (REGIO_TILE_M // 1000)
            tile = f"{e_km}-{n_km}"
            grid = regio_grids.get(tile)
            if grid is None:
                continue
            south = n_km * TILE_M
            cy = tile_ni == ni
            iy = (n_m_all[cy] - south - REGIO_RESOLUTION_M // 2) // REGIO_RESOLUTION_M
            window[np.ix_(cy, cx)] = grid[np.ix_(iy, ix)]
            has_any = True

    if not has_any:
        return None
    return _RegioWindow(kx_min=kx0, ky_min=ky0, heights_m=window)


def _interpolate_regio_tile(
    tile_e_km: int, tile_n_km: int, window: _RegioWindow | None
) -> np.ndarray | None:
    """Bilinearly interpolate a `2000 × 2000` float32 `dtm` tile from `window`, or None if uncovered."""
    if window is None:
        return None
    west = tile_e_km * TILE_M
    north = (tile_n_km + 1) * TILE_M
    east_c = west + SOURCE_M / 2 + SOURCE_M * np.arange(TILE_PIXELS, dtype=np.float64)
    north_c = north - SOURCE_M / 2 - SOURCE_M * np.arange(TILE_PIXELS, dtype=np.float64)

    gx = (east_c - 5.0) / REGIO_RESOLUTION_M - window.kx_min
    gy = (north_c - 5.0) / REGIO_RESOLUTION_M - window.ky_min
    ix0 = np.floor(gx).astype(np.int64)
    iy0 = np.floor(gy).astype(np.int64)
    ny, nx = window.heights_m.shape
    if ix0.min() < 0 or ix0.max() + 1 >= nx or iy0.min() < 0 or iy0.max() + 1 >= ny:
        return None

    fx = (gx - ix0)[None, :]
    fy = (gy - iy0)[:, None]
    z00 = window.heights_m[np.ix_(iy0, ix0)]
    z10 = window.heights_m[np.ix_(iy0, ix0 + 1)]
    z01 = window.heights_m[np.ix_(iy0 + 1, ix0)]
    z11 = window.heights_m[np.ix_(iy0 + 1, ix0 + 1)]
    valid = np.isfinite(z00) & np.isfinite(z10) & np.isfinite(z01) & np.isfinite(z11)
    if not valid.all():
        return None
    interp = (1.0 - fy) * ((1.0 - fx) * z00 + fx * z10) + fy * ((1.0 - fx) * z01 + fx * z11)
    return interp.astype(np.float32)


# --------------------------------------------------------------- raster tile assembly


def _read_geo_tile(
    path: Path, tile: str, sha256: str, dataset: str
) -> tuple[np.ndarray, np.ndarray]:
    """Verify SHA-256 and read one 1 km `2000 × 2000` float32 GeoTIFF and its `bad` mask."""
    e_km, n_km = parse_tile_id(tile)
    west, north = float(e_km * TILE_M), float((n_km + 1) * TILE_M)
    raw = _verified_bytes(path, f"{dataset} tile {tile}", sha256, dataset)

    def fail(message: str) -> SourceTreesError:
        return SourceTreesError(f"{dataset} tile {tile}: {path}: {message}")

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
            if (t.a, t.b, t.c, t.d, t.e, t.f) != (SOURCE_M, 0.0, west, 0.0, -SOURCE_M, north):
                raise fail(
                    f"its top-left corner is ({t.c}, {t.f}) with {t.a} × {-t.e} m pixels, its id "
                    f"says ({west}, {north}) with {SOURCE_M} m pixels"
                )
            nodata = ds.nodata
            data = ds.read(1)
    except RasterioError as exc:
        raise fail(f"cannot read it as a GeoTIFF: {exc}") from exc

    bad = ~np.isfinite(data)
    if nodata is not None:
        bad |= data == np.float32(nodata)
    if bad.any() and dataset != "swisssurface3d":
        i, j = (int(v) for v in np.argwhere(bad)[0])
        raise fail(
            f"pixel (row {i}, column {j}) at LV95 ({west + j * SOURCE_M}, "
            f"{north - i * SOURCE_M}) is {data[i, j]!r}, not a height (nodata {nodata!r})"
        )
    return data, bad


def _edge_clamp_dtm(grid: list[list[np.ndarray | None]]) -> None:
    """Fill missing outer slots in the 3 × 3 tile grid by clamping nearest provided edges."""
    provided = [[cell is not None for cell in row] for row in grid]
    center = grid[1][1]
    assert center is not None
    # Cardinals first: clamped from center's nearest edge.
    if grid[0][1] is None:
        grid[0][1] = np.broadcast_to(center[0:1, :], (TILE_PIXELS, TILE_PIXELS)).copy()
    if grid[2][1] is None:
        grid[2][1] = np.broadcast_to(center[-1:, :], (TILE_PIXELS, TILE_PIXELS)).copy()
    if grid[1][0] is None:
        grid[1][0] = np.broadcast_to(center[:, 0:1], (TILE_PIXELS, TILE_PIXELS)).copy()
    if grid[1][2] is None:
        grid[1][2] = np.broadcast_to(center[:, -1:], (TILE_PIXELS, TILE_PIXELS)).copy()

    # Corners: extend an adjacent provided tile's touching edge, or clamp center's corner pixel.
    corners = (
        (0, 0, 0, 1, 1, 0, (slice(None), slice(0, 1)), (slice(0, 1), slice(None)), center[0, 0]),
        (
            0,
            2,
            0,
            1,
            1,
            2,
            (slice(None), slice(-1, None)),
            (slice(0, 1), slice(None)),
            center[0, -1],
        ),
        (
            2,
            0,
            2,
            1,
            1,
            0,
            (slice(None), slice(0, 1)),
            (slice(-1, None), slice(None)),
            center[-1, 0],
        ),
        (
            2,
            2,
            2,
            1,
            1,
            2,
            (slice(None), slice(-1, None)),
            (slice(-1, None), slice(None)),
            center[-1, -1],
        ),
    )
    for dr, dc, ns_r, ns_c, ew_r, ew_c, ns_sl, ew_sl, fallback in corners:
        if grid[dr][dc] is not None:
            continue
        if provided[ns_r][ns_c]:
            adj = grid[ns_r][ns_c]
            assert adj is not None
            grid[dr][dc] = np.broadcast_to(adj[ns_sl], (TILE_PIXELS, TILE_PIXELS)).copy()
        elif provided[ew_r][ew_c]:
            adj = grid[ew_r][ew_c]
            assert adj is not None
            grid[dr][dc] = np.broadcast_to(adj[ew_sl], (TILE_PIXELS, TILE_PIXELS)).copy()
        else:
            grid[dr][dc] = np.full((TILE_PIXELS, TILE_PIXELS), fallback, dtype=np.float32)


def _assemble_halo_rasters(task: _TileTask) -> tuple[np.ndarray, np.ndarray, int]:
    """Assemble `(6000, 6000)` float32 `(dsm, dtm)` and center `surface_nodata_filled` count."""
    e_km, n_km = parse_tile_id(task.tile)
    dtm_slots: list[list[np.ndarray | None]] = [[None] * 3 for _ in range(3)]
    dsm_slots: list[list[np.ndarray | None]] = [[None] * 3 for _ in range(3)]
    center_nodata_filled = 0

    for dr, dn in enumerate((1, 0, -1)):
        for dc, de in enumerate((-1, 0, 1)):
            nb = f"{e_km + de}-{n_km + dn}"
            alti_item = task.alti_items.get(nb)
            if alti_item is not None:
                dtm_slots[dr][dc], _ = _read_geo_tile(
                    task.alti_dir / alti_item["file"],
                    nb,
                    alti_item["sha256"].lower(),
                    "swissalti3d",
                )
            else:
                dtm_slots[dr][dc] = _interpolate_regio_tile(e_km + de, n_km + dn, task.regio_window)
            surf_item = task.surface_items.get(nb)
            if surf_item is not None:
                tile_dsm, bad = _read_geo_tile(
                    task.surface_dir / surf_item["file"],
                    nb,
                    surf_item["sha256"].lower(),
                    "swisssurface3d",
                )
                if bad.any():
                    tile_dtm = dtm_slots[dr][dc]
                    if (
                        alti_item is None
                        or tile_dtm is None
                        or not np.isfinite(tile_dtm[bad]).all()
                    ):
                        raise SourceTreesError(
                            f"swisssurface3d tile {nb}: {int(bad.sum())} nodata/non-finite "
                            f"pixel(s) have no valid swissalti3d pixel to fill from"
                        )
                    tile_dsm = tile_dsm.copy()
                    tile_dsm[bad] = tile_dtm[bad]
                    if dr == 1 and dc == 1:
                        center_nodata_filled = int(bad.sum())
                dsm_slots[dr][dc] = tile_dsm

    if dtm_slots[1][1] is None:
        raise SourceTreesError(
            f"tile {task.tile}: no swissalti3d tile and no swissaltiregio coverage for terrain"
        )
    if dsm_slots[1][1] is None:
        raise SourceTreesError(f"tile {task.tile}: missing swisssurface3d tile")

    _edge_clamp_dtm(dtm_slots)

    dtm = np.empty((3 * TILE_PIXELS, 3 * TILE_PIXELS), dtype=np.float32)
    dsm = np.empty((3 * TILE_PIXELS, 3 * TILE_PIXELS), dtype=np.float32)
    for dr in range(3):
        rs = slice(dr * TILE_PIXELS, (dr + 1) * TILE_PIXELS)
        for dc in range(3):
            cs = slice(dc * TILE_PIXELS, (dc + 1) * TILE_PIXELS)
            tile_dtm = dtm_slots[dr][dc]
            assert tile_dtm is not None
            dtm[rs, cs] = tile_dtm
            tile_dsm = dsm_slots[dr][dc]
            dsm[rs, cs] = tile_dsm if tile_dsm is not None else tile_dtm
            dtm_slots[dr][dc] = None
            dsm_slots[dr][dc] = None
    return dsm, dtm, center_nodata_filled


# --------------------------------------------------------------- sidecar & atomic writing


def _make_sidecar(
    tile: str,
    data: bytes,
    tree_records: list[dict],
    source_name: str,
    world_sha256: str,
    entry_sha256: str,
    *,
    surface_nodata_filled: int = 0,
) -> dict:
    e_min, e_max, n_min, n_max = tile_box(tile)
    sidecar: dict = {
        "entry_sha256": entry_sha256,
        "file": f"trees/{tile}.bin",
        "format": FORMAT,
        "lv95_box": {
            "e_max": e_max,
            "e_min": e_min,
            "n_max": n_max,
            "n_min": n_min,
        },
        "parameters": dict(PARAMETERS),
        "sha256": hashlib.sha256(data).hexdigest(),
        "source": source_name,
        "tile": tile,
        "tree_count": len(tree_records),
        "trees": tree_records,
        "world_sha256": world_sha256,
    }
    if surface_nodata_filled > 0:
        sidecar["surface_nodata_filled"] = surface_nodata_filled
    return sidecar


def _json_bytes(data: dict) -> bytes:
    return (json.dumps(data, indent=2, sort_keys=True, ensure_ascii=False) + "\n").encode("utf-8")


def _replace(path: Path, data: bytes) -> None:
    part = path.with_name(path.name + ".part")
    part.write_bytes(data)
    os.replace(part, path)


def _write_tile_outputs(trees_dir: Path, tile: str, data: bytes, sidecar: dict) -> dict:
    trees_dir.mkdir(parents=True, exist_ok=True)
    _replace(trees_dir / f"{tile}.bin", data)
    _replace(trees_dir / f"{tile}.json", _json_bytes(sidecar))
    return sidecar


def _existing_sidecar(
    trees_dir: Path,
    tile: str,
    world_sha256: str,
    entry_sha256: str,
    expected_source: str,
) -> dict | None:
    """Return validated sidecar dict if `<tile>.json` and `<tile>.bin` are up to date, else None."""
    sidecar_path = trees_dir / f"{tile}.json"
    bin_path = trees_dir / f"{tile}.bin"
    if not sidecar_path.is_file() or not bin_path.is_file():
        return None
    try:
        sidecar = json.loads(sidecar_path.read_bytes().decode("utf-8"))
    except (OSError, UnicodeDecodeError, ValueError):
        return None
    if not isinstance(sidecar, dict):
        return None
    extra = set(sidecar) - SIDECAR_KEYS
    if not (SIDECAR_KEYS <= set(sidecar)) or not (extra <= OPTIONAL_SIDECAR_KEYS):
        return None
    if "surface_nodata_filled" in sidecar:
        filled = sidecar["surface_nodata_filled"]
        if expected_source == "absent" or type(filled) is not int or filled < 1:
            return None
    e_min, e_max, n_min, n_max = tile_box(tile)
    expected_box = {"e_max": e_max, "e_min": e_min, "n_max": n_max, "n_min": n_min}
    if (
        sidecar.get("tile") != tile
        or sidecar.get("file") != f"trees/{tile}.bin"
        or sidecar.get("format") != FORMAT
        or sidecar.get("source") != expected_source
        or sidecar.get("world_sha256") != world_sha256
        or sidecar.get("entry_sha256") != entry_sha256
        or sidecar.get("lv95_box") != expected_box
        or sidecar.get("parameters") != PARAMETERS
    ):
        return None
    count = sidecar.get("tree_count")
    trees_list = sidecar.get("trees")
    if (
        type(count) is not int
        or count < 0
        or not isinstance(trees_list, list)
        or len(trees_list) != count
    ):
        return None
    if expected_source == "absent" and count != 0:
        return None
    sha = sidecar.get("sha256")
    if not isinstance(sha, str) or not SHA256_HEX.fullmatch(sha):
        return None
    try:
        data = bin_path.read_bytes()
    except OSError:
        return None
    if len(data) != RECORD.size * count:
        return None
    if hashlib.sha256(data).hexdigest() != sha:
        return None
    return sidecar


def _process_tile_task(task: _TileTask) -> dict:
    """Worker entry point: compute and atomically write one tile's `.bin` and `.json`."""
    dsm, dtm, surface_nodata_filled = _assemble_halo_rasters(task)
    halo = halo_box_for_tile(task.tile)
    e_km, n_km = parse_tile_id(task.tile)
    data, tree_records = _place_tile_trees(
        e_km,
        n_km,
        halo,
        dsm,
        dtm,
        task.buildings,
        task.footprints,
        task.land_cover,
        task.world,
    )
    del dsm, dtm
    sidecar = _make_sidecar(
        task.tile,
        data,
        tree_records,
        "swisssurface3d",
        task.world_sha256,
        task.entry_sha256,
        surface_nodata_filled=surface_nodata_filled,
    )
    return _write_tile_outputs(task.source_root / "trees", task.tile, data, sidecar)


# ---------------------------------------------------------------------------- orchestrator


def _resolve_workers(workers: int | None) -> int:
    if workers is None:
        return 1
    if type(workers) is not int or workers < 1:
        raise SourceTreesError(f"workers must be a positive integer, found {workers!r}")
    return workers


def _union_box(boxes: Iterable[Box]) -> Box:
    box_list = list(boxes)
    return (
        min(b[0] for b in box_list),
        max(b[1] for b in box_list),
        min(b[2] for b in box_list),
        max(b[3] for b in box_list),
    )


def build_source_trees(
    world: World,
    datasets: dict,
    lock: dict | Path | str,
    raw_root: Path | str,
    source_root: Path | str,
    *,
    tiles: Iterable[str] | None = None,
    workers: int | None = None,
    skip_existing: bool = True,
    progress: Progress | None = None,
) -> dict:
    """Build per-tile tree chunks and sidecars under `<source_root>/trees/`.

    Uses a 1-tile (`1 km`) halo around each target tile for `swisssurface3d`, `swissalti3d`
    (with `swissaltiregio` bilinear fallback when a neighbor tile is absent), `swissbuildings3d`
    (ignoring `absent` sheets), and `swisstlm3d`. Tiles listed in `swisssurface3d.absent`
    emit 0 trees (`tree_count: 0`, `source: "absent"`).
    """
    say = progress or (lambda message: None)
    resolved_workers = _resolve_workers(workers)
    world_sha256 = _check_world(world)
    lock_data = _lock_dict(lock)
    raw_path = Path(raw_root)
    source_path = Path(source_root)
    trees_dir = source_path / "trees"

    has_regio = (
        isinstance(lock_data.get("datasets"), dict) and REGIO_DATASET in lock_data["datasets"]
    )
    configs = _check_configs(datasets, has_regio)
    entries = _check_lock_entries(lock_data, configs)
    sha_names = (*DATASETS, REGIO_DATASET) if REGIO_DATASET in entries else DATASETS
    entry_sha256 = lock_mod.entries_sha256(lock_data, sha_names)

    surface_entry = entries["swisssurface3d"]
    surface_tiles = surface_entry["tiles"]
    surface_absent = set(surface_entry.get("absent", ()))
    alti_tiles = entries["swissalti3d"]["tiles"]
    regio_entry = entries.get(REGIO_DATASET)

    if tiles is None:
        target_tiles = sorted(set(surface_tiles) | surface_absent)
    else:
        parsed = [f"{e_km}-{n_km}" for e_km, n_km in (parse_tile_id(t) for t in tiles)]
        target_tiles = sorted(set(parsed))

    for tile in target_tiles:
        if tile not in surface_tiles and tile not in surface_absent:
            raise SourceTreesError(
                f"tile {tile}: not pinned in swisssurface3d tiles or absent list"
            )
        if tile in surface_tiles and tile not in alti_tiles:
            needed_regio = _regio_tiles_for_box(tile_box(tile))
            if regio_entry is None or not all(rt in regio_entry["tiles"] for rt in needed_regio):
                raise SourceTreesError(
                    f"tile {tile}: not pinned in swissalti3d and not covered by swissaltiregio"
                )

    listed = {
        name: _check_provenance(raw_path, name, configs[name], entries[name]) for name in DATASETS
    }

    results: dict[str, dict] = {}
    absent_todo: list[str] = []
    present_todo: list[str] = []
    skipped_count = 0

    for tile in target_tiles:
        expected_source = "absent" if tile in surface_absent else "swisssurface3d"
        if skip_existing:
            existing = _existing_sidecar(
                trees_dir, tile, world_sha256, entry_sha256, expected_source
            )
            if existing is not None:
                results[tile] = existing
                skipped_count += 1
                continue
        if tile in surface_absent:
            absent_todo.append(tile)
        else:
            present_todo.append(tile)

    for tile in absent_todo:
        sidecar = _make_sidecar(tile, b"", [], "absent", world_sha256, entry_sha256)
        results[tile] = _write_tile_outputs(trees_dir, tile, b"", sidecar)

    if present_todo:
        halo_boxes = {tile: halo_box_for_tile(tile) for tile in present_todo}
        overall_box = _union_box(halo_boxes.values())

        # Determine which neighbor tiles need swissaltiregio fallback.
        needed_regio_tiles: set[str] = set()
        if regio_entry is not None:
            for tile in present_todo:
                e_km, n_km = parse_tile_id(tile)
                for dn in (-1, 0, 1):
                    for de in (-1, 0, 1):
                        nb = f"{e_km + de}-{n_km + dn}"
                        if nb not in alti_tiles:
                            needed_regio_tiles.update(_regio_tiles_for_box(tile_box(nb)))
            needed_regio_tiles &= set(regio_entry["tiles"])

        regio_grids: dict[str, np.ndarray] = {}
        if needed_regio_tiles and regio_entry is not None:
            say(
                f"reading {len(needed_regio_tiles)} swissaltiregio tiles for absent neighbor terrain"
            )
            regio_listed = _check_provenance(
                raw_path, REGIO_DATASET, configs[REGIO_DATASET], regio_entry
            )
            regio_grids = _read_regio_grids(
                raw_path, configs[REGIO_DATASET], regio_entry, regio_listed, needed_regio_tiles
            )

        needed_sheets = sorted(
            {
                sheet
                for box in halo_boxes.values()
                for sheet in sheets_near(box)
                if sheet in listed["swissbuildings3d"]
            }
        )
        say(f"reading {len(needed_sheets)} building sheets")
        indexed_buildings = _read_buildings_indexed(
            raw_path,
            configs["swissbuildings3d"],
            listed["swissbuildings3d"],
            needed_sheets,
            overall_box,
        )
        say("reading swissTLM3D footprints and rock exclusions")
        indexed_footprints, indexed_land_cover = _read_tlm_indexed(
            raw_path,
            configs["swisstlm3d"],
            entries["swisstlm3d"],
            listed["swisstlm3d"],
            overall_box,
        )

        alti_dir = trees_mod._raw_dir(raw_path, "swissalti3d", configs["swissalti3d"])
        surface_dir = trees_mod._raw_dir(raw_path, "swisssurface3d", configs["swisssurface3d"])

        def _halo_subset(items: dict[str, dict], tile_id: str) -> dict[str, dict]:
            e_km, n_km = parse_tile_id(tile_id)
            return {
                nb: items[nb]
                for dn in (-1, 0, 1)
                for de in (-1, 0, 1)
                if (nb := f"{e_km + de}-{n_km + dn}") in items
            }

        tasks = [
            _TileTask(
                tile=tile,
                world=world,
                world_sha256=world_sha256,
                entry_sha256=entry_sha256,
                raw_root=raw_path,
                source_root=source_path,
                alti_dir=alti_dir,
                surface_dir=surface_dir,
                alti_items=_halo_subset(listed["swissalti3d"], tile),
                surface_items=_halo_subset(listed["swisssurface3d"], tile),
                buildings=_filter_indexed(indexed_buildings, halo_boxes[tile], margin=0.001),
                footprints=_filter_indexed(indexed_footprints, halo_boxes[tile]),
                land_cover=_filter_indexed(indexed_land_cover, halo_boxes[tile]),
                regio_window=_extract_regio_window(regio_grids, halo_boxes[tile]),
            )
            for tile in present_todo
        ]

        say(f"placing trees for {len(tasks)} tiles (workers={resolved_workers})")
        if resolved_workers == 1 or len(tasks) <= 1:
            for task in tasks:
                results[task.tile] = _process_tile_task(task)
        else:
            ctx = multiprocessing.get_context("spawn")
            with ProcessPoolExecutor(
                max_workers=min(resolved_workers, len(tasks)), mp_context=ctx
            ) as pool:
                for sidecar in pool.map(_process_tile_task, tasks):
                    results[sidecar["tile"]] = sidecar

    if trees_dir.exists():
        for leftover in trees_dir.glob("*.part"):
            leftover.unlink()

    ordered_tiles = {tile: results[tile] for tile in target_tiles}
    return {
        "schema": SCHEMA,
        "format": FORMAT,
        "trees_dir": str(trees_dir),
        "world_sha256": world_sha256,
        "entry_sha256": entry_sha256,
        "built": len(absent_todo) + len(present_todo),
        "skipped": skipped_count,
        "absent": sum(1 for s in ordered_tiles.values() if s["source"] == "absent"),
        "tree_count": sum(s["tree_count"] for s in ordered_tiles.values()),
        "tiles": ordered_tiles,
    }
