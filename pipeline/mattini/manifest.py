"""The generated manifest: the game's only source of generated data (docs/SPEC.md §8).

Its top level is exactly `alpine`, `bridges`, `buildings`, `photo`, `roofs`, `schema`, `shadows`, `sky`,
`surfaces`, `surroundings`, `terrain`, `world` and `world_sha256`. Its `world` block is config/world.json verbatim, with
the SHA-256 of the file's bytes, so the game learns the origin and axes only from here (Hard
Rule 4). Every other block is the description its step wrote next to its files, copied
verbatim, or null when that step has not been run in this folder (brief M3-13): a block is
never left out and never an empty object. The file is written through a `.part` rename, so a
cut write never leaves the game a manifest it refuses as JSON.

Its `terrain` block is the description the terrain step wrote next to the heights file. A
built terrain is refused, naming `python -m mattini terrain`, and nothing is written, when
it no longer matches the world config, the spacing, a box, columns or rows that are not the
world config's area at the spacing, its heights file, the heights design expects for the
spacing (config/terrain.json), the datasets config's attribution, collection, edition and
resolution, or the tiles the lock pins (briefs M1-03, M2-01, M2-06). Its `buildings` block
is, likewise, the description the buildings step wrote next to the chunk files, or null when
none is built in this folder for the terrain config's area; built buildings that no longer
match the world config (its box too, M2-07), the datasets config, the sheets the lock pins,
their chunk files or the chunks design expects (config/buildings.json) are refused, naming
`python -m mattini buildings`, and nothing is written (brief M2-04). The `photo`, `surfaces`,
and `bridges` blocks are those steps' descriptions for the area their own config names
(config/photo.json, config/surfaces.json, config/bridges.json), and `roofs` for the terrain
config's area (briefs M3-04 to M3-07, M3-13, v1.0.0); the `shadows` block is the description
`shadows/<area>.json` for the area config/shadows.json names (brief v0.5.0-02). The `sky` block (brief v0.4.0-07) has no lock: it is
checked world, then area, then block, by `sky.built_sky_block`. Every step config is loaded and checked even
when its step has not run.

The `surroundings` block (brief v0.6.0-07) is the far terrain's, for the one area
config/surroundings.json names: ONE flat object of 20 keys, the heights' description
`surroundings/<area>.json` (`python -m mattini surroundings`, 11 keys, `surroundings.
built_surroundings_block`) and the colour's `surroundings/<area>_colour.json` (`python -m mattini
farcolour`, 9 keys, `farcolour.built_farcolour_block`) side by side, each verbatim. It is null while
either description is absent from the folder (the heights alone are the state between the two
commands); the colour's without the heights' is refused, naming `python -m mattini surroundings`.
Each built half is checked as below, the heights first, in its own error class
(`SurroundingsError`, `FarColourError`); the lock's fit is asked with the surroundings config
this module was given, never the committed file.

The `alpine` block (brief v0.7.0-05) is the alpine ring's 29-key description
`alpine/<area>.json` for the one area config/alpine.json names, checked through
`alpine.inspect_alpine` against config/alpine.json, config/surroundings.json, config/shadows.json,
config/world.json, config/datasets.json, config/datasets.lock.json and the written heights, colour
and shadow files, or null when absent; config/alpine.json is loaded and checked even when the
step has not run.

For a block that is built, the checks come in the steps' own order (briefs M3-01, M3-13).
For the terrain and the buildings it is the steps': the expected values' `computed_for` is
compared with the world config first; then the lock must fit the datasets config and the
area exactly (`lock.fit_problem`), or the manifest is refused naming `python -m mattini
lock <x>` and no other command; then `computed_for` is compared with the lock's entry, and
a difference names design's step instead, since a rebuild would be refused too (brief
M2-07); only then is the block itself checked. For the other blocks this module makes
those checks itself (the shadows' too, whose lock entry is the surface model's; the
surroundings' two halves too, the heights' reading swissALTIRegio and the colour's that and
SWISSIMAGE's 2 m asset; the alpine block's three parts too, heights reading swissALTIRegio,
colour and shadows reading both), in the same order whatever the steps' block functions check,
the refusal in the step's error class:

1. `computed_for.world_sha256` against config/world.json (design's step);
2. the lock's fit for every dataset the step reads, in sorted order, through
   `lock.fit_problem` (a refusal naming that dataset's lock command and no other);
3. `computed_for.inputs_sha256` against the lock's entries (`lock.entry_sha256` for one
   dataset, `lock.entries_sha256` for several; design's step);
4. roofs only: built roofs without built buildings are refused, naming
   `python -m mattini buildings` (and the surroundings' colour without the heights, naming
   `python -m mattini surroundings`);
5. the step's own check of the block.

Written deterministically: sorted keys, fixed formatting, LF line endings, no times, no
absolute paths (Hard Rule 5).
"""

