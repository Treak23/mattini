"""Tests for `mattini.lock`: `swissboundaries3d` and `absent` across datasets."""

from __future__ import annotations

import copy
import hashlib
import json
import urllib.error

import pytest
from fake_swisstopo import FakeSwisstopo
from test_buildings_download import FakeBuildingsStac

from mattini import download, lock
from mattini.datasets import load_datasets
from mattini.world import REPO, load_world

COMMITTED_LOCK = REPO / "config" / "datasets.lock.json"
STAC_PREFIX = "https://data.geo.admin.ch/api/stac/v1/collections/"


def _sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _boundaries_stac(body: bytes = b"synthetic boundaries gdb zip", edition: str = "2026-01"):
    item_id = f"swissboundaries3d_{edition}"
    gdb_name = f"{item_id}_2056_5728.gdb.zip"
    url = f"{STAC_PREFIX}ch.swisstopo.swissboundaries3d/items/{item_id}"
    item = {
        "id": item_id,
        "assets": {
            f"{item_id}_2056_5728.gpkg.zip": {
                "href": "https://files.example/decoy.gpkg.zip",
                "file:checksum": "1220" + "11" * 32,
            },
            gdb_name: {
                "href": f"https://files.example/{gdb_name}",
                "file:checksum": "1220" + _sha256(body).upper(),
            },
        },
    }

    def fetch_json(asked: str):
        if asked != url:
            raise urllib.error.HTTPError(asked, 404, "Not Found", {}, None)
        return item

    return fetch_json, gdb_name, _sha256(body)


def test_boundaries_entry_validate_and_fit(tmp_path):
    datasets = load_datasets()
    fetch_json, gdb_name, digest = _boundaries_stac()
    entry = lock.boundaries_entry(datasets, fetch_json)
    assert entry == {
        "collection": "ch.swisstopo.swissboundaries3d",
        "edition": "2026-01",
        "file": gdb_name,
        "sha256": digest,
    }
    updated = lock.with_entry(lock.load_lock(COMMITTED_LOCK), download.BOUNDARIES, entry)
    written = lock.write_lock(updated, tmp_path / "datasets.lock.json")
    assert lock.load_lock(written)["datasets"][download.BOUNDARIES] == entry
    assert lock.fit_problem(updated, datasets, None, None, download.BOUNDARIES) is None

    wrong_ed = copy.deepcopy(updated)
    wrong_ed["datasets"][download.BOUNDARIES]["edition"] = "2025-01"
    problem = lock.fit_problem(wrong_ed, datasets, None, None, download.BOUNDARIES)
    assert problem is not None and "python -m mattini lock boundaries" in problem


def test_absent_entries_for_terrain_and_photo():
    world, datasets = load_world(), load_datasets()
    tiles = ["2620-1085", "2623-1095", "2623-1096", "2624-1085"]
    absent_expected = ["2620-1085", "2624-1085"]

    def make_fetcher(collection: str, prefix: str, suffix: str):
        def fetch_json(url: str):
            tile = url.rsplit("_", 1)[1]
            if tile in absent_expected:
                raise urllib.error.HTTPError(url, 404, "Not Found", {}, None)
            item_id = f"{prefix}_{tile}"
            name = f"{item_id}{suffix}"
            return {
                "id": item_id,
                "assets": {
                    name: {
                        "href": f"https://files.example/{name}",
                        "file:checksum": "1220" + _sha256(name.encode()).upper(),
                    }
                },
            }

        return fetch_json

    alti = lock.terrain_entry(
        world,
        datasets,
        make_fetcher("ch.swisstopo.swissalti3d", "swissalti3d_2024", "_0.5_2056_5728.tif"),
        area="village",
        tiles=tiles,
        allow_absent=True,
    )
    assert alti["absent"] == absent_expected
    assert list(alti["tiles"]) == ["2623-1095", "2623-1096"]

    photo = lock.photo_entry(
        world,
        datasets,
        make_fetcher("ch.swisstopo.swissimage-dop10", "swissimage-dop10_2023", "_0.1_2056.tif"),
        area="village",
        tiles=tiles,
        allow_absent=True,
    )
    assert photo["absent"] == absent_expected
    assert list(photo["tiles"]) == ["2623-1095", "2623-1096"]

    for dataset_name, entry in (("swissalti3d", alti), ("swissimage", photo)):
        pinned = lock.with_entry(lock.load_lock(COMMITTED_LOCK), dataset_name, entry)
        lock.validate_lock(pinned, "test.lock.json")
        assert lock.fit_problem(pinned, datasets, world, "village", dataset_name, ids=tiles) is None


