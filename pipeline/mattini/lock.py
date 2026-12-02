"""config/datasets.lock.json: the SHA-256 of every file the pipeline uses (M1-01, M2-03; SPEC §5).

swisstopo can republish a tile inside an edition (M0-04 Findings 7), so the edition alone
does not pin the inputs. The lock holds one entry per dataset, each recording, for the
pinned edition, every file's published name and SHA-256, read from the STAC items only (no
file is fetched):

- `swissalti3d`, `swissimage` and `swissaltiregio` (brief v0.6.0-01): exactly {collection,
  edition, resolution_m, tiles: {<tile>: {file, sha256}}} (with optional sorted `absent` list
  for tiles where swisstopo returns HTTP 404); swissALTIRegio's tiles are the 10 km
  items the far terrain's surroundings need (`download.regio_tiles`), its edition a year and
  month (`2026-06`) that only the items' `properties.datetime` names;
- `swissimage_far` (brief v0.6.0-05): exactly {absent, collection, edition, resolution_m,
  tiles: {<tile>: {file, sha256}}}: SWISSIMAGE's 2 m asset of every 1 km cell of the area's
  surroundings box (`download.farphoto_cells`) that has an item of the edition, and `absent`,
  a sorted list of distinct tile ids, the cells that have none (HTTP 404: Italy), none of them in
  `tiles`, so that an item swisstopo adds or withdraws later is a refusal and never a change of
  the far colour;
- `swissbuildings3d`: {collection, edition, sheets: {<sheet>: {file, sha256}}} (plus optional
  sorted `absent` list for sheets with HTTP 404), every sheet id an LK25 sixteenth (`sheets.SHEET_ID`);
- `swisssurface3d` (brief M3-03): {collection, resolution_m,
  tiles: {<tile>: {edition, file, sha256}}} (plus optional sorted `absent` list): each tile's
  edition is its own, one of the config's `editions`, since a tile is published in one of several;
- `swisstlm3d`: exactly {collection, edition, file, sha256}, the one national file;
- `swissboundaries3d`: exactly {collection, edition, file, sha256}, the one national FileGDB zip;
- `sentinel2_l2a`: exactly {collection, edition, resolution_m, scenes: {<scene>: {datetime, file, href, sha256}}}.

Any other dataset is refused. The lock is written only by `python -m mattini lock terrain`,
`lock buildings`, `lock photo`, `lock surface`, `lock tlm`, `lock regio`, `lock farphoto`,
`lock boundaries` and `lock sentinel`,
each of which replaces its own entry and keeps every other (`with_entry`), and committed, like `uv.lock`; the
`download` commands refuse a published checksum that differs from it (Hard Rule 5). Written
deterministically: sorted keys, 2-space indent, UTF-8, LF, a final newline. A malformed
lock is a LockError naming the file (Hard Rule 2). `file:checksum` is published in upper-case
hex and stored in lower case.

The expected values of the steps' configs (config/terrain.json, buildings.json, photo.json,
roofs.json, surfaces.json, trees.json) record the inputs they were computed from as
`entry_sha256` of the dataset's entry (briefs M2-07, M3-03, SPEC §8): the entry rendered
canonically, so the lock file's own formatting does not count. A step that reads several
datasets (the roofs, the trees) records `entries_sha256` over the named entries (brief
M3-13): the one home of that rule.

Whether a lock *fits* the configs has one home, `fit_problem` (brief M3-01, M2 V1-P-01):
the entry is for the datasets config's collection, edition (swissSURFACE3D: every tile's
edition one of `editions`) and resolution and pins exactly the area's tiles or map sheets,
no more and no fewer (swissTLM3D is national: no area; swissALTIRegio's tiles are those
`download.regio_tiles` gives with the margin and spacing the surroundings config given to the fit
has for the area, brief v0.6.0-02 and v0.6.0-07; swissimage_far's `tiles` and `absent` together are
exactly `download.farphoto_cells` with that margin, none missing, none beside them, none in both,
brief v0.6.0-05). The lock reads no config file: the caller reads config/surroundings.json once
(`surroundings.load_surroundings_config`) and gives it as the keyword `surroundings`.
`download`, the steps and `manifest` all ask it, so each
refuses a lock that does not fit with the same words, naming `python -m mattini lock <dataset>` and
no other command.
"""

from __future__ import annotations