from __future__ import annotations

import functools
import hashlib
import json
import os
from dataclasses import dataclass
from pathlib import Path

from mattini import alpine
from mattini.alpine import (
    ALPINE_CONFIG_NAME,
    ALPINE_CONFIG_PATH,
    AlpineError,
    load_alpine_config,
)
from mattini.bridges import (
    BRIDGES_CONFIG_NAME,
    BRIDGES_CONFIG_PATH,
    BridgesError,
    built_bridges_block,
    load_bridges_config,
)
from mattini.buildings import (
    BUILDINGS_CONFIG_PATH,
    built_buildings_block,
    load_buildings_config,
)
from mattini.datasets import DEFAULT_PATH as DATASETS_PATH
from mattini.datasets import load_datasets
from mattini.download import (
    BUILDINGS,
    FARPHOTO,
    PHOTO,
    REGIO,
    SURFACE,
    TLM,
    DownloadError,
)
from mattini.farcolour import FarColourError, built_farcolour_block
from mattini.infrastructure import (
    INFRASTRUCTURE_CONFIG_NAME,
    INFRASTRUCTURE_CONFIG_PATH,
    InfrastructureError,
    built_infrastructure_block,
    load_infrastructure_config,
)
from mattini.lock import LOCK_PATH, entries_sha256, fit_problem, load_lock
from mattini.municipality_manifest import (
    DERIVED_SUMMARY_FILE,
    MUNICIPALITY_CONFIG_PATH,
    MUNICIPALITY_LOCK_PATH,
    build_municipality_manifest,
)
from mattini.photo import (
    PHOTO_CONFIG_NAME,
    PHOTO_CONFIG_PATH,
    PhotoError,
    built_photo_block,
    load_photo_config,
)
from mattini.roofs import (
    BUILDINGS_COMMAND,
    ROOFS_CONFIG_NAME,
    ROOFS_CONFIG_PATH,
    RoofsError,
    built_roofs_block,
    load_roofs_config,
)
from mattini.shadows import (
    SHADOWS_CONFIG_NAME,
    SHADOWS_CONFIG_PATH,
    ShadowsError,
    built_shadows_block,
    load_shadows_config,
)
from mattini.sky import SKY_CONFIG_PATH, built_sky_block, load_sky_config
from mattini.surfaces import (
    SURFACES_CONFIG_NAME,
    SURFACES_CONFIG_PATH,
    SurfacesError,
    built_surfaces_block,
    load_surfaces_config,
)
from mattini.surroundings import (
    STEP_COMMAND as SURROUNDINGS_COMMAND,
)
from mattini.surroundings import (
    SURROUNDINGS_CONFIG_NAME,
    SURROUNDINGS_CONFIG_PATH,
    SurroundingsError,
    built_surroundings_block,
    load_surroundings_config,
)
from mattini.terrain import (
    TERRAIN_CONFIG_PATH,
    built_terrain_block,
    configured_area,
    inputs_refusal,
    load_terrain_config,
    world_refusal,
)
from mattini.world import DEFAULT_PATH, REPO, World, parse_world, read_config_bytes

