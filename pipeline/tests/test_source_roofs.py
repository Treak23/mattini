"""Tests for `mattini.source_roofs`: parity with `roofs.py`, cross-tile roofs, absent sheets/tiles,
`source_photo` fallback, 0-building tiles, multiprocess determinism, caching, and refusals."""

from __future__ import annotations

import hashlib
import json
import shutil
from pathlib import Path

import numpy as np
import pytest
import rasterio
from PIL import Image
from rasterio.crs import CRS
from rasterio.transform import Affine
from rasterio.windows import Window
from roofs_inputs import TILES as FIXTURE_TILES
from roofs_inputs import fake_read_sheet, make_inputs
from synthetic_sheets import raw_folder

from mattini import roofs as roofs_step
from mattini import sheets as sheets_step
from mattini import source_roofs
from mattini.lock import entries_sha256, entry_sha256
from mattini.source_roofs import (
    SIDECAR_KEYS,
    SourceRoofsError,
    build_source_roofs,
    tile_box,
)
from mattini.world import load_world

REPO = Path(__file__).resolve().parents[2]
BUILDINGS_SAMPLE = (
    REPO
    / "tests"
    / "shared"
    / "buildings_sample"
    / "swissbuildings3d_3_0_2020_1328-33_2056_5728.gdb.zip"
)

SWISSIMAGE_CFG = {
    "attribution": "© swisstopo",
    "collection": "ch.swisstopo.swissimage-dop10",
    "edition": "2023",
    "resolution_m": 0.1,
}
BUILDINGS_CFG = {
    "attribution": "© swisstopo",
    "collection": "ch.swisstopo.swissbuildings3d_3_0",
    "edition": "2020",
}