import copy
import hashlib
import json
import math
import os
import re
from collections.abc import Callable, Iterable
from dataclasses import dataclass
from pathlib import Path

from mattini import download, sentinel
from mattini.sheets import SHEET_ID
from mattini.world import REPO, World

LOCK_PATH = REPO / "config" / "datasets.lock.json"
LOCK_COMMAND = download.LOCK_COMMAND
LOCK_COMMANDS = tuple(  # the nine commands that write the lock, in the order the help lists them
    download.LOCK_COMMAND_OF[name]
    for name in (
        download.DATASET,
        download.BUILDINGS,
        download.PHOTO,
        download.SURFACE,
        download.TLM,
        download.REGIO,
        download.FARPHOTO,
        download.BOUNDARIES,
        download.SENTINEL,
    )
)
SCHEMA = 1
TOP_LEVEL_KEYS = {"schema", "datasets"}
DATASET_KEYS = {  # every dataset the lock knows, with its entry's required key set
    download.DATASET: {"collection", "edition", "resolution_m", "tiles"},
    download.BUILDINGS: {"collection", "edition", "sheets"},
    download.PHOTO: {"collection", "edition", "resolution_m", "tiles"},
    download.SURFACE: {"collection", "resolution_m", "tiles"},
    download.TLM: {"collection", "edition", "file", "sha256"},
    download.REGIO: {"collection", "edition", "resolution_m", "tiles"},
    download.FARPHOTO: {"absent", "collection", "edition", "resolution_m", "tiles"},
    download.BOUNDARIES: {"collection", "edition", "file", "sha256"},
    download.SENTINEL: set(sentinel.LOCK_ENTRY_KEYS),
}
OPTIONAL_ABSENT_DATASETS = frozenset(
    {download.DATASET, download.PHOTO, download.SURFACE, download.BUILDINGS}
)
TILE_ENTRY_KEYS = {"file", "sha256"}  # one file of a tile or a sheet
SURFACE_TILE_ENTRY_KEYS = {"edition", "file", "sha256"}  # a swissSURFACE3D tile: its edition too
YEAR = re.compile(r"[0-9]{4}")
TILE_ID = re.compile(r"[0-9]+-[0-9]+")
SHA256_HEX = re.compile(r"[0-9a-f]{64}")


class LockError(ValueError):
    """The lock is missing or malformed; the message names the file and the commands."""


def _tile_entry(
    dataset: str,
    world: World,
    datasets: dict,
    fetch_json: download.FetchJson,
    *,
    area: str,
    tiles: Iterable[str] | None = None,
    allow_absent: bool = False,
    workers: int | None = None,
) -> dict:
    """Build a 1 km tile lock entry (`swissalti3d` or `swissimage`)."""
    config = download.dataset_of(datasets, dataset)
    edition = download.edition_of(datasets, dataset)
    assets, absent = download.published_tiles_with_absent(
        dataset,
        world,
        datasets,
        fetch_json,
        area=area,
        tiles=tiles,
        allow_absent=allow_absent,
        workers=workers,
    )
    entry: dict = {
        "collection": config["collection"],
        "edition": edition,
        "resolution_m": config["resolution_m"],
        "tiles": {asset.tile: {"file": asset.name, "sha256": asset.sha256} for asset in assets},
    }
    if absent:
        entry["absent"] = sorted(absent)
    return entry


def terrain_entry(
    world: World,
    datasets: dict,
    fetch_json: download.FetchJson,
    *,
    area: str,
    tiles: Iterable[str] | None = None,
    allow_absent: bool = False,
    workers: int | None = None,
) -> dict:
    """The lock's swissALTI3D entry: the tiles of `area` at the pinned edition and resolution.

    From the STAC items only. The command line passes the area config/terrain.json names
    (brief M2-01, M1 R1 T-06). A datasets config without `swissalti3d` is a DownloadError
    naming config/datasets.json.
    """
    return _tile_entry(
        download.DATASET,
        world,
        datasets,
        fetch_json,
        area=area,
        tiles=tiles,
        allow_absent=allow_absent,
        workers=workers,
    )


