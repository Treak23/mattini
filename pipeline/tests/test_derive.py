"""Tests for `mattini.derive`: legacy `village` parity and mixed-res `municipality` derivation."""

from __future__ import annotations

import hashlib
import json
import zipfile
from pathlib import Path

import fiona
import numpy as np
import pytest
import rasterio
from fiona.crs import CRS
from PIL import Image
from rasterio.transform import Affine
from synthetic_regio import member_name, xyz_text, xyz_zip, zip_name
from synthetic_sheets import raw_folder as raw_buildings_folder

from mattini import (
    alpine,
    bridges,
    buildings,
    infrastructure,
    photo,
    roofs,
    sentinel,
    shadows,
    source_bridges,
    source_buildings,
    source_infrastructure,
    source_photo,
    source_roofs,
    source_shadows,
    source_surfaces,
    source_terrain,
    surfaces,
    terrain,
)
from mattini.datasets import load_datasets
from mattini.derive import (
    DERIVED_SUMMARY_FILE,
    MUNICIPALITY_SURROUNDINGS_BOX,
    DeriveError,
    bilinear_height_2m,
    cutout_mask_for_tiles,
    derive_area,
    derive_municipality,
    downsample_photo_1m,
    downsample_shadows_2m,
    downsample_surfaces_1m,
    downsample_terrain_2m,
    far_capture_shadows,
    main,
)
from mattini.download import area_sheets
from mattini.lock import entries_sha256, entry_sha256
from mattini.world import World, load_world

SWISSTOPO_TLM_GRID = {
    "XORIGIN": "-27386400",
    "YORIGIN": "-32067900",
    "XYSCALE": "1000",
    "ZORIGIN": "-100000",
    "ZSCALE": "1000",
    "XYTOLERANCE": "0.01",
    "ZTOLERANCE": "0.01",
}

TLM_SCHEMAS = {
    "TLM_GEBAEUDE_FOOTPRINT": ("3D MultiPolygon", {"UUID": "str:38", "OBJEKTART": "int32"}),
    "TLM_BODENBEDECKUNG": ("3D MultiPolygon", {"UUID": "str:38", "OBJEKTART": "int32"}),
    "TLM_FLIESSGEWAESSER": (
        "3D MultiLineString",
        {"UUID": "str:38", "OBJEKTART": "int32", "VERLAUF": "int32"},
    ),
    "TLM_STRASSE": (
        "3D MultiLineString",
        {"UUID": "str:38", "OBJEKTART": "int32", "BELAGSART": "int32", "KUNSTBAUTE": "int32"},
    ),
    "TLM_EISENBAHN": (
        "3D MultiLineString",
        {
            "UUID": "str:38",
            "OBJEKTART": "int32",
            "KUNSTBAUTE": "int32",
            "ANZAHL_SPUREN": "int32",
            "ZAHNRADBAHN": "int32",
            "STANDSEILBAHN": "int32",
            "NAME": "str:64",
        },
    ),
    "TLM_VERKEHRSBAUTE_PLY": ("3D MultiPolygon", {"UUID": "str:38", "OBJEKTART": "int32"}),
    "TLM_UEBRIGE_BAHN": (
        "3D MultiLineString",
        {
            "UUID": "str:38",
            "OBJEKTART": "int32",
            "AUSSER_BETRIEB": "int32",
            "STUFE": "int32",
            "NAME": "str:64",
        },
    ),
    "TLM_LEITUNG": ("3D MultiLineString", {"UUID": "str:38", "OBJEKTART": "int32"}),
    "TLM_VERSORGUNGSBAUTE_PKT": (
        "3D Point",
        {"UUID": "str:38", "OBJEKTART": "int32", "NAME": "str:64"},
    ),
    "TLM_VERBAUUNG": ("3D MultiLineString", {"UUID": "str:38", "OBJEKTART": "int32"}),
    "TLM_MAUER": ("3D MultiLineString", {"UUID": "str:38", "OBJEKTART": "int32"}),
    "TLM_STAUBAUTE": (
        "3D MultiPolygon",
        {"UUID": "str:38", "OBJEKTART": "int32", "NAME": "str:64"},
    ),
    "TLM_EINZELOBJEKT": ("3D Point", {"UUID": "str:38", "OBJEKTART": "int32", "NAME": "str:64"}),
    "TLM_VERKEHRSAREAL": (
        "3D MultiPolygon",
        {"UUID": "str:38", "OBJEKTART": "int32", "NAME": "str:64"},
    ),
    "TLM_HALTESTELLE": (
        "3D Point",
        {"UUID": "str:38", "OBJEKTART": "int32", "NAME": "str:64", "HOEHE": "float"},
    ),
    "TLM_NAME_PKT": (
        "3D Point",
        {"UUID": "str:38", "OBJEKTART": "int32", "NAME": "str:64", "HOEHE": "float"},
    ),
}

SUN_CFG = {
    "azimuth_grid_deg": 184.67,
    "elevation_deg": 50.1,
    "note": "synthetic test sun",
}


