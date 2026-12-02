"""Keyless Copernicus Sentinel-2A L2A 10 m TCI.tif COGs from Earth Search STAC.

Locks, downloads, SHA-256-verifies, and reprojects the four same-day 2023-09-06 Sentinel-2A L2A
scenes matching SWISSIMAGE 2023 (`S2A_32TLR_20230906_1_L2A`, `S2A_32TMR_20230906_1_L2A`,
`S2A_32TLS_20230906_1_L2A`, `S2A_32TMS_20230906_1_L2A`) from Element84's Earth Search STAC API
(`https://earth-search.aws.element84.com/v1/search`, collection `sentinel-2-l2a`), under the pure
Copernicus open licence (`"Contains modified Copernicus Sentinel data [2023]"`).

The scenes are UTM 32N (`EPSG:32632`) 10 m True Color Image (`TCI.tif`) Cloud-Optimized GeoTIFFs
with uint8 RGB bands and nodata `0` (all three channels zero). Reprojection targets an LV95
(`EPSG:2056`) pixel grid at `cell_m` spacing using single-threaded alpha-normalized bilinear
resampling so nodata boundaries do not darken valid pixels and genuine nodata/zero pixels remain
explicitly unmarked (`valid == False`) for altitude-band fallback in `farcolour`.
"""

from __future__ import annotations

import hashlib
import http.client
import json
import math
import os
import re
import tempfile
import urllib.error
import urllib.request
from collections.abc import Callable, Sequence
from dataclasses import dataclass
from pathlib import Path

import numpy as np
import rasterio
from rasterio.crs import CRS
from rasterio.errors import RasterioError
from rasterio.transform import Affine
from rasterio.warp import Resampling, reproject, transform_bounds
from rasterio.windows import Window, from_bounds

from mattini.download import (
    PROVENANCE,
    PROVENANCE_SCHEMA,
    parse_multihash_sha256,
    urllib_fetch_file,
)

DATASET = "sentinel2_l2a"
COLLECTION = "sentinel-2-l2a"
EDITION = "2023-09"
SCENE_DATE = "2023-09-06"
RESOLUTION_M = 10
ATTRIBUTION = "Contains modified Copernicus Sentinel data [2023]"
STAC_SEARCH_URL = "https://earth-search.aws.element84.com/v1/search"
SCENES = (
    "S2A_32TLR_20230906_1_L2A",
    "S2A_32TLS_20230906_1_L2A",
    "S2A_32TMR_20230906_1_L2A",
    "S2A_32TMS_20230906_1_L2A",
)
ASSET_KEY = "visual"
ASSET_SUFFIX = "TCI.tif"
TARGET_EPSG = 2056
BANDS = 3
DATASETS_CONFIG_NAME = "config/datasets.json"
LOCK_COMMAND = "python -m mattini lock sentinel"
DOWNLOAD_COMMAND = "python -m mattini download sentinel"
ATTEMPTS = 2
TIMEOUT_S = 60
USER_AGENT = "mattini-pipeline"
FETCH_ERRORS = (OSError, http.client.HTTPException)
SAFE_NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]*")
SHA256_HEX = re.compile(r"[0-9a-f]{64}")
SCENE_ID = re.compile(r"S2[AB]_[0-9]{2}[A-Z]{3}_([0-9]{8})_[0-9]+_L2A")
EDITION_PATTERN = re.compile(r"[0-9]{4}(?:-(?:0[1-9]|1[0-2]))?")
LOCK_ENTRY_KEYS = {"collection", "edition", "resolution_m", "scenes"}
SCENE_ENTRY_KEYS = {"datetime", "file", "href", "sha256"}

PostJson = Callable[[str, dict], object]
FetchFile = Callable[[str, Path], None]
Progress = Callable[[str], None]


class SentinelError(ValueError):
    """Sentinel-2 locking, download, verification, or reprojection failed; message says why."""


@dataclass(frozen=True)
class PublishedScene:
    """One Sentinel-2A L2A scene resolved from Earth Search STAC."""

    scene: str
    file: str
    href: str
    datetime: str
    epsg: int | None
    sha256: str | None


