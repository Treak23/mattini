"""Unit and integration tests for `mattini.source_terrain`."""

import hashlib
import json
from pathlib import Path

import numpy as np
import pytest
import rasterio
from computed_for import recorded
from rasterio.transform import Affine
from synthetic_regio import member_name, xyz_text, xyz_zip, zip_name

from mattini.datasets import load_datasets
from mattini.source_terrain import (
    EXPECTED_F32_BYTES,
    SIDECAR_KEYS,
    SOURCE_ALTI,
    SOURCE_REGIO,
    VERTEX_GRID_SIZE,
    SourceTerrainError,
    build_source_terrain,
)
from mattini.terrain import build_terrain
from mattini.world import load_world

REPO = Path(__file__).resolve().parents[2]
ALTI_EDITION = "2024"
REGIO_EDITION = "2026-06"


def _write_geotiff(
    path: Path,
    data: np.ndarray,
    west: float,
    north: float,
    *,
    crs: str = "EPSG:2056",
    nodata: float | None = -9999.0,
) -> str:
    path.parent.mkdir(parents=True, exist_ok=True)
    profile = {
        "driver": "GTiff",
        "dtype": "float32",
        "width": data.shape[1],
        "height": data.shape[0],
        "count": 1,
        "crs": crs,
        "transform": Affine(0.5, 0.0, west, 0.0, -0.5, north),
        "compress": "deflate",
    }
    if nodata is not None:
        profile["nodata"] = nodata
    with rasterio.open(path, "w", **profile) as ds:
        ds.write(data.astype(np.float32), 1)
    return hashlib.sha256(path.read_bytes()).hexdigest()


def _write_world(
    path: Path,
    areas: dict[str, dict[str, float]],
    *,
    origin_e: float = 2623000.0,
    origin_n: float = 1095000.0,
    height_offset_m: float = 0.0,
    axes: dict[str, str] | None = None,
) -> Path:
    data = {
        "schema": 1,
        "crs": {"horizontal": "EPSG:2056", "vertical": "EPSG:5728"},
        "origin_lv95": {"e": origin_e, "n": origin_n},
        "height_offset_m": height_offset_m,
        "axes": axes or {"x": "+e", "y": "+h", "z": "-n"},
        "areas": areas,
    }
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(data, indent=2), encoding="utf-8")
    return path


def _write_alti_provenance(
    raw_dir: Path,
    datasets: dict,
    tiles: dict[str, dict],
    *,
    absent: list[str] | None = None,
) -> None:
    cfg = datasets["swissalti3d"]
    provenance: dict = {
        "attribution": cfg["attribution"],
        "collection": cfg["collection"],
        "dataset": "swissalti3d",
        "edition": cfg["edition"],
        "resolution_m": cfg["resolution_m"],
        "schema": 1,
        "tiles": [
            {"file": meta["file"], "sha256": meta["sha256"], "tile": tile}
            for tile, meta in sorted(tiles.items())
        ],
    }
    if absent is not None:
        provenance["absent"] = sorted(absent)
    raw_dir.mkdir(parents=True, exist_ok=True)
    (raw_dir / "provenance.json").write_text(
        json.dumps(provenance, indent=2, sort_keys=True) + "\n", encoding="utf-8"
    )


def _write_regio_tile(
    raw_dir: Path, rtile: str, points: list[tuple[int, int, int]]
) -> tuple[str, str]:
    name = zip_name(rtile)
    data = xyz_zip(member_name(rtile), xyz_text(points), deflated=False)
    raw_dir.mkdir(parents=True, exist_ok=True)
    (raw_dir / name).write_bytes(data)
    return name, hashlib.sha256(data).hexdigest()


def _write_regio_provenance(raw_dir: Path, datasets: dict, tiles: dict[str, dict]) -> None:
    cfg = datasets["swissaltiregio"]
    provenance = {
        "attribution": cfg["attribution"],
        "collection": cfg["collection"],
        "dataset": "swissaltiregio",
        "edition": cfg["edition"],
        "resolution_m": cfg["resolution_m"],
        "schema": 1,
        "tiles": [
            {"file": meta["file"], "sha256": meta["sha256"], "tile": tile}
            for tile, meta in sorted(tiles.items())
        ],
    }
    (raw_dir / "provenance.json").write_text(
        json.dumps(provenance, indent=2, sort_keys=True) + "\n", encoding="utf-8"
    )


