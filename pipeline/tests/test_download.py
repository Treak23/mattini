"""Pinning tests for brief M0-04: swissALTI3D download for the village area.

Pinned decisions (SPEC §5, §7 and §9): the six village tiles; the edition and resolution
come from config/datasets.json, never "the latest"; STAC items are addressed by id; every
file is checked against swisstopo's published SHA-256 (multihash `1220…`); a verified
file is not fetched again; provenance is deterministic; a bad checksum is a visible error
that leaves no file looking valid. No network: the STAC API and the file host are faked.
"""

import hashlib
import http.server
import json
import shutil
import threading
import urllib.error
from pathlib import Path

import pytest

import mattini.__main__ as cli
from mattini import download, lock
from mattini.datasets import load_datasets
from mattini.download import (
    DownloadError,
    area_tiles,
    download_boundaries,
    download_buildings,
    download_photo,
    download_surface,
    download_terrain,
    parse_multihash_sha256,
)
from mattini.lock import (
    build_lock,
    buildings_entry,
    photo_entry,
    surface_entry,
    terrain_entry,
    with_entry,
)
from mattini.world import REPO, load_world

VILLAGE_TILES = ["2623-1095", "2623-1096", "2623-1097", "2624-1095", "2624-1096", "2624-1097"]
STAC_ITEMS = "https://data.geo.admin.ch/api/stac/v1/collections/ch.swisstopo.swissalti3d/items/"


class FakeSwisstopo:
    """Serves STAC items and file bytes from memory and counts file fetches."""

    def __init__(self, edition, tiles, corrupt=()):
        self.items, self.files, self.file_fetches = {}, {}, []
        for tile in tiles:
            item_id = f"swissalti3d_{edition}_{tile}"
            fine = f"{item_id}_0.5_2056_5728.tif"
            coarse = f"{item_id}_2_2056_5728.tif"
            body = f"synthetic terrain bytes for {tile}".encode()
            self.files[f"https://files.example/{fine}"] = b"corrupted" if tile in corrupt else body
            self.files[f"https://files.example/{coarse}"] = b"the 2 m file must not be fetched"
            self.items[STAC_ITEMS + item_id] = {
                "id": item_id,
                "assets": {
                    fine: {
                        "href": f"https://files.example/{fine}",
                        "file:checksum": "1220" + hashlib.sha256(body).hexdigest().upper(),
                        "gsd": 0.5,
                    },
                    coarse: {
                        "href": f"https://files.example/{coarse}",
                        "file:checksum": "1220" + "00" * 32,
                        "gsd": 2.0,
                    },
                },
            }

    def fetch_json(self, url):
        return self.items[url]

    def fetch_file(self, url, dest):
        self.file_fetches.append(url)
        Path(dest).write_bytes(self.files[url])


def _download(fake, out_root):
    # M1-01: the download needs the tile lock; this one pins what the fake publishes.
    return download_terrain(
        load_world(),
        load_datasets(),
        out_root,
        fetch_json=fake.fetch_json,
        fetch_file=fake.fetch_file,
        lock=build_lock(load_world(), load_datasets(), fake.fetch_json, area="village"),
        area="village",
    )


def test_village_tiles_are_the_six_measured_tiles():
    assert area_tiles(load_world(), "village") == VILLAGE_TILES


def test_edition_resolution_and_attribution_are_pinned_in_config():
    alti = load_datasets()["swissalti3d"]
    assert alti["collection"] == "ch.swisstopo.swissalti3d"
    assert alti["edition"] == "2024"
    assert alti["resolution_m"] == 0.5
    assert alti["attribution"] == "© swisstopo"


def test_multihash_sha256_is_parsed_and_other_codes_refused():
    digest = "ab" * 32
    assert parse_multihash_sha256("1220" + digest.upper()) == digest
    with pytest.raises(ValueError):
        parse_multihash_sha256("1340" + "ab" * 64)  # a SHA-512 multihash is not accepted
    with pytest.raises(ValueError):
        parse_multihash_sha256("1220" + "ab" * 31)  # too short


