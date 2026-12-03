"""Tests for `mattini.source_surfaces`: 12 m halo cross-tile continuity, parity with `surfaces`,
spatial indexing, multiprocessing, determinism, skip-if-up-to-date, and refusals.
"""

from __future__ import annotations

import hashlib
import json
import subprocess
import sys
from pathlib import Path

import numpy as np
import pytest
from synthetic_tlm import zipped_tlm

from mattini import source_surfaces, surfaces
from mattini.lock import entry_sha256
from mattini.source_surfaces import (
    CELL_M,
    CLASSES_PIXELS,
    FLOW_CELL_M,
    FLOW_PIXELS,
    HALO_M,
    SIDECAR_KEYS,
    SourceSurfacesError,
    build_source_surfaces,
    build_tlm_index,
    parse_tile,
    read_tile_surfaces,
    tile_box,
    tile_classes_path,
    tile_flow_path,
    tile_halo_box,
    tile_sidecar_path,
    tile_surface_grids,
    verify_tile_surfaces,
)
from mattini.world import World, load_world, parse_world

REPO = Path(__file__).resolve().parents[2]
FIXTURE = REPO / "tests" / "shared" / "surfaces_fixture"
VECTORS = json.loads((REPO / "tests" / "shared" / "surfaces_vectors.json").read_text("utf-8"))
ZIP_NAME = "swisstlm3d_2026-02_2056_5728.gdb.zip"

REQUIRED_SIDECAR_FIELDS = {
    "tile",
    "classes_sha256",
    "classes_pixels_sha256",
    "flow_sha256",
    "flow_pixels_sha256",
    "world_sha256",
    "entry_sha256",
}