def _make_synthetic_tile_pixels(e_km: int, n_km: int) -> np.ndarray:
    rows, cols = np.mgrid[0:2000, 0:2000]
    base = 1500.0 + 17.5 * (e_km - 2623) - 11.25 * (n_km - 1095)
    return (base + 0.03125 * cols - 0.015625 * rows + 0.25 * ((rows + cols) % 3)).astype(np.float32)


def _setup_2x2_village(tmp_path: Path, *, height_offset_m: float = 1000.0) -> dict:
    datasets = load_datasets()
    world_path = _write_world(
        tmp_path / "config" / "world.json",
        {
            "village": {
                "e_min": 2623000.0,
                "e_max": 2625000.0,
                "n_min": 1095000.0,
                "n_max": 1097000.0,
            }
        },
        height_offset_m=height_offset_m,
    )
    raw_root = tmp_path / "raw"
    alti_dir = raw_root / "swissalti3d" / ALTI_EDITION
    tiles_meta: dict[str, dict] = {}
    for e_km in (2623, 2624):
        for n_km in (1095, 1096):
            tile = f"{e_km}-{n_km}"
            name = f"swissalti3d_{ALTI_EDITION}_{tile}_0.5_2056_5728.tif"
            sha = _write_geotiff(
                alti_dir / name,
                _make_synthetic_tile_pixels(e_km, n_km),
                west=float(e_km * 1000),
                north=float((n_km + 1) * 1000),
            )
            tiles_meta[tile] = {"file": name, "sha256": sha}
    _write_alti_provenance(alti_dir, datasets, tiles_meta)
    lock = {
        "schema": 1,
        "datasets": {
            "swissalti3d": {
                "collection": datasets["swissalti3d"]["collection"],
                "edition": ALTI_EDITION,
                "resolution_m": 0.5,
                "tiles": tiles_meta,
            }
        },
    }
    return {
        "world": load_world(world_path),
        "world_path": world_path,
        "datasets": datasets,
        "lock": lock,
        "raw_root": raw_root,
        "alti_dir": alti_dir,
        "source_root": tmp_path / "source",
        "out_dir": tmp_path / "generated",
    }


def _stitch_2x2_tiles(source_root: Path, e0: int, n0: int) -> np.ndarray:
    """Stitch a 2x2 grid of 2001 x 2001 source terrain tiles into a 4001 x 4001 grid."""
    stitched = np.zeros((4001, 4001), dtype=np.float32)
    for e_km in (e0, e0 + 1):
        for n_km in (n0, n0 + 1):
            arr = np.fromfile(source_root / "terrain" / f"{e_km}-{n_km}.f32", dtype="<f4").reshape(
                VERTEX_GRID_SIZE, VERTEX_GRID_SIZE
            )
            r0 = (n0 + 1 - n_km) * 2000
            c0 = (e_km - e0) * 2000
            stitched[r0 : r0 + VERTEX_GRID_SIZE, c0 : c0 + VERTEX_GRID_SIZE] = arr
    return stitched


