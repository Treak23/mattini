"""Tests for Air Zermatt v0.3.0 stylized pipeline upgrades and `mattini.stylized_transit`."""

from __future__ import annotations

import hashlib
import json
from pathlib import Path

import numpy as np
import pytest
from PIL import Image

from mattini import boundaries, stylized, stylized_transit, surfaces
from mattini.world import parse_world


def _sha(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _write_tile_terrain(
    src: Path, tile: str, arr: np.ndarray, spacing: float, w_sha: str
) -> None:
    e_km, n_km = (int(p) for p in tile.split("-"))
    raw = arr.astype("<f4").tobytes()
    (src / "terrain" / f"{tile}.f32").write_bytes(raw)
    (src / "terrain" / f"{tile}.json").write_text(
        json.dumps(
            {
                "columns": arr.shape[1],
                "entry_sha256": "0" * 64,
                "lv95_box": {
                    "e_max": float((e_km + 1) * 1000),
                    "e_min": float(e_km * 1000),
                    "n_max": float((n_km + 1) * 1000),
                    "n_min": float(n_km * 1000),
                },
                "rows": arr.shape[0],
                "sha256": _sha(raw),
                "source": "swissalti3d",
                "spacing_m": spacing,
                "tile": tile,
                "world_sha256": w_sha,
            }
        ),
        encoding="utf-8",
    )


def _make_world(tmp_path: Path):
    payload = {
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
    raw = (json.dumps(payload, indent=2) + "\n").encode("utf-8")
    w_path = tmp_path / "world.json"
    w_path.write_bytes(raw)
    return w_path, parse_world(raw, w_path), _sha(raw)


def test_iconic_alpine_tiles_cover_peaks_and_guard_5m_ring():
    """ICONIC_ALPINE_TILES surrounds every 5 m valley tile and covers iconic peaks."""
    valley = set(boundaries.VALLEY_FLOOR_TILES)
    iconic = stylized.ICONIC_ALPINE_TILES
    assert len(valley) == 25
    assert 95 <= len(iconic) <= 180
    assert valley.isdisjoint(iconic)

    # Every 5 m valley tile's 8 neighbors must be 5 m or 10 m (never 20 m)
    for t in valley:
        ek, nk = (int(p) for p in t.split("-"))
        for de in (-1, 0, 1):
            for dn in (-1, 0, 1):
                nb = f"{ek + de}-{nk + dn}"
                assert nb in valley or nb in iconic, f"{t} borders outer tile {nb}"

    # Iconic destinations must be at 10 m or 5 m tier
    for peak_tile in (
        "2617-1091",  # Matterhorn
        "2626-1092",  # Gornergrat
        "2627-1096",  # Rothorn
        "2620-1093",  # Schwarzsee
        "2625-1090",  # Gornergletscher
    ):
        assert peak_tile in iconic or peak_tile in valley


def test_three_tier_mesh_stitching_and_501_collision_grid(tmp_path: Path):
    """5 m <-> 10 m <-> 20 m tiers stitch seamlessly and export 501x501 10 m collision grids."""
    w_path, world, w_sha = _make_world(tmp_path)
    src = tmp_path / "source"
    for sub in ("terrain", "surfaces", "buildings", "bridges", "infrastructure", "trees"):
        (src / sub).mkdir(parents=True, exist_ok=True)

    # 2621-1095 (5 m valley), 2620-1095 (10 m iconic), 2619-1095 (20 m outer)
    for tile, spacing, side in (
        ("2621-1095", 0.5, 2001),
        ("2620-1095", 2.0, 501),
        ("2619-1095", 2.0, 501),
    ):
        ek = int(tile.split("-")[0])
        ev = ek * 1000.0 + np.arange(side, dtype=np.float64) * spacing
        nv = 1096000.0 - np.arange(side, dtype=np.float64) * spacing
        eg, ng = np.meshgrid(ev, nv)
        h = (1700.0 + 0.04 * (eg - 2620000.0) + 12.0 * np.sin((ng - 1095000.0) * 0.015)).astype(
            np.float32
        )
        _write_tile_terrain(src, tile, h, spacing, w_sha)

    # Surroundings @ 50 m -> decimated by stride 2 -> 100 m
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

    out = tmp_path / "out"
    manifest_path = stylized.build_stylized(
        world_path=w_path,
        source_root=src,
        surroundings_dir=sur_dir,
        out_dir=out,
        workers=1,
        tlm_zip=None,
    )
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    assert manifest["terrain"]["valley_spacing_m"] == 5.0
    assert manifest["terrain"]["iconic_spacing_m"] == 10.0
    assert manifest["terrain"]["outer_spacing_m"] == 20.0
    assert manifest["surroundings"]["spacing_m"] == 100.0

    # Check both seams inside r_2620_1095 (x=-2000 for 5m/10m) and r_2615_1095 (x=-3000 for 10m/20m)
    by_region = {c["region"]: c for c in manifest["terrain"]["chunks"]}
    assert set(by_region) == {"r_2615_1095", "r_2620_1095"}

    # Verify 501x501 10 m collision grid heights match local terrain at sampled tile centers
    c_meta = by_region["r_2620_1095"]
    col_grid = np.frombuffer((out / c_meta["col_file"]).read_bytes(), dtype="<f4").reshape(501, 501)
    cy = float(c_meta["col_center_local"][1])
    # Tile 2621-1095 covers cols 100..200 and rows 400..500 (since rn_km=1095, dn=0 -> r0=400)
    # Test point at E=2621500, N=1095500 -> col=150, row=450
    expected_y = (1700.0 + 0.04 * 1500.0 + 12.0 * np.sin(500.0 * 0.015)) - world.height_offset
    assert abs((cy + float(col_grid[450, 150])) - expected_y) < 0.05

    # Verify 10 m <-> 20 m seam on 2619-1095 (east edge at x = 2620000 - 2623000 = -3000.0)
    c_outer = by_region["r_2615_1095"]
    raw_o = (out / c_outer["file"]).read_bytes()
    v_o = np.frombuffer(raw_o[: c_outer["vertices"] * 16], dtype=stylized.VERTEX_DTYPE)
    t_o = np.frombuffer(raw_o[c_outer["vertices"] * 16 :], dtype="<u4").reshape(c_outer["triangles"], 3)
    a = np.column_stack([v_o["x"][t_o[:, 0]], v_o["y"][t_o[:, 0]], v_o["z"][t_o[:, 0]]])
    b = np.column_stack([v_o["x"][t_o[:, 1]], v_o["y"][t_o[:, 1]], v_o["z"][t_o[:, 1]]])
    c = np.column_stack([v_o["x"][t_o[:, 2]], v_o["y"][t_o[:, 2]], v_o["z"][t_o[:, 2]]])
    top_ids = np.unique(t_o[np.cross(b - a, c - a)[:, 1] > 1e-3].ravel())
    east_seam = v_o[top_ids][np.isclose(v_o[top_ids]["x"], -3000.0, atol=1e-4)]
    # 51 20m verts + 50 stitched midpoints from 2620-1095 = 101 points along z
    assert len({round(float(z), 2) for z in east_seam["z"]}) == 101

    # Refuses non-2:1 transition (5 m 2621-1095 directly bordering a 20 m tile)
    (src / "terrain" / "2620-1095.f32").unlink()
    (src / "terrain" / "2620-1095.json").unlink()
    h_20 = np.full((501, 501), 1700.0, dtype=np.float32)
    _write_tile_terrain(src, "2621-1094", h_20, 2.0, w_sha)
    # 2621-1094 is in VALLEY_FLOOR_TILES, so use non-iconic outer tile 2619-1095 bordering a forced 5m
    sampled_bad = {
        "2621-1095": stylized._TileSampled(
            "2621-1095", 2621, 1095, 5.0,
            np.full((201, 201), 1700.0, dtype=np.float32),
            np.zeros((201, 201), dtype=np.uint8),
            np.zeros((201, 201), dtype=bool),
            np.zeros((201, 201), dtype=np.uint8),
        ),
        "2620-1095": stylized._TileSampled(
            "2620-1095", 2620, 1095, 20.0,
            np.full((51, 51), 1700.0, dtype=np.float32),
            np.zeros((51, 51), dtype=np.uint8),
            np.zeros((51, 51), dtype=bool),
            np.zeros((51, 51), dtype=np.uint8),
        ),
    }
    nb_norms = {t: stylized._compute_tile_normals(t, sampled_bad) for t in sampled_bad}
    with pytest.raises(stylized.StylizedError, match="not exact 2:1"):
        stylized._build_tile_mesh_part(
            "2620-1095", sampled_bad, nb_norms, world, set(sampled_bad), 0
        )


def test_valais_palette_cobble_mask_and_zero_glacier_trees(tmp_path: Path):
    """Dry Valais hues, village cobble/gravel masks, and 0 glacier trees hold cleanly."""
    heights = np.array(
        [
            [1650.0, 2100.0, 1650.0, 1650.0, 1650.0],
        ],
        dtype=np.float32,
    )
    classes = np.zeros_like(heights, dtype=np.uint8)
    forest = np.array([[False, False, True, False, False]], dtype=bool)
    settlement = np.array([[0, 0, 0, stylized.SETTLEMENT_GRAVEL, stylized.SETTLEMENT_COBBLE]], dtype=np.uint8)
    ny = np.ones_like(heights, dtype=np.float32)
    e = np.array([[0.0, 5.0, 10.0, 15.0, 20.0]])
    n = np.zeros_like(e)
    r, g, b, _ = stylized._color_terrain_grid(heights, classes, forest, ny, e, n, settlement=settlement)
    # Check dry Valais target hues within +-6 jitter:
    # meadow ~(84, 118, 64), upper pasture ~(116, 122, 80), forest ~(46, 72, 46),
    # gravel ~(134, 130, 120), cobble ~(148, 144, 136)
    expected = [
        (84, 118, 64),
        (106, 121, 75),
        (46, 72, 46),
        (134, 130, 120),
        (148, 144, 136),
    ]
    for col_idx, (er, eg, eb) in enumerate(expected):
        assert abs(int(r[0, col_idx]) - er) <= 8
        assert abs(int(g[0, col_idx]) - eg) <= 8
        assert abs(int(b[0, col_idx]) - eb) <= 8

    # Raw surface glacier pixel check rejects a tree sitting on a glacier pixel inside a 20m cell
    _, world, _ = _make_world(tmp_path)
    item = stylized._TileSampled(
        "2620-1095", 2620, 1095, 20.0,
        np.full((51, 51), 2000.0, dtype=np.float32),
        np.zeros((51, 51), dtype=np.uint8),
        np.zeros((51, 51), dtype=bool),
        np.zeros((51, 51), dtype=np.uint8),
    )
    raw_img = np.zeros((500, 500), dtype=np.uint8)
    raw_img[250:255, 250:255] = 5  # tiny 10x10m glacier patch between 20m vertices
    p_glac = world.to_local(2620505.0, 1095495.0, 2000.0)
    p_safe = world.to_local(2620100.0, 1095100.0, 2000.0)
    pts = np.asarray(
        [
            [p_glac[0], p_glac[1], p_glac[2], 15.0, 2.0],
            [p_safe[0], p_safe[1], p_safe[2], 15.0, 2.0],
        ],
        dtype="<f4",
    )
    valid, _, _, _ = stylized._filter_tree_points(
        pts,
        item,
        world,
        np.ones((51, 51), dtype=np.float32),
        np.zeros((51, 51), dtype=bool),
        (),
        raw_surfaces=(raw_img, 2.0),
    )
    assert valid.tolist() == [False, True]


def test_v020_buildings_reverted_and_chalet_removed(tmp_path: Path):
    """Buildings are reverted to clean v0.2.0 16-byte `mesh-rgba-f32-u32-le`; chalet code removed."""
    assert not hasattr(stylized, "CHALET_MESH_FORMAT")
    assert not hasattr(stylized, "_encode_chalet_building")
    assert not hasattr(stylized, "_add_pitched_gable_roof")
    assert stylized._WALL_PALETTE == (
        (168, 120, 76, 0),
        (184, 138, 88, 0),
        (132, 94, 62, 0),
        (212, 204, 190, 0),
    )
    assert stylized._ROOF_PALETTE == (
        (56, 60, 68, 3),
        (66, 70, 78, 3),
        (78, 76, 74, 3),
    )


def test_albedo_png_ground_colors_and_bank_halo(tmp_path: Path):
    """Fallback regions emit 4096 valley / 1024 outer PNGs with zero cyan water and zero fake streets."""
    w_path, _world, w_sha = _make_world(tmp_path)
    src = tmp_path / "source"
    for sub in ("terrain", "surfaces", "buildings", "bridges", "infrastructure", "trees"):
        (src / sub).mkdir(parents=True, exist_ok=True)

    # 1 valley tile in r_2620_1095 (4096x4096) and 1 outer tile in r_2615_1095 (1024x1024)
    for tile, spacing, side in (("2621-1095", 0.5, 2001), ("2619-1095", 2.0, 501)):
        h = np.full((side, side), 1650.0, dtype=np.float32)
        _write_tile_terrain(src, tile, h, spacing, w_sha)
        # 500x500 @ 2.0 m surfaces: road strip, path strip, water strip
        grid = np.zeros((500, 500), dtype=np.uint8)
        grid[20:24, :] = surfaces.ROAD
        grid[60:62, :] = surfaces.PATH
        grid[100:104, :] = surfaces.WATER
        png_path = src / "surfaces" / f"{tile}_classes.png"
        Image.fromarray(grid, mode="L").save(png_path)
        (src / "surfaces" / f"{tile}.json").write_text(
            json.dumps(
                {
                    "cell_m": 2.0,
                    "classes_file": f"{tile}_classes.png",
                    "classes_sha256": _sha(png_path.read_bytes()),
                    "columns": 500,
                    "rows": 500,
                    "tile": tile,
                    "world_sha256": w_sha,
                }
            ),
            encoding="utf-8",
        )

    out = tmp_path / "out"
    manifest = json.loads(
        stylized.build_stylized(
            world_path=w_path,
            source_root=src,
            surroundings_dir=None,
            out_dir=out,
            workers=1,
            tlm_zip=None,
        ).read_text(encoding="utf-8")
    )
    by_region = {c["region"]: c for c in manifest["terrain"]["chunks"]}
    assert by_region["r_2620_1095"]["albedo_width"] == 4096
    assert by_region["r_2615_1095"]["albedo_width"] == 1024
    assert by_region["r_2620_1095"]["albedo_rect_local"] == [-3000.0, -4000.0, 5000.0, 5000.0]
    assert by_region["r_2615_1095"]["albedo_rect_local"] == [-8000.0, -4000.0, 5000.0, 5000.0]

    for c_meta in by_region.values():
        assert (out / f"{c_meta['albedo_file']}.import").read_bytes() == b'[remap]\n\nimporter="keep"\n'

    with Image.open(out / by_region["r_2620_1095"]["albedo_file"]) as im:
        arr = np.asarray(im.convert("RGB"), dtype=np.uint8)
    # Inspect column inside tile 2621-1095 (E = 2621500 -> col ~ 1228)
    col_px = arr[4096 - 819 :, 1228, :]
    colors = {tuple(int(v) for v in row) for row in col_px}
    assert (84, 88, 96) not in colors   # zero fake dark streets
    assert (156, 136, 106) not in colors # zero fake painted trails
    assert (68, 72, 74) in colors        # wet dark glacial river-cobble bed
    assert (124, 122, 116) in colors     # 2.5 m pale river gravel bank halo
    assert (46, 166, 188) not in colors  # ZERO cyan water paint


def test_satellite_photo_painting_inpainting_and_surroundings(tmp_path: Path):
    """SWISSIMAGE tiles paint ground/vertices, lift shadows, inpaint roofs, and emit surroundings JPEG."""
    w_path, world, w_sha = _make_world(tmp_path)
    src = tmp_path / "source"
    for sub in (
        "terrain",
        "surfaces",
        "buildings",
        "bridges",
        "infrastructure",
        "trees",
        "photo",
        "shadows",
    ):
        (src / sub).mkdir(parents=True, exist_ok=True)

    # 1 valley tile (2621-1095) and 1 outer tile (2619-1095)
    for tile, spacing, side in (("2621-1095", 0.5, 2001), ("2619-1095", 2.0, 501)):
        h = np.full((side, side), 1650.0, dtype=np.float32)
        _write_tile_terrain(src, tile, h, spacing, w_sha)
        grid = np.zeros((500, 500), dtype=np.uint8)
        grid[20:26, :] = surfaces.WATER
        grid[300:340, 300:340] = surfaces.GLACIER
        png_path = src / "surfaces" / f"{tile}_classes.png"
        Image.fromarray(grid, mode="L").save(png_path)
        (src / "surfaces" / f"{tile}.json").write_text(
            json.dumps(
                {
                    "cell_m": 2.0,
                    "classes_file": f"{tile}_classes.png",
                    "classes_sha256": _sha(png_path.read_bytes()),
                    "columns": 500,
                    "rows": 500,
                    "tile": tile,
                    "world_sha256": w_sha,
                }
            ),
            encoding="utf-8",
        )

    # 5000x5000 satellite photo on 2621-1095: green meadow (68, 118, 60), dark capture shadow band,
    # bright red roof ghost (210, 40, 40) + adjacent dark cast shadow (15, 15, 15) at center (500, 500)
    photo_5k = np.zeros((5000, 5000, 3), dtype=np.uint8)
    photo_5k[:, :] = (68, 118, 60)
    # Capture shadow band in north-west quadrant (rows 500..1500, cols 500..1500 -> 100..300 in 1k)
    photo_5k[500:1500, 500:1500] = (34, 62, 30)
    # 2D roof ghost at center (rows 2450..2550, cols 2450..2550 -> 490..510 in 1k) + cast shadow
    photo_5k[2450:2550, 2450:2550] = (210, 40, 40)
    photo_5k[2550:2575, 2450:2550] = (15, 15, 15)
    v_jpg = src / "photo" / "2621-1095.jpg"
    Image.fromarray(photo_5k, mode="RGB").save(v_jpg, format="JPEG", quality=95)
    (src / "photo" / "2621-1095.json").write_text(
        json.dumps({"tile": "2621-1095", "world_sha256": w_sha, "columns": 5000, "rows": 5000}),
        encoding="utf-8",
    )

    sh_2k = np.zeros((2000, 2000), dtype=np.uint8)
    sh_2k[200:600, 200:600] = 255
    Image.fromarray(sh_2k, mode="L").save(src / "shadows" / "2621-1095.png")

    # Outer tile 2619-1095 photo (warm alpine meadow)
    outer_photo = np.full((1000, 1000, 3), (112, 124, 78), dtype=np.uint8)
    Image.fromarray(outer_photo, mode="RGB").save(src / "photo" / "2619-1095.jpg", format="JPEG", quality=95)
    (src / "photo" / "2619-1095.json").write_text(
        json.dumps({"tile": "2619-1095", "world_sha256": w_sha, "columns": 1000, "rows": 1000}),
        encoding="utf-8",
    )

    # Building footprint covering center (490..510, 490..510) of 2621-1095
    p_sw = world.to_local(2621490.0, 1095490.0, 1650.0)
    b_verts = np.asarray(
        [
            [p_sw[0], p_sw[1], p_sw[2]],
            [p_sw[0] + 20.0, p_sw[1], p_sw[2]],
            [p_sw[0] + 20.0, p_sw[1], p_sw[2] - 20.0],
            [p_sw[0], p_sw[1], p_sw[2] - 20.0],
        ],
        dtype="<f4",
    )
    b_tris = np.asarray([[0, 1, 2], [0, 2, 3]], dtype="<u4")
    b_bytes = b_verts.tobytes() + b_tris.tobytes()
    (src / "buildings" / "2621-1095.bin").write_bytes(b_bytes)
    (src / "buildings" / "2621-1095.json").write_text(
        json.dumps(
            {
                "building_count": 1,
                "sha256": _sha(b_bytes),
                "tile": "2621-1095",
                "triangle_count": 2,
                "vertex_count": 4,
                "world_sha256": w_sha,
            }
        ),
        encoding="utf-8",
    )

    # Verify _populate_settlement_masks keeps item.settlement = 0 everywhere
    item_v = stylized._sample_single_tile(("2621-1095", src, w_path, True, w_sha))
    item_v.settlement.fill(2)
    stylized._populate_settlement_masks({"2621-1095": item_v}, src, world, w_sha, None)
    assert np.all(item_v.settlement == stylized.SETTLEMENT_NONE)

    # Direct _paint_tile_from_satellite_photo verification
    painted_1k = stylized._paint_tile_from_satellite_photo("2621-1095", src, world, w_sha, 1000)
    assert painted_1k is not None and painted_1k.shape == (1000, 1000, 3)
    # Shadowed quadrant lifted significantly above (34, 62, 30)
    assert int(painted_1k[200, 200, 1]) > 85
    # Roof ghost + cast shadow at (500, 500) completely inpainted with surrounding green meadow
    center_px = painted_1k[500, 500]
    assert int(center_px[1]) > int(center_px[0]) + 20
    assert int(center_px[0]) < 100

    # Synthetic surroundings with municipality_colour.jpg + municipality_shadows.png
    sur_dir = tmp_path / "surroundings"
    sur_dir.mkdir(parents=True, exist_ok=True)
    sur_h = np.full((11, 11), 1900.0, dtype="<f4")
    sur_h_bytes = sur_h.tobytes()
    (sur_dir / "municipality.f32").write_bytes(sur_h_bytes)
    (sur_dir / "municipality.json").write_text(
        json.dumps(
            {
                "area": "municipality",
                "columns": 11,
                "file": "municipality.f32",
                "lv95_box": {
                    "e_min": 2618000.0,
                    "e_max": 2623000.0,
                    "n_min": 1094000.0,
                    "n_max": 1099000.0,
                },
                "rows": 11,
                "sha256": _sha(sur_h_bytes),
                "spacing_m": 500.0,
                "world_sha256": w_sha,
            }
        ),
        encoding="utf-8",
    )
    sur_col = np.full((50, 50, 3), (45, 75, 42), dtype=np.uint8)
    Image.fromarray(sur_col, mode="RGB").save(sur_dir / "municipality_colour.jpg", format="JPEG", quality=95)
    sur_sh = np.full((50, 50), 255, dtype=np.uint8)
    Image.fromarray(sur_sh, mode="L").save(sur_dir / "municipality_shadows.png")

    out = tmp_path / "out_sat"
    manifest = json.loads(
        stylized.build_stylized(
            world_path=w_path,
            source_root=src,
            surroundings_dir=sur_dir,
            out_dir=out,
            workers=1,
            tlm_zip=None,
        ).read_text(encoding="utf-8")
    )
    by_region = {c["region"]: c for c in manifest["terrain"]["chunks"]}
    assert by_region["r_2620_1095"]["albedo_width"] == 4096
    assert by_region["r_2615_1095"]["albedo_width"] == stylized.ALBEDO_OUTER_PHOTO_WIDTH == 2048

    # Check painted valley albedo has wet cobble water and satellite meadow (zero red roof ghost)
    with Image.open(out / by_region["r_2620_1095"]["albedo_file"]) as im_v:
        arr_v = np.asarray(im_v.convert("RGB"), dtype=np.uint8)
    assert not np.any((arr_v[:, :, 0] > 160) & (arr_v[:, :, 1] < 80))
    water_row = int(4096 - 819 + round(45 * 819 / 1000))
    assert tuple(int(v) for v in arr_v[water_row, 1228]) == (68, 72, 74)

    # Check terrain vertex colors & preserved material bytes
    v_meta = by_region["r_2620_1095"]
    v_raw = (out / v_meta["file"]).read_bytes()
    v_verts = np.frombuffer(v_raw[: v_meta["vertices"] * 16], dtype=stylized.VERTEX_DTYPE)
    mats = set(v_verts["a"].tolist())
    assert stylized.MAT_TERRAIN_MATTE in mats
    assert stylized.MAT_TERRAIN_GLACIER in mats
    assert stylized.MAT_TERRAIN_WATER in mats

    # Check surroundings satellite albedo JPEG + lifted vertex colors
    sur_meta = manifest["surroundings"]
    assert sur_meta["albedo_file"] == "stylized_surroundings_albedo.jpg"
    assert sur_meta["albedo_rect_local"] == [-5000.0, -3000.0, 5000.0, 5000.0]
    assert (out / "stylized_surroundings_albedo.jpg").is_file()
    assert (out / "stylized_surroundings_albedo.jpg.import").read_bytes() == stylized.ALBEDO_IMPORT_BYTES
    sur_raw = (out / sur_meta["file"]).read_bytes()
    sur_verts = np.frombuffer(sur_raw[: sur_meta["vertices"] * 16], dtype=stylized.VERTEX_DTYPE)
    # Shadow lift lifted green from 75 -> > 100
    assert int(sur_verts["g"].mean()) > 100


def test_carved_rivers_monotonic_flow_and_lake_water_format(tmp_path: Path):
    """River carving depresses terrain/collision bit-identically; water uses mesh-water-f32-u32-le."""
    _, world, _ = _make_world(tmp_path)
    # 5 m tile (2621-1095) bordering 10 m tile (2620-1095) at E=2621000; river flows West across seam
    # Include a +3 m DEM bump along the river at E=2621150 to verify monotonic clamping!
    e5 = 2621000.0 + np.arange(201, dtype=np.float64) * 5.0
    n5 = 1096000.0 - np.arange(201, dtype=np.float64) * 5.0
    eg5, _ = np.meshgrid(e5, n5)
    h5 = (1700.0 + 0.05 * (eg5 - 2621000.0) + 6.0 * np.exp(-((eg5 - 2621150.0) / 15.0) ** 2)).astype(np.float32)

    e10 = 2620000.0 + np.arange(101, dtype=np.float64) * 10.0
    n10 = 1096000.0 - np.arange(101, dtype=np.float64) * 10.0
    eg10, _ = np.meshgrid(e10, n10)
    h10 = (1700.0 + 0.05 * (eg10 - 2621000.0)).astype(np.float32)

    sampled = {
        "2621-1095": stylized._TileSampled(
            "2621-1095", 2621, 1095, 5.0, h5,
            np.zeros((201, 201), dtype=np.uint8),
            np.zeros((201, 201), dtype=bool),
            np.zeros((201, 201), dtype=np.uint8),
        ),
        "2620-1095": stylized._TileSampled(
            "2620-1095", 2620, 1095, 10.0, h10,
            np.zeros((101, 101), dtype=np.uint8),
            np.zeros((101, 101), dtype=bool),
            np.zeros((101, 101), dtype=np.uint8),
        ),
    }

    river_pts = stylized._resample_polyline_en(
        [(2621300.0, 1095500.0), (2620800.0, 1095500.0)], 5.0
    )
    stylized._carve_rivers_into_sampled(sampled, [(river_pts, 11.0, 0.95)])

    # Bed at N=1095500 (row 100 on 5m, row 50 on 10m) depressed by 0.95 m across shared seam E=2621000
    assert abs(float(sampled["2621-1095"].heights[100, 0]) - (1700.0 - 0.95)) < 1e-4
    assert abs(float(sampled["2620-1095"].heights[50, -1]) - (1700.0 - 0.95)) < 1e-4
    # Bit-identical seam along the shared E=2621000 border after carving
    assert np.array_equal(sampled["2621-1095"].heights[::2, 0], sampled["2620-1095"].heights[:, -1])

    built_river = stylized._extrude_water_ribbon(river_pts, 11.0, sampled, world)
    assert built_river is not None
    rv, rt, _ = built_river
    assert rv.dtype == stylized.WATER_VERTEX_DTYPE and len(rt) > 0
    center_y = rv[1::3]["y"]
    assert np.all(np.diff(center_y) <= 1e-6)  # strictly non-increasing downstream over the DEM bump
    assert np.max(rv["r"]) > 0                # rapids encoded on sloped downstream drop
    assert set(rv["g"].tolist()) == {68}
    assert set(rv["b"].tolist()) == {74}
    assert set(rv["a"].tolist()) == {stylized.MAT_WATER_RIVER}

    # Alpine lake: 0.0 interior -> 0.92 shore ring, v_flow_m=0.0, r=0, g=68, b=74, a=5
    lake_ring = [
        (2621600.0, 1095600.0),
        (2621700.0, 1095600.0),
        (2621700.0, 1095700.0),
        (2621600.0, 1095700.0),
    ]
    built_lake = stylized._triangulate_lake_polygon(lake_ring, sampled, world)
    assert built_lake is not None
    lv, lt, _ = built_lake
    assert lv.dtype == stylized.WATER_VERTEX_DTYPE and len(lt) > 0
    u_vals = set(np.round(lv["u_bank"].astype(np.float64), 2).tolist())
    assert 0.0 in u_vals and 0.92 in u_vals
    assert np.all(lv["v_flow_m"] == 0.0)
    assert np.all(lv["r"] == 0)
    assert set(lv["g"].tolist()) == {68}
    assert set(lv["b"].tolist()) == {74}
    assert set(lv["a"].tolist()) == {stylized.MAT_WATER_LAKE}


def test_sparse_cable_markers_constants_and_agl_filter(tmp_path: Path):
    """Cable markers enforce 140 m min span, 180 m step, 24 m dedup, and >= 35 m AGL."""
    assert stylized.CABLE_MIN_SPAN_M == 140.0
    assert stylized.CABLE_MARKER_STEP_M == 180.0
    assert stylized.CABLE_DEDUP_RADIUS_M == 24.0
    assert stylized.CABLE_MIN_AGL_M == 35.0

    _, world, _ = _make_world(tmp_path)
    sampled = {
        "2621-1095": stylized._TileSampled(
            "2621-1095", 2621, 1095, 5.0,
            np.full((201, 201), 1700.0, dtype=np.float32),
            np.zeros((201, 201), dtype=np.uint8),
            np.zeros((201, 201), dtype=bool),
            np.zeros((201, 201), dtype=np.uint8),
        )
    }
    # Terrain local y = 1700 - 100 = 1600
    raw = [
        (-1500.0, 1634.0, 500.0),  # 34 m AGL -> rejected
        (-1500.0, 1636.0, 500.0),  # 36 m AGL -> kept
    ]
    kept = stylized._filter_markers_min_agl(raw, sampled, world)
    assert kept == [(-1500.0, 1636.0, 500.0)]


def test_stylized_transit_extraction_and_stitching(tmp_path: Path):
    """Transit extractor filters tunnels/underground lifts, stitches rail loops, and transforms to local."""
    _, world, _ = _make_world(tmp_path)
    selected = ["2624-1096", "2624-1095", "2624-1093", "2625-1099", "2623-1095"]

    rail_features = [
        # GGB open track with passing loop (should NOT double back)
        {
            "properties": {"KUNSTBAUTE": 100, "ZAHNRADBAHN": 2, "STANDSEILBAHN": 1, "AUSSER_BETRIEB": 1},
            "parts": [[(2624100.0, 1095500.0, 1700.0), (2624200.0, 1095100.0, 1850.0)]],
        },
        {
            "properties": {"KUNSTBAUTE": 100, "ZAHNRADBAHN": 2, "STANDSEILBAHN": 1, "AUSSER_BETRIEB": 1},
            "parts": [[(2624200.0, 1095100.0, 1850.0), (2624300.0, 1094600.0, 2000.0)]],
        },
        {
            "properties": {"KUNSTBAUTE": 100, "ZAHNRADBAHN": 2, "STANDSEILBAHN": 1, "AUSSER_BETRIEB": 1},
            "parts": [[(2624100.0, 1095500.0, 1700.0), (2624210.0, 1095100.0, 1850.0), (2624300.0, 1094600.0, 2000.0)]],
        },
        # Tunnel (KUNSTBAUTE == 800) must be excluded
        {
            "properties": {"KUNSTBAUTE": 800, "ZAHNRADBAHN": 2, "STANDSEILBAHN": 1, "AUSSER_BETRIEB": 1},
            "parts": [[(2624300.0, 1094600.0, 2000.0), (2624400.0, 1094000.0, 2200.0)]],
        },
        # MGB valley track (south -> north)
        {
            "properties": {"KUNSTBAUTE": 100, "ZAHNRADBAHN": 1, "STANDSEILBAHN": 1, "AUSSER_BETRIEB": 1},
            "parts": [[(2625100.0, 1099000.0, 1560.0), (2625400.0, 1099500.0, 1520.0)]],
        },
        # Funicular tunnel (STANDSEILBAHN == 2) excluded
        {
            "properties": {"KUNSTBAUTE": 200, "ZAHNRADBAHN": 1, "STANDSEILBAHN": 2, "AUSSER_BETRIEB": 1},
            "parts": [[(2624400.0, 1096700.0, 1600.0), (2625000.0, 1096300.0, 2000.0)]],
        },
    ]
    cableway_features = [
        # Pendelbahn (OBJEKTART == 0)
        {
            "properties": {
                "OBJEKTART": 0,
                "BETRIEBSBAHN": 1,
                "NAME": "Furi-Trockener Steg",
                "AUSSER_BETRIEB": 1,
            },
            "parts": [[(2624000.0, 1096000.0, 1620.0), (2623200.0, 1094800.0, 1870.0)]],
        },
        # Utility cableway (BETRIEBSBAHN == 2, e.g. Zermatt-Zmutt) must be excluded
        {
            "properties": {
                "OBJEKTART": 0,
                "BETRIEBSBAHN": 2,
                "NAME": "Zermatt-Zmutt",
                "AUSSER_BETRIEB": 1,
            },
            "parts": [[(2624000.0, 1096000.0, 1620.0), (2623200.0, 1095500.0, 1800.0)]],
        },
        # Circulating Gondola (OBJEKTART == 1, no 3S)
        {
            "properties": {
                "OBJEKTART": 1,
                "BETRIEBSBAHN": 1,
                "NAME": "Matterhorn-Express I Zermatt-Furi",
                "AUSSER_BETRIEB": 1,
            },
            "parts": [[(2623600.0, 1095900.0, 1630.0), (2622800.0, 1094500.0, 1875.0)]],
        },
        # 3S Tricable (OBJEKTART == 1 with "3S" in name)
        {
            "properties": {
                "OBJEKTART": 1,
                "BETRIEBSBAHN": 1,
                "NAME": "3S Zermatt Trockener Steg-Klein Matterhorn",
                "AUSSER_BETRIEB": 1,
            },
            "parts": [[(2623100.0, 1095200.0, 2900.0), (2623300.0, 1093500.0, 3820.0)]],
        },
        # Chairlift (OBJEKTART == 2)
        {
            "properties": {
                "OBJEKTART": 2,
                "BETRIEBSBAHN": 1,
                "NAME": "Furggsattel",
                "AUSSER_BETRIEB": 1,
            },
            "parts": [[(2623000.0, 1095100.0, 2800.0), (2623500.0, 1093300.0, 3365.0)]],
        },
        # Underground lift (OBJEKTART == 7) excluded
        {
            "properties": {"OBJEKTART": 7, "NAME": "Subway Lift", "AUSSER_BETRIEB": 1},
            "parts": [[(2624416.0, 1096777.0, 1600.0), (2624490.0, 1096777.0, 1650.0)]],
        },
        # Outside Zermatt selected tiles -> excluded
        {
            "properties": {"OBJEKTART": 0, "NAME": "Saas-Fee Alpin", "AUSSER_BETRIEB": 1},
            "parts": [[(2637000.0, 1103000.0, 1800.0), (2637500.0, 1104000.0, 2500.0)]],
        },
    ]

    transit = stylized_transit.extract_transit_from_features(
        rail_features, cableway_features, world, selected
    )
    assert len(transit["rail_routes"]) == 2
    ggb = next(r for r in transit["rail_routes"] if r["name"] == "Gornergratbahn")
    mgb = next(r for r in transit["rail_routes"] if r["name"] == "MGB")
    assert ggb["is_cog"] is True
    assert mgb["is_cog"] is False
    # GGB single path length is ~970 m (not doubled ~1940 m through passing loop)
    assert 900.0 < ggb["length_m"] < 1100.0
    assert [r["name"] for r in transit["pendelbahn_routes"]] == ["Furi-Trockener Steg"]
    assert [r["name"] for r in transit["gondola_routes"]] == ["Matterhorn-Express I Zermatt-Furi"]
    assert [r["name"] for r in transit["tricable_3s_routes"]] == [
        "3S Zermatt Trockener Steg-Klein Matterhorn"
    ]
    assert [r["name"] for r in transit["chairlift_routes"]] == ["Furggsattel"]

    # Also verify empty output when tlm_zip is None
    empty = stylized_transit.extract_transit_routes(None, world, selected)
    assert empty == {
        "chairlift_routes": [],
        "gondola_routes": [],
        "pendelbahn_routes": [],
        "rail_routes": [],
        "tricable_3s_routes": [],
    }
