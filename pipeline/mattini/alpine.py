"""The alpine ring: 10 m heights, 2 m colour, and 10 m far capture shadows (v0.7.0-03; SPEC §8).

Builds three outputs for the configured area from the already-locked `swissaltiregio` and
`swissimage_far` inputs:
- `alpine/<area>.f32`: little-endian float32 row-major heights on exact `spacing_m` (10 m) LV95
  coordinates over the area box grown by `margins_m`, each vertex the exact mean of samples in the
  closed square `[E - s/2, E + s/2] × [N - s/2, N + s/2]` minus `height_offset_m`, with vertices
  strictly inside the area box cut as quiet NaN (`0x7FC00000`).
- `photo/<area>_alpine.jpg`: native `colour.cell_m` (2 m) SWISSIMAGE mosaic over the alpine box
  from `swissimage_far` tiles, filling `absent` cells by `band_m` altitude band mean (half-up
  integer mean, nearest band below then above), plus `photo/<area>_alpine.jpg.import`.
- `alpine/<area>_shadows.png`: `shadows.cell_m` (10 m) far capture-shadow mask over the
  surroundings box at `config/shadows.json`'s sun and threshold using physical-distance marching,
  inset by one cell and forced `0` on `absent` cells, plus `alpine/<area>_shadows.png.import`.
- `alpine/<area>.json`: 29-key sidecar describing dimensions, boxes, paths, checksums, and sources.
"""

from __future__ import annotations

import hashlib
import json
import math
import os
import re
import zlib
from collections.abc import Callable
from dataclasses import dataclass
from pathlib import Path

import numpy as np
import rasterio
from rasterio.errors import RasterioError
from rasterio.io import MemoryFile

from mattini import surroundings
from mattini.download import FARPHOTO, PROVENANCE, REGIO, TILE_M, DownloadError
from mattini.lock import entries_sha256, entry_sha256, fit_problem, shape_problem
from mattini.photo import KEEP_IMPORT, encode_jpeg, jpeg_encoder
from mattini.shadows import SHADOWS_CONFIG_NAME, ShadowsError, check_shadows_config, inset, png_mask
from mattini.surfaces import SurfacesError, read_png_l8
from mattini.surroundings import (
    DATASETS_CONFIG_NAME,
    NAN_BITS,
    SHA256_HEX,
    SURROUNDINGS_CONFIG_NAME,
    Grid,
    SurroundingsError,
    check_surroundings_config,
    expected_problem,
    read_lock,
    regio_config,
    regio_provenance_tiles,
    regio_tile_bytes,
    regio_tile_samples,
    surroundings_grid,
)
from mattini.terrain import (
    AREA_NAME,
    OWNER_AXES,
    check_computed_for,
    configured_area,
    inputs_refusal,
    world_refusal,
)
from mattini.world import REPO, World, parse_world, read_config_bytes

ALPINE_CONFIG_PATH = REPO / "config" / "alpine.json"
ALPINE_CONFIG_NAME = "config/alpine.json"
SCHEMA = 1
DATASET = FARPHOTO
HEIGHTS_FORMAT = "f32-le"
COLOUR_FORMAT = "jpeg"
SHADOWS_FORMAT = "png-l8"
TILE_EPSG = 2056
TILE_BANDS = 3
STEP_COMMAND = "python -m mattini alpine"
LOCK_REGIO_COMMAND = "python -m mattini lock regio"
LOCK_FARPHOTO_COMMAND = "python -m mattini lock farphoto"
DOWNLOAD_REGIO_COMMAND = surroundings.DOWNLOAD_COMMAND
DOWNLOAD_FARPHOTO_COMMAND = "python -m mattini download farphoto"

AREA_CONFIG_KEYS = {
    "colour",
    "computed_for",
    "expected_columns",
    "expected_lv95_box",
    "expected_rows",
    "expected_sha256",
    "margins_m",
    "shadows",
    "spacing_m",
}
MARGIN_KEYS = {"west", "east", "south", "north"}
BOX_KEYS = {"e_max", "e_min", "n_max", "n_min"}
COLOUR_CONFIG_KEYS = {
    "band_m",
    "cell_m",
    "computed_for",
    "expected_columns",
    "expected_filled_fraction",
    "expected_pixels_sha256",
    "expected_rows",
    "expected_sha256",
}
SHADOWS_CONFIG_KEYS = {
    "cell_m",
    "computed_for",
    "expected_columns",
    "expected_pixels_sha256",
    "expected_png_sha256",
    "expected_rows",
}
BLOCK_KEYS = {
    "area",
    "colour_cell_m",
    "colour_columns",
    "colour_file",
    "colour_format",
    "colour_pixels_sha256",
    "colour_rows",
    "colour_sha256",
    "colour_source",
    "columns",
    "cut_box",
    "file",
    "filled_fraction",
    "format",
    "lv95_box",
    "rows",
    "sha256",
    "shadows_box",
    "shadows_cell_m",
    "shadows_columns",
    "shadows_file",
    "shadows_format",
    "shadows_pixels_sha256",
    "shadows_rows",
    "shadows_sha256",
    "source",
    "spacing_m",
    "sun",
    "world_sha256",
}
HEIGHTS_SOURCE_KEYS = {"attribution", "collection", "dataset", "edition", "entry_sha256"}
COLOUR_SOURCE_KEYS = {"attribution", "collection", "dataset", "edition"}
FAR_TILE_ID = re.compile(r"([0-9]+)-([0-9]+)")

Box = tuple[int, int, int, int]  # e_min, e_max, n_min, n_max in whole metres
Progress = Callable[[str], None]


class AlpineError(ValueError):
    """The alpine ring cannot be built or no longer matches its inputs; the message says why."""


@dataclass(frozen=True)
class _Plan:
    """Validated geometry, config blocks, datasets, and locked tile lists for the alpine step."""

    area: str
    settings: dict
    colour: dict
    shadows: dict
    sun: dict
    threshold_m: float
    spacing: int
    cut: Box
    box: Box
    columns: int
    rows: int
    sur_grid: Grid
    colour_cell: int
    colour_columns: int
    colour_rows: int
    shadows_cell: int
    shadows_columns: int
    shadows_rows: int
    regio: dict
    far: dict
    regio_tiles: list[str]
    far_tiles: list[str]


def load_alpine_config(path: Path | str = ALPINE_CONFIG_PATH) -> dict:
    """Read and validate `config/alpine.json`; an error names the file."""
    path = Path(path)
    try:
        data = json.loads(path.read_bytes().decode("utf-8"))
    except OSError as exc:
        raise AlpineError(f"{path}: cannot read the alpine config: {exc}") from exc
    except (UnicodeDecodeError, ValueError) as exc:
        raise AlpineError(f"{path}: not valid JSON: {exc}") from exc
    check_alpine_config(data, path)
    return data


def _finite_number(value: object) -> bool:
    if type(value) not in (int, float):
        return False
    try:
        return math.isfinite(value)
    except OverflowError:
        return False


