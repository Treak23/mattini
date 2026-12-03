"""Tests for 3D bridge deck extrusion, determinism, 64-bit LV95 transforms, and source_bridges."""

from __future__ import annotations

import hashlib
import json
from pathlib import Path

import numpy as np
import pytest

from mattini import bridges, source_bridges
from mattini.world import World, parse_world

WORLD_JSON = {
    "schema": 1,
    "crs": {"horizontal": "EPSG:2056", "vertical": "EPSG:5728"},
    "origin_lv95": {"e": 2624000.13, "n": 1096000.44},
    "height_offset_m": 1600.0,
    "axes": {"x": "+e", "y": "+h", "z": "-n"},
    "areas": {
        "fixture": {
            "e_min": 2624000.0,
            "e_max": 2625000.0,
            "n_min": 1096000.0,
            "n_max": 1097000.0,
        }
    },
}


def _make_world(tmp_path: Path, axes: dict[str, str] | None = None) -> tuple[World, str]:
    data = dict(WORLD_JSON)
    if axes is not None:
        data["axes"] = axes
    raw = (json.dumps(data, indent=2, sort_keys=True) + "\n").encode("utf-8")
    p = tmp_path / "world.json"
    p.write_bytes(raw)
    return parse_world(raw, p), hashlib.sha256(raw).hexdigest()


def test_extrude_straight_bridge_watertight_and_64bit_origin_subtraction(tmp_path: Path) -> None:
    world, _ = _make_world(tmp_path)
    # Non-float32-exact LV95 trap coordinates (origin 2624000.13 -> offset +100.25 exactly)
    pts = [
        bridges.snap_point((2624100.38, 1096200.44, 1620.0)),
        bridges.snap_point((2624120.38, 1096200.44, 1621.0)),
    ]
    res = bridges.extrude_bridge_polyline(pts, width_m=4.0, thickness_m=0.6, world=world)
    assert res is not None
    verts, tris = res
    assert verts.shape == (8, 3)
    assert tris.shape == (12, 3)
    # Every directed edge must have an exact opposite directed edge (closed manifold solid)
    edges = set()
    for a, b, c in tris.tolist():
        for u, v in ((a, b), (b, c), (c, a)):
            assert (u, v) not in edges
            edges.add((u, v))
    for u, v in edges:
        assert (v, u) in edges
    # Check 64-bit origin subtraction preserved fractional precision (2624100.38 - 2624000.13 = 100.25)
    assert np.isclose(verts[:, 0].min(), 100.25, atol=1e-4)
    assert np.isclose(verts[:, 0].max(), 120.25, atol=1e-4)
    # Width 4.0 m -> ±2.0 m around z = -200.0
    assert np.isclose(verts[:, 2].min(), -202.0, atol=1e-4)
    assert np.isclose(verts[:, 2].max(), -198.0, atol=1e-4)
    # Height 1620..1621 minus height_offset 1600 -> top 20..21, bottom 19.4..20.4
    assert np.isclose(verts[:, 1].min(), 19.4, atol=1e-4)
    assert np.isclose(verts[:, 1].max(), 21.0, atol=1e-4)
    # Outward signed volume positive
    v64 = [tuple(float(x) for x in row) for row in verts]
    assert bridges._signed_volume_64(v64, [tuple(t) for t in tris.tolist()]) > 0.0


def test_extrude_rotated_axes_keeps_positive_signed_volume(tmp_path: Path) -> None:
    world, _ = _make_world(tmp_path, axes={"x": "-e", "y": "+h", "z": "+n"})
    pts = [(2624100.0, 1096100.0, 1610.0), (2624110.0, 1096105.0, 1610.0)]
    res = bridges.extrude_bridge_polyline(pts, width_m=3.5, thickness_m=0.9, world=world)
    assert res is not None
    verts, tris = res
    v64 = [tuple(float(x) for x in row) for row in verts]
    assert bridges._signed_volume_64(v64, [tuple(t) for t in tris.tolist()]) > 0.0