def test_2x2_village_matches_terrain_py_byte_for_byte(tmp_path: Path):
    case = _setup_2x2_village(tmp_path, height_offset_m=-12.25)

    # First compute expected sha256 via terrain.resample reference on 2x2 mosaic,
    # then run build_terrain and compare with stitched build_source_terrain outputs.
    mosaic = np.zeros((4000, 4000), dtype=np.float32)
    for e_km in (2623, 2624):
        for n_km in (1095, 1096):
            r0 = (1096 - n_km) * 2000
            c0 = (e_km - 2623) * 2000
            mosaic[r0 : r0 + 2000, c0 : c0 + 2000] = _make_synthetic_tile_pixels(e_km, n_km)

    from mattini.terrain import resample

    expected_heights = resample(mosaic, (2623000.0, 2625000.0, 1095000.0, 1097000.0), 0.5, -12.25)
    expected_sha = hashlib.sha256(expected_heights.astype("<f4").tobytes()).hexdigest()
    terrain_cfg = recorded(
        {
            "schema": 1,
            "areas": {"village": {"expected_sha256": {"0.5": expected_sha}, "spacing_m": 0.5}},
        },
        case["world_path"],
        case["lock"],
        "swissalti3d",
    )
    build_terrain(
        case["world"],
        case["datasets"],
        case["lock"],
        terrain_cfg,
        case["raw_root"],
        case["out_dir"],
    )
    terrain_bytes = (case["out_dir"] / "terrain" / "village.f32").read_bytes()

    result = build_source_terrain(
        case["world"],
        case["datasets"],
        case["lock"],
        case["raw_root"],
        case["source_root"],
        workers=1,
    )
    assert result["built"] == ["2623-1095", "2623-1096", "2624-1095", "2624-1096"]
    assert result["skipped"] == []
    assert len(result["tiles"]) == 4

    terrain_dir = case["source_root"] / "terrain"
    for sidecar in result["tiles"]:
        tile = sidecar["tile"]
        assert set(sidecar) == SIDECAR_KEYS
        assert sidecar["spacing_m"] == 0.5
        assert (sidecar["columns"], sidecar["rows"]) == (2001, 2001)
        assert sidecar["source"] == SOURCE_ALTI
        f32_path = terrain_dir / f"{tile}.f32"
        json_path = terrain_dir / f"{tile}.json"
        assert f32_path.stat().st_size == EXPECTED_F32_BYTES
        assert hashlib.sha256(f32_path.read_bytes()).hexdigest() == sidecar["sha256"]
        assert json.loads(json_path.read_text(encoding="utf-8")) == sidecar

    # Shared borders and central corner must be bit-for-bit identical across adjacent tiles.
    nw = np.fromfile(terrain_dir / "2623-1096.f32", dtype="<f4").reshape(2001, 2001)
    ne = np.fromfile(terrain_dir / "2624-1096.f32", dtype="<f4").reshape(2001, 2001)
    sw = np.fromfile(terrain_dir / "2623-1095.f32", dtype="<f4").reshape(2001, 2001)
    se = np.fromfile(terrain_dir / "2624-1095.f32", dtype="<f4").reshape(2001, 2001)
    assert np.array_equal(nw[:, -1], ne[:, 0])
    assert np.array_equal(sw[:, -1], se[:, 0])
    assert np.array_equal(nw[-1, :], sw[0, :])
    assert np.array_equal(ne[-1, :], se[0, :])
    assert nw[-1, -1] == ne[-1, 0] == sw[0, -1] == se[0, 0]

    stitched = _stitch_2x2_tiles(case["source_root"], 2623, 1095)
    assert stitched.astype("<f4").tobytes() == terrain_bytes


def test_edge_clamping_and_concave_swiss_corner(tmp_path: Path):
    """L-shaped 3 Swiss tiles + 1 absent tile: outer edges clamp, 3-way corner is seam-free."""
    datasets = load_datasets()
    world_path = _write_world(
        tmp_path / "config" / "world.json",
        {
            "village": {
                "e_min": 2623000.0,
                "e_max": 2625000.0,
                "n_min": 1095000.0,
                "n_max": 1097000.0,
            }
        },
        height_offset_m=100.0,
    )
    raw_root = tmp_path / "raw"
    alti_dir = raw_root / "swissalti3d" / ALTI_EDITION
    swiss_tiles = ("2623-1095", "2623-1096", "2624-1095")
    tiles_meta = {}
    pixels = {}
    for tile in swiss_tiles:
        e_km, n_km = (int(v) for v in tile.split("-"))
        arr = _make_synthetic_tile_pixels(e_km, n_km)
        pixels[tile] = arr
        name = f"swissalti3d_{ALTI_EDITION}_{tile}_0.5_2056_5728.tif"
        sha = _write_geotiff(
            alti_dir / name, arr, west=float(e_km * 1000), north=float((n_km + 1) * 1000)
        )
        tiles_meta[tile] = {"file": name, "sha256": sha}
    _write_alti_provenance(alti_dir, datasets, tiles_meta, absent=["2624-1096"])

    lock = {
        "schema": 1,
        "datasets": {
            "swissalti3d": {
                "collection": datasets["swissalti3d"]["collection"],
                "edition": ALTI_EDITION,
                "resolution_m": 0.5,
                "tiles": tiles_meta,
                "absent": ["2624-1096"],
            }
        },
    }
    source_root = tmp_path / "source"
    build_source_terrain(
        load_world(world_path),
        datasets,
        lock,
        raw_root,
        source_root,
        tiles=swiss_tiles,
        workers=1,
    )
    nw = np.fromfile(source_root / "terrain" / "2623-1096.f32", dtype="<f4").reshape(2001, 2001)
    sw = np.fromfile(source_root / "terrain" / "2623-1095.f32", dtype="<f4").reshape(2001, 2001)
    se = np.fromfile(source_root / "terrain" / "2624-1095.f32", dtype="<f4").reshape(2001, 2001)

    # Outer NW corner (no N/W/NW neighbors) equals single corner pixel minus offset.
    assert nw[0, 0] == np.float32(float(pixels["2623-1096"][0, 0]) - 100.0)
    # Outer west edge (no W neighbor) equals 2-pixel mean (clamped).
    expected_west_mid = np.float32(
        (float(pixels["2623-1096"][9, 0]) + float(pixels["2623-1096"][10, 0])) / 2.0 - 100.0
    )
    assert nw[10, 0] == expected_west_mid

    # Concave central corner (2624000, 1096000) meets 3 Swiss tiles and 1 absent tile:
    # all 3 Swiss tiles must produce the exact 3-pixel mean without a seam.
    expected_center = np.float32(
        (
            float(pixels["2623-1096"][-1, -1])
            + float(pixels["2623-1095"][0, -1])
            + float(pixels["2624-1095"][0, 0])
        )
        / 3.0
        - 100.0
    )
    assert nw[-1, -1] == sw[0, -1] == se[0, 0] == expected_center


