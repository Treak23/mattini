"""Tests for `mattini.source_buildings` (per-1 km-tile building meshes and sidecars)."""

from __future__ import annotations

import hashlib
import json
import struct
from pathlib import Path

import numpy as np
import pytest
from synthetic_sheets import raw_folder, sheet_zip

from mattini import buildings
from mattini.buildings import BuildingsError, build_chunks, read_sheet
from mattini.datasets import load_datasets
from mattini.lock import entry_sha256
from mattini.sheets import sheets_near
from mattini.source_buildings import build_source_buildings, read_source_tile, tile_box
from mattini.world import load_world

REPO = Path(__file__).resolve().parents[2]
WORLD_PATH = REPO / "config" / "world.json"
DATASETS_PATH = REPO / "config" / "datasets.json"
SAMPLE_ZIP = (
    REPO
    / "tests"
    / "shared"
    / "buildings_sample"
    / "swissbuildings3d_3_0_2020_1328-33_2056_5728.gdb.zip"
)
FIXTURE_DIR = REPO / "tests" / "shared" / "buildings_fixture"


def _tetra(
    uuid: str,
    e: float,
    n: float,
    h: float = 1500.0,
    size: float = 4.0,
    *,
    negative: bool = True,
    objektart: str = "Gebaeude Einzelhaus",
) -> dict:
    o, x, y, z = (e, n, h), (e + size, n, h), (e, n + size, h), (e, n, h + size)
    outward = [(o, y, x), (o, x, z), (o, z, y), (x, y, z)]
    triangles = [(a, c, b) for a, b, c in outward] if negative else outward
    return {"uuid": uuid, "objektart": objektart, "triangles": triangles}


def _json_sheet(features: list[dict]) -> bytes:
    return json.dumps({"features": features}, sort_keys=True).encode("utf-8")


def _patch_json_reader(monkeypatch: pytest.MonkeyPatch) -> list[str]:
    read_calls: list[str] = []

    def fake_read_sheet(data: bytes, sheet: str) -> list[dict]:
        read_calls.append(sheet)
        payload = json.loads(data.decode("utf-8"))
        return [
            {
                "uuid": feat["uuid"],
                "objektart": feat["objektart"],
                "triangles": [tuple(tuple(pt) for pt in tri) for tri in feat["triangles"]],
            }
            for feat in payload["features"]
        ]

    monkeypatch.setattr(buildings, "read_sheet", fake_read_sheet)
    return read_calls


def _write_world(path: Path, data: dict) -> Path:
    path.write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")
    return path


def _slice_chunk_from_source(
    source_root: Path, tiles: list[str], area_box: tuple[float, float, float, float]
) -> dict[str, bytes]:
    """Derive area chunks from per-tile source meshes/sidecars using `centre_lv95` and ranges."""
    e_min, e_max, n_min, n_max = area_box
    derived: dict[str, bytes] = {}
    for tile in sorted(tiles):
        sidecar, bin_bytes = read_source_tile(source_root, tile)
        v_arr = np.frombuffer(bin_bytes, dtype="<f4", count=3 * sidecar["vertex_count"]).reshape(
            -1, 3
        )
        f_offset = 12 * sidecar["vertex_count"]
        f_arr = np.frombuffer(
            bin_bytes, dtype="<u4", count=3 * sidecar["triangle_count"], offset=f_offset
        ).reshape(-1, 3)

        verts_out: list[np.ndarray] = []
        faces_out: list[np.ndarray] = []
        next_vertex = 0
        for b in sidecar["buildings"]:
            ce = b["centre_lv95"]["e"]
            cn = b["centre_lv95"]["n"]
            if not (e_min <= ce < e_max and n_min <= cn < n_max):
                continue
            vs, vc = b["vertex_start"], b["vertex_count"]
            fs, fc = b["face_start"], b["face_count"]
            verts_out.append(v_arr[vs : vs + vc])
            faces_out.append(f_arr[fs : fs + fc] - vs + next_vertex)
            next_vertex += vc
        if verts_out:
            derived[tile] = (
                np.concatenate(verts_out).astype("<f4").tobytes()
                + np.concatenate(faces_out).astype("<u4").tobytes()
            )
    return derived