def test_download_verifies_files_and_writes_deterministic_provenance(tmp_path):
    fake = FakeSwisstopo("2024", VILLAGE_TILES)
    first = _download(fake, tmp_path)
    out_dir = tmp_path / "swissalti3d" / "2024"
    assert [entry["tile"] for entry in first] == VILLAGE_TILES
    for entry in first:
        path = out_dir / entry["file"]
        assert entry["file"].endswith("_0.5_2056_5728.tif")
        assert entry["sha256"] == hashlib.sha256(path.read_bytes()).hexdigest()
    assert len(fake.file_fetches) == 6
    provenance = (out_dir / "provenance.json").read_bytes()
    assert str(tmp_path).encode() not in provenance  # no absolute paths

    second = _download(fake, tmp_path)
    assert len(fake.file_fetches) == 6  # verified files are not fetched again
    assert second == first
    assert (out_dir / "provenance.json").read_bytes() == provenance


def test_bad_checksum_is_a_visible_error(tmp_path):
    fake = FakeSwisstopo("2024", VILLAGE_TILES, corrupt={"2624-1096"})
    with pytest.raises(DownloadError, match="2624-1096"):
        _download(fake, tmp_path)
    bad = tmp_path / "swissalti3d" / "2024" / "swissalti3d_2024_2624-1096_0.5_2056_5728.tif"
    assert not bad.exists()


class _BoundaryHandler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.server.requests.append(self.path)
        route = self.server.routes.get(self.path)
        if route is None:
            self.send_error(404)
            return
        body = route
        self.send_response(200)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


def test_lock_and_download_boundaries_cli_end_to_end(monkeypatch, tmp_path, capsys):
    for name in ("http_proxy", "HTTP_PROXY"):
        monkeypatch.delenv(name, raising=False)
    monkeypatch.setenv("no_proxy", "127.0.0.1")

    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), _BoundaryHandler)
    base = f"http://127.0.0.1:{server.server_address[1]}"
    body = b"synthetic swissboundaries3d FileGDB zip bytes" * 100
    gdb_name = "swissboundaries3d_2026-01_2056_5728.gdb.zip"
    item = {
        "id": "swissboundaries3d_2026-01",
        "assets": {
            "swissboundaries3d_2026-01_2056_5728.gpkg.zip": {
                "href": f"{base}/files/decoy.gpkg.zip",
                "file:checksum": "1220" + "11" * 32,
            },
            gdb_name: {
                "href": f"{base}/files/{gdb_name}",
                "file:checksum": "1220" + hashlib.sha256(body).hexdigest().upper(),
            },
        },
    }
    server.requests = []
    server.routes = {
        "/stac/ch.swisstopo.swissboundaries3d/items/swissboundaries3d_2026-01": json.dumps(
            item
        ).encode(),
        f"/files/{gdb_name}": body,
    }
    monkeypatch.setattr(download, "STAC_ITEM", base + "/stac/{collection}/items/{item_id}")
    lock_path = tmp_path / "config" / "datasets.lock.json"
    lock_path.parent.mkdir()
    shutil.copyfile(REPO / "config" / "datasets.lock.json", lock_path)
    monkeypatch.setattr(lock, "LOCK_PATH", lock_path)
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        assert cli.main(["lock", "boundaries"]) == 0
        capsys.readouterr()
        assert [p for p in server.requests if p.startswith("/files/")] == []

        out_root = tmp_path / "raw"
        assert cli.main(["download", "boundaries", "--out", str(out_root)]) == 0
        captured = capsys.readouterr()
        prov_path = out_root / "swissboundaries3d" / "2026-01" / "provenance.json"
        assert captured.out == f"{prov_path}\n"
        assert "1 file verified, 1 fetches" in captured.err
        assert (prov_path.parent / gdb_name).read_bytes() == body
        first_prov = prov_path.read_bytes()
        assert first_prov == (
            json.dumps(json.loads(first_prov), indent=2, sort_keys=True, ensure_ascii=False) + "\n"
        ).encode("utf-8")

        server.requests.clear()
        assert cli.main(["download", "boundaries", "--out", str(out_root)]) == 0
        capsys.readouterr()
        assert [p for p in server.requests if p.startswith("/files/")] == []
        assert prov_path.read_bytes() == first_prov

        # Republished file is refused before fetching.
        new_body = b"republished boundaries gdb zip"
        item["assets"][gdb_name]["file:checksum"] = (
            "1220" + hashlib.sha256(new_body).hexdigest().upper()
        )
        server.routes["/stac/ch.swisstopo.swissboundaries3d/items/swissboundaries3d_2026-01"] = (
            json.dumps(item).encode()
        )
        server.requests.clear()
        with pytest.raises(DownloadError, match="python -m mattini lock boundaries"):
            download_boundaries(
                load_datasets(),
                out_root,
                download.urllib_fetch_json,
                download.urllib_fetch_file,
                lock=lock.load_lock(lock_path),
            )
        assert [p for p in server.requests if p.startswith("/files/")] == []
    finally:
        server.shutdown()
        server.server_close()


