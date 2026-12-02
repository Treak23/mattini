"""Tests for `mattini.boundaries`: swissBOUNDARIES3D FileGDB reader and tile grids."""

from __future__ import annotations

import zipfile
from pathlib import Path

import fiona
import pytest
from fiona.crs import CRS
from synthetic_tlm import SWISSTOPO_GRID

from mattini import boundaries
from mattini.datasets import load_datasets

MUNICIPALITY_SCHEMA = {
    "geometry": "3D MultiPolygon",
    "properties": {"BFS_NUMMER": "int32", "NAME": "str:100"},
}
COUNTRY_SCHEMA = {
    "geometry": "3D MultiPolygon",
    "properties": {"ICC": "str:5", "NAME": "str:100"},
}


def _zipped_boundaries(
    folder: Path,
    municipalities: list[tuple[int, str, list]],
    countries: list[tuple[str, str, list]] | None = None,
    *,
    gdb: str = "swissBOUNDARIES3D_test.gdb",
    zip_name: str = "swissboundaries3d_test_2056_5728.gdb.zip",
    backslash: bool = True,
) -> Path:
    """Write a synthetic FileGDB zip with backslash-separated member names."""
    target = folder / gdb
    with fiona.open(
        target,
        "w",
        driver="OpenFileGDB",
        schema=MUNICIPALITY_SCHEMA,
        crs=CRS.from_epsg(2056),
        layer=boundaries.MUNICIPALITY_LAYER,
        **SWISSTOPO_GRID,
    ) as dst:
        for bfs, name, coords in municipalities:
            dst.write(
                {
                    "geometry": {"type": "MultiPolygon", "coordinates": coords},
                    "properties": {"BFS_NUMMER": bfs, "NAME": name},
                }
            )
    if countries is not None:
        with fiona.open(
            target,
            "w",
            driver="OpenFileGDB",
            schema=COUNTRY_SCHEMA,
            crs=CRS.from_epsg(2056),
            layer=boundaries.COUNTRY_LAYER,
            **SWISSTOPO_GRID,
        ) as dst:
            for icc, name, coords in countries:
                dst.write(
                    {
                        "geometry": {"type": "MultiPolygon", "coordinates": coords},
                        "properties": {"ICC": icc, "NAME": name},
                    }
                )
    out = folder / zip_name
    sep = "\\" if backslash else "/"
    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as archive:
        for member in sorted(target.iterdir()):
            info = zipfile.ZipInfo("member")
            info.filename = f"{gdb}{sep}{member.name}"
            info.compress_type = zipfile.ZIP_DEFLATED
            archive.writestr(info, member.read_bytes())
    return out


def _rect(
    e0: float, e1: float, n0: float, n1: float, z: float = 1600.0
) -> list[tuple[float, float, float]]:
    return [(e0, n0, z), (e0, n1, z), (e1, n1, z), (e1, n0, z), (e0, n0, z)]


def test_datasets_config_pins_swissboundaries3d():
    entry = load_datasets()["swissboundaries3d"]
    assert entry == {
        "collection": "ch.swisstopo.swissboundaries3d",
        "edition": "2026-01",
        "attribution": "© swisstopo",
    }


def test_reads_backslash_gdb_zip_and_computes_touching_tiles_with_clamp(tmp_path):
    # Municipality spanning E 2'635'500..2'637'500, N 1'094'500..1'095'500 plus an exclave/other BFS.
    zermatt_coords = [[_rect(2635500.0, 2637500.0, 1094500.0, 1095500.0)]]
    other_coords = [[_rect(2610000.0, 2611000.0, 1090000.0, 1091000.0)]]
    ch_coords = [[_rect(2633000.0, 2637500.0, 1092000.0, 1098000.0)]]
    zip_path = _zipped_boundaries(
        tmp_path,
        [(6300, "Zermatt", zermatt_coords), (6299, "Täsch", other_coords)],
        [("CH", "Schweiz", ch_coords)],
        backslash=True,
    )

    boundary = boundaries.read_municipality_boundary(zip_path, 6300)
    assert boundary.bfs_nummer == 6300
    assert boundary.name == "Zermatt"

    direct = boundaries.touching_tiles(boundary, buffer_m=0.0, max_e_m=None)
    assert direct == [
        "2635-1094",
        "2635-1095",
        "2636-1094",
        "2636-1095",
        "2637-1094",
        "2637-1095",
    ]

    # Without E clamp, E=2639 (2639000..2640000) is within 2000 m of 2637500 (distance 1500 m).
    unclamped = boundaries.touching_tiles(boundary, buffer_m=2000.0, max_e_m=None)
    assert any(t.startswith("2639-") for t in unclamped)

    # Clamped to E <= 2639000 keeps tiles up to 2638-* (E 2638000..2639000) and drops 2639-*.
    clamped = boundaries.touching_tiles(boundary, buffer_m=2000.0, max_e_m=2_639_000.0)
    assert not any(t.startswith("2639-") for t in clamped)
    assert any(t.startswith("2638-") for t in clamped)
    # Deterministic east-outer, north-inner ordering.
    assert clamped == sorted(clamped, key=lambda t: tuple(int(part) for part in t.split("-")))

    # Diagonal corner distance check: corner of 2633-1092 is (2634000, 1093000).
    # Distance to (2635500, 1094500) = hypot(1500, 1500) = 2121.32 m > 2000 -> excluded.
    # Tile 2633-1093 has east edge 2634000, north range 1093..1094 -> corner (2634000, 1094000):
    # hypot(1500, 500) = 1581.14 m <= 2000 -> included.
    assert "2633-1092" not in clamped
    assert "2633-1093" in clamped

    ch_rings = boundaries.read_country_rings(zip_path, "CH")
    inside, outside = boundaries.partition_tiles_by_country(clamped, ch_rings)
    assert len(inside) + len(outside) == len(clamped)
    assert "2638-1094" in outside
    assert "2635-1094" in inside