def _check_sha256_hex(value: object, label: str, fail: Callable[[str], AlpineError]) -> None:
    if not (isinstance(value, str) and SHA256_HEX.fullmatch(value)):
        raise fail(f"{label} must be a SHA-256 in 64 lower-case hex characters, found {value!r}")


def _check_positive_int(value: object, label: str, fail: Callable[[str], AlpineError]) -> int:
    if type(value) is not int or value < 1:
        raise fail(f"{label} must be a positive whole number, found {value!r}")
    return value


def check_alpine_config(data: object, where: Path | str = "the alpine config") -> None:
    """Refuse an alpine config that is not schema 1 with one well-formed area."""

    def fail(message: str) -> AlpineError:
        return AlpineError(f"{where}: {message}")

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
        spacing = _check_positive_int(area["spacing_m"], f"area {name!r}: spacing_m", fail)
        _check_margins(area["margins_m"], spacing, name, fail)
        _check_positive_int(area["expected_columns"], f"area {name!r}: expected_columns", fail)
        _check_positive_int(area["expected_rows"], f"area {name!r}: expected_rows", fail)
        _check_lv95_box(area["expected_lv95_box"], name, fail)
        _check_sha256_hex(area["expected_sha256"], f"area {name!r}: expected_sha256", fail)
        check_computed_for(area["computed_for"], name, fail)
        _check_colour_config(area["colour"], name, fail)
        _check_shadows_config(area["shadows"], name, fail)


def _check_margins(
    margins: object, spacing: int, name: str, fail: Callable[[str], AlpineError]
) -> None:
    if not isinstance(margins, dict) or set(margins) != MARGIN_KEYS:
        raise fail(f"area {name!r}: margins_m must have exactly the keys {sorted(MARGIN_KEYS)}")
    for side in sorted(MARGIN_KEYS):
        val = margins[side]
        if type(val) is not int or val < 0 or val % spacing:
            raise fail(
                f"area {name!r}: margins_m[{side!r}] must be a non-negative integer multiple of "
                f"spacing_m {spacing}, found {val!r}"
            )


def _check_lv95_box(box: object, name: str, fail: Callable[[str], AlpineError]) -> None:
    if not isinstance(box, dict) or set(box) != BOX_KEYS:
        raise fail(
            f"area {name!r}: expected_lv95_box must have exactly the keys {sorted(BOX_KEYS)}"
        )
    for key in sorted(BOX_KEYS):
        if not _finite_number(box[key]):
            raise fail(
                f"area {name!r}: expected_lv95_box[{key!r}] must be a finite number, "
                f"found {box[key]!r}"
            )
    if box["e_min"] >= box["e_max"] or box["n_min"] >= box["n_max"]:
        raise fail(f"area {name!r}: expected_lv95_box {box!r} must have min < max on both axes")


def _check_colour_config(colour: object, name: str, fail: Callable[[str], AlpineError]) -> None:
    if not isinstance(colour, dict) or set(colour) != COLOUR_CONFIG_KEYS:
        raise fail(f"area {name!r}: colour must have exactly the keys {sorted(COLOUR_CONFIG_KEYS)}")
    for key in ("band_m", "cell_m", "expected_columns", "expected_rows"):
        _check_positive_int(colour[key], f"area {name!r}: colour {key}", fail)
    fraction = colour["expected_filled_fraction"]
    if type(fraction) is not float or not math.isfinite(fraction) or not 0.0 <= fraction <= 1.0:
        raise fail(
            f"area {name!r}: colour expected_filled_fraction must be a float from 0 to 1, "
            f"found {fraction!r}"
        )
    for key in ("expected_pixels_sha256", "expected_sha256"):
        _check_sha256_hex(colour[key], f"area {name!r}: colour {key}", fail)
    check_computed_for(colour["computed_for"], name, lambda msg: fail(f"colour: {msg}"))


def _check_shadows_config(shd: object, name: str, fail: Callable[[str], AlpineError]) -> None:
    if not isinstance(shd, dict) or set(shd) != SHADOWS_CONFIG_KEYS:
        raise fail(
            f"area {name!r}: shadows must have exactly the keys {sorted(SHADOWS_CONFIG_KEYS)}"
        )
    for key in ("cell_m", "expected_columns", "expected_rows"):
        _check_positive_int(shd[key], f"area {name!r}: shadows {key}", fail)
    for key in ("expected_pixels_sha256", "expected_png_sha256"):
        _check_sha256_hex(shd[key], f"area {name!r}: shadows {key}", fail)
    check_computed_for(shd["computed_for"], name, lambda msg: fail(f"shadows: {msg}"))


def build_alpine(
    world: World,
    datasets: dict,
    lock: dict,
    alpine_config: dict,
    surroundings_config: dict,
    shadows_config: dict,
    raw_root: Path | str,
    out_dir: Path | str,
    *,
    progress: Progress | None = None,
) -> dict:
    """Build the configured area's alpine heights, 2 m colour, and far capture shadows."""
    say = progress or (lambda message: None)
    world_raw = read_config_bytes(world.path)
    if parse_world(world_raw, world.path) != world:
        raise AlpineError(f"{world.path}: the world config changed while the alpine ring was built")
    world_sha256 = hashlib.sha256(world_raw).hexdigest()
    plan = _checked(
        world,
        world_sha256,
        datasets,
        lock,
        alpine_config,
        surroundings_config,
        shadows_config,
    )

    regio_entry = lock["datasets"][REGIO]
    far_entry = lock["datasets"][DATASET]
    regio_dir = Path(raw_root) / REGIO / plan.regio["edition"]
    far_dir = Path(raw_root) / DATASET / plan.far["edition"]
    try:
        regio_listed = regio_provenance_tiles(
            regio_dir / PROVENANCE, plan.regio, plan.regio_tiles, regio_entry["tiles"]
        )
    except SurroundingsError as exc:
        raise AlpineError(str(exc)) from exc
    _check_far_provenance(far_dir / PROVENANCE, plan, far_entry)

    heights_bytes, shadows_cents = _read_regio_and_heights(
        plan, regio_entry, regio_dir, regio_listed, world.height_offset, say
    )
    colour_bytes, colour_pixels_sha256, filled_fraction = _build_colour(
        plan, far_entry, far_dir, shadows_cents, say
    )
    shadows_png, shadows_pixels_sha256 = _build_shadows(plan, far_entry, shadows_cents, say)
    del shadows_cents

    block = {
        "area": plan.area,
        "colour_cell_m": float(plan.colour_cell),
        "colour_columns": plan.colour_columns,
        "colour_file": f"photo/{plan.area}_alpine.jpg",
        "colour_format": COLOUR_FORMAT,
        "colour_pixels_sha256": colour_pixels_sha256,
        "colour_rows": plan.colour_rows,
        "colour_sha256": hashlib.sha256(colour_bytes).hexdigest(),
        "colour_source": _colour_source(plan.far),
        "columns": plan.columns,
        "cut_box": _box_block(plan.cut),
        "file": f"alpine/{plan.area}.f32",
        "filled_fraction": filled_fraction,
        "format": HEIGHTS_FORMAT,
        "lv95_box": _box_block(plan.box),
        "rows": plan.rows,
        "sha256": hashlib.sha256(heights_bytes).hexdigest(),
        "shadows_box": _box_block(plan.sur_grid.box),
        "shadows_cell_m": float(plan.shadows_cell),
        "shadows_columns": plan.shadows_columns,
        "shadows_file": f"alpine/{plan.area}_shadows.png",
        "shadows_format": SHADOWS_FORMAT,
        "shadows_pixels_sha256": shadows_pixels_sha256,
        "shadows_rows": plan.shadows_rows,
        "shadows_sha256": hashlib.sha256(shadows_png).hexdigest(),
        "source": _heights_source(plan.regio, regio_entry),
        "spacing_m": float(plan.spacing),
        "sun": dict(plan.sun),
        "world_sha256": world_sha256,
    }
    removed = _write_files(out_dir, plan.area, heights_bytes, colour_bytes, shadows_png, block)
    say(f"wrote {Path(out_dir) / block['file']} ({plan.columns} × {plan.rows} vertices)")
    if removed:
        say(f"removed {removed} .part file{'' if removed == 1 else 's'} left behind")
    return block


