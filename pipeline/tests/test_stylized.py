"""Tests for `mattini.stylized`: deterministic stylized low-poly map emitter."""

from __future__ import annotations

import hashlib
import json
from pathlib import Path

import numpy as np
import pytest
from PIL import Image

from mattini import __main__ as cli
from mattini import boundaries, stylized
from mattini.world import World, parse_world

_TEST_WORLD_JSON = {
    "schema": 1,
    "crs": {"horizontal": "EPSG:2056", "vertical": "EPSG:5728"},
    "origin_lv95": {"e": 2623000.0, "n": 1096000.0},
    "height_offset_m": 100.0,
    "axes": {"x": "+e", "y": "+h", "z": "-n"},
    "areas": {
        "village": {
            "e_min": 2623000.0,
            "e_max": 2625000.0,
            "n_min": 1095000.0,
            "n_max": 1098000.0,
        }
    },
}


def _sha(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _write_world(path: Path, payload: dict) -> tuple[Path, World, str]:
    raw = (json.dumps(payload, indent=2) + "\n").encode("utf-8")
    path.write_bytes(raw)
    return path, parse_world(raw, path), _sha(raw)


def _make_synthetic_source(
    tmp_path: Path,
    world_payload: dict | None = None,
) -> tuple[Path, Path, Path, World, str]:
    """Create a 2-tile fixture: 1 valley tile (2621-1095) + 1 outer tile (2620-1095)."""
    w_path, world, w_sha = _write_world(
        tmp_path / "world.json", world_payload or _TEST_WORLD_JSON
    )
    src = tmp_path / "source"
    valley_tile = "2621-1095"  # in VALLEY_FLOOR_TILES
    outer_tile = "2620-1095"  # outer alpine tile sharing west boundary e=2621000
    assert valley_tile in boundaries.VALLEY_FLOOR_TILES
    assert outer_tile not in boundaries.VALLEY_FLOOR_TILES

    for sub in ("terrain", "surfaces", "buildings", "bridges", "infrastructure", "trees"):
        (src / sub).mkdir(parents=True, exist_ok=True)

    # 1. Terrain: 2621-1095 at 0.5 m (2001x2001) and 2620-1095 at 2.0 m (501x501)
    # Shared edge at e = 2621000 has smooth curved height h(n) so 10 m midpoints differ from chord
    e_val = 2621000.0 + np.arange(2001, dtype=np.float64) * 0.5
    n_val = 1096000.0 - np.arange(2001, dtype=np.float64) * 0.5
    ev, nv = np.meshgrid(e_val, n_val)
    h_val = (
        1700.0 + 0.08 * (ev - 2621000.0) + 15.0 * np.sin((nv - 1095000.0) * 0.015)
    ).astype(np.float32)

    e_out = 2620000.0 + np.arange(501, dtype=np.float64) * 2.0
    n_out = 1096000.0 - np.arange(501, dtype=np.float64) * 2.0
    eo, no = np.meshgrid(e_out, n_out)
    h_out = (
        1700.0
        + 0.08 * (eo - 2621000.0)
        + 15.0 * np.sin((no - 1095000.0) * 0.015)
        + 1400.0 * np.maximum(0.0, (2620500.0 - eo) / 500.0)  # rises > 3000 m to the west
    ).astype(np.float32)

    for tile, arr, spacing in (
        (valley_tile, h_val, 0.5),
        (outer_tile, h_out, 2.0),
    ):
        raw_f32 = arr.astype("<f4").tobytes()
        (src / "terrain" / f"{tile}.f32").write_bytes(raw_f32)
        e_km, n_km = (int(p) for p in tile.split("-"))
        side = arr.shape[0]
        meta = {
            "columns": side,
            "entry_sha256": "0" * 64,
            "lv95_box": {
                "e_max": float((e_km + 1) * 1000),
                "e_min": float(e_km * 1000),
                "n_max": float((n_km + 1) * 1000),
                "n_min": float(n_km * 1000),
            },
            "rows": side,
            "sha256": _sha(raw_f32),
            "source": "swissalti3d",
            "spacing_m": spacing,
            "tile": tile,
            "world_sha256": w_sha,
        }
        (src / "terrain" / f"{tile}.json").write_text(json.dumps(meta), encoding="utf-8")

    # 2. Surfaces: 500x500 at 2.0 m cell_m for compact fast test (still exact 1000 m coverage)
    for tile in (valley_tile, outer_tile):
        grid = np.zeros((500, 500), dtype=np.uint8)
        grid[10:20, :] = 4  # road
        grid[50:60, :] = 2  # water
        grid[100:150, 100:150] = 5  # glacier
        grid[200:250, 200:250] = 1  # rock
        png_path = src / "surfaces" / f"{tile}_classes.png"
        Image.fromarray(grid, mode="L").save(png_path)
        c_sha = _sha(png_path.read_bytes())
        s_meta = {
            "cell_m": 2.0,
            "classes_file": f"{tile}_classes.png",
            "classes_sha256": c_sha,
            "columns": 500,
            "rows": 500,
            "tile": tile,
            "world_sha256": w_sha,
        }
        (src / "surfaces" / f"{tile}.json").write_text(json.dumps(s_meta), encoding="utf-8")

    # 3. Buildings on valley_tile: 1 unit cube (8 verts, 12 outward CCW tris)
    p0 = world.to_local(2621500.25, 1095500.25, 1700.0)
    dx, dy, dz = 10.0, 8.0, 10.0
    cube_v = np.asarray(
        [
            [p0[0], p0[1], p0[2]],
            [p0[0] + dx, p0[1], p0[2]],
            [p0[0] + dx, p0[1], p0[2] - dz],
            [p0[0], p0[1], p0[2] - dz],
            [p0[0], p0[1] + dy, p0[2]],
            [p0[0] + dx, p0[1] + dy, p0[2]],
            [p0[0] + dx, p0[1] + dy, p0[2] - dz],
            [p0[0], p0[1] + dy, p0[2] - dz],
        ],
        dtype="<f4",
    )
    # Outward CCW triangles (right-handed +Y up, -Z north, +X east)
    cube_t = np.asarray(
        [
            [4, 5, 6],
            [4, 6, 7],  # top (+Y roof)
            [0, 2, 1],
            [0, 3, 2],  # bottom (-Y)
            [0, 1, 5],
            [0, 5, 4],  # south (+Z)
            [1, 2, 6],
            [1, 6, 5],  # east (+X)
            [2, 3, 7],
            [2, 7, 6],  # north (-Z)
            [3, 0, 4],
            [3, 4, 7],  # west (-X)
        ],
        dtype="<u4",
    )
    b_bin = cube_v.tobytes() + cube_t.tobytes()
    (src / "buildings" / f"{valley_tile}.bin").write_bytes(b_bin)
    (src / "buildings" / f"{valley_tile}.json").write_text(
        json.dumps(
            {
                "building_count": 1,
                "sha256": _sha(b_bin),
                "tile": valley_tile,
                "triangle_count": len(cube_t),
                "vertex_count": len(cube_v),
                "world_sha256": w_sha,
            }
        ),
        encoding="utf-8",
    )

    # 4. Bridges on valley_tile: reuse same closed box shifted +20 m in x
    br_v = cube_v.copy()
    br_v[:, 0] += 20.0
    br_bin = br_v.tobytes() + cube_t.tobytes()
    (src / "bridges" / f"{valley_tile}.bin").write_bytes(br_bin)
    (src / "bridges" / f"{valley_tile}.json").write_text(
        json.dumps(
            {
                "bridges": 1,
                "sha256": _sha(br_bin),
                "tile": valley_tile,
                "triangles": len(cube_t),
                "vertices": len(br_v),
                "world_sha256": w_sha,
            }
        ),
        encoding="utf-8",
    )

    # 5. Infrastructure on valley_tile:
    # - 2 parallel high-AGL cable runs (187 m span >= 140 m, ~170 m AGL >= 35 m, 2.5 m apart -> dedup)
    # - 1 low-AGL cable run (200 m span, < 35 m AGL -> filtered out)
    # plus 2 landmarks (heliport + hut)
    inf_dtype = stylized.VERTEX_DTYPE
    inf_verts = np.zeros(18, dtype=inf_dtype)
    for ring_idx, (rx, ry, rz) in enumerate(
        [
            (-1500.0, 1800.0, 500.0),
            (-1320.0, 1850.0, 500.0),  # ~187 m span (run 1, high AGL)
            (-1500.0, 1800.0, 502.5),
            (-1320.0, 1850.0, 502.5),  # parallel cable 2.5 m away (<= 24 m dedup)
            (-1500.0, 1620.0, 520.0),
            (-1300.0, 1620.0, 520.0),  # 200 m span at ~10 m AGL (< 35 m -> excluded)
        ]
    ):
        base = ring_idx * 3
        for k, (ox, oy) in enumerate(((-0.05, -0.05), (0.05, -0.05), (0.0, 0.05))):
            inf_verts[base + k] = (rx + ox, ry + oy, rz, 88, 94, 100, 1)
    inf_tris = np.asarray(
        [[0, 1, 4], [0, 4, 3], [6, 7, 10], [6, 10, 9], [12, 13, 16], [12, 16, 15]],
        dtype="<u4",
    )
    inf_bin = inf_verts.tobytes() + inf_tris.tobytes()
    (src / "infrastructure" / f"{valley_tile}.bin").write_bytes(inf_bin)
    (src / "infrastructure" / f"{valley_tile}.json").write_text(
        json.dumps(
            {
                "landmarks": [
                    {
                        "elevation_m": 1620,
                        "kind": "heliport",
                        "local": [1371.77, 1620.55, -1574.69],
                        "name": "Heliport Zermatt",
                    },
                    {
                        "elevation_m": 2800,
                        "kind": "hut",
                        "local": [-1500.0, 2800.0, 500.0],
                        "name": "Test Alpine Hut",
                    },
                ],
                "sha256": _sha(inf_bin),
                "tile": valley_tile,
                "triangles": len(inf_tris),
                "vertices": len(inf_verts),
                "world_sha256": w_sha,
            }
        ),
        encoding="utf-8",
    )

    # 6. Trees on valley_tile: 3 valid trees (2 inside same 24 m cell -> thinned to tallest)
    # plus rejected trees on glacier, 3x3 water neighbor, rock, road, and < 38 m from hut
    t_loc1 = world.to_local(2621210.0, 1095510.0, 1750.0)
    t_loc2 = world.to_local(2621215.0, 1095515.0, 1750.0)  # same 24 m cell
    t_loc3 = world.to_local(2621350.0, 1095510.0, 1750.0)  # clean meadow (outside rock)
    t_glacier = world.to_local(2621250.0, 1095750.0, 1750.0)  # inside grid[100:150, 100:150] = 5
    t_water_adj = world.to_local(2621350.0, 1095877.0, 1750.0)  # within 3x3 (5 m) of water grid[50:60]
    t_rock = world.to_local(2621450.0, 1095550.0, 1750.0)  # inside grid[200:250, 200:250] = 1
    t_road = world.to_local(2621350.0, 1095970.0, 1750.0)  # inside grid[10:20] = 4
    trees_arr = np.asarray(
        [
            [t_loc1[0], t_loc1[1], t_loc1[2], 12.0, 2.5],
            [t_loc2[0], t_loc2[1], t_loc2[2], 24.0, 3.0],
            [t_loc3[0], t_loc3[1], t_loc3[2], 16.0, 2.0],
            [t_glacier[0], t_glacier[1], t_glacier[2], 20.0, 2.0],
            [t_water_adj[0], t_water_adj[1], t_water_adj[2], 18.0, 2.0],
            [t_rock[0], t_rock[1], t_rock[2], 19.0, 2.0],
            [t_road[0], t_road[1], t_road[2], 15.0, 2.0],
            [-1485.0, 1700.0, 505.0, 22.0, 2.0],  # < 38 m from Test Alpine Hut (-1500, 500)
        ],
        dtype="<f4",
    )
    t_bin = trees_arr.tobytes()
    (src / "trees" / f"{valley_tile}.bin").write_bytes(t_bin)
    (src / "trees" / f"{valley_tile}.json").write_text(
        json.dumps(
            {
                "sha256": _sha(t_bin),
                "tile": valley_tile,
                "tree_count": len(trees_arr),
                "world_sha256": w_sha,
            }
        ),
        encoding="utf-8",
    )

    # 7. Surroundings: 21x21 @ 50 m (5x5 after stride 4 = 200 m) with central NaN cutout
    sur_dir = tmp_path / "surroundings"
    sur_dir.mkdir()
    sur_arr = np.full((21, 21), 2400.0, dtype=np.float32)
    sur_arr[8:13, 8:13] = np.nan
    sur_bytes = sur_arr.astype("<f4").tobytes()
    (sur_dir / "municipality.f32").write_bytes(sur_bytes)
    (sur_dir / "municipality.json").write_text(
        json.dumps(
            {
                "columns": 21,
                "file": "surroundings/municipality.f32",
                "lv95_box": {
                    "e_max": 2623000.0,
                    "e_min": 2622000.0,
                    "n_max": 1097000.0,
                    "n_min": 1096000.0,
                },
                "rows": 21,
                "sha256": _sha(sur_bytes),
                "spacing_m": 50.0,
                "world_sha256": w_sha,
            }
        ),
        encoding="utf-8",
    )

    return w_path, src, sur_dir, world, w_sha


def test_stylized_deterministic_and_cli(tmp_path: Path):
    """Re-running `stylized` produces byte-identical binaries and manifest.json."""
    w_path, src, sur_dir, _, w_sha = _make_synthetic_source(tmp_path)
    out_a = tmp_path / "out_a"
    out_b = tmp_path / "out_b"

    # Seed stale files to verify pruning
    (out_a / "terrain").mkdir(parents=True)
    (out_a / "terrain" / "stale.bin").write_bytes(b"stale")
    (out_a / "terrain" / "stale.bin.123.part").write_bytes(b"part")
    (out_a / "terrain" / "stale_albedo.png").write_bytes(b"png")
    (out_a / "terrain" / "stale_albedo.png.import").write_bytes(b"imp")

    rc = cli.main(
        [
            "stylized",
            "--profile",
            "stylized_lowpoly",
            "--source-root",
            str(src),
            "--surroundings-dir",
            str(sur_dir),
            "--world",
            str(w_path),
            "--out",
            str(out_a),
            "--workers",
            "1",
        ]
    )
    assert rc == 0
    assert not (out_a / "terrain" / "stale.bin").exists()
    assert not (out_a / "terrain" / "stale.bin.123.part").exists()
    assert not (out_a / "terrain" / "stale_albedo.png").exists()
    assert not (out_a / "terrain" / "stale_albedo.png.import").exists()

    stylized.build_stylized(
        world_path=w_path,
        source_root=src,
        surroundings_dir=sur_dir,
        out_dir=out_b,
        workers=1,
    )

    files_a = sorted(p.relative_to(out_a).as_posix() for p in out_a.rglob("*") if p.is_file())
    files_b = sorted(p.relative_to(out_b).as_posix() for p in out_b.rglob("*") if p.is_file())
    assert files_a == files_b
    for rel in files_a:
        assert (out_a / rel).read_bytes() == (out_b / rel).read_bytes(), rel

    manifest = json.loads((out_a / "manifest.json").read_text(encoding="utf-8"))
    assert manifest["schema"] == 1
    assert manifest["profile"] == "stylized_lowpoly"
    assert manifest["world_sha256"] == w_sha
    assert manifest["world"] == _TEST_WORLD_JSON
    assert manifest["surroundings"] is not None
    assert (out_a / manifest["surroundings"]["file"]).is_file()


def test_tier_boundary_bit_identity_and_colors(tmp_path: Path):
    """5 m valley and 10 m iconic tiles share bit-identical boundary & midpoint vertices."""
    w_path, src, sur_dir, world, _ = _make_synthetic_source(tmp_path)
    out = tmp_path / "out"
    stylized.build_stylized(
        world_path=w_path,
        source_root=src,
        surroundings_dir=sur_dir,
        out_dir=out,
        workers=1,
        tlm_zip=None,
    )
    manifest = json.loads((out / "manifest.json").read_text(encoding="utf-8"))
    t_chunks = manifest["terrain"]["chunks"]
    assert len(t_chunks) == 1  # both 2620-1095 and 2621-1095 lie in r_2620_1095
    c_meta = t_chunks[0]
    raw = (out / c_meta["file"]).read_bytes()
    assert _sha(raw) == c_meta["sha256"]
    vc = c_meta["vertices"]
    tc = c_meta["triangles"]
    assert len(raw) == vc * 16 + tc * 12

    # Verify 10.0 m 501x501 regional collision heightmap export
    assert c_meta["col_side"] == 501
    assert c_meta["col_spacing_m"] == 10.0
    col_raw = (out / c_meta["col_file"]).read_bytes()
    assert _sha(col_raw) == c_meta["col_sha256"]
    assert len(col_raw) == 501 * 501 * 4

    verts = np.frombuffer(raw[: vc * 16], dtype=stylized.VERTEX_DTYPE)
    tris = np.frombuffer(raw[vc * 16 :], dtype="<u4").reshape(tc, 3)

    # Check shared x = 2621000 - 2623000 = -2000.0 boundary vertices on top terrain triangles
    a = np.column_stack([verts["x"][tris[:, 0]], verts["y"][tris[:, 0]], verts["z"][tris[:, 0]]])
    b = np.column_stack([verts["x"][tris[:, 1]], verts["y"][tris[:, 1]], verts["z"][tris[:, 1]]])
    c = np.column_stack([verts["x"][tris[:, 2]], verts["y"][tris[:, 2]], verts["z"][tris[:, 2]]])
    norms = np.cross(b - a, c - a)
    assert np.all(norms[:, 1] >= -1e-4)  # horizontal & upward faces have ny >= 0 (skirts ny ~ 0)
    top_v_ids = np.unique(tris[norms[:, 1] > 1e-3].ravel())
    top_verts = verts[top_v_ids]

    on_seam = np.isclose(top_verts["x"], -2000.0, atol=1e-4)
    seam_z = top_verts["z"][on_seam]
    seam_y = top_verts["y"][on_seam]
    # Every z step along seam at 5 m resolution should have matching y across both tiles
    z_to_ys: dict[float, set[float]] = {}
    for z_val, y_val in zip(seam_z.tolist(), seam_y.tolist(), strict=True):
        z_to_ys.setdefault(round(z_val, 3), set()).add(y_val)
    assert len(z_to_ys) == 201  # 0..1000 m every 5 m (101 10m verts + 100 stitched midpoints)
    for z_key, ys in z_to_ys.items():
        assert len(ys) == 1, f"boundary mismatch at z={z_key}: {ys}"

    # Verify terrain biomes: matte & glacier & wet river-cobble water, ZERO cyan and NO coarse road painting
    mats = set(verts["a"].tolist())
    assert stylized.MAT_TERRAIN_MATTE in mats
    assert stylized.MAT_TERRAIN_GLACIER in mats
    assert stylized.MAT_TERRAIN_WATER in mats
    assert stylized.MAT_TERRAIN_ROAD not in mats
    cyan_mask = (verts["r"] == 46) & (verts["g"] == 166) & (verts["b"] == 188)
    assert not np.any(cyan_mask)

    # Verify per-region crisp albedo PNG + .png.import ("keep") + rect
    assert c_meta["albedo_width"] == 4096
    assert c_meta["albedo_rect_local"] == [-3000.0, -4000.0, 5000.0, 5000.0]
    albedo_path = out / c_meta["albedo_file"]
    import_path = out / f"{c_meta['albedo_file']}.import"
    assert albedo_path.is_file()
    assert import_path.read_bytes() == b'[remap]\n\nimporter="keep"\n'
    assert _sha(albedo_path.read_bytes()) == c_meta["albedo_sha256"]
    with Image.open(albedo_path) as alb_img:
        assert alb_img.size == (4096, 4096)
        alb_arr = np.asarray(alb_img.convert("RGB"), dtype=np.uint8)
    assert not np.any(
        (alb_arr[:, :, 0] == 46) & (alb_arr[:, :, 1] == 166) & (alb_arr[:, :, 2] == 188)
    )
    # Zero building concrete/gravel halos around the synthetic building at (-1500, 500)
    near_bldg = (
        (verts["x"] >= -1515.0)
        & (verts["x"] <= -1475.0)
        & (verts["z"] >= 485.0)
        & (verts["z"] <= 515.0)
    )
    assert np.any(near_bldg)
    bldg_rgb = set(
        zip(
            verts["r"][near_bldg].tolist(),
            verts["g"][near_bldg].tolist(),
            verts["b"][near_bldg].tolist(),
            strict=True,
        )
    )
    assert (148, 144, 136) not in bldg_rgb
    assert (134, 130, 120) not in bldg_rgb

    # Verify fallback roads_rivers water-only chunks (mesh-water-f32-u32-le, 24 bytes/vert)
    assert manifest["roads_rivers"]["format"] == stylized.WATER_MESH_FORMAT
    rr_chunks = manifest["roads_rivers"]["chunks"]
    assert len(rr_chunks) == 1
    rr_meta = rr_chunks[0]
    rr_raw = (out / rr_meta["file"]).read_bytes()
    assert _sha(rr_raw) == rr_meta["sha256"]
    rr_vc = rr_meta["vertices"]
    rr_tc = rr_meta["triangles"]
    assert len(rr_raw) == rr_vc * 24 + rr_tc * 12
    rr_verts = np.frombuffer(rr_raw[: rr_vc * 24], dtype=stylized.WATER_VERTEX_DTYPE)
    rr_tris = np.frombuffer(rr_raw[rr_vc * 24 :], dtype="<u4").reshape(rr_tc, 3)
    ra = np.column_stack([rr_verts["x"][rr_tris[:, 0]], rr_verts["y"][rr_tris[:, 0]], rr_verts["z"][rr_tris[:, 0]]])
    rb = np.column_stack([rr_verts["x"][rr_tris[:, 1]], rr_verts["y"][rr_tris[:, 1]], rr_verts["z"][rr_tris[:, 1]]])
    rc = np.column_stack([rr_verts["x"][rr_tris[:, 2]], rr_verts["y"][rr_tris[:, 2]], rr_verts["z"][rr_tris[:, 2]]])
    assert np.all(np.cross(rb - ra, rc - ra)[:, 1] > 0.0)
    assert set(rr_verts["a"].tolist()) == {stylized.MAT_WATER_RIVER}
    _ = world


def test_buildings_bridges_infra_trees_and_landmarks(tmp_path: Path):
    """Buildings use clean v0.2.0 mesh-rgba-f32-u32-le; cables (>=35m AGL) & trees snap cleanly."""
    w_path, src, sur_dir, _, _ = _make_synthetic_source(tmp_path)
    out = tmp_path / "out"
    stylized.build_stylized(
        world_path=w_path,
        source_root=src,
        surroundings_dir=sur_dir,
        out_dir=out,
        workers=1,
        tlm_zip=None,
    )
    manifest = json.loads((out / "manifest.json").read_text(encoding="utf-8"))

    # Buildings: classic v0.2.0 mesh-rgba-f32-u32-le (16 bytes/vert) with wall/roof palettes
    assert manifest["buildings"]["format"] == stylized.MESH_FORMAT
    b_meta = manifest["buildings"]["chunks"][0]
    b_raw = (out / b_meta["file"]).read_bytes()
    b_vc = b_meta["vertices"]
    b_tc = b_meta["triangles"]
    assert len(b_raw) == b_vc * 16 + b_tc * 12
    assert b_tc == 12
    b_verts = np.frombuffer(b_raw[: b_vc * 16], dtype=stylized.VERTEX_DTYPE)
    wall_rgba = {tuple(int(c) for c in row) for row in b_verts[b_verts["a"] == 0][["r", "g", "b", "a"]]}
    roof_rgba = {tuple(int(c) for c in row) for row in b_verts[b_verts["a"] == 3][["r", "g", "b", "a"]]}
    assert wall_rgba and wall_rgba.issubset(set(stylized._WALL_PALETTE))
    assert roof_rgba and roof_rgba.issubset(set(stylized._ROOF_PALETTE))

    # Bridges
    br_meta = manifest["bridges"]["chunks"][0]
    assert br_meta["bridges"] == 1

    # Cable markers: 2 parallel 187 m spans 2.5 m apart deduplicate into one line; low-AGL span filtered
    markers = manifest["infrastructure"]["cable_marker_positions"]
    assert len(markers) == 1
    for m in markers:
        assert -1500.0 < m[0] < -1320.0
        assert 1800.0 < m[1] < 1850.0

    # Landmarks
    assert [lm["name"] for lm in manifest["landmarks"]] == [
        "Heliport Zermatt",
        "Test Alpine Hut",
    ]

    # Trees: 2 valid meadow trees (16 m & 24 m); glacier/water/rock/road/hut trees all rejected
    t_meta = manifest["trees"]
    assert t_meta["format"] == "stylized-trees-f32x4-le"
    assert t_meta["count"] == 2
    t_raw = (out / t_meta["file"]).read_bytes()
    t_arr = np.frombuffer(t_raw, dtype="<f4").reshape(-1, 4)
    heights_encoded = sorted(int(np.floor(val)) for val in t_arr[:, 3])
    assert heights_encoded == [16, 24]
    # Tree y snapped to terrain (~1700 - 100 height_offset - 0.35 embed = ~1600)
    assert np.all((t_arr[:, 1] > 1580.0) & (t_arr[:, 1] < 1660.0))
    # Zero autumn tints (>= 0.5) and all tints within summer range [0.05, 0.45]
    tints = t_arr[:, 3] - np.floor(t_arr[:, 3])
    assert np.all(tints < 0.5)
    assert np.all((tints >= 0.049) & (tints <= 0.451))


def test_high_elevation_and_cliff_trees_rejected_and_ribbon_draping(tmp_path: Path):
    """Trees > 2280 m or on cliffs (ny < 0.78) are rejected; 3D ribbons drape cleanly."""
    w_path, src, sur_dir, world, w_sha = _make_synthetic_source(tmp_path)
    # Place trees on outer_tile (2620-1095): west half rises > 3000 m and has ny < 0.78
    outer_tile = "2620-1095"
    p_high = world.to_local(2620100.0, 1095500.0, 2900.0)  # steep cliff & > 2280 m
    p_ok = world.to_local(2620800.0, 1095500.0, 1700.0)  # gentle east half < 1800 m
    t_arr = np.asarray(
        [
            [p_high[0], p_high[1], p_high[2], 14.0, 1.0],
            [p_ok[0], p_ok[1], p_ok[2], 18.0, 1.0],
        ],
        dtype="<f4",
    )
    t_bytes = t_arr.tobytes()
    (src / "trees" / f"{outer_tile}.bin").write_bytes(t_bytes)
    (src / "trees" / f"{outer_tile}.json").write_text(
        json.dumps(
            {
                "sha256": _sha(t_bytes),
                "tile": outer_tile,
                "tree_count": 2,
                "world_sha256": w_sha,
            }
        ),
        encoding="utf-8",
    )
    out = tmp_path / "out_outer"
    stylized.build_stylized(
        world_path=w_path,
        source_root=src,
        surroundings_dir=sur_dir,
        out_dir=out,
        workers=1,
        tlm_zip=None,
    )
    manifest = json.loads((out / "manifest.json").read_text(encoding="utf-8"))
    out_trees = np.frombuffer((out / manifest["trees"]["file"]).read_bytes(), dtype="<f4").reshape(
        -1, 4
    )
    assert np.all(out_trees[:, 1] <= 2280.0)
    assert np.all((out_trees[:, 3] - np.floor(out_trees[:, 3])) < 0.5)
    # p_high at x = -2900 must be rejected; only p_ok (x = -2200) + 2 valley trees remain
    assert len(out_trees) == 3
    assert np.all(out_trees[:, 0] > -2500.0)

    # Verify _extrude_water_ribbon resampling, monotonic downstream y, 0.28 m lift, and 24-byte packing
    sampled = {
        t: stylized._sample_single_tile((t, src, w_path, t in boundaries.VALLEY_FLOOR_TILES, w_sha))
        for t in ("2620-1095", "2621-1095")
    }
    resamp = stylized._resample_polyline_en([(2621100.0, 1095500.0), (2621150.0, 1095500.0)], 5.0)
    assert len(resamp) == 11
    built = stylized._extrude_water_ribbon(resamp, 6.0, sampled, world)
    assert built is not None
    rv, rt, region = built
    assert region == "r_2620_1095"
    assert len(rv) == 33 and len(rt) == 40
    assert rv.dtype == stylized.WATER_VERTEX_DTYPE
    # Centerline starts at terrain_y + 0.28 and stays monotonically non-increasing downstream
    yt = stylized._barycentric_terrain_y_at_lv95(sampled, world, 2621100.0, 1095500.0)
    assert yt is not None
    assert abs(float(rv[1]["y"]) - (yt + stylized.WATER_RIBBON_LIFT_M)) < 1e-4
    center_ys = rv[1::3]["y"]
    assert np.all(np.diff(center_ys) <= 1e-6)
    assert np.allclose(rv[0::3]["u_bank"], -1.0)
    assert np.allclose(rv[1::3]["u_bank"], 0.0)
    assert np.allclose(rv[2::3]["u_bank"], 1.0)
    assert abs(float(rv[-2]["v_flow_m"]) - 50.0) < 1e-3
    assert set(rv["g"].tolist()) == {68}
    assert set(rv["b"].tolist()) == {74}
    assert set(rv["a"].tolist()) == {stylized.MAT_WATER_RIVER}


def test_stylized_refusals(tmp_path: Path):
    """Bad world axes, unsupported profile, or SHA-256 mismatch refuse cleanly."""
    bad_world = dict(_TEST_WORLD_JSON)
    bad_world["axes"] = {"x": "-e", "y": "+h", "z": "-n"}  # mirrored -> ValueError in parse_world
    w_path, src, sur_dir, _, _ = _make_synthetic_source(tmp_path)
    bad_w = tmp_path / "bad_world.json"
    bad_w.write_text(json.dumps(bad_world), encoding="utf-8")

    with pytest.raises(ValueError):
        stylized.build_stylized(world_path=bad_w, source_root=src, surroundings_dir=sur_dir)

    with pytest.raises(stylized.StylizedError, match="unsupported profile"):
        stylized.build_stylized(
            world_path=w_path,
            source_root=src,
            surroundings_dir=sur_dir,
            out_dir=tmp_path / "out_bad",
            profile="realistic",
        )

    # Corrupt terrain .f32 -> StylizedError naming file
    f32 = src / "terrain" / "2621-1095.f32"
    f32.write_bytes(b"\x00" * f32.stat().st_size)
    rc = cli.main(
        [
            "stylized",
            "--world",
            str(w_path),
            "--source-root",
            str(src),
            "--surroundings-dir",
            str(sur_dir),
            "--out",
            str(tmp_path / "out_corrupt"),
            "--workers",
            "1",
        ]
    )
    assert rc == 1
