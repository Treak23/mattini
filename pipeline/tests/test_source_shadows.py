"""Tests for `mattini.source_shadows`: per-tile 0.5 m capture-shadow masks with sun-corridor halo."""

from __future__ import annotations

import hashlib
import json
import math
import warnings
from pathlib import Path

import numpy as np
import pytest
import rasterio
from rasterio.transform import from_origin

from mattini import shadows as shadows_module
from mattini import source_shadows
from mattini.shadows import ShadowsError, capture_mask, load_shadows_config, png_mask
from mattini.source_shadows import (
    BLOCK_KEYS,
    OPTIONAL_BLOCK_KEYS,
    _cells_bounds,
    build_source_shadows,
    capture_mask_with_halo,
    corridor_tiles,
    read_source_shadow_tile,
    tile_box,
)
from mattini.surfaces import read_png_l8
from mattini.world import load_world

COLLECTION = "ch.swisstopo.swisssurface3d-raster"
EDITIONS = ["2021", "2022"]
DATASETS = {
    "swisssurface3d": {
        "attribution": "© swisstopo",
        "collection": COLLECTION,
        "editions": EDITIONS,
        "resolution_m": 0.5,
    }
}
SUN = {
    "azimuth_grid_deg": 184.67,
    "elevation_deg": 50.1,
    "note": "test flight sun",
}
THRESHOLD_M = 0.05