def test_real_sample_builds_matching_chunks_and_sidecars(tmp_path):
    world = load_world(WORLD_PATH)
    datasets = load_datasets(DATASETS_PATH)
    sample_bytes = SAMPLE_ZIP.read_bytes()
    tiles = ["2620-1099", "2621-1099", "2622-1098", "2622-1100"]

    all_needed = sorted({s for t in tiles for s in sheets_near(tile_box(t))})
    absent = [s for s in all_needed if s != "1328-33"]
    lock = raw_folder(tmp_path / "raw", datasets, {"1328-33": sample_bytes})
    lock["datasets"]["swissbuildings3d"]["absent"] = absent

    source_root = tmp_path / "source"
    sidecars = build_source_buildings(
        world, datasets, lock, tiles, tmp_path / "raw", source_root, workers=1
    )
    assert [s["tile"] for s in sidecars] == sorted(tiles)

    expected_world_sha = hashlib.sha256(WORLD_PATH.read_bytes()).hexdigest()
    expected_entry_sha = entry_sha256(lock["datasets"]["swissbuildings3d"])

    # Build reference chunks via buildings.build_chunks on a 1 km-aligned box covering the tiles.
    box_world_data = json.loads(WORLD_PATH.read_text(encoding="utf-8"))
    box_world_data["areas"]["sample_box"] = {
        "e_min": 2620000.0,
        "e_max": 2623000.0,
        "n_min": 1098000.0,
        "n_max": 1101000.0,
    }
    box_world = load_world(_write_world(tmp_path / "box_world.json", box_world_data))
    ref_chunks = {
        c["tile"]: c
        for c in build_chunks(read_sheet(sample_bytes, "1328-33"), box_world, "sample_box")
    }

    expected_counts = {
        "2620-1099": (1, 128, "{5DBC090C-8375-428D-AA75-3EB575FE5F00}"),
        "2621-1099": (0, 0, None),
        "2622-1098": (1, 112, "{B1DC7692-3FBD-4ADF-AEB5-1319B8B50BD2}"),
        "2622-1100": (1, 84, "{EEC39B2D-5F82-4738-8D83-6301D695D3F6}"),
    }

    for sidecar in sidecars:
        tile = sidecar["tile"]
        loaded_sidecar, bin_bytes = read_source_tile(source_root, tile)
        assert loaded_sidecar == sidecar
        assert sidecar["world_sha256"] == expected_world_sha
        assert sidecar["entry_sha256"] == expected_entry_sha
        assert sidecar["sha256"] == hashlib.sha256(bin_bytes).hexdigest()
        assert sidecar["sheets"] == ["1328-33"]
        assert sidecar["absent_sheets"] == sorted(
            s for s in sheets_near(tile_box(tile)) if s != "1328-33"
        )

        b_count, t_count, uuid = expected_counts[tile]
        assert sidecar["building_count"] == b_count
        assert sidecar["triangle_count"] == t_count
        if b_count == 0:
            assert bin_bytes == b""
            assert sidecar["vertex_count"] == 0
            assert sidecar["buildings"] == []
        else:
            assert bin_bytes == ref_chunks[tile]["data"]
            assert sidecar["vertex_count"] == ref_chunks[tile]["vertices"]
            assert len(sidecar["buildings"]) == 1
            b = sidecar["buildings"][0]
            assert b["uuid"] == uuid
            assert b["objektart"] == "Gebaeude Einzelhaus"
            assert b["vertex_start"] == 0
            assert b["vertex_count"] == ref_chunks[tile]["vertices"]
            assert b["face_start"] == 0
            assert b["face_count"] == t_count
            assert b["bounds_lv95"]["e_min"] <= b["centre_lv95"]["e"] <= b["bounds_lv95"]["e_max"]
            assert b["bounds_lv95"]["n_min"] <= b["centre_lv95"]["n"] <= b["bounds_lv95"]["n_max"]


