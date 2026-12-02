"""Per-1 km-tile source buildings meshes and sidecars (`<source_root>/buildings/<tile>.bin|.json`).

Builds deterministic, world-local 1 km building chunks from locked, downloaded
swissBUILDINGS3D LK25 sixteenth sheets (`sheets.sheets_near`). Each building is snapped,
assigned to the single 1 km tile holding its snapped bounding-box centre, validated as a
closed, consistently oriented solid, oriented counter-clockwise seen from outside, and
transformed into world-local coordinates using `world.to_local` (`origin_lv95`,
`height_offset_m`, `axes`) rounded once to float32, matching `mattini.buildings` byte-for-byte.

Sheets recorded in `lock["datasets"]["swissbuildings3d"].get("absent", [])` are treated
cleanly as zero buildings so tiles covered only by absent sheets write deterministic empty
`.bin` chunks (`0` buildings, `0` triangles) and sidecars.
"""

from __future__ import annotations

import hashlib
import json
import math
import multiprocessing
import os
from collections.abc import Callable, Iterable
from concurrent.futures import ProcessPoolExecutor
from pathlib import Path

import numpy as np

from mattini import buildings as buildings_step
from mattini.buildings import (
    BUILDINGS,
    FORMAT,
    LOCK_COMMAND,
    MAX_INDEX,
    PROVENANCE,
    SAFE_NAME,
    SHA256_HEX,
    TILE_ID,
    TILE_M,
    TRIANGLE_BYTES,
    VERTEX_BYTES,
    BuildingsError,
    _check_solid,
    _json_bytes,
    _read_sheet_file,
    _replace,
    _signed_volume,
    _snapped,
    _weld,
)
from mattini.lock import entry_sha256 as lock_entry_sha256
from mattini.sheets import SHEET_ID, sheets_near
from mattini.world import World, parse_world, read_config_bytes

DEFAULT_WORKERS = 8
SCHEMA = 1

Box = tuple[float, float, float, float]
Progress = Callable[[str], None]


def tile_box(tile: str) -> Box:
    """Return the LV95 box `(e_min, e_max, n_min, n_max)` in metres for `<e km>-<n km>`."""
    if not isinstance(tile, str) or not TILE_ID.fullmatch(tile):
        raise BuildingsError(f"invalid tile id {tile!r}: expected '<e km>-<n km>'")
    e_km, n_km = (int(part) for part in tile.split("-"))
    return (
        float(e_km * TILE_M),
        float((e_km + 1) * TILE_M),
        float(n_km * TILE_M),
        float((n_km + 1) * TILE_M),
    )


def _resolve_workers(workers: int | None) -> int:
    if workers is None:
        return min(os.cpu_count() or 1, DEFAULT_WORKERS)
    if type(workers) is not int or workers < 1:
        raise BuildingsError(f"workers must be a positive integer, found {workers!r}")
    return workers


def _validate_world(world: World) -> str:
    world_raw = read_config_bytes(world.path)
    if parse_world(world_raw, world.path) != world:
        raise BuildingsError(
            f"{world.path}: the world config changed while the buildings were built"
        )
    return hashlib.sha256(world_raw).hexdigest()