def _sha256(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _canonical_sha256(obj: object) -> str:
    text = json.dumps(obj, sort_keys=True, separators=(",", ":"), ensure_ascii=False)
    return _sha256(text.encode("utf-8"))


def _make_shadows_config(sun: dict = SUN, threshold_m: float = THRESHOLD_M) -> dict:
    return {
        "schema": 1,
        "cell_m": 0.5,
        "march_cell_m": 1,
        "sun": dict(sun),
        "threshold_m": threshold_m,
    }


def _write_surface_tile(
    raw_dir: Path, tile: str, values: np.ndarray, edition: str = "2021"
) -> dict:
    """Write a 2000 x 2000 float32 GeoTIFF for `tile` and return its lock/provenance metadata."""
    assert values.shape == (2000, 2000) and values.dtype == np.float32
    e_min, _, _, n_max = tile_box(tile)
    file_name = f"swisssurface3d-raster_{edition}_{tile}_0.5_2056_5728.tif"
    path = raw_dir / file_name
    profile = {
        "driver": "GTiff",
        "dtype": "float32",
        "width": 2000,
        "height": 2000,
        "count": 1,
        "crs": "EPSG:2056",
        "transform": from_origin(e_min, n_max, 0.5, 0.5),
        "nodata": -9999.0,
        "compress": "deflate",
    }
    with rasterio.open(path, "w", **profile) as ds:
        ds.write(values, 1)
    raw = path.read_bytes()
    return {
        "edition": edition,
        "file": file_name,
        "item": f"swisssurface3d-raster_{edition}_{tile}",
        "sha256": _sha256(raw),
        "size_bytes": len(raw),
        "tile": tile,
        "url": f"https://data.geo.admin.ch/{COLLECTION}/{file_name}",
    }


def _setup_case(
    tmp_path: Path,
    tile_arrays: dict[str, np.ndarray],
    *,
    absent: list[str] | None = None,
    editions: dict[str, str] | None = None,
) -> tuple[Path, Path, dict]:
    """Create raw GeoTIFFs, provenance.json, and a lock dict under `tmp_path`."""
    raw_root = tmp_path / "raw"
    raw_dir = raw_root / "swisssurface3d" / "2021-2022"
    raw_dir.mkdir(parents=True, exist_ok=True)
    source_root = tmp_path / "source"
    provenance_items = []
    lock_tiles = {}
    for tile in sorted(tile_arrays):
        edition = (editions or {}).get(tile, "2021")
        meta = _write_surface_tile(raw_dir, tile, tile_arrays[tile], edition=edition)
        provenance_items.append(meta)
        lock_tiles[tile] = {
            "edition": meta["edition"],
            "file": meta["file"],
            "sha256": meta["sha256"],
        }
    provenance: dict = {
        "attribution": "© swisstopo",
        "collection": COLLECTION,
        "dataset": "swisssurface3d",
        "editions": EDITIONS,
        "resolution_m": 0.5,
        "schema": 1,
        "tiles": provenance_items,
    }
    entry: dict = {
        "collection": COLLECTION,
        "resolution_m": 0.5,
        "tiles": lock_tiles,
    }
    if absent:
        sorted_absent = sorted(absent)
        provenance["absent"] = sorted_absent
        entry["absent"] = sorted_absent
    (raw_dir / "provenance.json").write_text(json.dumps(provenance, indent=2), encoding="utf-8")
    lock = {"schema": 1, "datasets": {"swisssurface3d": entry}}
    return raw_root, source_root, lock


def _synthetic_3x3_surfaces(seed: int = 42) -> dict[str, np.ndarray]:
    """Build a 3 x 3 grid of 2000 x 2000 surfaces with slopes, seam ridges, and canopy spikes."""
    rng = np.random.default_rng(seed)
    full = np.full((6000, 6000), 1600.0, dtype=np.float32)
    # Smooth mountain slope rising south-eastward + sinusoidal ridge crossing tile borders.
    yy = np.linspace(0.0, 1.0, 6000, dtype=np.float32)[:, None]
    xx = np.linspace(0.0, 1.0, 6000, dtype=np.float32)[None, :]
    full += 120.0 * yy + 45.0 * np.sin(8.0 * xx) * np.cos(6.0 * yy)
    # Sharp ridge straddling the southern border of center tile 2623-1095 (row 4000).
    full[3996:4016, 1800:4200] += 38.0
    # Tall wall straddling the eastern border of center tile (col 4000).
    full[2400:2600, 3994:4008] += 25.0
    # Scattered tree canopy spikes across interiors and borders.
    for _ in range(80):
        r = int(rng.integers(20, 5980))
        c = int(rng.integers(20, 5980))
        h = float(rng.uniform(6.0, 28.0))
        full[r - 4 : r + 4, c - 4 : c + 4] += np.float32(h)

    tiles = {}
    for ei, e_km in enumerate((2622, 2623, 2624)):
        for ni, n_km in enumerate((1096, 1095, 1094)):
            tiles[f"{e_km}-{n_km}"] = np.ascontiguousarray(
                full[ni * 2000 : (ni + 1) * 2000, ei * 2000 : (ei + 1) * 2000]
            )
    return tiles


# ----------------------------------------------------------------- exact parity with shadows.py


@pytest.mark.parametrize(
    "sun",
    [
        (184.67, 50.1, 0.05),
        (175.33, 50.1, 0.05),
        (4.67, 50.1, 0.05),
        (95.0, 30.0, 0.05),
        (271.3, 20.0, 0.0),
        (180.0, 50.1, 0.05),
        (90.0, 50.1, 0.05),
    ],
)
def test_capture_mask_with_halo_matches_shadows_capture_mask_bit_for_bit(sun):
    """Interior and border slices of `capture_mask_with_halo` match `shadows.capture_mask`."""
    rng = np.random.default_rng(7)
    surface = (1600.0 + rng.random((48, 64)) * 4.0).astype(np.float32)
    surface[30:36, 20:32] += np.float32(18.0)
    surface[10:14, 42:50] += np.float32(12.0)

    expected = capture_mask(surface, *sun)
    heights = shadows_module.cell_heights(surface)
    valid = np.ones(heights.shape, dtype=bool)

    for r_sl, c_sl in [
        (slice(6, 18), slice(8, 24)),
        (slice(0, 12), slice(0, 16)),
        (slice(12, 24), slice(16, 32)),
        (slice(0, 24), slice(0, 32)),
    ]:
        got = capture_mask_with_halo(heights, valid, r_sl, c_sl, *sun)
        exp_sl = expected[
            2 * r_sl.start : 2 * r_sl.stop,
            2 * c_sl.start : 2 * c_sl.stop,
        ]
        assert np.array_equal(got, exp_sl), (sun, r_sl, c_sl)


def test_exact_parity_with_shadows_on_3x3_grid(tmp_path: Path):
    """Every tile (especially interior `2623-1095`) matches `shadows.capture_mask` pixel-for-pixel."""
    tile_arrays = _synthetic_3x3_surfaces()
    editions = {t: ("2022" if i % 2 else "2021") for i, t in enumerate(sorted(tile_arrays))}
    raw_root, source_root, lock = _setup_case(tmp_path, tile_arrays, editions=editions)
    cfg = _make_shadows_config()

    # Build full 6000 x 6000 mosaic and run shadows.capture_mask directly as ground truth.
    mosaic = np.zeros((6000, 6000), dtype=np.float32)
    for ei, e_km in enumerate((2622, 2623, 2624)):
        for ni, n_km in enumerate((1096, 1095, 1094)):
            mosaic[ni * 2000 : (ni + 1) * 2000, ei * 2000 : (ei + 1) * 2000] = tile_arrays[
                f"{e_km}-{n_km}"
            ]
    expected_full = capture_mask(mosaic, SUN["azimuth_grid_deg"], SUN["elevation_deg"], THRESHOLD_M)

    sidecars = build_source_shadows(
        DATASETS,
        lock,
        raw_root,
        source_root,
        shadows_config=cfg,
        workers=2,
    )
    assert [s["tile"] for s in sidecars] == sorted(tile_arrays)

    for ei, e_km in enumerate((2622, 2623, 2624)):
        for ni, n_km in enumerate((1096, 1095, 1094)):
            tile = f"{e_km}-{n_km}"
            mask, meta = read_source_shadow_tile(source_root, tile)
            expected_tile = expected_full[ni * 2000 : (ni + 1) * 2000, ei * 2000 : (ei + 1) * 2000]
            assert mask.dtype == np.uint8 and mask.shape == (2000, 2000)
            assert np.array_equal(mask, expected_tile), f"mismatch on tile {tile}"
            assert set(meta) == BLOCK_KEYS
            assert meta["source"] == "swisssurface3d"
            assert meta["cell_m"] == 0.5
            assert meta["format"] == "png-l8"
            assert meta["columns"] == 2000 and meta["rows"] == 2000
            assert meta["entry_sha256"] == _canonical_sha256(lock["datasets"]["swisssurface3d"])

    # Center tile must have both 0 and 255 pixels so parity is non-vacuous.
    center_mask, _ = read_source_shadow_tile(source_root, "2623-1095")
    assert (center_mask == 255).any() and (center_mask == 0).any()


def test_parity_with_shadows_build_shadows_step(tmp_path: Path):
    """A 2x2 synthetic world built by `shadows.build_shadows` matches `source_shadows` byte-for-byte."""
    rng = np.random.default_rng(11)
    tile_arrays = {}
    for e_km in (2650, 2651):
        for n_km in (1149, 1150):
            arr = np.full((2000, 2000), 1600.0, dtype=np.float32)
            arr[1000:1040, 900:1100] += np.float32(25.0)
            arr += rng.uniform(0.0, 1.5, size=(2000, 2000)).astype(np.float32)
            tile_arrays[f"{e_km}-{n_km}"] = arr

    raw_root, source_root, lock = _setup_case(tmp_path, tile_arrays)
    world_data = {
        "schema": 1,
        "crs": {"horizontal": "EPSG:2056", "vertical": "EPSG:5728"},
        "origin_lv95": {"e": 2650000.0, "n": 1149000.0},
        "height_offset_m": 0.0,
        "axes": {"x": "+e", "y": "+h", "z": "-n"},
        "areas": {
            "patch": {
                "e_min": 2650000.0,
                "e_max": 2652000.0,
                "n_min": 1149000.0,
                "n_max": 1151000.0,
            }
        },
    }
    world_path = tmp_path / "world.json"
    world_path.write_text(json.dumps(world_data, indent=2), encoding="utf-8")
    world = load_world(world_path)

    # Assemble 4000 x 4000 ground truth via shadows.capture_mask + shadows.png_mask.
    mosaic = np.zeros((4000, 4000), dtype=np.float32)
    mosaic[0:2000, 0:2000] = tile_arrays["2650-1150"]
    mosaic[0:2000, 2000:4000] = tile_arrays["2651-1150"]
    mosaic[2000:4000, 0:2000] = tile_arrays["2650-1149"]
    mosaic[2000:4000, 2000:4000] = tile_arrays["2651-1149"]
    full_mask = capture_mask(mosaic, SUN["azimuth_grid_deg"], SUN["elevation_deg"], THRESHOLD_M)
    full_png = png_mask(full_mask)

    shadows_cfg = _make_shadows_config()
    shadows_cfg["areas"] = {
        "patch": {
            "computed_for": {
                "inputs_sha256": _canonical_sha256(lock["datasets"]["swisssurface3d"]),
                "world_sha256": _sha256(world_path.read_bytes()),
            },
            "expected_pixels_sha256": _sha256(full_mask.tobytes()),
            "expected_png_sha256": _sha256(full_png),
        }
    }
    step_out = tmp_path / "step_out"
    shadows_module.build_shadows(world, DATASETS, lock, shadows_cfg, raw_root, step_out)
    step_pixels = read_png_l8((step_out / "shadows" / "patch.png").read_bytes())

    build_source_shadows(
        DATASETS,
        lock,
        raw_root,
        source_root,
        shadows_config=shadows_cfg,
        world=world,
        workers=1,
    )
    for ei, e_km in enumerate((2650, 2651)):
        for ni, n_km in enumerate((1150, 1149)):
            tile = f"{e_km}-{n_km}"
            tile_mask, meta = read_source_shadow_tile(source_root, tile)
            assert meta["world_sha256"] == _sha256(world_path.read_bytes())
            assert np.array_equal(
                tile_mask,
                step_pixels[ni * 2000 : (ni + 1) * 2000, ei * 2000 : (ei + 1) * 2000],
            )


# ----------------------------------------------------------------- cross-border southern caster


def test_cross_border_southern_caster_casts_into_flat_northern_tile(tmp_path: Path):
    """A tall ridge 1-2 km south casts shadows across tile borders into a flat northern tile."""
    flat = np.full((2000, 2000), 1600.0, dtype=np.float32)
    mid_flat = np.full((2000, 2000), 1600.0, dtype=np.float32)
    # Place a 180 m ridge near the north edge of 2623-1095 (casts ~150 m north into 2623-1096).
    mid_flat[20:40, 400:1600] = np.float32(1780.0)
    # Also place a 2000 m peak in 2623-1094 (2 km south of 2623-1096: 2000 / tan(50.1) = 1672 m).
    # Wait: 2000 m height above 1600 m casts ~1672 m north from row 100 of 1094 -> reaches 1095;
    # a 3000 m ridge in 2623-1094 (row 100 = 1050 m south of 1096) casts 2508 m -> reaches 1096!
    far_south = np.full((2000, 2000), 1600.0, dtype=np.float32)
    far_south[100:120, 1200:1400] = np.float32(4600.0)

    tile_arrays = {
        "2623-1096": flat,
        "2623-1095": mid_flat,
        "2623-1094": far_south,
        "2622-1096": np.full((2000, 2000), 1600.0, dtype=np.float32),
        "2622-1095": np.full((2000, 2000), 1600.0, dtype=np.float32),
        "2622-1094": np.full((2000, 2000), 1600.0, dtype=np.float32),
    }
    raw_root, source_root, lock = _setup_case(tmp_path, tile_arrays)
    cfg = _make_shadows_config()

    # Build only the target northern tile 2623-1096 while keeping all 6 tiles in the lock halo.
    sidecars = build_source_shadows(
        DATASETS,
        lock,
        raw_root,
        source_root,
        shadows_config=cfg,
        tiles=["2623-1096"],
        workers=1,
    )
    assert len(sidecars) == 1
    mask, meta = read_source_shadow_tile(source_root, "2623-1096")
    assert "2623-1095" in meta["halo_tiles"] and "2623-1094" in meta["halo_tiles"]

    # Southern edge of 2623-1096 receives cast shadow from 2623-1095's ridge (cols 400..1600).
    assert (mask[1900:1999, 600:1400] == 255).any()
    # Farther north inside 2623-1096 (around rows 500..1000, leaning slightly east of 1200..1400)
    # receives cast shadow from the 4600 m peak in 2623-1094 across two tile borders!
    assert (mask[300:1200, 1300:1600] == 255).any()

    # Control: without southern neighbors in the lock, the flat tile has zero shadows.
    iso_raw, iso_src, iso_lock = _setup_case(tmp_path / "iso", {"2623-1096": flat})
    build_source_shadows(DATASETS, iso_lock, iso_raw, iso_src, shadows_config=cfg, workers=1)
    iso_mask, _ = read_source_shadow_tile(iso_src, "2623-1096")
    assert (iso_mask == 0).all()


# ----------------------------------------------------------------- absent tiles & border neighbors


def test_absent_tile_writes_deterministic_all_zero_mask(tmp_path: Path):
    """Absent (Italian) tiles emit all-zero 2000 x 2000 PNG-L8 with `source: 'absent'`."""
    swiss_tile = np.full((2000, 2000), 1800.0, dtype=np.float32)
    # Tall southern ridge inside Swiss tile facing north (casts shadow + own shadow northward).
    swiss_tile[1900:2000, :] = np.float32(2200.0)
    # Also test a concave Swiss/Italian border: 2619-1086 (east) and 2619-1085 (SE) are present,
    # while 2618-1085 (directly south of 2618-1086) is absent -> mosaic has a NaN hole.
    east_tile = np.full((2000, 2000), 1800.0, dtype=np.float32)
    se_tile = np.full((2000, 2000), 1800.0, dtype=np.float32)
    se_tile[0:100, 0:400] = np.float32(2100.0)
    raw_root, source_root, lock = _setup_case(
        tmp_path,
        {"2618-1086": swiss_tile, "2619-1086": east_tile, "2619-1085": se_tile},
        absent=["2618-1085", "2617-1085"],
    )
    cfg = _make_shadows_config()

    sidecars = build_source_shadows(
        DATASETS, lock, raw_root, source_root, shadows_config=cfg, workers=2
    )
    by_tile = {s["tile"]: s for s in sidecars}
    assert set(by_tile) == {"2617-1085", "2618-1085", "2618-1086", "2619-1085", "2619-1086"}

    for absent_tile in ("2617-1085", "2618-1085"):
        mask, meta = read_source_shadow_tile(source_root, absent_tile)
        assert mask.shape == (2000, 2000) and mask.dtype == np.uint8
        assert (mask == 0).all()
        assert meta["source"] == "absent"
        assert meta["halo_tiles"] == []
        assert meta["pixels_sha256"] == _sha256(np.zeros((2000, 2000), dtype=np.uint8).tobytes())

    swiss_mask, swiss_meta = read_source_shadow_tile(source_root, "2618-1086")
    assert swiss_meta["source"] == "swisssurface3d"
    assert swiss_meta["halo_tiles"] == ["2618-1086", "2619-1085", "2619-1086"]
    # Shadow north of the 2200 m ridge, and edge next to absent 2618-1085 stays clean (0/255).
    assert (swiss_mask[1500:1900, 500:1500] == 255).any()
    assert np.isin(swiss_mask, (0, 255)).all()


def test_pure_absent_lock_requires_no_tifs(tmp_path: Path):
    """A lock with only `absent` tiles writes deterministic all-zero masks cleanly."""
    raw_root = tmp_path / "raw"
    (raw_root / "swisssurface3d" / "2021-2022").mkdir(parents=True)
    source_root = tmp_path / "source"
    lock = {
        "schema": 1,
        "datasets": {
            "swisssurface3d": {
                "collection": COLLECTION,
                "resolution_m": 0.5,
                "tiles": {},
                "absent": ["2610-1083"],
            }
        },
    }
    sidecars = build_source_shadows(
        DATASETS, lock, raw_root, source_root, shadows_config=_make_shadows_config(), workers=1
    )
    assert len(sidecars) == 1
    mask, meta = read_source_shadow_tile(source_root, "2610-1083")
    assert (mask == 0).all() and meta["source"] == "absent"


# ----------------------------------------------------------------- determinism, skip, corridor, errors


def test_determinism_and_skip_if_up_to_date(tmp_path: Path, monkeypatch):
    """`workers=1` and `workers=2` write identical PNG/JSON bytes; repeat run skips recompute."""
    tile_arrays = _synthetic_3x3_surfaces(seed=99)
    # Use a 2 x 2 subset for fast determinism + multiprocess check.
    subset = {t: tile_arrays[t] for t in ("2622-1094", "2622-1095", "2623-1094", "2623-1095")}
    raw_root, src1, lock = _setup_case(tmp_path / "one", subset, absent=["2621-1094"])
    src2 = tmp_path / "two"
    cfg = _make_shadows_config()

    build_source_shadows(DATASETS, lock, raw_root, src1, shadows_config=cfg, workers=1)
    build_source_shadows(DATASETS, lock, raw_root, src2, shadows_config=cfg, workers=2)

    for tile in (*subset, "2621-1094"):
        assert (src1 / "shadows" / f"{tile}.png").read_bytes() == (
            src2 / "shadows" / f"{tile}.png"
        ).read_bytes()
        assert (src1 / "shadows" / f"{tile}.json").read_bytes() == (
            src2 / "shadows" / f"{tile}.json"
        ).read_bytes()

    # Second call with force=False must skip building completely.
    def fail_if_called(*args, **kwargs):
        raise AssertionError("should have skipped up-to-date tiles")

    monkeypatch.setattr(source_shadows, "_build_tile_from_cache", fail_if_called)
    monkeypatch.setattr(source_shadows, "_worker_batch", fail_if_called)
    again = build_source_shadows(DATASETS, lock, raw_root, src1, shadows_config=cfg, workers=1)
    assert len(again) == 5

    # Modifying a PNG invalidates only that tile.
    (src1 / "shadows" / "2621-1094.png").write_bytes(b"corrupt")
    repaired = build_source_shadows(DATASETS, lock, raw_root, src1, shadows_config=cfg, workers=1)
    assert len(repaired) == 5
    mask, _ = read_source_shadow_tile(src1, "2621-1094")
    assert (mask == 0).all()


def test_corridor_tiles_prunes_low_or_off_ray_tiles():
    """`corridor_tiles` keeps 3x3 neighbours and tall in-ray casters, pruning low or off-ray tiles."""
    available = [
        "2623-1096",  # target
        "2623-1095",  # immediate south neighbour
        "2623-1094",  # 2 km south, low -> pruned
        "2623-1093",  # 3 km south, very tall -> kept
        "2625-1093",  # 2 km east, 3 km south -> off SSW ray -> pruned
        "2623-1098",  # 2 km north -> opposite to sun -> pruned
    ]
    bounds = {
        "2623-1096": (1600.0, 1650.0),
        "2623-1095": (1600.0, 1650.0),
        "2623-1094": (1600.0, 1700.0),
        "2623-1093": (1600.0, 4800.0),
        "2625-1093": (1600.0, 4800.0),
        "2623-1098": (1600.0, 4800.0),
    }
    kept = corridor_tiles("2623-1096", available, 184.67, 50.1, 0.05, bounds)
    assert kept == ["2623-1093", "2623-1095", "2623-1096"]


def test_default_shadows_config_matches_repo_config():
    """Repo `config/shadows.json` loads and validates cleanly under `source_shadows`."""
    cfg = load_shadows_config()
    assert cfg["sun"]["elevation_deg"] == 50.1
    assert cfg["threshold_m"] == 0.05


def test_error_refusals(tmp_path: Path):
    """Missing files, bad checksums, unknown tiles, bad workers, and bad world axes fail clearly."""
    arr = np.full((2000, 2000), 1600.0, dtype=np.float32)
    raw_root, source_root, lock = _setup_case(tmp_path, {"2623-1095": arr})
    cfg = _make_shadows_config()

    with pytest.raises(ShadowsError, match="workers must be a positive integer"):
        build_source_shadows(DATASETS, lock, raw_root, source_root, shadows_config=cfg, workers=0)

    with pytest.raises(ShadowsError, match="not present in the lock"):
        build_source_shadows(
            DATASETS, lock, raw_root, source_root, shadows_config=cfg, tiles=["2623-1099"]
        )

    # Corrupt tile on disk triggers ShadowsError naming download surface.
    tif_path = (
        raw_root
        / "swisssurface3d"
        / "2021-2022"
        / lock["datasets"]["swisssurface3d"]["tiles"]["2623-1095"]["file"]
    )
    tif_path.write_bytes(b"not a tiff")
    with pytest.raises(ShadowsError, match="download surface"):
        build_source_shadows(DATASETS, lock, raw_root, source_root, shadows_config=cfg, workers=1)

    # Missing file triggers ShadowsError naming download surface.
    tif_path.unlink()
    with pytest.raises(ShadowsError, match="download surface"):
        build_source_shadows(DATASETS, lock, raw_root, source_root, shadows_config=cfg, workers=1)

    # Missing provenance.json triggers ShadowsError naming download surface.
    (raw_root / "swisssurface3d" / "2021-2022" / "provenance.json").unlink()
    with pytest.raises(ShadowsError, match="download surface"):
        build_source_shadows(DATASETS, lock, raw_root, source_root, shadows_config=cfg, workers=1)


def test_swisssurface3d_border_nodata_propagates_nan_cleanly_and_records_count(tmp_path: Path):
    """Border nodata pixels emit 0 shadow, cast no shadow, emit no NaN warnings, and record count."""
    north_tile = np.full((2000, 2000), 1800.0, dtype=np.float32)
    # Ridge in south of 2623-1095 casts shadow northward into rows ~1200..1800.
    north_tile[1800:1840, 400:1600] = np.float32(2100.0)
    # Border nodata (like real Zermatt border tiles) + nodata inside shadowed region at (1600, 800).
    north_tile[1999, 0] = np.float32(-9999.0)
    north_tile[1999, 1999] = np.float32(np.nan)
    north_tile[1600, 800] = np.float32(-9999.0)

    # Southern tile with a nodata pixel and a tall peak in the far south.
    south_tile = np.full((2000, 2000), 1800.0, dtype=np.float32)
    south_tile[1999, 0] = np.float32(-9999.0)
    far_south = np.full((2000, 2000), 1800.0, dtype=np.float32)
    far_south[100:120, 1200:1400] = np.float32(4800.0)

    raw_root, src_seq, lock = _setup_case(
        tmp_path / "seq",
        {"2623-1095": north_tile, "2623-1094": south_tile, "2623-1093": far_south},
    )
    src_par = tmp_path / "par"
    cfg = _make_shadows_config()

    with warnings.catch_warnings():
        warnings.simplefilter("error", RuntimeWarning)
        build_source_shadows(DATASETS, lock, raw_root, src_seq, shadows_config=cfg, workers=1)
        build_source_shadows(DATASETS, lock, raw_root, src_par, shadows_config=cfg, workers=2)

    for tile in ("2623-1095", "2623-1094", "2623-1093"):
        assert (src_seq / "shadows" / f"{tile}.png").read_bytes() == (
            src_par / "shadows" / f"{tile}.png"
        ).read_bytes()
        assert (src_seq / "shadows" / f"{tile}.json").read_bytes() == (
            src_par / "shadows" / f"{tile}.json"
        ).read_bytes()

    mask, meta = read_source_shadow_tile(src_seq, "2623-1095")
    assert set(meta) == BLOCK_KEYS | OPTIONAL_BLOCK_KEYS
    assert meta["nodata_pixels"] == 3
    assert "2623-1093" in meta["halo_tiles"]  # nodata did not corrupt tile_bounds
    assert np.isin(mask, (0, 255)).all()
    assert mask[1999, 0] == 0
    assert mask[1999, 1999] == 0
    # Shadowed region around (1600, 800) has 255 nearby, while the nodata 1m cell itself is 0.
    assert (mask[1580:1620, 780:820] == 255).any()
    assert np.all(mask[1600:1602, 800:802] == 0)

    clean_mask, clean_meta = read_source_shadow_tile(src_seq, "2623-1093")
    assert set(clean_meta) == BLOCK_KEYS
    assert "nodata_pixels" not in clean_meta
    assert np.isin(clean_mask, (0, 255)).all()

    # Re-run skips cleanly with nodata_pixels present in sidecar.
    again = build_source_shadows(DATASETS, lock, raw_root, src_seq, shadows_config=cfg, workers=1)
    assert len(again) == 3


def test_all_nan_tile_bounds_and_mask_degenerate_edge(tmp_path: Path):
    """An all-NaN degenerate tile produces finite-safe bounds and an all-zero mask without warnings."""
    all_nan = np.full((1000, 1000), np.nan, dtype=np.float32)
    assert _cells_bounds(all_nan) == (math.inf, -math.inf)

    bad_tile = np.full((2000, 2000), -9999.0, dtype=np.float32)
    clean_tile = np.full((2000, 2000), 1800.0, dtype=np.float32)
    raw_root, source_root, lock = _setup_case(
        tmp_path, {"2623-1095": bad_tile, "2624-1095": clean_tile}
    )
    cfg = _make_shadows_config()

    with warnings.catch_warnings():
        warnings.simplefilter("error", RuntimeWarning)
        build_source_shadows(DATASETS, lock, raw_root, source_root, shadows_config=cfg, workers=2)

    bad_mask, bad_meta = read_source_shadow_tile(source_root, "2623-1095")
    assert (bad_mask == 0).all()
    assert bad_meta["nodata_pixels"] == 4_000_000
    clean_mask, clean_meta = read_source_shadow_tile(source_root, "2624-1095")
    assert (clean_mask == 0).all()
    assert "nodata_pixels" not in clean_meta
