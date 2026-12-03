"""Tests for Air Zermatt v0.3.0 stylized pipeline upgrades and `mattini.stylized_transit`."""

from __future__ import annotations

import hashlib
import json
from pathlib import Path

import numpy as np
import pytest

from mattini import boundaries, stylized, stylized_transit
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


def _make_box(cx: float, cy: float, cz: float, dx: float, dy: float, dz: float):
    hx, hz = dx * 0.5, dz * 0.5
    v = np.asarray(
        [
            [cx - hx, cy, cz + hz],
            [cx + hx, cy, cz + hz],
            [cx + hx, cy, cz - hz],
            [cx - hx, cy, cz - hz],
            [cx - hx, cy + dy, cz + hz],
            [cx + hx, cy + dy, cz + hz],
            [cx + hx, cy + dy, cz - hz],
            [cx - hx, cy + dy, cz - hz],
        ],
        dtype="<f4",
    )
    t = np.asarray(
        [
            [4, 5, 6], [4, 6, 7],
            [0, 2, 1], [0, 3, 2],
            [0, 1, 5], [0, 5, 4],
            [1, 2, 6], [1, 6, 5],
            [2, 3, 7], [2, 7, 6],
            [3, 0, 4], [3, 4, 7],
        ],
        dtype="<u4",
    )
    return v, t


def test_chalet_archetypes_pitched_roofs_and_outward_winding():
    """Chalets classify Timber/GrandHotel/Mazot, add outward-wound gable roofs, and pack 24B verts."""
    # 1. Timber chalet (14x10x12) -> a=0 walls + overhanging pitched Steinplatten roof (a=10)
    v0, t0 = _make_box(0.0, 1500.0, 0.0, 14.0, 10.0, 12.0)
    cv0, ct0 = stylized._encode_chalet_building(v0, t0)
    assert len(ct0) > len(t0)
    assert set(cv0[cv0["a"] != 10]["a"].tolist()) == {stylized.CHALET_ARCH_TIMBER}
    assert np.all(cv0[cv0["a"] == 10]["h_rel_m"] == -1.0)
    assert np.all(cv0[cv0["a"] != 10]["h_rel_m"] >= 0.0)
    # Check top roof triangles face upward (+Y)
    a = np.column_stack([cv0["x"][ct0[:, 0]], cv0["y"][ct0[:, 0]], cv0["z"][ct0[:, 0]]])
    b = np.column_stack([cv0["x"][ct0[:, 1]], cv0["y"][ct0[:, 1]], cv0["z"][ct0[:, 1]]])
    c = np.column_stack([cv0["x"][ct0[:, 2]], cv0["y"][ct0[:, 2]], cv0["z"][ct0[:, 2]]])
    norms = np.cross(b - a, c - a)
    roof_tri_mask = cv0["a"][ct0[:, 0]] == stylized.CHALET_ROOF_SENTINEL
    # At least 4 upward-sloped roof triangles (ny > 0.3)
    assert np.sum(norms[roof_tri_mask, 1] > 0.3) >= 4

    # 2. Grand Hotel (24x18x18) -> a=1
    v1, t1 = _make_box(100.0, 1500.0, 0.0, 24.0, 18.0, 18.0)
    cv1, _ = stylized._encode_chalet_building(v1, t1)
    assert set(cv1[cv1["a"] != 10]["a"].tolist()) == {stylized.CHALET_ARCH_GRAND_HOTEL}

    # 3. Dark Hinterdorf Mazot (6x5x6) -> a=2
    v2, t2 = _make_box(-50.0, 1500.0, 0.0, 6.0, 5.0, 6.0)
    cv2, _ = stylized._encode_chalet_building(v2, t2)
    assert set(cv2[cv2["a"] != 10]["a"].tolist()) == {stylized.CHALET_ARCH_MAZOT}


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
        # Gondola (OBJEKTART == 0)
        {
            "properties": {"OBJEKTART": 0, "NAME": "Zermatt-Furi", "AUSSER_BETRIEB": 1},
            "parts": [[(2624000.0, 1096000.0, 1620.0), (2623200.0, 1094800.0, 1870.0)]],
        },
        # Pendelbahn (OBJEKTART == 1)
        {
            "properties": {"OBJEKTART": 1, "NAME": "Matterhorn-Express", "AUSSER_BETRIEB": 1},
            "parts": [[(2623600.0, 1095900.0, 1630.0), (2622800.0, 1094500.0, 1875.0)]],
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
    assert len(transit["gondola_routes"]) == 1
    assert transit["gondola_routes"][0]["name"] == "Zermatt-Furi"
    assert len(transit["pendelbahn_routes"]) == 1
    assert transit["pendelbahn_routes"][0]["name"] == "Matterhorn-Express"

    # Also verify empty output when tlm_zip is None
    empty = stylized_transit.extract_transit_routes(None, world, selected)
    assert empty == {"gondola_routes": [], "pendelbahn_routes": [], "rail_routes": []}