def _validate_datasets_and_lock(datasets: dict, lock: dict) -> tuple[dict, dict, set[str], str]:
    if not isinstance(datasets, dict) or BUILDINGS not in datasets:
        raise BuildingsError(f"the datasets config has no {BUILDINGS!r} dataset")
    dataset = datasets[BUILDINGS]
    for key in ("collection", "edition"):
        if not isinstance(dataset.get(key), str) or not dataset[key]:
            raise BuildingsError(f"the datasets config's {BUILDINGS!r} has no {key!r}")

    locked_datasets = lock.get("datasets") if isinstance(lock, dict) else None
    entry = locked_datasets.get(BUILDINGS) if isinstance(locked_datasets, dict) else None
    if not isinstance(entry, dict):
        raise BuildingsError(f"the lock has no {BUILDINGS!r} entry; `{LOCK_COMMAND}` writes it")
    for key in ("collection", "edition"):
        if entry.get(key) != dataset[key]:
            raise BuildingsError(
                f"the lock's {BUILDINGS!r} {key} is {entry.get(key)!r}, the datasets config pins "
                f"{dataset[key]!r}; `{LOCK_COMMAND}` updates the lock"
            )

    pinned = entry.get("sheets")
    if not isinstance(pinned, dict):
        raise BuildingsError(
            f"the lock's {BUILDINGS!r} entry has no sheets; `{LOCK_COMMAND}` writes it"
        )
    for sheet, meta in pinned.items():
        if not isinstance(sheet, str) or not SHEET_ID.fullmatch(sheet):
            raise BuildingsError(
                f"the lock has invalid sheet id {sheet!r}; `{LOCK_COMMAND}` writes it"
            )
        if (
            not isinstance(meta, dict)
            or set(meta) != {"file", "sha256"}
            or not (isinstance(meta["file"], str) and SAFE_NAME.fullmatch(meta["file"]))
            or not (isinstance(meta["sha256"], str) and SHA256_HEX.fullmatch(meta["sha256"]))
        ):
            raise BuildingsError(
                f"the lock's sheet {sheet!r} entry is malformed; `{LOCK_COMMAND}` writes it"
            )

    absent = entry.get("absent", [])
    if not isinstance(absent, list) or not all(
        isinstance(s, str) and SHEET_ID.fullmatch(s) for s in absent
    ):
        raise BuildingsError(
            f"the lock's {BUILDINGS!r} absent list is malformed; `{LOCK_COMMAND}` writes it"
        )
    if absent != sorted(set(absent)):
        raise BuildingsError(
            f"the lock's {BUILDINGS!r} absent list is not sorted and distinct; `{LOCK_COMMAND}` writes it"
        )
    both = [s for s in absent if s in pinned]
    if both:
        raise BuildingsError(
            f"the lock lists sheets {both} both as pinned and as absent; `{LOCK_COMMAND}` writes it"
        )

    return dataset, pinned, set(absent), lock_entry_sha256(entry)


def _provenance_entries(
    path: Path, dataset: dict, needed_sheets: list[str], pinned: dict[str, dict]
) -> dict[str, dict]:
    """Load `provenance.json` and verify every needed present sheet matches the lock."""
    download_cmd = buildings_step.DOWNLOAD_COMMAND

    def fail(message: str) -> BuildingsError:
        return BuildingsError(f"{path}: {message}; `{download_cmd}` downloads what it asks for")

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
        wanted = BUILDINGS if key == "dataset" else dataset[key]
        if provenance.get(key) != wanted:
            raise fail(f"it lists {key} {provenance.get(key)!r}, the config asks for {wanted!r}")

    entries = provenance.get("sheets")
    if not isinstance(entries, list) or not all(isinstance(e, dict) for e in entries):
        raise fail("its sheets are not a list of objects")

    by_sheet: dict[str, dict] = {}
    for entry in entries:
        sheet = entry.get("sheet")
        name, sha256 = entry.get("file"), entry.get("sha256")
        if not isinstance(sheet, str) or not SHEET_ID.fullmatch(sheet):
            raise fail(f"sheet {sheet!r}: invalid sheet id")
        if not (isinstance(name, str) and SAFE_NAME.fullmatch(name)):
            raise fail(f"sheet {sheet}: file {name!r} is not a plain file name")
        if not (isinstance(sha256, str) and SHA256_HEX.fullmatch(sha256)):
            raise fail(f"sheet {sheet}: invalid sha256 {sha256!r}")
        if sheet in by_sheet:
            raise fail(f"sheet {sheet} is listed more than once")
        by_sheet[sheet] = entry

    for sheet in needed_sheets:
        if sheet not in by_sheet:
            raise fail(f"it does not list sheet {sheet}")
        entry = by_sheet[sheet]
        locked = pinned[sheet]
        if entry["file"] != locked["file"] or entry["sha256"] != locked["sha256"]:
            raise BuildingsError(
                f"sheet {sheet}: provenance.json lists {entry['file']} with SHA-256 "
                f"{entry['sha256']}, the lock pins {locked['file']} with SHA-256 "
                f"{locked['sha256']}; `{download_cmd}` fetches the locked sheets"
            )
    return by_sheet