def built_alpine_block(
    out_dir: Path | str,
    alpine_config: dict,
    surroundings_config: dict,
    shadows_config: dict,
    world: World,
    world_sha256: str,
    datasets: dict,
    lock: dict | Path | str,
) -> dict | None:
    """Validate built alpine files in `out_dir` and return the 29-key block, or None if absent."""
    check_alpine_config(alpine_config, ALPINE_CONFIG_NAME)
    _check_companion_configs(surroundings_config, shadows_config)
    area = configured_area(alpine_config)
    path = Path(out_dir) / "alpine" / f"{area}.json"
    if not path.exists():
        return None

    def fail(message: str) -> AlpineError:
        return AlpineError(f"{path}: {message}; `{STEP_COMMAND}` rebuilds the alpine ring")

    _check_world_refusals(area, world_sha256, alpine_config["areas"][area])
    try:
        tile_lock = read_lock(lock)
    except SurroundingsError as exc:
        raise AlpineError(str(exc)) from exc

    plan = _checked(
        world,
        world_sha256,
        datasets,
        tile_lock,
        alpine_config,
        surroundings_config,
        shadows_config,
    )
    block = _load_and_check_sidecar(path, plan, world_sha256, tile_lock, fail)
    _verify_built_files(out_dir, plan, block, fail)
    return block


inspect_alpine = built_alpine_block


def _check_world_refusals(area: str, world_sha256: str, settings: dict) -> None:
    """Refuse a changed world before lock reads, geometry, or datasets checks."""
    for label, block in (
        ("heights", settings["computed_for"]),
        ("colour", settings["colour"]["computed_for"]),
        ("shadows", settings["shadows"]["computed_for"]),
    ):
        problem = world_refusal(ALPINE_CONFIG_NAME, block, world_sha256)
        if problem:
            raise AlpineError(f"area {area!r} ({label}): {problem}")


def _check_companion_configs(surroundings_config: dict, shadows_config: dict) -> None:
    try:
        check_surroundings_config(surroundings_config, SURROUNDINGS_CONFIG_NAME)
    except SurroundingsError as exc:
        raise AlpineError(str(exc)) from exc
    try:
        check_shadows_config(shadows_config, SHADOWS_CONFIG_NAME)
    except ShadowsError as exc:
        raise AlpineError(str(exc)) from exc


def _checked(
    world: World,
    world_sha256: str,
    datasets: dict,
    lock: object,
    alpine_config: dict,
    surroundings_config: dict,
    shadows_config: dict,
) -> _Plan:
    check_alpine_config(alpine_config, ALPINE_CONFIG_NAME)
    _check_companion_configs(surroundings_config, shadows_config)
    area = configured_area(alpine_config)
    settings = alpine_config["areas"][area]
    _check_world_refusals(area, world_sha256, settings)
    if configured_area(surroundings_config) != area:
        raise AlpineError(
            f"{SURROUNDINGS_CONFIG_NAME}: area must match {ALPINE_CONFIG_NAME}'s {area!r}"
        )
    if configured_area(shadows_config) != area:
        raise AlpineError(f"{SHADOWS_CONFIG_NAME}: area must match {ALPINE_CONFIG_NAME}'s {area!r}")
    if world.mapping != OWNER_AXES:
        raise AlpineError(
            f"{world.path}: the alpine ring supports only the axes x = +e, y = +h, z = -n"
        )
    if area not in world.areas:
        raise AlpineError(f"{world.path}: no area named {area!r} for the alpine config's area")

    sur_settings = surroundings_config["areas"][area]
    spacing = settings["spacing_m"]
    cut = _area_box_on_lattice(world, area, spacing)
    margins = settings["margins_m"]
    box = (
        cut[0] - margins["west"],
        cut[1] + margins["east"],
        cut[2] - margins["south"],
        cut[3] + margins["north"],
    )
    columns = (box[1] - box[0]) // spacing + 1
    rows = (box[3] - box[2]) // spacing + 1

    try:
        sur_grid = surroundings_grid(
            world, area, sur_settings, lambda message: AlpineError(message)
        )
    except SurroundingsError as exc:
        raise AlpineError(str(exc)) from exc

    if (
        box[0] < sur_grid.box[0]
        or box[1] > sur_grid.box[1]
        or box[2] < sur_grid.box[2]
        or box[3] > sur_grid.box[3]
    ):
        raise AlpineError(
            f"{ALPINE_CONFIG_NAME}: area {area!r} box {list(box)} must lie inside "
            f"{SURROUNDINGS_CONFIG_NAME} box {list(sur_grid.box)}"
        )
    if any(corner % sur_grid.spacing for corner in box):
        raise AlpineError(
            f"{ALPINE_CONFIG_NAME}: area {area!r} box {list(box)} must align with "
            f"{SURROUNDINGS_CONFIG_NAME} spacing_m {sur_grid.spacing}"
        )

    regio = _regio_config(datasets)
    far = _far_config(datasets)

    colour = settings["colour"]
    colour_cell = colour["cell_m"]
    shd = settings["shadows"]
    shadows_cell = shd["cell_m"]
    _check_cell_alignment(area, box, sur_grid.box, colour_cell, shadows_cell, regio, far)

    colour_columns = (box[1] - box[0]) // colour_cell
    colour_rows = (box[3] - box[2]) // colour_cell
    shadows_columns = (sur_grid.box[1] - sur_grid.box[0]) // shadows_cell
    shadows_rows = (sur_grid.box[3] - sur_grid.box[2]) // shadows_cell

    _check_expected(
        area,
        settings,
        box,
        columns,
        rows,
        colour_columns,
        colour_rows,
        shadows_columns,
        shadows_rows,
        sur_grid,
        sur_settings,
    )
    _check_locks_and_inputs(area, world, datasets, lock, surroundings_config, settings)

    return _Plan(
        area=area,
        settings=settings,
        colour=colour,
        shadows=shd,
        sun=shadows_config["sun"],
        threshold_m=float(shadows_config["threshold_m"]),
        spacing=spacing,
        cut=cut,
        box=box,
        columns=columns,
        rows=rows,
        sur_grid=sur_grid,
        colour_cell=colour_cell,
        colour_columns=colour_columns,
        colour_rows=colour_rows,
        shadows_cell=shadows_cell,
        shadows_columns=shadows_columns,
        shadows_rows=shadows_rows,
        regio=regio,
        far=far,
        regio_tiles=sorted(lock["datasets"][REGIO]["tiles"]),
        far_tiles=list(lock["datasets"][DATASET]["tiles"]),
    )