def test_concurrent_eight_worker_download_preserves_order_and_verifies(tmp_path):
    world, datasets = load_world(), load_datasets()
    tiles = [f"262{i}-1095" for i in range(10)]
    fake = FakeSwisstopo("2024", tiles)
    pinned = with_entry(
        None,
        "swissalti3d",
        terrain_entry(world, datasets, fake.fetch_json, area="village", tiles=tiles, workers=8),
    )

    gate = threading.Barrier(8, timeout=10)
    guard = threading.Lock()
    started: list[str] = []

    def concurrent_fetch(url: str, dest: Path) -> None:
        with guard:
            started.append(url)
            batch_one = len(started) <= 8
        if batch_one:
            gate.wait()  # proves 8 file downloads are genuinely in-flight at once
        fake.fetch_file(url, dest)

    entries = download_terrain(
        world,
        datasets,
        tmp_path,
        fake.fetch_json,
        concurrent_fetch,
        lock=pinned,
        area="village",
        tiles=tiles,
        workers=8,
    )
    assert [e["tile"] for e in entries] == tiles
    raw_prov = (tmp_path / "swissalti3d" / "2024" / "provenance.json").read_bytes()
    assert raw_prov == (
        json.dumps(json.loads(raw_prov), indent=2, sort_keys=True, ensure_ascii=False) + "\n"
    ).encode("utf-8")


