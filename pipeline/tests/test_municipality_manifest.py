"""Unit tests for M5 municipality config, manifest assembly, CLI commands, and export.sh checks."""

from __future__ import annotations

import hashlib
import json
import platform
from pathlib import Path

import fake_tools
import pytest

import mattini.__main__ as cli
from mattini import download, sky
from mattini.lock import entries_sha256, entry_sha256, load_lock
from mattini.manifest import build_manifest, write_manifest
from mattini.municipality_manifest import (
    MUNICIPALITY_CONFIG_PATH,
    MUNICIPALITY_LOCK_PATH,
    MunicipalityManifestError,
)
from mattini.world import REPO, load_world

WORLD_PATH = REPO / "config" / "world.json"
DATASETS_PATH = REPO / "config" / "datasets.json"
SKY_PATH = REPO / "config" / "sky.json"


def _sha_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _write_json(path: Path, payload: dict) -> str:
    path.parent.mkdir(parents=True, exist_ok=True)
    raw = (json.dumps(payload, indent=2, sort_keys=True, ensure_ascii=False) + "\n").encode("utf-8")
    path.write_bytes(raw)
    return _sha_bytes(raw)


def _write_bin(path: Path, data: bytes) -> str:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)
    return _sha_bytes(data)


def test_committed_municipality_configs_are_consistent_and_under_size_limit():
    lock_bytes = MUNICIPALITY_LOCK_PATH.read_bytes()
    assert len(lock_bytes) < 10 * 1024 * 1024
    lock = load_lock(MUNICIPALITY_LOCK_PATH)
    cfg = json.loads(MUNICIPALITY_CONFIG_PATH.read_text(encoding="utf-8"))

    assert cfg["schema"] == 1
    assert cfg["area"] == "municipality"
    assert cfg["world_sha256"] == _sha_bytes(WORLD_PATH.read_bytes())
    assert cfg["lock_sha256"] == _sha_bytes(lock_bytes)
    assert cfg["inputs_sha256"] == entries_sha256(lock, sorted(lock["datasets"].keys()))
    assert cfg["tile_count"] == 466
    assert cfg["valley_tile_count"] == 25
    assert cfg["outer_tile_count"] == 441
    assert cfg["surroundings_box"] == {
        "e_min": 2595000.0,
        "e_max": 2655000.0,
        "n_min": 1070000.0,
        "n_max": 1120000.0,
    }
    assert set(cfg["subsystems"]) == {
        "bridges",
        "buildings",
        "infrastructure",
        "photo",
        "roofs",
        "shadows",
        "surfaces",
        "surroundings_colour",
        "surroundings_heights",
        "surroundings_shadows",
        "terrain",
    }


