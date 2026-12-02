"""Tests for `mattini.sentinel`: STAC pinning, locking, downloading, SHA-256, and reprojection."""

from __future__ import annotations

import hashlib
import json
import urllib.error
from pathlib import Path

import numpy as np
import pytest
import rasterio
from rasterio.crs import CRS
from rasterio.transform import Affine

from mattini import sentinel
from mattini.datasets import DatasetsConfigError, load_datasets
from mattini.sentinel import (
    ATTRIBUTION,
    COLLECTION,
    DATASET,
    EDITION,
    SCENES,
    STAC_SEARCH_URL,
    SentinelError,
    SentinelMosaic,
    check_lock_entry,
    check_provenance,
    check_sentinel_config,
    default_dataset_config,
    download_sentinel,
    fit_problem,
    load_sentinel_mosaic,
    published_scenes,
    reproject_sentinel_mosaic,
    sentinel_entry,
)


def _sha(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _datasets() -> dict:
    return {DATASET: default_dataset_config()}


def _cog_bytes(
    pixels: np.ndarray,
    west: float,
    north: float,
    res: float = 10.0,
    epsg: int | None = 32632,
) -> bytes:
    """Encode `(H, W, bands)` uint8 pixels as a GeoTIFF in memory."""
    h, w, count = pixels.shape
    kwargs: dict = {
        "driver": "GTiff",
        "width": w,
        "height": h,
        "count": count,
        "dtype": pixels.dtype.name,
        "transform": Affine(res, 0.0, west, 0.0, -res, north),
    }
    if epsg is not None:
        kwargs["crs"] = CRS.from_epsg(epsg)
    with rasterio.MemoryFile() as mem:
        with mem.open(**kwargs) as ds:
            ds.write(pixels.transpose(2, 0, 1))
        return mem.read()


def _stac_feature(
    scene_id: str,
    *,
    dt: str = "2023-09-06T10:38:20.000000Z",
    href: str | None = None,
    checksum: str | None = None,
    epsg: int = 32632,
    gsd: int = 10,
) -> dict:
    asset: dict = {
        "href": href or f"https://example.invalid/cogs/{scene_id}/TCI.tif",
        "type": "image/tiff; application=geotiff; profile=cloud-optimized",
        "gsd": gsd,
        "raster:bands": [
            {"nodata": 0, "data_type": "uint8", "spatial_resolution": gsd} for _ in range(3)
        ],
    }
    if checksum is not None:
        asset["file:checksum"] = checksum
    return {
        "id": scene_id,
        "type": "Feature",
        "collection": COLLECTION,
        "properties": {"datetime": dt, "proj:epsg": epsg},
        "assets": {"visual": asset},
    }


def _fake_post(features: list[dict]):
    seen: list[tuple[str, dict]] = []

    def post(url: str, payload: dict) -> dict:
        seen.append((url, payload))
        return {"type": "FeatureCollection", "features": features}

    return post, seen


def test_default_dataset_config_passes_datasets_loader(tmp_path):
    cfg = default_dataset_config()
    assert cfg == {
        "collection": "sentinel-2-l2a",
        "edition": "2023-09",
        "resolution_m": 10,
        "attribution": "Contains modified Copernicus Sentinel data [2023]",
    }
    doc = {"schema": 1, "terms": "Copernicus", "datasets": {DATASET: cfg}}
    path = tmp_path / "datasets.json"
    path.write_text(json.dumps(doc), encoding="utf-8")
    loaded = load_datasets(path)
    assert loaded[DATASET] == cfg


@pytest.mark.parametrize(
    "bad",
    [
        {},
        {DATASET: "not-a-dict"},
        {DATASET: {**default_dataset_config(), "collection": ""}},
        {DATASET: {**default_dataset_config(), "attribution": ""}},
        {DATASET: {**default_dataset_config(), "edition": "latest"}},
        {DATASET: {**default_dataset_config(), "edition": "2023-13"}},
        {DATASET: {**default_dataset_config(), "resolution_m": 0}},
        {DATASET: {**default_dataset_config(), "resolution_m": True}},
        {DATASET: {**default_dataset_config(), "scenes": []}},
        {DATASET: {**default_dataset_config(), "scenes": [SCENES[0], SCENES[0]]}},
        {DATASET: {**default_dataset_config(), "scenes": ["bad_scene_id"]}},
        {DATASET: {**default_dataset_config(), "stac_search_url": ""}},
    ],
)
def test_check_sentinel_config_refuses_malformed_entries(bad):
    with pytest.raises(SentinelError):
        check_sentinel_config(bad)


def test_datasets_loader_refuses_bad_edition_if_edited(tmp_path):
    doc = {
        "schema": 1,
        "terms": "Copernicus",
        "datasets": {DATASET: {**default_dataset_config(), "edition": "2023-09-06"}},
    }
    path = tmp_path / "datasets.json"
    path.write_text(json.dumps(doc), encoding="utf-8")
    with pytest.raises(DatasetsConfigError):
        load_datasets(path)


def test_published_scenes_queries_earth_search_and_pins_same_day():
    features = [_stac_feature(s) for s in SCENES]
    post, seen = _fake_post(features)
    items = published_scenes(_datasets(), post)
    assert seen == [
        (
            STAC_SEARCH_URL,
            {"collections": [COLLECTION], "ids": sorted(SCENES), "limit": 4},
        )
    ]
    assert [i.scene for i in items] == sorted(SCENES)
    assert all(i.datetime.startswith("2023-09-06T") for i in items)
    assert all(i.sha256 is None for i in items)
    assert all(i.file == f"{i.scene}_TCI.tif" for i in items)


@pytest.mark.parametrize(
    "mutator",
    [
        lambda fs: fs[:-1],  # missing scene
        lambda fs: [*fs, _stac_feature(SCENES[0])],  # duplicate scene
        lambda fs: [*fs, _stac_feature("S2A_32TLT_20230906_1_L2A")],  # unexpected scene
        lambda fs: [{**fs[0], "collection": "other"}, *fs[1:]],
        lambda fs: [{**fs[0], "properties": {"datetime": "2023-09-07T10:38:00Z"}}, *fs[1:]],
        lambda fs: [
            {**fs[0], "assets": {"visual": {"href": "https://example.invalid/x.jp2"}}},
            *fs[1:],
        ],
        lambda fs: [{**fs[0], "assets": {}}, *fs[1:]],
        lambda fs: [
            {**fs[0], "assets": {"visual": {**fs[0]["assets"]["visual"], "gsd": 20}}},
            *fs[1:],
        ],
        lambda fs: [
            {
                **fs[0],
                "assets": {"visual": {**fs[0]["assets"]["visual"], "file:checksum": "bad"}},
            },
            *fs[1:],
        ],
    ],
)
def test_published_scenes_refuses_bad_stac_responses(mutator):
    features = mutator([_stac_feature(s) for s in SCENES])
    post, _ = _fake_post(features)
    with pytest.raises(SentinelError):
        published_scenes(_datasets(), post)


def test_lock_download_and_verify_roundtrip(tmp_path):
    # UTM 32N box covering E 2616..2618 km, N 1085..1087 km (around Zermatt/Italy border)
    # Using synthetic 10 m tiles in EPSG:32632 covering the target LV95 window.
    west_utm, north_utm = 398_000.0, 5_095_000.0
    bodies: dict[str, bytes] = {}
    for idx, scene_id in enumerate(sorted(SCENES)):
        arr = np.full((600, 600, 3), 40 + idx * 30, dtype=np.uint8)
        if idx == 0:
            # Leave a genuine nodata/zero (0, 0, 0) block in the NW corner of scene 0
            arr[:50, :50] = 0
        bodies[f"https://example.invalid/cogs/{scene_id}/TCI.tif"] = _cog_bytes(
            arr, west_utm, north_utm
        )

    features = [_stac_feature(s) for s in SCENES]
    post, _ = _fake_post(features)
    fetched: list[str] = []

    def fetch_file(url: str, dest: Path) -> None:
        fetched.append(url)
        dest.write_bytes(bodies[url])

    entry = sentinel_entry(_datasets(), post, fetch_file=fetch_file)
    check_lock_entry(entry)
    lock = {"schema": 1, "datasets": {DATASET: entry}}
    assert fit_problem(lock, _datasets()) is None
    assert len(fetched) == 4

    fetched.clear()
    raw_root = tmp_path / "raw"
    prov = download_sentinel(
        _datasets(), raw_root, lock=lock, post_json=post, fetch_file=fetch_file
    )
    assert len(prov) == 4
    assert len(fetched) == 4

    # Second download run is a no-op when verified files already exist on disk
    fetched.clear()
    download_sentinel(_datasets(), raw_root, lock=lock, post_json=post, fetch_file=fetch_file)
    assert fetched == []

    # Provenance check succeeds
    folder = raw_root / DATASET / EDITION
    check_provenance(folder / "provenance.json", default_dataset_config(), entry)


def test_sentinel_entry_uses_stac_checksum_without_fetching():
    digests = {s: _sha(s.encode()) for s in SCENES}
    features = [_stac_feature(s, checksum=f"1220{digests[s].upper()}") for s in SCENES]
    post, _ = _fake_post(features)

    def no_fetch(url: str, dest: Path) -> None:
        raise AssertionError(f"should not fetch {url}")

    entry = sentinel_entry(_datasets(), post, fetch_file=no_fetch)
    assert all(entry["scenes"][s]["sha256"] == digests[s] for s in SCENES)


def test_download_sentinel_refuses_corrupt_checksum_and_cleans_part(tmp_path):
    good = b"good-cog-bytes"
    sha = _sha(good)
    features = [_stac_feature(s, checksum=f"1220{sha}") for s in SCENES]
    post, _ = _fake_post(features)
    lock = {
        "schema": 1,
        "datasets": {DATASET: sentinel_entry(_datasets(), post)},
    }

    calls = 0

    def bad_fetch(url: str, dest: Path) -> None:
        nonlocal calls
        calls += 1
        dest.write_bytes(b"corrupted")

    with pytest.raises(SentinelError, match="SHA-256"):
        download_sentinel(
            _datasets(), tmp_path / "raw", lock=lock, post_json=post, fetch_file=bad_fetch
        )
    assert calls == 2  # initial attempt + 1 retry for first scene
    folder = tmp_path / "raw" / DATASET / EDITION
    assert list(folder.glob("*.part")) == []
    assert not (folder / "provenance.json").exists()


def test_download_sentinel_refuses_unfit_lock_before_stac(tmp_path):
    def fail_post(url: str, payload: dict) -> dict:
        raise AssertionError("STAC should not be called when lock does not fit")

    with pytest.raises(SentinelError, match="lock sentinel"):
        download_sentinel(
            _datasets(),
            tmp_path / "raw",
            lock={"schema": 1, "datasets": {}},
            post_json=fail_post,
        )


def test_download_sentinel_refuses_stac_drift_before_fetching(tmp_path):
    features = [_stac_feature(s, checksum=f"1220{'a' * 64}") for s in SCENES]
    post, _ = _fake_post(features)
    lock = {"schema": 1, "datasets": {DATASET: sentinel_entry(_datasets(), post)}}

    drifted = [
        _stac_feature(
            SCENES[0], href="https://example.invalid/other/TCI.tif", checksum=f"1220{'a' * 64}"
        ),
        *features[1:],
    ]
    post_drift, _ = _fake_post(drifted)

    def no_fetch(url: str, dest: Path) -> None:
        raise AssertionError("must not fetch when STAC drifted")

    with pytest.raises(SentinelError, match="lock"):
        download_sentinel(
            _datasets(), tmp_path / "raw", lock=lock, post_json=post_drift, fetch_file=no_fetch
        )


def test_reproject_mosaic_handles_italian_buffer_and_nodata_overlap(tmp_path):
    # Target LV95 box covering Italian municipality buffer tiles: E 2616..2618 km, N 1085..1087 km
    # In UTM 32N (EPSG:32632) this spans ~E 394910..396948, N 5085614..5087652.
    lv95_box = (2_616_000, 2_618_000, 1_085_000, 1_087_000)
    west_utm, north_utm = 394_000.0, 5_089_000.0

    # Scene 1: valid uniform RGB (90, 120, 60) except west half (cols < 180) is (0, 0, 0) nodata
    arr1 = np.zeros((400, 400, 3), dtype=np.uint8)
    arr1[:, 180:] = [90, 120, 60]
    # Include a dark valid patch where B == 0: (10, 20, 0)
    arr1[200:230, 230:260] = [10, 20, 0]
    cog1 = _cog_bytes(arr1, west_utm, north_utm)

    # Scene 2: overlaps north-west with RGB (30, 80, 140), leaving SW corner (0, 0, 0) nodata in both
    arr2 = np.zeros((400, 400, 3), dtype=np.uint8)
    arr2[:240, :220] = [30, 80, 140]
    cog2 = _cog_bytes(arr2, west_utm, north_utm)

    p1 = tmp_path / "s1.tif"
    p2 = tmp_path / "s2.tif"
    p1.write_bytes(cog1)
    p2.write_bytes(cog2)

    mosaic = reproject_sentinel_mosaic(
        [(SCENES[0], p1, _sha(cog1)), (SCENES[1], p2, _sha(cog2))],
        lv95_box,
        cell_m=10,
    )
    assert isinstance(mosaic, SentinelMosaic)
    assert mosaic.pixels.shape == (200, 200, 3)
    assert mosaic.pixels.dtype == np.uint8
    assert mosaic.valid.shape == (200, 200)
    assert mosaic.valid.dtype == bool
    assert mosaic.attribution == ATTRIBUTION

    # East side came from scene 1 (including dark valid pixels with B == 0)
    assert np.all(mosaic.valid[:, 120:])
    assert np.array_equal(mosaic.pixels[10, 180], [90, 120, 60])
    # North-west side came from scene 2 (filled where scene 1 had nodata)
    assert np.all(mosaic.valid[:40, :40])
    assert np.array_equal(mosaic.pixels[10, 10], [30, 80, 140])
    # South-west corner is nodata in both -> valid == False and RGB == (0, 0, 0)
    assert not np.any(mosaic.valid[170:, :20])
    assert np.all(mosaic.pixels[170:, :20] == 0)


def test_reproject_60x50km_surroundings_window_geometry(tmp_path):
    # Verify full 60 x 50 km Surroundings window E 2595..2655, N 1070..1120 (6000 x 5000 at 10 m)
    # works cleanly via windowing without reading beyond the scene extent.
    box = (2_595_000, 2_655_000, 1_070_000, 1_120_000)
    # Place a small valid UTM patch inside the 60 x 50 km box around Zermatt (~E 400000, N 5090000)
    arr = np.full((100, 100, 3), [75, 110, 55], dtype=np.uint8)
    cog = _cog_bytes(arr, 400_000.0, 5_095_000.0)
    p = tmp_path / "patch.tif"
    p.write_bytes(cog)
    # Plus a completely disjoint scene that should be skipped cleanly
    disjoint = _cog_bytes(arr, 100_000.0, 5_000_000.0)
    p_disjoint = tmp_path / "disjoint.tif"
    p_disjoint.write_bytes(disjoint)

    mosaic = reproject_sentinel_mosaic(
        [(SCENES[0], p_disjoint, _sha(disjoint)), (SCENES[1], p, _sha(cog))],
        box,
        cell_m=10,
    )
    assert mosaic.pixels.shape == (5000, 6000, 3)
    assert mosaic.valid.shape == (5000, 6000)
    assert np.any(mosaic.valid)
    valid_rgb = mosaic.pixels[mosaic.valid]
    assert np.all(valid_rgb == [75, 110, 55])


def test_reproject_refuses_corrupt_checksum_and_bad_geotiff(tmp_path):
    arr = np.full((20, 20, 3), 50, dtype=np.uint8)
    cog = _cog_bytes(arr, 400_000.0, 5_095_000.0)
    p = tmp_path / "s.tif"
    p.write_bytes(cog)
    box = (2_616_000, 2_617_000, 1_085_000, 1_086_000)

    with pytest.raises(SentinelError, match="SHA-256"):
        reproject_sentinel_mosaic([(SCENES[0], p, "0" * 64)], box, cell_m=10)

    no_crs = _cog_bytes(arr, 400_000.0, 5_095_000.0, epsg=None)
    p.write_bytes(no_crs)
    with pytest.raises(SentinelError, match="CRS"):
        reproject_sentinel_mosaic([(SCENES[0], p, _sha(no_crs))], box, cell_m=10)

    wrong_res = _cog_bytes(arr, 400_000.0, 5_095_000.0, res=20.0)
    p.write_bytes(wrong_res)
    with pytest.raises(SentinelError, match="10 m"):
        reproject_sentinel_mosaic([(SCENES[0], p, _sha(wrong_res))], box, cell_m=10)

    four_band = _cog_bytes(np.full((20, 20, 4), 50, dtype=np.uint8), 400_000.0, 5_095_000.0)
    p.write_bytes(four_band)
    with pytest.raises(SentinelError, match="3 uint8 bands"):
        reproject_sentinel_mosaic([(SCENES[0], p, _sha(four_band))], box, cell_m=10)


def test_load_sentinel_mosaic_checks_provenance_before_reading_cogs(tmp_path):
    arr = np.full((20, 20, 3), 50, dtype=np.uint8)
    cog = _cog_bytes(arr, 400_000.0, 5_095_000.0)
    sha = _sha(cog)
    features = [_stac_feature(s, checksum=f"1220{sha}") for s in SCENES]
    post, _ = _fake_post(features)
    lock = {"schema": 1, "datasets": {DATASET: sentinel_entry(_datasets(), post)}}

    raw_root = tmp_path / "raw"
    download_sentinel(
        _datasets(),
        raw_root,
        lock=lock,
        post_json=post,
        fetch_file=lambda u, d: d.write_bytes(cog),
    )
    prov_path = raw_root / DATASET / EDITION / "provenance.json"
    prov_path.unlink()
    with pytest.raises(SentinelError, match="download sentinel"):
        load_sentinel_mosaic(
            _datasets(), lock, raw_root, (2_616_000, 2_617_000, 1_085_000, 1_086_000), 10
        )


def test_urllib_post_json_retries_transient_error(monkeypatch):
    calls = 0

    class FakeResp:
        def __enter__(self):
            return self

        def __exit__(self, *args):
            return False

        def read(self):
            return b'{"features": []}'

    def fake_urlopen(req, timeout=None):
        nonlocal calls
        calls += 1
        if calls == 1:
            raise urllib.error.URLError("transient")
        return FakeResp()

    monkeypatch.setattr(sentinel.urllib.request, "urlopen", fake_urlopen)
    data = sentinel.urllib_post_json(STAC_SEARCH_URL, {"collections": [COLLECTION]})
    assert data == {"features": []}
    assert calls == 2


def test_cli_lock_and_download_sentinel_roundtrip(monkeypatch, capsys, tmp_path):
    from mattini import __main__ as cli
    from mattini import download
    from mattini import lock as lock_mod

    arr = np.full((20, 20, 3), 60, dtype=np.uint8)
    cog = _cog_bytes(arr, 400_000.0, 5_095_000.0)
    sha = _sha(cog)
    features = [_stac_feature(s, checksum=f"1220{sha}") for s in SCENES]
    post, _ = _fake_post(features)

    lock_path = tmp_path / "datasets.lock.json"
    committed = json.loads(lock_mod.LOCK_PATH.read_text(encoding="utf-8"))
    lock_path.write_text(json.dumps(committed), encoding="utf-8")

    monkeypatch.setattr(lock_mod, "LOCK_PATH", lock_path)
    monkeypatch.setattr(sentinel, "urllib_post_json", post)
    monkeypatch.setattr(download, "urllib_fetch_file", lambda url, dest: dest.write_bytes(cog))

    code = cli.main(["lock", "sentinel"])
    captured = capsys.readouterr()
    assert code == 0, captured.err
    assert captured.out.strip() == str(lock_path)

    loaded = lock_mod.load_lock(lock_path)
    assert DATASET in loaded["datasets"]
    assert lock_mod.fit_problem(loaded, load_datasets(), None, None, DATASET) is None
    assert lock_mod.fit_problem({"schema": 1, "datasets": {}}, load_datasets(), None, None, DATASET)

    raw_root = tmp_path / "raw"
    code = cli.main(["download", "sentinel", "--out", str(raw_root)])
    captured = capsys.readouterr()
    assert code == 0, captured.err
    assert "4 scenes verified, 4 fetches" in captured.err
    assert captured.out.strip() == str(raw_root / DATASET / EDITION / "provenance.json")


def test_cli_lock_sentinel_formats_sentinel_error_without_traceback(monkeypatch, capsys, tmp_path):
    from mattini import __main__ as cli
    from mattini import lock as lock_mod

    monkeypatch.setattr(lock_mod, "LOCK_PATH", tmp_path / "datasets.lock.json")
    monkeypatch.setattr(sentinel, "urllib_post_json", lambda url, payload: {"features": []})

    code = cli.main(["lock", "sentinel"])
    captured = capsys.readouterr()
    assert (code, captured.out) == (1, "")
    assert captured.err.startswith("mattini: error: ")
    assert "Traceback" not in captured.err


@pytest.mark.network
def test_earth_search_stac_live_2023_09_06_scenes():
    """Opt-in network test: verifies the 4 pinned scenes exist keyless on Earth Search STAC."""
    items = published_scenes(_datasets())
    assert [i.scene for i in items] == sorted(SCENES)
    for item in items:
        assert item.datetime.startswith("2023-09-06T")
        assert item.epsg == 32632
        assert item.href.startswith("https://")
        assert item.href.endswith("/TCI.tif")
