"""Per-1 km-tile swissTLM3D surface classes and watercourse flow builder (M5 stage 1).

Builds deterministic 1 km LV95 tile surface assets under `<source_root>/surfaces/`:
- `<tile>_classes.png`: 5000 × 5000 0.2 m 8-bit grey PNG of surface classes (`0` none, `1` rock,
  `2` water, `3` path, `4` road, `5` glacier), matching `mattini.surfaces.class_grid` and
  `png_l8` byte-for-byte.
- `<tile>_flow.png`: 500 × 500 2.0 m 8-bit grey PNG of downstream watercourse bearings (`0` none,
  `1..240` in 1.5° steps), computed with a 12 m LV95 halo (`HALO_M = 12`) around
  `[E, E + 1000] × [N, N + 1000]` so river flow vectors and edge distances match `surfaces.flow_grid`
  seamlessly across tile borders.
- `<tile>.json`: sidecar recording `tile`, `classes_sha256`, `classes_pixels_sha256`, `flow_sha256`,
  `flow_pixels_sha256`, `world_sha256`, `entry_sha256`, and grid/source metadata.

`swisstlm3d` features are read once from the locked zipped FileGDB (`fiona` is imported inside
`_read_tlm_for_tiles` only, never at module import time) and indexed spatially per 1 km tile
grown by the 12 m halo before multiprocess tile rasterization (`workers=...`).
"""

from __future__ import annotations

import hashlib
import json
import os
import re
from collections.abc import Callable, Iterable
from concurrent.futures import FIRST_COMPLETED, ProcessPoolExecutor, wait
from dataclasses import dataclass
from pathlib import Path

import numpy as np

from mattini import surfaces
from mattini.download import PROVENANCE, area_tiles
from mattini.lock import entry_sha256
from mattini.terrain import OWNER_AXES
from mattini.world import World, parse_world, read_config_bytes

DATASET = surfaces.DATASET
LAYERS = surfaces.LAYERS
CLASSES = surfaces.CLASSES
ROAD = surfaces.ROAD
MAX_CLASS = surfaces.MAX_CLASS
FLOW_CODES = surfaces.FLOW_CODES
FLOW_ENCODING = surfaces.FLOW_ENCODING

TILE_M = 1000
TILE_MM = TILE_M * 1000
CELL_M = 0.2
FLOW_CELL_M = 2.0
CLASSES_PIXELS = round(TILE_M / CELL_M)
FLOW_PIXELS = round(TILE_M / FLOW_CELL_M)
HALO_M = surfaces.MARGIN_M  # 12 m: equals FLOW_RADIUS_M and exceeds max road half-width (5 m)
HALO_MM = HALO_M * 1000
PREFILTER_M = surfaces.PREFILTER_M
DEFAULT_WORKERS = min(os.cpu_count() or 1, 8)
SPARSE_SPAN_RATIO = 4
SPARSE_MIN_SPAN_TILES = 64

TILE_ID = re.compile(r"([0-9]+)-([0-9]+)")
SIDECAR_KEYS = frozenset(
    {
        "cell_m",
        "classes",
        "classes_file",
        "classes_pixels_sha256",
        "classes_sha256",
        "columns",
        "entry_sha256",
        "flow_cell_m",
        "flow_columns",
        "flow_encoding",
        "flow_file",
        "flow_pixels_sha256",
        "flow_rows",
        "flow_sha256",
        "lv95_box",
        "rows",
        "source",
        "tile",
        "world_sha256",
    }
)

Box = surfaces.Box
Progress = Callable[[str], None]


class SourceSurfacesError(surfaces.SurfacesError):
    """Per-tile surfaces cannot be indexed, built, or verified; the message says why."""


@dataclass(frozen=True)
class TlmSpatialIndex:
    """In-memory spatial index of validated swissTLM3D features binned per 1 km haloed tile."""

    features: dict[str, list[dict]]
    tile_indices: dict[str, dict[str, list[int]]]

    def features_for_tile(self, tile: str) -> dict[str, list[dict]]:
        """Return `{layer: [feature, ...]}` in sorted UUID order for `tile` with its 12 m halo."""
        if tile not in self.tile_indices:
            raise SourceSurfacesError(f"tile {tile!r} is not in this spatial index")
        indices = self.tile_indices[tile]
        return {
            layer: [self.features[layer][idx] for idx in indices[layer]] for layer in sorted(LAYERS)
        }