def test_build_bridge_chunks_filters_kunstbaute_and_orders_deterministically(
    tmp_path: Path,
) -> None:
    world, _ = _make_world(tmp_path)
    box = world.areas["fixture"]
    feats = [
        {
            "layer": bridges.EISENBAHN,
            "uuid": "{B-RAIL}",
            "attributes": {"KUNSTBAUTE": 200, "OBJEKTART": 6, "ANZAHL_SPUREN": 1},
            "parts": [[(2624200.0, 1096300.0, 1630.0), (2624250.0, 1096310.0, 1632.0)]],
        },
        {
            "layer": bridges.STRASSE,
            "uuid": "{A-ROAD}",
            "attributes": {"KUNSTBAUTE": 200, "OBJEKTART": 10},
            "parts": [
                [
                    (2624100.0, 1096100.0, 1610.0),
                    (2624110.0, 1096100.0, 1611.0),
                    (2624120.0, 1096110.0, 1611.0),
                ]
            ],
        },
        {
            # Not a bridge (KUNSTBAUTE 100) -> ignored
            "layer": bridges.STRASSE,
            "uuid": "{C-GROUND}",
            "attributes": {"KUNSTBAUTE": 100, "OBJEKTART": 10},
            "parts": [[(2624300.0, 1096300.0, 1605.0), (2624320.0, 1096300.0, 1605.0)]],
        },
        {
            # Outside box -> ignored
            "layer": bridges.STRASSE,
            "uuid": "{D-OUTSIDE}",
            "attributes": {"KUNSTBAUTE": 200, "OBJEKTART": 10},
            "parts": [[(2626100.0, 1096100.0, 1610.0), (2626120.0, 1096100.0, 1610.0)]],
        },
    ]
    c1 = bridges.build_bridge_chunks(feats, box, world)
    c2 = bridges.build_bridge_chunks(list(reversed(feats)), box, world)
    assert len(c1) == 1
    assert c1[0]["tile"] == "2624-1096"
    assert c1[0]["bridges"] == 2
    assert c1[0]["sha256"] == c2[0]["sha256"]
    assert c1[0]["data"] == c2[0]["data"]


def test_snap_point_refuses_2d_and_off_grid() -> None:
    with pytest.raises(bridges.BridgesError, match="3D vertex"):
        bridges.snap_point((2624000.0, 1096000.0))
    with pytest.raises(bridges.BridgesError, match="storage grid"):
        bridges.snap_point((2624000.0005, 1096000.0, 1600.0))


def test_config_and_built_bridges_block_roundtrip(tmp_path: Path) -> None:
    world, world_sha = _make_world(tmp_path)
    box = world.areas["fixture"]
    feats = [
        {
            "layer": bridges.STRASSE,
            "uuid": "{U1}",
            "attributes": {"KUNSTBAUTE": 200, "OBJEKTART": 10},
            "parts": [[(2624010.0, 1096010.0, 1605.0), (2624030.0, 1096010.0, 1605.0)]],
        }
    ]
    chunks = bridges.build_bridge_chunks(feats, box, world)
    datasets = {
        "swisstlm3d": {
            "collection": "ch.swisstopo.swisstlm3d",
            "edition": "2026-02",
            "attribution": "© swisstopo",
        }
    }
    from mattini.lock import entry_sha256

    lock_entry = {
        "collection": "ch.swisstopo.swisstlm3d",
        "edition": "2026-02",
        "file": "tlm.zip",
        "sha256": "a" * 64,
    }
    lock = {"schema": 1, "datasets": {"swisstlm3d": lock_entry}}
    source = bridges._tlm_source(datasets, lock_entry)
    out = tmp_path / "out"
    written = bridges.write_bridges(out, "fixture", chunks, box, world_sha, source)
    assert (out / "bridges" / "2624-1096.bin").is_file()
    cfg = {
        "schema": 1,
        "areas": {
            "fixture": {
                "computed_for": {
                    "inputs_sha256": entry_sha256(lock_entry),
                    "world_sha256": world_sha,
                },
                "expected_sha256": {"2624-1096": chunks[0]["sha256"]},
            }
        },
    }
    bridges.check_bridges_config(cfg)
    checked = bridges.built_bridges_block(out, cfg, world, world_sha, datasets, lock)
    assert checked == written

    # Corrupt chunk file -> refused
    (out / "bridges" / "2624-1096.bin").write_bytes(b"\x00" * len(chunks[0]["data"]))
    with pytest.raises(bridges.BridgesError, match="sha256"):
        bridges.built_bridges_block(out, cfg, world, world_sha, datasets, lock)


def test_source_bridges_parse_tile_validation() -> None:
    assert source_bridges.parse_tile("2624-1096") == (2624, 1096)
    with pytest.raises(source_bridges.SourceBridgesError):
        source_bridges.parse_tile("not-a-tile")