@dataclass(frozen=True)
class SentinelMosaic:
    """Reprojected LV95 RGB mosaic and validity mask (False on genuine nodata/zero)."""

    pixels: np.ndarray  # (rows, columns, 3) uint8
    valid: np.ndarray  # (rows, columns) bool
    attribution: str = ATTRIBUTION


def default_dataset_config() -> dict:
    """The canonical `sentinel2_l2a` entry for `config/datasets.json`."""
    return {
        "collection": COLLECTION,
        "edition": EDITION,
        "resolution_m": RESOLUTION_M,
        "attribution": ATTRIBUTION,
    }


def check_sentinel_config(
    datasets: object,
    *,
    fail: Callable[[str], Exception] = SentinelError,
) -> dict:
    """Validate and return `datasets['sentinel2_l2a']`; errors name `config/datasets.json`."""
    config = datasets.get(DATASET) if isinstance(datasets, dict) else None
    if not isinstance(config, dict):
        raise fail(f"{DATASETS_CONFIG_NAME} has no {DATASET!r} dataset")
    for key in ("collection", "attribution", "edition"):
        value = config.get(key)
        if not isinstance(value, str) or not value:
            raise fail(f"{DATASETS_CONFIG_NAME}: {DATASET} {key} must be a non-empty string")
    if not EDITION_PATTERN.fullmatch(config["edition"]):
        raise fail(
            f"{DATASETS_CONFIG_NAME}: {DATASET} edition must be 'YYYY' or 'YYYY-MM', "
            f"found {config['edition']!r}"
        )
    resolution = config.get("resolution_m")
    if type(resolution) not in (int, float) or not math.isfinite(resolution) or resolution <= 0:
        raise fail(
            f"{DATASETS_CONFIG_NAME}: {DATASET} resolution_m must be a positive number, "
            f"found {resolution!r}"
        )
    if "scenes" in config:
        _check_scene_list(config["scenes"], f"{DATASETS_CONFIG_NAME}: {DATASET} scenes", fail)
    if "stac_search_url" in config:
        url = config["stac_search_url"]
        if not isinstance(url, str) or not url:
            raise fail(
                f"{DATASETS_CONFIG_NAME}: {DATASET} stac_search_url must be a non-empty string"
            )
    return config


def configured_scenes(config: dict) -> list[str]:
    """The ordered scene ids pinned for `config` (sorted for deterministic lock/provenance)."""
    raw = config.get("scenes")
    return sorted(raw) if raw is not None else sorted(SCENES)


def _check_scene_list(scenes: object, where: str, fail: Callable[[str], Exception]) -> None:
    if not isinstance(scenes, list) or not scenes or not all(isinstance(s, str) for s in scenes):
        raise fail(f"{where} must be a non-empty list of scene ids")
    if len(set(scenes)) != len(scenes):
        raise fail(f"{where} must not repeat scene ids")
    for scene in scenes:
        if not SCENE_ID.fullmatch(scene):
            raise fail(f"{where}: invalid Sentinel-2 L2A scene id {scene!r}")


def urllib_post_json(url: str, payload: dict) -> object:
    """POST JSON to Earth Search STAC, retrying transient failures once."""
    body = json.dumps(payload).encode("utf-8")
    for attempt in range(ATTEMPTS):
        request = urllib.request.Request(
            url,
            data=body,
            headers={
                "Accept": "application/geo+json, application/json",
                "Content-Type": "application/json",
                "User-Agent": USER_AGENT,
            },
            method="POST",
        )
        try:
            with urllib.request.urlopen(request, timeout=TIMEOUT_S) as response:
                return json.load(response)
        except (*FETCH_ERRORS, ValueError) as exc:
            non_transient_4xx = (
                isinstance(exc, urllib.error.HTTPError)
                and 400 <= exc.code < 500
                and exc.code != 429
            )
            if non_transient_4xx or attempt + 1 >= ATTEMPTS:
                raise
    raise AssertionError("ATTEMPTS must be at least 1")