def parse_tile(tile: str) -> tuple[int, int]:
    """Parse `<e km>-<n km>` into integer kilometre coordinates, or raise SourceSurfacesError."""
    match = TILE_ID.fullmatch(tile) if isinstance(tile, str) else None
    if match is None:
        raise SourceSurfacesError(f"invalid tile id {tile!r}: expected '<e km>-<n km>'")
    return int(match.group(1)), int(match.group(2))


def tile_box(tile: str) -> Box:
    """LV95 box `(e_min, e_max, n_min, n_max)` in metres for a 1 km `<e km>-<n km>` tile."""
    e_km, n_km = parse_tile(tile)
    return (
        float(e_km * TILE_M),
        float((e_km + 1) * TILE_M),
        float(n_km * TILE_M),
        float((n_km + 1) * TILE_M),
    )


def tile_halo_box(tile: str, halo_m: int = HALO_M) -> Box:
    """LV95 box of `tile` expanded on all sides by `halo_m` metres (default 12 m)."""
    e_min, e_max, n_min, n_max = tile_box(tile)
    return (e_min - halo_m, e_max + halo_m, n_min - halo_m, n_max + halo_m)


def tile_surfaces_dir(source_root: Path | str) -> Path:
    """Directory `<source_root>/surfaces` holding per-tile PNGs and sidecars."""
    return Path(source_root) / "surfaces"


def tile_classes_path(source_root: Path | str, tile: str) -> Path:
    """Path to `<source_root>/surfaces/<tile>_classes.png`."""
    parse_tile(tile)
    return tile_surfaces_dir(source_root) / f"{tile}_classes.png"


def tile_flow_path(source_root: Path | str, tile: str) -> Path:
    """Path to `<source_root>/surfaces/<tile>_flow.png`."""
    parse_tile(tile)
    return tile_surfaces_dir(source_root) / f"{tile}_flow.png"


def tile_sidecar_path(source_root: Path | str, tile: str) -> Path:
    """Path to `<source_root>/surfaces/<tile>.json`."""
    parse_tile(tile)
    return tile_surfaces_dir(source_root) / f"{tile}.json"


def _normalize_tiles(tiles: Iterable[str]) -> list[str]:
    """Validate and deduplicate `tiles` preserving order."""
    ordered: list[str] = []
    seen: set[str] = set()
    for tile in tiles:
        parse_tile(tile)
        if tile not in seen:
            seen.add(tile)
            ordered.append(tile)
    return ordered


def _resolve_workers(workers: int | None, task_count: int) -> int:
    """Validate and resolve the worker process count for `task_count` pending tiles."""
    if workers is not None:
        if type(workers) is not int or workers < 1:
            raise SourceSurfacesError(f"workers must be a positive integer, found {workers!r}")
        return min(workers, task_count) if task_count > 0 else 1
    return min(DEFAULT_WORKERS, task_count) if task_count > 0 else 1


def _box_mm(box: Box) -> tuple[int, int, int, int]:
    """Convert a metre box `(e_min, e_max, n_min, n_max)` to whole millimetres."""
    return tuple(
        surfaces._mm(val, name)
        for val, name in zip(box, ("e_min", "e_max", "n_min", "n_max"), strict=True)
    )