def _bilinear_surface_cents(x: int, y: int) -> int:
    """Smooth quadratic-and-linear height in whole centimetres."""
    dx = x - 2610000
    dy = y - 1085000
    return round(180050 + 2.3 * dx - 1.7 * dy + 0.0005 * dx * dy)


def test_absent_tiles_bilinear_across_regio_boundary(tmp_path: Path):
    """Absent (Italian) tiles interpolate bilinearly from 10 m swissaltiregio across tile seams."""
    datasets = load_datasets()
    world_path = _write_world(
        tmp_path / "config" / "world.json",
        {
            "village": {
                "e_min": 2614000.0,
                "e_max": 2616000.0,
                "n_min": 1085000.0,
                "n_max": 1086000.0,
            }
        },
        origin_e=2614000.0,
        origin_n=1085000.0,
        height_offset_m=500.0,
    )
    raw_root = tmp_path / "raw"
    regio_dir = raw_root / "swissaltiregio" / REGIO_EDITION

    # Two 10 km regio tiles meeting at E = 2615000:
    # 2605-1084 covers [2605000, 2615000) x [1084000, 1094000)
    # 2615-1084 covers [2615000, 2625000) x [1084000, 1094000)
    regio_meta = {}
    for rtile, e0, n0 in (("2605-1084", 2605000, 1084000), ("2615-1084", 2615000, 1084000)):
        # Only populate the local strip needed around [2613900, 2616100] x [1084900, 1086100]
        # to keep test generation fast while keeping valid cell-centre coordinates.
        pts = [
            (x, y, _bilinear_surface_cents(x, y))
            for x in range(max(e0 + 5, 2613905), min(e0 + 10000, 2616105), 10)
            for y in range(1084905, 1086105, 10)
        ]
        name, sha = _write_regio_tile(regio_dir, rtile, pts)
        regio_meta[rtile] = {"file": name, "sha256": sha}
    _write_regio_provenance(regio_dir, datasets, regio_meta)

    alti_dir = raw_root / "swissalti3d" / ALTI_EDITION
    _write_alti_provenance(alti_dir, datasets, {}, absent=["2614-1085", "2615-1085"])

    lock = {
        "schema": 1,
        "datasets": {
            "swissalti3d": {
                "collection": datasets["swissalti3d"]["collection"],
                "edition": ALTI_EDITION,
                "resolution_m": 0.5,
                "tiles": {},
                "absent": ["2614-1085", "2615-1085"],
            },
            "swissaltiregio": {
                "collection": datasets["swissaltiregio"]["collection"],
                "edition": REGIO_EDITION,
                "resolution_m": 10,
                "tiles": regio_meta,
            },
        },
    }
    source_root = tmp_path / "source"
    res = build_source_terrain(
        load_world(world_path),
        datasets,
        lock,
        raw_root,
        source_root,
        workers=2,
    )
    assert res["built"] == ["2614-1085", "2615-1085"]
    assert all(s["source"] == SOURCE_REGIO for s in res["tiles"])

    west = np.fromfile(source_root / "terrain" / "2614-1085.f32", dtype="<f4").reshape(2001, 2001)
    east = np.fromfile(source_root / "terrain" / "2615-1085.f32", dtype="<f4").reshape(2001, 2001)

    # Shared border E = 2615000 (crossing between 2605-1084 and 2615-1084) must match exactly!
    assert np.array_equal(west[:, -1], east[:, 0])

    # Check exact sample centre inside 2614-1085: vertex (E=2614005, N=1085995) -> row=10, col=10.
    expected_at_sample = np.float32(_bilinear_surface_cents(2614005, 1085995) / 100.0 - 500.0)
    assert west[10, 10] == expected_at_sample

    # Check exact midpoint on shared boundary E=2615000, N=1085500 -> row=1000, col=2000 of west:
    # Surrounded by (2614995, 1085495), (2615005, 1085495), (2614995, 1085505), (2615005, 1085505).
    c00 = _bilinear_surface_cents(2614995, 1085495)
    c10 = _bilinear_surface_cents(2615005, 1085495)
    c01 = _bilinear_surface_cents(2614995, 1085505)
    c11 = _bilinear_surface_cents(2615005, 1085505)
    expected_mid = np.float32((c00 + c10 + c01 + c11) / 400.0 - 500.0)
    assert west[1000, 2000] == expected_mid

    # Check fractional weights at E=2615007.5 (dx=2.5 -> wx0=15, wx1=5), N=1085011.0 (dy=6.0 -> wy0=8, wy1=12)
    # In east tile [2615000, 2616000] x [1085000, 1086000]: col = 15, row = (1086000 - 1085011)*2 = 1978
    # Cell corners: x0=2615005, x1=2615015, y0=1085005, y1=1085015.
    ec00 = _bilinear_surface_cents(2615005, 1085005)
    ec10 = _bilinear_surface_cents(2615015, 1085005)
    ec01 = _bilinear_surface_cents(2615005, 1085015)
    ec11 = _bilinear_surface_cents(2615015, 1085015)
    expected_frac = np.float32(
        (8 * 15 * ec00 + 8 * 5 * ec10 + 12 * 15 * ec01 + 12 * 5 * ec11) / 40000.0 - 500.0
    )
    assert east[1978, 15] == expected_frac