def test_diagonal_segment_without_vertices_in_tile_is_detected(tmp_path):
    # Triangle whose vertices lie outside 2624-1095, while its edge crosses 2624-1095.
    tri = [
        [
            [
                (2623500.0, 1094500.0, 0.0),
                (2625500.0, 1096500.0, 0.0),
                (2625500.0, 1094500.0, 0.0),
                (2623500.0, 1094500.0, 0.0),
            ]
        ]
    ]
    zip_path = _zipped_boundaries(tmp_path, [(6300, "Zermatt", tri)])
    boundary = boundaries.read_municipality_boundary(zip_path, 6300)
    direct = boundaries.touching_tiles(boundary, buffer_m=0.0, max_e_m=None)
    assert "2624-1095" in direct
    # Center of 2624-1094 is inside triangle (Wait: 1094500..1095000), center of 2625-1095 is inside.
    assert "2625-1095" in direct


def test_polygon_hole_excludes_interior_tile_when_buffer_is_zero(tmp_path):
    # Outer square E 2620..2625, N 1090..1095 with a 3x3 km hole E 2621..2624, N 1091..1094.
    # Tile 2622-1092 lies strictly inside the hole (1 km from every ring edge).
    outer = _rect(2620000.0, 2625000.0, 1090000.0, 1095000.0)
    hole = list(reversed(_rect(2621000.0, 2624000.0, 1091000.0, 1094000.0)))
    zip_path = _zipped_boundaries(tmp_path, [(6300, "Zermatt", [[outer, hole]])])
    boundary = boundaries.read_municipality_boundary(zip_path, 6300)
    direct = boundaries.touching_tiles(boundary, buffer_m=0.0, max_e_m=None)
    assert "2622-1092" not in direct
    assert "2620-1090" in direct


def test_valley_floor_tiles_and_mask_cover_expected_landmarks():
    tiles = boundaries.VALLEY_FLOOR_TILES
    assert 24 <= len(tiles) <= 28
    assert len(set(tiles)) == len(tiles)
    assert list(tiles) == sorted(tiles, key=lambda t: tuple(int(p) for p in t.split("-")))
    expected_landmarks = {
        "Zermatt",
        "Winkelmatten",
        "Spiss",
        "Furi",
        "Zmutt",
        "Findeln",
        "Sunnegga",
        "Täsch edge",
    }
    assert set(boundaries.VALLEY_FLOOR_LANDMARKS) == expected_landmarks
    for landmark, tile in boundaries.VALLEY_FLOOR_LANDMARKS.items():
        assert tile in tiles, f"{landmark} ({tile}) missing from VALLEY_FLOOR_TILES"

    sample = ["2620-1094", "2621-1095", "2623-1096", "2627-1096"]
    assert boundaries.valley_floor_mask(sample) == [False, True, True, False]


def test_refuses_bad_archives_missing_layers_and_bad_bfs(tmp_path):
    missing = tmp_path / "absent.gdb.zip"
    with pytest.raises(boundaries.BoundariesError, match=str(missing)):
        boundaries.read_municipality_boundary(missing)

    bad_zip = tmp_path / "not_a_zip.gdb.zip"
    bad_zip.write_bytes(b"not a zip")
    with pytest.raises(boundaries.BoundariesError, match="cannot read it as a zip"):
        boundaries.read_municipality_boundary(bad_zip)

    no_gdb = tmp_path / "empty.gdb.zip"
    with zipfile.ZipFile(no_gdb, "w") as z:
        z.writestr("readme.txt", "hi")
    with pytest.raises(boundaries.BoundariesError, match="expected exactly one .gdb folder"):
        boundaries.read_municipality_boundary(no_gdb)

    valid = _zipped_boundaries(
        tmp_path, [(6300, "Zermatt", [[_rect(2623000.0, 2624000.0, 1095000.0, 1096000.0)]])]
    )
    with pytest.raises(boundaries.BoundariesError, match="BFS_NUMMER=9999"):
        boundaries.read_municipality_boundary(valid, 9999)
    with pytest.raises(boundaries.BoundariesError, match="has no layer NO_SUCH_LAYER"):
        boundaries.read_municipality_boundary(valid, 6300, layer="NO_SUCH_LAYER")
