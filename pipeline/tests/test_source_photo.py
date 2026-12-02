"""Tests for `mattini.source_photo`: per-tile 0.2 m JPEG parity, Sentinel-2 absent fallback,
altitude-band/neutral nodata fallback, multiprocess determinism, caching, and refusals."""

from __future__ import annotations

import hashlib
import io
import json
import zipfile
from pathlib import Path

import numpy as np
import pytest
import rasterio
from PIL import Image
from rasterio.crs import CRS
from rasterio.transform import Affine
from rasterio.windows import Window

from mattini import photo as photo_step
from mattini import sentinel as sentinel_step
from mattini.lock import entry_sha256
from mattini.source_photo import (
    NEUTRAL_RGB,
    SIDECAR_KEYS,
    SourcePhotoError,
    build_source_photo,
)
from mattini.world import load_world

SWISS_TILE = "2623-1095"
SWISS_TILE_2 = "2624-1095"
ABSENT_TILE = "2618-1085"

SWISSIMAGE_CFG = {
    "attribution": "© swisstopo",
    "collection": "ch.swisstopo.swissimage-dop10",
    "edition": "2023",
    "resolution_m": 0.1,
}
SENTINEL_CFG = sentinel_step.default_dataset_config()
REGIO_CFG = {
    "attribution": "© swisstopo",
    "collection": "ch.swisstopo.swissaltiregio",
    "edition": "2026-06",
    "resolution_m": 10,
}