def _process_sheet(
    task: tuple[str, str, str, frozenset[str], World],
) -> tuple[str, int, list[dict]]:
    """Read, verify, snap, validate, orient, and transform buildings belonging to `target_tiles`."""
    sheet, path_str, expected_sha256, target_tiles, world = task
    path = Path(path_str)
    data = _read_sheet_file(path, sheet)
    actual_sha256 = hashlib.sha256(data).hexdigest()
    if actual_sha256 != expected_sha256:
        raise BuildingsError(
            f"sheet {sheet}: {path} has SHA-256 {actual_sha256}, provenance.json and the lock "
            f"pin {expected_sha256}; `{buildings_step.DOWNLOAD_COMMAND}` fetches it again"
        )
    features = buildings_step.read_sheet(data, sheet)
    del data

    selected: list[dict] = []
    for raw_feature in features:
        feature = dict(raw_feature, sheet=sheet)
        snapped = _snapped(feature)
        es = [point[0] for triangle in snapped for point in triangle]
        ns = [point[1] for triangle in snapped for point in triangle]
        e_min, e_max = min(es), max(es)
        n_min, n_max = min(ns), max(ns)
        centre_e = (e_min + e_max) / 2
        centre_n = (n_min + n_max) / 2
        tile = f"{math.floor(centre_e / TILE_M)}-{math.floor(centre_n / TILE_M)}"
        if tile not in target_tiles:
            continue

        vertices, triangles = _weld(snapped)
        _check_solid(feature, triangles)
        if _signed_volume(feature, vertices, triangles) < 0:
            triangles = [(a, c, b) for a, b, c in triangles]
        hs = [point[2] for point in vertices]
        local = np.array([world.to_local(*vertex) for vertex in vertices], dtype=np.float64)
        selected.append(
            {
                "tile": tile,
                "uuid": feature["uuid"],
                "sheet": sheet,
                "objektart": feature["objektart"],
                "bounds_lv95": {
                    "e_max": e_max,
                    "e_min": e_min,
                    "h_max": max(hs),
                    "h_min": min(hs),
                    "n_max": n_max,
                    "n_min": n_min,
                },
                "centre_lv95": {"e": centre_e, "n": centre_n},
                "local": local,
                "triangles": triangles,
            }
        )
    return sheet, len(features), selected


def _is_default_read_sheet() -> bool:
    fn = buildings_step.read_sheet
    return (
        getattr(fn, "__module__", None) == "mattini.buildings"
        and getattr(fn, "__qualname__", None) == "read_sheet"
    )