def published_scenes(
    datasets: dict,
    post_json: PostJson = urllib_post_json,
    *,
    scenes: Sequence[str] | None = None,
    stac_url: str | None = None,
) -> list[PublishedScene]:
    """Query Earth Search STAC for the pinned same-day Sentinel-2A L2A TCI.tif assets."""
    config = check_sentinel_config(datasets)
    wanted = sorted(scenes) if scenes is not None else configured_scenes(config)
    _check_scene_list(wanted, "scenes", SentinelError)
    url = stac_url or config.get("stac_search_url") or STAC_SEARCH_URL
    collection = config["collection"]
    edition = config["edition"]
    resolution = config["resolution_m"]

    payload = {"collections": [collection], "ids": wanted, "limit": len(wanted)}
    try:
        response = post_json(url, payload)
    except (*FETCH_ERRORS, ValueError) as exc:
        raise SentinelError(f"{url}: cannot query Earth Search STAC: {exc}") from exc
    if not isinstance(response, dict) or not isinstance(response.get("features"), list):
        raise SentinelError(f"{url}: expected a STAC FeatureCollection with a features list")

    by_id: dict[str, dict] = {}
    for feature in response["features"]:
        if not isinstance(feature, dict) or not isinstance(feature.get("id"), str):
            raise SentinelError(f"{url}: STAC feature is missing a string id")
        scene_id = feature["id"]
        if scene_id in by_id:
            raise SentinelError(f"{url}: duplicate STAC feature for scene {scene_id!r}")
        if scene_id not in wanted:
            raise SentinelError(f"{url}: unexpected STAC feature {scene_id!r}")
        by_id[scene_id] = feature

    missing = [s for s in wanted if s not in by_id]
    if missing:
        raise SentinelError(f"{url}: STAC search did not return pinned scene(s) {missing}")

    published: list[PublishedScene] = []
    for scene_id in wanted:
        published.append(
            _parse_feature(by_id[scene_id], scene_id, collection, edition, resolution, url)
        )
    return published


def _scene_expected_date(scene_id: str) -> str:
    match = SCENE_ID.fullmatch(scene_id)
    if match is None:
        raise SentinelError(f"invalid Sentinel-2 L2A scene id {scene_id!r}")
    ymd = match.group(1)
    return f"{ymd[:4]}-{ymd[4:6]}-{ymd[6:8]}"


def _parse_feature(
    feature: dict,
    scene_id: str,
    collection: str,
    edition: str,
    resolution: float,
    url: str,
) -> PublishedScene:
    def fail(message: str) -> SentinelError:
        return SentinelError(f"scene {scene_id} ({url}): {message}")

    feat_collection = feature.get("collection")
    if feat_collection is not None and feat_collection != collection:
        raise fail(f"collection is {feat_collection!r}, expected {collection!r}")

    properties = feature.get("properties")
    if not isinstance(properties, dict):
        raise fail("STAC feature has no properties")
    stamp = properties.get("datetime")
    expected_day = _scene_expected_date(scene_id)
    if not (
        isinstance(stamp, str)
        and stamp.startswith(f"{edition}-")
        and stamp.startswith(f"{expected_day}T")
    ):
        raise fail(
            f"datetime is {stamp!r}, expected same-day {expected_day!r} in edition {edition!r}"
        )

    epsg = properties.get("proj:epsg")
    if epsg is not None and type(epsg) is not int:
        raise fail(f"proj:epsg must be an integer, found {epsg!r}")

    assets = feature.get("assets")
    if not isinstance(assets, dict) or not isinstance(assets.get(ASSET_KEY), dict):
        raise fail(f"STAC feature has no {ASSET_KEY!r} asset")
    asset = assets[ASSET_KEY]
    href = asset.get("href")
    if not isinstance(href, str) or not href or not href.endswith(ASSET_SUFFIX):
        raise fail(f"asset {ASSET_KEY!r} href must end with {ASSET_SUFFIX!r}, found {href!r}")

    gsd = asset.get("gsd")
    if gsd is not None and gsd != resolution:
        raise fail(f"asset {ASSET_KEY!r} gsd is {gsd!r}, expected {resolution!r}")

    raster_bands = asset.get("raster:bands")
    if raster_bands is not None:
        if not isinstance(raster_bands, list) or len(raster_bands) != BANDS:
            raise fail(f"asset {ASSET_KEY!r} raster:bands must describe {BANDS} bands")
        for band in raster_bands:
            if not isinstance(band, dict) or band.get("data_type") != "uint8":
                raise fail(f"asset {ASSET_KEY!r} raster:bands must be uint8")

    sha256: str | None = None
    if "file:checksum" in asset and asset["file:checksum"] is not None:
        try:
            sha256 = parse_multihash_sha256(asset["file:checksum"])
        except ValueError as exc:
            raise fail(f"asset {ASSET_KEY!r}: {exc}") from exc

    file_name = f"{scene_id}_{ASSET_SUFFIX}"
    if not SAFE_NAME.fullmatch(file_name):
        raise fail(f"unsafe file name {file_name!r}")

    return PublishedScene(
        scene=scene_id,
        file=file_name,
        href=href,
        datetime=stamp,
        epsg=epsg,
        sha256=sha256,
    )


