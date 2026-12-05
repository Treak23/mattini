"""Offline tests for `mattini.osm_pistes` and `scripts/update_transit_and_pistes.py`."""

from __future__ import annotations

import hashlib
import json
import sys
from pathlib import Path
from typing import Self

import numpy as np
import pytest
import rasterio.warp
from PIL import Image

from mattini import boundaries, osm_pistes, stylized
from mattini.world import World, parse_world

SCRIPTS_DIR = Path(__file__).resolve().parents[1] / "scripts"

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


def _lv95_to_wgs84(pts_en: list[tuple[float, float]]) -> list[tuple[float, float]]:
    lons, lats = rasterio.warp.transform(
        "EPSG:2056",
        "EPSG:4326",
        [p[0] for p in pts_en],
        [p[1] for p in pts_en],
    )
    return list(zip(lons, lats, strict=True))


def _make_synthetic_overpass(ways_spec: list[tuple[int, dict, list[tuple[float, float]]]]) -> dict:
    elements: list[dict] = []
    next_nid = 1000
    for way_id, tags, pts_en in ways_spec:
        node_ids: list[int] = []
        for lon, lat in _lv95_to_wgs84(pts_en):
            nid = next_nid
            next_nid += 1
            elements.append({"type": "node", "id": nid, "lon": lon, "lat": lat})
            node_ids.append(nid)
        elements.append({"type": "way", "id": way_id, "nodes": node_ids, "tags": tags})
    return {"version": 0.6, "elements": elements}