def test_multiprocess_workers_and_tile_order_determinism(tmp_path):
    world = load_world(WORLD_PATH)
    datasets = load_datasets(DATASETS_PATH)
    tiles = ["2622-1100", "2620-1099", "2622-1098"]
    all_needed = sorted({s for t in tiles for s in sheets_near(tile_box(t))})

    # Real sample on 1328-33 + synthetic FileGDBs on 1327-44 (0 features) and 1348-11 (outside tiles).
    (tmp_path / "gdb_empty").mkdir()
    (tmp_path / "gdb_out").mkdir()
    empty_gdb = sheet_zip(tmp_path / "gdb_empty", [], gdb="empty.gdb")
    outside_tri = [
        (
            (2622100.0, 1096100.0, 1600.0),
            (2622110.0, 1096100.0, 1600.0),
            (2622105.0, 1096110.0, 1600.0),
        )
    ]
    outside_gdb = sheet_zip(
        tmp_path / "gdb_out",
        [{"uuid": "{OUTSIDE-2622-1096}", "objektart": "x", "triangles": outside_tri}],
        gdb="outside.gdb",
    )
    present_sheets = {
        "1327-44": empty_gdb,
        "1328-33": SAMPLE_ZIP.read_bytes(),
        "1348-11": outside_gdb,
    }
    lock = raw_folder(tmp_path / "raw", datasets, present_sheets)
    lock["datasets"]["swissbuildings3d"]["absent"] = [
        s for s in all_needed if s not in present_sheets
    ]

    build_source_buildings(
        world, datasets, lock, tiles, tmp_path / "raw", tmp_path / "src_seq", workers=1
    )
    build_source_buildings(
        world,
        datasets,
        lock,
        list(reversed(tiles)),
        tmp_path / "raw",
        tmp_path / "src_mp",
        workers=2,
    )

    for tile in tiles:
        for suffix in (".bin", ".json"):
            seq_bytes = (tmp_path / "src_seq" / "buildings" / f"{tile}{suffix}").read_bytes()
            mp_bytes = (tmp_path / "src_mp" / "buildings" / f"{tile}{suffix}").read_bytes()
            assert seq_bytes == mp_bytes


def test_fixture_parity_and_derive_slicing(tmp_path, monkeypatch):
    _patch_json_reader(monkeypatch)
    datasets = load_datasets(FIXTURE_DIR / "datasets.json")
    world = load_world(FIXTURE_DIR / "world.json")
    source_bytes = (FIXTURE_DIR / "source.json").read_bytes()

    tiles = ["2650-1149", "2650-1150", "2651-1149", "2651-1150"]
    all_needed = sorted({s for t in tiles for s in sheets_near(tile_box(t))})
    lock = raw_folder(tmp_path / "raw", datasets, {"1249-42": source_bytes})
    lock["datasets"]["swissbuildings3d"]["absent"] = [s for s in all_needed if s != "1249-42"]

    source_root = tmp_path / "source"
    build_source_buildings(world, datasets, lock, tiles, tmp_path / "raw", source_root, workers=1)

    # 2650-1149 has no buildings outside `fixture`'s box, so it matches byte-for-byte directly.
    assert (source_root / "buildings" / "2650-1149.bin").read_bytes() == (
        FIXTURE_DIR / "generated" / "buildings" / "2650-1149.bin"
    ).read_bytes()

    # Filtering by centre_lv95 and slicing vertex/face ranges reproduces all fixture chunks.
    derived = _slice_chunk_from_source(source_root, tiles, world.area("fixture"))
    assert sorted(derived) == ["2650-1149", "2650-1150", "2651-1150"]
    for tile, data in derived.items():
        assert data == (FIXTURE_DIR / "generated" / "buildings" / f"{tile}.bin").read_bytes()

    # For a 1 km-aligned area, every tile's .bin matches buildings.build_chunks directly.
    aligned_data = json.loads((FIXTURE_DIR / "world.json").read_text(encoding="utf-8"))
    aligned_data["areas"]["aligned"] = {
        "e_min": 2650000.0,
        "e_max": 2652000.0,
        "n_min": 1149000.0,
        "n_max": 1151000.0,
    }
    aligned_world = load_world(_write_world(tmp_path / "aligned_world.json", aligned_data))
    features = json.loads(source_bytes)["features"]
    parsed = [
        {
            "uuid": f["uuid"],
            "objektart": f["objektart"],
            "triangles": [tuple(tuple(pt) for pt in tri) for tri in f["triangles"]],
        }
        for f in features
    ]
    ref = {c["tile"]: c["data"] for c in build_chunks(parsed, aligned_world, "aligned")}
    for tile in tiles:
        assert (source_root / "buildings" / f"{tile}.bin").read_bytes() == ref[tile]