def sentinel_entry(
    datasets: dict,
    post_json: PostJson = urllib_post_json,
    *,
    fetch_file: FetchFile = urllib_fetch_file,
    out_root: Path | str | None = None,
    sha256s: dict[str, str] | None = None,
    progress: Progress | None = None,
) -> dict:
    """Build the `sentinel2_l2a` lock entry from Earth Search STAC (and COG SHA-256).

    Earth Search STAC assets do not always carry `file:checksum`. When `file:checksum` is absent
    and `sha256s` does not supply the scene's digest, the COG is streamed via `fetch_file` into
    `<out_root>/sentinel2_l2a/<edition>/<file>` (or a temporary file if `out_root` is None) to
    compute its SHA-256 deterministically.
    """
    say = progress or (lambda _: None)
    config = check_sentinel_config(datasets)
    published = published_scenes(datasets, post_json)
    edition = config["edition"]
    dest_dir = Path(out_root) / DATASET / edition if out_root is not None else None
    if dest_dir is not None:
        dest_dir.mkdir(parents=True, exist_ok=True)

    scenes_lock: dict[str, dict] = {}
    for item in published:
        digest = item.sha256
        if digest is None and sha256s is not None and item.scene in sha256s:
            digest = sha256s[item.scene]
            if not isinstance(digest, str) or not SHA256_HEX.fullmatch(digest):
                raise SentinelError(
                    f"scene {item.scene}: sha256 must be 64 lower-case hex digits, found {digest!r}"
                )
        if digest is None:
            digest = _hash_remote_cog(item, fetch_file, dest_dir, say)
        scenes_lock[item.scene] = {
            "datetime": item.datetime,
            "file": item.file,
            "href": item.href,
            "sha256": digest,
        }
    return {
        "collection": config["collection"],
        "edition": edition,
        "resolution_m": config["resolution_m"],
        "scenes": scenes_lock,
    }


def _hash_remote_cog(
    item: PublishedScene,
    fetch_file: FetchFile,
    dest_dir: Path | None,
    say: Progress,
) -> str:
    say(f"hashing {item.href}")
    if dest_dir is not None:
        dest = dest_dir / item.file
        if dest.is_file():
            return _sha256(dest)
        part = dest.with_name(dest.name + ".part")
        try:
            fetch_file(item.href, part)
            digest = _sha256(part)
            os.replace(part, dest)
            return digest
        except FETCH_ERRORS as exc:
            part.unlink(missing_ok=True)
            raise SentinelError(f"scene {item.scene}: {item.href}: fetch failed: {exc}") from exc
    with tempfile.TemporaryDirectory() as tmp:
        part = Path(tmp) / f"{item.file}.part"
        try:
            fetch_file(item.href, part)
        except FETCH_ERRORS as exc:
            raise SentinelError(f"scene {item.scene}: {item.href}: fetch failed: {exc}") from exc
        return _sha256(part)