SCHEMA = 1
DEFAULT_OUT = REPO / "game" / "assets" / "generated"
FILENAME = "manifest.json"


@dataclass(frozen=True)
class _Step:
    """What the manifest asks of a built block before the step's own check of it."""

    key: str  # the manifest's block, the step's folder under the output and its command
    config_name: str  # the home of the expected values, for messages
    names: tuple[str, ...]  # the lock's datasets the step reads, in sorted order
    error: type[ValueError]  # the step's error class, which the command line catches
    suffix: str = ""  # the description is `<key>/<area><suffix>.json`
    part: str | None = None  # the area's config block that holds `computed_for`; None: the area's


_PHOTO = _Step("photo", PHOTO_CONFIG_NAME, (PHOTO,), PhotoError)
_ROOFS = _Step("roofs", ROOFS_CONFIG_NAME, tuple(sorted((BUILDINGS, PHOTO))), RoofsError)
_SURFACES = _Step("surfaces", SURFACES_CONFIG_NAME, (TLM,), SurfacesError)
_BRIDGES = _Step("bridges", BRIDGES_CONFIG_NAME, (TLM,), BridgesError)
_INFRASTRUCTURE = _Step("infrastructure", INFRASTRUCTURE_CONFIG_NAME, (TLM,), InfrastructureError)
_SHADOWS = _Step("shadows", SHADOWS_CONFIG_NAME, (SURFACE,), ShadowsError)
# the far terrain's two halves, one block (brief v0.6.0-07): the heights read swissALTIRegio, the
# colour that and SWISSIMAGE's 2 m asset; the colour's expected values are the area's `colour`
_HEIGHTS = _Step("surroundings", SURROUNDINGS_CONFIG_NAME, (REGIO,), SurroundingsError)
_COLOUR = _Step(
    "surroundings",
    SURROUNDINGS_CONFIG_NAME,
    tuple(sorted((REGIO, FARPHOTO))),
    FarColourError,
    suffix="_colour",
    part="colour",
)