def _sha(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _datasets() -> dict:
    return json.loads((FIXTURE / "datasets.json").read_text(encoding="utf-8"))["datasets"]


def _lock(sha256: str) -> dict:
    return {
        "schema": 1,
        "datasets": {
            "swisstlm3d": {
                "collection": "ch.swisstopo.swisstlm3d",
                "edition": "2026-02",
                "file": ZIP_NAME,
                "sha256": sha256,
            }
        },
    }


def _write_world(
    path: Path, box: tuple[float, float, float, float], area: str = "village"
) -> World:
    e_min, e_max, n_min, n_max = box
    payload = {
        "schema": 1,
        "crs": {"horizontal": "EPSG:2056", "vertical": "EPSG:5728"},
        "origin_lv95": {"e": e_min, "n": n_min},
        "height_offset_m": 0.0,
        "axes": {"x": "+e", "y": "+h", "z": "-n"},
        "areas": {
            area: {
                "e_min": e_min,
                "e_max": e_max,
                "n_min": n_min,
                "n_max": n_max,
            }
        },
    }
    path.write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")
    return load_world(path)


def _write_raw_tlm(
    tmp_path: Path,
    layers: dict,
    *,
    provenance_sha256: str | None = None,
    provenance_size: int | None = None,
) -> tuple[Path, Path, str]:
    make_dir = tmp_path / "make_gdb"
    make_dir.mkdir(exist_ok=True)
    data = zipped_tlm(make_dir, layers, zip_name=ZIP_NAME).read_bytes()
    actual_sha = _sha(data)
    raw_root = tmp_path / "raw"
    folder = raw_root / "swisstlm3d" / "2026-02"
    folder.mkdir(parents=True, exist_ok=True)
    tlm_path = folder / ZIP_NAME
    tlm_path.write_bytes(data)
    provenance = {
        "attribution": "© swisstopo",
        "collection": "ch.swisstopo.swisstlm3d",
        "dataset": "swisstlm3d",
        "edition": "2026-02",
        "file": ZIP_NAME,
        "item": "swisstlm3d_2026-02",
        "schema": 1,
        "sha256": provenance_sha256 or actual_sha,
        "size_bytes": provenance_size if provenance_size is not None else len(data),
        "url": f"https://data.geo.admin.ch/ch.swisstopo.swisstlm3d/swisstlm3d_2026-02/{ZIP_NAME}",
    }
    (folder / "provenance.json").write_text(json.dumps(provenance, indent=2), encoding="utf-8")
    return raw_root, tlm_path, actual_sha


def _line(uuid: str, layer: str, attributes: dict, *points_m: tuple[float, float]) -> dict:
    coords = [[[round(e * 1000), round(n * 1000)] for e, n in points_m]]
    return {
        "uuid": uuid,
        "attributes": attributes,
        "geometry": {"type": "MultiLineString", "coordinates": coords},
    }


def _stream(uuid: str, *points_m: tuple[float, float], verlauf: int = 100) -> dict:
    return _line(uuid, "TLM_FLIESSGEWAESSER", {"OBJEKTART": 4, "VERLAUF": verlauf}, *points_m)


def _road(
    uuid: str,
    *points_m: tuple[float, float],
    belagsart: int = 100,
    objektart: int = 8,
    kunstbaute: int = 100,
) -> dict:
    return _line(
        uuid,
        "TLM_STRASSE",
        {"BELAGSART": belagsart, "KUNSTBAUTE": kunstbaute, "OBJEKTART": objektart},
        *points_m,
    )


def _polygon(uuid: str, objektart: int, *rings_m: list[tuple[float, float]]) -> dict:
    coords = [[[[round(e * 1000), round(n * 1000)] for e, n in ring] for ring in rings_m]]
    return {
        "uuid": uuid,
        "attributes": {"OBJEKTART": objektart},
        "geometry": {"type": "MultiPolygon", "coordinates": coords},
    }


def _stitch_tiles(grids: dict[str, np.ndarray], tiles_grid: list[list[str]]) -> np.ndarray:
    """Stitch `tiles_grid` (north-to-south rows of west-to-east tile IDs) into one mosaic."""
    return np.vstack([np.hstack([grids[t] for t in row]) for row in tiles_grid])


# ------------------------------------------------------------------ fiona & tile geometry


def test_importing_source_surfaces_does_not_import_fiona(tmp_path):
    gdb = zipped_tlm(
        tmp_path, {"TLM_STRASSE": [], "TLM_BODENBEDECKUNG": [], "TLM_FLIESSGEWAESSER": []}
    )
    program = (
        "import json, sys\n"
        "def loaded(): return [m for m in sys.modules if m == 'fiona' or m.startswith('fiona.')]\n"
        "import mattini.source_surfaces as ss\n"
        "before = loaded()\n"
        f"ss.build_tlm_index({str(gdb)!r}, ['2700-1199'])\n"
        "print(json.dumps([before, bool(loaded())]))\n"
    )
    done = subprocess.run(
        [sys.executable, "-c", program], capture_output=True, text=True, timeout=120, check=False
    )
    assert done.returncode == 0, done.stderr
    assert json.loads(done.stdout.splitlines()[-1]) == [[], True]


def test_tile_geometry_and_invalid_tile_ids():
    assert parse_tile("2623-1095") == (2623, 1095)
    assert tile_box("2623-1095") == (2623000.0, 2624000.0, 1095000.0, 1096000.0)
    assert tile_halo_box("2623-1095") == (
        2623000.0 - HALO_M,
        2624000.0 + HALO_M,
        1095000.0 - HALO_M,
        1096000.0 + HALO_M,
    )
    for bad in ("", "2623_1095", "abc-1095", "2623-1095-1", None, 123):
        with pytest.raises(SourceSurfacesError, match="invalid tile id"):
            parse_tile(bad)  # type: ignore[arg-type]


# ------------------------------------------------------------------ cross-tile 12 m halo continuity


def test_cross_tile_12m_flow_and_road_halo_continuity(tmp_path):
    """Features wholly inside one tile within 12 m of a tile border must paint flow/classes in
    the neighboring tile seamlessly across both vertical (E) and horizontal (N) borders.
    """
    # Tiles: west="2700-1199", east="2701-1199", north="2700-1200"
    # Shared vertical border: E = 2701000.0
    # Shared horizontal border: N = 1200000.0
    layers = {
        "TLM_BODENBEDECKUNG": [],
        "TLM_FLIESSGEWAESSER": [
            # Flows north (code 1) at E = 2700995 (5 m west of border E=2701000).
            # Never touches 2701-1199, yet is within 12 m of columns 0..3 (E=2701001..2701007).
            _stream("{stream-west-of-border}", (2700995.0, 1199200.0), (2700995.0, 1199800.0)),
            # Flows east (code 61) at N = 1200004 (4 m north of border N=1200000).
            # Never touches 2700-1199, yet reaches rows 0..3 (N=1199999..1199993) of 2700-1199.
            _stream("{stream-north-of-border}", (2700200.0, 1200004.0), (2700800.0, 1200004.0)),
        ],
        "TLM_STRASSE": [
            # 10 m wide road (radius 5 m) at E = 2700997 (3 m west of border E=2701000).
            # Reaches 2 m into 2701-1199 (columns 0..9 at 0.2 m).
            _road("{road-west-of-border}", (2700997.0, 1199400.0), (2700997.0, 1199600.0)),
        ],
    }
    world = _write_world(tmp_path / "world.json", (2700000.0, 2702000.0, 1199000.0, 1201000.0))
    raw_root, _tlm_path, sha = _write_raw_tlm(tmp_path, layers)
    source_root = tmp_path / "source"
    tiles = ["2700-1199", "2701-1199", "2700-1200"]

    build_source_surfaces(world, _datasets(), _lock(sha), raw_root, source_root, tiles, workers=1)

    c_west, f_west, _ = read_tile_surfaces(source_root, "2700-1199")
    c_east, f_east, _ = read_tile_surfaces(source_root, "2701-1199")
    _c_north, f_north, _ = read_tile_surfaces(source_root, "2700-1200")

    # Vertical border check (row corresponding to N = 1199501.0 -> row = round((1200000 - 1 - 1199501)/2) = 249)
    row_mid = 249
    # In west tile, E=2700999 (col 499) is 4 m east of stream -> code 1 (north)
    assert f_west[row_mid, 499] == 1
    # In east tile, cols 0..3 (E = 2701001, 2701003, 2701005, 2701007) are 6, 8, 10, 12 m away -> code 1
    assert f_east[row_mid, :4].tolist() == [1, 1, 1, 1]
    # Col 4 (E = 2701009, 14 m > 12 m) must be 0
    assert f_east[row_mid, 4] == 0

    # Horizontal border check (col corresponding to E = 2700501.0 -> col = 250)
    col_mid = 250
    # In north tile, N=1200001 (row 499) is 3 m south of stream -> code 61 (east)
    assert f_north[499, col_mid] == 61
    # In south tile ("2700-1199"), rows 0..3 (N = 1199999, 1199997, 1199995, 1199993) are 5, 7, 9, 11 m away -> code 61
    assert f_west[:4, col_mid].tolist() == [61, 61, 61, 61]
    # Row 4 (N = 1199991, 13 m > 12 m) must be 0
    assert f_west[4, col_mid] == 0

    # 10 m road (5 m radius) at E=2700997 reaches E=2701002.0 -> cols 0..9 in east tile at 0.2 m (last center 2701001.9)
    road_row = 2500  # N = 1199500.0
    assert (c_west[road_row, -10:] == surfaces.ROAD).all()
    assert (c_east[road_row, :10] == surfaces.ROAD).all()
    assert c_east[road_row, 10] == surfaces.NONE


def test_full_2x2_tile_parity_with_surfaces_py(tmp_path):
    """A 2×2 km synthetic region with roads, paths, streams (crossing borders, parallel to borders,
    confluences), rock/water polygons, holes, and underground tunnels matches `surfaces.class_grid`
    and `surfaces.flow_grid` byte-for-byte across the full 2 km × 2 km mosaic.
    """
    layers = {
        "TLM_BODENBEDECKUNG": [
            # Glacier polygon (OBJEKTART 9) spanning all 4 tiles underneath rock, water, path, road
            _polygon(
                "{glacier-big}",
                9,
                [
                    (2700700.0, 1199700.0),
                    (2701300.0, 1199700.0),
                    (2701300.0, 1200300.0),
                    (2700700.0, 1200300.0),
                    (2700700.0, 1199700.0),
                ],
            ),
            # Snowfield / dead ice (OBJEKTART 15) in SW tile
            _polygon(
                "{snowfield-sw}",
                15,
                [
                    (2700100.0, 1199100.0),
                    (2700200.0, 1199100.0),
                    (2700200.0, 1199200.0),
                    (2700100.0, 1199200.0),
                    (2700100.0, 1199100.0),
                ],
            ),
            # Rock polygon spanning all 4 tiles with a hole crossing the border
            _polygon(
                "{rock-big}",
                1,
                [
                    (2700800.0, 1199800.0),
                    (2701200.0, 1199800.0),
                    (2701200.0, 1200200.0),
                    (2700800.0, 1200200.0),
                    (2700800.0, 1199800.0),
                ],
                [
                    (2700980.0, 1199980.0),
                    (2701020.0, 1199980.0),
                    (2701020.0, 1200020.0),
                    (2700980.0, 1200020.0),
                    (2700980.0, 1199980.0),
                ],
            ),
            # Pond straddling north border
            _polygon(
                "{pond-1}",
                10,
                [
                    (2700990.0, 1199990.0),
                    (2701010.0, 1199990.0),
                    (2701010.0, 1200010.0),
                    (2700990.0, 1200010.0),
                    (2700990.0, 1199990.0),
                ],
            ),
        ],
        "TLM_FLIESSGEWAESSER": [
            # Diagonal river crossing all 4 tiles through the center corner (2701000, 1200000)
            _stream(
                "{river-a}",
                (2700900.0, 1199900.0),
                (2701000.0, 1200000.0),
                (2701100.0, 1200100.0),
                verlauf=100,
            ),
            # Waterfall segment meeting near the border, higher UUID for deterministic tie-break
            _stream(
                "{river-b}",
                (2700994.0, 1200005.0),
                (2701006.0, 1199995.0),
                verlauf=500,
            ),
            # Underground stream (must NOT be drawn in classes or flow)
            _stream(
                "{river-underground}",
                (2700998.0, 1199500.0),
                (2701002.0, 1199500.0),
                verlauf=200,
            ),
        ],
        "TLM_STRASSE": [
            # Highway crossing horizontal border
            _road(
                "{road-hw}",
                (2700950.0, 1199950.0),
                (2701050.0, 1200050.0),
                belagsart=100,
                objektart=8,
            ),
            # Hiking path parallel within 2 m of vertical border
            _road(
                "{path-1}",
                (2700999.0, 1199100.0),
                (2700999.0, 1200900.0),
                belagsart=200,
                objektart=16,
            ),
            # Tunnel (NOT_DRAWN)
            _road("{tunnel-1}", (2700500.0, 1199500.0), (2701500.0, 1199500.0), kunstbaute=1000),
        ],
    }
    area_box = (2700000.0, 2702000.0, 1199000.0, 1201000.0)
    world = _write_world(tmp_path / "world.json", area_box)
    raw_root, tlm_path, sha = _write_raw_tlm(tmp_path, layers)
    source_root = tmp_path / "source"
    tiles = ["2700-1199", "2701-1199", "2700-1200", "2701-1200"]

    summary = build_source_surfaces(
        world, _datasets(), _lock(sha), raw_root, source_root, tiles, workers=2
    )
    assert set(summary["built"]) == set(tiles)
    assert summary["skipped"] == []

    # Reference from surfaces.py over the whole 2 km x 2 km area
    grown = (
        area_box[0] - HALO_M,
        area_box[1] + HALO_M,
        area_box[2] - HALO_M,
        area_box[3] + HALO_M,
    )
    area_features = surfaces.read_tlm(tlm_path, surfaces.LAYERS, grown)
    ref_classes = surfaces.class_grid(area_features, area_box, CELL_M)
    ref_flow = surfaces.flow_grid(area_features, area_box, FLOW_CELL_M)

    tile_classes = {}
    tile_flows = {}
    for tile in tiles:
        c, f, sidecar = read_tile_surfaces(source_root, tile)
        assert c.shape == (CLASSES_PIXELS, CLASSES_PIXELS)
        assert f.shape == (FLOW_PIXELS, FLOW_PIXELS)
        assert REQUIRED_SIDECAR_FIELDS <= set(sidecar)
        assert set(sidecar) == SIDECAR_KEYS
        tile_classes[tile] = c
        tile_flows[tile] = f

    mosaic_classes = _stitch_tiles(
        tile_classes, [["2700-1200", "2701-1200"], ["2700-1199", "2701-1199"]]
    )
    mosaic_flow = _stitch_tiles(
        tile_flows, [["2700-1200", "2701-1200"], ["2700-1199", "2701-1199"]]
    )

    assert np.array_equal(mosaic_classes, ref_classes)
    assert np.array_equal(mosaic_flow, ref_flow)
    # Sanity: non-trivial pixels exist on both classes (all 0..5 including glacier) and flow
    assert set(np.unique(mosaic_classes)) == {0, 1, 2, 3, 4, 5}
    assert (mosaic_flow > 0).any()


def test_parity_with_shared_surfaces_fixture_classes(tmp_path):
    """Build tiles 2700-1199 and 2700-1200 from `tests/shared/surfaces_fixture` and verify the
    sliced 0.2 m classes match `surfaces_vectors.json` byte-for-byte.
    """
    source_layers = json.loads((FIXTURE / "source.json").read_text(encoding="utf-8"))
    world = load_world(FIXTURE / "world.json")
    raw_root, _tlm_path, sha = _write_raw_tlm(tmp_path, source_layers)
    source_root = tmp_path / "source"
    tiles = ["2700-1199", "2700-1200"]

    build_source_surfaces(world, _datasets(), _lock(sha), raw_root, source_root, tiles, workers=2)
    c_south, _, _ = read_tile_surfaces(source_root, "2700-1199")
    c_north, _, _ = read_tile_surfaces(source_root, "2700-1200")
    mosaic = np.vstack([c_north, c_south])  # N 1201000 down to N 1199000, E 2700000..2701000

    e_min, e_max, n_min, n_max = world.area("fixture")  # 2700012..2700052, 1199971..1200001
    r0 = round((1201000.0 - n_max) / CELL_M)
    r1 = round((1201000.0 - n_min) / CELL_M)
    c0 = round((e_min - 2700000.0) / CELL_M)
    c1 = round((e_max - 2700000.0) / CELL_M)
    sliced = np.ascontiguousarray(mosaic[r0:r1, c0:c1])
    assert _sha(sliced) == VECTORS["pixels_sha256"]["0.2"]


# ------------------------------------------------------------------ spatial index & sparse mode


def test_spatial_index_matches_read_tlm_and_handles_sparse_tiles(tmp_path):
    """`build_tlm_index` matches `surfaces.read_tlm` per tile in both contiguous and sparse modes."""
    layers = {
        "TLM_BODENBEDECKUNG": [
            _polygon(
                "{rock-a}",
                1,
                [
                    (2620100.0, 1090100.0),
                    (2620200.0, 1090100.0),
                    (2620200.0, 1090200.0),
                    (2620100.0, 1090200.0),
                    (2620100.0, 1090100.0),
                ],
            ),
            _polygon(
                "{rock-far}",
                2,
                [
                    (2750100.0, 1200100.0),
                    (2750200.0, 1200100.0),
                    (2750200.0, 1200200.0),
                    (2750100.0, 1200200.0),
                    (2750100.0, 1200100.0),
                ],
            ),
        ],
        "TLM_FLIESSGEWAESSER": [
            _stream("{stream-near-a}", (2621008.0, 1090500.0), (2621008.0, 1090600.0)),
            _stream("{stream-far-outside}", (2621015.0, 1090500.0), (2621015.0, 1090600.0)),
        ],
        "TLM_STRASSE": [
            _road("{road-a}", (2620500.0, 1090500.0), (2620999.0, 1090500.0)),
        ],
    }
    _raw_root, tlm_path, _sha_val = _write_raw_tlm(tmp_path, layers)
    # Distance > 100 km triggers sparse per-tile filter mode (use_overall = False)
    tiles = ["2620-1090", "2750-1200", "2625-1095"]
    index = build_tlm_index(tlm_path, tiles)

    for tile in tiles:
        expected = surfaces.read_tlm(tlm_path, surfaces.LAYERS, tile_halo_box(tile))
        assert index.features_for_tile(tile) == expected

    # Empty tile (like an Italian tile with zero swissTLM3D features) produces all-zero grids
    classes_empty, flow_empty = tile_surface_grids(
        index.features_for_tile("2625-1095"), "2625-1095"
    )
    assert classes_empty.shape == (CLASSES_PIXELS, CLASSES_PIXELS)
    assert flow_empty.shape == (FLOW_PIXELS, FLOW_PIXELS)
    assert not classes_empty.any()
    assert not flow_empty.any()

    # Empty tile list returns empty index cleanly without opening GDB
    empty_idx = build_tlm_index(tmp_path / "missing.gdb.zip", [])
    assert empty_idx.tile_indices == {}


def test_duplicate_uuid_is_refused_in_contiguous_and_sparse_modes(tmp_path):
    dup_a = _road("{DUP-UUID}", (2620100.0, 1090100.0), (2620200.0, 1090200.0))
    dup_b = _road("{DUP-UUID}", (2750100.0, 1200100.0), (2750200.0, 1200200.0))
    _raw_root, tlm_path, _sha_val = _write_raw_tlm(
        tmp_path,
        {"TLM_BODENBEDECKUNG": [], "TLM_FLIESSGEWAESSER": [], "TLM_STRASSE": [dup_a, dup_b]},
    )
    with pytest.raises(SourceSurfacesError, match="UUID twice"):
        build_tlm_index(tlm_path, ["2620-1090", "2750-1200"])

    dup_near_b = _road("{DUP-UUID}", (2620300.0, 1090300.0), (2620400.0, 1090400.0))
    tmp2 = tmp_path / "near"
    tmp2.mkdir()
    _, tlm_near, _ = _write_raw_tlm(
        tmp2,
        {"TLM_BODENBEDECKUNG": [], "TLM_FLIESSGEWAESSER": [], "TLM_STRASSE": [dup_a, dup_near_b]},
    )
    with pytest.raises(SourceSurfacesError, match="UUID twice"):
        build_tlm_index(tlm_near, ["2620-1090"])


# ------------------------------------------------------------------ determinism, MP, skip-if-current


def test_determinism_multiprocess_and_skip_if_up_to_date(tmp_path, monkeypatch):
    layers = {
        "TLM_BODENBEDECKUNG": [
            _polygon(
                "{rock-1}",
                1,
                [
                    (2700100.0, 1199100.0),
                    (2700300.0, 1199100.0),
                    (2700300.0, 1199300.0),
                    (2700100.0, 1199300.0),
                    (2700100.0, 1199100.0),
                ],
            )
        ],
        "TLM_FLIESSGEWAESSER": [
            _stream("{stream-1}", (2700996.0, 1199100.0), (2701004.0, 1199900.0)),
        ],
        "TLM_STRASSE": [
            _road("{road-1}", (2700500.0, 1199500.0), (2701500.0, 1199500.0)),
        ],
    }
    world_path = tmp_path / "world.json"
    world = _write_world(world_path, (2700000.0, 2702000.0, 1199000.0, 1200000.0))
    raw_root, _tlm_path, sha = _write_raw_tlm(tmp_path, layers)
    lock = _lock(sha)
    datasets = _datasets()
    tiles = ["2700-1199", "2701-1199"]

    out_single = tmp_path / "src_single"
    out_multi = tmp_path / "src_multi"
    res1 = build_source_surfaces(world, datasets, lock, raw_root, out_single, tiles, workers=1)
    res2 = build_source_surfaces(world, datasets, lock, raw_root, out_multi, tiles, workers=2)

    assert res1["built"] == tiles and res2["built"] == tiles
    assert res1["entry_sha256"] == entry_sha256(lock["datasets"]["swisstlm3d"])
    for tile in tiles:
        assert (
            tile_classes_path(out_single, tile).read_bytes()
            == tile_classes_path(out_multi, tile).read_bytes()
        )
        assert (
            tile_flow_path(out_single, tile).read_bytes()
            == tile_flow_path(out_multi, tile).read_bytes()
        )
        assert (
            tile_sidecar_path(out_single, tile).read_bytes()
            == tile_sidecar_path(out_multi, tile).read_bytes()
        )
        assert (
            verify_tile_surfaces(
                out_multi,
                tile,
                world_sha256=res2["world_sha256"],
                tlm_entry_sha256=res2["entry_sha256"],
                source=res2["source"],
            )
            == res2["tiles"][tile]
        )

    # Second run skips all tiles without opening the FileGDB
    def fail_if_called(*_args, **_kwargs):
        raise AssertionError("build_tlm_index should not be called when all tiles are up-to-date")

    monkeypatch.setattr(source_surfaces, "build_tlm_index", fail_if_called)
    res_skip = build_source_surfaces(world, datasets, lock, raw_root, out_multi, tiles, workers=2)
    assert res_skip["built"] == []
    assert res_skip["skipped"] == tiles
    assert res_skip["tiles"] == res2["tiles"]

    # Corrupting one tile's flow PNG triggers rebuild of only that tile
    monkeypatch.undo()
    tile_flow_path(out_multi, "2701-1199").write_bytes(b"corrupted")
    res_partial = build_source_surfaces(
        world, datasets, lock, raw_root, out_multi, tiles, workers=1
    )
    assert res_partial["skipped"] == ["2700-1199"]
    assert res_partial["built"] == ["2701-1199"]
    assert (
        tile_flow_path(out_multi, "2701-1199").read_bytes()
        == tile_flow_path(out_single, "2701-1199").read_bytes()
    )

    # force=True rebuilds everything
    res_force = build_source_surfaces(
        world, datasets, lock, raw_root, out_multi, tiles, workers=1, force=True
    )
    assert res_force["built"] == tiles
    assert res_force["skipped"] == []


# ------------------------------------------------------------------ verification & refusals


def test_verification_and_pre_write_refusals(tmp_path):
    layers = {"TLM_BODENBEDECKUNG": [], "TLM_FLIESSGEWAESSER": [], "TLM_STRASSE": []}
    world_path = tmp_path / "world.json"
    world = _write_world(world_path, (2700000.0, 2701000.0, 1199000.0, 1200000.0))
    raw_root, tlm_path, sha = _write_raw_tlm(tmp_path, layers)
    datasets = _datasets()
    lock = _lock(sha)
    source_root = tmp_path / "source"

    # Invalid workers refused before creating anything
    for bad_workers in (0, -1, True, "2"):
        with pytest.raises(SourceSurfacesError, match="workers"):
            build_source_surfaces(
                world, datasets, lock, raw_root, source_root, ["2700-1199"], workers=bad_workers
            )
    assert not source_root.exists()

    # Non-owner axes refused before reading raw
    bad_world_raw = json.loads(world_path.read_text(encoding="utf-8"))
    bad_world_raw["axes"] = {"x": "+e", "y": "+n", "z": "+h"}
    bad_world_path = tmp_path / "bad_world.json"
    raw_bytes = json.dumps(bad_world_raw).encode("utf-8")
    bad_world_path.write_bytes(raw_bytes)
    bad_world = parse_world(raw_bytes, bad_world_path)
    with pytest.raises(SourceSurfacesError, match="axes"):
        build_source_surfaces(
            bad_world, datasets, lock, tmp_path / "no_raw", source_root, ["2700-1199"]
        )
    assert not source_root.exists()

    # Missing provenance / mismatched sha256 refused before creating source_root
    bad_lock = _lock("0" * 64)
    with pytest.raises(surfaces.SurfacesError):
        build_source_surfaces(world, datasets, bad_lock, raw_root, source_root, ["2700-1199"])
    assert not source_root.exists()

    # Build valid tile, then test verify_tile_surfaces catches tampered PNG or sidecar
    build_source_surfaces(world, datasets, lock, raw_root, source_root, ["2700-1199"])
    assert verify_tile_surfaces(source_root, "2700-1199")["tile"] == "2700-1199"

    classes_file = tile_classes_path(source_root, "2700-1199")
    orig_bytes = classes_file.read_bytes()
    classes_file.write_bytes(b"not-a-png")
    with pytest.raises(SourceSurfacesError, match="SHA-256"):
        verify_tile_surfaces(source_root, "2700-1199")
    classes_file.write_bytes(orig_bytes)

    sidecar_file = tile_sidecar_path(source_root, "2700-1199")
    sidecar = json.loads(sidecar_file.read_text(encoding="utf-8"))
    sidecar["classes_pixels_sha256"] = "0" * 64
    sidecar_file.write_text(json.dumps(sidecar), encoding="utf-8")
    with pytest.raises(SourceSurfacesError, match="pixels have SHA-256"):
        verify_tile_surfaces(source_root, "2700-1199")

    # Empty tiles list validates inputs and writes nothing
    empty_out = tmp_path / "empty_out"
    res_empty = build_source_surfaces(world, datasets, lock, raw_root, empty_out, [])
    assert res_empty["built"] == [] and res_empty["skipped"] == [] and res_empty["tiles"] == {}
    assert not empty_out.exists()

    # Missing layer in GDB raises SourceSurfacesError
    bad_gdb_dir = tmp_path / "bad_gdb"
    bad_gdb_dir.mkdir()
    bad_gdb = zipped_tlm(bad_gdb_dir, {"TLM_STRASSE": []})
    with pytest.raises(SourceSurfacesError, match="no layer TLM_BODENBEDECKUNG"):
        build_tlm_index(bad_gdb, ["2700-1199"])

    # Default tiles from sole configured area in world when tiles=None
    default_out = tmp_path / "default_out"
    res_default = build_source_surfaces(world, datasets, lock, raw_root, default_out)
    assert res_default["built"] == ["2700-1199"]

    # Corrupted raw file size refused cleanly
    tlm_path.write_bytes(b"truncated")
    with pytest.raises(surfaces.SurfacesError, match="bytes"):
        build_source_surfaces(world, datasets, lock, raw_root, tmp_path / "src2", ["2700-1199"])
    assert not (tmp_path / "src2").exists()
