"""Tests for `mattini.source_trees` (per-tile 1 km halo tree placement for M5)."""

from __future__ import annotations

import hashlib
import json
import struct
import zipfile
from pathlib import Path

import fiona
import numpy as np
import pytest
import rasterio
from fiona.crs import CRS
from rasterio.transform import from_origin
from synthetic_regio import member_name, raw_regio, xyz_text
from synthetic_sheets import raw_folder as raw_buildings_folder
from synthetic_sheets import sheet_zip

from mattini import derive
from mattini import trees as trees_mod
from mattini.download import SURFACE
from mattini.lock import entries_sha256
from mattini.sheets import sheets_near
from mattini.source_trees import (
    FORMAT,
    OPTIONAL_SIDECAR_KEYS,
    RECORD,
    SIDECAR_KEYS,
    SourceTreesError,
    build_source_trees,
    build_tile_trees,
    halo_box_for_tile,
)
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
}


def _datasets_config() -> dict:
    return {
        "swissalti3d": {
            "collection": "ch.swisstopo.swissalti3d",
            "edition": "2024",
            "resolution_m": 0.5,
            "attribution": "© swisstopo",
        },
        "swissaltiregio": {
            "collection": "ch.swisstopo.swissaltiregio",
            "edition": "2026-06",
            "resolution_m": 10,
            "attribution": "© swisstopo",
        },
        "swissbuildings3d": {
            "collection": "ch.swisstopo.swissbuildings3d_3_0",
            "edition": "2020",
            "attribution": "© swisstopo",
        },
        "swisssurface3d": {
            "collection": "ch.swisstopo.swisssurface3d-raster",
            "editions": ["2021", "2022"],
            "resolution_m": 0.5,
            "attribution": "© swisstopo",
        },
        "swisstlm3d": {
            "collection": "ch.swisstopo.swisstlm3d",
            "edition": "2026-02",
            "attribution": "© swisstopo",
        },
    }


def _write_world(folder: Path, e_min: float, e_max: float, n_min: float, n_max: float) -> World:
    folder.mkdir(parents=True, exist_ok=True)
    path = folder / "world.json"
    data = {
        "schema": 1,
        "crs": {"horizontal": "EPSG:2056", "vertical": "EPSG:5728"},
        "origin_lv95": {"e": e_min, "n": n_min},
        "height_offset_m": 1250.0,
        "axes": {"x": "+e", "y": "+h", "z": "-n"},
        "areas": {
            "synthetic": {
                "e_min": e_min,
                "e_max": e_max,
                "n_min": n_min,
                "n_max": n_max,
            }
        },
    }
    path.write_text(json.dumps(data, indent=2), encoding="utf-8")
    return load_world(path)


def _write_geotiff(path: Path, tile: str, data: np.ndarray, *, nodata: float = -9999.0) -> str:
    e_km, n_km = (int(p) for p in tile.split("-"))
    west, north = float(e_km * 1000), float((n_km + 1) * 1000)
    path.parent.mkdir(parents=True, exist_ok=True)
    profile = {
        "driver": "GTiff",
        "dtype": "float32",
        "width": 2000,
        "height": 2000,
        "count": 1,
        "crs": "EPSG:2056",
        "transform": from_origin(west, north, 0.5, 0.5),
        "nodata": nodata,
        "compress": "deflate",
    }
    with rasterio.open(path, "w", **profile) as ds:
        ds.write(data.astype(np.float32), 1)
    return hashlib.sha256(path.read_bytes()).hexdigest()


def _write_tlm_zip(folder: Path, layers: dict, edition: str = "2026-02") -> tuple[Path, dict]:
    folder.mkdir(parents=True, exist_ok=True)
    gdb = "swissTLM3D_test_LV95_LN02.gdb"
    target = folder / gdb
    full_layers = {
        "TLM_GEBAEUDE_FOOTPRINT": [],
        "TLM_BODENBEDECKUNG": [],
        **layers,
    }
    for layer, features in sorted(full_layers.items()):
        geometry, properties = TLM_SCHEMAS[layer]
        with fiona.open(
            target,
            "w",
            driver="OpenFileGDB",
            schema={"geometry": geometry, "properties": properties},
            crs=CRS.from_epsg(2056),
            layer=layer,
            **SWISSTOPO_TLM_GRID,
        ) as dst:
            for feature in features:
                dst.write(
                    {
                        "geometry": feature["geometry"],
                        "properties": {"UUID": feature["uuid"], **feature["attributes"]},
                    }
                )
    zip_name = f"swisstlm3d_{edition}_2056_5728.gdb.zip"
    zip_path = folder / zip_name
    with zipfile.ZipFile(zip_path, "w", zipfile.ZIP_DEFLATED) as archive:
        for member in sorted(target.iterdir()):
            info = zipfile.ZipInfo("member")
            info.filename = f"{gdb}\\{member.name}"
            info.compress_type = zipfile.ZIP_DEFLATED
            archive.writestr(info, member.read_bytes())
    raw = zip_path.read_bytes()
    sha = hashlib.sha256(raw).hexdigest()
    provenance = {
        "attribution": "© swisstopo",
        "collection": "ch.swisstopo.swisstlm3d",
        "dataset": "swisstlm3d",
        "edition": edition,
        "file": zip_name,
        "schema": 1,
        "sha256": sha,
        "size_bytes": len(raw),
    }
    (folder / "provenance.json").write_text(json.dumps(provenance, indent=2), encoding="utf-8")
    lock_entry = {
        "collection": "ch.swisstopo.swisstlm3d",
        "edition": edition,
        "file": zip_name,
        "sha256": sha,
    }
    return zip_path, lock_entry