def test_cross_sheet_overhang_tile_boundaries_and_deduplication(tmp_path, monkeypatch):
    _patch_json_reader(monkeypatch)
    datasets = load_datasets(DATASETS_PATH)
    world = load_world(WORLD_PATH)

    # 1348-11 covers N 1095000..1098000; 1328-33 covers N 1098000..1101000.
    # Place an overhanging building stored in 1348-11 whose centroid is at N=1098001 (tile 2622-1098),
    # a boundary building at exact E=2623000.0, N=1098000.0 (tile 2623-1098),
    # and another building in 1328-33 at N=1098500 (tile 2622-1098).
    overhang = _tetra("{OVERHANG}", e=2622500.0, n=1097999.0, size=4.0)  # centre N=1098001.0
    boundary = _tetra(
        "{BOUNDARY}", e=2622998.0, n=1097998.0, size=4.0
    )  # centre (2623000.0, 1098000.0)
    interior = _tetra("{INTERIOR}", e=2622200.0, n=1098200.0, size=4.0)

    tiles = ["2622-1097", "2622-1098", "2623-1098"]
    all_needed = sorted({s for t in tiles for s in sheets_near(tile_box(t))})
    sheets = {
        "1348-11": _json_sheet([overhang, boundary]),
        "1328-33": _json_sheet([interior]),
    }
    lock = raw_folder(tmp_path / "raw", datasets, sheets)
    lock["datasets"]["swissbuildings3d"]["absent"] = [s for s in all_needed if s not in sheets]

    source_root = tmp_path / "source"
    sidecars = {
        s["tile"]: s
        for s in build_source_buildings(
            world, datasets, lock, tiles, tmp_path / "raw", source_root, workers=1
        )
    }
    assert sidecars["2622-1097"]["building_count"] == 0
    assert [b["uuid"] for b in sidecars["2622-1098"]["buildings"]] == ["{INTERIOR}", "{OVERHANG}"]
    assert [b["uuid"] for b in sidecars["2623-1098"]["buildings"]] == ["{BOUNDARY}"]


def test_duplicate_uuid_across_sheets_is_refused_without_writing(tmp_path, monkeypatch):
    _patch_json_reader(monkeypatch)
    datasets = load_datasets(DATASETS_PATH)
    world = load_world(WORLD_PATH)

    dup = _tetra("{DUP}", e=2622500.0, n=1098200.0)
    outside_dup = _tetra("{OUT-DUP}", e=2620500.0, n=1096500.0)
    tiles = ["2622-1098"]
    all_needed = sorted(sheets_near(tile_box("2622-1098")))
    sheets = {
        "1328-33": _json_sheet([dup, outside_dup]),
        "1348-11": _json_sheet([dup, outside_dup]),
    }
    lock = raw_folder(tmp_path / "raw", datasets, sheets)
    lock["datasets"]["swissbuildings3d"]["absent"] = [s for s in all_needed if s not in sheets]

    source_root = tmp_path / "source"
    with pytest.raises(BuildingsError, match=r"\{DUP\}"):
        build_source_buildings(
            world, datasets, lock, tiles, tmp_path / "raw", source_root, workers=1
        )
    assert not source_root.exists()

    # Duplicate UUID strictly outside requested tiles does not fail.
    sheets["1348-11"] = _json_sheet([outside_dup])
    lock_ok = raw_folder(tmp_path / "raw_ok", datasets, sheets)
    lock_ok["datasets"]["swissbuildings3d"]["absent"] = [s for s in all_needed if s not in sheets]
    (sidecar,) = build_source_buildings(
        world, datasets, lock_ok, tiles, tmp_path / "raw_ok", source_root, workers=1
    )
    assert [b["uuid"] for b in sidecar["buildings"]] == ["{DUP}"]