def build_manifest(
    config_path: Path = DEFAULT_PATH,
    out_dir: Path | str = DEFAULT_OUT,
    *,
    terrain_config_path: Path | str = TERRAIN_CONFIG_PATH,
    datasets_path: Path | str = DATASETS_PATH,
    lock_path: Path | str = LOCK_PATH,
    buildings_config_path: Path | str = BUILDINGS_CONFIG_PATH,
    bridges_config_path: Path | str = BRIDGES_CONFIG_PATH,
    infrastructure_config_path: Path | str = INFRASTRUCTURE_CONFIG_PATH,
    photo_config_path: Path | str = PHOTO_CONFIG_PATH,
    roofs_config_path: Path | str = ROOFS_CONFIG_PATH,
    surfaces_config_path: Path | str = SURFACES_CONFIG_PATH,
    shadows_config_path: Path | str = SHADOWS_CONFIG_PATH,
    surroundings_config_path: Path | str = SURROUNDINGS_CONFIG_PATH,
    alpine_config_path: Path | str = ALPINE_CONFIG_PATH,
    sky_config_path: Path | str = SKY_CONFIG_PATH,
    target: str | None = None,
    municipality_config_path: Path | str = MUNICIPALITY_CONFIG_PATH,
    municipality_lock_path: Path | str = MUNICIPALITY_LOCK_PATH,
) -> dict:
    """The manifest's contents; refuses a world config the loader refuses and any built block
    that no longer matches. The lock is read only when a block is built."""
    if target not in (None, "area", "municipality"):
        raise ValueError(f"unknown manifest target {target!r}")
    config_path = Path(config_path)
    raw = read_config_bytes(config_path)
    world = parse_world(raw, config_path)
    world_sha256 = hashlib.sha256(raw).hexdigest()
    use_municipality = target == "municipality" or (
        target is None and (Path(out_dir) / DERIVED_SUMMARY_FILE).exists()
    )
    if use_municipality:
        return build_municipality_manifest(
            out_dir,
            raw,
            world,
            world_sha256,
            municipality_config_path=municipality_config_path,
            municipality_lock_path=municipality_lock_path,
            datasets_path=datasets_path,
            sky_config_path=sky_config_path,
        )
    terrain_config = load_terrain_config(terrain_config_path)
    datasets = load_datasets(datasets_path)
    buildings_config = load_buildings_config(buildings_config_path)
    bridges_config = load_bridges_config(bridges_config_path)
    infrastructure_config = load_infrastructure_config(infrastructure_config_path)
    photo_config = load_photo_config(photo_config_path)
    roofs_config = load_roofs_config(roofs_config_path)
    surfaces_config = load_surfaces_config(surfaces_config_path)
    shadows_config = load_shadows_config(shadows_config_path)
    surroundings_config = load_surroundings_config(surroundings_config_path)
    alpine_config = load_alpine_config(alpine_config_path)
    sky_config = load_sky_config(sky_config_path)

    @functools.cache
    def lock() -> dict:
        return load_lock(lock_path)

    def checked(step: _Step, area: str, config: dict) -> bool:
        """True when the step's description is built in `out_dir` and passed steps 1 to 3."""
        if not (Path(out_dir) / step.key / f"{area}{step.suffix}.json").exists():
            return False
        settings = config["areas"].get(area)
        if settings is not None and step.part is not None:
            settings = settings.get(step.part)  # a config without it: the step's own check refuses
        if settings is not None:  # a config for another area is refused by the step's own check
            _inputs_check(
                step,
                area,
                settings["computed_for"],
                world,
                world_sha256,
                datasets,
                lock,
                surroundings_config,
            )
        return True

    terrain = built_terrain_block(
        out_dir, terrain_config, world, world_sha256, datasets, lock_path=lock_path
    )
    buildings = built_buildings_block(
        out_dir, buildings_config, terrain_config, world, world_sha256, datasets, lock_path
    )
    area = configured_area(bridges_config)
    bridges = (
        built_bridges_block(out_dir, bridges_config, world, world_sha256, datasets, lock())
        if checked(_BRIDGES, area, bridges_config)
        else None
    )
    area = configured_area(infrastructure_config)
    infrastructure = (
        built_infrastructure_block(
            out_dir, infrastructure_config, world, world_sha256, datasets, lock()
        )
        if checked(_INFRASTRUCTURE, area, infrastructure_config)
        else None
    )
    area = configured_area(photo_config)
    photo = (
        built_photo_block(out_dir, photo_config, world, world_sha256, datasets, lock())
        if checked(_PHOTO, area, photo_config)
        else None
    )
    area = configured_area(terrain_config)
    roofs = None
    if checked(_ROOFS, area, roofs_config):
        if buildings is None:
            raise RoofsError(
                f"{Path(out_dir) / 'roofs' / f'{area}.json'}: roof colours are built, but no "
                f"buildings are: they are colours of buildings' roofs; `{BUILDINGS_COMMAND}` "
                f"builds the buildings first"
            )
        roofs = built_roofs_block(
            out_dir,
            roofs_config,
            terrain_config,
            world,
            world_sha256,
            datasets,
            lock(),
            buildings,
        )
    area = configured_area(surfaces_config)
    surfaces = (
        built_surfaces_block(out_dir, surfaces_config, world, world_sha256, datasets, lock())
        if checked(_SURFACES, area, surfaces_config)
        else None
    )
    area = configured_area(shadows_config)
    shadows = (
        built_shadows_block(out_dir, shadows_config, world, world_sha256, datasets, lock())
        if checked(_SHADOWS, area, shadows_config)
        else None
    )
    area = configured_area(surroundings_config)
    heights = (
        built_surroundings_block(
            out_dir, surroundings_config, world, world_sha256, datasets, lock()
        )
        if checked(_HEIGHTS, area, surroundings_config)
        else None
    )
    colour = None
    if checked(_COLOUR, area, surroundings_config):
        if heights is None:
            raise FarColourError(
                f"{Path(out_dir) / 'surroundings' / f'{area}_colour.json'}: the far colour is "
                f"built, but no surroundings heights are: it is the colour of the terrain the "
                f"heights shape; `{SURROUNDINGS_COMMAND}` builds the heights first"
            )
        colour = built_farcolour_block(
            out_dir, surroundings_config, world, world_sha256, datasets, lock()
        )
    area = configured_area(alpine_config)
    alpine_block = None
    if (Path(out_dir) / "alpine" / f"{area}.json").exists():
        _check_alpine_inputs(
            area, alpine_config, world, world_sha256, datasets, lock, surroundings_config
        )
        alpine_block = alpine.inspect_alpine(
            out_dir,
            alpine_config,
            surroundings_config,
            shadows_config,
            world,
            world_sha256,
            datasets,
            lock(),
        )
    return {
        "alpine": alpine_block,
        "bridges": bridges,
        "buildings": buildings,
        "infrastructure": infrastructure,
        "photo": photo,
        "roofs": roofs,
        "schema": SCHEMA,
        "shadows": shadows,
        "sky": built_sky_block(out_dir, sky_config, world, world_sha256),
        "surfaces": surfaces,
        "surroundings": (
            {**heights, **colour} if heights is not None and colour is not None else None
        ),
        "terrain": terrain,
        "world": json.loads(raw.decode("utf-8")),
        "world_sha256": world_sha256,
    }