def _make_two_tile_source(tmp_path: Path) -> tuple[Path, Path, World, str]:
    raw_world = (json.dumps(_TEST_WORLD_JSON, indent=2) + "\n").encode("utf-8")
    w_path = tmp_path / "world.json"
    w_path.write_bytes(raw_world)
    world = parse_world(raw_world, w_path)
    w_sha = _sha(raw_world)

    src = tmp_path / "source"
    for sub in ("terrain", "surfaces", "buildings", "bridges", "infrastructure", "trees"):
        (src / sub).mkdir(parents=True, exist_ok=True)

    # 2621-1095: gentle 5 m valley tile (~1700 m)
    e_val = 2621000.0 + np.arange(2001, dtype=np.float64) * 0.5
    n_val = 1096000.0 - np.arange(2001, dtype=np.float64) * 0.5
    ev, _nv = np.meshgrid(e_val, n_val)
    h_val = (1700.0 + 0.08 * (ev - 2621000.0)).astype(np.float32)

    # 2620-1095: gentle east half + very steep cliff (slope > 2.5 -> ny < 0.4) west of e=2620400
    e_out = 2620000.0 + np.arange(501, dtype=np.float64) * 2.0
    n_out = 1096000.0 - np.arange(501, dtype=np.float64) * 2.0
    eo, _no = np.meshgrid(e_out, n_out)
    h_out = (1700.0 + 2.6 * np.maximum(0.0, 2620450.0 - eo)).astype(np.float32)

    for tile, arr, spacing in (("2621-1095", h_val, 0.5), ("2620-1095", h_out, 2.0)):
        raw_f32 = arr.astype("<f4").tobytes()
        (src / "terrain" / f"{tile}.f32").write_bytes(raw_f32)
        e_km, n_km = (int(p) for p in tile.split("-"))
        side = arr.shape[0]
        (src / "terrain" / f"{tile}.json").write_text(
            json.dumps(
                {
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
            ),
            encoding="utf-8",
        )
        grid = np.zeros((500, 500), dtype=np.uint8)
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

    assert "2621-1095" in boundaries.VALLEY_FLOOR_TILES
    return w_path, src, world, w_sha


def test_difficulty_classification():
    assert osm_pistes.classify_piste_difficulty({"piste:difficulty": "novice"}) == 0
    assert osm_pistes.classify_piste_difficulty({"piste:difficulty": "easy"}) == 0
    assert osm_pistes.classify_piste_difficulty({"piste:difficulty": "intermediate"}) == 1
    assert osm_pistes.classify_piste_difficulty({"piste:difficulty": "advanced"}) == 2
    assert osm_pistes.classify_piste_difficulty({"piste:difficulty": "expert"}) == 2
    assert osm_pistes.classify_piste_difficulty({"piste:difficulty": "freeride"}) == 3
    assert osm_pistes.classify_piste_difficulty({"colour": "blue"}) == 0
    assert osm_pistes.classify_piste_difficulty({"colour": "black"}) == 2
    assert osm_pistes.classify_piste_difficulty({}) == 1


def test_build_pistes_ribbons_cliff_filter_markers_and_attribution(tmp_path: Path):
    """Pistes extrude 24-byte ribbons, skip ny < 0.58 cliffs, emit 16-byte poles, and set OSM attribution."""
    w_path, src, _world, _ = _make_two_tile_source(tmp_path)
    overpass = _make_synthetic_overpass(
        [
            # Easy (0, blue, 26 m) gentle run on 2621-1095 (300 m long -> 3+ poles)
            (
                101,
                {"piste:type": "downhill", "piste:difficulty": "easy", "name": "Findeln Blue"},
                [(2621200.0, 1095300.0), (2621500.0, 1095300.0)],
            ),
            # Intermediate (1, red, 22 m) crossing from gentle 2620-1095 east onto steep west cliff (ny < 0.58)
            (
                102,
                {"piste:type": "downhill", "piste:difficulty": "intermediate", "name": "Cliff Traverse"},
                [(2620800.0, 1095600.0), (2620100.0, 1095600.0)],
            ),
            # Advanced (2, black, 18 m) & Freeride (3, yellow, 16 m)
            (
                103,
                {"piste:type": "downhill", "piste:difficulty": "advanced", "name": "Matterhorn Black"},
                [(2621200.0, 1095700.0), (2621400.0, 1095700.0)],
            ),
            (
                104,
                {"piste:type": "downhill", "piste:difficulty": "freeride", "name": "Stockhorn Yellow"},
                [(2621200.0, 1095850.0), (2621400.0, 1095850.0)],
            ),
        ]
    )
    pistes_json = tmp_path / "zermatt_downhill.json"
    pistes_json.write_text(json.dumps(overpass), encoding="utf-8")

    out = tmp_path / "out"
    stylized.build_stylized(
        world_path=w_path,
        source_root=src,
        surroundings_dir=None,
        out_dir=out,
        workers=1,
        tlm_zip=None,
        osm_pistes_path=pistes_json,
    )
    manifest = json.loads((out / "manifest.json").read_text(encoding="utf-8"))
    assert manifest["attribution"] == "© swisstopo · © OpenStreetMap contributors"

    p_block = manifest["pistes"]
    assert p_block["format"] == osm_pistes.PISTE_MESH_FORMAT
    assert len(p_block["chunks"]) == 1
    c_meta = p_block["chunks"][0]
    assert c_meta["region"] == "r_2620_1095"
    p_raw = (out / c_meta["file"]).read_bytes()
    assert _sha(p_raw) == c_meta["sha256"]
    vc, tc = c_meta["vertices"], c_meta["triangles"]
    assert len(p_raw) == vc * 24 + tc * 12

    verts = np.frombuffer(p_raw[: vc * 24], dtype=osm_pistes.PISTE_VERTEX_DTYPE)
    tris = np.frombuffer(p_raw[vc * 24 :], dtype="<u4").reshape(tc, 3)

    # All 4 difficulty classes present with exact RGB signatures
    assert set(verts["a"].tolist()) == {0, 1, 2, 3}
    easy_v = verts[verts["a"] == 0]
    assert set(zip(easy_v["r"].tolist(), easy_v["g"].tolist(), easy_v["b"].tolist())) == {
        (40, 120, 235)
    }
    assert set(np.round(easy_v["u_edge"], 3).tolist()) == {-1.0, 0.0, 1.0}

    # Verify upward CCW triangle winding (+Y normal)
    va = np.column_stack([verts["x"][tris[:, 0]], verts["y"][tris[:, 0]], verts["z"][tris[:, 0]]])
    vb = np.column_stack([verts["x"][tris[:, 1]], verts["y"][tris[:, 1]], verts["z"][tris[:, 1]]])
    vc_p = np.column_stack([verts["x"][tris[:, 2]], verts["y"][tris[:, 2]], verts["z"][tris[:, 2]]])
    assert np.all(np.cross(vb - va, vc_p - va)[:, 1] > 0.0)

    # Steep west cliff (< 2620450 -> local x < -2550) must be completely skipped!
    assert float(verts["x"].min()) >= -2565.0

    # Markers (16-byte <4f)
    m_meta = manifest["piste_markers"]
    assert m_meta["format"] == osm_pistes.PISTE_MARKERS_FORMAT
    assert m_meta["count"] >= 6
    m_raw = (out / m_meta["file"]).read_bytes()
    assert _sha(m_raw) == m_meta["sha256"]
    assert len(m_raw) == m_meta["count"] * 16
    m_arr = np.frombuffer(m_raw, dtype=osm_pistes.PISTE_MARKER_DTYPE)
    assert set(m_arr["difficulty"].tolist()).issubset({0.0, 1.0, 2.0, 3.0})

    # Moving map polylines
    names = {pl["name"]: pl for pl in p_block["map_polylines"]}
    assert set(names) == {"Findeln Blue", "Cliff Traverse", "Matterhorn Black", "Stockhorn Yellow"}
    assert names["Findeln Blue"]["difficulty"] == 0
    assert len(names["Findeln Blue"]["points"]) >= 2


def test_incremental_updater_and_offline_cache(tmp_path: Path, monkeypatch: pytest.MonkeyPatch):
    """`update_transit_and_pistes.py` updates manifest & piste bins using collision grids fast."""
    if str(SCRIPTS_DIR) not in sys.path:
        sys.path.insert(0, str(SCRIPTS_DIR))
    import update_transit_and_pistes

    w_path, src, _world, _ = _make_two_tile_source(tmp_path)
    out = tmp_path / "generated"
    stylized.build_stylized(
        world_path=w_path,
        source_root=src,
        surroundings_dir=None,
        out_dir=out,
        workers=1,
        tlm_zip=None,
        osm_pistes_path=None,
    )
    baseline = json.loads((out / "manifest.json").read_text(encoding="utf-8"))
    assert baseline["attribution"] == "© swisstopo"
    assert "pistes" not in baseline

    overpass = _make_synthetic_overpass(
        [
            (
                201,
                {"piste:type": "downhill", "piste:difficulty": "red", "name": "Gornergrat Run"},
                [(2621200.0, 1095400.0), (2621550.0, 1095400.0)],
            )
        ]
    )
    cache_path = tmp_path / "cache" / "zermatt_downhill.json"
    cache_path.parent.mkdir(parents=True, exist_ok=True)
    cache_path.write_text(json.dumps(overpass), encoding="utf-8")

    # Ensure no network calls happen when cache exists
    def _no_network(*_args, **_kwargs):
        raise AssertionError("network must not be touched when cache exists")

    monkeypatch.setattr("urllib.request.urlopen", _no_network)
    updated = update_transit_and_pistes.update_generated_assets(
        generated_dir=out,
        tlm_zip=None,
        cache_path=cache_path,
        world_path=w_path,
        source_root=None,
    )
    assert updated["attribution"] == "© swisstopo · © OpenStreetMap contributors"
    assert updated["pistes"]["format"] == osm_pistes.PISTE_MESH_FORMAT
    assert len(updated["pistes"]["chunks"]) == 1
    assert updated["piste_markers"]["count"] >= 3
    assert set(updated["transit"].keys()) == {
        "chairlift_routes",
        "gondola_routes",
        "pendelbahn_routes",
        "rail_routes",
        "tricable_3s_routes",
    }


def test_fetch_overpass_fallback_and_cache(tmp_path: Path, monkeypatch: pytest.MonkeyPatch):
    """`fetch_overpass_pistes` falls back on HTTP error, caches JSON, and reads cache offline."""
    payload = _make_synthetic_overpass(
        [
            (
                301,
                {"piste:type": "downhill", "piste:difficulty": "easy", "name": "Mirror Run"},
                [(2621200.0, 1095300.0), (2621300.0, 1095300.0)],
            )
        ]
    )
    calls: list[str] = []

    class _FakeResp:
        def __init__(self, raw: bytes) -> None:
            self._raw = raw

        def read(self) -> bytes:
            return self._raw

        def __enter__(self) -> Self:
            return self

        def __exit__(self, *_exc) -> None:
            return None

    def _fake_urlopen(req, timeout=0):
        del timeout
        calls.append(req.full_url)
        if len(calls) == 1:
            raise OSError("502 Bad Gateway")
        return _FakeResp(json.dumps(payload).encode("utf-8"))

    monkeypatch.setattr("urllib.request.urlopen", _fake_urlopen)
    cache_path = tmp_path / "osm" / "zermatt_downhill.json"
    res = osm_pistes.fetch_overpass_pistes(
        cache_path,
        endpoints=("https://primary.example/api", "https://fallback.example/api"),
    )
    assert calls == ["https://primary.example/api", "https://fallback.example/api"]
    assert len(res["elements"]) == len(payload["elements"])
    assert cache_path.is_file()

    # Second call uses cache without touching urlopen
    monkeypatch.setattr(
        "urllib.request.urlopen",
        lambda *_a, **_kw: (_ for _ in ()).throw(AssertionError("should read cache")),
    )
    cached = osm_pistes.fetch_overpass_pistes(cache_path)
    assert cached == res