def check_lock_entry(
    entry: object,
    where: str = "the lock",
    *,
    fail: Callable[[str], Exception] = SentinelError,
) -> None:
    """Validate the structure of a `sentinel2_l2a` lock entry."""
    if not isinstance(entry, dict) or set(entry) != LOCK_ENTRY_KEYS:
        raise fail(f"{where}: {DATASET} entry must have exactly the keys {sorted(LOCK_ENTRY_KEYS)}")
    for key in ("collection", "edition"):
        if not isinstance(entry[key], str) or not entry[key]:
            raise fail(f"{where}: {DATASET} {key} must be a non-empty string")
    resolution = entry["resolution_m"]
    if type(resolution) not in (int, float) or not math.isfinite(resolution) or resolution <= 0:
        raise fail(f"{where}: {DATASET} resolution_m must be a positive number")
    scenes = entry["scenes"]
    if not isinstance(scenes, dict) or not scenes:
        raise fail(f"{where}: {DATASET} scenes must be a non-empty object")
    for scene_id, item in scenes.items():
        ctx = f"{where}: {DATASET}, scene {scene_id!r}"
        if not isinstance(scene_id, str) or not SCENE_ID.fullmatch(scene_id):
            raise fail(f"{ctx}: invalid Sentinel-2 L2A scene id")
        if not isinstance(item, dict) or set(item) != SCENE_ENTRY_KEYS:
            raise fail(f"{ctx}: must have exactly the keys {sorted(SCENE_ENTRY_KEYS)}")
        if not isinstance(item["file"], str) or not SAFE_NAME.fullmatch(item["file"]):
            raise fail(f"{ctx}: file must be a plain file name, found {item['file']!r}")
        if not isinstance(item["sha256"], str) or not SHA256_HEX.fullmatch(item["sha256"]):
            raise fail(f"{ctx}: sha256 must be 64 lower-case hex digits, found {item['sha256']!r}")
        for key in ("datetime", "href"):
            if not isinstance(item[key], str) or not item[key]:
                raise fail(f"{ctx}: {key} must be a non-empty string")


def fit_problem(lock: object, datasets: dict) -> str | None:
    """Why `lock`'s `sentinel2_l2a` entry does not fit `datasets`, or None if it fits."""
    config = check_sentinel_config(datasets)
    locked = lock.get("datasets") if isinstance(lock, dict) else None
    entry = locked.get(DATASET) if isinstance(locked, dict) else None

    def problem(message: str) -> str:
        return f"the lock {message}; `{LOCK_COMMAND}` writes the lock's {DATASET} entry"

    if not isinstance(entry, dict):
        return problem(f"has no {DATASET!r} entry")
    for key in ("collection", "edition", "resolution_m"):
        if entry.get(key) != config[key]:
            return problem(
                f"is for {DATASET} {key} {entry.get(key)!r}, the config pins {config[key]!r}"
            )
    pinned = entry.get("scenes")
    if not isinstance(pinned, dict):
        return problem("has no scenes")
    needed = configured_scenes(config)
    missing = [s for s in needed if s not in pinned]
    if missing:
        return problem(f"pins no checksum for the scenes {missing}")
    if set(pinned) != set(needed):
        return problem(f"pins the scenes {sorted(pinned)}, the config asks for {needed}")
    return None


def download_sentinel(
    datasets: dict,
    out_root: Path | str,
    *,
    lock: dict,
    post_json: PostJson = urllib_post_json,
    fetch_file: FetchFile = urllib_fetch_file,
    progress: Progress | None = None,
) -> list[dict]:
    """Fetch and SHA-256-verify locked Sentinel-2A L2A TCI.tif COGs into `<out_root>/sentinel2_l2a/<edition>/`."""
    say = progress or (lambda _: None)
    config = check_sentinel_config(datasets)
    problem = fit_problem(lock, datasets)
    if problem:
        raise SentinelError(problem)
    entry = lock["datasets"][DATASET]
    check_lock_entry(entry)

    published = published_scenes(datasets, post_json)
    pinned = entry["scenes"]
    for item in published:
        locked = pinned[item.scene]
        if item.file != locked["file"] or item.href != locked["href"]:
            raise SentinelError(
                f"scene {item.scene}: Earth Search STAC now gives {item.file} ({item.href}), "
                f"the lock pins {locked['file']} ({locked['href']}); `{LOCK_COMMAND}` updates the lock"
            )
        if item.datetime != locked["datetime"]:
            raise SentinelError(
                f"scene {item.scene}: Earth Search STAC datetime is {item.datetime!r}, "
                f"the lock pins {locked['datetime']!r}; `{LOCK_COMMAND}` updates the lock"
            )
        if item.sha256 is not None and item.sha256 != locked["sha256"]:
            raise SentinelError(
                f"scene {item.scene}: Earth Search STAC checksum is {item.sha256}, "
                f"the lock pins {locked['sha256']}; `{LOCK_COMMAND}` updates the lock"
            )

    out_dir = Path(out_root) / DATASET / config["edition"]
    out_dir.mkdir(parents=True, exist_ok=True)
    provenance_path = out_dir / PROVENANCE
    entries: list[dict] = []
    for item in published:
        locked = pinned[item.scene]
        size = _fetch_into(
            out_dir,
            locked["file"],
            locked["href"],
            locked["sha256"],
            fetch_file,
            provenance_path,
            f"scene {item.scene}",
            say,
        )
        entries.append(
            {
                "datetime": locked["datetime"],
                "file": locked["file"],
                "scene": item.scene,
                "sha256": locked["sha256"],
                "size_bytes": size,
                "url": locked["href"],
            }
        )

    provenance = {
        "attribution": config["attribution"],
        "collection": config["collection"],
        "dataset": DATASET,
        "edition": config["edition"],
        "resolution_m": config["resolution_m"],
        "scenes": entries,
        "schema": PROVENANCE_SCHEMA,
    }
    _write_json(provenance_path, provenance)
    return entries