def buildings_entry(
    world: World,
    datasets: dict,
    fetch_json: download.FetchJson,
    *,
    area: str,
    sheets: Iterable[str] | None = None,
    allow_absent: bool = False,
    workers: int | None = None,
) -> dict:
    """The lock's swissBUILDINGS3D entry: the map sheets of `area` at the pinned edition.

    From the STAC items only; the sheets are `download.area_sheets(world, area)` unless
    explicit `sheets` are passed. When `allow_absent` is True, HTTP 404 sheets (glaciers/Italy)
    are recorded in sorted `absent` instead of failing.
    """
    buildings = download.dataset_of(datasets, download.BUILDINGS)
    found, absent = download.published_sheets_with_absent(
        world,
        datasets,
        fetch_json,
        area=area,
        sheets=sheets,
        allow_absent=allow_absent,
        workers=workers,
    )
    entry: dict = {
        "collection": buildings["collection"],
        "edition": download.edition_of(datasets, download.BUILDINGS),
        "sheets": {sheet.sheet: {"file": sheet.name, "sha256": sheet.sha256} for sheet in found},
    }
    if absent:
        entry["absent"] = sorted(absent)
    return entry


def photo_entry(
    world: World,
    datasets: dict,
    fetch_json: download.FetchJson,
    *,
    area: str,
    tiles: Iterable[str] | None = None,
    allow_absent: bool = False,
    workers: int | None = None,
) -> dict:
    """The lock's SWISSIMAGE entry: the tiles of `area` at the pinned edition and resolution.

    From the STAC items only (brief M3-03); the checksum is stored in lower case.
    """
    return _tile_entry(
        download.PHOTO,
        world,
        datasets,
        fetch_json,
        area=area,
        tiles=tiles,
        allow_absent=allow_absent,
        workers=workers,
    )


def surface_entry(
    world: World,
    datasets: dict,
    fetch_json: download.FetchJson,
    *,
    area: str,
    tiles: Iterable[str] | None = None,
    allow_absent: bool = False,
    workers: int | None = None,
) -> dict:
    """The lock's swissSURFACE3D entry: for every tile of `area`, the one edition it is in.

    From the STAC items only: every year in the config's `editions` is read per tile, and
    exactly one must exist (`download.published_surface`), unless `allow_absent` is True (when
    0 editions goes to `absent`).
    """
    surface = download.dataset_of(datasets, download.SURFACE)
    assets, absent = download.published_surface_with_absent(
        world,
        datasets,
        fetch_json,
        area=area,
        tiles=tiles,
        allow_absent=allow_absent,
        workers=workers,
    )
    entry: dict = {
        "collection": surface["collection"],
        "resolution_m": surface["resolution_m"],
        "tiles": {
            asset.tile: {"edition": asset.edition, "file": asset.name, "sha256": asset.sha256}
            for asset in assets
        },
    }
    if absent:
        entry["absent"] = sorted(absent)
    return entry


def _national_entry(
    dataset: str,
    datasets: dict,
    fetch_json: download.FetchJson,
    published_fn: Callable[[dict, download.FetchJson], download.PublishedFile],
) -> dict:
    """Build a national FileGDB lock entry (`swisstlm3d` or `swissboundaries3d`)."""
    config = download.dataset_of(datasets, dataset)
    published = published_fn(datasets, fetch_json)
    return {
        "collection": config["collection"],
        "edition": download.edition_of(datasets, dataset),
        "file": published.name,
        "sha256": published.sha256,
    }


def tlm_entry(datasets: dict, fetch_json: download.FetchJson) -> dict:
    """The lock's swissTLM3D entry: the one national file of the pinned edition.

    From the STAC item only: no request goes to the file host, not even a HEAD (brief M3-03).
    """
    return _national_entry(download.TLM, datasets, fetch_json, download.published_tlm)


def boundaries_entry(datasets: dict, fetch_json: download.FetchJson) -> dict:
    """The lock's swissBOUNDARIES3D entry: the one national FileGDB zip of the pinned edition."""
    return _national_entry(download.BOUNDARIES, datasets, fetch_json, download.published_boundaries)


def sentinel_entry(
    datasets: dict,
    post_json: sentinel.PostJson = sentinel.urllib_post_json,
    *,
    fetch_file: sentinel.FetchFile = sentinel.urllib_fetch_file,
    out_root: Path | str | None = None,
    sha256s: dict[str, str] | None = None,
    progress: sentinel.Progress | None = None,
) -> dict:
    """The lock's Sentinel-2A L2A entry: the pinned same-day scenes from Earth Search STAC."""
    return sentinel.sentinel_entry(
        datasets,
        post_json,
        fetch_file=fetch_file,
        out_root=out_root,
        sha256s=sha256s,
        progress=progress,
    )