def _make_mini_municipality(tmp_path: Path):
    out_dir = tmp_path / "out"
    world_sha = _sha_bytes(WORLD_PATH.read_bytes())
    lock = load_lock(MUNICIPALITY_LOCK_PATH)
    inputs_sha = entries_sha256(lock, sorted(lock["datasets"].keys()))
    tile_box = {"e_min": 2623000.0, "e_max": 2625000.0, "n_min": 1096000.0, "n_max": 1097000.0}
    v_box = {"e_min": 2623000.0, "e_max": 2624000.0, "n_min": 1096000.0, "n_max": 1097000.0}
    o_box = {"e_min": 2624000.0, "e_max": 2625000.0, "n_min": 1096000.0, "n_max": 1097000.0}
    sur_box = {"e_min": 2622000.0, "e_max": 2626000.0, "n_min": 1095000.0, "n_max": 1098000.0}

    files = {}
    files["terrain/2623-1096.f32"] = _write_bin(out_dir / "terrain/2623-1096.f32", b"\x00" * 16)
    files["terrain/2624-1096.f32"] = _write_bin(out_dir / "terrain/2624-1096.f32", b"\x00" * 16)
    files["photo/2623-1096.jpg"] = _write_bin(out_dir / "photo/2623-1096.jpg", b"jpgv")
    files["photo/2624-1096.jpg"] = _write_bin(out_dir / "photo/2624-1096.jpg", b"jpgo")
    files["surfaces/2623-1096_classes.png"] = _write_bin(
        out_dir / "surfaces/2623-1096_classes.png", b"sv"
    )
    files["surfaces/2623-1096_flow.png"] = _write_bin(
        out_dir / "surfaces/2623-1096_flow.png", b"flv"
    )
    files["surfaces/2624-1096_classes.png"] = _write_bin(
        out_dir / "surfaces/2624-1096_classes.png", b"so"
    )
    files["surfaces/2624-1096_flow.png"] = _write_bin(
        out_dir / "surfaces/2624-1096_flow.png", b"flo"
    )
    files["shadows/2623-1096.png"] = _write_bin(out_dir / "shadows/2623-1096.png", b"shv")
    files["shadows/2624-1096.png"] = _write_bin(out_dir / "shadows/2624-1096.png", b"sho")
    files["buildings/2623-1096.bin"] = _write_bin(out_dir / "buildings/2623-1096.bin", b"\x00" * 48)
    files["bridges/2623-1096.bin"] = _write_bin(out_dir / "bridges/2623-1096.bin", b"\x00" * 48)
    sur_f32_sha = _write_bin(out_dir / "surroundings/municipality.f32", b"\x00" * 16)
    files["surroundings/municipality.f32"] = sur_f32_sha
    sur_col_sha = _write_bin(out_dir / "surroundings/municipality_colour.jpg", b"scol")
    files["surroundings/municipality_colour.jpg"] = sur_col_sha
    sur_shd_sha = _write_bin(out_dir / "surroundings/municipality_shadows.png", b"sshd")
    files["surroundings/municipality_shadows.png"] = sur_shd_sha

    b_src = {
        "attribution": "© swisstopo",
        "collection": "ch.swisstopo.swissbuildings3d_3_0",
        "dataset": "swissbuildings3d",
        "edition": "2020",
        "sheets": [],
    }
    sun = {"azimuth_grid_deg": 184.67, "elevation_deg": 50.1, "note": "test"}
    sub_shas = {}
    sub_shas["terrain"] = _write_json(
        out_dir / "terrain/municipality.json",
        {
            "area": "municipality",
            "format": "float32-le",
            "lv95_box": tile_box,
            "tiers": {
                "outer": {"spacing_m": 2.0, "tiles": ["2624-1096"]},
                "valley": {"spacing_m": 0.5, "tiles": ["2623-1096"]},
            },
            "tiles": [
                {
                    "columns": 2001,
                    "e_km": 2623,
                    "file": "terrain/2623-1096.f32",
                    "lv95_box": v_box,
                    "n_km": 1096,
                    "rows": 2001,
                    "sha256": files["terrain/2623-1096.f32"],
                    "spacing_m": 0.5,
                    "tier": "valley",
                    "tile": "2623-1096",
                },
                {
                    "columns": 501,
                    "e_km": 2624,
                    "file": "terrain/2624-1096.f32",
                    "lv95_box": o_box,
                    "n_km": 1096,
                    "rows": 501,
                    "sha256": files["terrain/2624-1096.f32"],
                    "spacing_m": 2.0,
                    "tier": "outer",
                    "tile": "2624-1096",
                },
            ],
            "world_sha256": world_sha,
        },
    )
    sub_shas["photo"] = _write_json(
        out_dir / "photo/municipality.json",
        {
            "area": "municipality",
            "format": "jpeg",
            "grid_index": {},
            "jpeg": {"quality": 92, "subsampling": "4:2:0"},
            "lv95_box": tile_box,
            "tiers": {},
            "tiles": [
                {
                    "cell_m": 0.2,
                    "columns": 5000,
                    "e_km": 2623,
                    "file": "photo/2623-1096.jpg",
                    "lv95_box": v_box,
                    "n_km": 1096,
                    "pixels_sha256": "a" * 64,
                    "rows": 5000,
                    "sha256": files["photo/2623-1096.jpg"],
                    "source": "swissimage",
                    "tier": "valley",
                    "tile": "2623-1096",
                },
                {
                    "cell_m": 1.0,
                    "columns": 1000,
                    "e_km": 2624,
                    "file": "photo/2624-1096.jpg",
                    "lv95_box": o_box,
                    "n_km": 1096,
                    "pixels_sha256": "b" * 64,
                    "rows": 1000,
                    "sha256": files["photo/2624-1096.jpg"],
                    "source": "sentinel2_l2a",
                    "tier": "outer",
                    "tile": "2624-1096",
                },
            ],
            "world_sha256": world_sha,
        },
    )
    sub_shas["surfaces"] = _write_json(
        out_dir / "surfaces/municipality.json",
        {
            "area": "municipality",
            "classes": {"0": "none", "1": "rock", "2": "water", "3": "path", "4": "road"},
            "flow_cell_m": 2.0,
            "flow_encoding": "downstream-bearing-1.5deg",
            "format": "png-l8",
            "lv95_box": tile_box,
            "source": {
                "attribution": "© swisstopo",
                "collection": "ch.swisstopo.swisstlm3d",
                "dataset": "swisstlm3d",
                "edition": "2026-02",
                "file": "swisstlm3d.zip",
                "sha256": "c" * 64,
            },
            "tiles": [
                {
                    "cell_m": 0.2,
                    "classes_file": "surfaces/2623-1096_classes.png",
                    "classes_pixels_sha256": "1" * 64,
                    "classes_sha256": files["surfaces/2623-1096_classes.png"],
                    "columns": 5000,
                    "e_km": 2623,
                    "flow_cell_m": 2.0,
                    "flow_columns": 500,
                    "flow_file": "surfaces/2623-1096_flow.png",
                    "flow_pixels_sha256": "2" * 64,
                    "flow_rows": 500,
                    "flow_sha256": files["surfaces/2623-1096_flow.png"],
                    "lv95_box": v_box,
                    "n_km": 1096,
                    "rows": 5000,
                    "tile": "2623-1096",
                },
                {
                    "cell_m": 1.0,
                    "classes_file": "surfaces/2624-1096_classes.png",
                    "classes_pixels_sha256": "3" * 64,
                    "classes_sha256": files["surfaces/2624-1096_classes.png"],
                    "columns": 1000,
                    "e_km": 2624,
                    "flow_cell_m": 2.0,
                    "flow_columns": 500,
                    "flow_file": "surfaces/2624-1096_flow.png",
                    "flow_pixels_sha256": "4" * 64,
                    "flow_rows": 500,
                    "flow_sha256": files["surfaces/2624-1096_flow.png"],
                    "lv95_box": o_box,
                    "n_km": 1096,
                    "rows": 1000,
                    "tile": "2624-1096",
                },
            ],
            "world_sha256": world_sha,
        },
    )
    sub_shas["shadows"] = _write_json(
        out_dir / "shadows/municipality.json",
        {
            "area": "municipality",
            "format": "png-l8",
            "grid_index": {},
            "lv95_box": tile_box,
            "sun": sun,
            "tiers": {},
            "tiles": [
                {
                    "cell_m": 0.5,
                    "columns": 2000,
                    "e_km": 2623,
                    "file": "shadows/2623-1096.png",
                    "lv95_box": v_box,
                    "n_km": 1096,
                    "pixels_sha256": "5" * 64,
                    "rows": 2000,
                    "sha256": files["shadows/2623-1096.png"],
                    "source": "swisssurface3d",
                    "tier": "valley",
                    "tile": "2623-1096",
                },
                {
                    "cell_m": 2.0,
                    "columns": 500,
                    "e_km": 2624,
                    "file": "shadows/2624-1096.png",
                    "lv95_box": o_box,
                    "n_km": 1096,
                    "pixels_sha256": "6" * 64,
                    "rows": 500,
                    "sha256": files["shadows/2624-1096.png"],
                    "source": "swisssurface3d",
                    "tier": "outer",
                    "tile": "2624-1096",
                },
            ],
            "world_sha256": world_sha,
        },
    )
    sub_shas["buildings"] = _write_json(
        out_dir / "buildings/municipality.json",
        {
            "area": "municipality",
            "chunks": [
                {
                    "buildings": 2,
                    "file": "buildings/2623-1096.bin",
                    "sha256": files["buildings/2623-1096.bin"],
                    "tile": "2623-1096",
                    "triangles": 8,
                    "vertices": 8,
                }
            ],
            "format": "mesh-f32-u32-le",
            "lv95_box": tile_box,
            "source": b_src,
            "world_sha256": world_sha,
        },
    )
    sub_shas["roofs"] = _write_json(
        out_dir / "roofs/municipality.json",
        {
            "area": "municipality",
            "chunks": [
                {
                    "buildings": [
                        {
                            "roof": "aabbcc",
                            "roof_pixels": 5,
                            "triangles": 4,
                            "uuid": "{1}",
                            "vertices": 4,
                        },
                        {
                            "roof": None,
                            "roof_pixels": 0,
                            "triangles": 4,
                            "uuid": "{2}",
                            "vertices": 4,
                        },
                    ],
                    "tile": "2623-1096",
                }
            ],
            "format": "roofs-v1",
            "lv95_box": tile_box,
            "source": {
                "buildings": b_src,
                "photo": {"attribution": "© swisstopo", "dataset": "swissimage", "edition": "2023"},
            },
            "world_sha256": world_sha,
        },
    )
    sub_shas["bridges"] = _write_json(
        out_dir / "bridges/municipality.json",
        {
            "area": "municipality",
            "chunks": [
                {
                    "bridges": 1,
                    "file": "bridges/2623-1096.bin",
                    "sha256": files["bridges/2623-1096.bin"],
                    "tile": "2623-1096",
                    "triangles": 12,
                    "vertices": 8,
                }
            ],
            "format": "mesh-f32-u32-le",
            "lv95_box": tile_box,
            "source": {
                "attribution": "© swisstopo",
                "collection": "ch.swisstopo.swisstlm3d",
                "dataset": "swisstlm3d",
                "edition": "2026-02",
                "file": "swisstlm3d.zip",
                "sha256": "c" * 64,
            },
            "world_sha256": world_sha,
        },
    )
    sub_shas["surroundings_heights"] = _write_json(
        out_dir / "surroundings/municipality.json",
        {
            "area": "municipality",
            "columns": 81,
            "cut_box": tile_box,
            "cut_tiles": ["2623-1096", "2624-1096"],
            "file": "surroundings/municipality.f32",
            "format": "f32-le",
            "lv95_box": sur_box,
            "rows": 61,
            "sha256": sur_f32_sha,
            "source": {
                "attribution": "© swisstopo",
                "collection": "ch.swisstopo.swissaltiregio",
                "dataset": "swissaltiregio",
                "edition": "2026-06",
                "entry_sha256": entry_sha256(lock["datasets"][download.REGIO]),
            },
            "spacing_m": 50.0,
            "world_sha256": world_sha,
        },
    )
    sub_shas["surroundings_colour"] = _write_json(
        out_dir / "surroundings/municipality_colour.json",
        {
            "colour_cell_m": 10.0,
            "colour_columns": 400,
            "colour_file": "surroundings/municipality_colour.jpg",
            "colour_format": "jpeg",
            "colour_pixels_sha256": "7" * 64,
            "colour_rows": 300,
            "colour_sha256": sur_col_sha,
            "colour_source": {
                "attribution": "© swisstopo; Contains modified Copernicus Sentinel data [2023]",
                "collection": "ch.swisstopo.swissimage-dop10",
                "dataset": "swissimage_far",
                "edition": "2023",
            },
            "filled_fraction": 0.0,
            "sentinel_filled_fraction": 0.42,
        },
    )
    sub_shas["surroundings_shadows"] = _write_json(
        out_dir / "surroundings/municipality_shadows.json",
        {
            "area": "municipality",
            "cell_m": 10.0,
            "columns": 400,
            "file": "surroundings/municipality_shadows.png",
            "format": "png-l8",
            "lv95_box": sur_box,
            "pixels_sha256": "8" * 64,
            "rows": 300,
            "sha256": sur_shd_sha,
            "source": {"note": "stripped"},
            "sun": sun,
            "threshold_m": 0.05,
            "world_sha256": world_sha,
        },
    )
    derived_sha = _write_json(
        out_dir / "municipality_derived.json",
        {
            "area": "municipality",
            "files": files,
            "schema": 1,
            "subsystems": {
                "bridges": "bridges/municipality.json",
                "buildings": "buildings/municipality.json",
                "photo": "photo/municipality.json",
                "roofs": "roofs/municipality.json",
                "shadows": "shadows/municipality.json",
                "surfaces": "surfaces/municipality.json",
                "surroundings_colour": "surroundings/municipality_colour.json",
                "surroundings_heights": "surroundings/municipality.json",
                "surroundings_shadows": "surroundings/municipality_shadows.json",
                "terrain": "terrain/municipality.json",
            },
            "target": "municipality",
            "tiers": {"2623-1096": "valley", "2624-1096": "outer"},
            "tiles": ["2623-1096", "2624-1096"],
            "valley_tiles": ["2623-1096"],
            "outer_tiles": ["2624-1096"],
            "world_sha256": world_sha,
        },
    )
    cfg_path = tmp_path / "municipality.json"
    _write_json(
        cfg_path,
        {
            "area": "municipality",
            "inputs_sha256": inputs_sha,
            "lv95_box": tile_box,
            "municipality_derived_sha256": derived_sha,
            "outer_tile_count": 1,
            "schema": 1,
            "subsystems": {
                "buildings": {
                    "buildings": 2,
                    "chunks": 1,
                    "file": "buildings/municipality.json",
                    "sha256": sub_shas["buildings"],
                    "triangles": 8,
                    "vertices": 8,
                },
                "photo": {
                    "file": "photo/municipality.json",
                    "sha256": sub_shas["photo"],
                    "tiles": 2,
                },
                "roofs": {
                    "buildings": 2,
                    "chunks": 1,
                    "file": "roofs/municipality.json",
                    "sha256": sub_shas["roofs"],
                    "triangles": 8,
                    "vertices": 8,
                },
                "shadows": {
                    "file": "shadows/municipality.json",
                    "sha256": sub_shas["shadows"],
                    "tiles": 2,
                },
                "surfaces": {
                    "file": "surfaces/municipality.json",
                    "sha256": sub_shas["surfaces"],
                    "tiles": 2,
                },
                "surroundings_colour": {
                    "columns": 400,
                    "data_sha256": sur_col_sha,
                    "file": "surroundings/municipality_colour.json",
                    "pixels_sha256": "7" * 64,
                    "rows": 300,
                    "sha256": sub_shas["surroundings_colour"],
                },
                "surroundings_heights": {
                    "columns": 81,
                    "cut_tiles": 2,
                    "data_sha256": sur_f32_sha,
                    "file": "surroundings/municipality.json",
                    "rows": 61,
                    "sha256": sub_shas["surroundings_heights"],
                },
                "surroundings_shadows": {
                    "columns": 400,
                    "data_sha256": sur_shd_sha,
                    "file": "surroundings/municipality_shadows.json",
                    "pixels_sha256": "8" * 64,
                    "rows": 300,
                    "sha256": sub_shas["surroundings_shadows"],
                },
                "terrain": {
                    "file": "terrain/municipality.json",
                    "outer_tiles": 1,
                    "sha256": sub_shas["terrain"],
                    "tiles": 2,
                    "valley_tiles": 1,
                },
                "bridges": {
                    "bridges": 1,
                    "chunks": 1,
                    "file": "bridges/municipality.json",
                    "sha256": sub_shas["bridges"],
                    "triangles": 12,
                },
            },
            "surroundings_box": sur_box,
            "tile_count": 2,
            "valley_tile_count": 1,
            "world_sha256": world_sha,
        },
    )
    return out_dir, cfg_path