def _fetch_into(
    out_dir: Path,
    name: str,
    href: str,
    sha256: str,
    fetch_file: FetchFile,
    provenance_path: Path,
    where: str,
    say: Progress,
) -> int:
    dest = out_dir / name
    if dest.exists() and not (dest.is_file() and _sha256(dest) == sha256):
        provenance_path.unlink(missing_ok=True)
        dest.unlink()
    if not dest.exists():
        provenance_path.unlink(missing_ok=True)
        part = dest.with_name(dest.name + ".part")
        problem = ""
        for _ in range(ATTEMPTS):
            try:
                say(f"fetching {href}")
                fetch_file(href, part)
                actual = _sha256(part)
                if actual == sha256:
                    os.replace(part, dest)
                    return dest.stat().st_size
                problem = f"SHA-256 {actual} does not match the locked {sha256}"
            except FETCH_ERRORS as exc:
                problem = f"fetch failed: {exc}"
            finally:
                part.unlink(missing_ok=True)
        raise SentinelError(f"{where}: {href}: {problem} (after {ATTEMPTS} attempts)")
    return dest.stat().st_size


def check_provenance(
    path: Path,
    config: dict,
    entry: dict,
    *,
    fail: Callable[[str], Exception] = SentinelError,
) -> list[dict]:
    """Verify `<raw>/<dataset>/<edition>/provenance.json` against `config` and `entry`."""

    def refuse(message: str) -> Exception:
        return fail(f"{path}: {message}; `{DOWNLOAD_COMMAND}` fetches the Sentinel-2 scenes")

    try:
        data = json.loads(path.read_bytes().decode("utf-8"))
    except FileNotFoundError as exc:
        raise refuse("no Sentinel-2 download has completed here") from exc
    except OSError as exc:
        raise refuse(f"cannot read it: {exc}") from exc
    except (UnicodeDecodeError, ValueError) as exc:
        raise refuse(f"not valid JSON: {exc}") from exc
    if not isinstance(data, dict):
        raise refuse("it is not a JSON object")
    for key in ("attribution", "collection", "dataset", "edition", "resolution_m"):
        wanted = DATASET if key == "dataset" else config[key]
        if data.get(key) != wanted:
            raise refuse(f"it lists {key} {data.get(key)!r}, expected {wanted!r}")
    scenes = data.get("scenes")
    if not isinstance(scenes, list) or not all(isinstance(item, dict) for item in scenes):
        raise refuse("its scenes are not a list of objects")
    listed = [item.get("scene") for item in scenes]
    expected_scenes = sorted(entry["scenes"])
    if listed != expected_scenes:
        raise refuse(f"it lists scenes {listed}, the lock pins {expected_scenes}")
    for item in scenes:
        scene_id = item["scene"]
        pinned = entry["scenes"][scene_id]
        if (
            item.get("file") != pinned["file"]
            or item.get("sha256") != pinned["sha256"]
            or item.get("url") != pinned["href"]
        ):
            raise refuse(
                f"scene {scene_id}: provenance does not match the lock's file, url, or sha256"
            )
    return scenes