def test_multiprocess_mixed_swiss_and_absent_determinism(tmp_path: Path):
    """workers=1 and workers=2 produce byte-for-byte identical outputs across mixed tiles."""
    case = _setup_2x2_village(tmp_path / "base")
    datasets = case["datasets"]
    regio_dir = case["raw_root"] / "swissaltiregio" / REGIO_EDITION
    regio_meta = {}
    for rtile, e0 in (("2615-1094", 2615000), ("2625-1094", 2625000)):
        pts = [
            (x, y, _bilinear_surface_cents(x, y))
            for x in range(max(e0 + 5, 2624905), min(e0 + 10000, 2626105), 10)
            for y in range(1094905, 1096105, 10)
        ]
        rname, rsha = _write_regio_tile(regio_dir, rtile, pts)
        regio_meta[rtile] = {"file": rname, "sha256": rsha}
    _write_regio_provenance(regio_dir, datasets, regio_meta)

    lock = case["lock"]
    lock["datasets"]["swissalti3d"]["absent"] = ["2625-1095"]
    lock["datasets"]["swissaltiregio"] = {
        "collection": datasets["swissaltiregio"]["collection"],
        "edition": REGIO_EDITION,
        "resolution_m": 10,
        "tiles": regio_meta,
    }
    _write_alti_provenance(
        case["alti_dir"], datasets, lock["datasets"]["swissalti3d"]["tiles"], absent=["2625-1095"]
    )

    root_serial = tmp_path / "out_serial"
    root_parallel = tmp_path / "out_parallel"
    r1 = build_source_terrain(
        case["world"], datasets, lock, case["raw_root"], root_serial, workers=1
    )
    r2 = build_source_terrain(
        case["world"], datasets, lock, case["raw_root"], root_parallel, workers=2
    )
    assert r1 == r2
    for tile in ("2623-1095", "2623-1096", "2624-1095", "2624-1096", "2625-1095"):
        assert (root_serial / "terrain" / f"{tile}.f32").read_bytes() == (
            root_parallel / "terrain" / f"{tile}.f32"
        ).read_bytes()
        assert (root_serial / "terrain" / f"{tile}.json").read_bytes() == (
            root_parallel / "terrain" / f"{tile}.json"
        ).read_bytes()