def _sha(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _write_world(folder: Path, areas: dict[str, dict]) -> Path:
    folder.mkdir(parents=True, exist_ok=True)
    path = folder / "world.json"
    data = {
        "schema": 1,
        "crs": {"horizontal": "EPSG:2056", "vertical": "EPSG:5728"},
        "origin_lv95": {"e": 2623000.0, "n": 1096000.0},
        "height_offset_m": 0.0,
        "axes": {"x": "+e", "y": "+h", "z": "-n"},
        "areas": areas,
    }
    path.write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")
    return path


def _write_swissimage_tile(
    path: Path,
    tile: str,
    *,
    epsg: int = 2056,
    width: int = 10000,
    height: int = 10000,
    bands: int = 3,
    res: float = 0.1,
    seed_offset: int = 0,
) -> str:
    """Write a sparse 10000×10000 0.1 m GeoTIFF with deterministic varied 2×2 blocks."""
    e_km, n_km = (int(v) for v in tile.split("-"))
    west, north = e_km * 1000.0, (n_km + 1) * 1000.0
    profile = {
        "driver": "GTiff",
        "dtype": "uint8",
        "width": width,
        "height": height,
        "count": bands,
        "crs": CRS.from_epsg(epsg),
        "transform": Affine(res, 0.0, west, 0.0, -res, north),
        "tiled": True,
        "blockxsize": 256,
        "blockysize": 256,
        "compress": "deflate",
        "sparse_ok": True,
    }
    # Write a 512x512 block in the north-west corner and a 256x256 block at the south-east
    # including odd sums to exercise round-half-to-even across 2x2 blocks.
    rows_idx = np.arange(512, dtype=np.int64)[:, None]
    cols_idx = np.arange(512, dtype=np.int64)[None, :]
    r = ((rows_idx * 3 + cols_idx * 5 + seed_offset) % 256).astype(np.uint8)
    g = ((rows_idx * 7 + cols_idx * 2 + 1 + seed_offset) % 256).astype(np.uint8)
    b = ((rows_idx + cols_idx + (rows_idx % 2) + seed_offset) % 256).astype(np.uint8)
    patch = np.stack([r, g, b], axis=0)[:bands]
    with rasterio.open(path, "w", **profile) as ds:
        ds.write(patch, window=Window(0, 0, min(512, width), min(512, height)))
        if width >= 10000 and height >= 10000:
            ds.write(patch[:, :256, :256], window=Window(9744, 9744, 256, 256))
    return _sha(path.read_bytes())


def _write_sentinel_cog(
    path: Path,
    *,
    pixels: np.ndarray,
    west_utm: float,
    north_utm: float,
    res: float = 10.0,
) -> str:
    h, w, count = pixels.shape
    profile = {
        "driver": "GTiff",
        "dtype": "uint8",
        "width": w,
        "height": h,
        "count": count,
        "crs": CRS.from_epsg(32632),
        "transform": Affine(res, 0.0, west_utm, 0.0, -res, north_utm),
        "compress": "deflate",
    }
    with rasterio.open(path, "w", **profile) as ds:
        ds.write(pixels.transpose(2, 0, 1))
    return _sha(path.read_bytes())


def _write_regio_tile(path: Path, tile: str, heights_m_fn) -> str:
    """Write a synthetic 10 km swissALTIRegio XYZ zip."""
    e_km, n_km = (int(v) for v in tile.split("-"))
    west, south = e_km * 1000, n_km * 1000
    member = tile.replace("-", "_") + ".xyz"
    lines = ["x y z"]
    for dy in range(5, 10000, 10):
        y = south + dy
        for dx in range(5, 10000, 10):
            x = west + dx
            z = heights_m_fn(x, y)
            lines.append(f"{x} {y} {z:.2f}")
    payload = ("\r\n".join(lines) + "\r\n").encode("ascii")
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        zf.writestr(member, payload)
    data = buf.getvalue()
    path.write_bytes(data)
    return _sha(data)


def _setup_swiss_env(tmp_path: Path, tiles: list[str] = (SWISS_TILE,)) -> dict:
    raw_root = tmp_path / "raw"
    photo_raw_dir = raw_root / "swissimage" / "2023"
    photo_raw_dir.mkdir(parents=True)
    prov_entries = []
    locked_tiles = {}
    for idx, tile in enumerate(tiles):
        fname = f"swissimage-dop10_2023_{tile}_0.1_2056.tif"
        sha = _write_swissimage_tile(photo_raw_dir / fname, tile, seed_offset=idx * 17)
        prov_entries.append(
            {
                "file": fname,
                "item": f"swissimage-dop10_2023_{tile}",
                "sha256": sha,
                "size_bytes": (photo_raw_dir / fname).stat().st_size,
                "tile": tile,
                "url": f"https://example.invalid/{fname}",
            }
        )
        locked_tiles[tile] = {"file": fname, "sha256": sha}
    (photo_raw_dir / "provenance.json").write_text(
        json.dumps(
            {
                "attribution": SWISSIMAGE_CFG["attribution"],
                "collection": SWISSIMAGE_CFG["collection"],
                "dataset": "swissimage",
                "edition": SWISSIMAGE_CFG["edition"],
                "resolution_m": SWISSIMAGE_CFG["resolution_m"],
                "schema": 1,
                "tiles": prov_entries,
            },
            indent=2,
        ),
        encoding="utf-8",
    )
    e0, n0 = (int(v) * 1000.0 for v in tiles[0].split("-"))
    world_path = _write_world(
        tmp_path / "config",
        {
            "probe": {
                "e_min": e0,
                "e_max": e0 + 1000.0,
                "n_min": n0,
                "n_max": n0 + 1000.0,
            }
        },
    )
    world = load_world(world_path)
    datasets = {"swissimage": dict(SWISSIMAGE_CFG)}
    lock = {
        "schema": 1,
        "datasets": {
            "swissimage": {
                "collection": SWISSIMAGE_CFG["collection"],
                "edition": SWISSIMAGE_CFG["edition"],
                "resolution_m": SWISSIMAGE_CFG["resolution_m"],
                "tiles": locked_tiles,
            }
        },
    }
    return {
        "world": world,
        "world_path": world_path,
        "datasets": datasets,
        "lock": lock,
        "raw_root": raw_root,
        "source_root": tmp_path / "source",
    }


def _add_sentinel_scenes(
    env: dict,
    *,
    absent_tiles: list[str],
    pixel_builder,
    west_utm: float = 390000.0,
    north_utm: float = 5095000.0,
    width: int = 2000,
    height: int = 2000,
) -> None:
    """Populate all 4 pinned Sentinel-2 scenes in `env['raw_root']` and `env['lock']`."""
    env["datasets"]["sentinel2_l2a"] = dict(SENTINEL_CFG)
    s_dir = env["raw_root"] / "sentinel2_l2a" / SENTINEL_CFG["edition"]
    s_dir.mkdir(parents=True, exist_ok=True)
    locked_scenes = {}
    prov_scenes = []
    for idx, scene_id in enumerate(sorted(sentinel_step.SCENES)):
        fname = f"{scene_id}_TCI.tif"
        pixels = pixel_builder(idx, height, width)
        sha = _write_sentinel_cog(
            s_dir / fname,
            pixels=pixels,
            west_utm=west_utm,
            north_utm=north_utm,
        )
        dt = "2023-09-06T10:38:20.000000Z"
        href = f"https://example.invalid/{fname}"
        locked_scenes[scene_id] = {
            "datetime": dt,
            "file": fname,
            "href": href,
            "sha256": sha,
        }
        prov_scenes.append(
            {
                "datetime": dt,
                "file": fname,
                "scene": scene_id,
                "sha256": sha,
                "size_bytes": (s_dir / fname).stat().st_size,
                "url": href,
            }
        )
    (s_dir / "provenance.json").write_text(
        json.dumps(
            {
                "attribution": SENTINEL_CFG["attribution"],
                "collection": SENTINEL_CFG["collection"],
                "dataset": "sentinel2_l2a",
                "edition": SENTINEL_CFG["edition"],
                "resolution_m": SENTINEL_CFG["resolution_m"],
                "schema": 1,
                "scenes": prov_scenes,
            },
            indent=2,
        ),
        encoding="utf-8",
    )
    env["lock"]["datasets"]["swissimage"]["absent"] = sorted(absent_tiles)
    env["lock"]["datasets"]["sentinel2_l2a"] = {
        "collection": SENTINEL_CFG["collection"],
        "edition": SENTINEL_CFG["edition"],
        "resolution_m": SENTINEL_CFG["resolution_m"],
        "scenes": locked_scenes,
    }


def test_swiss_tile_matches_photo_step_byte_for_byte(tmp_path):
    env = _setup_swiss_env(tmp_path, [SWISS_TILE])
    sidecars = build_source_photo(
        env["world"],
        env["datasets"],
        env["lock"],
        env["raw_root"],
        env["source_root"],
        tiles=[SWISS_TILE],
        workers=1,
    )
    assert len(sidecars) == 1
    sc = sidecars[0]
    assert set(sc) == SIDECAR_KEYS
    assert sc["tile"] == SWISS_TILE
    assert sc["cell_m"] == 0.2
    assert sc["columns"] == 5000
    assert sc["rows"] == 5000
    assert sc["source"] == "swissimage"
    assert sc["world_sha256"] == _sha(env["world_path"].read_bytes())
    assert sc["entry_sha256"] == entry_sha256(env["lock"]["datasets"]["swissimage"])

    # Compare directly against photo.build_photo on the exact same 1 km tile area.
    photo_cfg = {
        "schema": 1,
        "areas": {
            "probe": {
                "cell_m": 0.2,
                "computed_for": {
                    "inputs_sha256": sc["entry_sha256"],
                    "world_sha256": sc["world_sha256"],
                },
                "expected_pixels_sha256": {"0.2": sc["pixels_sha256"]},
                "expected_sha256": {"0.2": sc["sha256"]},
            }
        },
    }
    legacy_out = tmp_path / "legacy_out"
    legacy_block = photo_step.build_photo(
        env["world"],
        env["datasets"],
        env["lock"],
        photo_cfg,
        env["raw_root"],
        legacy_out,
    )
    src_jpg = env["source_root"] / "photo" / f"{SWISS_TILE}.jpg"
    leg_jpg = legacy_out / "photo" / "probe.jpg"
    assert src_jpg.read_bytes() == leg_jpg.read_bytes()
    assert sc["pixels_sha256"] == legacy_block["pixels_sha256"]
    assert sc["sha256"] == legacy_block["sha256"]

    sidecar_on_disk = json.loads(
        (env["source_root"] / "photo" / f"{SWISS_TILE}.json").read_text(encoding="utf-8")
    )
    assert sidecar_on_disk == sc


def test_determinism_skip_up_to_date_and_multiprocess(tmp_path):
    env = _setup_swiss_env(tmp_path, [SWISS_TILE, SWISS_TILE_2])

    res_single = build_source_photo(
        env["world"],
        env["datasets"],
        env["lock"],
        env["raw_root"],
        tmp_path / "src_single",
        workers=1,
    )
    res_multi = build_source_photo(
        env["world"],
        env["datasets"],
        env["lock"],
        env["raw_root"],
        tmp_path / "src_multi",
        workers=2,
    )
    assert res_single == res_multi
    for tile in (SWISS_TILE, SWISS_TILE_2):
        assert (tmp_path / "src_single" / "photo" / f"{tile}.jpg").read_bytes() == (
            tmp_path / "src_multi" / "photo" / f"{tile}.jpg"
        ).read_bytes()
        assert (tmp_path / "src_single" / "photo" / f"{tile}.json").read_bytes() == (
            tmp_path / "src_multi" / "photo" / f"{tile}.json"
        ).read_bytes()

    # Corrupting a raw file is NOT touched when cached sidecar + jpg are already up to date,
    # while force=True or deleting sidecar triggers rebuild & verification.
    jpg_path = tmp_path / "src_single" / "photo" / f"{SWISS_TILE}.jpg"
    orig_bytes = jpg_path.read_bytes()
    res_cached = build_source_photo(
        env["world"],
        env["datasets"],
        env["lock"],
        env["raw_root"],
        tmp_path / "src_single",
        workers=1,
    )
    assert res_cached == res_single

    # Corrupting cached jpg invalidates skip check and forces clean rebuild.
    jpg_path.write_bytes(b"corrupt")
    res_rebuilt = build_source_photo(
        env["world"],
        env["datasets"],
        env["lock"],
        env["raw_root"],
        tmp_path / "src_single",
        workers=1,
    )
    assert res_rebuilt == res_single
    assert jpg_path.read_bytes() == orig_bytes


def test_absent_tile_sentinel2_reprojection_and_neutral_fallback(tmp_path):
    env = _setup_swiss_env(tmp_path, [SWISS_TILE])

    # Scene 0 covers only the northern half (non-zero RGB=(60, 120, 180)); southern half is
    # nodata (0, 0, 0) in all scenes so it exercises neutral fallback cleanly.
    # Tile 2618-1085 in LV95 corresponds roughly to UTM 32N E ~ 396000..398000, N ~ 5085000..5087000.
    def build_pixels(scene_idx: int, height: int, width: int) -> np.ndarray:
        arr = np.zeros((height, width, 3), dtype=np.uint8)
        if scene_idx == 0:
            arr[: height // 2, :, :] = np.array([60, 120, 180], dtype=np.uint8)
        return arr

    _add_sentinel_scenes(
        env,
        absent_tiles=[ABSENT_TILE],
        pixel_builder=build_pixels,
        west_utm=395500.0,
        north_utm=5088100.0,
        width=400,
        height=400,
    )

    res = build_source_photo(
        env["world"],
        env["datasets"],
        env["lock"],
        env["raw_root"],
        env["source_root"],
        tiles=[SWISS_TILE, ABSENT_TILE],
        workers=2,
    )
    assert [r["tile"] for r in res] == [SWISS_TILE, ABSENT_TILE]
    absent_sc = res[1]
    assert absent_sc["source"] == "sentinel2_l2a"
    assert absent_sc["columns"] == 5000
    assert absent_sc["rows"] == 5000
    assert absent_sc["entry_sha256"] == entry_sha256(env["lock"]["datasets"]["sentinel2_l2a"])

    jpg_path = env["source_root"] / "photo" / f"{ABSENT_TILE}.jpg"
    with Image.open(jpg_path) as img:
        arr = np.asarray(img)
    assert arr.shape == (5000, 5000, 3)
    # North edge comes from Sentinel-2 (60, 120, 180), south edge falls back to NEUTRAL_RGB.
    assert np.all(np.abs(arr[10].astype(int) - np.array([60, 120, 180])) <= 4)
    assert np.all(np.abs(arr[-10].astype(int) - np.array(NEUTRAL_RGB)) <= 2)


def test_absent_tile_altitude_band_fallback(tmp_path):
    env = _setup_swiss_env(tmp_path, [SWISS_TILE])

    # All Sentinel-2 pixels are zero (nodata) so 100 m altitude-band fallback governs the entire tile.
    _add_sentinel_scenes(
        env,
        absent_tiles=[ABSENT_TILE],
        pixel_builder=lambda _idx, h, w: np.zeros((h, w, 3), dtype=np.uint8),
        west_utm=395500.0,
        north_utm=5088100.0,
        width=400,
        height=400,
    )

    # Add swissALTIRegio 10 km tiles covering 2618-1085 (E 2618000..2619000, N 1085000..1086000).
    # Regio grid origin is (2605000, 1084000) -> 2615-1084 covers E 2615000..2625000, N 1084000..1094000.
    env["datasets"]["swissaltiregio"] = dict(REGIO_CFG)
    regio_dir = env["raw_root"] / "swissaltiregio" / REGIO_CFG["edition"]
    regio_dir.mkdir(parents=True)
    rtile = "2615-1084"
    rfile = f"swissaltiregio_2026-06_{rtile}_10_2056_5728.xyz.zip"
    # North half (y >= 1085500) -> 2150 m (band 21), South half (y < 1085500) -> 1550 m (band 15)
    rsha = _write_regio_tile(
        regio_dir / rfile,
        rtile,
        lambda _x, y: 2150.0 if y >= 1085500 else 1550.0,
    )
    (regio_dir / "provenance.json").write_text(
        json.dumps(
            {"dataset": "swissaltiregio", "tiles": [{"tile": rtile, "file": rfile, "sha256": rsha}]}
        ),
        encoding="utf-8",
    )
    env["lock"]["datasets"]["swissaltiregio"] = {
        "collection": REGIO_CFG["collection"],
        "edition": REGIO_CFG["edition"],
        "resolution_m": REGIO_CFG["resolution_m"],
        "tiles": {rtile: {"file": rfile, "sha256": rsha}},
    }

    band_means = {15: (30, 60, 90), 21: (210, 180, 150)}
    build_source_photo(
        env["world"],
        env["datasets"],
        env["lock"],
        env["raw_root"],
        env["source_root"],
        tiles=[ABSENT_TILE],
        workers=1,
        band_means=band_means,
    )
    with Image.open(env["source_root"] / "photo" / f"{ABSENT_TILE}.jpg") as img:
        arr = np.asarray(img)
    assert np.all(np.abs(arr[100].astype(int) - np.array([210, 180, 150])) <= 2)
    assert np.all(np.abs(arr[-100].astype(int) - np.array([30, 60, 90])) <= 2)


def test_source_photo_refusals(tmp_path):
    env = _setup_swiss_env(tmp_path, [SWISS_TILE])

    with pytest.raises(SourcePhotoError, match="invalid tile id"):
        build_source_photo(
            env["world"],
            env["datasets"],
            env["lock"],
            env["raw_root"],
            env["source_root"],
            tiles=["bad"],
        )

    with pytest.raises(SourcePhotoError, match="neither in the lock"):
        build_source_photo(
            env["world"],
            env["datasets"],
            env["lock"],
            env["raw_root"],
            env["source_root"],
            tiles=["2699-1099"],
        )

    with pytest.raises(SourcePhotoError, match="workers"):
        build_source_photo(
            env["world"],
            env["datasets"],
            env["lock"],
            env["raw_root"],
            env["source_root"],
            workers=0,
        )

    # Corrupt Swissimage file SHA-256
    fname = env["lock"]["datasets"]["swissimage"]["tiles"][SWISS_TILE]["file"]
    (env["raw_root"] / "swissimage" / "2023" / fname).write_bytes(b"tampered")
    with pytest.raises(SourcePhotoError, match="SHA-256"):
        build_source_photo(
            env["world"],
            env["datasets"],
            env["lock"],
            env["raw_root"],
            env["source_root"],
            tiles=[SWISS_TILE],
            workers=1,
        )