def write_manifest(
    out_dir: Path | str = DEFAULT_OUT,
    config_path: Path = DEFAULT_PATH,
    *,
    terrain_config_path: Path | str = TERRAIN_CONFIG_PATH,
    datasets_path: Path | str = DATASETS_PATH,
    lock_path: Path | str = LOCK_PATH,
    buildings_config_path: Path | str = BUILDINGS_CONFIG_PATH,
    bridges_config_path: Path | str = BRIDGES_CONFIG_PATH,
    infrastructure_config_path: Path | str = INFRASTRUCTURE_CONFIG_PATH,
    photo_config_path: Path | str = PHOTO_CONFIG_PATH,
    roofs_config_path: Path | str = ROOFS_CONFIG_PATH,
    surfaces_config_path: Path | str = SURFACES_CONFIG_PATH,
    shadows_config_path: Path | str = SHADOWS_CONFIG_PATH,
    surroundings_config_path: Path | str = SURROUNDINGS_CONFIG_PATH,
    alpine_config_path: Path | str = ALPINE_CONFIG_PATH,
    sky_config_path: Path | str = SKY_CONFIG_PATH,
    target: str | None = None,
    municipality_config_path: Path | str = MUNICIPALITY_CONFIG_PATH,
    municipality_lock_path: Path | str = MUNICIPALITY_LOCK_PATH,
) -> Path:
    """Write `<out_dir>/manifest.json` and return its path; a refusal writes nothing.

    The file is written to `manifest.json.part` and renamed, so a write cut short leaves
    the previous manifest, or none, never half of one.
    """
    out_dir = Path(out_dir)
    manifest = build_manifest(
        config_path,
        out_dir,
        terrain_config_path=terrain_config_path,
        datasets_path=datasets_path,
        lock_path=lock_path,
        buildings_config_path=buildings_config_path,
        bridges_config_path=bridges_config_path,
        infrastructure_config_path=infrastructure_config_path,
        photo_config_path=photo_config_path,
        roofs_config_path=roofs_config_path,
        surfaces_config_path=surfaces_config_path,
        shadows_config_path=shadows_config_path,
        surroundings_config_path=surroundings_config_path,
        alpine_config_path=alpine_config_path,
        sky_config_path=sky_config_path,
        target=target,
        municipality_config_path=municipality_config_path,
        municipality_lock_path=municipality_lock_path,
    )
    text = json.dumps(manifest, indent=2, sort_keys=True, ensure_ascii=False)
    out_dir.mkdir(parents=True, exist_ok=True)
    path = out_dir / FILENAME
    part = path.with_name(path.name + ".part")
    part.write_bytes((text + "\n").encode("utf-8"))
    os.replace(part, path)
    return path