def test_all_absent_sheets_writes_deterministic_empty_chunks_without_raw_files(tmp_path):
    datasets = load_datasets(DATASETS_PATH)
    world = load_world(WORLD_PATH)
    tiles = ["2615-1085", "2616-1085"]
    all_absent = sorted({s for t in tiles for s in sheets_near(tile_box(t))})
    lock = {
        "schema": 1,
        "datasets": {
            "swissbuildings3d": {
                "collection": datasets["swissbuildings3d"]["collection"],
                "edition": datasets["swissbuildings3d"]["edition"],
                "sheets": {},
                "absent": all_absent,
            }
        },
    }

    source_root = tmp_path / "source"
    sidecars = build_source_buildings(
        world, datasets, lock, tiles, tmp_path / "missing_raw", source_root, workers=2
    )
    assert len(sidecars) == 2
    for sidecar in sidecars:
        assert sidecar["building_count"] == 0
        assert sidecar["vertex_count"] == 0
        assert sidecar["triangle_count"] == 0
        assert sidecar["buildings"] == []
        assert sidecar["sheets"] == []
        assert sidecar["absent_sheets"] == sorted(sheets_near(tile_box(sidecar["tile"])))
        assert sidecar["sha256"] == hashlib.sha256(b"").hexdigest()
        assert (source_root / sidecar["file"]).read_bytes() == b""


def test_height_offset_and_rotated_axes_follow_world_config(tmp_path, monkeypatch):
    _patch_json_reader(monkeypatch)
    datasets = load_datasets(DATASETS_PATH)
    world_data = json.loads(WORLD_PATH.read_text(encoding="utf-8"))
    world_data["origin_lv95"] = {"e": 2622000.0, "n": 1098000.0}
    world_data["height_offset_m"] = 1234.5
    world_data["axes"] = {"x": "+n", "y": "+h", "z": "+e"}
    world_path = _write_world(tmp_path / "world.json", world_data)
    world = load_world(world_path)

    e0, n0, h0 = 2622100.25, 1098200.5, 1500.75
    b = _tetra("{ROT}", e=e0, n=n0, h=h0, size=4.0, negative=True)
    needed = sheets_near(tile_box("2622-1098"))
    lock = raw_folder(tmp_path / "raw", datasets, {"1328-33": _json_sheet([b])})
    lock["datasets"]["swissbuildings3d"]["absent"] = [s for s in needed if s != "1328-33"]

    source_root = tmp_path / "source"
    (sidecar,) = build_source_buildings(
        world, datasets, lock, ["2622-1098"], tmp_path / "raw", source_root, workers=1
    )
    assert sidecar["world_sha256"] == hashlib.sha256(world_path.read_bytes()).hexdigest()
    _, bin_bytes = read_source_tile(source_root, "2622-1098")
    v0 = struct.unpack_from("<3f", bin_bytes, 0)
    assert v0 == (
        float(np.float32(n0 - 1098000.0)),
        float(np.float32(h0 - 1234.5)),
        float(np.float32(e0 - 2622000.0)),
    )


def test_reads_only_needed_sheets_and_preserves_other_tiles(tmp_path, monkeypatch):
    read_calls = _patch_json_reader(monkeypatch)
    datasets = load_datasets(DATASETS_PATH)
    world = load_world(WORLD_PATH)

    # 1348-11 is needed only by 2622-1098 (boundary), NOT by 2620-1099.
    b1 = _tetra("{B1}", e=2620500.0, n=1099500.0)
    b2 = _tetra("{B2}", e=2622500.0, n=1098500.0)
    sheets = {"1328-33": _json_sheet([b1, b2]), "1348-11": _json_sheet([])}
    lock = raw_folder(tmp_path / "raw", datasets, sheets)
    needed = sorted({s for t in ("2620-1099", "2622-1098") for s in sheets_near(tile_box(t))})
    lock["datasets"]["swissbuildings3d"]["absent"] = [s for s in needed if s not in sheets]

    source_root = tmp_path / "source"
    build_source_buildings(
        world, datasets, lock, ["2620-1099"], tmp_path / "raw", source_root, workers=1
    )
    assert read_calls == ["1328-33"]
    assert (source_root / "buildings" / "2620-1099.bin").is_file()

    # Running a second tile preserves the first tile's files in <source_root>/buildings/.
    read_calls.clear()
    build_source_buildings(
        world, datasets, lock, ["2622-1098"], tmp_path / "raw", source_root, workers=1
    )
    assert read_calls == ["1328-33", "1348-11"]
    assert (source_root / "buildings" / "2620-1099.bin").is_file()
    assert (source_root / "buildings" / "2622-1098.bin").is_file()


