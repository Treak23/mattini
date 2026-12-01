"""Pinning tests for batch v0.7.0-03: the `alpine` pipeline step (`pipeline/mattini/alpine.py`).

Tests config validation, byte-for-byte reproduction of `tests/shared/alpine_fixture/` and all
vectors in `tests/shared/alpine_vectors.json`, closed 4-sample corner mean (zero 5 m shift),
band-fill colour at native resolution, physical-distance far capture shadows zeroed on absent
cells, refusal ordering (`AlpineError`), `built_alpine_block`, and no area name in
`pipeline/mattini/*.py`.
"""

from __future__ import annotations

import copy
import hashlib
import io
import json
import shutil
import struct
import zipfile
from pathlib import Path

import numpy as np
import pytest
import rasterio
from rasterio.transform import from_origin

from mattini import alpine, download
from mattini.shadows import load_shadows_config
from mattini.surroundings import load_surroundings_config
from mattini.world import REPO, load_world

FIXTURE = REPO / "tests" / "shared" / "alpine_fixture"
VECTORS = json.loads((REPO / "tests" / "shared" / "alpine_vectors.json").read_text("utf-8"))
EXPECTED_BLOCK_KEYS = {
    "area",
    "colour_cell_m",
    "colour_columns",
    "colour_file",
    "colour_format",
    "colour_pixels_sha256",
    "colour_rows",
    "colour_sha256",
    "colour_source",
    "columns",
    "cut_box",
    "file",
    "filled_fraction",
    "format",
    "lv95_box",
    "rows",
    "sha256",
    "shadows_box",
    "shadows_cell_m",
    "shadows_columns",
    "shadows_file",
    "shadows_format",
    "shadows_pixels_sha256",
    "shadows_rows",
    "shadows_sha256",
    "source",
    "spacing_m",
    "sun",
    "world_sha256",
}