def test_download_with_absent_across_terrain_photo_surface_and_buildings(tmp_path):
    world, datasets = load_world(), load_datasets()
    tiles = ["2620-1085", "2623-1095", "2623-1096", "2624-1085"]
    present_tiles = ["2623-1095", "2623-1096"]
    absent_tiles = ["2620-1085", "2624-1085"]

    files: dict[str, bytes] = {}
    items: dict[str, dict] = {}

    def publish(collection: str, item_id: str, name: str, body: bytes) -> None:
        url = f"https://files.example/{name}"
        files[url] = body
        items[f"https://data.geo.admin.ch/api/stac/v1/collections/{collection}/items/{item_id}"] = {
            "id": item_id,
            "assets": {
                name: {
                    "href": url,
                    "file:checksum": "1220" + hashlib.sha256(body).hexdigest().upper(),
                }
            },
        }

    for tile in present_tiles:
        publish(
            "ch.swisstopo.swissalti3d",
            f"swissalti3d_2024_{tile}",
            f"swissalti3d_2024_{tile}_0.5_2056_5728.tif",
            f"alti-{tile}".encode(),
        )
        publish(
            "ch.swisstopo.swissimage-dop10",
            f"swissimage-dop10_2023_{tile}",
            f"swissimage-dop10_2023_{tile}_0.1_2056.tif",
            f"photo-{tile}".encode(),
        )
        yr = "2022" if tile == "2623-1095" else "2021"
        publish(
            "ch.swisstopo.swisssurface3d-raster",
            f"swisssurface3d-raster_{yr}_{tile}",
            f"swisssurface3d-raster_{yr}_{tile}_0.5_2056_5728.tif",
            f"surf-{tile}".encode(),
        )

    sheets = ["1328-33", "1348-11", "1368-11", "1368-12"]
    present_sheets = ["1328-33", "1348-11"]
    absent_sheets = ["1368-11", "1368-12"]
    for sheet in present_sheets:
        publish(
            "ch.swisstopo.swissbuildings3d_3_0",
            f"swissbuildings3d_3_0_2020_{sheet}",
            f"swissbuildings3d_3_0_2020_{sheet}_2056_5728.gdb.zip",
            f"bldg-{sheet}".encode(),
        )

    fetched: list[str] = []

    def fetch_json(url: str):
        if url not in items:
            raise urllib.error.HTTPError(url, 404, "Not Found", {}, None)
        return items[url]

    def fetch_file(url: str, dest: Path) -> None:
        fetched.append(url)
        dest.write_bytes(files[url])

    pinned = {
        "schema": 1,
        "datasets": {
            "swissalti3d": terrain_entry(
                world, datasets, fetch_json, area="village", tiles=tiles, allow_absent=True
            ),
            "swissimage": photo_entry(
                world, datasets, fetch_json, area="village", tiles=tiles, allow_absent=True
            ),
            "swisssurface3d": surface_entry(
                world, datasets, fetch_json, area="village", tiles=tiles, allow_absent=True
            ),
            "swissbuildings3d": buildings_entry(
                world, datasets, fetch_json, area="village", sheets=sheets, allow_absent=True
            ),
        },
    }

    assert [
        e["tile"]
        for e in download_terrain(
            world,
            datasets,
            tmp_path,
            fetch_json,
            fetch_file,
            lock=pinned,
            area="village",
            tiles=tiles,
            allow_absent=True,
        )
    ] == present_tiles
    assert (
        json.loads((tmp_path / "swissalti3d" / "2024" / "provenance.json").read_bytes())["absent"]
        == absent_tiles
    )

    assert [
        e["tile"]
        for e in download_photo(
            world,
            datasets,
            tmp_path,
            fetch_json,
            fetch_file,
            lock=pinned,
            area="village",
            tiles=tiles,
            allow_absent=True,
        )
    ] == present_tiles
    assert (
        json.loads((tmp_path / "swissimage" / "2023" / "provenance.json").read_bytes())["absent"]
        == absent_tiles
    )

    assert [
        e["tile"]
        for e in download_surface(
            world,
            datasets,
            tmp_path,
            fetch_json,
            fetch_file,
            lock=pinned,
            area="village",
            tiles=tiles,
            allow_absent=True,
        )
    ] == present_tiles
    assert (
        json.loads((tmp_path / "swisssurface3d" / "2021-2022" / "provenance.json").read_bytes())[
            "absent"
        ]
        == absent_tiles
    )

    assert [
        e["sheet"]
        for e in download_buildings(
            world,
            datasets,
            tmp_path,
            fetch_json,
            fetch_file,
            lock=pinned,
            area="village",
            sheets=sheets,
            allow_absent=True,
        )
    ] == present_sheets
    assert (
        json.loads((tmp_path / "swissbuildings3d" / "2020" / "provenance.json").read_bytes())[
            "absent"
        ]
        == absent_sheets
    )

    # A newly published item in an absent sheet/tile is refused before fetching anything.
    fetched.clear()
    publish(
        "ch.swisstopo.swissbuildings3d_3_0",
        "swissbuildings3d_3_0_2020_1368-11",
        "swissbuildings3d_3_0_2020_1368-11_2056_5728.gdb.zip",
        b"new-sheet",
    )
    with pytest.raises(DownloadError, match="1368-11"):
        download_buildings(
            world,
            datasets,
            tmp_path / "other",
            fetch_json,
            fetch_file,
            lock=pinned,
            area="village",
            sheets=sheets,
            allow_absent=True,
        )
    assert fetched == []

    # A vanished pinned tile is refused before fetching anything.
    del items[
        "https://data.geo.admin.ch/api/stac/v1/collections/ch.swisstopo.swissalti3d/items/swissalti3d_2024_2623-1095"
    ]
    with pytest.raises(DownloadError, match="2623-1095"):
        download_terrain(
            world,
            datasets,
            tmp_path / "other",
            fetch_json,
            fetch_file,
            lock=pinned,
            area="village",
            tiles=tiles,
            allow_absent=True,
        )
    assert fetched == []