def test_per_layer_kunstbaute_excludes_rail_gallery_and_includes_covered_bridges(
    tmp_path: Path,
) -> None:
    world, _ = _make_world(tmp_path)
    box = world.areas["fixture"]
    feats = [
        {
            # Rail gallery (400 in TLM_BAHN_KUNSTBAUTE_CD) -> excluded
            "layer": bridges.EISENBAHN,
            "uuid": "{RAIL-GAL}",
            "attributes": {"KUNSTBAUTE": 400, "OBJEKTART": 2, "ANZAHL_SPUREN": 1},
            "parts": [[(2624100.0, 1096100.0, 1610.0), (2624120.0, 1096100.0, 1610.0)]],
        },
        {
            # Rail covered bridge (500 in TLM_BAHN_KUNSTBAUTE_CD) -> included
            "layer": bridges.EISENBAHN,
            "uuid": "{RAIL-COV}",
            "attributes": {"KUNSTBAUTE": 500, "OBJEKTART": 0, "ANZAHL_SPUREN": 2},
            "parts": [[(2624200.0, 1096200.0, 1610.0), (2624220.0, 1096200.0, 1610.0)]],
        },
        {
            # Road covered bridge (400 in TLM_STRASSE_KUNSTBAUTE_CD) -> included
            "layer": bridges.STRASSE,
            "uuid": "{ROAD-COV}",
            "attributes": {"KUNSTBAUTE": 400, "OBJEKTART": 16},
            "parts": [[(2624300.0, 1096300.0, 1610.0), (2624320.0, 1096300.0, 1610.0)]],
        },
    ]
    chunks = bridges.build_bridge_chunks(feats, box, world)
    assert len(chunks) == 1
    assert chunks[0]["bridges"] == 2
    assert (
        bridges._bridge_width_and_thickness(bridges.EISENBAHN, {"KUNSTBAUTE": 400, "OBJEKTART": 2})
        is None
    )
    assert bridges._bridge_width_and_thickness(
        bridges.EISENBAHN, {"KUNSTBAUTE": 500, "OBJEKTART": 0, "ANZAHL_SPUREN": 2}
    ) == (8.0, bridges.RAIL_DECK_THICKNESS_M)
    assert bridges._bridge_width_and_thickness(
        bridges.STRASSE, {"KUNSTBAUTE": 400, "OBJEKTART": 16}
    ) == (1.0, bridges.ROAD_DECK_THICKNESS_M)


def test_read_tlm_bridges_handles_backslash_zip_members(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    import types
    import zipfile

    import fiona

    zip_path = tmp_path / "tlm_backslash.gdb.zip"
    with zipfile.ZipFile(zip_path, "w") as zf:
        zf.writestr("sample.gdb\\a00000001.gdbtable", b"placeholder")

    seen_uris: list[str] = []

    fake_geom = types.SimpleNamespace(
        type="MultiLineString",
        coordinates=[[(2624100.0, 1096100.0, 1610.0), (2624120.0, 1096100.0, 1610.0)]],
    )

    class _FakeSrc:
        def __init__(self, feats):
            self._feats = feats

        def __enter__(self):
            return self

        def __exit__(self, *_exc):
            return False

        def filter(self, bbox=None):
            return iter(self._feats)

    def fake_listlayers(uri: str):
        seen_uris.append(uri)
        return [bridges.STRASSE, bridges.EISENBAHN]

    def fake_open(uri: str, layer: str):
        if layer == bridges.STRASSE:
            feats = [
                types.SimpleNamespace(
                    properties={"UUID": "{R1}", "KUNSTBAUTE": 200, "OBJEKTART": 10},
                    geometry=fake_geom,
                )
            ]
        else:
            feats = [
                types.SimpleNamespace(
                    properties={
                        "UUID": "{E_GAL}",
                        "KUNSTBAUTE": 400,
                        "OBJEKTART": 2,
                        "ANZAHL_SPUREN": 1,
                    },
                    geometry=fake_geom,
                ),
                types.SimpleNamespace(
                    properties={
                        "UUID": "{E_BR}",
                        "KUNSTBAUTE": 200,
                        "OBJEKTART": 2,
                        "ANZAHL_SPUREN": 1,
                    },
                    geometry=fake_geom,
                ),
            ]
        return _FakeSrc(feats)

    monkeypatch.setattr(fiona, "listlayers", fake_listlayers)
    monkeypatch.setattr(fiona, "open", fake_open)

    box = (2624000.0, 2625000.0, 1096000.0, 1097000.0)
    got = bridges.read_tlm_bridges(zip_path, box)
    assert seen_uris == [f"/vsizip/{zip_path.resolve().as_posix()}/sample.gdb"]
    assert [(f["layer"], f["uuid"]) for f in got] == [
        (bridges.EISENBAHN, "{E_BR}"),
        (bridges.STRASSE, "{R1}"),
    ]


def test_default_source_tiles_includes_absent_tiles(tmp_path: Path) -> None:
    from mattini.__main__ import _default_source_tiles

    world, _ = _make_world(tmp_path)
    pinned = {
        "datasets": {
            "swissalti3d": {
                "tiles": {"2624-1096": {}, "2625-1096": {}},
                "absent": ["2624-1095", "2625-1095"],
            }
        }
    }
    assert _default_source_tiles(world, pinned, None, None) == [
        "2624-1095",
        "2624-1096",
        "2625-1095",
        "2625-1096",
    ]
    assert _default_source_tiles(world, pinned, ["2624-1096"], None) == ["2624-1096"]
    assert _default_source_tiles(world, pinned, None, "fixture") == ["2624-1096"]