def _area_box_on_lattice(world: World, area: str, spacing: int) -> Box:
    corners = []
    for name, value in zip(("e_min", "e_max", "n_min", "n_max"), world.area(area), strict=True):
        if not (float(value).is_integer() and int(value) % spacing == 0):
            raise AlpineError(
                f"{world.path}: area {area!r}: {name} {value!r} is not a multiple of the "
                f"{spacing} m spacing"
            )
        corners.append(int(value))
    return (corners[0], corners[1], corners[2], corners[3])


def _regio_config(datasets: object) -> dict:
    try:
        return regio_config(datasets, lambda message: AlpineError(message))
    except SurroundingsError as exc:
        raise AlpineError(str(exc)) from exc


def _far_config(datasets: object) -> dict:
    config = datasets.get(DATASET) if isinstance(datasets, dict) else None
    if not isinstance(config, dict):
        raise AlpineError(f"{DATASETS_CONFIG_NAME} has no {DATASET!r} dataset")
    for key in ("attribution", "collection", "edition"):
        if not (isinstance(config.get(key), str) and config[key]):
            raise AlpineError(
                f"{DATASETS_CONFIG_NAME}: {DATASET} {key} must be a text, found {config.get(key)!r}"
            )
    resolution = config.get("resolution_m")
    if type(resolution) is not int or resolution < 1 or TILE_M % resolution:
        raise AlpineError(
            f"{DATASETS_CONFIG_NAME}: {DATASET} resolution_m must be a positive integer dividing "
            f"{TILE_M}, found {resolution!r}"
        )
    return config


def _check_cell_alignment(
    area: str,
    box: Box,
    sur_box: Box,
    colour_cell: int,
    shadows_cell: int,
    regio: dict,
    far: dict,
) -> None:
    regio_res = regio["resolution_m"]
    far_res = far["resolution_m"]
    if (
        colour_cell != far_res
        or TILE_M % colour_cell
        or regio_res % colour_cell
        or any(corner % colour_cell or corner % regio_res for corner in box)
    ):
        raise AlpineError(
            f"{ALPINE_CONFIG_NAME}: area {area!r}: colour cell_m {colour_cell} must equal "
            f"{DATASET} resolution_m ({far_res}), divide {REGIO} resolution_m ({regio_res}) and "
            f"{TILE_M}, and align with box {list(box)}"
        )
    if shadows_cell != regio_res or TILE_M % shadows_cell or any(c % shadows_cell for c in sur_box):
        raise AlpineError(
            f"{ALPINE_CONFIG_NAME}: area {area!r}: shadows cell_m {shadows_cell} must equal "
            f"{REGIO} resolution_m ({regio_res}), divide {TILE_M}, and align with {list(sur_box)}"
        )


def _check_expected(
    area: str,
    settings: dict,
    box: Box,
    columns: int,
    rows: int,
    colour_columns: int,
    colour_rows: int,
    shadows_columns: int,
    shadows_rows: int,
    sur_grid: Grid,
    sur_settings: dict,
) -> None:

    checks = (
        ("expected_lv95_box", _box_block(box), settings["expected_lv95_box"]),
        ("expected_columns", columns, settings["expected_columns"]),
        ("expected_rows", rows, settings["expected_rows"]),
        ("colour.expected_columns", colour_columns, settings["colour"]["expected_columns"]),
        ("colour.expected_rows", colour_rows, settings["colour"]["expected_rows"]),
        ("shadows.expected_columns", shadows_columns, settings["shadows"]["expected_columns"]),
        ("shadows.expected_rows", shadows_rows, settings["shadows"]["expected_rows"]),
    )
    for key, built, expected in checks:
        if built != expected:
            raise AlpineError(
                f"area {area!r}: {key} built from the world config is {built!r}, "
                f"{ALPINE_CONFIG_NAME} expects {expected!r}. A changed area or margin is a "
                f"design change: design recomputes the expected values (docs/SPEC.md §8)"
            )
    sur_problem = expected_problem(sur_grid, sur_settings)
    if sur_problem:
        raise AlpineError(sur_problem)


def _check_locks_and_inputs(
    area: str,
    world: World,
    datasets: dict,
    lock: object,
    surroundings_config: dict,
    settings: dict,
) -> None:
    try:
        for name in (REGIO, DATASET):
            problem = fit_problem(
                lock, datasets, world, area, name, surroundings=surroundings_config
            )
            if problem:
                raise AlpineError(problem)
    except DownloadError as exc:
        raise AlpineError(str(exc)) from exc
    problem = shape_problem(lock)
    if problem:
        raise AlpineError(problem)

    regio_entry = lock["datasets"][REGIO]
    problem = inputs_refusal(ALPINE_CONFIG_NAME, settings["computed_for"], REGIO, regio_entry)
    if problem:
        raise AlpineError(f"area {area!r}: {problem}")
    both_sha = entries_sha256(lock, (REGIO, DATASET))
    for part in ("colour", "shadows"):
        recorded = settings[part]["computed_for"]["inputs_sha256"]
        if recorded != both_sha:
            raise AlpineError(
                f"area {area!r} ({part}): the expected values in {ALPINE_CONFIG_NAME} were "
                f"computed from {REGIO} and {DATASET} lock entries with SHA-256 {recorded}; "
                f"config/datasets.lock.json's entries now have {both_sha}. Adopting new inputs "
                f"is a design change: design recomputes the expected values (docs/SPEC.md §5, §8)"
            )