def test_absent_entries_for_surface_and_non_404_error_still_fails():
    world, datasets = load_world(), load_datasets()
    tiles = ["2620-1085", "2623-1095", "2623-1096"]

    def fetch_surface(url: str):
        item_id = url.rsplit("/", 1)[1]
        _, year, tile = item_id.split("_")
        if tile == "2620-1085":
            raise urllib.error.HTTPError(url, 404, "Not Found", {}, None)
        wanted = "2022" if tile == "2623-1095" else "2021"
        if year != wanted:
            raise urllib.error.HTTPError(url, 404, "Not Found", {}, None)
        name = f"{item_id}_0.5_2056_5728.tif"
        return {
            "id": item_id,
            "assets": {
                name: {
                    "href": f"https://files.example/{name}",
                    "file:checksum": "1220" + _sha256(name.encode()).upper(),
                }
            },
        }

    surf = lock.surface_entry(
        world, datasets, fetch_surface, area="village", tiles=tiles, allow_absent=True
    )
    assert surf["absent"] == ["2620-1085"]
    assert surf["tiles"]["2623-1095"]["edition"] == "2022"
    assert surf["tiles"]["2623-1096"]["edition"] == "2021"
    pinned = lock.with_entry(lock.load_lock(COMMITTED_LOCK), "swisssurface3d", surf)
    lock.validate_lock(pinned, "test.lock.json")
    assert lock.fit_problem(pinned, datasets, world, "village", "swisssurface3d", ids=tiles) is None

    # A 500 error is never treated as absent.
    def server_error(url: str):
        if "2620-1085" in url:
            raise urllib.error.HTTPError(url, 500, "Internal Server Error", {}, None)
        return fetch_surface(url)

    with pytest.raises(download.DownloadError, match="2620-1085"):
        lock.surface_entry(
            world, datasets, server_error, area="village", tiles=tiles, allow_absent=True
        )


def test_absent_entries_for_buildings_handles_404_sheets_and_keeps_village_unchanged():
    world, datasets = load_world(), load_datasets()
    all_sheets = [f"1348-{q}{s}" for q in (1, 2, 3, 4) for s in (1, 2, 3, 4)]
    # Make 6 sheets present and 10 sheets HTTP 404.
    present_sheets = all_sheets[:6]
    absent_sheets = sorted(all_sheets[6:])
    fake = FakeBuildingsStac(sheets=present_sheets)

    def fetch_404(url: str):
        try:
            return fake.fetch_json(url)
        except OSError as exc:
            raise urllib.error.HTTPError(url, 404, "Not Found", {}, None) from exc

    entry = lock.buildings_entry(
        world, datasets, fetch_404, area="village", sheets=all_sheets, allow_absent=True
    )
    assert entry["absent"] == absent_sheets
    assert sorted(entry["sheets"]) == sorted(present_sheets)
    pinned = lock.with_entry(lock.load_lock(COMMITTED_LOCK), "swissbuildings3d", entry)
    lock.validate_lock(pinned, "test.lock.json")
    assert (
        lock.fit_problem(pinned, datasets, world, "village", "swissbuildings3d", ids=all_sheets)
        is None
    )

    # Validation refuses overlap, unsorted absent, or invalid sheet id.
    bad = copy.deepcopy(pinned)
    bad["datasets"]["swissbuildings3d"]["absent"].append(present_sheets[0])
    bad["datasets"]["swissbuildings3d"]["absent"].sort()
    with pytest.raises(lock.LockError, match=present_sheets[0]):
        lock.validate_lock(bad, "bad.lock.json")

    # Village default call keeps absent omitted for 100% backwards compatibility.
    village_fake = FakeBuildingsStac()
    village_entry = lock.buildings_entry(world, datasets, village_fake.fetch_json, area="village")
    assert "absent" not in village_entry

    terrain_fake = FakeSwisstopo()
    village_terrain = lock.terrain_entry(world, datasets, terrain_fake.fetch_json, area="village")
    assert "absent" not in village_terrain
    assert json.loads(COMMITTED_LOCK.read_text(encoding="utf-8"))["datasets"]["swissalti3d"] != {}