def reproject_sentinel_mosaic(
    scene_paths: Sequence[tuple[str, Path, str]],
    box: tuple[int, int, int, int],
    cell_m: int,
    *,
    resolution_m: float = RESOLUTION_M,
    attribution: str = ATTRIBUTION,
    progress: Progress | None = None,
) -> SentinelMosaic:
    """Verify SHA-256 of each COG and reproject onto the LV95 `(box, cell_m)` grid.

    Returns a `SentinelMosaic` whose `valid` mask is True only for pixels with genuine
    non-zero imagery; nodata/zero `(0, 0, 0)` pixels stay `False` for altitude-band fallback.
    """
    say = progress or (lambda _: None)
    e_min, e_max, n_min, n_max = box
    if cell_m <= 0 or e_max <= e_min or n_max <= n_min:
        raise SentinelError(f"invalid target box {box} or cell_m {cell_m}")
    if (e_max - e_min) % cell_m or (n_max - n_min) % cell_m:
        raise SentinelError(f"cell_m {cell_m} must divide box {box}")
    columns = (e_max - e_min) // cell_m
    rows = (n_max - n_min) // cell_m

    target_crs = CRS.from_epsg(TARGET_EPSG)
    target_transform = Affine(float(cell_m), 0.0, float(e_min), 0.0, -float(cell_m), float(n_max))

    mosaic_rgb = np.zeros((rows, columns, BANDS), dtype=np.uint8)
    mosaic_valid = np.zeros((rows, columns), dtype=bool)

    for scene_id, path, expected_sha256 in scene_paths:
        say(f"reading {path}")
        try:
            actual = _sha256(path)
        except OSError as exc:
            raise SentinelError(
                f"scene {scene_id}: {path}: cannot read it: {exc}; `{DOWNLOAD_COMMAND}` fetches it"
            ) from exc
        if actual != expected_sha256:
            raise SentinelError(
                f"scene {scene_id}: {path}: it has SHA-256 {actual}, lock pins {expected_sha256}; "
                f"`{DOWNLOAD_COMMAND}` fetches it again"
            )

        try:
            with rasterio.open(path) as ds:
                if ds.crs is None:
                    raise SentinelError(f"scene {scene_id}: {path}: missing CRS")
                if ds.count != BANDS or any(dtype != "uint8" for dtype in ds.dtypes):
                    raise SentinelError(
                        f"scene {scene_id}: {path}: expected {BANDS} uint8 bands, "
                        f"found {ds.count} bands {list(ds.dtypes)}"
                    )
                px_w, px_h = abs(ds.transform.a), abs(ds.transform.e)
                if not (
                    math.isclose(px_w, float(resolution_m), rel_tol=1e-6)
                    and math.isclose(px_h, float(resolution_m), rel_tol=1e-6)
                ):
                    raise SentinelError(
                        f"scene {scene_id}: {path}: expected {resolution_m} m pixels, "
                        f"found {px_w} × {px_h} m"
                    )
                window = _intersecting_window(ds, target_crs, box)
                if window is None:
                    continue
                src = ds.read([1, 2, 3], window=window)
                src_transform = ds.window_transform(window)
                src_crs = ds.crs
        except RasterioError as exc:
            raise SentinelError(f"scene {scene_id}: {path}: cannot read GeoTIFF: {exc}") from exc

        scene_rgb, scene_valid = _reproject_scene(
            src, src_transform, src_crs, target_transform, target_crs, rows, columns
        )
        take = scene_valid & ~mosaic_valid
        if np.any(take):
            mosaic_rgb[take] = scene_rgb[take]
            mosaic_valid[take] = True

    return SentinelMosaic(pixels=mosaic_rgb, valid=mosaic_valid, attribution=attribution)