def test_skip_if_up_to_date_and_invalidation(tmp_path: Path):
    case = _setup_2x2_village(tmp_path)
    # Leave a stale .part file to verify cleanup.
    terrain_dir = case["source_root"] / "terrain"
    terrain_dir.mkdir(parents=True)
    stale_part = terrain_dir / "stale.f32.part"
    stale_part.write_bytes(b"stale")

    first = build_source_terrain(
        case["world"],
        case["datasets"],
        case["lock"],
        case["raw_root"],
        case["source_root"],
        workers=1,
    )
    assert len(first["built"]) == 4
    assert first["skipped"] == []
    assert not stale_part.exists()

    # Second run skips everything without touching raw GeoTIFFs (verify by removing a raw tif!).
    target_tile = "2623-1095"
    tif_path = (
        case["alti_dir"] / case["lock"]["datasets"]["swissalti3d"]["tiles"][target_tile]["file"]
    )
    saved_tif = tif_path.read_bytes()
    tif_path.unlink()

    second = build_source_terrain(
        case["world"],
        case["datasets"],
        case["lock"],
        case["raw_root"],
        case["source_root"],
        workers=1,
    )
    assert second["built"] == []
    assert second["skipped"] == ["2623-1095", "2623-1096", "2624-1095", "2624-1096"]
    assert second["tiles"] == first["tiles"]

    # Restore tif, corrupt one .f32 file -> only that tile is rebuilt.
    tif_path.write_bytes(saved_tif)
    f32_path = terrain_dir / f"{target_tile}.f32"
    f32_path.write_bytes(b"\x00" * 100)
    third = build_source_terrain(
        case["world"],
        case["datasets"],
        case["lock"],
        case["raw_root"],
        case["source_root"],
        workers=1,
    )
    assert third["built"] == [target_tile]
    assert third["skipped"] == ["2623-1096", "2624-1095", "2624-1096"]
    assert third["tiles"] == first["tiles"]

    # Corrupt sidecar json -> only that tile is rebuilt.
    (terrain_dir / "2624-1096.json").write_text("{bad json", encoding="utf-8")
    fourth = build_source_terrain(
        case["world"],
        case["datasets"],
        case["lock"],
        case["raw_root"],
        case["source_root"],
        workers=1,
    )
    assert fourth["built"] == ["2624-1096"]
    assert fourth["skipped"] == ["2623-1095", "2623-1096", "2624-1095"]

    # Changing world height_offset_m changes world_sha256 -> all tiles rebuild.
    new_world_path = _write_world(
        case["world_path"],
        {
            "village": {
                "e_min": 2623000.0,
                "e_max": 2625000.0,
                "n_min": 1095000.0,
                "n_max": 1097000.0,
            }
        },
        height_offset_m=500.0,
    )
    fifth = build_source_terrain(
        load_world(new_world_path),
        case["datasets"],
        case["lock"],
        case["raw_root"],
        case["source_root"],
        workers=1,
    )
    assert len(fifth["built"]) == 4
    assert fifth["skipped"] == []


def test_subset_tiles_and_area_selection(tmp_path: Path):
    case = _setup_2x2_village(tmp_path)
    # Build only 1 tile via `tiles=`: still uses neighboring Swiss borders from lock!
    sub = build_source_terrain(
        case["world"],
        case["datasets"],
        case["lock"],
        case["raw_root"],
        case["source_root"],
        tiles=["2623-1096"],
        workers=1,
    )
    assert sub["built"] == ["2623-1096"]
    assert not (case["source_root"] / "terrain" / "2624-1096.f32").exists()

    # Empty tiles list is a clean no-op.
    empty = build_source_terrain(
        case["world"],
        case["datasets"],
        case["lock"],
        case["raw_root"],
        case["source_root"],
        tiles=[],
        workers=1,
    )
    assert empty == {"built": [], "skipped": [], "tiles": []}

    # Building by `area="village"` builds the remaining 3 and skips 2623-1096.
    by_area = build_source_terrain(
        case["world"],
        case["datasets"],
        case["lock"],
        case["raw_root"],
        case["source_root"],
        area="village",
        workers=1,
    )
    assert by_area["skipped"] == ["2623-1096"]
    assert by_area["built"] == ["2623-1095", "2624-1095", "2624-1096"]