def test_refusals_and_read_source_tile_checks(tmp_path, monkeypatch):
    _patch_json_reader(monkeypatch)
    datasets = load_datasets(DATASETS_PATH)
    world = load_world(WORLD_PATH)
    sheets = {"1328-33": _json_sheet([])}
    lock = raw_folder(tmp_path / "raw", datasets, sheets)
    needed = sheets_near(tile_box("2620-1099"))
    absent = [s for s in needed if s != "1328-33"]
    source_root = tmp_path / "source"

    # Empty tile list returns [].
    lock["datasets"]["swissbuildings3d"]["absent"] = absent
    assert (
        build_source_buildings(world, datasets, lock, [], tmp_path / "raw", source_root, workers=1)
        == []
    )

    # Sheet missing from both `sheets` and `absent` is refused before writing.
    bad_lock = json.loads(json.dumps(lock))
    bad_lock["datasets"]["swissbuildings3d"]["absent"] = absent[:-1]
    with pytest.raises(BuildingsError, match=absent[-1]):
        build_source_buildings(
            world, datasets, bad_lock, ["2620-1099"], tmp_path / "raw", source_root, workers=1
        )
    assert not source_root.exists()

    # Invalid workers / invalid tile id.
    for bad_workers in (0, -1, True, "2"):
        with pytest.raises(BuildingsError, match="workers"):
            build_source_buildings(
                world,
                datasets,
                lock,
                ["2620-1099"],
                tmp_path / "raw",
                source_root,
                workers=bad_workers,
            )
    with pytest.raises(BuildingsError, match="invalid tile id"):
        build_source_buildings(
            world, datasets, lock, ["bad-tile"], tmp_path / "raw", source_root, workers=1
        )

    # Tampered raw file checksum is refused.
    raw_zip = next((tmp_path / "raw" / "swissbuildings3d" / "2020").glob("*.zip"))
    saved = raw_zip.read_bytes()
    raw_zip.write_bytes(b"corrupted")
    with pytest.raises(BuildingsError, match="SHA-256"):
        build_source_buildings(
            world, datasets, lock, ["2620-1099"], tmp_path / "raw", source_root, workers=1
        )
    raw_zip.write_bytes(saved)

    # Missing provenance.json when present sheets are needed is refused.
    prov = tmp_path / "raw" / "swissbuildings3d" / "2020" / "provenance.json"
    prov_bytes = prov.read_bytes()
    prov.unlink()
    with pytest.raises(BuildingsError, match="provenance.json"):
        build_source_buildings(
            world, datasets, lock, ["2620-1099"], tmp_path / "raw", source_root, workers=1
        )
    prov.write_bytes(prov_bytes)

    # Changed world config on disk is refused.
    copied_world_path = _write_world(
        tmp_path / "world.json", json.loads(WORLD_PATH.read_text(encoding="utf-8"))
    )
    copied_world = load_world(copied_world_path)
    mutated = json.loads(copied_world_path.read_text(encoding="utf-8"))
    mutated["height_offset_m"] = 10.0
    _write_world(copied_world_path, mutated)
    with pytest.raises(BuildingsError, match="world config changed"):
        build_source_buildings(
            copied_world, datasets, lock, ["2620-1099"], tmp_path / "raw", source_root, workers=1
        )

    # Valid build then corrupt `.bin` -> read_source_tile refuses.
    build_source_buildings(
        world, datasets, lock, ["2620-1099"], tmp_path / "raw", source_root, workers=1
    )
    (source_root / "buildings" / "2620-1099.bin").write_bytes(b"bad")
    with pytest.raises(BuildingsError, match="expected 0 bytes"):
        read_source_tile(source_root, "2620-1099")