def _sha(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _raw_fixture_inputs(tmp_path: Path) -> tuple[Path, dict]:
    """Write the synthetic alpine fixture raw downloads matching `alpine_fixture/datasets.lock.json`."""
    raw = tmp_path / "raw"
    source = json.loads((FIXTURE / "source.json").read_text("utf-8"))
    datasets = json.loads((FIXTURE / "datasets.json").read_text("utf-8"))["datasets"]
    lock = json.loads((FIXTURE / "datasets.lock.json").read_text("utf-8"))

    # swissaltiregio zips
    regio_meta = datasets["swissaltiregio"]
    regio_dir = raw / "swissaltiregio" / regio_meta["edition"]
    regio_dir.mkdir(parents=True)
    regio_entries = []
    for tile_id, info in sorted(source["regio"]["tiles"].items()):
        locked = lock["datasets"]["swissaltiregio"]["tiles"][tile_id]
        buf = io.BytesIO()
        with zipfile.ZipFile(buf, "w", compression=zipfile.ZIP_DEFLATED) as zf:
            zf.writestr(info["member"], info["text"].encode("ascii"))
        # Write the exact locked bytes? The lock sha256 depends on zip metadata if created fresh;
        # so update a local copy of lock if zip bytes differ, or build lock from actual bytes.
        zip_bytes = buf.getvalue()
        (regio_dir / locked["file"]).write_bytes(zip_bytes)
        regio_entries.append(
            {
                "file": locked["file"],
                "sha256": _sha(zip_bytes),
                "size_bytes": len(zip_bytes),
                "tile": tile_id,
            }
        )
    (regio_dir / "provenance.json").write_text(
        json.dumps(
            {
                "attribution": regio_meta["attribution"],
                "collection": regio_meta["collection"],
                "dataset": "swissaltiregio",
                "edition": regio_meta["edition"],
                "resolution_m": regio_meta["resolution_m"],
                "schema": 1,
                "tiles": regio_entries,
            },
            indent=2,
            sort_keys=True,
        )
        + "\n",
        encoding="utf-8",
    )

    # swissimage_far GeoTIFFs sliced from photo.u8
    far_meta = datasets["swissimage_far"]
    far_dir = raw / "swissimage_far" / far_meta["edition"]
    far_dir.mkdir(parents=True)
    p_info = source["photo"]
    p_box = p_info["lv95_box"]
    photo_arr = np.frombuffer((FIXTURE / "photo.u8").read_bytes(), dtype=np.uint8).reshape(
        p_info["rows"], p_info["columns"], 3
    )
    res = far_meta["resolution_m"]
    side = 1000 // res
    far_entries = []
    for tile_id, locked in sorted(lock["datasets"]["swissimage_far"]["tiles"].items()):
        e_km, n_km = (int(x) for x in tile_id.split("-"))
        west, north = e_km * 1000, (n_km + 1) * 1000
        r0 = (int(p_box["n_max"]) - north) // res
        c0 = (west - int(p_box["e_min"])) // res
        tile_rgb = photo_arr[r0 : r0 + side, c0 : c0 + side]
        tif_path = far_dir / locked["file"]
        with rasterio.open(
            tif_path,
            "w",
            driver="GTiff",
            dtype="uint8",
            width=side,
            height=side,
            count=3,
            crs="EPSG:2056",
            transform=from_origin(west, north, res, res),
        ) as ds:
            ds.write(tile_rgb.transpose(2, 0, 1))
        tif_bytes = tif_path.read_bytes()
        far_entries.append(
            {
                "file": locked["file"],
                "sha256": _sha(tif_bytes),
                "size_bytes": len(tif_bytes),
                "tile": tile_id,
            }
        )
    (far_dir / "provenance.json").write_text(
        json.dumps(
            {
                "absent": lock["datasets"]["swissimage_far"]["absent"],
                "attribution": far_meta["attribution"],
                "collection": far_meta["collection"],
                "dataset": "swissimage_far",
                "edition": far_meta["edition"],
                "resolution_m": res,
                "schema": 1,
                "tiles": far_entries,
            },
            indent=2,
            sort_keys=True,
        )
        + "\n",
        encoding="utf-8",
    )

    # Update lock entries & computed_for in memory to match the newly compressed zip/tif bytes
    made_lock = copy.deepcopy(lock)
    for entry in regio_entries:
        made_lock["datasets"]["swissaltiregio"]["tiles"][entry["tile"]]["sha256"] = entry["sha256"]
    for entry in far_entries:
        made_lock["datasets"]["swissimage_far"]["tiles"][entry["tile"]]["sha256"] = entry["sha256"]
    return raw, made_lock


def _recorded_configs(made_lock: dict) -> tuple[dict, dict, dict]:
    alp = alpine.load_alpine_config(FIXTURE / "alpine.json")
    sur = load_surroundings_config(FIXTURE / "surroundings.json")
    shd = load_shadows_config(FIXTURE / "shadows.json")
    world_sha = _sha((FIXTURE / "world.json").read_bytes())

    def canon(obj: object) -> str:
        return _sha(
            json.dumps(obj, sort_keys=True, separators=(",", ":"), ensure_ascii=False).encode()
        )

    regio_sha = canon(made_lock["datasets"]["swissaltiregio"])
    both_sha = canon({k: made_lock["datasets"][k] for k in ("swissaltiregio", "swissimage_far")})
    alp["areas"]["fixture"]["computed_for"] = {
        "inputs_sha256": regio_sha,
        "world_sha256": world_sha,
    }
    alp["areas"]["fixture"]["colour"]["computed_for"] = {
        "inputs_sha256": both_sha,
        "world_sha256": world_sha,
    }
    alp["areas"]["fixture"]["shadows"]["computed_for"] = {
        "inputs_sha256": both_sha,
        "world_sha256": world_sha,
    }
    sur["areas"]["fixture"]["computed_for"] = {
        "inputs_sha256": regio_sha,
        "world_sha256": world_sha,
    }
    return alp, sur, shd


def test_committed_configs_validate():
    cfg = alpine.load_alpine_config()
    assert list(cfg["areas"]) == ["village"]
    alpine.check_alpine_config(cfg)


@pytest.mark.parametrize(
    "mutate",
    [
        lambda d: d.pop("schema"),
        lambda d: d.update(schema=2),
        lambda d: d.update(areas={}),
        lambda d: d["areas"]["village"].pop("margins_m"),
        lambda d: d["areas"]["village"]["margins_m"].update(west=-10),
        lambda d: d["areas"]["village"]["margins_m"].update(east=5),
        lambda d: d["areas"]["village"].pop("shadows"),
        lambda d: d["areas"]["village"]["shadows"].update(cell_m=0),
        lambda d: d["areas"]["village"].pop("colour"),
    ],
    ids=[
        "no-schema",
        "bad-schema",
        "empty-areas",
        "no-margins",
        "negative-margin",
        "non-multiple-margin",
        "no-shadows",
        "zero-shadow-cell",
        "no-colour",
    ],
)
def test_check_alpine_config_refuses_invalid_shapes(mutate):
    data = json.loads((REPO / "config" / "alpine.json").read_text("utf-8"))
    mutate(data)
    with pytest.raises(alpine.AlpineError):
        alpine.check_alpine_config(data, "config/alpine.json")


def test_build_alpine_reproduces_shared_fixture_and_vectors(tmp_path):
    raw, made_lock = _raw_fixture_inputs(tmp_path)
    alp, sur, shd = _recorded_configs(made_lock)
    world = load_world(FIXTURE / "world.json")
    datasets = json.loads((FIXTURE / "datasets.json").read_text("utf-8"))["datasets"]
    out = tmp_path / "generated"

    block = alpine.build_alpine(world, datasets, made_lock, alp, sur, shd, raw, out)
    assert set(block) == EXPECTED_BLOCK_KEYS
    assert len(block) == 29

    # Byte-for-byte match with committed fixture generated assets
    for rel in (
        "alpine/fixture.f32",
        "alpine/fixture_shadows.png",
        "alpine/fixture_shadows.png.import",
        "photo/fixture_alpine.jpg",
        "photo/fixture_alpine.jpg.import",
    ):
        assert (out / rel).read_bytes() == (FIXTURE / "generated" / rel).read_bytes(), rel

    # Check exact vectors from tests/shared/alpine_vectors.json
    f32 = np.frombuffer((out / "alpine" / "fixture.f32").read_bytes(), dtype="<f4").reshape(21, 31)
    assert (out / "alpine" / "fixture.f32").read_bytes()[
        (5 * 31 + 15) * 4 : (5 * 31 + 15) * 4 + 4
    ] == struct.pack("<I", 0x7FC00000)
    for v in VECTORS["vertices"]:
        got = float(f32[v["row"], v["column"]])
        if v["local_y"] is None:
            assert np.isnan(got), v["name"]
        else:
            assert got == pytest.approx(v["local_y"], abs=1e-6), v["name"]
        local = world.to_local(v["e"], v["n"], world.height_offset)
        assert local[0] == pytest.approx(v["local_x"], abs=1e-6), v["name"]
        assert local[2] == pytest.approx(v["local_z"], abs=1e-6), v["name"]

    with rasterio.open(out / "alpine" / "fixture_shadows.png") as ds:
        mask = ds.read(1)
    assert int(np.count_nonzero(mask)) == VECTORS["shadow_count"]
    for sc in VECTORS["shadow_cells"]:
        assert int(mask[sc["row"], sc["column"]]) == sc["value"], sc["name"]

    # built_alpine_block validates the generated output
    world_sha = _sha((FIXTURE / "world.json").read_bytes())
    checked = alpine.built_alpine_block(out, alp, sur, shd, world, world_sha, datasets, made_lock)
    assert checked == block

    # Also validate the committed fixture/generated directory directly against its committed lock
    committed_block = alpine.built_alpine_block(
        FIXTURE / "generated",
        alpine.load_alpine_config(FIXTURE / "alpine.json"),
        load_surroundings_config(FIXTURE / "surroundings.json"),
        load_shadows_config(FIXTURE / "shadows.json"),
        world,
        world_sha,
        datasets,
        FIXTURE / "datasets.lock.json",
    )
    assert committed_block == json.loads(
        (FIXTURE / "generated" / "alpine" / "fixture.json").read_text("utf-8")
    )


def test_build_alpine_refuses_unfitting_lock_and_writes_nothing(tmp_path, monkeypatch):
    raw, made_lock = _raw_fixture_inputs(tmp_path)
    alp, sur, shd = _recorded_configs(made_lock)
    world = load_world(FIXTURE / "world.json")
    datasets = json.loads((FIXTURE / "datasets.json").read_text("utf-8"))["datasets"]
    out = tmp_path / "generated"

    broken_lock = copy.deepcopy(made_lock)
    broken_lock["datasets"].pop("swissimage_far")
    with pytest.raises(alpine.AlpineError) as exc:
        alpine.build_alpine(world, datasets, broken_lock, alp, sur, shd, raw, out)
    assert "python -m mattini lock farphoto" in str(exc.value)
    assert not out.exists()

    # One home for tile rules: monkeypatching download.regio_tiles propagates through lock.fit_problem
    real_tiles = download.regio_tiles
    monkeypatch.setattr(download, "regio_tiles", lambda *a, **k: real_tiles(*a, **k)[:-1])
    with pytest.raises(alpine.AlpineError) as exc2:
        alpine.build_alpine(world, datasets, made_lock, alp, sur, shd, raw, out)
    assert "python -m mattini lock regio" in str(exc2.value)


def test_built_alpine_block_returns_none_when_absent_and_refuses_tampered_files(tmp_path):
    raw, made_lock = _raw_fixture_inputs(tmp_path)
    alp, sur, shd = _recorded_configs(made_lock)
    world = load_world(FIXTURE / "world.json")
    world_sha = _sha((FIXTURE / "world.json").read_bytes())
    datasets = json.loads((FIXTURE / "datasets.json").read_text("utf-8"))["datasets"]

    assert (
        alpine.built_alpine_block(
            tmp_path / "empty", alp, sur, shd, world, world_sha, datasets, made_lock
        )
        is None
    )

    out = tmp_path / "generated"
    alpine.build_alpine(world, datasets, made_lock, alp, sur, shd, raw, out)

    for rel in (
        "alpine/fixture.f32",
        "alpine/fixture_shadows.png",
        "alpine/fixture_shadows.png.import",
        "photo/fixture_alpine.jpg",
        "photo/fixture_alpine.jpg.import",
    ):
        copy_out = tmp_path / f"tamper_{Path(rel).name}"
        shutil.copytree(out, copy_out)
        target = copy_out / rel
        data = target.read_bytes()
        target.write_bytes(data[:-1] + bytes([data[-1] ^ 1]))
        with pytest.raises(alpine.AlpineError):
            alpine.built_alpine_block(
                copy_out, alp, sur, shd, world, world_sha, datasets, made_lock
            )


def test_pipeline_modules_never_name_village():
    offenders = [
        f"{p.relative_to(REPO)}:{n}"
        for p in sorted((REPO / "pipeline" / "mattini").rglob("*.py"))
        for n, line in enumerate(p.read_text(encoding="utf-8").splitlines(), 1)
        if "village" in line.lower()
    ]
    assert offenders == []