def test_refusals(tmp_path: Path):
    case = _setup_2x2_village(tmp_path)

    # Non-owner axes refused.
    bad_world_path = _write_world(
        tmp_path / "bad_world.json",
        {
            "village": {
                "e_min": 2623000.0,
                "e_max": 2625000.0,
                "n_min": 1095000.0,
                "n_max": 1097000.0,
            }
        },
        axes={"x": "+n", "y": "+h", "z": "+e"},
    )
    with pytest.raises(SourceTerrainError, match="axes"):
        build_source_terrain(
            load_world(bad_world_path),
            case["datasets"],
            case["lock"],
            case["raw_root"],
            case["source_root"],
        )

    # Invalid workers refused.
    for bad_workers in (0, -1, True, "2"):
        with pytest.raises(SourceTerrainError, match="workers"):
            build_source_terrain(
                case["world"],
                case["datasets"],
                case["lock"],
                case["raw_root"],
                case["source_root"],
                workers=bad_workers,  # type: ignore[arg-type]
            )

    # Unknown or duplicate tile refused.
    with pytest.raises(SourceTerrainError, match="2699-1099"):
        build_source_terrain(
            case["world"],
            case["datasets"],
            case["lock"],
            case["raw_root"],
            case["source_root"],
            tiles=["2699-1099"],
        )
    with pytest.raises(SourceTerrainError, match="duplicate"):
        build_source_terrain(
            case["world"],
            case["datasets"],
            case["lock"],
            case["raw_root"],
            case["source_root"],
            tiles=["2623-1095", "2623-1095"],
        )

    # Missing provenance.json refused.
    (case["alti_dir"] / "provenance.json").unlink()
    with pytest.raises(SourceTerrainError, match="provenance.json"):
        build_source_terrain(
            case["world"],
            case["datasets"],
            case["lock"],
            case["raw_root"],
            case["source_root"],
            workers=1,
        )
    _write_alti_provenance(
        case["alti_dir"], case["datasets"], case["lock"]["datasets"]["swissalti3d"]["tiles"]
    )

    # Corrupt GeoTIFF SHA-256 refused.
    tname = case["lock"]["datasets"]["swissalti3d"]["tiles"]["2623-1095"]["file"]
    saved_corrupt = (case["alti_dir"] / tname).read_bytes()
    (case["alti_dir"] / tname).write_bytes(b"corrupt")
    with pytest.raises(SourceTerrainError, match="SHA-256"):
        build_source_terrain(
            case["world"],
            case["datasets"],
            case["lock"],
            case["raw_root"],
            case["source_root"],
            workers=1,
        )
    (case["alti_dir"] / tname).write_bytes(saved_corrupt)

    # GeoTIFF with wrong CRS or NaN pixel refused (with matching lock/provenance sha256).
    bad_arr = _make_synthetic_tile_pixels(2623, 1095)
    bad_arr[5, 7] = np.nan
    bad_sha = _write_geotiff(case["alti_dir"] / tname, bad_arr, 2623000.0, 1096000.0)
    case["lock"]["datasets"]["swissalti3d"]["tiles"]["2623-1095"]["sha256"] = bad_sha
    _write_alti_provenance(
        case["alti_dir"], case["datasets"], case["lock"]["datasets"]["swissalti3d"]["tiles"]
    )
    with pytest.raises(SourceTerrainError, match="invalid"):
        build_source_terrain(
            case["world"],
            case["datasets"],
            case["lock"],
            case["raw_root"],
            case["source_root"],
            workers=1,
        )

    bad_crs_sha = _write_geotiff(
        case["alti_dir"] / tname,
        _make_synthetic_tile_pixels(2623, 1095),
        2623000.0,
        1096000.0,
        crs="EPSG:4326",
    )
    case["lock"]["datasets"]["swissalti3d"]["tiles"]["2623-1095"]["sha256"] = bad_crs_sha
    _write_alti_provenance(
        case["alti_dir"], case["datasets"], case["lock"]["datasets"]["swissalti3d"]["tiles"]
    )
    with pytest.raises(SourceTerrainError, match="CRS"):
        build_source_terrain(
            case["world"],
            case["datasets"],
            case["lock"],
            case["raw_root"],
            case["source_root"],
            workers=1,
        )