def _assemble_tile(
    tile: str,
    records: list[dict],
    present_sheets: list[str],
    absent_sheets: list[str],
    world_sha256: str,
    entry_sha256: str,
) -> tuple[bytes, dict]:
    """Assemble deterministic `.bin` bytes and `.json` sidecar metadata for one 1 km tile."""
    ordered = sorted(records, key=lambda rec: rec["uuid"])
    vertices: list[np.ndarray] = []
    triangles: list[tuple[int, int, int]] = []
    building_entries: list[dict] = []
    vertex_offset = 0
    face_offset = 0

    for rec in ordered:
        local = rec["local"]
        faces = rec["triangles"]
        v_count = int(local.shape[0])
        f_count = len(faces)
        vertices.append(local)
        triangles.extend(
            (a + vertex_offset, b + vertex_offset, c + vertex_offset) for a, b, c in faces
        )
        building_entries.append(
            {
                "bounds_lv95": rec["bounds_lv95"],
                "centre_lv95": rec["centre_lv95"],
                "face_count": f_count,
                "face_start": face_offset,
                "objektart": rec["objektart"],
                "uuid": rec["uuid"],
                "vertex_count": v_count,
                "vertex_start": vertex_offset,
            }
        )
        vertex_offset += v_count
        face_offset += f_count

    if vertex_offset - 1 > MAX_INDEX:
        raise BuildingsError(f"chunk {tile}: {vertex_offset} vertices do not fit 32-bit indices")

    if ordered:
        positions = np.concatenate(vertices).astype("<f4")
        indices = np.array(triangles, dtype="<u4")
        data = positions.tobytes() + indices.tobytes()
        vertex_count = int(positions.shape[0])
        triangle_count = int(indices.shape[0])
    else:
        data = b""
        vertex_count = 0
        triangle_count = 0

    e_min, e_max, n_min, n_max = tile_box(tile)
    sidecar = {
        "absent_sheets": absent_sheets,
        "building_count": len(building_entries),
        "buildings": building_entries,
        "entry_sha256": entry_sha256,
        "file": f"buildings/{tile}.bin",
        "format": FORMAT,
        "lv95_box": {
            "e_max": e_max,
            "e_min": e_min,
            "n_max": n_max,
            "n_min": n_min,
        },
        "schema": SCHEMA,
        "sha256": hashlib.sha256(data).hexdigest(),
        "sheets": present_sheets,
        "tile": tile,
        "triangle_count": triangle_count,
        "vertex_count": vertex_count,
        "world_sha256": world_sha256,
    }
    return data, sidecar


def build_source_buildings(
    world: World,
    datasets: dict,
    lock: dict,
    tiles: Iterable[str],
    raw_root: Path | str,
    source_root: Path | str,
    *,
    workers: int | None = None,
    progress: Progress | None = None,
) -> list[dict]:
    """Build `<source_root>/buildings/<tile>.bin` and `<tile>.json` for `tiles`.

    Reads only the LK25 sixteenth sheets (`sheets.sheets_near`) present in `lock` for the
    requested tiles; treats `absent` sheets cleanly as zero buildings so tiles with only
    absent sheets write deterministic empty `.bin` chunks (`0` buildings, `0` triangles).
    Returns the sidecar dicts sorted by tile id.
    """
    say = progress or (lambda _message: None)
    resolved_workers = _resolve_workers(workers)
    world_sha256 = _validate_world(world)
    dataset, pinned, absent_set, entry_sha256 = _validate_datasets_and_lock(datasets, lock)

    raw_tiles = list(tiles)
    for tile in raw_tiles:
        tile_box(tile)
    sorted_tiles = sorted(set(raw_tiles))
    if not sorted_tiles:
        return []

    tile_sheets: dict[str, list[str]] = {}
    for tile in sorted_tiles:
        try:
            near = sheets_near(tile_box(tile))
        except ValueError as exc:
            raise BuildingsError(f"tile {tile}: {exc}") from exc
        for sheet in near:
            if sheet not in pinned and sheet not in absent_set:
                raise BuildingsError(
                    f"tile {tile}: sheet {sheet} is neither pinned nor absent in the lock; "
                    f"`{LOCK_COMMAND}` updates the lock"
                )
        tile_sheets[tile] = near

    needed_present = sorted(
        {sheet for near in tile_sheets.values() for sheet in near if sheet in pinned}
    )

    all_records: list[dict] = []
    if needed_present:
        raw_dir = Path(raw_root) / BUILDINGS / dataset["edition"]
        listed = _provenance_entries(raw_dir / PROVENANCE, dataset, needed_present, pinned)
        target_tiles = frozenset(sorted_tiles)
        tasks = [
            (
                sheet,
                str(raw_dir / listed[sheet]["file"]),
                listed[sheet]["sha256"],
                target_tiles,
                world,
            )
            for sheet in needed_present
        ]
        if resolved_workers > 1 and len(tasks) > 1 and _is_default_read_sheet():
            mp_ctx = multiprocessing.get_context("spawn")
            with ProcessPoolExecutor(
                max_workers=min(resolved_workers, len(tasks)), mp_context=mp_ctx
            ) as pool:
                sheet_results = list(pool.map(_process_sheet, tasks))
        else:
            sheet_results = [_process_sheet(task) for task in tasks]

        for sheet, total_features, selected in sheet_results:
            say(f"sheet {sheet}: {total_features} features read, {len(selected)} selected")
            all_records.extend(selected)

    seen: dict[str, int] = {}
    for rec in all_records:
        seen[rec["uuid"]] = seen.get(rec["uuid"], 0) + 1
    for rec in all_records:
        if seen[rec["uuid"]] > 1:
            raise BuildingsError(
                f"sheet {rec['sheet']}, UUID {rec['uuid']}: the UUID is selected "
                f"{seen[rec['uuid']]} times; a building is in one place"
            )

    by_tile: dict[str, list[dict]] = {tile: [] for tile in sorted_tiles}
    for rec in all_records:
        by_tile[rec["tile"]].append(rec)

    built: list[tuple[str, bytes, dict]] = []
    for tile in sorted_tiles:
        near = tile_sheets[tile]
        present_for_tile = sorted(s for s in near if s in pinned)
        absent_for_tile = sorted(s for s in near if s in absent_set)
        data, sidecar = _assemble_tile(
            tile, by_tile[tile], present_for_tile, absent_for_tile, world_sha256, entry_sha256
        )
        built.append((tile, data, sidecar))

    buildings_dir = Path(source_root) / "buildings"
    buildings_dir.mkdir(parents=True, exist_ok=True)
    for tile, data, sidecar in built:
        _replace(buildings_dir / f"{tile}.bin", data)
        _replace(buildings_dir / f"{tile}.json", _json_bytes(sidecar))
    say(
        f"wrote {len(built)} source building tiles to {buildings_dir} "
        f"({sum(s['building_count'] for _, _, s in built)} buildings)"
    )
    return [sidecar for _, _, sidecar in built]


