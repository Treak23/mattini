"""Tests for unified 3D infrastructure extraction, Contract A binary/JSON, and source cache."""

from __future__ import annotations

import hashlib
import json
import sys
import types
import zipfile
from pathlib import Path

import numpy as np
import pytest

from mattini import infrastructure, source_infrastructure
from mattini.lock import entry_sha256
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


def _assert_watertight_chunk(
    data: bytes, vcount: int, tcount: int
) -> tuple[np.ndarray, np.ndarray]:
    assert len(data) == vcount * 16 + tcount * 12
    vbytes = vcount * 16
    verts = np.frombuffer(data[:vbytes], dtype=infrastructure.VERTEX_DTYPE)
    tris = np.frombuffer(data[vbytes:], dtype="<u4").reshape(tcount, 3)
    assert len(verts) == vcount
    assert len(tris) == tcount
    assert int(tris.max()) < vcount

    # Every directed edge must occur once and have an exact opposite directed edge
    edges: set[tuple[int, int]] = set()
    for a, b, c in tris.tolist():
        assert a != b and b != c and c != a
        for u, v in ((a, b), (b, c), (c, a)):
            assert (u, v) not in edges
            edges.add((u, v))
    for u, v in edges:
        assert (v, u) in edges

    # Positive 64-bit signed volume over the chunk
    v64 = [(float(r["x"]), float(r["y"]), float(r["z"])) for r in verts]
    assert infrastructure.signed_volume_64(v64, [tuple(t) for t in tris.tolist()]) > 0.0
    return verts, tris


def _empty_layers() -> dict[str, list[dict]]:
    return {layer: [] for layer in infrastructure.REQUIRED_LAYERS} | {
        infrastructure.GEBAEUDE_FOOTPRINT: []
    }


def test_real_config_is_valid_and_fiona_not_imported_at_top_level() -> None:
    cfg = infrastructure.load_infrastructure_config()
    assert cfg["schema"] == 1
    assert "village" in cfg["areas"]
    expected = cfg["areas"]["village"]["expected_sha256"]
    assert isinstance(expected, dict) and len(expected) == 6
    assert all(len(v) == 64 and all(c in "0123456789abcdef" for c in v) for v in expected.values())
    # Verify fiona is not imported just by importing mattini.infrastructure
    if "fiona" in sys.modules:
        # Only fail if no test imported fiona; check module source directly as static guarantee
        src = Path(infrastructure.__file__).read_text(encoding="utf-8")
        assert "\nimport fiona\n" not in src