def regio_entry(
    world: World,
    datasets: dict,
    fetch_json: download.FetchJson,
    *,
    area: str,
    surroundings: dict,
) -> dict:
    """The lock's swissALTIRegio entry: the 10 km tiles the surroundings of `area` need.

    From the STAC items only (brief v0.6.0-01): no request goes to the file host, not even a
    HEAD. The tiles are `download.regio_tiles` for the `margin_m` and `spacing_m` that the
    `surroundings` config the caller read (`surroundings.load_surroundings_config`) has for
    `area`; `collection`, `edition` and `resolution_m` are the
    datasets config's, read when this runs. An item whose datetime is not in the pinned
    edition, or a tile without an item, is a DownloadError and nothing is returned; the
    checksum is stored in lower case.
    """
    regio = download.dataset_of(datasets, download.REGIO)
    return {
        "collection": regio["collection"],
        "edition": download.edition_of(datasets, download.REGIO),
        "resolution_m": regio["resolution_m"],
        "tiles": {
            asset.tile: {"file": asset.name, "sha256": asset.sha256}
            for asset in download.published_regio(
                world,
                datasets,
                fetch_json,
                area=area,
                surroundings=surroundings,
            )
        },
    }


def farphoto_entry(
    world: World,
    datasets: dict,
    fetch_json: download.FetchJson,
    *,
    area: str,
    surroundings: dict,
) -> dict:
    """The lock's swissimage_far entry: SWISSIMAGE's 2 m asset over the surroundings of `area`.

    From the STAC items only (brief v0.6.0-05): no request goes to the file host, not even a
    HEAD. The cells are `download.farphoto_cells` with the margin that the `surroundings` config
    the caller read (`surroundings.load_surroundings_config`) has for `area`, taken before the
    first request (a config without the area is a DownloadError and nothing is returned);
    `tiles` holds the cells that have an item of the pinned edition, `absent` (sorted) the cells
    whose item answers HTTP 404. An item whose datetime is not in the pinned edition, or any
    other failure to read one, is a DownloadError naming the cell and nothing is returned; the
    checksum is stored in lower case.
    """
    far = download.dataset_of(datasets, download.FARPHOTO)
    assets, absent = download.published_farphoto(
        world, datasets, fetch_json, area=area, surroundings=surroundings
    )
    return {
        "absent": sorted(absent),
        "collection": far["collection"],
        "edition": download.edition_of(datasets, download.FARPHOTO),
        "resolution_m": far["resolution_m"],
        "tiles": {asset.tile: {"file": asset.name, "sha256": asset.sha256} for asset in assets},
    }


@dataclass(frozen=True)
class _Fit:
    """What `fit_problem` compares for one dataset."""

    keys: tuple[str, ...]  # the entry's keys that must equal the datasets config's
    files: str | None  # the entry's object of files, "tiles" or "sheets"; None: one national file
    ids: Callable | None = None  # (world, area) -> the ids the area needs, in the order listed
    editions: bool = False  # every file's `edition` must be one of the config's `editions`
    absent: bool = False  # the entry's `absent` cells and its files are together exactly the ids
    surrounds: bool = False  # `ids` is asked (world, area, surroundings config): the far datasets


def _regio_ids(world: World, area: str, surroundings: dict) -> list[str]:
    """The swissALTIRegio tiles the surroundings of `area` need, by the config given.

    `download.regio_tiles` (looked up when this runs, so the one rule is the one asked) with the
    area's `margin_m` and `spacing_m` in the `surroundings` config (brief v0.6.0-02, v0.6.0-07).
    """
    margin_m, spacing_m = download.surroundings_margin_spacing(surroundings, area)
    return download.regio_tiles(world, area, margin_m=margin_m, spacing_m=spacing_m)


def _farphoto_ids(world: World, area: str, surroundings: dict) -> list[str]:
    """The 1 km cells SWISSIMAGE's 2 m asset is read for, by the margin of the config given.

    `download.farphoto_cells` (looked up when this runs) with the area's `margin_m` in the
    `surroundings` config; the spacing does not change the cells.
    """
    margin_m, _ = download.surroundings_margin_spacing(surroundings, area)
    return download.farphoto_cells(world, area, margin_m=margin_m)