def read_source_tile(source_root: Path | str, tile: str) -> tuple[dict, bytes]:
    """Read and verify `<source_root>/buildings/<tile>.json` and `<tile>.bin`."""
    tile_box(tile)
    buildings_dir = Path(source_root) / "buildings"
    sidecar_path = buildings_dir / f"{tile}.json"
    bin_path = buildings_dir / f"{tile}.bin"
    try:
        sidecar = json.loads(sidecar_path.read_bytes().decode("utf-8"))
    except OSError as exc:
        raise BuildingsError(f"{sidecar_path}: cannot read sidecar: {exc}") from exc
    except (UnicodeDecodeError, ValueError) as exc:
        raise BuildingsError(f"{sidecar_path}: not valid JSON: {exc}") from exc

    if not isinstance(sidecar, dict) or sidecar.get("tile") != tile:
        raise BuildingsError(f"{sidecar_path}: sidecar tile mismatch for {tile!r}")
    v_count = sidecar.get("vertex_count")
    t_count = sidecar.get("triangle_count")
    expected_sha = sidecar.get("sha256")
    if (
        type(v_count) is not int
        or v_count < 0
        or type(t_count) is not int
        or t_count < 0
        or not (isinstance(expected_sha, str) and SHA256_HEX.fullmatch(expected_sha))
    ):
        raise BuildingsError(f"{sidecar_path}: malformed sidecar counts or sha256")

    try:
        data = bin_path.read_bytes()
    except OSError as exc:
        raise BuildingsError(f"{bin_path}: cannot read mesh chunk: {exc}") from exc

    expected_bytes = VERTEX_BYTES * v_count + TRIANGLE_BYTES * t_count
    if len(data) != expected_bytes:
        raise BuildingsError(f"{bin_path}: expected {expected_bytes} bytes, found {len(data)}")
    actual_sha256 = hashlib.sha256(data).hexdigest()
    if actual_sha256 != expected_sha:
        raise BuildingsError(
            f"{bin_path}: sha256 {actual_sha256} does not match sidecar {expected_sha}"
        )
    return sidecar, data