def _sha(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _write_world(
    path: Path,
    areas: dict[str, dict[str, float]],
    *,
    origin_e: float = 2623000.0,
    origin_n: float = 1096000.0,
    height_offset_m: float = 1000.0,
    axes: dict[str, str] | None = None,
) -> World:
    path.parent.mkdir(parents=True, exist_ok=True)
    data = {
        "schema": 1,
        "crs": {"horizontal": "EPSG:2056", "vertical": "EPSG:5728"},
        "origin_lv95": {"e": origin_e, "n": origin_n},
        "height_offset_m": height_offset_m,
        "axes": axes or {"x": "+e", "y": "+h", "z": "-n"},
        "areas": areas,
    }
    path.write_text(json.dumps(data, indent=2), encoding="utf-8")
    return load_world(path)


def _write_float32_geotiff(path: Path, tile: str, data: np.ndarray, *, res: float = 0.5) -> str:
    e_km, n_km = (int(p) for p in tile.split("-"))
    west, north = float(e_km * 1000), float((n_km + 1) * 1000)
    path.parent.mkdir(parents=True, exist_ok=True)
    with rasterio.open(
        path,
        "w",
        driver="GTiff",
        dtype="float32",
        width=data.shape[1],
        height=data.shape[0],
        count=1,
        crs="EPSG:2056",
        transform=Affine(res, 0.0, west, 0.0, -res, north),
        nodata=-9999.0,
        compress="deflate",
    ) as ds:
        ds.write(data.astype(np.float32), 1)
    return _sha(path.read_bytes())


def _write_rgb_geotiff(path: Path, tile: str, rgb: np.ndarray, *, res: float) -> str:
    e_km, n_km = (int(p) for p in tile.split("-"))
    west, north = float(e_km * 1000), float((n_km + 1) * 1000)
    path.parent.mkdir(parents=True, exist_ok=True)
    with rasterio.open(
        path,
        "w",
        driver="GTiff",
        dtype="uint8",
        width=rgb.shape[1],
        height=rgb.shape[0],
        count=3,
        crs="EPSG:2056",
        transform=Affine(res, 0.0, west, 0.0, -res, north),
        compress="deflate",
    ) as ds:
        ds.write(np.ascontiguousarray(rgb.transpose(2, 0, 1)))
    return _sha(path.read_bytes())


def _write_tlm_zip(folder: Path, layers_data: dict[str, list[dict]]) -> tuple[Path, dict]:
    folder.mkdir(parents=True, exist_ok=True)
    gdb = folder / "swisstlm3d_test.gdb"
    for layer, features in sorted(layers_data.items()):
        geom_type, props_schema = TLM_SCHEMAS[layer]
        with fiona.open(
            gdb,
            "w",
            driver="OpenFileGDB",
            schema={"geometry": geom_type, "properties": props_schema},
            crs=CRS.from_epsg(2056),
            layer=layer,
            **SWISSTOPO_TLM_GRID,
        ) as dst:
            for feat in features:
                dst.write(
                    {
                        "geometry": feat["geometry"],
                        "properties": {"UUID": feat["uuid"], **feat["attributes"]},
                    }
                )
    zip_name_str = "swisstlm3d_2026-02_2056_5728.gdb.zip"
    zip_path = folder / zip_name_str
    with zipfile.ZipFile(zip_path, "w", compression=zipfile.ZIP_DEFLATED) as zf:
        for member in sorted(gdb.iterdir()):
            zf.write(member, f"{gdb.name}/{member.name}")
    sha = _sha(zip_path.read_bytes())
    size = zip_path.stat().st_size
    (folder / "provenance.json").write_text(
        json.dumps(
            {
                "attribution": "© swisstopo",
                "collection": "ch.swisstopo.swisstlm3d",
                "dataset": "swisstlm3d",
                "edition": "2026-02",
                "file": zip_name_str,
                "schema": 1,
                "sha256": sha,
                "size_bytes": size,
            },
            indent=2,
            sort_keys=True,
        ),
        encoding="utf-8",
    )
    entry = {
        "collection": "ch.swisstopo.swisstlm3d",
        "edition": "2026-02",
        "file": zip_name_str,
        "sha256": sha,
    }
    return zip_path, entry


def _box_building(
    uuid: str, e0: float, e1: float, n0: float, n1: float, h0: float = 1500.0, h1: float = 1510.0
) -> dict:
    p000, p100, p110, p010 = (e0, n0, h0), (e1, n0, h0), (e1, n1, h0), (e0, n1, h0)
    p001, p101, p111, p011 = (e0, n0, h1), (e1, n0, h1), (e1, n1, h1), (e0, n1, h1)
    tris = [
        (p000, p010, p110),
        (p000, p110, p100),
        (p001, p101, p111),
        (p001, p111, p011),
        (p000, p100, p101),
        (p000, p101, p001),
        (p100, p110, p111),
        (p100, p111, p101),
        (p110, p010, p011),
        (p110, p011, p111),
        (p010, p000, p001),
        (p010, p001, p011),
    ]
    return {"uuid": uuid, "objektart": "Gebaeude", "triangles": tris}


def _plant_conifer(dsm: np.ndarray, dtm: np.ndarray, r0: int, c0: int, h: float) -> None:
    for dr in range(-4, 5):
        for dc in range(-4, 5):
            d = np.hypot(dr, dc)
            if d <= 4.0:
                add = round(max(0.0, h * (1.0 - d / 4.5)) * 8.0) / 8.0
                r, c = r0 + dr, c0 + dc
                if 0 <= r < dsm.shape[0] and 0 <= c < dsm.shape[1] and add > 0:
                    dsm[r, c] = np.float32(dtm[r, c] + add)


def _rect_poly(e0: float, e1: float, n0: float, n1: float, z: float = 1500.0) -> dict:
    return {
        "type": "MultiPolygon",
        "coordinates": [[[[e0, n0, z], [e0, n1, z], [e1, n1, z], [e1, n0, z], [e0, n0, z]]]],
    }


def _line(pts: list[tuple[float, float]], z: float = 1500.0) -> dict:
    return {"type": "MultiLineString", "coordinates": [[[e, n, z] for e, n in pts]]}


def _write_prov(
    folder: Path, dataset: str, cfg: dict, tiles_dict: dict[str, dict], **extra
) -> None:
    payload = {
        "attribution": cfg["attribution"],
        "collection": cfg["collection"],
        "dataset": dataset,
        "schema": 1,
        "tiles": [{"tile": t, **meta} for t, meta in sorted(tiles_dict.items())],
        **extra,
    }
    if "edition" in cfg:
        payload["edition"] = cfg["edition"]
    if "editions" in cfg:
        payload["editions"] = cfg["editions"]
    if "resolution_m" in cfg:
        payload["resolution_m"] = cfg["resolution_m"]
    folder.mkdir(parents=True, exist_ok=True)
    (folder / "provenance.json").write_text(
        json.dumps(payload, indent=2, sort_keys=True), encoding="utf-8"
    )


def _setup_synthetic_village(tmp_path: Path) -> dict:
    datasets = load_datasets()
    world = _write_world(
        tmp_path / "config" / "world.json",
        {
            "village": {
                "e_min": 2623000.0,
                "e_max": 2625000.0,
                "n_min": 1095000.0,
                "n_max": 1098000.0,
            }
        },
        origin_e=2623000.0,
        origin_n=1096000.0,
        height_offset_m=1000.0,
    )
    tiles = [f"{e}-{n}" for e in (2623, 2624) for n in (1095, 1096, 1097)]
    raw_root = tmp_path / "raw"
    source_root = tmp_path / "source"

    # Full 4000 x 6000 DTM/DSM so trees & shadows can be built identically by both paths
    jj, ii = np.meshgrid(np.arange(4000, dtype=np.float64), np.arange(6000, dtype=np.float64))
    dtm_all = (1600.0 + 0.015625 * jj - 0.03125 * ii).astype(np.float32)
    dsm_all = dtm_all.copy()
    # Add a shadow-casting ridge in south tile and conifer trees well inside the box
    dsm_all[4500:4530, 1500:1800] += np.float32(30.0)
    _plant_conifer(dsm_all, dtm_all, 1200, 1200, 16.0)
    _plant_conifer(dsm_all, dtm_all, 2003, 1995, 18.0)
    _plant_conifer(dsm_all, dtm_all, 3500, 2005, 14.0)

    alti_tiles: dict[str, dict] = {}
    surf_tiles: dict[str, dict] = {}
    photo_tiles: dict[str, dict] = {}
    # Constant grayscale 128 per 10000x10000 tile -> exact JPEG roundtrip & fast deflate
    gray_tile = np.full((10000, 10000, 3), 128, dtype=np.uint8)

    for tile in tiles:
        e_km, n_km = (int(p) for p in tile.split("-"))
        r0 = (1097 - n_km) * 2000
        c0 = (e_km - 2623) * 2000
        dtm_t = dtm_all[r0 : r0 + 2000, c0 : c0 + 2000]
        dsm_t = dsm_all[r0 : r0 + 2000, c0 : c0 + 2000]

        alti_fname = f"swissalti3d_2024_{tile}_0.5_2056_5728.tif"
        alti_sha = _write_float32_geotiff(
            raw_root / "swissalti3d" / "2024" / alti_fname, tile, dtm_t, res=0.5
        )
        alti_tiles[tile] = {"file": alti_fname, "sha256": alti_sha}

        surf_fname = f"swisssurface3d-raster_2021_{tile}_0.5_2056_5728.tif"
        surf_sha = _write_float32_geotiff(
            raw_root / "swisssurface3d" / "2021-2022" / surf_fname, tile, dsm_t, res=0.5
        )
        surf_tiles[tile] = {"edition": "2021", "file": surf_fname, "sha256": surf_sha}

        photo_fname = f"swissimage-dop10_2023_{tile}_0.1_2056.tif"
        photo_sha = _write_rgb_geotiff(
            raw_root / "swissimage" / "2023" / photo_fname, tile, gray_tile, res=0.1
        )
        photo_tiles[tile] = {"file": photo_fname, "sha256": photo_sha}

    _write_prov(
        raw_root / "swissalti3d" / "2024", "swissalti3d", datasets["swissalti3d"], alti_tiles
    )
    _write_prov(
        raw_root / "swisssurface3d" / "2021-2022",
        "swisssurface3d",
        datasets["swisssurface3d"],
        surf_tiles,
    )
    _write_prov(raw_root / "swissimage" / "2023", "swissimage", datasets["swissimage"], photo_tiles)

    # Buildings across area_sheets("village")
    sheets = area_sheets(world, "village")
    b1 = _box_building(
        "{B1000000-0000-4000-8000-000000000001}", 2623200.0, 2623210.0, 1095400.0, 1095410.0
    )
    b2 = _box_building(
        "{B1000000-0000-4000-8000-000000000002}", 2624300.0, 2624312.0, 1096600.0, 1096612.0
    )
    sheet_zips = {}
    for idx, sheet in enumerate(sheets):
        feats = [b1, b2] if idx == 0 else []
        sheet_zips[sheet] = json.dumps({"features": feats}).encode("utf-8")
    b_lock = raw_buildings_folder(raw_root, datasets, sheet_zips)

    tlm_layers = {
        "TLM_GEBAEUDE_FOOTPRINT": [
            {
                "uuid": "{F1000000-0000-4000-8000-000000000001}",
                "attributes": {"OBJEKTART": 10},
                "geometry": _rect_poly(2623100.0, 2623120.0, 1096100.0, 1096120.0),
            }
        ],
        "TLM_BODENBEDECKUNG": [
            {
                "uuid": "{R1000000-0000-4000-8000-000000000001}",
                "attributes": {"OBJEKTART": 1},
                "geometry": _rect_poly(2623800.0, 2623900.0, 1095800.0, 1095900.0),
            }
        ],
        "TLM_STRASSE": [
            {
                "uuid": "{S1000000-0000-4000-8000-000000000001}",
                "attributes": {"BELAGSART": 100, "KUNSTBAUTE": 100, "OBJEKTART": 8},
                "geometry": _line([(2623500.0, 1096000.0), (2624500.0, 1096000.0)]),
            },
            {
                "uuid": "{S1000000-0000-4000-8000-000000000002}",
                "attributes": {"BELAGSART": 100, "KUNSTBAUTE": 200, "OBJEKTART": 8},
                "geometry": _line([(2623980.0, 1096000.0), (2624020.0, 1096000.0)], z=1505.0),
            },
        ],
        "TLM_EISENBAHN": [],
        "TLM_VERKEHRSBAUTE_PLY": [],
        "TLM_UEBRIGE_BAHN": [],
        "TLM_LEITUNG": [],
        "TLM_VERSORGUNGSBAUTE_PKT": [],
        "TLM_VERBAUUNG": [],
        "TLM_MAUER": [],
        "TLM_STAUBAUTE": [],
        "TLM_EINZELOBJEKT": [],
        "TLM_VERKEHRSAREAL": [],
        "TLM_HALTESTELLE": [],
        "TLM_NAME_PKT": [],
        "TLM_FLIESSGEWAESSER": [
            {
                "uuid": "{W1000000-0000-4000-8000-000000000001}",
                "attributes": {"OBJEKTART": 4, "VERLAUF": 100},
                "geometry": _line([(2623990.0, 1095500.0), (2624010.0, 1096500.0)]),
            }
        ],
    }
    _, tlm_entry = _write_tlm_zip(raw_root / "swisstlm3d" / "2026-02", tlm_layers)

    lock = {
        "schema": 1,
        "datasets": {
            "swissalti3d": {
                "collection": datasets["swissalti3d"]["collection"],
                "edition": datasets["swissalti3d"]["edition"],
                "resolution_m": datasets["swissalti3d"]["resolution_m"],
                "tiles": alti_tiles,
            },
            "swissbuildings3d": b_lock["datasets"]["swissbuildings3d"],
            "swissimage": {
                "collection": datasets["swissimage"]["collection"],
                "edition": datasets["swissimage"]["edition"],
                "resolution_m": datasets["swissimage"]["resolution_m"],
                "tiles": photo_tiles,
            },
            "swisssurface3d": {
                "collection": datasets["swisssurface3d"]["collection"],
                "resolution_m": datasets["swisssurface3d"]["resolution_m"],
                "tiles": surf_tiles,
            },
            "swisstlm3d": tlm_entry,
        },
    }

    shd_cfg = {
        "schema": 1,
        "cell_m": 0.5,
        "march_cell_m": 1,
        "sun": dict(SUN_CFG),
        "threshold_m": 0.05,
        "areas": {
            "village": {
                "computed_for": {
                    "inputs_sha256": entry_sha256(lock["datasets"]["swisssurface3d"]),
                    "world_sha256": _sha(world.path.read_bytes()),
                },
                "expected_pixels_sha256": "0" * 64,
                "expected_png_sha256": "0" * 64,
            }
        },
    }

    return {
        "world": world,
        "datasets": datasets,
        "lock": lock,
        "raw_root": raw_root,
        "source_root": source_root,
        "tiles": tiles,
        "shadows_config": shd_cfg,
        "dtm_all": dtm_all,
        "dsm_all": dsm_all,
    }


def _patch_json_sheet_reader(monkeypatch: pytest.MonkeyPatch) -> None:
    def _read_json_sheet(data: bytes, sheet: str) -> list[dict]:
        _ = sheet
        payload = json.loads(data.decode("utf-8"))
        return [
            {
                "uuid": feat["uuid"],
                "objektart": feat["objektart"],
                "triangles": [tuple(tuple(p) for p in tri) for tri in feat["triangles"]],
            }
            for feat in payload["features"]
        ]

    for mod in (buildings, roofs, source_roofs):
        monkeypatch.setattr(mod, "read_sheet", _read_json_sheet)


def test_village_target_byte_for_byte_parity(tmp_path: Path, monkeypatch: pytest.MonkeyPatch):
    """Deriving `village` from the 6 source tiles reproduces legacy outputs byte-for-byte."""
    _patch_json_sheet_reader(monkeypatch)
    env = _setup_synthetic_village(tmp_path)
    world, datasets, lock = env["world"], env["datasets"], env["lock"]
    raw_root, source_root = env["raw_root"], env["source_root"]
    world_sha = _sha(world.path.read_bytes())

    # Build Wave 1 per-tile source cache
    source_terrain.build_source_terrain(world, datasets, lock, raw_root, source_root, workers=1)
    source_buildings.build_source_buildings(
        world, datasets, lock, env["tiles"], raw_root, source_root, workers=1
    )
    source_photo.build_source_photo(world, datasets, lock, raw_root, source_root, workers=1)
    source_roofs.build_source_roofs(world, datasets, lock, raw_root, source_root, workers=1)
    source_surfaces.build_source_surfaces(
        world, datasets, lock, raw_root, source_root, tiles=env["tiles"], area="village", workers=1
    )
    source_bridges.build_source_bridges(world, datasets, lock, env["tiles"], raw_root, source_root)
    source_infrastructure.build_source_infrastructure(
        world, datasets, lock, env["tiles"], raw_root, source_root
    )
    source_shadows.build_source_shadows(
        datasets,
        lock,
        raw_root,
        source_root,
        shadows_config=env["shadows_config"],
        world=world,
        workers=1,
    )

    # Derive legacy village target
    derived_out = tmp_path / "derived_village"
    derive_area(
        world,
        datasets,
        lock,
        source_root,
        derived_out,
        area="village",
        shadows_config=env["shadows_config"],
    )

    # Build legacy village outputs via M1-M4 builders (using derived hashes in expected_* configs)
    legacy_out = tmp_path / "legacy_village"
    terrain_cfg = {
        "schema": 1,
        "areas": {
            "village": {
                "computed_for": {
                    "inputs_sha256": entry_sha256(lock["datasets"]["swissalti3d"]),
                    "world_sha256": world_sha,
                },
                "expected_sha256": {
                    "0.5": _sha((derived_out / "terrain" / "village.f32").read_bytes())
                },
                "spacing_m": 0.5,
            }
        },
    }
    terrain.build_terrain(world, datasets, lock, terrain_cfg, raw_root, legacy_out)

    b_expected = {
        c["tile"]: c["sha256"]
        for c in json.loads((derived_out / "buildings" / "village.json").read_text("utf-8"))[
            "chunks"
        ]
    }
    buildings_cfg = {
        "schema": 1,
        "areas": {
            "village": {
                "computed_for": {
                    "inputs_sha256": entry_sha256(lock["datasets"]["swissbuildings3d"]),
                    "world_sha256": world_sha,
                },
                "expected_sha256": b_expected,
            }
        },
    }
    buildings.build_buildings(
        world, datasets, lock, buildings_cfg, terrain_cfg, raw_root, legacy_out
    )

    p_block = json.loads((derived_out / "photo" / "village.json").read_text("utf-8"))
    photo_cfg = {
        "schema": 1,
        "areas": {
            "village": {
                "cell_m": 0.2,
                "computed_for": {
                    "inputs_sha256": entry_sha256(lock["datasets"]["swissimage"]),
                    "world_sha256": world_sha,
                },
                "expected_pixels_sha256": {"0.2": p_block["pixels_sha256"]},
                "expected_sha256": {"0.2": p_block["sha256"]},
            }
        },
    }
    photo.build_photo(world, datasets, lock, photo_cfg, raw_root, legacy_out)

    roofs_cfg = {
        "schema": 1,
        "areas": {
            "village": {
                "computed_for": {
                    "inputs_sha256": entries_sha256(lock, ("swissbuildings3d", "swissimage")),
                    "world_sha256": world_sha,
                },
                "expected_sha256": _sha((derived_out / "roofs" / "village.json").read_bytes()),
            }
        },
    }
    roofs.build_roofs(world, datasets, lock, roofs_cfg, terrain_cfg, raw_root, legacy_out)

    s_block = json.loads((derived_out / "surfaces" / "village.json").read_text("utf-8"))
    surfaces_cfg = {
        "schema": 1,
        "areas": {
            "village": {
                "cell_m": 0.2,
                "computed_for": {
                    "inputs_sha256": entry_sha256(lock["datasets"]["swisstlm3d"]),
                    "world_sha256": world_sha,
                },
                "expected_pixels_sha256": {"0.2": s_block["pixels_sha256"]},
                "expected_png_sha256": {"0.2": s_block["sha256"]},
                "flow_cell_m": 2,
                "expected_flow_pixels_sha256": s_block["flow"]["pixels_sha256"],
                "expected_flow_png_sha256": s_block["flow"]["sha256"],
            }
        },
    }
    surfaces.build_surfaces(world, datasets, lock, surfaces_cfg, raw_root, legacy_out)

    br_expected = {
        c["tile"]: c["sha256"]
        for c in json.loads((derived_out / "bridges" / "village.json").read_text("utf-8"))["chunks"]
    }
    bridges_cfg = {
        "schema": 1,
        "areas": {
            "village": {
                "computed_for": {
                    "inputs_sha256": entry_sha256(lock["datasets"]["swisstlm3d"]),
                    "world_sha256": world_sha,
                },
                "expected_sha256": br_expected,
            }
        },
    }
    bridges.build_bridges(world, datasets, lock, bridges_cfg, raw_root, legacy_out)

    inf_expected = {
        c["tile"]: c["sha256"]
        for c in json.loads((derived_out / "infrastructure" / "village.json").read_text("utf-8"))[
            "chunks"
        ]
    }
    infra_cfg = {
        "schema": 1,
        "areas": {
            "village": {
                "computed_for": {
                    "inputs_sha256": entry_sha256(lock["datasets"]["swisstlm3d"]),
                    "world_sha256": world_sha,
                },
                "expected_sha256": inf_expected,
            }
        },
    }
    infrastructure.build_infrastructure(world, datasets, lock, infra_cfg, raw_root, legacy_out)

    shd_block = json.loads((derived_out / "shadows" / "village.json").read_text("utf-8"))
    shadows_cfg = {
        "schema": 1,
        "cell_m": 0.5,
        "march_cell_m": 1,
        "sun": dict(SUN_CFG),
        "threshold_m": 0.05,
        "areas": {
            "village": {
                "computed_for": {
                    "inputs_sha256": entry_sha256(lock["datasets"]["swisssurface3d"]),
                    "world_sha256": world_sha,
                },
                "expected_pixels_sha256": shd_block["pixels_sha256"],
                "expected_png_sha256": shd_block["sha256"],
            }
        },
    }
    shadows.build_shadows(world, datasets, lock, shadows_cfg, raw_root, legacy_out)

    # Compare every file in legacy_out vs derived_out byte-for-byte
    legacy_files = sorted(
        p.relative_to(legacy_out).as_posix() for p in legacy_out.rglob("*") if p.is_file()
    )
    derived_files = sorted(
        p.relative_to(derived_out).as_posix() for p in derived_out.rglob("*") if p.is_file()
    )
    assert derived_files == legacy_files
    for rel in legacy_files:
        assert (derived_out / rel).read_bytes() == (legacy_out / rel).read_bytes(), rel


def test_outer_downsampling_helpers_and_seam_continuity():
    """Verify 2.0 m terrain, 1.0 m photo, 1.0 m surfaces, and 2.0 m shadows downsampling."""
    # Terrain 2.0 m striding preserves exact border vertices between adjacent tiles
    rng = np.random.default_rng(7)
    t_west = rng.uniform(1400.0, 2200.0, size=(2001, 2001)).astype("<f4")
    t_east = rng.uniform(1400.0, 2200.0, size=(2001, 2001)).astype("<f4")
    t_east[:, 0] = t_west[:, -1]
    d_west = downsample_terrain_2m(t_west)
    d_east = downsample_terrain_2m(t_east)
    assert d_west.shape == (501, 501) and d_west.dtype == np.dtype("<f4")
    assert np.array_equal(d_west[:, -1], d_east[:, 0])
    assert np.array_equal(d_west[:, -1], t_west[::4, -1])

    # Photo 1.0 m matches exact 5x5 round-half-to-even integer block means
    img = rng.integers(0, 256, size=(5000, 5000, 3), dtype=np.uint8)
    photo_1m = downsample_photo_1m(img)
    assert photo_1m.shape == (1000, 1000, 3) and photo_1m.dtype == np.uint8
    assert np.array_equal(photo_1m, photo._block_means(img, 5))

    # Surfaces 1.0 m matches surfaces.class_grid(..., cell_m=1.0) byte-for-byte
    box = (2620000.0, 2621000.0, 1090000.0, 1091000.0)
    features = {
        "TLM_BODENBEDECKUNG": [
            {
                "uuid": "rock-1",
                "attributes": {"OBJEKTART": 1},
                "geometry": {
                    "type": "MultiPolygon",
                    "coordinates": [
                        [
                            [
                                [2620100000, 1090100000],
                                [2620100000, 1090300000],
                                [2620300000, 1090300000],
                                [2620300000, 1090100000],
                                [2620100000, 1090100000],
                            ]
                        ]
                    ],
                },
            }
        ],
        "TLM_FLIESSGEWAESSER": [
            {
                "uuid": "stream-1",
                "attributes": {"OBJEKTART": 4, "VERLAUF": 100},
                "geometry": {
                    "type": "MultiLineString",
                    "coordinates": [[[2620400000, 1090050000], [2620600000, 1090950000]]],
                },
            }
        ],
        "TLM_STRASSE": [
            {
                "uuid": "road-1",
                "attributes": {"BELAGSART": 100, "KUNSTBAUTE": 100, "OBJEKTART": 8},
                "geometry": {
                    "type": "MultiLineString",
                    "coordinates": [[[2620000000, 1090500000], [2621000000, 1090500000]]],
                },
            }
        ],
    }
    cls_02 = surfaces.class_grid(features, box, 0.2)
    cls_10_expected = surfaces.class_grid(features, box, 1.0)
    assert np.array_equal(downsample_surfaces_1m(cls_02), cls_10_expected)

    # Shadows 2.0 m preserves exact 4x4 mean lift (0..255)
    mask_05 = np.zeros((2000, 2000), dtype=np.uint8)
    mask_05[0:4, 0:4] = 255
    mask_05[4:8, 4:6] = 255  # 8 of 16 pixels lit -> mean 127.5 -> (8*255 + 8)//16 = 128
    shd_2m = downsample_shadows_2m(mask_05)
    assert shd_2m.shape == (500, 500) and shd_2m.dtype == np.uint8
    assert shd_2m[0, 0] == 255
    assert shd_2m[1, 1] == 128
    assert shd_2m[2, 2] == 0


def test_bilinear_height_2m_matches_exact_slope(tmp_path: Path):
    """`bilinear_height_2m` recovers an exact linear 50-degree slope at fractional points."""
    tile = "2615-1090"
    e0, n1 = 2615000.0, 1091000.0
    slope_e = float(np.tan(np.radians(50.0)))
    c_idx = np.arange(2001, dtype=np.float64)
    r_idx = np.arange(2001, dtype=np.float64)
    ee = e0 + 0.5 * c_idx[None, :]
    nn = n1 - 0.5 * r_idx[:, None]
    heights_05 = (1500.0 + slope_e * (ee - e0) + 0.3 * (nn - (n1 - 1000.0)) - 1000.0).astype("<f4")
    heights_2m = downsample_terrain_2m(heights_05)
    pts = [(2615100.75, 1090899.25), (2615251.25, 1090500.75), (2615888.75, 1090111.25)]
    sampled = bilinear_height_2m(
        heights_2m,
        tile,
        np.array([p[0] for p in pts]),
        np.array([p[1] for p in pts]),
    )
    for i, (e_val, n_val) in enumerate(pts):
        plane_y = 1500.0 + slope_e * (e_val - e0) + 0.3 * (n_val - (n1 - 1000.0)) - 1000.0
        assert abs(float(sampled[i]) - plane_y) < 1e-3


def test_cutout_mask_and_far_capture_shadows_parity():
    """Per-tile cutout mask leaves boundary finite & interior NaN; far shadows match alpine."""
    # L-shaped 3-tile cutout inside 60 x 50 km box (1201 x 1001 at 50 m)
    cut_tiles = ["2620-1090", "2621-1090", "2620-1091"]
    mask = cutout_mask_for_tiles(MUNICIPALITY_SURROUNDINGS_BOX, 50, cut_tiles)
    assert mask.shape == (1001, 1201)

    def idx(e_m: int, n_m: int) -> tuple[int, int]:
        return ((1120000 - n_m) // 50, (e_m - 2595000) // 50)

    # Strictly interior vertices are cut (True -> NaN)
    assert mask[idx(2620050, 1090050)]
    assert mask[idx(2620500, 1090500)]
    # Shared interior seam between 2620-1090 and 2621-1090 is strictly inside union -> cut
    assert mask[idx(2621000, 1090500)]
    # Shared interior seam between 2620-1090 and 2620-1091 is strictly inside union -> cut
    assert mask[idx(2620500, 1091000)]
    # Outer boundary vertices (including concave inner corner 2621000, 1091000) stay finite!
    assert not mask[idx(2620000, 1090000)]
    assert not mask[idx(2621000, 1091000)]
    assert not mask[idx(2622000, 1090500)]
    assert not mask[idx(2595000, 1120000)]

    # Far capture shadows bit-for-bit parity with alpine._far_cast_shadow + _far_own_shadow + inset
    box = (2620000, 2623000, 1090000, 1093000)
    cell_m = 10
    rows, cols = 300, 300
    rng = np.random.default_rng(13)
    heights = 1800.0 + rng.uniform(0.0, 2.0, size=(rows, cols))
    heights[180:200, 100:200] += 150.0  # casts shadow northwards
    absent = ["2622-1090", "2622-1091"]

    got = far_capture_shadows(
        heights,
        box,
        cell_m,
        absent,
        SUN_CFG["azimuth_grid_deg"],
        SUN_CFG["elevation_deg"],
        0.05,
    )
    expected_shadow = alpine._far_cast_shadow(
        heights, SUN_CFG["azimuth_grid_deg"], SUN_CFG["elevation_deg"], 0.05, float(cell_m)
    )
    expected_shadow |= alpine._far_own_shadow(
        heights, SUN_CFG["azimuth_grid_deg"], SUN_CFG["elevation_deg"], float(cell_m)
    )
    expected = shadows.inset(expected_shadow)
    # Zero out absent 2622-1090 (cols 200:300, rows 200:300) and 2622-1091 (cols 200:300, rows 100:200)
    expected[100:300, 200:300] = 0
    assert np.array_equal(got, expected)
    assert (got == 255).any() and (got == 0).any()


def test_derive_municipality_end_to_end_mixed_tiers_and_surroundings(tmp_path: Path):
    """End-to-end mixed-res municipality derivation across valley, outer Swiss, and Italian tiles."""
    datasets = load_datasets()
    # Pick 1 valley tile (2624-1096), 1 outer Swiss tile (2620-1090), 1 outer Italian absent tile (2619-1089)
    valley_tile = "2624-1096"
    outer_swiss = "2620-1090"
    outer_italian = "2619-1089"
    all_tiles = [outer_italian, outer_swiss, valley_tile]
    sur_box = (2616000, 2634000, 1085000, 1103000)  # 18 x 18 km strictly inside 4 10 km regio tiles

    world = _write_world(
        tmp_path / "config" / "world.json",
        {
            "municipality": {
                "e_min": 2619000.0,
                "e_max": 2625000.0,
                "n_min": 1089000.0,
                "n_max": 1097000.0,
            }
        },
        origin_e=2623000.0,
        origin_n=1096000.0,
        height_offset_m=1000.0,
    )
    world_sha = _sha(world.path.read_bytes())
    raw_root = tmp_path / "raw"
    source_root = tmp_path / "source"
    out_dir = tmp_path / "derived_municipality"

    # Populate swissaltiregio covering [2615000..2635000] x [1084000..1104000] (4 10 km tiles)
    regio_dir = raw_root / "swissaltiregio" / "2026-06"
    regio_dir.mkdir(parents=True, exist_ok=True)
    regio_tiles_lock: dict[str, dict] = {}
    regio_prov_tiles = []
    for re_km in (2615, 2625):
        for rn_km in (1084, 1094):
            rtile = f"{re_km}-{rn_km}"
            west_m, south_m = re_km * 1000, rn_km * 1000
            xs = west_m + 5 + 10 * np.arange(1000, dtype=np.int64)
            ys = south_m + 5 + 10 * np.arange(1000, dtype=np.int64)
            gx, gy = np.meshgrid(xs, ys)
            # Steep south slope + varied heights across 100 m altitude bands
            zz = 150000 + (gx - 2615000) * 10 + (gy - 1084000) * 15
            pts = list(
                zip(gx.ravel().tolist(), gy.ravel().tolist(), zz.ravel().tolist(), strict=True)
            )
            zbytes = xyz_zip(member_name(rtile), xyz_text(pts), deflated=True)
            zname = zip_name(rtile)
            (regio_dir / zname).write_bytes(zbytes)
            zsha = _sha(zbytes)
            regio_tiles_lock[rtile] = {"file": zname, "sha256": zsha}
            regio_prov_tiles.append({"file": zname, "sha256": zsha, "tile": rtile})
    (regio_dir / "provenance.json").write_text(
        json.dumps(
            {
                "attribution": datasets["swissaltiregio"]["attribution"],
                "collection": datasets["swissaltiregio"]["collection"],
                "dataset": "swissaltiregio",
                "edition": "2026-06",
                "resolution_m": 10,
                "schema": 1,
                "tiles": sorted(regio_prov_tiles, key=lambda x: x["tile"]),
            },
            indent=2,
        ),
        encoding="utf-8",
    )

    # Populate swissimage_far for 20x20 km (mark E < 2620000 as absent Italian cells)
    far_dir = raw_root / "swissimage_far" / "2023"
    far_locked: dict[str, dict] = {}
    far_absent: list[str] = []
    far_tile_img = np.full((500, 500, 3), (40, 120, 60), dtype=np.uint8)
    for e_km in range(2615, 2635):
        for n_km in range(1084, 1104):
            ftile = f"{e_km}-{n_km}"
            if e_km < 2620:
                far_absent.append(ftile)
            else:
                fname = f"swissimage-dop10_2023_{ftile}_2_2056.tif"
                fsha = _write_rgb_geotiff(far_dir / fname, ftile, far_tile_img, res=2.0)
                far_locked[ftile] = {"file": fname, "sha256": fsha}
    far_absent.sort()
    _write_prov(
        far_dir,
        "swissimage_far",
        datasets["swissimage_far"],
        far_locked,
        absent=far_absent,
    )

    # Lock matching synthetic files
    lock = {
        "schema": 1,
        "datasets": {
            "sentinel2_l2a": {
                "collection": datasets["sentinel2_l2a"]["collection"],
                "edition": datasets["sentinel2_l2a"]["edition"],
                "resolution_m": datasets["sentinel2_l2a"]["resolution_m"],
                "scenes": {"S2A_TEST": {"file": "S2A_TEST.tif", "sha256": "9" * 64}},
            },
            "swissalti3d": {
                "collection": datasets["swissalti3d"]["collection"],
                "edition": "2024",
                "resolution_m": 0.5,
                "tiles": {
                    t: {"file": f"alti_{t}.tif", "sha256": "a" * 64}
                    for t in (outer_swiss, valley_tile)
                },
                "absent": [outer_italian],
            },
            "swissbuildings3d": {
                "collection": datasets["swissbuildings3d"]["collection"],
                "edition": "2020",
                "sheets": {"1348-12": {"file": "1348-12.gdb.zip", "sha256": "b" * 64}},
            },
            "swissimage": {
                "collection": datasets["swissimage"]["collection"],
                "edition": "2023",
                "resolution_m": 0.1,
                "tiles": {
                    t: {"file": f"photo_{t}.tif", "sha256": "c" * 64}
                    for t in (outer_swiss, valley_tile)
                },
                "absent": [outer_italian],
            },
            "swisssurface3d": {
                "collection": datasets["swisssurface3d"]["collection"],
                "resolution_m": 0.5,
                "tiles": {
                    t: {"edition": "2021", "file": f"surf_{t}.tif", "sha256": "d" * 64}
                    for t in (outer_swiss, valley_tile)
                },
                "absent": [outer_italian],
            },
            "swisstlm3d": {
                "collection": datasets["swisstlm3d"]["collection"],
                "edition": "2026-02",
                "file": "tlm.zip",
                "sha256": "e" * 64,
            },
            "swissaltiregio": {
                "collection": datasets["swissaltiregio"]["collection"],
                "edition": "2026-06",
                "resolution_m": 10,
                "tiles": regio_tiles_lock,
            },
            "swissimage_far": {
                "absent": far_absent,
                "collection": datasets["swissimage_far"]["collection"],
                "edition": "2023",
                "resolution_m": 2,
                "tiles": far_locked,
            },
        },
    }

    alti_entry_sha = entry_sha256(lock["datasets"]["swissalti3d"])
    regio_entry_sha = entry_sha256(lock["datasets"]["swissaltiregio"])
    photo_entry_sha = entry_sha256(lock["datasets"]["swissimage"])
    sentinel_entry_sha = entry_sha256(lock["datasets"]["sentinel2_l2a"])
    tlm_entry_sha = entry_sha256(lock["datasets"]["swisstlm3d"])
    surface_entry_sha = entry_sha256(lock["datasets"]["swisssurface3d"])
    buildings_entry_sha = entry_sha256(lock["datasets"]["swissbuildings3d"])
    roofs_entry_sha = entries_sha256(lock, ("swissbuildings3d", "swissimage"))

    # Populate source_root per-tile caches directly (testing derive_municipality cleanly)
    # 1. source_terrain
    (source_root / "terrain").mkdir(parents=True, exist_ok=True)
    for idx, tile in enumerate(all_tiles):
        arr = np.full((2001, 2001), 500.0 + idx * 100.0, dtype="<f4")
        # Add 50-degree slope on outer_swiss
        if tile == outer_swiss:
            c_idx = np.broadcast_to(np.arange(2001, dtype=np.float64)[None, :], (2001, 2001))
            arr = (600.0 + np.tan(np.radians(50.0)) * 0.5 * c_idx).astype("<f4")
        raw_f32 = arr.tobytes()
        (source_root / "terrain" / f"{tile}.f32").write_bytes(raw_f32)
        src_name = "swissaltiregio" if tile == outer_italian else "swissalti3d"
        (source_root / "terrain" / f"{tile}.json").write_text(
            json.dumps(
                {
                    "columns": 2001,
                    "entry_sha256": regio_entry_sha if tile == outer_italian else alti_entry_sha,
                    "rows": 2001,
                    "sha256": _sha(raw_f32),
                    "source": src_name,
                    "spacing_m": 0.5,
                    "tile": tile,
                    "world_sha256": world_sha,
                },
                indent=2,
            ),
            encoding="utf-8",
        )

    # 2. source_photo
    (source_root / "photo").mkdir(parents=True, exist_ok=True)
    for idx, tile in enumerate(all_tiles):
        px = np.full((5000, 5000, 3), 100 + idx * 20, dtype=np.uint8)
        jpg = photo.encode_jpeg(px)
        (source_root / "photo" / f"{tile}.jpg").write_bytes(jpg)
        (source_root / "photo" / f"{tile}.json").write_text(
            json.dumps(
                {
                    "cell_m": 0.2,
                    "columns": 5000,
                    "entry_sha256": sentinel_entry_sha
                    if tile == outer_italian
                    else photo_entry_sha,
                    "pixels_sha256": _sha(px.tobytes()),
                    "rows": 5000,
                    "sha256": _sha(jpg),
                    "source": "sentinel2_l2a" if tile == outer_italian else "swissimage",
                    "tile": tile,
                    "world_sha256": world_sha,
                },
                indent=2,
            ),
            encoding="utf-8",
        )

    # 3. source_surfaces
    (source_root / "surfaces").mkdir(parents=True, exist_ok=True)
    for tile in all_tiles:
        cls = np.zeros((5000, 5000), dtype=np.uint8)
        cls[100:200, 100:200] = 4  # road
        flw = np.zeros((500, 500), dtype=np.uint8)
        flw[10:20, 10:20] = 61  # east flow
        c_png = surfaces.png_l8(cls, surfaces.ROAD, what="classes")
        f_png = surfaces.png_l8(flw, surfaces.FLOW_CODES, what="flow codes")
        (source_root / "surfaces" / f"{tile}_classes.png").write_bytes(c_png)
        (source_root / "surfaces" / f"{tile}_flow.png").write_bytes(f_png)
        (source_root / "surfaces" / f"{tile}.json").write_text(
            json.dumps(
                {
                    "cell_m": 0.2,
                    "classes": dict(surfaces.CLASSES),
                    "classes_file": f"{tile}_classes.png",
                    "classes_pixels_sha256": _sha(cls.tobytes()),
                    "classes_sha256": _sha(c_png),
                    "columns": 5000,
                    "entry_sha256": tlm_entry_sha,
                    "flow_cell_m": 2.0,
                    "flow_columns": 500,
                    "flow_encoding": surfaces.FLOW_ENCODING,
                    "flow_file": f"{tile}_flow.png",
                    "flow_pixels_sha256": _sha(flw.tobytes()),
                    "flow_rows": 500,
                    "flow_sha256": _sha(f_png),
                    "lv95_box": {
                        "e_max": float(int(tile.split("-")[0]) * 1000 + 1000),
                        "e_min": float(int(tile.split("-")[0]) * 1000),
                        "n_max": float(int(tile.split("-")[1]) * 1000 + 1000),
                        "n_min": float(int(tile.split("-")[1]) * 1000),
                    },
                    "rows": 5000,
                    "source": {
                        "attribution": datasets["swisstlm3d"]["attribution"],
                        "collection": datasets["swisstlm3d"]["collection"],
                        "dataset": "swisstlm3d",
                        "edition": datasets["swisstlm3d"]["edition"],
                        "file": "tlm.zip",
                        "sha256": "d" * 64,
                    },
                    "tile": tile,
                    "world_sha256": world_sha,
                },
                indent=2,
            ),
            encoding="utf-8",
        )

    # 4. source_shadows
    (source_root / "shadows").mkdir(parents=True, exist_ok=True)
    for tile in all_tiles:
        msk = np.zeros((2000, 2000), dtype=np.uint8)
        if tile != outer_italian:
            msk[100:200, 100:200] = 255
        s_png = shadows.png_mask(msk)
        (source_root / "shadows" / f"{tile}.png").write_bytes(s_png)
        (source_root / "shadows" / f"{tile}.json").write_text(
            json.dumps(
                {
                    "cell_m": 0.5,
                    "columns": 2000,
                    "entry_sha256": surface_entry_sha,
                    "file": f"shadows/{tile}.png",
                    "format": shadows.FORMAT,
                    "halo_tiles": [] if tile == outer_italian else [tile],
                    "lv95_box": {
                        "e_max": float(int(tile.split("-")[0]) * 1000 + 1000),
                        "e_min": float(int(tile.split("-")[0]) * 1000),
                        "n_max": float(int(tile.split("-")[1]) * 1000 + 1000),
                        "n_min": float(int(tile.split("-")[1]) * 1000),
                    },
                    "pixels_sha256": _sha(msk.tobytes()),
                    "rows": 2000,
                    "sha256": _sha(s_png),
                    "source": "absent" if tile == outer_italian else "swisssurface3d",
                    "sun": dict(SUN_CFG),
                    "threshold_m": 0.05,
                    "tile": tile,
                    "world_sha256": world_sha,
                },
                indent=2,
            ),
            encoding="utf-8",
        )

    # 5. source_buildings & source_roofs (valley has 1 building; outer tiles are empty)
    (source_root / "buildings").mkdir(parents=True, exist_ok=True)
    (source_root / "roofs").mkdir(parents=True, exist_ok=True)
    for tile in all_tiles:
        e_km, n_km = (int(p) for p in tile.split("-"))
        box_dict = {
            "e_max": float((e_km + 1) * 1000),
            "e_min": float(e_km * 1000),
            "n_max": float((n_km + 1) * 1000),
            "n_min": float(n_km * 1000),
        }
        if tile == valley_tile:
            pos = np.array(
                [[1000.0, 500.0, 0.0], [1005.0, 500.0, 0.0], [1000.0, 500.0, -5.0]], dtype="<f4"
            )
            idx = np.array([[0, 1, 2]], dtype="<u4")
            b_bytes = pos.tobytes() + idx.tobytes()
            b_meta = {
                "absent_sheets": [],
                "building_count": 1,
                "buildings": [
                    {
                        "bounds_lv95": {**box_dict, "h_max": 1500.0, "h_min": 1500.0},
                        "centre_lv95": {"e": 2624500.0, "n": 1096500.0},
                        "face_count": 1,
                        "face_start": 0,
                        "objektart": "Gebaeude",
                        "uuid": "b-valley",
                        "vertex_count": 3,
                        "vertex_start": 0,
                    }
                ],
                "entry_sha256": buildings_entry_sha,
                "file": f"buildings/{tile}.bin",
                "format": buildings.FORMAT,
                "lv95_box": box_dict,
                "schema": 1,
                "sha256": _sha(b_bytes),
                "sheets": ["1348-12"],
                "tile": tile,
                "triangle_count": 1,
                "vertex_count": 3,
                "world_sha256": world_sha,
            }
            r_buildings = [
                {
                    "roof": "808080",
                    "roof_pixels": 25,
                    "triangles": 1,
                    "uuid": "b-valley",
                    "vertices": 3,
                }
            ]
        else:
            b_bytes = b""
            b_meta = {
                "absent_sheets": ["1348-12"] if tile == outer_italian else [],
                "building_count": 0,
                "buildings": [],
                "entry_sha256": buildings_entry_sha,
                "file": f"buildings/{tile}.bin",
                "format": buildings.FORMAT,
                "lv95_box": box_dict,
                "schema": 1,
                "sha256": _sha(b_bytes),
                "sheets": [],
                "tile": tile,
                "triangle_count": 0,
                "vertex_count": 0,
                "world_sha256": world_sha,
            }
            r_buildings = []
        (source_root / "buildings" / f"{tile}.bin").write_bytes(b_bytes)
        (source_root / "buildings" / f"{tile}.json").write_text(
            json.dumps(b_meta, indent=2), encoding="utf-8"
        )
        (source_root / "roofs" / f"{tile}.json").write_text(
            json.dumps(
                {
                    "buildings": r_buildings,
                    "entry_sha256": roofs_entry_sha,
                    "format": roofs.FORMAT,
                    "lv95_box": box_dict,
                    "source": {
                        "buildings": {
                            "attribution": "© swisstopo",
                            "collection": datasets["swissbuildings3d"]["collection"],
                            "dataset": "swissbuildings3d",
                            "edition": "2020",
                            "sheets": [],
                        },
                        "photo": {
                            "attribution": "© swisstopo",
                            "collection": datasets["swissimage"]["collection"],
                            "dataset": "swissimage",
                            "edition": "2023",
                            "resolution_m": 0.1,
                            "tiles": [{"sha256": "0" * 64, "tile": tile}] if r_buildings else [],
                        },
                    },
                    "tile": tile,
                    "world_sha256": world_sha,
                },
                indent=2,
            ),
            encoding="utf-8",
        )

    # 6. source_bridges (valley and outer_swiss have one bridge chunk, outer_italian empty)
    (source_root / "bridges").mkdir(parents=True, exist_ok=True)
    for tile in all_tiles:
        e_km, n_km = (int(p) for p in tile.split("-"))
        box_dict = {
            "e_max": float((e_km + 1) * 1000),
            "e_min": float(e_km * 1000),
            "n_max": float((n_km + 1) * 1000),
            "n_min": float(n_km * 1000),
        }
        if tile == outer_italian:
            br_bytes = b""
            br_verts, br_tris, br_count = 0, 0, 0
        else:
            p0 = (e_km * 1000.0 + 200.0, n_km * 1000.0 + 300.0, 1500.0)
            p1 = (e_km * 1000.0 + 220.0, n_km * 1000.0 + 300.0, 1500.0)
            mesh = bridges.extrude_bridge_polyline([p0, p1], 6.0, 0.8, world)
            assert mesh is not None
            br_bytes, br_verts, br_tris = bridges.pack_chunk([mesh])
            br_count = 1
        (source_root / "bridges" / f"{tile}.bin").write_bytes(br_bytes)
        (source_root / "bridges" / f"{tile}.json").write_text(
            json.dumps(
                {
                    "bridges": br_count,
                    "entry_sha256": tlm_entry_sha,
                    "file": f"bridges/{tile}.bin",
                    "format": bridges.FORMAT,
                    "lv95_box": box_dict,
                    "sha256": _sha(br_bytes),
                    "source": "absent" if tile == outer_italian else "swisstlm3d",
                    "tile": tile,
                    "triangles": br_tris,
                    "vertices": br_verts,
                    "world_sha256": world_sha,
                },
                indent=2,
            ),
            encoding="utf-8",
        )

    # 6b. source_infrastructure (valley and outer_swiss have one chunk, outer_italian empty)
    (source_root / "infrastructure").mkdir(parents=True, exist_ok=True)
    for tile in all_tiles:
        e_km, n_km = (int(p) for p in tile.split("-"))
        box_dict = {
            "e_max": float((e_km + 1) * 1000),
            "e_min": float(e_km * 1000),
            "n_max": float((n_km + 1) * 1000),
            "n_min": float(n_km * 1000),
        }
        counts = infrastructure.empty_counts()
        if tile == outer_italian:
            inf_bytes = b""
            inf_verts, inf_tris = 0, 0
            inf_file = None
            inf_sha = None
        else:
            box_mesh = infrastructure.make_box(
                e_km * 1000.0 + 250.0,
                n_km * 1000.0 + 350.0,
                1500.0,
                1502.0,
                1.0,
                1.0,
                world,
                (180, 180, 180, infrastructure.MAT_STEEL),
            )
            assert box_mesh is not None
            inf_bytes, inf_verts, inf_tris = infrastructure.pack_chunk([box_mesh])
            inf_file = f"{tile}.bin"
            inf_sha = _sha(inf_bytes)
            counts["railways"] = 1
            (source_root / "infrastructure" / inf_file).write_bytes(inf_bytes)
        (source_root / "infrastructure" / f"{tile}.json").write_text(
            json.dumps(
                {
                    "counts": counts,
                    "entry_sha256": tlm_entry_sha,
                    "file": inf_file,
                    "format": infrastructure.FORMAT,
                    "landmarks": [],
                    "lv95_box": box_dict,
                    "sha256": inf_sha,
                    "source": infrastructure._tlm_source(datasets, lock["datasets"]["swisstlm3d"]),
                    "tile": tile,
                    "triangles": inf_tris,
                    "vertices": inf_verts,
                    "world_sha256": world_sha,
                },
                indent=2,
            ),
            encoding="utf-8",
        )

    # Sentinel-2 mosaic for sur_box (1800 x 1800 at 10 m) with a small nodata corner to test fallback
    s_pixels = np.full((1800, 1800, 3), (90, 110, 130), dtype=np.uint8)
    s_valid = np.ones((1800, 1800), dtype=bool)
    s_valid[0:50, 0:50] = False
    s_pixels[0:50, 0:50] = 0
    s_mosaic = sentinel.SentinelMosaic(pixels=s_pixels, valid=s_valid)

    shd_cfg = {
        "schema": 1,
        "cell_m": 0.5,
        "march_cell_m": 1,
        "sun": dict(SUN_CFG),
        "threshold_m": 0.05,
        "areas": {
            "village": {
                "computed_for": {"inputs_sha256": "0" * 64, "world_sha256": "0" * 64},
                "expected_pixels_sha256": "0" * 64,
                "expected_png_sha256": "0" * 64,
            }
        },
    }

    summary = derive_municipality(
        world,
        datasets,
        lock,
        source_root,
        raw_root,
        out_dir,
        tiles=all_tiles,
        valley_tiles=[valley_tile],
        shadows_config=shd_cfg,
        sentinel_input=s_mosaic,
        surroundings_box=sur_box,
        workers=1,
    )

    # Verify summary & sidecar file on disk
    summary_path = out_dir / DERIVED_SUMMARY_FILE
    assert summary_path.is_file()
    loaded = json.loads(summary_path.read_text("utf-8"))
    assert loaded == summary
    assert loaded["valley_tiles"] == [valley_tile]
    assert loaded["outer_tiles"] == [outer_italian, outer_swiss]
    assert loaded["tiers"] == {
        outer_italian: "outer",
        outer_swiss: "outer",
        valley_tile: "valley",
    }

    # Verify every file SHA-256 recorded in municipality_derived.json
    for rel, expected_sha in loaded["files"].items():
        assert _sha((out_dir / rel).read_bytes()) == expected_sha, rel

    # Verify mixed-res dimensions
    assert (out_dir / "terrain" / f"{valley_tile}.f32").stat().st_size == 2001 * 2001 * 4
    assert (out_dir / "terrain" / f"{outer_swiss}.f32").stat().st_size == 501 * 501 * 4
    assert (out_dir / "terrain" / f"{outer_italian}.f32").stat().st_size == 501 * 501 * 4

    with Image.open(out_dir / "photo" / f"{valley_tile}.jpg") as im:
        assert im.size == (5000, 5000)
    with Image.open(out_dir / "photo" / f"{outer_swiss}.jpg") as im:
        assert im.size == (1000, 1000)

    assert surfaces.read_png_l8(
        (out_dir / "surfaces" / f"{valley_tile}_classes.png").read_bytes()
    ).shape == (5000, 5000)
    assert surfaces.read_png_l8(
        (out_dir / "surfaces" / f"{outer_swiss}_classes.png").read_bytes()
    ).shape == (1000, 1000)
    assert surfaces.read_png_l8(
        (out_dir / "surfaces" / f"{outer_swiss}_flow.png").read_bytes()
    ).shape == (500, 500)

    assert surfaces.read_png_l8(
        (out_dir / "shadows" / f"{valley_tile}.png").read_bytes()
    ).shape == (2000, 2000)
    assert surfaces.read_png_l8(
        (out_dir / "shadows" / f"{outer_swiss}.png").read_bytes()
    ).shape == (500, 500)

    # Empty building & bridge chunks skipped cleanly
    b_block = json.loads((out_dir / "buildings" / "municipality.json").read_text("utf-8"))
    assert [c["tile"] for c in b_block["chunks"]] == [valley_tile]
    assert not (out_dir / "buildings" / f"{outer_swiss}.bin").exists()
    assert not (out_dir / "buildings" / f"{outer_italian}.bin").exists()

    r_block = json.loads((out_dir / "roofs" / "municipality.json").read_text("utf-8"))
    assert [c["tile"] for c in r_block["chunks"]] == [valley_tile]

    br_block = json.loads((out_dir / "bridges" / "municipality.json").read_text("utf-8"))
    assert [c["tile"] for c in br_block["chunks"]] == [outer_swiss, valley_tile]
    assert not (out_dir / "bridges" / f"{outer_italian}.bin").exists()

    inf_block = json.loads((out_dir / "infrastructure" / "municipality.json").read_text("utf-8"))
    assert [c["tile"] for c in inf_block["chunks"]] == [outer_swiss, valley_tile]
    assert inf_block["counts"]["railways"] == 2
    assert not (out_dir / "infrastructure" / f"{outer_italian}.bin").exists()

    # Surroundings heights NaN cutout, Sentinel-2 attribution + nodata-only band fallback, far shadows
    sur_h = json.loads((out_dir / "surroundings" / "municipality.json").read_text("utf-8"))
    assert sur_h["cut_tiles"] == all_tiles
    assert (out_dir / "surroundings" / "municipality.f32").stat().st_size == 361 * 361 * 4
    sur_c = json.loads((out_dir / "surroundings" / "municipality_colour.json").read_text("utf-8"))
    assert sentinel.ATTRIBUTION in sur_c["colour_source"]["attribution"]
    # Only the 50x50 nodata corner fell back to 100 m band fill -> 2500 / 3240000
    assert sur_c["filled_fraction"] == pytest.approx(2500 / (1800 * 1800))
    assert sur_c["sentinel_filled_fraction"] > 0.2
    sur_s = json.loads((out_dir / "surroundings" / "municipality_shadows.json").read_text("utf-8"))
    far_mask = surfaces.read_png_l8(
        (out_dir / "surroundings" / "municipality_shadows.png").read_bytes()
    )
    assert far_mask.shape == (1800, 1800)
    assert sur_s["cell_m"] == 10.0
    # Absent western strip (E < 2620000 -> cols < 400) must be zeroed
    assert not far_mask[:, :400].any()

    # When Sentinel-2 fills zero pixels (all uncovered pixels are nodata), no Sentinel attribution
    zero_valid = np.zeros_like(s_valid)
    no_s2_out = tmp_path / "derived_no_s2"
    derive_municipality(
        world,
        datasets,
        lock,
        source_root,
        raw_root,
        no_s2_out,
        tiles=all_tiles,
        valley_tiles=[valley_tile],
        shadows_config=shd_cfg,
        sentinel_input=sentinel.SentinelMosaic(pixels=s_pixels, valid=zero_valid),
        surroundings_box=sur_box,
        workers=1,
    )
    sur_c_no_s2 = json.loads(
        (no_s2_out / "surroundings" / "municipality_colour.json").read_text("utf-8")
    )
    assert sur_c_no_s2["sentinel_filled_fraction"] == 0.0
    assert sentinel.ATTRIBUTION not in sur_c_no_s2["colour_source"]["attribution"]

    # Stale sidecar entry_sha256 is refused across every source subsystem
    for subdir in (
        "terrain",
        "photo",
        "surfaces",
        "shadows",
        "buildings",
        "roofs",
        "bridges",
        "infrastructure",
    ):
        sidecar_path = source_root / subdir / f"{valley_tile}.json"
        original = sidecar_path.read_text(encoding="utf-8")
        tampered = json.loads(original)
        tampered["entry_sha256"] = "0" * 64
        sidecar_path.write_text(json.dumps(tampered, indent=2), encoding="utf-8")
        try:
            with pytest.raises(DeriveError, match="lock entry"):
                derive_municipality(
                    world,
                    datasets,
                    lock,
                    source_root,
                    raw_root,
                    tmp_path / f"stale_{subdir}",
                    tiles=all_tiles,
                    valley_tiles=[valley_tile],
                    shadows_config=shd_cfg,
                    sentinel_input=s_mosaic,
                    surroundings_box=sur_box,
                    workers=1,
                )
        finally:
            sidecar_path.write_text(original, encoding="utf-8")


def test_derive_refusals_and_cli(tmp_path: Path):
    """Refuses rotated axes, invalid workers, missing/corrupt files; CLI handles errors cleanly."""
    datasets = load_datasets()
    bad_world = _write_world(
        tmp_path / "bad_world.json",
        {
            "village": {
                "e_min": 2623000.0,
                "e_max": 2624000.0,
                "n_min": 1095000.0,
                "n_max": 1096000.0,
            }
        },
        axes={"x": "+n", "y": "+h", "z": "+e"},
    )
    with pytest.raises(DeriveError, match="axes"):
        derive_area(
            bad_world,
            datasets,
            {"schema": 1, "datasets": {}},
            tmp_path,
            tmp_path / "out",
            area="village",
        )

    good_world = _write_world(
        tmp_path / "good_world.json",
        {
            "village": {
                "e_min": 2623000.0,
                "e_max": 2624000.0,
                "n_min": 1095000.0,
                "n_max": 1096000.0,
            }
        },
    )
    with pytest.raises(DeriveError, match="workers"):
        derive_municipality(
            good_world,
            datasets,
            {"schema": 1, "datasets": {}},
            tmp_path,
            tmp_path,
            tmp_path / "out",
            tiles=["2623-1095"],
            workers=0,
        )

    # CLI failure returns exit code 1 cleanly without traceback
    rc = main(
        [
            "--target",
            "area",
            "--area",
            "village",
            "--world",
            str(bad_world.path),
            "--source-root",
            str(tmp_path / "missing_src"),
            "--out",
            str(tmp_path / "cli_out"),
        ]
    )
    assert rc == 1