_FITS = {
    download.DATASET: _Fit(("collection", "edition", "resolution_m"), "tiles", download.area_tiles),
    download.BUILDINGS: _Fit(("collection", "edition"), "sheets", download.area_sheets),
    download.PHOTO: _Fit(("collection", "edition", "resolution_m"), "tiles", download.area_tiles),
    download.SURFACE: _Fit(
        ("collection", "resolution_m"), "tiles", download.area_tiles, editions=True
    ),
    download.TLM: _Fit(("collection", "edition"), None),
    download.REGIO: _Fit(
        ("collection", "edition", "resolution_m"), "tiles", _regio_ids, surrounds=True
    ),
    download.FARPHOTO: _Fit(
        ("collection", "edition", "resolution_m"),
        "tiles",
        _farphoto_ids,
        absent=True,
        surrounds=True,
    ),
    download.BOUNDARIES: _Fit(("collection", "edition"), None),
}


def fit_problem(
    lock: object,
    datasets: dict,
    world: World | None,
    area: str | None,
    dataset: str,
    *,
    surroundings: dict | None = None,
    ids: Iterable[str] | None = None,
) -> str | None:
    """Why the lock's entry for `dataset` does not fit the configs and `area`, or None.

    It fits when it exists, is for the datasets config's collection, edition and (where it
    has one) resolution, and pins exactly the tiles or map sheets the area needs
    (`download.area_tiles`, `download.area_sheets`, or explicit `ids`), none missing and none
    beside them: a lock that pins others too would download and then be refused by the step
    and by `manifest` (brief M3-01, M2 R1 I-04, M2 V1-P-01, V1-P-02, V1-P-07). swissSURFACE3D
    has no one edition: every tile's own must be one of the config's `editions`. swissTLM3D and
    swissBOUNDARIES3D are national files, so `world` and `area` are not read for them (None
    is fine). The text is the whole refusal for the caller to raise in its own error class; it
    names the area (not for national files) and the lock command that fixes it,
    `python -m mattini lock <x>`, and no other command.
    """
    if dataset == download.SENTINEL:
        download.edition_of(datasets, download.SENTINEL)
        sentinel.check_sentinel_config(datasets, fail=download.DownloadError)
        return sentinel.fit_problem(lock, datasets)
    if dataset not in _FITS:
        raise ValueError(f"no fit rule for dataset {dataset!r}: the lock knows {sorted(_FITS)}")
    fit = _FITS[dataset]
    if fit.surrounds and surroundings is None:
        raise TypeError(
            f"fit_problem for {dataset!r} needs the surroundings config (surroundings=...): the "
            f"tiles or cells it asks for depend on config/surroundings.json's margin"
        )
    config = download.dataset_of(datasets, dataset)
    if "edition" in fit.keys:
        download.edition_of(datasets, dataset)  # a config that lists editions is a refusal
    if fit.editions:
        download.editions_of(datasets, dataset)  # and so is one that pins a single edition
    where = f" (area {area!r})" if fit.files is not None else ""

    def problem(message: str) -> str:
        return (
            f"the lock {message}{where}; `{download.LOCK_COMMAND_OF[dataset]}` writes the "
            f"lock's {dataset} entry for the config"
        )

    locked = lock.get("datasets") if isinstance(lock, dict) else None
    entry = locked.get(dataset) if isinstance(locked, dict) else None
    if not isinstance(entry, dict):
        return problem(f"has no {dataset!r} entry")
    for key in fit.keys:
        if entry.get(key) != config[key]:
            return problem(
                f"is for {dataset} {key} {entry.get(key)!r}, the config pins {config[key]!r}"
            )
    if fit.files is None:
        return None
    pinned = entry.get(fit.files)
    if not isinstance(pinned, dict):
        return problem(f"has no {fit.files}")
    if ids is not None:
        needed = list(ids)
    elif fit.surrounds:
        needed = fit.ids(world, area, surroundings)
    else:
        needed = fit.ids(world, area)
    has_absent = fit.absent or (dataset in OPTIONAL_ABSENT_DATASETS and "absent" in entry)
    if has_absent:
        absent_msg = _absent_fit_problem(entry, pinned, needed, fit.files, problem)
        if absent_msg:
            return absent_msg
    else:
        missing = [part for part in needed if part not in pinned]
        if missing:
            return problem(f"pins no checksum for the {fit.files} {missing} of the area")
        if set(pinned) != set(needed):
            return problem(
                f"pins the {fit.files} {sorted(pinned)}, the area needs exactly {needed}"
            )
    if fit.editions:
        for part in needed:
            if part not in pinned:
                continue
            edition = pinned[part].get("edition") if isinstance(pinned[part], dict) else None
            if edition not in config["editions"]:
                return problem(
                    f"pins {part} in edition {edition!r}, which is none of the config's "
                    f"editions {config['editions']}"
                )
    return None