def _intersecting_window(
    ds: rasterio.DatasetReader,
    target_crs: CRS,
    box: tuple[int, int, int, int],
) -> Window | None:
    """Source pixel window covering `box`, padded for bilinear resampling, or None if disjoint."""
    e_min, e_max, n_min, n_max = box
    left, bottom, right, top = transform_bounds(
        target_crs, ds.crs, e_min, n_min, e_max, n_max, densify_pts=21
    )
    b = ds.bounds
    ileft = max(left, b.left)
    ibottom = max(bottom, b.bottom)
    iright = min(right, b.right)
    itop = min(top, b.top)
    if ileft >= iright or ibottom >= itop:
        return None
    raw = from_bounds(ileft, ibottom, iright, itop, transform=ds.transform)
    col_off = max(0, math.floor(raw.col_off) - 2)
    row_off = max(0, math.floor(raw.row_off) - 2)
    col_end = min(ds.width, math.ceil(raw.col_off + raw.width) + 2)
    row_end = min(ds.height, math.ceil(raw.row_off + raw.height) + 2)
    if col_end <= col_off or row_end <= row_off:
        return None
    return Window(col_off, row_off, col_end - col_off, row_end - row_off)


def _reproject_scene(
    src: np.ndarray,
    src_transform: Affine,
    src_crs: CRS,
    target_transform: Affine,
    target_crs: CRS,
    rows: int,
    columns: int,
) -> tuple[np.ndarray, np.ndarray]:
    """Alpha-normalized bilinear reprojection keeping genuine `(0, 0, 0)` nodata invalid."""
    src_valid = np.any(src != 0, axis=0)
    if not np.any(src_valid):
        return np.zeros((rows, columns, BANDS), dtype=np.uint8), np.zeros((rows, columns), bool)

    dst_rgb = np.zeros((BANDS, rows, columns), dtype=np.float32)
    dst_alpha = np.zeros((rows, columns), dtype=np.float32)
    reproject(
        source=src.astype(np.float32),
        destination=dst_rgb,
        src_transform=src_transform,
        src_crs=src_crs,
        dst_transform=target_transform,
        dst_crs=target_crs,
        resampling=Resampling.bilinear,
        init_dest_nodata=False,
        num_threads=1,
    )
    reproject(
        source=src_valid.astype(np.float32),
        destination=dst_alpha,
        src_transform=src_transform,
        src_crs=src_crs,
        dst_transform=target_transform,
        dst_crs=target_crs,
        resampling=Resampling.bilinear,
        init_dest_nodata=False,
        num_threads=1,
    )

    mask = dst_alpha > 1e-4
    scene_rgb = np.zeros((rows, columns, BANDS), dtype=np.uint8)
    if np.any(mask):
        norm = np.floor(dst_rgb[:, mask] / dst_alpha[mask] + 0.5)
        scene_rgb[mask] = np.clip(norm, 0, 255).astype(np.uint8).T
    scene_valid = mask & np.any(scene_rgb != 0, axis=2)
    return scene_rgb, scene_valid


def load_sentinel_mosaic(
    datasets: dict,
    lock: dict,
    raw_root: Path | str,
    box: tuple[int, int, int, int],
    cell_m: int,
    *,
    progress: Progress | None = None,
) -> SentinelMosaic:
    """Validate config, lock, and provenance, then verify and reproject Sentinel-2 scenes."""
    config = check_sentinel_config(datasets)
    problem = fit_problem(lock, datasets)
    if problem:
        raise SentinelError(problem)
    entry = lock["datasets"][DATASET]
    check_lock_entry(entry)
    folder = Path(raw_root) / DATASET / config["edition"]
    check_provenance(folder / PROVENANCE, config, entry)
    scene_paths = [
        (scene_id, folder / entry["scenes"][scene_id]["file"], entry["scenes"][scene_id]["sha256"])
        for scene_id in sorted(entry["scenes"])
    ]
    return reproject_sentinel_mosaic(
        scene_paths,
        box,
        cell_m,
        resolution_m=config["resolution_m"],
        attribution=config["attribution"],
        progress=progress,
    )


def _sha256(path: Path) -> str:
    with open(path, "rb") as file:
        return hashlib.file_digest(file, "sha256").hexdigest()


def _write_json(path: Path, data: dict) -> None:
    text = json.dumps(data, indent=2, sort_keys=True, ensure_ascii=False) + "\n"
    part = path.with_name(path.name + ".part")
    part.write_bytes(text.encode("utf-8"))
    os.replace(part, path)