def _ceil_div(a: int, b: int) -> int:
    return -((-a) // b)


def _overlapping_tile_range(
    bbox_mm: tuple[int, int, int, int],
) -> tuple[range, range]:
    """Integer `(e_km, n_km)` ranges whose 12 m-haloed 1 km tiles overlap `bbox_mm`."""
    fe_min, fe_max, fn_min, fn_max = bbox_mm
    e_lo = _ceil_div(fe_min - TILE_MM - HALO_MM, TILE_MM)
    e_hi = (fe_max + HALO_MM) // TILE_MM
    n_lo = _ceil_div(fn_min - TILE_MM - HALO_MM, TILE_MM)
    n_hi = (fn_max + HALO_MM) // TILE_MM
    return range(e_lo, e_hi + 1), range(n_lo, n_hi + 1)


def _parse_tlm_feature(
    feature, layer: str, names: tuple[str, ...]
) -> tuple[dict, list[np.ndarray], bool]:
    """Validate and snap a fiona swissTLM3D feature to whole mm without filtering to a single box."""
    properties = feature.properties
    uuid = properties.get("UUID")
    if not isinstance(uuid, str) or not uuid:
        raise SourceSurfacesError(f"{layer}: a feature without a UUID")
    attributes: dict[str, int] = {}
    for name in names:
        value = properties.get(name)
        if type(value) is not int:
            raise SourceSurfacesError(f"{layer} {uuid}: {name} {value!r} is not an integer")
        attributes[name] = value
    geometry = feature.geometry
    if geometry is None:
        raise SourceSurfacesError(f"{layer} {uuid}: it has no geometry")
    kind, coordinates = geometry.type, geometry.coordinates
    if kind == "LineString":
        kind, coordinates = "MultiLineString", [coordinates]
    elif kind == "Polygon":
        kind, coordinates = "MultiPolygon", [coordinates]
    if kind not in ("MultiLineString", "MultiPolygon"):
        raise SourceSurfacesError(f"{layer} {uuid}: a {kind} is neither a line nor a polygon")
    if kind == "MultiLineString":
        snapped = [surfaces._snapped(part, layer, uuid) for part in coordinates]
        rings = snapped
    else:
        snapped = [
            [surfaces._snapped(ring, layer, uuid) for ring in polygon] for polygon in coordinates
        ]
        rings = [ring for polygon in snapped for ring in polygon]
    if not rings or not all(len(part) for part in rings):
        raise SourceSurfacesError(f"{layer} {uuid}: it has an empty part")
    return (
        {
            "uuid": uuid,
            "attributes": attributes,
            "geometry": {"type": kind, "coordinates": [surfaces._listed(part) for part in snapped]},
        },
        rings,
        kind == "MultiPolygon",
    )


def _rings_bbox_mm(rings: list[np.ndarray]) -> tuple[int, int, int, int]:
    """Axis-aligned whole-mm bounding box `(e_min, e_max, n_min, n_max)` across `rings`."""
    e_min = min(int(ring[:, 0].min()) for ring in rings)
    e_max = max(int(ring[:, 0].max()) for ring in rings)
    n_min = min(int(ring[:, 1].min()) for ring in rings)
    n_max = max(int(ring[:, 1].max()) for ring in rings)
    return e_min, e_max, n_min, n_max


def _read_tlm_for_tiles(path: Path, tiles: list[str], layers: dict) -> TlmSpatialIndex:
    """Open the zipped swissTLM3D FileGDB once and index all features meeting any haloed tile."""
    import fiona  # here only: importing source_surfaces must never load fiona/GDAL

    tile_coords = {tile: parse_tile(tile) for tile in tiles}
    coord_to_tile = {coord: tile for tile, coord in tile_coords.items()}
    tile_boxes_mm = {tile: _box_mm(tile_halo_box(tile)) for tile in tiles}

    e_kms = [e for e, _ in tile_coords.values()]
    n_kms = [n for _, n in tile_coords.values()]
    span_tiles = (max(e_kms) - min(e_kms) + 1) * (max(n_kms) - min(n_kms) + 1)
    use_overall = span_tiles <= SPARSE_MIN_SPAN_TILES or span_tiles <= SPARSE_SPAN_RATIO * len(
        tile_coords
    )

    if use_overall:
        overall = (
            float(min(e_kms) * TILE_M - HALO_M),
            float((max(e_kms) + 1) * TILE_M + HALO_M),
            float(min(n_kms) * TILE_M - HALO_M),
            float((max(n_kms) + 1) * TILE_M + HALO_M),
        )
        prefilters = [
            (
                overall[0] - PREFILTER_M,
                overall[2] - PREFILTER_M,
                overall[1] + PREFILTER_M,
                overall[3] + PREFILTER_M,
            )
        ]
    else:
        prefilters = []
        for tile in tiles:
            halo = tile_halo_box(tile)
            prefilters.append(
                (
                    halo[0] - PREFILTER_M,
                    halo[2] - PREFILTER_M,
                    halo[1] + PREFILTER_M,
                    halo[3] + PREFILTER_M,
                )
            )

    folder = surfaces._gdb_folder(path)
    uri = f"/vsizip/{path.resolve().as_posix()}/{folder}"
    try:
        present = fiona.listlayers(uri)
    except Exception as exc:
        raise SourceSurfacesError(f"{path}: cannot open the FileGDB {folder}: {exc}") from exc
    for layer in sorted(layers):
        if layer not in present:
            raise SourceSurfacesError(
                f"{path}: the FileGDB {folder} has no layer {layer} (it has {present})"
            )

    features_by_layer: dict[str, list[dict]] = {}
    tile_indices: dict[str, dict[str, list[int]]] = {
        tile: {layer: [] for layer in sorted(layers)} for tile in tiles
    }

    for layer in sorted(layers):
        names = layers[layer]
        candidates: list[tuple[dict, list[np.ndarray], bool, list[str]]] = []
        seen_fids: set[object] = set()
        seen_uuids: set[str] = set()

        with fiona.open(uri, layer=layer) as source:
            for prefilter in prefilters:
                for raw_feature in source.filter(bbox=prefilter):
                    fid = None if use_overall else getattr(raw_feature, "id", None)
                    if fid is not None:
                        if fid in seen_fids:
                            continue
                        seen_fids.add(fid)
                    parsed, rings, is_polygon = _parse_tlm_feature(raw_feature, layer, names)
                    uuid = parsed["uuid"]
                    if uuid in seen_uuids:
                        if not use_overall and fid is None:
                            continue
                        raise SourceSurfacesError(f"{path}: {layer} holds a UUID twice")
                    e_range, n_range = _overlapping_tile_range(_rings_bbox_mm(rings))
                    matched_tiles: list[str] = []
                    for e_km in e_range:
                        for n_km in n_range:
                            tile = coord_to_tile.get((e_km, n_km))
                            if tile is not None and surfaces._meets(
                                rings, tile_boxes_mm[tile], is_polygon
                            ):
                                matched_tiles.append(tile)
                    if not matched_tiles:
                        continue
                    seen_uuids.add(uuid)
                    candidates.append((parsed, rings, is_polygon, matched_tiles))

        candidates.sort(key=lambda item: item[0]["uuid"])
        layer_list: list[dict] = []
        for idx, (parsed, _rings, _is_polygon, matched_tiles) in enumerate(candidates):
            layer_list.append(parsed)
            for tile in matched_tiles:
                tile_indices[tile][layer].append(idx)
        features_by_layer[layer] = layer_list

    return TlmSpatialIndex(features=features_by_layer, tile_indices=tile_indices)


def build_tlm_index(
    path: Path | str,
    tiles: Iterable[str],
    layers: dict = LAYERS,
) -> TlmSpatialIndex:
    """Read `swisstlm3d` at `path` once and spatially index features for `tiles` (+ 12 m halo)."""
    tile_list = _normalize_tiles(tiles)
    if set(layers) != set(LAYERS):
        raise SourceSurfacesError(f"layers must be exactly {sorted(LAYERS)}")
    if not tile_list:
        return TlmSpatialIndex(
            features={layer: [] for layer in sorted(LAYERS)},
            tile_indices={},
        )
    return _read_tlm_for_tiles(Path(path), tile_list, layers)


def tile_surface_grids(features: dict, tile: str) -> tuple[np.ndarray, np.ndarray]:
    """Compute `(classes_grid, flow_grid)` for `tile` from `features` (queried with 12 m halo)."""
    box = tile_box(tile)
    classes_grid = surfaces.class_grid(features, box, CELL_M)
    flow_grid = surfaces.flow_grid(features, box, FLOW_CELL_M)
    return classes_grid, flow_grid


def _build_sidecar(
    tile: str,
    classes_grid: np.ndarray,
    classes_png: bytes,
    flow_grid: np.ndarray,
    flow_png: bytes,
    *,
    source: dict,
    world_sha256: str,
    tlm_entry_sha256: str,
) -> dict:
    e_min, e_max, n_min, n_max = tile_box(tile)
    return {
        "cell_m": float(CELL_M),
        "classes": dict(CLASSES),
        "classes_file": f"{tile}_classes.png",
        "classes_pixels_sha256": hashlib.sha256(np.ascontiguousarray(classes_grid)).hexdigest(),
        "classes_sha256": hashlib.sha256(classes_png).hexdigest(),
        "columns": CLASSES_PIXELS,
        "entry_sha256": tlm_entry_sha256,
        "flow_cell_m": float(FLOW_CELL_M),
        "flow_columns": FLOW_PIXELS,
        "flow_encoding": FLOW_ENCODING,
        "flow_file": f"{tile}_flow.png",
        "flow_pixels_sha256": hashlib.sha256(np.ascontiguousarray(flow_grid)).hexdigest(),
        "flow_rows": FLOW_PIXELS,
        "flow_sha256": hashlib.sha256(flow_png).hexdigest(),
        "lv95_box": {
            "e_max": float(e_max),
            "e_min": float(e_min),
            "n_max": float(n_max),
            "n_min": float(n_min),
        },
        "rows": CLASSES_PIXELS,
        "source": source,
        "tile": tile,
        "world_sha256": world_sha256,
    }


def _rasterize_and_write_tile(job: tuple) -> dict:
    """Worker entrypoint: rasterize one tile's classes & flow PNGs and write them atomically."""
    tile, tile_features, surfaces_dir_str, source, world_sha256, tlm_entry_sha256 = job
    folder = Path(surfaces_dir_str)
    classes_grid, flow_grid = tile_surface_grids(tile_features, tile)
    classes_png = surfaces.png_l8(classes_grid, MAX_CLASS, what="classes")
    flow_png = surfaces.png_l8(flow_grid, FLOW_CODES, what="flow codes")
    sidecar = _build_sidecar(
        tile,
        classes_grid,
        classes_png,
        flow_grid,
        flow_png,
        source=source,
        world_sha256=world_sha256,
        tlm_entry_sha256=tlm_entry_sha256,
    )
    surfaces._replace(folder / f"{tile}_classes.png", classes_png)
    surfaces._replace(folder / f"{tile}_flow.png", flow_png)
    surfaces._replace(folder / f"{tile}.json", surfaces._json_bytes(sidecar))
    return sidecar


def _expected_sidecar_metadata(
    tile: str, source: dict, world_sha256: str, tlm_entry_sha256: str
) -> dict:
    e_min, e_max, n_min, n_max = tile_box(tile)
    return {
        "cell_m": float(CELL_M),
        "classes": dict(CLASSES),
        "classes_file": f"{tile}_classes.png",
        "columns": CLASSES_PIXELS,
        "entry_sha256": tlm_entry_sha256,
        "flow_cell_m": float(FLOW_CELL_M),
        "flow_columns": FLOW_PIXELS,
        "flow_encoding": FLOW_ENCODING,
        "flow_file": f"{tile}_flow.png",
        "flow_rows": FLOW_PIXELS,
        "lv95_box": {
            "e_max": float(e_max),
            "e_min": float(e_min),
            "n_max": float(n_max),
            "n_min": float(n_min),
        },
        "rows": CLASSES_PIXELS,
        "source": source,
        "tile": tile,
        "world_sha256": world_sha256,
    }


def _tile_up_to_date(
    folder: Path,
    tile: str,
    *,
    source: dict,
    world_sha256: str,
    tlm_entry_sha256: str,
) -> dict | None:
    """Return the existing sidecar when all 3 tile outputs exist and match hashes, else None."""
    sidecar_path = folder / f"{tile}.json"
    classes_path = folder / f"{tile}_classes.png"
    flow_path = folder / f"{tile}_flow.png"
    if not (sidecar_path.is_file() and classes_path.is_file() and flow_path.is_file()):
        return None
    try:
        sidecar = json.loads(sidecar_path.read_bytes().decode("utf-8"))
    except (OSError, UnicodeDecodeError, ValueError):
        return None
    if not isinstance(sidecar, dict) or set(sidecar) != SIDECAR_KEYS:
        return None
    expected = _expected_sidecar_metadata(tile, source, world_sha256, tlm_entry_sha256)
    for key, value in expected.items():
        if sidecar.get(key) != value or type(sidecar.get(key)) is not type(value):
            return None
    for sha_key in (
        "classes_pixels_sha256",
        "classes_sha256",
        "flow_pixels_sha256",
        "flow_sha256",
    ):
        val = sidecar.get(sha_key)
        if not (isinstance(val, str) and surfaces.SHA256_HEX.fullmatch(val)):
            return None
    try:
        if surfaces._sha256_of(classes_path) != sidecar["classes_sha256"]:
            return None
        if surfaces._sha256_of(flow_path) != sidecar["flow_sha256"]:
            return None
    except surfaces.SurfacesError:
        return None
    return sidecar


def verify_tile_surfaces(
    source_root: Path | str,
    tile: str,
    *,
    world_sha256: str | None = None,
    tlm_entry_sha256: str | None = None,
    source: dict | None = None,
) -> dict:
    """Strictly verify `<tile>.json`, `<tile>_classes.png`, and `<tile>_flow.png`; return sidecar."""
    parse_tile(tile)
    folder = tile_surfaces_dir(source_root)
    sidecar_path = folder / f"{tile}.json"

    def fail(message: str) -> SourceSurfacesError:
        return SourceSurfacesError(f"{sidecar_path}: {message}")

    try:
        sidecar = json.loads(sidecar_path.read_bytes().decode("utf-8"))
    except OSError as exc:
        raise fail(f"cannot read sidecar: {exc}") from exc
    except (UnicodeDecodeError, ValueError) as exc:
        raise fail(f"not valid JSON: {exc}") from exc
    if not isinstance(sidecar, dict) or set(sidecar) != SIDECAR_KEYS:
        raise fail(f"sidecar must have exactly the keys {sorted(SIDECAR_KEYS)}")

    e_min, e_max, n_min, n_max = tile_box(tile)
    wanted: dict[str, object] = {
        "cell_m": float(CELL_M),
        "classes": dict(CLASSES),
        "classes_file": f"{tile}_classes.png",
        "columns": CLASSES_PIXELS,
        "flow_cell_m": float(FLOW_CELL_M),
        "flow_columns": FLOW_PIXELS,
        "flow_encoding": FLOW_ENCODING,
        "flow_file": f"{tile}_flow.png",
        "flow_rows": FLOW_PIXELS,
        "lv95_box": {
            "e_max": float(e_max),
            "e_min": float(e_min),
            "n_max": float(n_max),
            "n_min": float(n_min),
        },
        "rows": CLASSES_PIXELS,
        "tile": tile,
    }
    if world_sha256 is not None:
        wanted["world_sha256"] = world_sha256
    if tlm_entry_sha256 is not None:
        wanted["entry_sha256"] = tlm_entry_sha256
    if source is not None:
        wanted["source"] = source
    for key, value in wanted.items():
        if sidecar[key] != value or type(sidecar[key]) is not type(value):
            raise fail(f"{key} is {sidecar[key]!r}, expected {value!r}")

    _verify_png_asset(
        folder / sidecar["classes_file"],
        expected_shape=(CLASSES_PIXELS, CLASSES_PIXELS),
        max_code=MAX_CLASS,
        expected_png_sha=sidecar["classes_sha256"],
        expected_pixels_sha=sidecar["classes_pixels_sha256"],
        label="classes",
        fail=fail,
    )
    _verify_png_asset(
        folder / sidecar["flow_file"],
        expected_shape=(FLOW_PIXELS, FLOW_PIXELS),
        max_code=FLOW_CODES,
        expected_png_sha=sidecar["flow_sha256"],
        expected_pixels_sha=sidecar["flow_pixels_sha256"],
        label="flow",
        fail=fail,
    )
    return sidecar


def _verify_png_asset(
    path: Path,
    *,
    expected_shape: tuple[int, int],
    max_code: int,
    expected_png_sha: str,
    expected_pixels_sha: str,
    label: str,
    fail: Callable[[str], SourceSurfacesError],
) -> np.ndarray:
    try:
        data = path.read_bytes()
    except OSError as exc:
        raise fail(f"cannot read {path}: {exc}") from exc
    png_sha = hashlib.sha256(data).hexdigest()
    if png_sha != expected_png_sha:
        raise fail(f"{path} has SHA-256 {png_sha}, sidecar pins {expected_png_sha}")
    try:
        pixels = surfaces.read_png_l8(data)
    except surfaces.SurfacesError as exc:
        raise fail(f"{path}: {exc}") from exc
    if pixels.shape != expected_shape:
        raise fail(f"{path} is {pixels.shape[1]} × {pixels.shape[0]}, expected {expected_shape}")
    if int(pixels.max()) > max_code:
        raise fail(f"{path} holds {label} value {int(pixels.max())}, max is {max_code}")
    pixels_sha = hashlib.sha256(np.ascontiguousarray(pixels)).hexdigest()
    if pixels_sha != expected_pixels_sha:
        raise fail(f"{path} pixels have SHA-256 {pixels_sha}, sidecar pins {expected_pixels_sha}")
    return pixels


def read_tile_surfaces(source_root: Path | str, tile: str) -> tuple[np.ndarray, np.ndarray, dict]:
    """Read and verify `<tile>_classes.png`, `<tile>_flow.png`, and `<tile>.json`."""
    sidecar = verify_tile_surfaces(source_root, tile)
    folder = tile_surfaces_dir(source_root)
    classes = surfaces.read_png_l8((folder / sidecar["classes_file"]).read_bytes())
    flow = surfaces.read_png_l8((folder / sidecar["flow_file"]).read_bytes())
    return classes, flow, sidecar


def build_source_surfaces(
    world: World,
    datasets: dict,
    lock: dict,
    raw_root: Path | str,
    source_root: Path | str,
    tiles: Iterable[str] | None = None,
    *,
    area: str | None = None,
    workers: int | None = None,
    force: bool = False,
    progress: Progress | None = None,
) -> dict:
    """Build per-1 km-tile classes and 12 m-haloed flow PNGs + sidecars under `<source_root>/surfaces/`.

    Checks world axes/bytes, datasets config, swisstlm3d lock entry, provenance.json, and raw zip
    size + SHA-256 before creating anything under `source_root` or calling `progress`. Already
    built tiles whose sidecars and PNG SHA-256s match are skipped unless `force=True`.
    """
    say = progress or (lambda _message: None)
    if workers is not None and (type(workers) is not int or workers < 1):
        raise SourceSurfacesError(f"workers must be a positive integer, found {workers!r}")

    if tiles is not None:
        tile_list = _normalize_tiles(tiles)
    elif area is not None:
        tile_list = _normalize_tiles(area_tiles(world, area))
    elif len(world.areas) == 1:
        only_area = next(iter(world.areas))
        tile_list = _normalize_tiles(area_tiles(world, only_area))
    else:
        raise SourceSurfacesError("tiles or area must be specified when world has multiple areas")

    if world.mapping != OWNER_AXES:
        raise SourceSurfacesError(
            f"{world.path}: the surfaces support only the axes x = +e, y = +h, z = -n"
        )
    world_raw = read_config_bytes(world.path)
    if parse_world(world_raw, world.path) != world:
        raise SourceSurfacesError(
            f"{world.path}: the world config changed while surfaces were built"
        )
    world_sha256 = hashlib.sha256(world_raw).hexdigest()

    tlm = surfaces._dataset(datasets)
    entry = surfaces._locked_entry(lock, datasets, world, area or "")
    tlm_entry_sha256 = entry_sha256(entry)

    raw_folder = Path(raw_root) / DATASET / tlm["edition"]
    size = surfaces._provenance_size(raw_folder / PROVENANCE, tlm, entry)
    tlm_path = raw_folder / entry["file"]
    seen = surfaces._signature(tlm_path)
    if seen[0] != size:
        raise SourceSurfacesError(
            f"{tlm_path} is {seen[0]} bytes, {raw_folder / PROVENANCE} lists {size}; "
            f"`{surfaces.DOWNLOAD_COMMAND}` fetches it again"
        )
    say(f"checking the SHA-256 of {tlm_path}")
    actual = surfaces._sha256_of(tlm_path)
    if actual != entry["sha256"]:
        raise SourceSurfacesError(
            f"{tlm_path} has SHA-256 {actual}, provenance.json and the lock pin "
            f"{entry['sha256']}; `{surfaces.DOWNLOAD_COMMAND}` fetches it again"
        )

    source = {
        "attribution": tlm["attribution"],
        "collection": tlm["collection"],
        "dataset": DATASET,
        "edition": tlm["edition"],
        "file": entry["file"],
        "sha256": entry["sha256"],
    }

    out_dir = tile_surfaces_dir(source_root)
    results: dict[str, dict] = {}
    pending: list[str] = []
    skipped: list[str] = []
    for tile in tile_list:
        existing = (
            None
            if force
            else _tile_up_to_date(
                out_dir,
                tile,
                source=source,
                world_sha256=world_sha256,
                tlm_entry_sha256=tlm_entry_sha256,
            )
        )
        if existing is not None:
            results[tile] = existing
            skipped.append(tile)
        else:
            pending.append(tile)

    if pending:
        say(f"indexing {tlm_path} for {len(pending)} tile(s)")
        index = build_tlm_index(tlm_path, pending)
        if surfaces._signature(tlm_path) != seen:
            raise SourceSurfacesError(
                f"{tlm_path} changed while it was read (size, modification time or inode); "
                f"`{surfaces.DOWNLOAD_COMMAND}` fetches it again"
            )
        out_dir.mkdir(parents=True, exist_ok=True)
        resolved_workers = _resolve_workers(workers, len(pending))
        out_dir_str = str(out_dir)

        if resolved_workers == 1:
            for tile in pending:
                say(f"rasterizing surface tile {tile}")
                job = (
                    tile,
                    index.features_for_tile(tile),
                    out_dir_str,
                    source,
                    world_sha256,
                    tlm_entry_sha256,
                )
                results[tile] = _rasterize_and_write_tile(job)
        else:
            say(f"rasterizing {len(pending)} surface tile(s) across {resolved_workers} workers")
            max_in_flight = resolved_workers * 2
            pending_iter = iter(pending)
            in_flight: dict = {}
            with ProcessPoolExecutor(max_workers=resolved_workers) as pool:
                for _ in range(min(max_in_flight, len(pending))):
                    tile = next(pending_iter)
                    job = (
                        tile,
                        index.features_for_tile(tile),
                        out_dir_str,
                        source,
                        world_sha256,
                        tlm_entry_sha256,
                    )
                    in_flight[pool.submit(_rasterize_and_write_tile, job)] = tile
                while in_flight:
                    done, _ = wait(in_flight, return_when=FIRST_COMPLETED)
                    for future in done:
                        tile = in_flight.pop(future)
                        results[tile] = future.result()
                        next_tile = next(pending_iter, None)
                        if next_tile is not None:
                            job = (
                                next_tile,
                                index.features_for_tile(next_tile),
                                out_dir_str,
                                source,
                                world_sha256,
                                tlm_entry_sha256,
                            )
                            in_flight[pool.submit(_rasterize_and_write_tile, job)] = next_tile

        for leftover in out_dir.glob("*.part"):
            leftover.unlink()

    ordered_tiles = {tile: results[tile] for tile in tile_list}
    return {
        "built": pending,
        "entry_sha256": tlm_entry_sha256,
        "skipped": skipped,
        "source": source,
        "tiles": ordered_tiles,
        "world_sha256": world_sha256,
    }