def test_municipality_manifest_emits_null_sky_when_unbuilt(tmp_path):
    out_dir, cfg_path = _make_mini_municipality(tmp_path)
    written = write_manifest(
        out_dir,
        municipality_config_path=cfg_path,
        municipality_lock_path=MUNICIPALITY_LOCK_PATH,
    )
    m = json.loads(written.read_text(encoding="utf-8"))
    assert m["sky"] is None


def test_municipality_manifest_transforms_all_blocks_for_gdscript(tmp_path):
    out_dir, cfg_path = _make_mini_municipality(tmp_path)
    sky.build_sky(load_world(WORLD_PATH), sky.load_sky_config(SKY_PATH), out_dir)
    written = write_manifest(
        out_dir,
        municipality_config_path=cfg_path,
        municipality_lock_path=MUNICIPALITY_LOCK_PATH,
    )
    m = json.loads(written.read_text(encoding="utf-8"))

    assert m["alpine"] is None
    assert m["photo"]["format"] == "tiled-jpeg"
    assert m["photo"]["tile_m"] == 1000.0
    assert "e_km" not in m["photo"]["tiles"][0]
    assert m["surfaces"]["format"] == "tiled-png-l8"
    assert set(m["surfaces"]["tiles"][0]["flow"]) == {
        "cell_m",
        "columns",
        "encoding",
        "file",
        "pixels_sha256",
        "rows",
        "sha256",
    }
    assert m["shadows"]["format"] == "tiled-png-l8"
    assert set(m["shadows"]["source"]) == {
        "attribution",
        "collection",
        "dataset",
        "editions",
        "entry_sha256",
    }
    assert set(m["terrain"]["tiers"]) == {"outer", "valley"}
    assert isinstance(m["terrain"]["tiers"]["outer"]["tiles"][0], dict)
    assert "sentinel_attribution" in m["surroundings"]
    assert "sentinel_filled_fraction" not in m["surroundings"]
    assert "threshold_m" not in m["surroundings"]
    assert set(m["bridges"]["chunks"][0]) == {
        "bridges",
        "file",
        "sha256",
        "tile",
        "triangles",
        "vertices",
    }
    assert m["sky"]["area"] == "village"