def _check_fit_problems(
    names: tuple[str, ...],
    area: str,
    error: type[ValueError],
    world: World,
    datasets: dict,
    lock,
    surroundings: dict,
) -> None:
    """Step 2 of a built block: check `lock.fit_problem` for every dataset in `names`."""
    for name in names:
        try:
            problem = fit_problem(lock(), datasets, world, area, name, surroundings=surroundings)
        except DownloadError as exc:  # a datasets config without the dataset
            raise error(str(exc)) from exc
        if problem:
            raise error(problem)


def _inputs_check(
    step: _Step,
    area: str,
    computed_for: dict,
    world: World,
    world_sha256: str,
    datasets: dict,
    lock,
    surroundings: dict,
) -> None:
    """Steps 1 to 3 of a built new block, in the module docstring's order; raises `step.error`.

    `lock` is the function that reads the lock, so that no lock is read when the world is
    already refused. A world config without the area has no lock to fit: the step's own check
    of the block refuses it. `surroundings` is the surroundings config the manifest was given,
    which the lock's fit of the far datasets follows (the other datasets ignore it).
    """
    problem = world_refusal(step.config_name, computed_for, world_sha256)
    if problem:
        raise step.error(f"area {area!r}: {problem}")
    if area not in world.areas:
        return
    _check_fit_problems(step.names, area, step.error, world, datasets, lock, surroundings)
    problem = _inputs_refusal(step.config_name, step.names, computed_for, lock())
    if problem:
        raise step.error(f"area {area!r}: {problem}")


def _check_alpine_inputs(
    area: str,
    alpine_config: dict,
    world: World,
    world_sha256: str,
    datasets: dict,
    lock,
    surroundings: dict,
) -> None:
    """Steps 1 to 3 of a built alpine block; raises `AlpineError` before reading the lock on step 1."""
    settings = alpine_config["areas"][area]
    parts = (
        ("heights", settings["computed_for"], (REGIO,)),
        ("colour", settings["colour"]["computed_for"], (REGIO, FARPHOTO)),
        ("shadows", settings["shadows"]["computed_for"], (REGIO, FARPHOTO)),
    )
    for label, computed_for, _ in parts:
        problem = world_refusal(ALPINE_CONFIG_NAME, computed_for, world_sha256)
        if problem:
            raise AlpineError(f"area {area!r} ({label}): {problem}")
    if area not in world.areas:
        return
    _check_fit_problems(
        tuple(sorted((REGIO, FARPHOTO))), area, AlpineError, world, datasets, lock, surroundings
    )
    locked = lock()
    for label, computed_for, names in parts:
        problem = _inputs_refusal(ALPINE_CONFIG_NAME, names, computed_for, locked)
        if problem:
            raise AlpineError(f"area {area!r} ({label}): {problem}")


def _inputs_refusal(
    config_name: str, names: tuple[str, ...], computed_for: dict, lock: dict
) -> str | None:
    """Why the expected values do not hold for the lock's entries of `names`, or None:
    `lock.entry_sha256` for one dataset (`terrain.inputs_refusal`), `lock.entries_sha256` for
    several. Both name design's step, never a command."""
    if len(names) == 1:
        (name,) = names
        return inputs_refusal(config_name, computed_for, name, lock["datasets"][name])
    recorded, current = computed_for["inputs_sha256"], entries_sha256(lock, names)
    if recorded == current:
        return None
    return (
        f"the expected values in {config_name} were computed from the lock entries of "
        f"{', '.join(names)} with SHA-256 {recorded}; config/datasets.lock.json's entries "
        f"now have {current} (a new edition or an adopted republished file). Adopting new "
        f"inputs is a design change: design recomputes the expected values (docs/SPEC.md §5, §8)"
    )