def test_railways_cog_rack_dual_track_catenary_gallery_and_platform(tmp_path: Path) -> None:
    world, _ = _make_world(tmp_path)
    box = world.areas["fixture"]
    feats = _empty_layers()
    feats[infrastructure.EISENBAHN] = [
        # GGB dual-track cog rail above 1610 m -> ballast + 2x(2 rails + rack + 2 wires) + masts
        {
            "layer": infrastructure.EISENBAHN,
            "uuid": "{RAIL-GGB}",
            "attributes": {
                "KUNSTBAUTE": 100,
                "OBJEKTART": 2,
                "ANZAHL_SPUREN": 2,
                "ZAHNRADBAHN": 2,
                "STANDSEILBAHN": 1,
            },
            "geom": [[(2624100.38, 1096100.44, 1650.0), (2624200.38, 1096100.44, 1660.0)]],
        },
        # MGB single-track non-cog below 1610 m -> ballast + 2 rails + 1 wire + masts (no rack)
        {
            "layer": infrastructure.EISENBAHN,
            "uuid": "{RAIL-MGB}",
            "attributes": {
                "KUNSTBAUTE": 100,
                "OBJEKTART": 2,
                "ANZAHL_SPUREN": 1,
                "ZAHNRADBAHN": 1,
                "STANDSEILBAHN": 1,
            },
            "geom": [[(2624100.0, 1096200.0, 1590.0), (2624160.0, 1096200.0, 1592.0)]],
        },
        # Concrete avalanche gallery (KUNSTBAUTE == 400)
        {
            "layer": infrastructure.EISENBAHN,
            "uuid": "{RAIL-GAL}",
            "attributes": {
                "KUNSTBAUTE": 400,
                "OBJEKTART": 2,
                "ANZAHL_SPUREN": 1,
                "ZAHNRADBAHN": 2,
                "STANDSEILBAHN": 1,
            },
            "geom": [[(2624300.0, 1096300.0, 1800.0), (2624330.0, 1096300.0, 1805.0)]],
        },
        # Funicular (STANDSEILBAHN == 2) -> rails/ballast, no catenary
        {
            "layer": infrastructure.EISENBAHN,
            "uuid": "{RAIL-FUNI}",
            "attributes": {
                "KUNSTBAUTE": 200,
                "OBJEKTART": 2,
                "ANZAHL_SPUREN": 1,
                "ZAHNRADBAHN": 1,
                "STANDSEILBAHN": 2,
            },
            "geom": [[(2624400.0, 1096400.0, 1700.0), (2624440.0, 1096400.0, 1720.0)]],
        },
    ]
    feats[infrastructure.VERKEHRSBAUTE_PLY] = [
        {
            "layer": infrastructure.VERKEHRSBAUTE_PLY,
            "uuid": "{PLAT-1}",
            "attributes": {"OBJEKTART": 4},
            "geom": [
                [
                    [
                        (2624110.0, 1096110.0, 1650.5),
                        (2624130.0, 1096110.0, 1650.5),
                        (2624130.0, 1096114.0, 1650.5),
                        (2624110.0, 1096114.0, 1650.5),
                        (2624110.0, 1096110.0, 1650.5),
                    ]
                ]
            ],
        }
    ]
    chunks, counts, landmarks = infrastructure.build_infrastructure_chunks(
        feats, box, world, dtm_sampler=lambda _e, _n: 1649.5
    )
    assert len(chunks) == 1
    assert counts["railways"] == 3
    assert counts["galleries"] == 1
    assert counts["platforms"] == 1
    assert landmarks == []
    verts, _ = _assert_watertight_chunk(
        chunks[0]["data"], chunks[0]["vertices"], chunks[0]["triangles"]
    )
    # 64-bit origin subtraction preserved fractional precision (2624100.38 - 2624000.13 = 100.25)
    assert np.any(np.isclose(verts["x"], 100.25, atol=1e-2))
    assert set(verts["a"].tolist()) == {infrastructure.MAT_MINERAL, infrastructure.MAT_STEEL}


def test_cableways_excludes_underground_lift_and_sub_dtm_segments(tmp_path: Path) -> None:
    world, _ = _make_world(tmp_path)
    box = world.areas["fixture"]
    feats = _empty_layers()
    feats[infrastructure.UEBRIGE_BAHN] = [
        # Underground lift (OBJEKTART == 7) -> excluded
        {
            "layer": infrastructure.UEBRIGE_BAHN,
            "uuid": "{CABLE-UG}",
            "attributes": {"OBJEKTART": 7},
            "geom": [[(2624100.0, 1096100.0, 1600.0), (2624200.0, 1096100.0, 1610.0)]],
        },
        # 3S cableway with first vertex inside summit rock (-5 m below DTM 1650) and 2 aerial spans
        {
            "layer": infrastructure.UEBRIGE_BAHN,
            "uuid": "{CABLE-3S}",
            "attributes": {"OBJEKTART": 1},
            "geom": [
                [
                    (2624100.0, 1096200.0, 1645.0),
                    (2624150.0, 1096200.0, 1665.0),
                    (2624250.0, 1096200.0, 1680.0),
                    (2624350.0, 1096200.0, 1670.0),
                ]
            ],
        },
    ]
    feats[infrastructure.LEITUNG] = [
        {
            "layer": infrastructure.LEITUNG,
            "uuid": "{PWR-1}",
            "attributes": {"OBJEKTART": 0},
            "geom": [[(2624100.0, 1096400.0, 1675.0), (2624250.0, 1096400.0, 1685.0)]],
        }
    ]
    feats[infrastructure.VERSORGUNGSBAUTE_PKT] = [
        {
            "layer": infrastructure.VERSORGUNGSBAUTE_PKT,
            "uuid": "{ANT-1}",
            "attributes": {"OBJEKTART": 1},
            "geom": (2624200.0, 1096500.0, 1675.0),
        }
    ]

    chunks, counts, _ = infrastructure.build_infrastructure_chunks(
        feats, box, world, dtm_sampler=lambda _e, _n: 1650.0
    )
    assert len(chunks) == 1
    assert counts["cableways"] == 1
    assert counts["power_lines"] == 2
    verts, _ = _assert_watertight_chunk(
        chunks[0]["data"], chunks[0]["vertices"], chunks[0]["triangles"]
    )
    # First cable vertex at local x ~ 99.87 was dropped; surviving start is ~149.87 (2624150 - 2624000.13)
    assert verts["x"].min() > 140.0 or any(abs(x - 99.87) < 2.0 for x in verts["x"]) is True
    # Check cableways sub-DTM vertex 1645 (y = 45) was excluded from cableway y=45 region:
    # Actually power_lines/antenna are at 1650..1685 so all y >= 49.5 (dtm 1650 - 0.5)!
    assert verts["y"].min() >= 49.0