def test_municipality_manifest_refuses_tampered_derived_summary(tmp_path):
    out_dir, cfg_path = _make_mini_municipality(tmp_path)
    summary = out_dir / "municipality_derived.json"
    summary.write_text(summary.read_text(encoding="utf-8") + " ", encoding="utf-8")
    with pytest.raises(MunicipalityManifestError, match="sha256"):
        build_manifest(
            out_dir=out_dir,
            municipality_config_path=cfg_path,
            municipality_lock_path=MUNICIPALITY_LOCK_PATH,
        )


def test_cli_exposes_source_and_derive_subcommands(capsys):
    for sub in ("source", "derive"):
        with pytest.raises(SystemExit) as exc:
            cli.main([sub, "--help"])
        assert exc.value.code == 0
        out = capsys.readouterr().out
        assert sub in out


@pytest.mark.skipif(
    fake_tools.BASH is None or platform.system() != "Linux",
    reason="tools/export.sh runs on Linux with bash",
)
def test_export_sh_supports_municipality_startup_lines_and_32_mib_unpacked(tmp_path):
    templates = tmp_path / "xdg" / "godot" / "export_templates" / "4.6.3.stable"
    root = fake_tools.export_tree(tmp_path, templates)
    gen = root / "game" / "assets" / "generated"
    m = json.loads((gen / "manifest.json").read_text(encoding="utf-8"))
    m["alpine"] = None
    m["terrain"] = {
        "area": "municipality",
        "tiers": {
            "valley": {"spacing_m": 0.5, "tiles": [{}]},
            "outer": {"spacing_m": 2.0, "tiles": [{}, {}]},
        },
    }
    m["photo"] = {
        "area": "municipality",
        "format": "tiled-jpeg",
        "tiles": [{"tier": "valley", "cell_m": 0.2}, {"tier": "outer", "cell_m": 1.0}],
    }
    m["surfaces"] = {
        "area": "municipality",
        "format": "tiled-png-l8",
        "tiles": [{"tier": "valley", "cell_m": 0.2}, {"tier": "outer", "cell_m": 1.0}],
    }
    m["shadows"] = {
        "area": "municipality",
        "format": "tiled-png-l8",
        "tiles": [{"tier": "valley", "cell_m": 0.5}, {"tier": "outer", "cell_m": 2.0}],
    }
    m["surroundings"]["cut_tiles"] = ["2623-1096"]
    m["infrastructure"] = {
        "area": "municipality",
        "chunks": [{"triangles": 12}],
        "counts": {"barriers": 1, "cableways": 2, "railways": 3},
    }
    (gen / "manifest.json").write_text(json.dumps(m) + "\n", encoding="utf-8")
    # Write a 12 MiB unpacked surroundings colour file (must pass 32 MiB limit)
    (gen / "surroundings").mkdir(parents=True, exist_ok=True)
    with open(gen / "surroundings" / "municipality_colour.jpg", "wb") as f:
        f.truncate(12 * 1024 * 1024)

    v = fake_tools.VERSION
    muni_lines = [
        f"mattini {v}: data pack mattini-photo.pck loaded",
        f"mattini {v}: data pack mattini-terrain.pck loaded",
        f"mattini {v}: terrain municipality loaded, 3 tiles (1 valley at 0.5 m, 2 outer at 2 m)",
        f"mattini {v}: buildings village loaded, 1486 buildings in 2 chunks, 178910 triangles",
        f"mattini {v}: bridges village loaded, 7 bridges in 2 chunks, 280 triangles",
        f"mattini {v}: infrastructure municipality loaded, 3 rail segments, 2 cableways, 1 barriers in 1 chunks, 12 triangles",
        f"mattini {v}: photo municipality loaded, 2 tiles (1 valley at 0.2 m, 1 outer at 1 m)",
        f"mattini {v}: surfaces municipality loaded, 2 tiles (1 valley at 0.2 m, 1 outer at 1 m)",
        f"mattini {v}: roofs village loaded, 1485 of 1486 buildings coloured",
        f"mattini {v}: shadows municipality loaded, 2 tiles (1 valley at 0.5 m, 1 outer at 2 m)",
        f"mattini {v}: surroundings village loaded, 841 x 861 vertices at 50 m, colour 4200 x 4300 at 10 m",
    ]
    done = fake_tools.run_export(tmp_path, root, fake_tools.start_output(muni_lines))
    assert done.returncode == 0, done.stdout[-3000:]
    assert "all required blocks are there" in done.stdout
    assert "all eleven blocks are there:" not in done.stdout
    assert "== export: done in" in done.stdout


def test_export_sh_check_packs_follows_symlinks():
    export_sh = (REPO / "tools" / "export.sh").read_text(encoding="utf-8")
    assert "os.walk(generated, followlinks=True)" in export_sh