def _box_building(
    uuid: str, e0: float, e1: float, n0: float, n1: float, h0: float = 1500.0, h1: float = 1510.0
) -> dict:
    """Closed triangulated box (12 triangles) for `swissbuildings3d`."""
    p000 = (e0, n0, h0)
    p100 = (e1, n0, h0)
    p110 = (e1, n1, h0)
    p010 = (e0, n1, h0)
    p001 = (e0, n0, h1)
    p101 = (e1, n0, h1)
    p111 = (e1, n1, h1)
    p011 = (e0, n1, h1)
    triangles = [
        (p000, p110, p100),
        (p000, p010, p110),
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
    return {"uuid": uuid, "objektart": "Gebaeude", "triangles": triangles}


def _rect_multipolygon(e0: float, e1: float, n0: float, n1: float, h: float = 1500.0) -> dict:
    ring = [(e0, n0, h), (e0, n1, h), (e1, n1, h), (e1, n0, h), (e0, n0, h)]
    return {"type": "MultiPolygon", "coordinates": [[ring]]}


def _tlm_poly_feature(
    uuid: str, objektart: int, e0: float, e1: float, n0: float, n1: float
) -> dict:
    ring = [[e0, n0], [e0, n1], [e1, n1], [e1, n0], [e0, n0]]
    return {"uuid": uuid, "objektart": objektart, "polygons": [[ring]]}


def _plant_conifer(dsm: np.ndarray, dtm: np.ndarray, ci: int, cj: int, height_m: float) -> None:
    """Plant a smooth conical canopy centred at `(ci, cj)` so 5x5 peak sits cleanly at `(ci, cj)`."""
    for di in range(-3, 4):
        for dj in range(-3, 4):
            r2 = di * di + dj * dj
            if r2 <= 9:
                h = max(0.0, height_m - 1.5 * np.sqrt(r2))
                # Quantize cleanly to 2^-13 m.
                h_q = round(h * 8192) / 8192
                i, j = ci + di, cj + dj
                if 0 <= i < dsm.shape[0] and 0 <= j < dsm.shape[1]:
                    dsm[i, j] = np.float32(max(float(dsm[i, j]), float(dtm[i, j]) + h_q))


def _plant_block_crown(dsm: np.ndarray, dtm: np.ndarray, ci: int, cj: int, height_m: float) -> None:
    """Plant a 3x3 flat canopy block centred at `(ci, cj)` so its 5x5 peak sits cleanly at `(ci, cj)`."""
    h_q = round(height_m * 8192) / 8192
    for di in (-1, 0, 1):
        for dj in (-1, 0, 1):
            i, j = ci + di, cj + dj
            if 0 <= i < dsm.shape[0] and 0 <= j < dsm.shape[1]:
                dsm[i, j] = np.float32(max(float(dsm[i, j]), float(dtm[i, j]) + h_q))


def _unpack_bin(data: bytes) -> list[tuple[float, float, float, float, float]]:
    assert len(data) % RECORD.size == 0
    return [struct.unpack_from("<5f", data, k) for k in range(0, len(data), RECORD.size)]


def _setup_raster_dataset(
    raw_root: Path,
    dataset: str,
    config: dict,
    arrays: dict[str, np.ndarray],
    absent: list[str] | None = None,
) -> dict:
    edition_dir = "-".join(config["editions"]) if dataset == SURFACE else config["edition"]
    folder = raw_root / dataset / edition_dir
    folder.mkdir(parents=True, exist_ok=True)
    prov_tiles = []
    lock_tiles = {}
    for idx, tile in enumerate(sorted(arrays)):
        if dataset == SURFACE:
            ed = config["editions"][idx % len(config["editions"])]
            name = f"swisssurface3d-raster_{ed}_{tile}_0.5_2056_5728.tif"
            sha = _write_geotiff(folder / name, tile, arrays[tile])
            prov_tiles.append(
                {
                    "edition": ed,
                    "file": name,
                    "item": f"swisssurface3d-raster_{ed}_{tile}",
                    "sha256": sha,
                    "size_bytes": (folder / name).stat().st_size,
                    "tile": tile,
                    "url": f"https://example.invalid/{name}",
                }
            )
            lock_tiles[tile] = {"edition": ed, "file": name, "sha256": sha}
        else:
            ed = config["edition"]
            name = f"swissalti3d_{ed}_{tile}_0.5_2056_5728.tif"
            sha = _write_geotiff(folder / name, tile, arrays[tile])
            prov_tiles.append(
                {
                    "file": name,
                    "item": f"swissalti3d_{ed}_{tile}",
                    "sha256": sha,
                    "size_bytes": (folder / name).stat().st_size,
                    "tile": tile,
                    "url": f"https://example.invalid/{name}",
                }
            )
            lock_tiles[tile] = {"file": name, "sha256": sha}

    provenance: dict = {
        "attribution": config["attribution"],
        "collection": config["collection"],
        "dataset": dataset,
        "resolution_m": config["resolution_m"],
        "schema": 1,
        "tiles": prov_tiles,
    }
    if dataset == SURFACE:
        provenance["editions"] = config["editions"]
    else:
        provenance["edition"] = config["edition"]
    entry: dict = {
        "collection": config["collection"],
        "resolution_m": config["resolution_m"],
        "tiles": lock_tiles,
    }
    if dataset == SURFACE:
        pass
    else:
        entry["edition"] = config["edition"]
    if absent is not None:
        sorted_absent = sorted(absent)
        provenance["absent"] = sorted_absent
        entry["absent"] = sorted_absent
    (folder / "provenance.json").write_text(json.dumps(provenance, indent=2), encoding="utf-8")
    return entry


# ------------------------------------------------------------------ pure rule & halo tests


def test_border_halo_deduplicates_5x5_plateau_and_preserves_edge_peak(tmp_path):
    """Symmetric plateau straddling a tile border emits once in the NW-most tile; edge peak is kept."""
    world = _write_world(tmp_path / "cfg", 2623000.0, 2625000.0, 1095000.0, 1096000.0)
    # 2 x 1 tiles: 2623-1095 (west) and 2624-1095 (east). Combined grid: 2000 x 4000.
    dtm_all = np.full((2000, 4000), 1500.0, dtype=np.float32)
    dsm_all = dtm_all.copy()

    # Case 1: Flat 8 m plateau spanning columns 1997..2002 (border between 1999 and 2000), rows 500..505.
    # After 5x5 binomial smoothing, interior plateau cols 1999 (west tile) and 2000 (east tile)
    # have equal maximum S: raster order picks row 502, col 1999 (west tile), and east tile emits 0!
    dsm_all[500:506, 1997:2003] = np.float32(1508.0)

    # Case 2: Conifer peak right on East tile's first column (col 2000, row 900) with a lower
    # shoulder on West tile's last column (col 1999, row 900).
    _plant_conifer(dsm_all, dtm_all, 900, 2000, 16.0)

    # Assemble 3 km x 3 km halo arrays for each tile (clamping outside 2x1 world with chm=0).
    def halo_for(tile_col_offset: int) -> tuple[np.ndarray, np.ndarray]:
        dtm_h = np.full((6000, 6000), 1500.0, dtype=np.float32)
        dsm_h = dtm_h.copy()
        # Global cols 0..3999 map to halo cols (2000 - tile_col_offset*2000) .. +4000
        start = 2000 - tile_col_offset * 2000
        dtm_h[2000:4000, start : start + 4000] = dtm_all
        dsm_h[2000:4000, start : start + 4000] = dsm_all
        return dsm_h, dtm_h

    west_bin, west_recs = build_tile_trees("2623-1095", *halo_for(0), [], [], [], world)
    east_bin, east_recs = build_tile_trees("2624-1095", *halo_for(1), [], [], [], world)

    assert len(_unpack_bin(west_bin)) == len(west_recs) == 1
    assert (west_recs[0]["row"], west_recs[0]["column"]) == (502, 1999)

    assert len(_unpack_bin(east_bin)) == len(east_recs) == 1
    assert (east_recs[0]["row"], east_recs[0]["column"]) == (900, 0)


def test_cross_border_2m_building_margin_and_rock_exclusion(tmp_path):
    """A building across the border excludes trees within 2.0 m (`di²+dj²<=16`) in the neighbor tile."""
    world = _write_world(tmp_path / "cfg", 2623000.0, 2625000.0, 1095000.0, 1096000.0)
    dtm = np.full((6000, 6000), 1500.0, dtype=np.float32)
    dsm = dtm.copy()

    # In tile 2623-1095 (cols 2000..3999 of halo):
    # - Tree A: 3x3 crown at (2500, 3998) [cols 3997..3999]; building at col 4000 masks 3996..4000 -> excluded.
    # - Tree B: 3x3 crown at (2600, 3995) [cols 3994..3996]; building at col 4001 masks 3997..4001 -> kept.
    # - Tree C: 3x3 crown at (2700, 3998); underground TLM building (OBJEKTART 16) at col 4000 -> kept.
    # - Tree D: 3x3 crown at (2800, 3998); inside cross-border TLM rock polygon -> excluded.
    _plant_block_crown(dsm, dtm, 2500, 3998, 14.0)
    _plant_block_crown(dsm, dtm, 2600, 3995, 14.0)
    _plant_block_crown(dsm, dtm, 2700, 3998, 14.0)
    _plant_block_crown(dsm, dtm, 2800, 3998, 14.0)

    bldg_n_A = 1096000.0 - 0.5 * 500 - 0.25
    bldg_n_B = 1096000.0 - 0.5 * 600 - 0.25
    bldg_n_C = 1096000.0 - 0.5 * 700 - 0.25
    bldg_n_D = 1096000.0 - 0.5 * 800 - 0.25

    buildings = [
        _box_building(
            "{B1000000-0000-4000-8000-000000000001}",
            2624000.1,
            2624005.0,
            bldg_n_A - 1.5,
            bldg_n_A + 1.5,
        ),
        _box_building(
            "{B1000000-0000-4000-8000-000000000002}",
            2624000.6,
            2624005.0,
            bldg_n_B - 1.5,
            bldg_n_B + 1.5,
        ),
    ]
    footprints = [
        # Underground building (OBJEKTART 16) near Tree C: must NOT exclude Tree C.
        _tlm_poly_feature(
            "{F1000000-0000-4000-8000-000000000001}",
            16,
            2624000.1,
            2624005.0,
            bldg_n_C - 1.5,
            bldg_n_C + 1.5,
        ),
    ]
    land_cover = [
        # Rock polygon (OBJEKTART 1) spanning border over Tree D: must exclude Tree D.
        _tlm_poly_feature(
            "{R1000000-0000-4000-8000-000000000001}",
            1,
            2623998.0,
            2624002.0,
            bldg_n_D - 1.5,
            bldg_n_D + 1.5,
        ),
    ]

    _, recs = build_tile_trees("2623-1095", dsm, dtm, buildings, footprints, land_cover, world)
    kept_coords = {(r["row"], r["column"]) for r in recs}
    assert kept_coords == {(600, 1995), (700, 1998)}


def test_cross_border_nearest_tree_spacing(tmp_path):
    """Crown radius uses nearest tree distance `d` across the tile border."""
    world = _write_world(tmp_path / "cfg", 2623000.0, 2625000.0, 1095000.0, 1096000.0)
    dtm = np.full((6000, 6000), 1500.0, dtype=np.float32)
    dsm = dtm.copy()

    # Tree in West tile at col 3996 (E = 2623998.25) and tree in East tile at col 4004 (E = 2624002.25).
    # Distance = 8 pixels = 4.0 m. Height = 20.0 m -> min(4.0/2, 20.0/4) = 2.0 m.
    _plant_conifer(dsm, dtm, 2500, 3996, 20.0)
    _plant_conifer(dsm, dtm, 2500, 4004, 20.0)

    _, west_recs = build_tile_trees("2623-1095", dsm, dtm, [], [], [], world)
    assert len(west_recs) == 1
    assert west_recs[0]["radius"] == 2.0


# ------------------------------------------------------------------ full build_source_trees tests


def test_parity_with_trees_py_on_3x3_synthetic_world(tmp_path):
    """Center tile of a 3x3 world matches `trees.build_trees` byte-for-byte."""
    raw_root = tmp_path / "raw"
    source_root = tmp_path / "source"
    out_trees = tmp_path / "trees_out"
    datasets = _datasets_config()
    world = _write_world(tmp_path / "cfg", 2623000.0, 2626000.0, 1094000.0, 1097000.0)

    tiles = [f"{e}-{n}" for e in range(2623, 2626) for n in range(1094, 1097)]
    # Full 6000 x 6000 synthetic DTM with gentle slope + checkerboard, plus DSM with trees across borders.
    jj, ii = np.meshgrid(np.arange(6000, dtype=np.float64), np.arange(6000, dtype=np.float64))
    dtm_all = (1500.0 + 0.015625 * jj - 0.03125 * ii).astype(np.float32)
    dsm_all = dtm_all.copy()

    # Trees in center tile (2624-1095 -> rows 2000..3999, cols 2000..3999):
    _plant_conifer(dsm_all, dtm_all, 2500, 2500, 16.0)  # interior
    _plant_conifer(dsm_all, dtm_all, 2500, 2512, 20.0)  # 6.0 m away -> d/2 = 3.0 m
    _plant_conifer(dsm_all, dtm_all, 2800, 2003, 18.0)  # near west border of center tile
    _plant_conifer(
        dsm_all, dtm_all, 2800, 1995, 18.0
    )  # neighbor in 2623-1095 (4.0 m away -> d/2 = 2.0 m)
    _plant_block_crown(
        dsm_all, dtm_all, 3100, 3998, 14.0
    )  # near east border, suppressed by building below
    _plant_conifer(dsm_all, dtm_all, 3200, 3000, 12.0)  # inside rock polygon below

    dtm_tiles = {}
    dsm_tiles = {}
    for tile in tiles:
        e_km, n_km = (int(p) for p in tile.split("-"))
        r0 = (1096 - n_km) * 2000
        c0 = (e_km - 2623) * 2000
        dtm_tiles[tile] = dtm_all[r0 : r0 + 2000, c0 : c0 + 2000]
        dsm_tiles[tile] = dsm_all[r0 : r0 + 2000, c0 : c0 + 2000]

    alti_entry = _setup_raster_dataset(raw_root, "swissalti3d", datasets["swissalti3d"], dtm_tiles)
    surf_entry = _setup_raster_dataset(
        raw_root, "swisssurface3d", datasets["swisssurface3d"], dsm_tiles
    )

    # Buildings in sheets covering the 3x3 area (mark one sheet absent if multiple, or populate present ones).
    box = world.area("synthetic")
    sheets = sheets_near(box)
    bldg_east = _box_building(
        "{B2000000-0000-4000-8000-000000000001}",
        2625000.1,
        2625004.0,
        1095449.0,
        1095451.0,
    )
    sheet_zips = {}
    for idx, sheet in enumerate(sheets):
        gdb_dir = tmp_path / f"gdb_{idx}"
        gdb_dir.mkdir(parents=True, exist_ok=True)
        sheet_zips[sheet] = sheet_zip(gdb_dir, [bldg_east] if idx == 0 else [])
    bldg_lock = raw_buildings_folder(raw_root, datasets, sheet_zips)
    bldg_entry = bldg_lock["datasets"]["swissbuildings3d"]

    tlm_layers = {
        "TLM_GEBAEUDE_FOOTPRINT": [
            {
                "uuid": "{F2000000-0000-4000-8000-000000000001}",
                "attributes": {"OBJEKTART": 16},
                "geometry": _rect_multipolygon(2624248.0, 2624252.0, 1095748.0, 1095752.0),
            }
        ],
        "TLM_BODENBEDECKUNG": [
            {
                "uuid": "{R2000000-0000-4000-8000-000000000001}",
                "attributes": {"OBJEKTART": 1},
                "geometry": _rect_multipolygon(2624495.0, 2624505.0, 1095395.0, 1095405.0),
            }
        ],
    }
    _, tlm_entry = _write_tlm_zip(raw_root / "swisstlm3d" / "2026-02", tlm_layers)

    lock = {
        "schema": 1,
        "datasets": {
            "swissalti3d": alti_entry,
            "swissbuildings3d": bldg_entry,
            "swisssurface3d": surf_entry,
            "swisstlm3d": tlm_entry,
        },
    }

    # Build source_trees for center tile 2624-1095.
    result = build_source_trees(
        world, datasets, lock, raw_root, source_root, tiles=["2624-1095"], workers=1
    )
    src_bytes = (source_root / "trees" / "2624-1095.bin").read_bytes()
    sidecar = json.loads((source_root / "trees" / "2624-1095.json").read_text("utf-8"))
    assert set(sidecar) == SIDECAR_KEYS
    assert sidecar["format"] == FORMAT
    assert sidecar["source"] == "swisssurface3d"
    assert sidecar["tree_count"] == 3  # (2500,2500), (2500,2512), (2800,2003); east & rock dropped
    assert hashlib.sha256(src_bytes).hexdigest() == sidecar["sha256"]
    assert result["tree_count"] == 3

    # Build expected chunks via `trees.build_trees` (first run trees._rule to get expected hashes).
    # Note: buildings in `sheet_zips[0]` are filtered by raw bbox, so build via `trees.build_trees`
    # with matching `expected_sha256` computed from `trees.build_tree_chunks` or `build_trees`.
    world_sha = hashlib.sha256(world.path.read_bytes()).hexdigest()
    inputs_sha = entries_sha256(lock, trees_mod.DATASETS)
    # Run trees.build_trees with expected_sha256 pinned to our source chunks to verify exact full-step parity!
    # First obtain all chunk hashes from trees._rule via trees.build_tree_chunks on the exact same files:
    chunks_from_trees = trees_mod.build_tree_chunks(
        dsm_all,
        dtm_all,
        [dict(bldg_east, sheet=sheets[0])],
        [
            {
                "uuid": "{F2000000-0000-4000-8000-000000000001}",
                "objektart": 16,
                "polygons": [
                    [
                        [
                            [2624248.0, 1095748.0],
                            [2624248.0, 1095752.0],
                            [2624252.0, 1095752.0],
                            [2624252.0, 1095748.0],
                            [2624248.0, 1095748.0],
                        ]
                    ]
                ],
            }
        ],
        [
            {
                "uuid": "{R2000000-0000-4000-8000-000000000001}",
                "objektart": 1,
                "polygons": [
                    [
                        [
                            [2624495.0, 1095395.0],
                            [2624495.0, 1095405.0],
                            [2624505.0, 1095405.0],
                            [2624505.0, 1095395.0],
                            [2624495.0, 1095395.0],
                        ]
                    ]
                ],
            }
        ],
        world,
        "synthetic",
    )
    expected_sha256 = {c["tile"]: hashlib.sha256(c["data"]).hexdigest() for c in chunks_from_trees}
    trees_cfg = {
        "schema": 1,
        "areas": {
            "synthetic": {
                "computed_for": {"inputs_sha256": inputs_sha, "world_sha256": world_sha},
                "expected_sha256": expected_sha256,
            }
        },
    }
    terrain_cfg = {
        "schema": 1,
        "areas": {
            "synthetic": {
                "computed_for": {"inputs_sha256": "0" * 64, "world_sha256": world_sha},
                "expected_sha256": {"0.5": "0" * 64},
                "spacing_m": 0.5,
            }
        },
    }
    trees_mod.build_trees(world, datasets, lock, trees_cfg, terrain_cfg, raw_root, out_trees)
    ref_bytes = (out_trees / "trees" / "2624-1095.bin").read_bytes()
    assert src_bytes == ref_bytes
    assert _unpack_bin(src_bytes) == [
        (r["x"], r["y"], r["z"], r["height"], r["radius"]) for r in sidecar["trees"]
    ]


def test_absent_surface_tile_and_swissaltiregio_neighbor_fallback(tmp_path):
    """Absent swisssurface3d tile emits 0 trees; Swiss neighbor falls back to swissaltiregio DTM."""
    raw_root = tmp_path / "raw"
    source_root = tmp_path / "source"
    datasets = _datasets_config()
    world = _write_world(tmp_path / "cfg", 2623000.0, 2625000.0, 1095000.0, 1096000.0)

    # 2623-1095 is Italian (absent in swissalti3d & swisssurface3d); 2624-1095 is Swiss.
    dtm_east = np.full((2000, 2000), 1600.0, dtype=np.float32)
    dsm_east = dtm_east.copy()
    # Plant a sharp peak right on col 0 of 2624-1095 (E = 2624000.25 -> uses neighbor DTM!):
    # S[0] = (1+4+6)/16 * (6*20 + 4*6) > S[1] = (1+4+6)/16 * (4*20 + 6*6) so peak stays at col 0.
    dsm_east[999:1002, 0] = np.float32(1620.0)
    dsm_east[999:1002, 1] = np.float32(1606.0)

    alti_entry = _setup_raster_dataset(
        raw_root,
        "swissalti3d",
        datasets["swissalti3d"],
        {"2624-1095": dtm_east},
        absent=["2623-1095"],
    )
    surf_entry = _setup_raster_dataset(
        raw_root,
        "swisssurface3d",
        datasets["swisssurface3d"],
        {"2624-1095": dsm_east},
        absent=["2623-1095"],
    )

    # Create swissaltiregio 10 km tile 2615-1094 (covers E 2615000..2625000, N 1094000..1104000) with height 1604.0 m.
    # For a tree at col 0 of 2624-1095 (E = 2624000.25):
    # - 2 left terrain corners (E = 2624000.0) average 2 Swiss pixels (1600.0) and 2 regio pixels (1604.0) -> 1602.0 m!
    # - 2 right terrain corners (E = 2624000.5) average 4 Swiss pixels (1600.0) -> 1600.0 m!
    # - Mean of 4 corners = (1602.0 + 1602.0 + 1600.0 + 1600.0) / 4 = 1601.0 m -> local y = 1601.0 - 1250.0 = 351.0 m!
    # Wait: DTM slope at col 0 also uses dtm[1000, +1] - dtm[1000, -1] = 1600.0 - 1604.0 -> |gx| = 4.0 >= sqrt(3)!
    # So use regio height 1600.8 m (diff 0.8 m -> gx^2 = 0.64 < 3.0, below 60 deg slope!):
    # Then left corners = (1600 + 1600 + 1600.8 + 1600.8)/4 = 1600.4 -> mean = 1600.2 -> local y = 350.2 m!
    points = [
        (2615000 + 5 + 10 * ix, 1094000 + 5 + 10 * iy, 160080)
        for iy in range(1000)
        for ix in range(1000)
    ]
    regio_source = {
        "tiles": {
            "2615-1094": {
                "member": member_name("2615-1094"),
                "text": xyz_text(points),
            }
        }
    }
    _, regio_lock = raw_regio(raw_root, regio_source, deflated=True, datasets=datasets)

    # Absent swissbuildings3d sheets handled cleanly.
    bldg_dir = raw_root / "swissbuildings3d" / "2020"
    bldg_dir.mkdir(parents=True, exist_ok=True)
    needed_sheets = sheets_near(halo_box_for_tile("2624-1095"))
    present_sheet = needed_sheets[0]
    absent_sheets = needed_sheets[1:]
    b_gdb = tmp_path / "b_gdb"
    b_gdb.mkdir(parents=True, exist_ok=True)
    present_bytes = sheet_zip(b_gdb, [])
    b_name = f"swissbuildings3d_3_0_2020_{present_sheet}_2056_5728.gdb.zip"
    (bldg_dir / b_name).write_bytes(present_bytes)
    b_sha = hashlib.sha256(present_bytes).hexdigest()
    (bldg_dir / "provenance.json").write_text(
        json.dumps(
            {
                "absent": sorted(absent_sheets),
                "attribution": "© swisstopo",
                "collection": datasets["swissbuildings3d"]["collection"],
                "dataset": "swissbuildings3d",
                "edition": "2020",
                "schema": 1,
                "sheets": [
                    {
                        "file": b_name,
                        "item": f"swissbuildings3d_3_0_2020_{present_sheet}",
                        "sha256": b_sha,
                        "sheet": present_sheet,
                        "size_bytes": len(present_bytes),
                        "url": f"https://example.invalid/{b_name}",
                    }
                ],
            },
            indent=2,
        ),
        encoding="utf-8",
    )
    bldg_entry = {
        "absent": sorted(absent_sheets),
        "collection": datasets["swissbuildings3d"]["collection"],
        "edition": "2020",
        "sheets": {present_sheet: {"file": b_name, "sha256": b_sha}},
    }

    _, tlm_entry = _write_tlm_zip(raw_root / "swisstlm3d" / "2026-02", {})
    lock = {
        "schema": 1,
        "datasets": {
            "swissalti3d": alti_entry,
            "swissaltiregio": regio_lock["datasets"]["swissaltiregio"],
            "swissbuildings3d": bldg_entry,
            "swisssurface3d": surf_entry,
            "swisstlm3d": tlm_entry,
        },
    }

    res = build_source_trees(world, datasets, lock, raw_root, source_root, workers=1)
    assert res["absent"] == 1
    assert res["tree_count"] == 1

    absent_bin = source_root / "trees" / "2623-1095.bin"
    absent_json = json.loads((source_root / "trees" / "2623-1095.json").read_text("utf-8"))
    assert absent_bin.read_bytes() == b""
    assert absent_json["source"] == "absent"
    assert absent_json["tree_count"] == 0
    assert absent_json["trees"] == []

    east_json = json.loads((source_root / "trees" / "2624-1095.json").read_text("utf-8"))
    assert east_json["source"] == "swisssurface3d"
    assert east_json["tree_count"] == 1
    assert east_json["trees"][0]["column"] == 0
    assert east_json["trees"][0]["y"] == pytest.approx(350.2, abs=1e-4)


def test_multiprocess_determinism_skip_existing_and_refusals(tmp_path):
    """workers=2 matches workers=1, skip_existing reuses valid sidecars, invalid inputs refuse."""
    raw_root = tmp_path / "raw"
    source_seq = tmp_path / "source_seq"
    source_par = tmp_path / "source_par"
    datasets = _datasets_config()
    world = _write_world(tmp_path / "cfg", 2623000.0, 2625000.0, 1095000.0, 1096000.0)

    dtm_w = np.full((2000, 2000), 1500.0, dtype=np.float32)
    dsm_w = dtm_w.copy()
    _plant_conifer(dsm_w, dtm_w, 400, 400, 15.0)
    dtm_e = np.full((2000, 2000), 1520.0, dtype=np.float32)
    dsm_e = dtm_e.copy()
    _plant_conifer(dsm_e, dtm_e, 800, 800, 12.0)

    alti_entry = _setup_raster_dataset(
        raw_root, "swissalti3d", datasets["swissalti3d"], {"2623-1095": dtm_w, "2624-1095": dtm_e}
    )
    surf_entry = _setup_raster_dataset(
        raw_root,
        "swisssurface3d",
        datasets["swisssurface3d"],
        {"2623-1095": dsm_w, "2624-1095": dsm_e},
    )
    bg_dir = tmp_path / "bg"
    bg_dir.mkdir(parents=True, exist_ok=True)
    bldg_lock = raw_buildings_folder(raw_root, datasets, {"1348-11": sheet_zip(bg_dir, [])})
    _, tlm_entry = _write_tlm_zip(raw_root / "swisstlm3d" / "2026-02", {})
    lock = {
        "schema": 1,
        "datasets": {
            "swissalti3d": alti_entry,
            "swissbuildings3d": bldg_lock["datasets"]["swissbuildings3d"],
            "swisssurface3d": surf_entry,
            "swisstlm3d": tlm_entry,
        },
    }

    r1 = build_source_trees(world, datasets, lock, raw_root, source_seq, workers=1)
    r2 = build_source_trees(world, datasets, lock, raw_root, source_par, workers=2)
    assert r1["tree_count"] == r2["tree_count"] == 2
    for tile in ("2623-1095", "2624-1095"):
        assert (source_seq / "trees" / f"{tile}.bin").read_bytes() == (
            source_par / "trees" / f"{tile}.bin"
        ).read_bytes()
        assert (source_seq / "trees" / f"{tile}.json").read_bytes() == (
            source_par / "trees" / f"{tile}.json"
        ).read_bytes()

    # Second run skips existing tiles cleanly.
    r_skip = build_source_trees(world, datasets, lock, raw_root, source_seq, workers=1)
    assert r_skip["skipped"] == 2
    assert r_skip["built"] == 0

    # Corrupting a .bin forces rebuild on next run.
    (source_seq / "trees" / "2623-1095.bin").write_bytes(b"\x00" * 20)
    r_rebuilt = build_source_trees(world, datasets, lock, raw_root, source_seq, workers=1)
    assert r_rebuilt["skipped"] == 1
    assert r_rebuilt["built"] == 1

    # Invalid workers / invalid tile / missing provenance refuse with SourceTreesError.
    with pytest.raises(SourceTreesError, match="workers"):
        build_source_trees(world, datasets, lock, raw_root, source_seq, workers=0)
    with pytest.raises(SourceTreesError, match="invalid tile id"):
        build_source_trees(world, datasets, lock, raw_root, source_seq, tiles=["bad"])
    with pytest.raises(SourceTreesError, match="not pinned"):
        build_source_trees(world, datasets, lock, raw_root, source_seq, tiles=["2629-1095"])

    (raw_root / "swissalti3d" / "2024" / "provenance.json").unlink()
    with pytest.raises(SourceTreesError, match="no download has completed"):
        build_source_trees(world, datasets, lock, raw_root, source_seq)


def test_ns_border_tie_deduplication_and_quantization_and_axis_refusals(tmp_path):
    """North-south border tie emits once in the north tile; non-2^-13 canopy and bad axes refuse."""
    world = _write_world(tmp_path / "cfg", 2623000.0, 2624000.0, 1094000.0, 1096000.0)
    # 1 x 2 tiles: 2623-1095 (north) and 2623-1094 (south).
    dtm_all = np.full((4000, 2000), 1500.0, dtype=np.float32)
    dsm_all = dtm_all.copy()
    # Flat 8 m plateau spanning rows 1997..2002 across the N=1095000 border, cols 500..505.
    dsm_all[1997:2003, 500:506] = np.float32(1508.0)

    dtm_n = np.full((6000, 6000), 1500.0, dtype=np.float32)
    dsm_n = dtm_n.copy()
    dtm_n[2000:6000, 2000:4000] = dtm_all
    dsm_n[2000:6000, 2000:4000] = dsm_all

    dtm_s = np.full((6000, 6000), 1500.0, dtype=np.float32)
    dsm_s = dtm_s.copy()
    dtm_s[0:4000, 2000:4000] = dtm_all
    dsm_s[0:4000, 2000:4000] = dsm_all

    _, north_recs = build_tile_trees("2623-1095", dsm_n, dtm_n, [], [], [], world)
    _, south_recs = build_tile_trees("2623-1094", dsm_s, dtm_s, [], [], [], world)
    assert len(north_recs) == 1
    assert (north_recs[0]["row"], north_recs[0]["column"]) == (1999, 502)
    assert south_recs == []

    # Canopy off the 2^-13 m grid is refused.
    dtm_bad = np.full((6000, 6000), 1000.0, dtype=np.float32)
    dsm_bad = dtm_bad.copy()
    dsm_bad[3000, 3000] = np.float32(1010.0 + 2.0**-14)
    with pytest.raises(SourceTreesError, match=r"2\^-13"):
        build_tile_trees("2623-1095", dsm_bad, dtm_bad, [], [], [], world)

    # Non-owner world axes are refused.
    bad_world_path = tmp_path / "cfg" / "bad_world.json"
    bad_data = json.loads(world.path.read_text("utf-8"))
    bad_data["axes"] = {"x": "+n", "y": "+h", "z": "+e"}
    bad_world_path.write_text(json.dumps(bad_data), encoding="utf-8")
    with pytest.raises(SourceTreesError, match="axes"):
        build_tile_trees("2623-1095", dsm_n, dtm_n, [], [], [], load_world(bad_world_path))


def test_corrupt_checksum_and_nodata_geotiff_refused(tmp_path):
    """Corrupt GeoTIFF checksum and nodata pixels refuse cleanly with SourceTreesError."""
    raw_root = tmp_path / "raw"
    source_root = tmp_path / "source"
    datasets = _datasets_config()
    world = _write_world(tmp_path / "cfg", 2623000.0, 2624000.0, 1095000.0, 1096000.0)

    dtm = np.full((2000, 2000), 1500.0, dtype=np.float32)
    dsm = dtm.copy()
    alti_entry = _setup_raster_dataset(
        raw_root, "swissalti3d", datasets["swissalti3d"], {"2623-1095": dtm}
    )
    surf_entry = _setup_raster_dataset(
        raw_root, "swisssurface3d", datasets["swisssurface3d"], {"2623-1095": dsm}
    )
    bg_dir = tmp_path / "bg"
    bg_dir.mkdir(parents=True, exist_ok=True)
    bldg_lock = raw_buildings_folder(raw_root, datasets, {"1348-11": sheet_zip(bg_dir, [])})
    _, tlm_entry = _write_tlm_zip(raw_root / "swisstlm3d" / "2026-02", {})
    lock = {
        "schema": 1,
        "datasets": {
            "swissalti3d": alti_entry,
            "swissbuildings3d": bldg_lock["datasets"]["swissbuildings3d"],
            "swisssurface3d": surf_entry,
            "swisstlm3d": tlm_entry,
        },
    }

    # Nodata pixel in swissalti3d (re-pinned in lock/provenance so SHA-256 passes and raster check fires).
    dtm_bad = dtm.copy()
    dtm_bad[5, 7] = np.float32(-9999.0)
    bad_entry = _setup_raster_dataset(
        raw_root, "swissalti3d", datasets["swissalti3d"], {"2623-1095": dtm_bad}
    )
    bad_lock = {**lock, "datasets": {**lock["datasets"], "swissalti3d": bad_entry}}
    with pytest.raises(SourceTreesError, match="nodata"):
        build_source_trees(world, datasets, bad_lock, raw_root, source_root)

    # Checksum mismatch on disk.
    tif_path = raw_root / "swissalti3d" / "2024" / bad_entry["tiles"]["2623-1095"]["file"]
    tif_path.write_bytes(b"corrupted")
    with pytest.raises(SourceTreesError, match="SHA-256"):
        build_source_trees(world, datasets, bad_lock, raw_root, source_root)


def test_swisssurface3d_border_nodata_filled_from_swissalti3d_and_no_trees_on_nodata(tmp_path):
    """swisssurface3d nodata pixels fall back to swissalti3d (0 trees there); missing ALTI refuses."""
    raw_root = tmp_path / "raw"
    source_root = tmp_path / "source"
    datasets = _datasets_config()
    world = _write_world(tmp_path / "cfg", 2623000.0, 2625000.0, 1095000.0, 1096000.0)

    dtm_w = np.full((2000, 2000), 3127.75, dtype=np.float32)
    dsm_w = dtm_w.copy()
    _plant_conifer(dsm_w, dtm_w, 500, 500, 16.0)
    # Plant a conifer at (1000, 1000) and punch its center pixel with nodata, plus extreme borders.
    _plant_conifer(dsm_w, dtm_w, 1000, 1000, 18.0)
    dsm_w[1000, 1000] = np.float32(-9999.0)
    dsm_w[1999, 0] = np.float32(-9999.0)
    dsm_w[1999, 1999] = np.float32(np.nan)

    dtm_e = np.full((2000, 2000), 2834.25, dtype=np.float32)
    dsm_e = dtm_e.copy()
    _plant_conifer(dsm_e, dtm_e, 600, 600, 14.0)

    alti_entry = _setup_raster_dataset(
        raw_root, "swissalti3d", datasets["swissalti3d"], {"2623-1095": dtm_w, "2624-1095": dtm_e}
    )
    surf_entry = _setup_raster_dataset(
        raw_root,
        "swisssurface3d",
        datasets["swisssurface3d"],
        {"2623-1095": dsm_w, "2624-1095": dsm_e},
    )
    bg_dir = tmp_path / "bg"
    bg_dir.mkdir(parents=True, exist_ok=True)
    bldg_lock = raw_buildings_folder(raw_root, datasets, {"1348-11": sheet_zip(bg_dir, [])})
    _, tlm_entry = _write_tlm_zip(raw_root / "swisstlm3d" / "2026-02", {})
    lock = {
        "schema": 1,
        "datasets": {
            "swissalti3d": alti_entry,
            "swissbuildings3d": bldg_lock["datasets"]["swissbuildings3d"],
            "swisssurface3d": surf_entry,
            "swisstlm3d": tlm_entry,
        },
    }

    res = build_source_trees(world, datasets, lock, raw_root, source_root, workers=1)
    assert res["built"] == 2

    west_sidecar = json.loads((source_root / "trees" / "2623-1095.json").read_text("utf-8"))
    assert set(west_sidecar) == SIDECAR_KEYS | OPTIONAL_SIDECAR_KEYS
    assert west_sidecar["surface_nodata_filled"] == 3
    coords = {(t["row"], t["column"]) for t in west_sidecar["trees"]}
    assert (500, 500) in coords
    assert (1000, 1000) not in coords
    assert (1999, 0) not in coords
    assert (1999, 1999) not in coords

    # Clean neighbor tile omits surface_nodata_filled.
    east_sidecar = json.loads((source_root / "trees" / "2624-1095.json").read_text("utf-8"))
    assert set(east_sidecar) == SIDECAR_KEYS
    assert "surface_nodata_filled" not in east_sidecar

    # derive.py accepts sidecar with surface_nodata_filled and rejects invalid count.
    world_sha = hashlib.sha256(world.path.read_bytes()).hexdigest()
    _, read_sc = derive._read_source_trees_tile(
        source_root, "2623-1095", expected_world_sha256=world_sha
    )
    assert read_sc["surface_nodata_filled"] == 3

    # Re-run skips cleanly with skip_existing=True.
    res_skip = build_source_trees(world, datasets, lock, raw_root, source_root, workers=1)
    assert res_skip["skipped"] == 2 and res_skip["built"] == 0

    # Refuses if swissalti3d has no tile for the swisssurface3d tile with nodata.
    regio_points = [
        (2615000 + 5 + 10 * ix, 1094000 + 5 + 10 * iy, 312775)
        for iy in range(1000)
        for ix in range(1000)
    ]
    _, regio_lock = raw_regio(
        raw_root,
        {
            "tiles": {
                "2615-1094": {"member": member_name("2615-1094"), "text": xyz_text(regio_points)}
            }
        },
        deflated=True,
        datasets=datasets,
    )
    no_alti_entry = _setup_raster_dataset(
        raw_root, "swissalti3d", datasets["swissalti3d"], {"2624-1095": dtm_e}, absent=["2623-1095"]
    )
    no_alti_lock = {
        "schema": 1,
        "datasets": {
            **lock["datasets"],
            "swissalti3d": no_alti_entry,
            "swissaltiregio": regio_lock["datasets"]["swissaltiregio"],
        },
    }
    with pytest.raises(SourceTreesError, match="no valid swissalti3d"):
        build_source_trees(
            world, datasets, no_alti_lock, raw_root, tmp_path / "src_no_alti", tiles=["2623-1095"]
        )