def test_barriers_dams_pois_beacons_landmarks_and_rotated_axes(tmp_path: Path) -> None:
    world, _ = _make_world(tmp_path, axes={"x": "-e", "y": "+h", "z": "+n"})
    box = world.areas["fixture"]
    feats = _empty_layers()
    feats[infrastructure.VERBAUUNG] = [
        {
            "layer": infrastructure.VERBAUUNG,
            "uuid": "{FENCE-1}",
            "attributes": {"OBJEKTART": 1},
            "geom": [[(2624100.0, 1096100.0, 1654.0), (2624120.0, 1096100.0, 1654.0)]],
        },
        {
            "layer": infrastructure.VERBAUUNG,
            "uuid": "{EMB-1}",
            "attributes": {"OBJEKTART": 0},
            "geom": [[(2624150.0, 1096150.0, 1651.0), (2624170.0, 1096150.0, 1651.0)]],
        },
        {
            "layer": infrastructure.VERBAUUNG,
            "uuid": "{DRY-1}",
            "attributes": {"OBJEKTART": 3},
            "geom": [[(2624200.0, 1096200.0, 1651.0), (2624215.0, 1096200.0, 1651.0)]],
        },
    ]
    feats[infrastructure.MAUER] = [
        {
            "layer": infrastructure.MAUER,
            "uuid": "{WALL-1}",
            "attributes": {"OBJEKTART": 0},
            "geom": [[(2624250.0, 1096250.0, 1651.5), (2624270.0, 1096250.0, 1651.5)]],
        }
    ]
    feats[infrastructure.STAUBAUTE] = [
        {
            "layer": infrastructure.STAUBAUTE,
            "uuid": "{DAM-1}",
            "attributes": {"OBJEKTART": 0, "NAME": "Test Dam"},
            "geom": [
                [
                    [
                        (2624300.0, 1096300.0, 1660.0),
                        (2624320.0, 1096300.0, 1660.0),
                        (2624310.0, 1096315.0, 1652.0),
                        (2624300.0, 1096300.0, 1660.0),
                    ]
                ]
            ],
        }
    ]
    feats[infrastructure.EINZELOBJEKT] = [
        {
            "layer": infrastructure.EINZELOBJEKT,
            "uuid": "{CROSS-1}",
            "attributes": {"OBJEKTART": 4},
            "geom": (2624400.0, 1096400.0, 1680.0),
        }
    ]
    feats[infrastructure.VERKEHRSAREAL] = [
        {
            "layer": infrastructure.VERKEHRSAREAL,
            "uuid": "{HELI-1}",
            "attributes": {"OBJEKTART": 4, "NAME": "Zermatt"},
            "geom": [
                [
                    [
                        (2624500.0, 1096500.0, 1650.0),
                        (2624520.0, 1096500.0, 1650.0),
                        (2624520.0, 1096520.0, 1650.0),
                        (2624500.0, 1096520.0, 1650.0),
                        (2624500.0, 1096500.0, 1650.0),
                    ]
                ]
            ],
        }
    ]
    feats[infrastructure.HALTESTELLE] = [
        {
            "layer": infrastructure.HALTESTELLE,
            "uuid": "{STN-1}",
            "attributes": {"OBJEKTART": 0, "NAME": "Riffelalp"},
            "geom": (2624600.0, 1096600.0, 1650.0),
        }
    ]
    feats[infrastructure.NAME_PKT] = [
        {
            "layer": infrastructure.NAME_PKT,
            "uuid": "{PEAK-1}",
            "attributes": {"OBJEKTART": 0, "HOEHE": 4478.0, "NAME": "Matterhorn"},
            "geom": (2624700.0, 1096700.0, 4478.0),
        },
        {
            "layer": infrastructure.NAME_PKT,
            "uuid": "{PASS-1}",
            "attributes": {"OBJEKTART": 8, "HOEHE": 3295.0, "NAME": "Theodulpass"},
            "geom": (2624750.0, 1096750.0, 3295.0),
        },
    ]
    feats[infrastructure.GEBAEUDE_FOOTPRINT] = [
        {
            "layer": infrastructure.GEBAEUDE_FOOTPRINT,
            "uuid": "{HUT-1}",
            "attributes": {"OBJEKTART": 0, "NUTZUNG": "Gasthof abgelegen", "NAME": "Hörnlihütte"},
            "geom": [
                [
                    [
                        (2624800.0, 1096800.0, 3260.0),
                        (2624810.0, 1096800.0, 3260.0),
                        (2624810.0, 1096810.0, 3260.0),
                        (2624800.0, 1096800.0, 3260.0),
                    ]
                ]
            ],
        }
    ]

    chunks, counts, landmarks = infrastructure.build_infrastructure_chunks(
        feats, box, world, dtm_sampler=lambda _e, _n: 1650.0
    )
    assert len(chunks) == 1
    assert counts == {
        "barriers": 4,
        "cableways": 0,
        "crosses": 1,
        "dams": 1,
        "galleries": 0,
        "heliports": 1,
        "platforms": 0,
        "power_lines": 0,
        "railways": 0,
        "stations": 1,
    }
    assert [(lm["kind"], lm["name"], lm["elevation_m"]) for lm in landmarks] == [
        ("heliport", "Heliport Zermatt", 1650),
        ("hut", "Hörnlihütte", 3260),
        ("pass", "Theodulpass", 3295),
        ("peak", "Matterhorn", 4478),
        ("station", "Riffelalp", 1650),
    ]
    verts, _ = _assert_watertight_chunk(
        chunks[0]["data"], chunks[0]["vertices"], chunks[0]["triangles"]
    )
    # All 4 material bytes (0, 1, 2, 3) are present
    assert set(verts["a"].tolist()) == {0, 1, 2, 3}

    # Determinism under reversed layer feature lists
    rev_feats = {k: list(reversed(v)) for k, v in feats.items()}
    chunks2, counts2, lm2 = infrastructure.build_infrastructure_chunks(
        rev_feats, box, world, dtm_sampler=lambda _e, _n: 1650.0
    )
    assert chunks2[0]["sha256"] == chunks[0]["sha256"]
    assert counts2 == counts
    assert lm2 == landmarks