def test_absent_tile_refusals_and_partial_edge(tmp_path: Path):
    datasets = load_datasets()
    world_path = _write_world(
        tmp_path / "config" / "world.json",
        {
            "village": {
                "e_min": 2614000.0,
                "e_max": 2615000.0,
                "n_min": 1085000.0,
                "n_max": 1086000.0,
            }
        },
    )
    raw_root = tmp_path / "raw"
    _write_alti_provenance(
        raw_root / "swissalti3d" / ALTI_EDITION, datasets, {}, absent=["2614-1085"]
    )

    # Missing swissaltiregio lock entry refused when absent tiles are requested.
    lock_no_regio = {
        "schema": 1,
        "datasets": {
            "swissalti3d": {
                "collection": datasets["swissalti3d"]["collection"],
                "edition": ALTI_EDITION,
                "resolution_m": 0.5,
                "tiles": {},
                "absent": ["2614-1085"],
            }
        },
    }
    with pytest.raises(SourceTerrainError, match="swissaltiregio"):
        build_source_terrain(
            load_world(world_path), datasets, lock_no_regio, raw_root, tmp_path / "source"
        )

    # Uncovered regio vertex refused.
    regio_dir = raw_root / "swissaltiregio" / REGIO_EDITION
    rname, rsha = _write_regio_tile(regio_dir, "2605-1084", [(2614005, 1085005, 180000)])
    regio_meta = {"2605-1084": {"file": rname, "sha256": rsha}}
    _write_regio_provenance(regio_dir, datasets, regio_meta)
    lock_sparse = {
        "schema": 1,
        "datasets": {
            **lock_no_regio["datasets"],
            "swissaltiregio": {
                "collection": datasets["swissaltiregio"]["collection"],
                "edition": REGIO_EDITION,
                "resolution_m": 10,
                "tiles": regio_meta,
            },
        },
    }
    with pytest.raises(SourceTerrainError, match="no swissaltiregio sample"):
        build_source_terrain(
            load_world(world_path), datasets, lock_sparse, raw_root, tmp_path / "source"
        )

    # Corrupt regio zip SHA-256 refused.
    (regio_dir / rname).write_bytes(b"corrupt")
    with pytest.raises(SourceTerrainError, match="SHA-256"):
        build_source_terrain(
            load_world(world_path), datasets, lock_sparse, raw_root, tmp_path / "source"
        )

    # Partial edge (one corner sample missing at (2613995, 1084995)) re-normalizes over remaining 3.
    pts_w = [
        (x, y, _bilinear_surface_cents(x, y))
        for x in range(2613995, 2615000, 10)
        for y in range(1084995, 1086010, 10)
        if (x, y) != (2613995, 1084995)
    ]
    pts_e = [(2615005, y, _bilinear_surface_cents(2615005, y)) for y in range(1084995, 1086010, 10)]
    rname_w, rsha_w = _write_regio_tile(regio_dir, "2605-1084", pts_w)
    rname_e, rsha_e = _write_regio_tile(regio_dir, "2615-1084", pts_e)
    regio_meta = {
        "2605-1084": {"file": rname_w, "sha256": rsha_w},
        "2615-1084": {"file": rname_e, "sha256": rsha_e},
    }
    _write_regio_provenance(regio_dir, datasets, regio_meta)
    lock_partial = {
        "schema": 1,
        "datasets": {
            **lock_no_regio["datasets"],
            "swissaltiregio": {
                "collection": datasets["swissaltiregio"]["collection"],
                "edition": REGIO_EDITION,
                "resolution_m": 10,
                "tiles": regio_meta,
            },
        },
    }
    source_root = tmp_path / "source_partial"
    build_source_terrain(
        load_world(world_path), datasets, lock_partial, raw_root, source_root, workers=1
    )
    arr = np.fromfile(source_root / "terrain" / "2614-1085.f32", dtype="<f4").reshape(2001, 2001)
    # SW corner vertex (2614000, 1085000) at row=2000, col=0 averages the 3 remaining samples.
    c10 = _bilinear_surface_cents(2614005, 1084995)
    c01 = _bilinear_surface_cents(2613995, 1085005)
    c11 = _bilinear_surface_cents(2614005, 1085005)
    assert arr[2000, 0] == np.float32((c10 + c01 + c11) / 300.0)