def _absent_fit_problem(
    entry: dict, pinned: dict, needed: list[str], files: str, problem: Callable[[str], str]
) -> str | None:
    """`fit_problem`'s rest for an entry with `absent` ids: they and the files are the ids.

    Each refusal names the ids at fault (the first few: a margin changed from 0 to 20'000 would
    otherwise list some 1800 cells in one line).
    """
    kind = files[:-1]
    absent = entry.get("absent")
    if not isinstance(absent, list) or not all(isinstance(cell, str) for cell in absent):
        return problem(f"has no absent list of {kind} ids")
    both = [cell for cell in absent if cell in pinned]
    if both:
        noun = "cells" if files == "tiles" else files
        return problem(f"records the {noun} {_some(both)} both as pinned {files} and as absent")
    missing = [cell for cell in needed if cell not in pinned and cell not in absent]
    if missing:
        return problem(
            f"neither pins a checksum for nor records as absent the {files} {_some(missing)} "
            f"of the area"
        )
    wanted = set(needed)
    extra = sorted(cell for cell in [*pinned, *absent] if cell not in wanted)
    if extra:
        return problem(f"holds the {files} {_some(extra)}, which the area does not need")
    return None


def _some(parts: list[str], limit: int = 6) -> str:
    """`parts` as a list, or its first `limit` and how many more when it is long."""
    return str(parts) if len(parts) <= limit else f"{parts[:limit]} and {len(parts) - limit} more"


def shape_problem(lock: object) -> str | None:
    """Why `lock` is not a well-formed lock (`validate_lock`), as the whole refusal text, or None.

    For the steps, which are given a lock in memory and refuse it in their own error class
    (brief M3-13): `fit_problem` asks whether the entries fit the configs and the area, this
    asks whether the lock is the lock's exact structure, every entry's key set, file name and
    SHA-256 included. It names `the lock` and all nine lock commands, as `validate_lock` does.
    """
    try:
        validate_lock(lock, "the lock")
    except LockError as exc:
        return str(exc)
    return None


def entry_sha256(entry: dict) -> str:
    """The SHA-256 of a dataset's lock entry rendered canonically (brief M2-07, SPEC §8).

    `json.dumps(entry, sort_keys=True, separators=(",", ":"), ensure_ascii=False)` in
    UTF-8: what `computed_for.inputs_sha256` in the steps' configs records for the entry
    design computed the expected values from. A step with several datasets records the
    same form over {dataset: entry}: `entries_sha256`.
    """
    return _canonical_sha256(entry)


def entries_sha256(lock: dict, names: Iterable[str]) -> str:
    """The SHA-256 of the lock's entries for `names`, rendered canonically (brief M3-13, SPEC §8).

    `json.dumps({name: entry for name in names}, sort_keys=True, separators=(",", ":"),
    ensure_ascii=False)` in UTF-8, over exactly the named datasets, in no order of their own:
    what `computed_for.inputs_sha256` records for a step that reads several datasets (the
    roofs: swissbuildings3d and swissimage; the trees: swissalti3d, swissbuildings3d,
    swisssurface3d and swisstlm3d). This is the one home of the rule; a step with one
    dataset uses `entry_sha256`. A name the lock has no entry for is a LockError naming the
    command that writes it, never a KeyError.
    """
    entries = lock.get("datasets") if isinstance(lock, dict) else None
    result = {}
    for name in names:
        entry = entries.get(name) if isinstance(entries, dict) else None
        if entry is None:
            command = download.LOCK_COMMAND_OF.get(name)
            hint = f"`{command}` writes it" if command else f"the lock knows {sorted(DATASET_KEYS)}"
            raise LockError(f"the lock has no {name!r} entry; {hint}")
        result[name] = entry
    return _canonical_sha256(result)