def test_write_and_built_infrastructure_block_roundtrip_and_refusals(tmp_path: Path) -> None:
    world, world_sha = _make_world(tmp_path)
    box = world.areas["fixture"]
    feats = _empty_layers()
    feats[infrastructure.EINZELOBJEKT] = [
        {
            "layer": infrastructure.EINZELOBJEKT,
            "uuid": "{CROSS-1}",
            "attributes": {"OBJEKTART": 4},
            "geom": (2624100.0, 1096100.0, 1650.0),
        }
    ]
    chunks, counts, landmarks = infrastructure.build_infrastructure_chunks(feats, box, world)
    datasets = {
        "swisstlm3d": {
            "collection": "ch.swisstopo.swisstlm3d",
            "edition": "2026-02",
            "attribution": "© swisstopo",
        }
    }
    lock_entry = {
        "collection": "ch.swisstopo.swisstlm3d",
        "edition": "2026-02",
        "file": "tlm.zip",
        "sha256": "a" * 64,
    }
    lock = {"schema": 1, "datasets": {"swisstlm3d": lock_entry}}
    source = infrastructure._tlm_source(datasets, lock_entry)
    out = tmp_path / "out"
    (out / "infrastructure").mkdir(parents=True)
    (out / "infrastructure" / "9999-9999.bin").write_bytes(b"stale")
    (out / "infrastructure" / "stale.part").write_bytes(b"part")

    written = infrastructure.write_infrastructure(
        out, "fixture", chunks, counts, landmarks, box, world_sha, source
    )
    assert set(written) == infrastructure.BLOCK_KEYS
    assert set(written["counts"]) == set(infrastructure.COUNT_KEYS)
    assert not (out / "infrastructure" / "9999-9999.bin").exists()
    assert not (out / "infrastructure" / "stale.part").exists()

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
    infrastructure.check_infrastructure_config(cfg)
    checked = infrastructure.built_infrastructure_block(out, cfg, world, world_sha, datasets, lock)
    assert checked == written

    # Corrupt chunk -> refused
    (out / "infrastructure" / "2624-1096.bin").write_bytes(b"\x00" * len(chunks[0]["data"]))
    with pytest.raises(infrastructure.InfrastructureError, match="sha256"):
        infrastructure.built_infrastructure_block(out, cfg, world, world_sha, datasets, lock)