def _check_far_provenance(path: Path, plan: _Plan, entry: dict) -> None:
    def fail(message: str) -> AlpineError:
        return AlpineError(
            f"{path}: {message}; `{DOWNLOAD_FARPHOTO_COMMAND}` downloads what it asks for"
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
        wanted = DATASET if key == "dataset" else plan.far[key]
        if provenance.get(key) != wanted:
            raise fail(f"it lists {key} {provenance.get(key)!r}, the config asks for {wanted!r}")
    if provenance.get("absent") != entry["absent"]:
        raise fail(
            f"it lists absent cells {provenance.get('absent')!r}, lock records {entry['absent']!r}"
        )
    entries = provenance.get("tiles")
    if not isinstance(entries, list) or not all(isinstance(item, dict) for item in entries):
        raise fail("its tiles are not a list of objects")
    listed = [item.get("tile") for item in entries]
    if listed != plan.far_tiles:
        raise fail("its tiles list does not match the lock")
    for item in entries:
        tile, name, sha256 = item["tile"], item.get("file"), item.get("sha256")
        pinned = entry["tiles"][tile]
        if name != pinned["file"] or sha256 != pinned["sha256"]:
            raise fail(
                f"tile {tile}: it lists {name!r} with SHA-256 {sha256!r}, lock pins "
                f"{pinned['file']!r} with SHA-256 {pinned['sha256']!r}"
            )


def _read_regio_and_heights(
    plan: _Plan,
    regio_entry: dict,
    regio_dir: Path,
    listed: dict[str, dict],
    offset: float,
    say: Progress,
) -> tuple[bytes, np.ndarray]:
    sums = np.zeros((plan.rows, plan.columns), dtype=np.int64)
    counts = np.zeros((plan.rows, plan.columns), dtype=np.int64)
    s_box = plan.sur_grid.box
    regio_res = plan.regio["resolution_m"]
    shadows_cents = np.zeros((plan.shadows_rows, plan.shadows_columns), dtype=np.int64)
    shadows_found = np.zeros((plan.shadows_rows, plan.shadows_columns), dtype=bool)

    try:
        for tile in plan.regio_tiles:
            path = regio_dir / listed[tile]["file"]
            say(f"reading {path}")
            raw = regio_tile_bytes(path, tile)
            actual = hashlib.sha256(raw).hexdigest()
            pinned_sha = regio_entry["tiles"][tile]["sha256"]
            if actual != pinned_sha:
                raise AlpineError(
                    f"tile {tile}: {path} has SHA-256 {actual}, provenance.json and the lock pin "
                    f"{pinned_sha}; `{DOWNLOAD_REGIO_COMMAND}` fetches it again"
                )
            x, y, centimetres = regio_tile_samples(
                data=raw, tile=tile, path=path, resolution=regio_res
            )
            del raw
            _accumulate_closed(
                plan.box, plan.spacing, plan.columns, plan.rows, x, y, centimetres, sums, counts
            )
            _accumulate_cells(
                s_box,
                regio_res,
                plan.shadows_columns,
                plan.shadows_rows,
                x,
                y,
                centimetres,
                shadows_cents,
                shadows_found,
            )
    except SurroundingsError as exc:
        raise AlpineError(str(exc)) from exc

    say(f"computing {plan.columns} × {plan.rows} alpine vertices at {plan.spacing} m")
    cut = _cut_mask(plan.box, plan.cut, plan.spacing, plan.columns, plan.rows)
    missing_h = np.argwhere((counts == 0) & ~cut)
    if len(missing_h):
        row, column = (int(v) for v in missing_h[0])
        e_pt = plan.box[0] + column * plan.spacing
        n_pt = plan.box[3] - row * plan.spacing
        raise AlpineError(
            f"vertex (row {row}, column {column}) at LV95 ({e_pt}, {n_pt}) has no sample "
            f"({len(missing_h)} such vertices); `{DOWNLOAD_REGIO_COMMAND}` fetches the tiles again"
        )
    missing_s = np.argwhere(~shadows_found)
    if len(missing_s):
        row, column = (int(v) for v in missing_s[0])
        e_pt = s_box[0] + plan.shadows_cell // 2 + plan.shadows_cell * column
        n_pt = s_box[3] - plan.shadows_cell // 2 - plan.shadows_cell * row
        raise AlpineError(
            f"shadow cell (row {row}, column {column}) at LV95 ({e_pt}, {n_pt}) has no "
            f"swissALTIRegio sample ({len(missing_s)} such cells); "
            f"`{DOWNLOAD_REGIO_COMMAND}` fetches the tiles again"
        )

    mean = sums / (100.0 * np.maximum(counts, 1))
    heights = (mean - float(offset)).astype("<f4")
    heights.view("<u4")[cut] = NAN_BITS
    heights_bytes = heights.tobytes()
    actual_sha = hashlib.sha256(heights_bytes).hexdigest()
    expected_sha = plan.settings["expected_sha256"]
    if actual_sha != expected_sha:
        raise AlpineError(
            f"area {plan.area!r}: the alpine heights built here have SHA-256 {actual_sha}, "
            f"{ALPINE_CONFIG_NAME} expects {expected_sha}; nothing was written"
        )
    say(f"the alpine heights have the SHA-256 {ALPINE_CONFIG_NAME} expects, {expected_sha}")
    return heights_bytes, shadows_cents


def _accumulate_closed(
    box: Box,
    spacing: int,
    columns: int,
    rows: int,
    x: np.ndarray,
    y: np.ndarray,
    centimetres: np.ndarray,
    sums: np.ndarray,
    counts: np.ndarray,
) -> None:
    """Add each sample to every vertex whose closed square [E - s/2, E + s/2] × [N - s/2, N + s/2] holds it."""
    if len(x) == 0:
        return
    c_lo = -(-(2 * (x - box[0]) - spacing) // (2 * spacing))
    c_hi = (2 * (x - box[0]) + spacing) // (2 * spacing)
    r_lo = -(-(2 * (box[3] - y) - spacing) // (2 * spacing))
    r_hi = (2 * (box[3] - y) + spacing) // (2 * spacing)
    c_start = np.maximum(c_lo, 0)
    c_stop = np.minimum(c_hi, columns - 1)
    r_start = np.maximum(r_lo, 0)
    r_stop = np.minimum(r_hi, rows - 1)
    valid = (c_start <= c_stop) & (r_start <= r_stop)
    if not valid.any():
        return
    c_start_v, c_stop_v = c_start[valid], c_stop[valid]
    r_start_v, r_stop_v = r_start[valid], r_stop[valid]
    cents_v = centimetres[valid]
    max_dc = int((c_stop_v - c_start_v).max())
    max_dr = int((r_stop_v - r_start_v).max())
    for dc in range(max_dc + 1):
        col = c_start_v + dc
        ok_c = col <= c_stop_v
        for dr in range(max_dr + 1):
            row = r_start_v + dr
            ok = ok_c & (row <= r_stop_v)
            if ok.any():
                np.add.at(sums, (row[ok], col[ok]), cents_v[ok])
                np.add.at(counts, (row[ok], col[ok]), 1)


def _accumulate_cells(
    box: Box,
    cell: int,
    columns: int,
    rows: int,
    x: np.ndarray,
    y: np.ndarray,
    centimetres: np.ndarray,
    cents: np.ndarray,
    found: np.ndarray,
) -> None:
    col, off_x = np.divmod(2 * (x - box[0]) - cell, 2 * cell)
    row, off_y = np.divmod(2 * (box[3] - y) - cell, 2 * cell)
    on = (off_x == 0) & (off_y == 0) & (col >= 0) & (col < columns) & (row >= 0) & (row < rows)
    cents[row[on], col[on]] = centimetres[on]
    found[row[on], col[on]] = True


def _cut_mask(box: Box, cut: Box, spacing: int, columns: int, rows: int) -> np.ndarray:
    eastings = box[0] + spacing * np.arange(columns, dtype=np.int64)
    northings = box[3] - spacing * np.arange(rows, dtype=np.int64)
    inside_e = (eastings > cut[0]) & (eastings < cut[1])
    inside_n = (northings > cut[2]) & (northings < cut[3])
    return np.outer(inside_n, inside_e)


def _build_colour(
    plan: _Plan,
    far_entry: dict,
    far_dir: Path,
    shadows_cents: np.ndarray,
    say: Progress,
) -> tuple[bytes, str, float]:
    e_min, e_max, n_min, n_max = plan.box
    cell = plan.colour_cell
    res = plan.far["resolution_m"]
    pixels = np.zeros((plan.colour_rows, plan.colour_columns, TILE_BANDS), dtype=np.uint8)
    covered = np.zeros((plan.colour_rows, plan.colour_columns), dtype=bool)

    for tile in plan.far_tiles:
        e_km, n_km = (int(v) for v in FAR_TILE_ID.fullmatch(tile).groups())
        west, north = e_km * TILE_M, (n_km + 1) * TILE_M
        if west >= e_max or west + TILE_M <= e_min or north <= n_min or north - TILE_M >= n_max:
            continue
        path = far_dir / far_entry["tiles"][tile]["file"]
        say(f"reading {path}")
        raw = _far_bytes(path, tile)
        actual = hashlib.sha256(raw).hexdigest()
        pinned = far_entry["tiles"][tile]["sha256"]
        if actual != pinned:
            raise _far_tile_error(
                tile, path, f"it has SHA-256 {actual}, provenance.json and the lock pin {pinned}"
            )
        try:
            with MemoryFile(raw) as memory, memory.open() as ds:
                _check_far_tile(ds, tile, path, west, north, res)
                tile_rgb = np.ascontiguousarray(ds.read().transpose(1, 2, 0))
        except RasterioError as exc:
            raise _far_tile_error(tile, path, f"cannot read it as a GeoTIFF: {exc}") from exc
        del raw
        _place_pixels(pixels, covered, tile_rgb, (n_max - north) // cell, (west - e_min) // cell)

    if not covered.any():
        raise AlpineError(
            "no alpine colour pixel is covered by a SWISSIMAGE tile, so there is no colour to fill with"
        )
    total = plan.colour_rows * plan.colour_columns
    filled = total - int(np.count_nonzero(covered))
    if filled:
        say(f"filling {filled} uncovered alpine colour pixels by altitude band")
        _fill_alpine_colour(plan, pixels, covered, shadows_cents)

    pixels_sha = hashlib.sha256(np.ascontiguousarray(pixels)).hexdigest()
    expected_pixels = plan.colour["expected_pixels_sha256"]
    if pixels_sha != expected_pixels:
        raise AlpineError(
            f"area {plan.area!r}: the alpine colour pixels built here have SHA-256 {pixels_sha}, "
            f"{ALPINE_CONFIG_NAME} expects {expected_pixels} (decoded by "
            f"rasterio {rasterio.__version__}, GDAL {rasterio.__gdal_version__}); nothing was written"
        )
    fraction = filled / total
    if fraction != plan.colour["expected_filled_fraction"]:
        raise AlpineError(
            f"area {plan.area!r}: the alpine colour filled fraction is {fraction!r}, "
            f"{ALPINE_CONFIG_NAME} expects {plan.colour['expected_filled_fraction']!r}; "
            f"nothing was written"
        )
    say("encoding the alpine colour JPEG")
    jpg = encode_jpeg(pixels)
    jpg_sha = hashlib.sha256(jpg).hexdigest()
    expected_jpg = plan.colour["expected_sha256"]
    if jpg_sha != expected_jpg:
        raise AlpineError(
            f"area {plan.area!r}: the pixels are design's; {jpeg_encoder()} writes JPEG SHA-256 "
            f"{jpg_sha}, {ALPINE_CONFIG_NAME} expects {expected_jpg}; nothing was written"
        )
    say(f"the alpine colour JPEG has the SHA-256 {ALPINE_CONFIG_NAME} expects, {jpg_sha}")
    return jpg, pixels_sha, fraction


def _far_bytes(path: Path, tile: str) -> bytes:
    try:
        return path.read_bytes()
    except OSError as exc:
        raise _far_tile_error(tile, path, f"cannot read it: {exc}") from exc


def _far_tile_error(tile: str, path: Path, message: str) -> AlpineError:
    return AlpineError(
        f"tile {tile}: {path}: {message}; `{DOWNLOAD_FARPHOTO_COMMAND}` fetches it again"
    )


def _check_far_tile(ds, tile: str, path: Path, west: int, north: int, resolution: int) -> None:
    epsg = ds.crs.to_epsg() if ds.crs is not None else None
    if epsg != TILE_EPSG:
        raise _far_tile_error(tile, path, f"its CRS is {ds.crs}, expected EPSG:{TILE_EPSG}")
    side = TILE_M // resolution
    if (ds.width, ds.height, ds.count) != (side, side, TILE_BANDS):
        raise _far_tile_error(
            tile,
            path,
            f"it is {ds.width} × {ds.height} pixels in {ds.count} bands, expected "
            f"{side} × {side} in {TILE_BANDS}",
        )
    if any(dtype != "uint8" for dtype in ds.dtypes):
        raise _far_tile_error(tile, path, f"its pixels are {list(ds.dtypes)}, expected uint8")
    t = ds.transform
    if (t.a, t.b, t.c, t.d, t.e, t.f) != (
        float(resolution),
        0.0,
        west,
        0.0,
        -float(resolution),
        north,
    ):
        raise _far_tile_error(
            tile,
            path,
            f"its top-left corner is ({t.c}, {t.f}) with {t.a} × {-t.e} m pixels, its id says "
            f"({west}, {north}) with {resolution} m pixels",
        )


def _place_pixels(
    pixels: np.ndarray, covered: np.ndarray, tile_rgb: np.ndarray, row: int, column: int
) -> None:
    height, width = tile_rgb.shape[:2]
    top, bottom = max(row, 0), min(row + height, pixels.shape[0])
    left, right = max(column, 0), min(column + width, pixels.shape[1])
    if top < bottom and left < right:
        pixels[top:bottom, left:right] = tile_rgb[
            top - row : bottom - row, left - column : right - column
        ]
        covered[top:bottom, left:right] = True


def _fill_alpine_colour(
    plan: _Plan, pixels: np.ndarray, covered: np.ndarray, shadows_cents: np.ndarray
) -> None:
    regio_res = plan.regio["resolution_m"]
    s_box = plan.sur_grid.box
    a_box = plan.box
    off_r = (s_box[3] - a_box[3]) // regio_res
    end_r = (s_box[3] - a_box[2]) // regio_res
    off_c = (a_box[0] - s_box[0]) // regio_res
    end_c = (a_box[1] - s_box[0]) // regio_res
    k = regio_res // plan.colour_cell
    px_cents = np.repeat(np.repeat(shadows_cents[off_r:end_r, off_c:end_c], k, axis=0), k, axis=1)

    bands = px_cents // (100 * plan.colour["band_m"])
    covered_bands = bands[covered]
    covered_rgb = pixels[covered]
    means = {}
    for band in np.unique(covered_bands).tolist():
        chosen = covered_rgb[covered_bands == band]
        count = len(chosen)
        total = chosen.sum(axis=0, dtype=np.int64)
        means[band] = ((total + count // 2) // count).astype(np.uint8)
    with_colour = sorted(means)
    filled = ~covered
    wanted, inverse = np.unique(bands[filled], return_inverse=True)
    palette = np.array(
        [means[_donor_band(int(band), with_colour)] for band in wanted], dtype=np.uint8
    ).reshape(len(wanted), TILE_BANDS)
    pixels[filled] = palette[inverse]


def _donor_band(band: int, with_colour: list[int]) -> int:
    if band in with_colour:
        return band
    below = [other for other in with_colour if other < band]
    if below:
        return below[-1]
    return next(other for other in with_colour if other > band)


def _build_shadows(
    plan: _Plan,
    far_entry: dict,
    shadows_cents: np.ndarray,
    say: Progress,
) -> tuple[bytes, str]:
    say(
        f"marching {plan.shadows_columns} × {plan.shadows_rows} far shadow cells "
        f"at {plan.shadows_cell} m"
    )
    heights = shadows_cents / 100.0
    step_m = float(plan.shadows_cell)
    azimuth = plan.sun["azimuth_grid_deg"]
    elevation = plan.sun["elevation_deg"]
    shadow = _far_cast_shadow(heights, azimuth, elevation, plan.threshold_m, step_m)
    shadow |= _far_own_shadow(heights, azimuth, elevation, step_m)
    mask = inset(shadow)
    del heights, shadow

    s_box = plan.sur_grid.box
    side = TILE_M // plan.shadows_cell
    for tile in far_entry["absent"]:
        e_km, n_km = (int(v) for v in FAR_TILE_ID.fullmatch(tile).groups())
        west, north = e_km * TILE_M, (n_km + 1) * TILE_M
        r0 = (s_box[3] - north) // plan.shadows_cell
        c0 = (west - s_box[0]) // plan.shadows_cell
        top, bottom = max(r0, 0), min(r0 + side, plan.shadows_rows)
        left, right = max(c0, 0), min(c0 + side, plan.shadows_columns)
        if top < bottom and left < right:
            mask[top:bottom, left:right] = 0

    pixels_sha = hashlib.sha256(np.ascontiguousarray(mask)).hexdigest()
    expected_pixels = plan.shadows["expected_pixels_sha256"]
    if pixels_sha != expected_pixels:
        raise AlpineError(
            f"area {plan.area!r}: the alpine shadow mask built here has SHA-256 {pixels_sha}, "
            f"{ALPINE_CONFIG_NAME} expects {expected_pixels}; nothing was written"
        )
    try:
        png = png_mask(mask)
    except ShadowsError as exc:
        raise AlpineError(str(exc)) from exc
    png_sha = hashlib.sha256(png).hexdigest()
    expected_png = plan.shadows["expected_png_sha256"]
    if png_sha != expected_png:
        raise AlpineError(
            f"area {plan.area!r}: the alpine shadow mask is design's, but its PNG has SHA-256 "
            f"{png_sha} while {ALPINE_CONFIG_NAME} expects {expected_png} "
            f"(zlib {zlib.ZLIB_RUNTIME_VERSION}); nothing was written"
        )
    say(f"the alpine shadow PNG has the SHA-256 {ALPINE_CONFIG_NAME} expects, {expected_png}")
    return png, pixels_sha


def _far_cast_shadow(
    heights: np.ndarray,
    azimuth_grid_deg: float,
    elevation_deg: float,
    threshold_m: float,
    step_m: float,
) -> np.ndarray:
    rows, columns = heights.shape
    azimuth = math.radians(azimuth_grid_deg)
    sin_a, cos_a = math.sin(azimuth), math.cos(azimuth)
    tan_e = math.tan(math.radians(elevation_deg))
    span = float(np.max(heights)) - float(np.min(heights))
    steps = math.ceil(span / (step_m * tan_e))
    shadow = np.zeros(heights.shape, dtype=bool)
    for k in range(1, steps + 1):
        dx = k * sin_a
        dy = -(k * cos_a)
        i0, j0 = math.floor(dx), math.floor(dy)
        fx, fy = dx - i0, dy - j0
        wide, tall = fx > 0, fy > 0
        r_lo, r_hi = max(0, -j0), min(rows - 1, rows - 1 - j0 - tall)
        c_lo, c_hi = max(0, -i0), min(columns - 1, columns - 1 - i0 - wide)
        if r_lo > r_hi or c_lo > c_hi:
            continue
        rs, cs = r_lo + j0, c_lo + i0
        nr, nc = r_hi - r_lo + 1, c_hi - c_lo + 1

        def at(dj: int, di: int, h=heights, rs=rs, cs=cs, nr=nr, nc=nc) -> np.ndarray:
            return h[rs + dj : rs + dj + nr, cs + di : cs + di + nc]

        north = at(0, 0) * (1.0 - fx) + at(0, 1) * fx if wide else at(0, 0)
        if tall:
            south = at(1, 0) * (1.0 - fx) + at(1, 1) * fx if wide else at(1, 0)
            sample = north * (1.0 - fy) + south * fy
        else:
            sample = north
        own = heights[r_lo : r_hi + 1, c_lo : c_hi + 1]
        shadow[r_lo : r_hi + 1, c_lo : c_hi + 1] |= (
            sample > (own + k * step_m * tan_e) + threshold_m
        )
    return shadow


def _far_own_shadow(
    heights: np.ndarray, azimuth_grid_deg: float, elevation_deg: float, step_m: float
) -> np.ndarray:
    if heights.ndim != 2 or min(heights.shape) < 2:
        raise AlpineError("the heights must be a two-dimensional array of two cells or more a side")
    gx = np.empty_like(heights)
    gx[:, 1:-1] = (heights[:, 2:] - heights[:, :-2]) / (2.0 * step_m)
    gx[:, 0] = (heights[:, 1] - heights[:, 0]) / step_m
    gx[:, -1] = (heights[:, -1] - heights[:, -2]) / step_m
    gy = np.empty_like(heights)
    gy[1:-1] = (heights[:-2] - heights[2:]) / (2.0 * step_m)
    gy[0] = (heights[0] - heights[1]) / step_m
    gy[-1] = (heights[-2] - heights[-1]) / step_m
    a, e = math.radians(azimuth_grid_deg), math.radians(elevation_deg)
    ux, uy, uz = math.cos(e) * math.sin(a), math.cos(e) * math.cos(a), math.sin(e)
    return ((-gx) * ux - gy * uy) + uz <= 0


def _exact_match(actual: object, expected: object) -> bool:
    if type(actual) is not type(expected):
        return False
    if isinstance(expected, dict):
        return set(actual) == set(expected) and all(
            _exact_match(actual[k], expected[k]) for k in expected
        )
    return actual == expected


def _load_and_check_sidecar(
    path: Path, plan: _Plan, world_sha256: str, tile_lock: dict, fail: Callable[[str], AlpineError]
) -> dict:
    try:
        block = json.loads(path.read_bytes().decode("utf-8"))
    except OSError as exc:
        raise fail(f"cannot read the alpine description: {exc}") from exc
    except (UnicodeDecodeError, ValueError) as exc:
        raise fail(f"not valid JSON: {exc}") from exc
    if not isinstance(block, dict) or set(block) != BLOCK_KEYS:
        raise fail(f"the description must have exactly the keys {sorted(BLOCK_KEYS)}")

    wanted = {
        "area": plan.area,
        "colour_cell_m": float(plan.colour_cell),
        "colour_columns": plan.colour_columns,
        "colour_file": f"photo/{plan.area}_alpine.jpg",
        "colour_format": COLOUR_FORMAT,
        "colour_pixels_sha256": plan.colour["expected_pixels_sha256"],
        "colour_rows": plan.colour_rows,
        "colour_sha256": plan.colour["expected_sha256"],
        "colour_source": _colour_source(plan.far),
        "columns": plan.columns,
        "cut_box": _box_block(plan.cut),
        "file": f"alpine/{plan.area}.f32",
        "filled_fraction": plan.colour["expected_filled_fraction"],
        "format": HEIGHTS_FORMAT,
        "lv95_box": _box_block(plan.box),
        "rows": plan.rows,
        "sha256": plan.settings["expected_sha256"],
        "shadows_box": _box_block(plan.sur_grid.box),
        "shadows_cell_m": float(plan.shadows_cell),
        "shadows_columns": plan.shadows_columns,
        "shadows_file": f"alpine/{plan.area}_shadows.png",
        "shadows_format": SHADOWS_FORMAT,
        "shadows_pixels_sha256": plan.shadows["expected_pixels_sha256"],
        "shadows_rows": plan.shadows_rows,
        "shadows_sha256": plan.shadows["expected_png_sha256"],
        "source": _heights_source(plan.regio, tile_lock["datasets"][REGIO]),
        "spacing_m": float(plan.spacing),
        "sun": dict(plan.sun),
        "world_sha256": world_sha256,
    }
    for key, expected in wanted.items():
        if not _exact_match(block[key], expected):
            raise fail(f"{key} is {block[key]!r}, expected {expected!r}")
    return block


def _verify_built_files(
    out_dir: Path | str, plan: _Plan, block: dict, fail: Callable[[str], AlpineError]
) -> None:
    out_root = Path(out_dir)
    heights_path = out_root / block["file"]
    try:
        size = heights_path.stat().st_size
        actual_f32 = _sha256_of(heights_path)
    except OSError as exc:
        raise fail(f"its heights file cannot be read: {exc}") from exc
    if size != plan.rows * plan.columns * 4:
        raise fail(
            f"{heights_path} holds {size} bytes, {plan.rows} × {plan.columns} heights need "
            f"{plan.rows * plan.columns * 4}"
        )
    if actual_f32 != block["sha256"]:
        raise fail(f"{heights_path} has SHA-256 {actual_f32}, expected {block['sha256']}")

    colour_path = out_root / block["colour_file"]
    colour_keep = colour_path.with_name(colour_path.name + ".import")
    try:
        actual_jpg = _sha256_of(colour_path)
        keep_jpg = colour_keep.read_bytes()
    except OSError as exc:
        raise fail(f"the alpine colour JPEG or its .import cannot be read: {exc}") from exc
    if actual_jpg != block["colour_sha256"]:
        raise fail(f"{colour_path} has SHA-256 {actual_jpg}, expected {block['colour_sha256']}")
    if keep_jpg != KEEP_IMPORT:
        raise fail(f"{colour_keep} is {keep_jpg!r}, expected {KEEP_IMPORT!r}")

    shadows_path = out_root / block["shadows_file"]
    shadows_keep = shadows_path.with_name(shadows_path.name + ".import")
    try:
        png_bytes = shadows_path.read_bytes()
        keep_png = shadows_keep.read_bytes()
    except OSError as exc:
        raise fail(f"the alpine shadows PNG or its .import cannot be read: {exc}") from exc
    if keep_png != KEEP_IMPORT:
        raise fail(f"{shadows_keep} is {keep_png!r}, expected {KEEP_IMPORT!r}")
    actual_png = hashlib.sha256(png_bytes).hexdigest()
    if actual_png != block["shadows_sha256"]:
        raise fail(f"{shadows_path} has SHA-256 {actual_png}, expected {block['shadows_sha256']}")
    try:
        pixels = read_png_l8(png_bytes)
    except SurfacesError as exc:
        raise fail(f"{shadows_path}: {exc}") from exc
    if pixels.shape != (plan.shadows_rows, plan.shadows_columns):
        raise fail(f"{shadows_path} is {pixels.shape[1]} × {pixels.shape[0]} cells")
    if not np.isin(pixels, (0, 255)).all():
        raise fail(f"{shadows_path} holds values besides 0 and 255")
    actual_mask = hashlib.sha256(np.ascontiguousarray(pixels)).hexdigest()
    if actual_mask != block["shadows_pixels_sha256"]:
        raise fail(
            f"the mask in {shadows_path} has SHA-256 {actual_mask}, expected "
            f"{block['shadows_pixels_sha256']}"
        )


def _heights_source(regio: dict, regio_entry: dict) -> dict:
    return {
        "attribution": regio["attribution"],
        "collection": regio["collection"],
        "dataset": REGIO,
        "edition": regio["edition"],
        "entry_sha256": entry_sha256(regio_entry),
    }


def _colour_source(far: dict) -> dict:
    return {
        "attribution": far["attribution"],
        "collection": far["collection"],
        "dataset": DATASET,
        "edition": far["edition"],
    }


def _box_block(box: Box) -> dict:
    return {
        "e_max": float(box[1]),
        "e_min": float(box[0]),
        "n_max": float(box[3]),
        "n_min": float(box[2]),
    }


def _sha256_of(path: Path) -> str:
    with open(path, "rb") as file:
        return hashlib.file_digest(file, "sha256").hexdigest()


def _json_bytes(data: dict) -> bytes:
    return (json.dumps(data, indent=2, sort_keys=True, ensure_ascii=False) + "\n").encode("utf-8")


def _replace(path: Path, data: bytes) -> None:
    part = path.with_name(path.name + ".part")
    part.write_bytes(data)
    os.replace(part, path)


def _write_files(
    out_dir: Path | str,
    area: str,
    heights_bytes: bytes,
    colour_bytes: bytes,
    shadows_png: bytes,
    block: dict,
) -> int:
    root = Path(out_dir)
    alpine_dir = root / "alpine"
    photo_dir = root / "photo"
    alpine_dir.mkdir(parents=True, exist_ok=True)
    photo_dir.mkdir(parents=True, exist_ok=True)

    _replace(alpine_dir / f"{area}.f32", heights_bytes)
    _replace(alpine_dir / f"{area}_shadows.png.import", KEEP_IMPORT)
    _replace(alpine_dir / f"{area}_shadows.png", shadows_png)
    _replace(photo_dir / f"{area}_alpine.jpg.import", KEEP_IMPORT)
    _replace(photo_dir / f"{area}_alpine.jpg", colour_bytes)
    _replace(alpine_dir / f"{area}.json", _json_bytes(block))

    removed = 0
    for folder in (alpine_dir, photo_dir):
        for path in sorted(folder.glob("*.part")):
            if path.is_file():
                path.unlink()
                removed += 1
    return removed
