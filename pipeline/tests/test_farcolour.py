"""Tests for `mattini.farcolour` with optional Sentinel-2 mosaic filling and legacy parity."""

from __future__ import annotations

import copy
import hashlib
import json
from pathlib import Path

import numpy as np
import pytest
import rasterio
from rasterio.crs import CRS
from rasterio.transform import Affine
from synthetic_farphoto import (
    FIXTURE,
    fixture_datasets,
    raw_inputs,
)

from mattini.farcolour import (
    FarColourError,
    build_farcolour,
    built_farcolour_block,
    fill_with_sentinel,
)
from mattini.photo import encode_jpeg
from mattini.sentinel import (
    ATTRIBUTION,
    SCENES,
    SentinelMosaic,
    default_dataset_config,
    download_sentinel,
    reproject_sentinel_mosaic,
    sentinel_entry,
)
from mattini.sentinel import (
    DATASET as SENTINEL_DATASET,
)
from mattini.sentinel import (
    EDITION as SENTINEL_EDITION,
)
from mattini.surroundings import load_surroundings_config
from mattini.world import load_world


def _sha(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _world():
    return load_world(FIXTURE / "world.json")


def _world_sha() -> str:
    return _sha((FIXTURE / "world.json").read_bytes())


def _config():
    return load_surroundings_config(FIXTURE / "surroundings.json")


def _recorded(config: dict, lock: dict, *, include_sentinel: bool = False) -> dict:
    config = copy.deepcopy(config)
    names = ["swissaltiregio", "swissimage_far"]
    if include_sentinel:
        names.append(SENTINEL_DATASET)
    entries = {name: lock["datasets"][name] for name in names}
    text = json.dumps(entries, sort_keys=True, separators=(",", ":"), ensure_ascii=False)
    config["areas"]["fixture"]["colour"]["computed_for"] = {
        "inputs_sha256": _sha(text.encode("utf-8")),
        "world_sha256": _world_sha(),
    }
    return config


def _cog_bytes(pixels: np.ndarray, west: float, north: float, res: float = 10.0) -> bytes:
    h, w, count = pixels.shape
    with rasterio.MemoryFile() as mem:
        with mem.open(
            driver="GTiff",
            width=w,
            height=h,
            count=count,
            dtype="uint8",
            crs=CRS.from_epsg(32632),
            transform=Affine(res, 0.0, west, 0.0, -res, north),
        ) as ds:
            ds.write(pixels.transpose(2, 0, 1))
        return mem.read()


def _expected_pixels_with_sentinel(
    raw_root: Path,
    datasets: dict,
    lock: dict,
    config: dict,
    sentinel_arg,
) -> tuple[np.ndarray, float]:
    """Compute expected pixels & filled fraction by running a scratch reference or checking rule."""
    # Capture built pixels via a probe config that compares against the computed pixels.
    # Instead, let's compute directly via fill_with_sentinel on the fixture's SWISSIMAGE + regio:
    probe_cfg = copy.deepcopy(config)
    probe_out = raw_root.parent / "_probe_out"
    # First build legacy without sentinel to read covered pixels and band-filled baseline?
    # Better: build once with known expected values by computing from fill_with_sentinel on
    # covered SWISSIMAGE pixels. We extract SWISSIMAGE pixels cleanly via synthetic_farphoto.
    from synthetic_farphoto import fixture_photo, fixture_source, tile_pixels

    source = fixture_source()
    photo = fixture_photo(source)
    absent = set(lock["datasets"]["swissimage_far"]["absent"])
    covered = np.zeros((30, 30), dtype=bool)
    pixels = np.zeros((30, 30, 3), dtype=np.uint8)
    for r in range(30):
        for c in range(30):
            tile = f"{2615 + c // 10}-{1096 - r // 10}"
            if tile not in absent:
                covered[r, c] = True
    for tile in lock["datasets"]["swissimage_far"]["tiles"]:
        e_km, n_km = (int(v) for v in tile.split("-"))
        tile_arr = tile_pixels(photo, source, tile).astype(np.int64)
        means = ((tile_arr.reshape(10, 5, 10, 5, 3).sum(axis=(1, 3)) + 12) // 25).astype(np.uint8)
        r0 = (1_097_000 - (n_km + 1) * 1000) // 100
        c0 = (e_km * 1000 - 2_615_000) // 100
        pixels[r0 : r0 + 10, c0 : c0 + 10] = means

    # Read regio cents
    from decimal import Decimal

    found = {}
    for tile in source["regio"]["tiles"].values():
        for line in tile["text"].split("\r\n")[1:-1]:
            x, y, z = line.split(" ")
            found[int(x), int(y)] = int(Decimal(z) * 100)
    cents = np.zeros((30, 30), dtype=np.int64)
    for r in range(30):
        for c in range(30):
            cents[r, c] = found[2_615_050 + 100 * c, 1_096_950 - 100 * r]

    if isinstance(sentinel_arg, SentinelMosaic):
        s_rgb, s_valid = sentinel_arg.pixels, sentinel_arg.valid
    else:
        s_rgb, s_valid = sentinel_arg
    has_colour = fill_with_sentinel(pixels, covered, cents, 100, s_rgb, s_valid)
    filled = int(np.count_nonzero(~has_colour))
    _ = (datasets, probe_cfg, probe_out)
    return pixels, filled / 900


def test_legacy_output_is_byte_identical_when_sentinel_omitted(tmp_path):
    root, lock = raw_inputs(tmp_path / "raw")
    config = _recorded(_config(), lock)
    datasets_with_sentinel = {**fixture_datasets(), SENTINEL_DATASET: default_dataset_config()}

    out_default = tmp_path / "out_default"
    block_default = build_farcolour(_world(), fixture_datasets(), lock, config, root, out_default)

    out_false = tmp_path / "out_false"
    block_false = build_farcolour(
        _world(), datasets_with_sentinel, lock, config, root, out_false, sentinel=False
    )

    assert block_default == block_false
    for name in ("fixture_colour.jpg", "fixture_colour.jpg.import", "fixture_colour.json"):
        assert (out_default / "surroundings" / name).read_bytes() == (
            out_false / "surroundings" / name
        ).read_bytes()


def test_sentinel_mosaic_fills_absent_cells_and_falls_back_only_on_nodata_or_zero(tmp_path):
    root, lock = raw_inputs(tmp_path / "raw")
    # Build a Sentinel-2 mosaic over the 30x30 fixture:
    # - Fill everything with (77, 133, 55)
    # - Leave 2 absent pixels as nodata (valid=False) and 3 absent pixels as genuine zero (0,0,0)
    # - Set a covered SWISSIMAGE pixel in Sentinel to (250, 10, 10) to prove SWISSIMAGE is NOT overwritten
    s_rgb = np.full((30, 30, 3), [77, 133, 55], dtype=np.uint8)
    s_valid = np.ones((30, 30), dtype=bool)
    s_valid[29, 29] = False
    s_valid[29, 28] = False
    s_rgb[28, 29] = [0, 0, 0]
    s_rgb[28, 28] = [0, 0, 0]
    s_rgb[28, 27] = [0, 0, 0]
    s_rgb[0, 0] = [250, 10, 10]  # SWISSIMAGE covered pixel: must be ignored

    # Vary one Sentinel-2 pixel in band 25 so its band mean differs from (77, 133, 55)
    s_rgb[29, 25] = [121, 165, 95]
    mosaic = SentinelMosaic(pixels=s_rgb, valid=s_valid, attribution=ATTRIBUTION)
    expected_pixels, expected_frac = _expected_pixels_with_sentinel(
        root, fixture_datasets(), lock, _config(), mosaic
    )
    assert expected_frac == pytest.approx(5 / 900)

    config = _recorded(_config(), lock)
    colour = config["areas"]["fixture"]["colour"]
    colour["expected_pixels_sha256"] = _sha(np.ascontiguousarray(expected_pixels))
    colour["expected_filled_fraction"] = expected_frac
    colour["expected_sha256"] = _sha(encode_jpeg(expected_pixels))

    out = tmp_path / "out"
    block = build_farcolour(_world(), fixture_datasets(), lock, config, root, out, sentinel=mosaic)
    assert block["filled_fraction"] == 5 / 900
    far_attr = fixture_datasets()["swissimage_far"]["attribution"]
    assert block["colour_source"] == {
        "attribution": f"{far_attr}; {ATTRIBUTION}",
        "collection": fixture_datasets()["swissimage_far"]["collection"],
        "dataset": "swissimage_far",
        "edition": fixture_datasets()["swissimage_far"]["edition"],
    }
    # Verify SWISSIMAGE pixel (0, 0) was NOT overwritten by Sentinel-2 (250, 10, 10)
    assert tuple(expected_pixels[0, 0].tolist()) != (250, 10, 10)
    # Verify absent pixel (20, 20) got Sentinel-2 RGB
    assert tuple(expected_pixels[20, 20].tolist()) == (77, 133, 55)
    # Verify nodata/zero absent pixel (29, 29) fell back to altitude-band fill (not 0 and not flat Sentinel)
    assert tuple(expected_pixels[29, 29].tolist()) not in ((0, 0, 0), (77, 133, 55), (121, 165, 95))

    # built_farcolour_block accepts sentinel=mosaic and verifies the built files
    checked = built_farcolour_block(
        out, config, _world(), _world_sha(), fixture_datasets(), lock, sentinel=mosaic
    )
    assert checked == block
    # Calling built_farcolour_block without sentinel refuses due to attribution difference
    with pytest.raises(FarColourError, match="attribution"):
        built_farcolour_block(out, config, _world(), _world_sha(), fixture_datasets(), lock)


def test_sentinel_zero_nodata_all_valid_gives_zero_filled_fraction(tmp_path):
    root, lock = raw_inputs(tmp_path / "raw")
    s_rgb = np.full((30, 30, 3), [88, 122, 66], dtype=np.uint8)
    s_valid = np.ones((30, 30), dtype=bool)
    expected_pixels, expected_frac = _expected_pixels_with_sentinel(
        root, fixture_datasets(), lock, _config(), (s_rgb, s_valid)
    )
    assert expected_frac == 0.0

    config = _recorded(_config(), lock)
    colour = config["areas"]["fixture"]["colour"]
    colour["expected_pixels_sha256"] = _sha(np.ascontiguousarray(expected_pixels))
    colour["expected_filled_fraction"] = 0.0
    colour["expected_sha256"] = _sha(encode_jpeg(expected_pixels))

    out = tmp_path / "out"
    block = build_farcolour(
        _world(), fixture_datasets(), lock, config, root, out, sentinel=(s_rgb, s_valid)
    )
    assert block["filled_fraction"] == 0.0


def test_sentinel_true_end_to_end_locks_downloads_reprojects_and_builds(tmp_path):
    root, lock = raw_inputs(tmp_path / "raw")
    datasets = {
        **fixture_datasets(),
        SENTINEL_DATASET: {**default_dataset_config(), "resolution_m": 100},
    }

    # Build synthetic UTM 32N 100 m COGs covering the fixture box (E 2615..2618 km, N 1094..1097 km)
    # In UTM 32N that lies inside E 390..410 km, N 5080..5100 km
    arr = np.full((200, 200, 3), [64, 118, 52], dtype=np.uint8)
    # Put a small genuine nodata (0, 0, 0) patch in the SE corner of the UTM grid
    arr[140:, 140:] = 0
    cog = _cog_bytes(arr, 390_000.0, 5_100_000.0, res=100.0)
    sha = _sha(cog)
    features = [
        {
            "id": s,
            "type": "Feature",
            "collection": "sentinel-2-l2a",
            "properties": {"datetime": "2023-09-06T10:38:20.000000Z", "proj:epsg": 32632},
            "assets": {
                "visual": {
                    "href": f"https://example.invalid/{s}/TCI.tif",
                    "gsd": 100,
                    "file:checksum": f"1220{sha}",
                }
            },
        }
        for s in SCENES
    ]

    def fake_post(url: str, payload: dict) -> dict:
        return {"type": "FeatureCollection", "features": features}

    lock["datasets"][SENTINEL_DATASET] = sentinel_entry(datasets, fake_post)
    download_sentinel(
        datasets,
        root,
        lock=lock,
        post_json=fake_post,
        fetch_file=lambda u, d: d.write_bytes(cog),
    )

    scene_paths = [
        (s, root / SENTINEL_DATASET / SENTINEL_EDITION / f"{s}_TCI.tif", sha)
        for s in sorted(SCENES)
    ]
    reprojected = reproject_sentinel_mosaic(
        scene_paths, (2_615_000, 2_618_000, 1_094_000, 1_097_000), cell_m=100, resolution_m=100
    )
    expected_pixels, expected_frac = _expected_pixels_with_sentinel(
        root, datasets, lock, _config(), reprojected
    )

    config = _recorded(_config(), lock, include_sentinel=True)
    colour = config["areas"]["fixture"]["colour"]
    colour["expected_pixels_sha256"] = _sha(np.ascontiguousarray(expected_pixels))
    colour["expected_filled_fraction"] = expected_frac
    colour["expected_sha256"] = _sha(encode_jpeg(expected_pixels))

    out = tmp_path / "out"
    block = build_farcolour(_world(), datasets, lock, config, root, out, sentinel=True)
    assert block["colour_pixels_sha256"] == colour["expected_pixels_sha256"]
    far_attr = fixture_datasets()["swissimage_far"]["attribution"]
    assert block["colour_source"]["attribution"] == f"{far_attr}; {ATTRIBUTION}"

    checked = built_farcolour_block(
        out, config, _world(), _world_sha(), datasets, lock, sentinel=True
    )
    assert checked == block

    # Corrupting a Sentinel COG fails SHA-256 verification before decoding
    bad_cog = root / SENTINEL_DATASET / SENTINEL_EDITION / f"{min(SCENES)}_TCI.tif"
    bad_cog.write_bytes(b"corrupted")
    with pytest.raises(FarColourError, match="SHA-256"):
        build_farcolour(_world(), datasets, lock, config, root, tmp_path / "out2", sentinel=True)


def test_sentinel_invalid_inputs_are_refused(tmp_path):
    root, lock = raw_inputs(tmp_path / "raw")
    config = _recorded(_config(), lock)

    with pytest.raises(FarColourError, match="unsupported sentinel"):
        build_farcolour(
            _world(), fixture_datasets(), lock, config, root, tmp_path / "o1", sentinel=0
        )

    bad_rgb = np.zeros((10, 10, 3), dtype=np.uint8)
    bad_valid = np.ones((30, 30), dtype=bool)
    with pytest.raises(FarColourError, match="shape"):
        build_farcolour(
            _world(),
            fixture_datasets(),
            lock,
            config,
            root,
            tmp_path / "o2",
            sentinel=(bad_rgb, bad_valid),
        )

    with pytest.raises(FarColourError, match="sentinel2_l2a"):
        build_farcolour(
            _world(), fixture_datasets(), lock, config, root, tmp_path / "o3", sentinel=True
        )


def test_60x50km_surroundings_window_and_italian_buffer_filling(tmp_path):
    # Verify the full 60 x 50 km Surroundings window E 2595..2655, N 1070..1120 (6000 x 5000 at 10 m)
    # including Italian municipality buffer cells (e.g. E 2608..2639, N 1083..1104) fills absent
    # SWISSIMAGE cells with Sentinel-2 and falls back to 100 m altitude bands on genuine nodata.
    box = (2_595_000, 2_655_000, 1_070_000, 1_120_000)
    # Synthetic UTM 32N 10 m patch covering part of the Italian buffer around E 2616..2618, N 1085..1087
    arr = np.full((300, 300, 3), [72, 114, 58], dtype=np.uint8)
    arr[:30, :30] = 0  # genuine nodata/zero corner
    cog = _cog_bytes(arr, 398_000.0, 5_086_000.0, res=10.0)
    p = tmp_path / "s2.tif"
    p.write_bytes(cog)

    mosaic = reproject_sentinel_mosaic([(SCENES[0], p, _sha(cog))], box, cell_m=10)
    assert mosaic.pixels.shape == (5000, 6000, 3)

    # Mark Swiss north half as SWISSIMAGE-covered (band 21) and south half as absent (band 22)
    pixels = np.zeros((5000, 6000, 3), dtype=np.uint8)
    covered = np.zeros((5000, 6000), dtype=bool)
    covered[:2500, :] = True
    pixels[covered] = [150, 150, 150]
    cents = np.full((5000, 6000), 215_000, dtype=np.int64)  # 2150 m -> band 21
    cents[2500:, :] = 225_000  # 2250 m -> band 22 (nodata falls back to Sentinel-2 band 22 mean)

    has_colour = fill_with_sentinel(pixels, covered, cents, 100, mosaic.pixels, mosaic.valid)
    # Absent pixels covered by Sentinel-2 got (72, 114, 58)
    absent_s2 = (~covered) & mosaic.valid
    assert np.any(absent_s2)
    assert np.all(pixels[absent_s2] == [72, 114, 58])
    assert np.all(has_colour[absent_s2])
    # Remaining nodata/zero pixels in band 22 fell back to band 22 imagery mean (72, 114, 58)
    fallback = ~has_colour
    assert np.any(fallback)
    assert np.all(pixels[fallback] == [72, 114, 58])