def _sha(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _box_solid_triangles(
    e0: float, e1: float, n0: float, n1: float, z0: float, z1: float
) -> list[list[list[float]]]:
    """Closed axis-aligned box as 12 oriented triangles (flat roof at z1, walls, floor at z0)."""
    p = [
        [e0, n0, z0],  # 0
        [e1, n0, z0],  # 1
        [e1, n1, z0],  # 2
        [e0, n1, z0],  # 3
        [e0, n0, z1],  # 4
        [e1, n0, z1],  # 5
        [e1, n1, z1],  # 6
        [e0, n1, z1],  # 7
    ]
    faces = [
        (0, 2, 1),
        (0, 3, 2),  # bottom (normal -H)
        (4, 5, 6),
        (4, 6, 7),  # top roof (normal +H)
        (0, 1, 5),
        (0, 5, 4),  # south
        (1, 2, 6),
        (1, 6, 5),  # east
        (2, 3, 7),
        (2, 7, 6),  # north
        (3, 0, 4),
        (3, 4, 7),  # west
    ]
    return [[p[a], p[b], p[c]] for a, b, c in faces]


def _write_sparse_rgb_tile(path: Path, tile: str, patch_fn) -> str:
    e_km, n_km = (int(v) for v in tile.split("-"))
    west, north = e_km * 1000.0, (n_km + 1) * 1000.0
    profile = {
        "driver": "GTiff",
        "dtype": "uint8",
        "width": 10000,
        "height": 10000,
        "count": 3,
        "crs": CRS.from_epsg(2056),
        "transform": Affine(0.1, 0.0, west, 0.0, -0.1, north),
        "tiled": True,
        "blockxsize": 256,
        "blockysize": 256,
        "compress": "deflate",
        "sparse_ok": True,
    }
    with rasterio.open(path, "w", **profile) as ds:
        patch_fn(ds, west, north)
    return _sha(path.read_bytes())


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


def _setup_two_tile_case(tmp_path: Path, features_by_sheet: dict[str, list[dict]]) -> dict:
    tiles = ["2623-1095", "2624-1095"]
    all_sheets = sorted({s for t in tiles for s in sheets_step.sheets_near(tile_box(t))})
    datasets = {
        "swissbuildings3d": dict(BUILDINGS_CFG),
        "swissimage": dict(SWISSIMAGE_CFG),
    }
    raw_root = tmp_path / "raw"
    sheet_bytes = {
        sheet: json.dumps({"features": features_by_sheet.get(sheet, [])}).encode("utf-8")
        for sheet in all_sheets
    }
    lock = raw_folder(raw_root, datasets, sheet_bytes)

    photo_dir = raw_root / "swissimage" / "2023"
    photo_dir.mkdir(parents=True)
    prov_tiles = []
    locked_tiles = {}
    for tile in tiles:
        fname = f"swissimage-dop10_2023_{tile}_0.1_2056.tif"
        if tile == "2623-1095":
            # East edge of 2623-1095 coloured (200, 40, 20), west interior (10, 200, 30)
            def fill_west(ds, _w, _n):
                ds.write(
                    np.broadcast_to(
                        np.array([200, 40, 20], dtype=np.uint8)[:, None, None], (3, 100, 100)
                    ),
                    window=Window(9900, 4900, 100, 100),
                )
                ds.write(
                    np.broadcast_to(
                        np.array([10, 200, 30], dtype=np.uint8)[:, None, None], (3, 100, 100)
                    ),
                    window=Window(1000, 4900, 100, 100),
                )

            sha = _write_sparse_rgb_tile(photo_dir / fname, tile, fill_west)
        else:
            # West edge of 2624-1095 coloured (100, 80, 220), middle (50, 60, 70)
            def fill_east(ds, _w, _n):
                ds.write(
                    np.broadcast_to(
                        np.array([100, 80, 220], dtype=np.uint8)[:, None, None], (3, 100, 100)
                    ),
                    window=Window(0, 4900, 100, 100),
                )
                ds.write(
                    np.broadcast_to(
                        np.array([50, 60, 70], dtype=np.uint8)[:, None, None], (3, 100, 100)
                    ),
                    window=Window(1000, 4900, 100, 100),
                )

            sha = _write_sparse_rgb_tile(photo_dir / fname, tile, fill_east)
        prov_tiles.append(
            {
                "file": fname,
                "item": f"swissimage-dop10_2023_{tile}",
                "sha256": sha,
                "size_bytes": (photo_dir / fname).stat().st_size,
                "tile": tile,
                "url": f"https://example.invalid/{fname}",
            }
        )
        locked_tiles[tile] = {"file": fname, "sha256": sha}

    (photo_dir / "provenance.json").write_text(
        json.dumps(
            {
                "attribution": SWISSIMAGE_CFG["attribution"],
                "collection": SWISSIMAGE_CFG["collection"],
                "dataset": "swissimage",
                "edition": SWISSIMAGE_CFG["edition"],
                "resolution_m": SWISSIMAGE_CFG["resolution_m"],
                "schema": 1,
                "tiles": prov_tiles,
            },
            indent=2,
        ),
        encoding="utf-8",
    )
    lock["datasets"]["swissimage"] = {
        "collection": SWISSIMAGE_CFG["collection"],
        "edition": SWISSIMAGE_CFG["edition"],
        "resolution_m": SWISSIMAGE_CFG["resolution_m"],
        "tiles": locked_tiles,
    }
    world_path = _write_world(
        tmp_path / "config",
        {
            "probe": {
                "e_min": 2623000.0,
                "e_max": 2625000.0,
                "n_min": 1095000.0,
                "n_max": 1096000.0,
            }
        },
    )
    world = load_world(world_path)
    return {
        "world": world,
        "world_path": world_path,
        "datasets": datasets,
        "lock": lock,
        "raw_root": raw_root,
        "source_root": tmp_path / "source",
        "tiles": tiles,
        "all_sheets": all_sheets,
    }


def _json_sheet_reader(data: bytes, _sheet: str) -> list[dict]:
    return [
        {
            "uuid": f["uuid"],
            "objektart": f.get("objektart", "Gebaeude"),
            "triangles": [tuple(tuple(p) for p in t) for t in f["triangles"]],
        }
        for f in json.loads(data.decode("utf-8"))["features"]
    ]


def test_parity_with_roofs_fixture(tmp_path, monkeypatch):
    case = make_inputs(tmp_path / "fixture_inputs")
    monkeypatch.setattr(roofs_step, "read_sheet", fake_read_sheet)
    monkeypatch.setattr(source_roofs, "read_sheet", fake_read_sheet)

    legacy_out = tmp_path / "legacy_out"
    legacy_block = roofs_step.build_roofs(
        case["world"],
        case["datasets"],
        case["lock"],
        case["config"],
        case["terrain"],
        case["raw_root"],
        legacy_out,
    )

    # Mark neighbor sheets outside fixture's 200x100 m area as absent for full 1 km tile queries.
    present_sheets = set(case["lock"]["datasets"]["swissbuildings3d"]["sheets"])
    needed = sorted({s for t in FIXTURE_TILES for s in sheets_step.sheets_near(tile_box(t))})
    case["lock"]["datasets"]["swissbuildings3d"]["absent"] = [
        s for s in needed if s not in present_sheets
    ]

    source_root = tmp_path / "source"
    docs = build_source_roofs(
        case["world"],
        case["datasets"],
        case["lock"],
        case["raw_root"],
        source_root,
        tiles=FIXTURE_TILES,
        workers=1,
    )
    by_tile = {d["tile"]: d for d in docs}
    for chunk in legacy_block["chunks"]:
        tile = chunk["tile"]
        legacy_by_uuid = {b["uuid"]: b for b in chunk["buildings"]}
        source_by_uuid = {b["uuid"]: b for b in by_tile[tile]["buildings"]}
        for uuid, expected_b in legacy_by_uuid.items():
            assert source_by_uuid[uuid] == expected_b


def test_cross_tile_border_roof_parity_with_roofs_step(tmp_path, monkeypatch):
    # Building A has centroid at E=2623999.0 (in 2623-1095) and roof extending from E=2623994
    # to E=2624004 (straddling into 2624-1095, which has a distinct colour on its west edge!).
    # Building B sits inside 2624-1095.
    area_sheets = sheets_step.sheets_near((2623000.0, 2625000.0, 1095000.0, 1096000.0))
    sheet = area_sheets[0]

    features = [
        {
            "uuid": "B-BORDER",
            "objektart": "Gebaeude",
            "triangles": _box_solid_triangles(
                2623994.0, 2624004.0, 1095502.0, 1095506.0, 1600.0, 1610.0
            ),
        },
        {
            "uuid": "B-EAST",
            "objektart": "Gebaeude",
            "triangles": _box_solid_triangles(
                2624101.0, 2624105.0, 1095502.0, 1095506.0, 1600.0, 1610.0
            ),
        },
    ]
    env = _setup_two_tile_case(tmp_path, {sheet: features})
    monkeypatch.setattr(roofs_step, "read_sheet", _json_sheet_reader)
    monkeypatch.setattr(source_roofs, "read_sheet", _json_sheet_reader)

    docs = build_source_roofs(
        env["world"],
        env["datasets"],
        env["lock"],
        env["raw_root"],
        env["source_root"],
        tiles=env["tiles"],
        workers=1,
    )
    assert [d["tile"] for d in docs] == env["tiles"]
    for doc in docs:
        assert set(doc) == SIDECAR_KEYS
        assert doc["format"] == "roofs-v1"
        assert doc["world_sha256"] == _sha(env["world_path"].read_bytes())
        assert doc["entry_sha256"] == entries_sha256(
            env["lock"], ("swissbuildings3d", "swissimage")
        )

    listed_tiles = [
        (
            int(t.split("-")[0]) * 10000,
            (int(t.split("-")[1]) + 1) * 10000,
            np.ascontiguousarray(
                rasterio.open(
                    env["raw_root"]
                    / "swissimage"
                    / "2023"
                    / env["lock"]["datasets"]["swissimage"]["tiles"][t]["file"]
                )
                .read()
                .transpose(1, 2, 0)
            ),
        )
        for t in env["tiles"]
    ]
    raw_feats = _json_sheet_reader(json.dumps({"features": features}).encode("utf-8"), sheet)
    legacy_chunks = roofs_step.build_roof_chunks(raw_feats, env["world"], "probe", listed_tiles)
    assert [{"buildings": d["buildings"], "tile": d["tile"]} for d in docs] == legacy_chunks
    # Confirm border building counted pixels from BOTH tiles (6 m in west + 4 m in east).
    border_b = docs[0]["buildings"][0]
    assert border_b["uuid"] == "B-BORDER"
    assert border_b["roof_pixels"] == 100 * 40
    # 60% of pixels are (200,40,20) and 40% are (100,80,220) -> lower median is (200,40,20)
    assert border_b["roof"] == "c82814"


def test_zero_buildings_and_absent_sheets_cleanly(tmp_path, monkeypatch):
    env = _setup_two_tile_case(tmp_path, {})
    monkeypatch.setattr(source_roofs, "read_sheet", _json_sheet_reader)

    # Case 1: present sheets with 0 buildings -> emits buildings: [] without reading photo tiles.
    (env["raw_root"] / "swissimage" / "2023" / "provenance.json").unlink()
    docs = build_source_roofs(
        env["world"],
        env["datasets"],
        env["lock"],
        env["raw_root"],
        env["source_root"],
        tiles=["2623-1095"],
        workers=1,
    )
    assert len(docs) == 1
    assert docs[0]["buildings"] == []
    assert docs[0]["source"]["photo"]["tiles"] == []
    assert len(docs[0]["source"]["buildings"]["sheets"]) == len(
        sheets_step.sheets_near(tile_box("2623-1095"))
    )

    # Case 2: absent sheets -> emits buildings: [] and empty source.buildings.sheets.
    env["lock"]["datasets"]["swissbuildings3d"] = {
        "collection": BUILDINGS_CFG["collection"],
        "edition": BUILDINGS_CFG["edition"],
        "sheets": {},
        "absent": env["all_sheets"],
    }
    docs_absent = build_source_roofs(
        env["world"],
        env["datasets"],
        env["lock"],
        env["raw_root"],
        env["source_root"],
        tiles=["2624-1095"],
        workers=1,
    )
    assert len(docs_absent) == 1
    assert docs_absent[0]["buildings"] == []
    assert docs_absent[0]["source"]["buildings"]["sheets"] == []
    assert docs_absent[0]["source"]["photo"]["tiles"] == []


def test_absent_photo_tile_and_source_photo_fallback(tmp_path, monkeypatch):
    sheet = sheets_step.sheets_near(tile_box("2623-1095"))[0]
    features = [
        {
            "uuid": "B-ABSENT",
            "objektart": "Gebaeude",
            "triangles": _box_solid_triangles(
                2623101.0, 2623105.0, 1095502.0, 1095506.0, 1600.0, 1610.0
            ),
        }
    ]
    env = _setup_two_tile_case(tmp_path, {sheet: features})
    monkeypatch.setattr(source_roofs, "read_sheet", _json_sheet_reader)

    # Mark 2623-1095 as absent in swissimage lock and add sentinel2_l2a lock entry.
    del env["lock"]["datasets"]["swissimage"]["tiles"]["2623-1095"]
    env["lock"]["datasets"]["swissimage"]["absent"] = ["2623-1095"]
    env["lock"]["datasets"]["sentinel2_l2a"] = {
        "collection": "sentinel-2-l2a",
        "edition": "2023-09",
        "resolution_m": 10,
        "scenes": {"S2_TEST": {"file": "S2_TEST.tif", "sha256": "9" * 64}},
    }

    # In raw mode, an absent photo tile skips cleanly with roof=None.
    docs_raw = build_source_roofs(
        env["world"],
        env["datasets"],
        env["lock"],
        env["raw_root"],
        env["source_root"],
        tiles=["2623-1095"],
        workers=1,
        photo_mode="raw",
    )
    assert docs_raw[0]["buildings"][0]["roof"] is None
    assert docs_raw[0]["buildings"][0]["roof_pixels"] == 0

    # In auto mode, an absent photo tile without source_root/photo/<tile>.jpg refuses naming source_photo.
    with pytest.raises(SourceRoofsError, match="source_photo"):
        build_source_roofs(
            env["world"],
            env["datasets"],
            env["lock"],
            env["raw_root"],
            env["source_root"],
            tiles=["2623-1095"],
            workers=1,
            force=True,
            photo_mode="auto",
        )

    # Write a solid 5000x5000 0.2 m JPEG + valid sidecar in source_root/photo/2623-1095.* -> auto uses it.
    photo_cache = env["source_root"] / "photo"
    photo_cache.mkdir(parents=True, exist_ok=True)
    solid = np.broadcast_to(np.array([64, 128, 192], dtype=np.uint8), (5000, 5000, 3)).copy()
    jpg_path = photo_cache / "2623-1095.jpg"
    Image.fromarray(solid, mode="RGB").save(jpg_path, format="JPEG", quality=92, subsampling=2)
    jpg_bytes = jpg_path.read_bytes()
    world_sha = _sha(env["world_path"].read_bytes())
    sentinel_entry_sha = entry_sha256(env["lock"]["datasets"]["sentinel2_l2a"])
    sidecar = {
        "tile": "2623-1095",
        "cell_m": 0.2,
        "columns": 5000,
        "rows": 5000,
        "source": "sentinel2_l2a",
        "pixels_sha256": _sha(solid.tobytes()),
        "sha256": _sha(jpg_bytes),
        "world_sha256": world_sha,
        "entry_sha256": sentinel_entry_sha,
    }
    sidecar_path = photo_cache / "2623-1095.json"
    sidecar_path.write_text(json.dumps(sidecar, indent=2), encoding="utf-8")

    docs_fb = build_source_roofs(
        env["world"],
        env["datasets"],
        env["lock"],
        env["raw_root"],
        env["source_root"],
        tiles=["2623-1095"],
        workers=1,
        force=True,
        photo_mode="auto",
    )
    b = docs_fb[0]["buildings"][0]
    assert b["roof_pixels"] == 40 * 40
    assert b["roof"] is not None
    r, g, bl = int(b["roof"][0:2], 16), int(b["roof"][2:4], 16), int(b["roof"][4:6], 16)
    assert abs(r - 64) <= 2 and abs(g - 128) <= 2 and abs(bl - 192) <= 2

    # Tampered JPEG bytes are refused against sidecar sha256.
    jpg_path.write_bytes(jpg_bytes[:-1] + bytes([jpg_bytes[-1] ^ 0xFF]))
    with pytest.raises(SourceRoofsError, match="SHA-256"):
        build_source_roofs(
            env["world"],
            env["datasets"],
            env["lock"],
            env["raw_root"],
            env["source_root"],
            tiles=["2623-1095"],
            workers=1,
            force=True,
            photo_mode="source_photo",
        )
    jpg_path.write_bytes(jpg_bytes)

    # Tampered world_sha256 and entry_sha256 in photo sidecar are refused.
    for key in ("world_sha256", "entry_sha256"):
        bad = dict(sidecar)
        bad[key] = "0" * 64
        sidecar_path.write_text(json.dumps(bad, indent=2), encoding="utf-8")
        with pytest.raises(SourceRoofsError, match="expected"):
            build_source_roofs(
                env["world"],
                env["datasets"],
                env["lock"],
                env["raw_root"],
                env["source_root"],
                tiles=["2623-1095"],
                workers=1,
                force=True,
                photo_mode="auto",
            )

    # Missing photo sidecar is refused.
    sidecar_path.unlink()
    with pytest.raises(SourceRoofsError, match="source_photo"):
        build_source_roofs(
            env["world"],
            env["datasets"],
            env["lock"],
            env["raw_root"],
            env["source_root"],
            tiles=["2623-1095"],
            workers=1,
            force=True,
            photo_mode="auto",
        )


def test_real_filegdb_multiprocess_workers_and_caching(tmp_path):
    tiles = ["2620-1099", "2622-1098", "2622-1100"]
    needed_sheets = sorted({s for t in tiles for s in sheets_step.sheets_near(tile_box(t))})
    assert "1328-33" in needed_sheets

    raw_root = tmp_path / "raw"
    b_dir = raw_root / "swissbuildings3d" / "2020"
    b_dir.mkdir(parents=True)
    b_file = BUILDINGS_SAMPLE.name
    shutil.copy(BUILDINGS_SAMPLE, b_dir / b_file)
    b_sha = _sha((b_dir / b_file).read_bytes())
    (b_dir / "provenance.json").write_text(
        json.dumps(
            {
                "attribution": BUILDINGS_CFG["attribution"],
                "collection": BUILDINGS_CFG["collection"],
                "dataset": "swissbuildings3d",
                "edition": BUILDINGS_CFG["edition"],
                "schema": 1,
                "absent": [s for s in needed_sheets if s != "1328-33"],
                "sheets": [{"file": b_file, "sha256": b_sha, "sheet": "1328-33"}],
            },
            indent=2,
        ),
        encoding="utf-8",
    )

    p_dir = raw_root / "swissimage" / "2023"
    p_dir.mkdir(parents=True)
    prov_tiles = []
    locked_tiles = {}
    for idx, tile in enumerate(tiles):
        fname = f"swissimage-dop10_2023_{tile}_0.1_2056.tif"
        color = np.array([40 + 40 * idx, 100 + 20 * idx, 180 - 30 * idx], dtype=np.uint8)
        sha = _write_sparse_rgb_tile(
            p_dir / fname,
            tile,
            lambda ds, _w, _n, c=color: ds.write(
                np.broadcast_to(c[:, None, None], (3, 10000, 10000))
            ),
        )
        prov_tiles.append({"file": fname, "sha256": sha, "tile": tile})
        locked_tiles[tile] = {"file": fname, "sha256": sha}
    (p_dir / "provenance.json").write_text(
        json.dumps(
            {
                "attribution": SWISSIMAGE_CFG["attribution"],
                "collection": SWISSIMAGE_CFG["collection"],
                "dataset": "swissimage",
                "edition": SWISSIMAGE_CFG["edition"],
                "resolution_m": SWISSIMAGE_CFG["resolution_m"],
                "schema": 1,
                "tiles": prov_tiles,
            },
            indent=2,
        ),
        encoding="utf-8",
    )

    world_path = _write_world(
        tmp_path / "config",
        {
            "probe": {
                "e_min": 2620000.0,
                "e_max": 2623000.0,
                "n_min": 1098000.0,
                "n_max": 1101000.0,
            }
        },
    )
    world = load_world(world_path)
    datasets = {
        "swissbuildings3d": dict(BUILDINGS_CFG),
        "swissimage": dict(SWISSIMAGE_CFG),
    }
    lock = {
        "schema": 1,
        "datasets": {
            "swissbuildings3d": {
                "collection": BUILDINGS_CFG["collection"],
                "edition": BUILDINGS_CFG["edition"],
                "sheets": {"1328-33": {"file": b_file, "sha256": b_sha}},
                "absent": [s for s in needed_sheets if s != "1328-33"],
            },
            "swissimage": {
                "collection": SWISSIMAGE_CFG["collection"],
                "edition": SWISSIMAGE_CFG["edition"],
                "resolution_m": SWISSIMAGE_CFG["resolution_m"],
                "tiles": locked_tiles,
            },
        },
    }

    docs_w1 = build_source_roofs(
        world, datasets, lock, raw_root, tmp_path / "src_w1", tiles=tiles, workers=1
    )
    docs_w2 = build_source_roofs(
        world, datasets, lock, raw_root, tmp_path / "src_w2", tiles=tiles, workers=2
    )
    assert docs_w1 == docs_w2
    assert sum(len(d["buildings"]) for d in docs_w1) == 3
    for d in docs_w1:
        assert len(d["buildings"]) == 1
        assert d["buildings"][0]["roof_pixels"] > 0
        assert d["buildings"][0]["roof"] is not None
    for tile in tiles:
        assert (tmp_path / "src_w1" / "roofs" / f"{tile}.json").read_bytes() == (
            tmp_path / "src_w2" / "roofs" / f"{tile}.json"
        ).read_bytes()

    # Up-to-date skip test
    docs_cached = build_source_roofs(
        world, datasets, lock, raw_root, tmp_path / "src_w1", tiles=tiles, workers=1
    )
    assert docs_cached == docs_w1


def test_source_roofs_refusals(tmp_path, monkeypatch):
    env = _setup_two_tile_case(tmp_path, {})
    monkeypatch.setattr(source_roofs, "read_sheet", _json_sheet_reader)

    with pytest.raises(SourceRoofsError, match="photo_mode"):
        build_source_roofs(
            env["world"],
            env["datasets"],
            env["lock"],
            env["raw_root"],
            env["source_root"],
            photo_mode="invalid",
        )

    with pytest.raises(SourceRoofsError, match="workers"):
        build_source_roofs(
            env["world"],
            env["datasets"],
            env["lock"],
            env["raw_root"],
            env["source_root"],
            workers=0,
        )

    # Missing sheet from both sheets and absent
    missing = env["all_sheets"][0]
    del env["lock"]["datasets"]["swissbuildings3d"]["sheets"][missing]
    env["lock"]["datasets"]["swissbuildings3d"]["absent"] = ["1000-11"]
    with pytest.raises(SourceRoofsError, match="lock buildings"):
        build_source_roofs(
            env["world"],
            env["datasets"],
            env["lock"],
            env["raw_root"],
            env["source_root"],
            tiles=["2623-1095"],
            workers=1,
        )