def _canonical_sha256(value: object) -> str:
    """The SHA-256 of `value` as canonical JSON: sorted keys, no spaces, UTF-8, not ASCII-escaped."""
    text = json.dumps(value, sort_keys=True, separators=(",", ":"), ensure_ascii=False)
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def with_entry(lock: dict | None, dataset: str, entry: dict) -> dict:
    """A new lock: `lock` (or an empty one for None) with `dataset`'s entry set to `entry`.

    Every other dataset's entry is kept as it was; neither argument is changed.
    `write_lock` validates the result before anything is written.
    """
    result = copy.deepcopy(lock) if lock is not None else {"schema": SCHEMA, "datasets": {}}
    result["datasets"][dataset] = copy.deepcopy(entry)
    return result


def build_lock(world: World, datasets: dict, fetch_json: download.FetchJson, *, area: str) -> dict:
    """A lock holding the swissALTI3D entry for `area` only (`terrain_entry`), from STAC only."""
    return with_entry(None, download.DATASET, terrain_entry(world, datasets, fetch_json, area=area))


def write_lock(lock: dict, path: Path | str = LOCK_PATH) -> Path:
    """Validate `lock` and write it to `path` through a `.part` rename; return the path."""
    path = Path(path)
    validate_lock(lock, path)
    text = json.dumps(lock, indent=2, sort_keys=True, ensure_ascii=False) + "\n"
    part = path.with_name(path.name + ".part")
    part.write_bytes(text.encode("utf-8"))
    os.replace(part, path)
    return path


def load_lock(path: Path | str = LOCK_PATH) -> dict:
    """The lock at `path`, validated; a missing or malformed one is a LockError naming it."""
    path = Path(path)
    try:
        raw = path.read_bytes()
    except OSError as exc:
        raise _error(path, f"cannot read the lock: {exc}") from exc
    return _parsed(raw, path)


def load_lock_or_none(path: Path | str = LOCK_PATH) -> dict | None:
    """The lock at `path` for the lock command to add an entry to; None when there is none.

    A lock that exists but cannot be read or is malformed is a LockError: the command keeps
    every other dataset's entry, so it never replaces a lock it cannot read.
    """
    path = Path(path)
    try:
        raw = path.read_bytes()
    except FileNotFoundError:
        return None
    except OSError as exc:
        problem = _error(path, f"cannot read the lock: {exc}")
    else:
        try:
            return _parsed(raw, path)
        except LockError as exc:
            problem = exc
    raise LockError(
        f"{problem}. The lock command replaces one dataset's entry and keeps the others, so "
        f"it does not overwrite a lock it cannot read: restore {path} from git, or delete it "
        f"and lock every dataset again"
    ) from problem


def validate_lock(lock: object, path: Path | str) -> None:
    """Raise a LockError naming `path` unless `lock` has the lock's exact structure."""

    def fail(message: str) -> LockError:
        return _error(path, message)

    if not isinstance(lock, dict) or set(lock) != TOP_LEVEL_KEYS:
        raise fail(f"the top level must have exactly the keys {sorted(TOP_LEVEL_KEYS)}")
    if type(lock["schema"]) is not int or lock["schema"] != SCHEMA:
        raise fail(f"schema must be {SCHEMA}, found {lock['schema']!r}")
    datasets = lock["datasets"]
    if not isinstance(datasets, dict) or not datasets:
        raise fail("datasets must be a non-empty object")
    for name, dataset in datasets.items():
        if name not in DATASET_KEYS:
            raise fail(f"unknown dataset {name!r}: the lock knows {sorted(DATASET_KEYS)}")
        keys = DATASET_KEYS[name]
        allowed = keys | {"absent"} if name in OPTIONAL_ABSENT_DATASETS else keys
        if not isinstance(dataset, dict) or not (keys <= set(dataset) <= allowed):
            raise fail(f"dataset {name!r} must have exactly the keys {sorted(keys)}")
        for key in ("collection", "edition"):
            if key in keys and (not isinstance(dataset[key], str) or not dataset[key]):
                raise fail(f"dataset {name!r}: {key} must be a non-empty string")
        if "resolution_m" in keys:
            resolution = dataset["resolution_m"]
            if type(resolution) not in (int, float) or not (
                math.isfinite(resolution) and resolution > 0
            ):
                raise fail(f"dataset {name!r}: resolution_m must be a positive number of metres")
        if name in (download.TLM, download.BOUNDARIES):
            _check_file(f"dataset {name!r}", dataset, fail)
            continue
        if name == download.SENTINEL:
            _check_sentinel_scenes(f"dataset {name!r}", dataset["scenes"], fail)
            continue
        if name == download.BUILDINGS:
            parts, kind, pattern, form = dataset["sheets"], "sheet", SHEET_ID, "like '1348-11'"
        else:
            parts, kind, pattern, form = dataset["tiles"], "tile", TILE_ID, "'<e km>-<n km>'"
        entry_keys = SURFACE_TILE_ENTRY_KEYS if name == download.SURFACE else TILE_ENTRY_KEYS
        if not isinstance(parts, dict) or not parts:
            raise fail(f"dataset {name!r}: {kind}s must be a non-empty object")
        for part, entry in parts.items():
            where = f"dataset {name!r}, {kind} {part!r}"
            if not isinstance(part, str) or not pattern.fullmatch(part):
                raise fail(f"{where}: a {kind} id is {form}")
            if not isinstance(entry, dict) or set(entry) != entry_keys:
                raise fail(f"{where}: must have exactly the keys {sorted(entry_keys)}")
            if name == download.SURFACE and not (
                isinstance(entry["edition"], str) and YEAR.fullmatch(entry["edition"])
            ):
                raise fail(
                    f"{where}: edition must be a year like '2021', found {entry['edition']!r}"
                )
            _check_file(where, entry, fail)
        if "absent" in dataset:
            _check_absent(
                f"dataset {name!r}",
                dataset["absent"],
                parts,
                fail,
                pattern=pattern,
                form=form,
                kind=kind,
            )