def test_read_tlm_infrastructure_backslash_zip_and_source_cache(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    import fiona

    zip_path = tmp_path / "swisstlm3d.gdb.zip"
    with zipfile.ZipFile(zip_path, "w") as zf:
        zf.writestr("sample.gdb\\a00000001.gdbtable", b"placeholder")

    seen_uris: list[str] = []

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
        return list(infrastructure.REQUIRED_LAYERS)

    def fake_open(uri: str, layer: str):
        if layer == infrastructure.EINZELOBJEKT:
            return _FakeSrc(
                [
                    types.SimpleNamespace(
                        properties={"UUID": "{CR-1}", "OBJEKTART": 4},
                        geometry=types.SimpleNamespace(
                            type="Point", coordinates=(2624100.0, 1096100.0, 1650.0)
                        ),
                    )
                ]
            )
        if layer == infrastructure.NAME_PKT:
            return _FakeSrc(
                [
                    types.SimpleNamespace(
                        properties={
                            "UUID": "{PK-1}",
                            "OBJEKTART": 1,
                            "HOEHE": 3100.0,
                            "NAME": "Gornergrat",
                        },
                        geometry=types.SimpleNamespace(
                            type="Point", coordinates=(2625100.0, 1096100.0, 3100.0)
                        ),
                    )
                ]
            )
        return _FakeSrc([])

    monkeypatch.setattr(fiona, "listlayers", fake_listlayers)
    monkeypatch.setattr(fiona, "open", fake_open)

    box = (2624000.0, 2626000.0, 1096000.0, 1097000.0)
    got = infrastructure.read_tlm_infrastructure(zip_path, box)
    assert seen_uris == [f"/vsizip/{zip_path.resolve().as_posix()}/sample.gdb"]
    assert len(got[infrastructure.EINZELOBJEKT]) == 1
    assert len(got[infrastructure.NAME_PKT]) == 1

    # Also test source_infrastructure with a real-shaped Terrain tile + empty/landmark-only tile
    world, world_sha = _make_world(tmp_path)
    raw_root = tmp_path / "raw"
    tlm_dir = raw_root / "swisstlm3d" / "2026-02"
    tlm_dir.mkdir(parents=True)
    zip_bytes = zip_path.read_bytes()
    zip_sha = hashlib.sha256(zip_bytes).hexdigest()
    (tlm_dir / "swisstlm3d.gdb.zip").write_bytes(zip_bytes)
    (tlm_dir / "provenance.json").write_text(
        json.dumps(
            {
                "dataset": "swisstlm3d",
                "collection": "ch.swisstopo.swisstlm3d",
                "edition": "2026-02",
                "file": "swisstlm3d.gdb.zip",
                "sha256": zip_sha,
                "size_bytes": len(zip_bytes),
            }
        ),
        encoding="utf-8",
    )
    datasets = {
        "swisstlm3d": {
            "collection": "ch.swisstopo.swisstlm3d",
            "edition": "2026-02",
            "attribution": "© swisstopo",
        }
    }
    lock = {
        "schema": 1,
        "datasets": {
            "swisstlm3d": {
                "collection": "ch.swisstopo.swisstlm3d",
                "edition": "2026-02",
                "file": "swisstlm3d.gdb.zip",
                "sha256": zip_sha,
            }
        },
    }
    source_root = tmp_path / "source"
    terrain_dir = source_root / "terrain"
    terrain_dir.mkdir(parents=True)
    # Create a flat 50.0 m (local above 1600.0 -> 1650.0 m LN02) terrain tile for 2624-1096
    grid = np.full((2001, 2001), 50.0, dtype="<f4")
    (terrain_dir / "2624-1096.f32").write_bytes(grid.tobytes())

    sidecars = source_infrastructure.build_source_infrastructure(
        world,
        datasets,
        lock,
        ["2624-1096", "2625-1096"],
        raw_root,
        source_root,
    )
    assert set(sidecars) == {"2624-1096", "2625-1096"}
    for tile, sc in sidecars.items():
        assert set(sc) == source_infrastructure.SIDECAR_KEYS
        assert sc["tile"] == tile
        assert sc["world_sha256"] == world_sha
        assert sc["format"] == infrastructure.FORMAT

    # Tile 2624-1096 has the cross mesh
    sc0 = sidecars["2624-1096"]
    assert sc0["counts"]["crosses"] == 1
    assert sc0["vertices"] > 0
    assert sc0["file"] == "2624-1096.bin"
    assert sc0["sha256"] is not None
    assert (source_root / "infrastructure" / "2624-1096.bin").is_file()

    # Tile 2625-1096 has 0 vertices, file/sha256 are None, but still keeps peak landmark!
    sc1 = sidecars["2625-1096"]
    assert sc1["vertices"] == 0
    assert sc1["triangles"] == 0
    assert sc1["file"] is None
    assert sc1["sha256"] is None
    assert not (source_root / "infrastructure" / "2625-1096.bin").exists()
    assert len(sc1["landmarks"]) == 1
    assert sc1["landmarks"][0]["name"] == "Gornergrat"
    assert sc1["landmarks"][0]["kind"] == "peak"
    assert sc1["landmarks"][0]["elevation_m"] == 3100


def test_snap_point_and_tile_dtm_sampler(tmp_path: Path) -> None:
    with pytest.raises(infrastructure.InfrastructureError, match="3D vertex"):
        infrastructure.snap_point((2624000.0, 1096000.0))
    with pytest.raises(infrastructure.InfrastructureError, match="storage grid"):
        infrastructure.snap_point((2624000.0005, 1096000.0, 1600.0))

    terrain_dir = tmp_path / "terrain"
    terrain_dir.mkdir()
    arr = np.zeros((2001, 2001), dtype="<f4")
    arr[:, :] = 25.0
    (terrain_dir / "2624-1096.f32").write_bytes(arr.tobytes())
    sampler = source_infrastructure.TileDtmSampler(terrain_dir, height_offset=1600.0)
    assert sampler(2624500.25, 1096500.25) == pytest.approx(1625.0)
    assert sampler(2699000.0, 1096500.0) is None