def _check_absent(
    where: str,
    absent: object,
    parts: dict,
    fail,
    *,
    pattern: re.Pattern[str] = TILE_ID,
    form: str = "'<e km>-<n km>'",
    kind: str = "tile",
) -> None:
    """Refuse an `absent` that is not a sorted list of distinct ids, none of them in `parts`."""
    if not isinstance(absent, list):
        raise fail(f"{where}: absent must be a list of {kind} ids")
    for part in absent:
        if not isinstance(part, str) or not pattern.fullmatch(part):
            raise fail(f"{where}: absent holds {part!r}, but a {kind} id is {form}")
    if absent != sorted(set(absent)):
        raise fail(f"{where}: absent must be sorted and without repeats")
    for part in absent:
        if part in parts:
            raise fail(f"{where}, {kind} {part!r}: pinned in {kind}s and also listed in absent")


def _check_sentinel_scenes(where: str, scenes: object, fail) -> None:
    """Validate `sentinel2_l2a` `scenes` with `LockError`-compatible field complaints."""
    if not isinstance(scenes, dict) or not scenes:
        raise fail(f"{where}: scenes must be a non-empty object")
    for scene_id, entry in scenes.items():
        ctx = f"{where}, scene {scene_id!r}"
        if not isinstance(scene_id, str) or not sentinel.SCENE_ID.fullmatch(scene_id):
            raise fail(f"{ctx}: a scene id is like 'S2A_32TLR_20230906_1_L2A'")
        if not isinstance(entry, dict) or set(entry) != sentinel.SCENE_ENTRY_KEYS:
            raise fail(f"{ctx}: must have exactly the keys {sorted(sentinel.SCENE_ENTRY_KEYS)}")
        for key in ("datetime", "href"):
            if not isinstance(entry[key], str) or not entry[key]:
                raise fail(f"{ctx}: {key} must be a non-empty string")
        _check_file(ctx, entry, fail)


def _check_file(where: str, entry: dict, fail) -> None:
    """Refuse an entry whose `file` is not a plain file name or `sha256` not 64 lower-case hex."""
    if not isinstance(entry["file"], str) or not download.SAFE_NAME.fullmatch(entry["file"]):
        raise fail(f"{where}: file must be a plain file name, found {entry['file']!r}")
    if not isinstance(entry["sha256"], str) or not SHA256_HEX.fullmatch(entry["sha256"]):
        raise fail(f"{where}: sha256 must be 64 lower-case hex digits, found {entry['sha256']!r}")


def _parsed(raw: bytes, path: Path) -> dict:
    try:
        lock = json.loads(raw.decode("utf-8"))
    except (UnicodeDecodeError, ValueError) as exc:
        raise _error(path, f"not valid JSON: {exc}") from exc
    validate_lock(lock, path)
    return lock


def _error(path: Path | str, message: str) -> LockError:
    quoted = [f"`{command}`" for command in LOCK_COMMANDS]
    commands = f"{', '.join(quoted[:-1])} and {quoted[-1]}"
    return LockError(f"{path}: {message} ({commands} write the lock)")
