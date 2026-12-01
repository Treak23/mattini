"""Gap tests for brief v0.7.0-03: the `alpine` pipeline step (`pipeline/mattini/alpine.py`).

Closes standing findings and prover vacuous gates while leaving the pinned copy
`pipeline/tests/test_v070_03_alpine.py` byte-identical to `docs/briefs/pinning/v0.7.0-03/`:
- `ALP-1` / `V070-03-W01`: `built_alpine_block` / `inspect_alpine` checks `world_refusal` for
  heights, colour, and shadows before `read_lock(lock)` and before companion-config, world,
  lattice, or datasets checks; `_checked`, `_area_box_on_lattice`, and `_far_config` raise plain
  `AlpineError` without `python -m mattini alpine` on world/config/datasets errors.
- `F1`: Hard Rules 4 & 5 guards (`world.mapping != OWNER_AXES` for rotated and mirrored `World`,
  stale `world.path` reload check, `world_refusal` and `inputs_refusal` across all three
  `computed_for` blocks, and lock fit / shape ordering).
- `F2`: 64-bit `height_offset_m` subtraction (`1250.1`, non-dyadic in float32) against an
  independent `Fraction`-based 64-bit oracle rejecting `(mean - np.float32(offset)).astype("<f4")`.
- Prover vacuous gates: sidecar 29-key + type + JSON validation (Twin 27), `inspect_alpine`
  alias (Twin 28), `build_alpine` expected-value refusals (Twin 29), `_donor_band` fallback and
  negative-height floor banding (Twin 21), `_far_cast_shadow` `threshold_m` (Twin 24),
  `_check_positive_int` bool rejection and `_check_lv95_box` bounds/types (Twin 30, Probe 33),
  `_write_files` `*.part` cleanup confined to `alpine/` and `photo/` (Probe 35), and dynamic
  area name support.

Does NOT prove: real Zermatt swisstopo tile outputs (uses synthetic fixture data); CLI or
manifest wiring (v0.7.0-05); Godot loading or GPU rendering (v0.7.0-06..07).
"""

from __future__ import annotations

import copy
import dataclasses
import hashlib
import io
import json
import zipfile
from fractions import Fraction
from pathlib import Path

import numpy as np
import pytest
import rasterio
from rasterio.transform import from_origin

from mattini import alpine, download
from mattini.lock import shape_problem
from mattini.shadows import load_shadows_config
from mattini.surroundings import NAN_BITS, load_surroundings_config
from mattini.world import REPO, World, load_world

FIXTURE = REPO / "tests" / "shared" / "alpine_fixture"
STEP_CMD = "python -m mattini alpine"
LOCK_REGIO = "python -m mattini lock regio"
LOCK_FAR = "python -m mattini lock farphoto"


def _sha(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _canon(obj: object) -> str:
    return _sha(
        json.dumps(obj, sort_keys=True, separators=(",", ":"), ensure_ascii=False).encode("utf-8")
    )


def _raw_inputs(tmp_path: Path) -> tuple[Path, dict]:
    raw = tmp_path / "raw"
    source = json.loads((FIXTURE / "source.json").read_text("utf-8"))
    datasets = json.loads((FIXTURE / "datasets.json").read_text("utf-8"))["datasets"]
    lock = json.loads((FIXTURE / "datasets.lock.json").read_text("utf-8"))

    regio_meta = datasets["swissaltiregio"]
    regio_dir = raw / "swissaltiregio" / regio_meta["edition"]
    regio_dir.mkdir(parents=True)
    regio_entries = []
    for tile_id, info in sorted(source["regio"]["tiles"].items()):
        locked = lock["datasets"]["swissaltiregio"]["tiles"][tile_id]
        buf = io.BytesIO()
        with zipfile.ZipFile(buf, "w", compression=zipfile.ZIP_DEFLATED) as zf:
            zf.writestr(info["member"], info["text"].encode("ascii"))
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

    made_lock = copy.deepcopy(lock)
    for entry in regio_entries:
        made_lock["datasets"]["swissaltiregio"]["tiles"][entry["tile"]]["sha256"] = entry["sha256"]
    for entry in far_entries:
        made_lock["datasets"]["swissimage_far"]["tiles"][entry["tile"]]["sha256"] = entry["sha256"]
    return raw, made_lock


def _recorded_configs(
    made_lock: dict,
    *,
    world_sha: str | None = None,
    area: str = "fixture",
) -> tuple[dict, dict, dict]:
    alp = alpine.load_alpine_config(FIXTURE / "alpine.json")
    sur = load_surroundings_config(FIXTURE / "surroundings.json")
    shd = load_shadows_config(FIXTURE / "shadows.json")
    if area != "fixture":
        alp["areas"] = {area: alp["areas"].pop("fixture")}
        sur["areas"] = {area: sur["areas"].pop("fixture")}
        shd["areas"] = {area: shd["areas"].pop("fixture")}
    w_sha = world_sha or _sha((FIXTURE / "world.json").read_bytes())
    regio_sha = _canon(made_lock["datasets"]["swissaltiregio"])
    both_sha = _canon({k: made_lock["datasets"][k] for k in ("swissaltiregio", "swissimage_far")})
    alp["areas"][area]["computed_for"] = {"inputs_sha256": regio_sha, "world_sha256": w_sha}
    alp["areas"][area]["colour"]["computed_for"] = {
        "inputs_sha256": both_sha,
        "world_sha256": w_sha,
    }
    alp["areas"][area]["shadows"]["computed_for"] = {
        "inputs_sha256": both_sha,
        "world_sha256": w_sha,
    }
    sur["areas"][area]["computed_for"] = {"inputs_sha256": regio_sha, "world_sha256": w_sha}
    return alp, sur, shd


def _fixture_datasets() -> dict:
    return json.loads((FIXTURE / "datasets.json").read_text("utf-8"))["datasets"]


def _write_world(tmp_path: Path, mutate, name: str = "world.json") -> tuple[World, str]:
    data = json.loads((FIXTURE / "world.json").read_text("utf-8"))
    mutate(data)
    raw = (json.dumps(data, indent=2, sort_keys=True) + "\n").encode("utf-8")
    path = tmp_path / name
    path.write_bytes(raw)
    return load_world(path), _sha(raw)


def _built_fixture(tmp_path: Path) -> dict:
    raw, made_lock = _raw_inputs(tmp_path)
    alp, sur, shd = _recorded_configs(made_lock)
    world_path = FIXTURE / "world.json"
    world = load_world(world_path)
    world_sha = _sha(world_path.read_bytes())
    datasets = _fixture_datasets()
    out = tmp_path / "generated"
    block = alpine.build_alpine(world, datasets, made_lock, alp, sur, shd, raw, out)
    return {
        "raw": raw,
        "lock": made_lock,
        "alp": alp,
        "sur": sur,
        "shd": shd,
        "world": world,
        "world_sha": world_sha,
        "datasets": datasets,
        "out": out,
        "block": block,
    }


# ------------------------------------------------------------------- ALP-1 & V070-03-W01


@pytest.mark.parametrize("part", ["heights", "colour", "shadows"])
def test_built_alpine_block_checks_world_refusal_before_lock_and_config_checks(tmp_path, part):
    """world_refusal runs before read_lock(lock), companion-area, world, lattice, or datasets."""
    ctx = _built_fixture(tmp_path)
    alp = copy.deepcopy(ctx["alp"])
    if part == "heights":
        alp["areas"]["fixture"]["computed_for"]["world_sha256"] = "0" * 64
    else:
        alp["areas"]["fixture"][part]["computed_for"]["world_sha256"] = "0" * 64

    # Even with a missing lock, rotated world, and broken datasets, world_refusal fires first.
    bad_world, _ = _write_world(
        tmp_path, lambda d: d["axes"].update({"x": "+n", "y": "+h", "z": "+e"})
    )
    bad_sur = copy.deepcopy(ctx["sur"])
    bad_sur["areas"] = {"other": bad_sur["areas"].pop("fixture")}
    with pytest.raises(alpine.AlpineError) as exc:
        alpine.built_alpine_block(
            ctx["out"],
            alp,
            bad_sur,
            ctx["shd"],
            bad_world,
            ctx["world_sha"],
            {},
            tmp_path / "missing_lock.json",
        )
    msg = str(exc.value)
    assert f"({part})" in msg
    assert "config/alpine.json" in msg
    assert "design recomputes" in msg
    assert STEP_CMD not in msg


def test_world_companion_and_datasets_errors_never_name_rebuild_command(tmp_path):
    """When world_sha256 matches, world/companion/lattice/datasets errors raise plain AlpineError."""
    ctx = _built_fixture(tmp_path)

    # Companion config area mismatch (surroundings & shadows)
    bad_sur = copy.deepcopy(ctx["sur"])
    bad_sur["areas"] = {"other": bad_sur["areas"].pop("fixture")}
    bad_shd = copy.deepcopy(ctx["shd"])
    bad_shd["areas"] = {"other": bad_shd["areas"].pop("fixture")}
    for label, sur_cfg, shd_cfg in (
        ("surroundings", bad_sur, ctx["shd"]),
        ("shadows", ctx["sur"], bad_shd),
    ):
        with pytest.raises(alpine.AlpineError) as exc_blk:
            alpine.built_alpine_block(
                ctx["out"],
                ctx["alp"],
                sur_cfg,
                shd_cfg,
                ctx["world"],
                ctx["world_sha"],
                ctx["datasets"],
                ctx["lock"],
            )
        assert STEP_CMD not in str(exc_blk.value), str(exc_blk.value)
        with pytest.raises(alpine.AlpineError) as exc_bld:
            alpine.build_alpine(
                ctx["world"],
                ctx["datasets"],
                ctx["lock"],
                ctx["alp"],
                sur_cfg,
                shd_cfg,
                ctx["raw"],
                tmp_path / f"out_{label}",
            )
        assert STEP_CMD not in str(exc_bld.value), str(exc_bld.value)

    # Non-lattice area edge (e_min shifted off 100 m lattice)
    off_world, off_sha = _write_world(
        tmp_path, lambda d: d["areas"]["fixture"].update(e_min=2616001.0), name="off_world.json"
    )
    alp_off, _, _ = _recorded_configs(ctx["lock"], world_sha=off_sha)
    with pytest.raises(alpine.AlpineError) as exc:
        alpine.built_alpine_block(
            ctx["out"],
            alp_off,
            ctx["sur"],
            ctx["shd"],
            off_world,
            off_sha,
            ctx["datasets"],
            ctx["lock"],
        )
    assert "not a multiple" in str(exc.value)
    assert STEP_CMD not in str(exc.value)

    # Missing area in world.areas
    no_area_world, no_area_sha = _write_world(
        tmp_path,
        lambda d: d["areas"].update({"other": d["areas"].pop("fixture")}),
        name="no_area.json",
    )
    alp_no_area, _, _ = _recorded_configs(ctx["lock"], world_sha=no_area_sha)
    with pytest.raises(alpine.AlpineError) as exc2:
        alpine.built_alpine_block(
            ctx["out"],
            alp_no_area,
            ctx["sur"],
            ctx["shd"],
            no_area_world,
            no_area_sha,
            ctx["datasets"],
            ctx["lock"],
        )
    assert "no area named 'fixture'" in str(exc2.value)
    assert STEP_CMD not in str(exc2.value)


@pytest.mark.parametrize(
    "mutate_ds",
    [
        lambda d: d.clear(),
        lambda d: d.pop("swissaltiregio"),
        lambda d: d.pop("swissimage_far"),
        lambda d: d["swissimage_far"].update(attribution=""),
        lambda d: d["swissimage_far"].update(collection=123),
        lambda d: d["swissimage_far"].update(edition=""),
        lambda d: d["swissimage_far"].update(resolution_m=True),
        lambda d: d["swissimage_far"].update(resolution_m=0),
        lambda d: d["swissimage_far"].update(resolution_m=3),
    ],
    ids=[
        "empty-datasets",
        "no-regio",
        "no-far",
        "far-empty-attr",
        "far-bad-collection",
        "far-empty-edition",
        "far-bool-res",
        "far-zero-res",
        "far-nondivisor-res",
    ],
)
def test_datasets_errors_raise_plain_alpine_error_without_rebuild_command(tmp_path, mutate_ds):
    ctx = _built_fixture(tmp_path)
    ds = copy.deepcopy(ctx["datasets"])
    mutate_ds(ds)
    for call in (
        lambda: alpine.built_alpine_block(
            ctx["out"],
            ctx["alp"],
            ctx["sur"],
            ctx["shd"],
            ctx["world"],
            ctx["world_sha"],
            ds,
            ctx["lock"],
        ),
        lambda: alpine.build_alpine(
            ctx["world"],
            ds,
            ctx["lock"],
            ctx["alp"],
            ctx["sur"],
            ctx["shd"],
            ctx["raw"],
            tmp_path / "out2",
        ),
    ):
        with pytest.raises(alpine.AlpineError) as exc:
            call()
        assert "config/datasets.json" in str(exc.value)
        assert STEP_CMD not in str(exc.value)


# ------------------------------------------------------------------- F1: Hard Rules 4 & 5


def test_rotated_and_mirrored_worlds_are_refused_in_build_and_inspect(tmp_path, monkeypatch):
    ctx = _built_fixture(tmp_path)

    # Rotated proper world (axes != OWNER_AXES) with matching world_sha256
    rot_world, rot_sha = _write_world(
        tmp_path,
        lambda d: d["axes"].update({"x": "+n", "y": "+h", "z": "+e"}),
        name="rot_world.json",
    )
    alp_rot, _, _ = _recorded_configs(ctx["lock"], world_sha=rot_sha)
    out_rot = tmp_path / "out_rot"
    with pytest.raises(alpine.AlpineError) as exc_b:
        alpine.build_alpine(
            rot_world,
            ctx["datasets"],
            ctx["lock"],
            alp_rot,
            ctx["sur"],
            ctx["shd"],
            ctx["raw"],
            out_rot,
        )
    assert "x = +e, y = +h, z = -n" in str(exc_b.value)
    assert STEP_CMD not in str(exc_b.value)
    assert not out_rot.exists()

    with pytest.raises(alpine.AlpineError) as exc_i:
        alpine.built_alpine_block(
            ctx["out"],
            alp_rot,
            ctx["sur"],
            ctx["shd"],
            rot_world,
            rot_sha,
            ctx["datasets"],
            ctx["lock"],
        )
    assert "x = +e, y = +h, z = -n" in str(exc_i.value)
    assert STEP_CMD not in str(exc_i.value)

    # Mirrored World constructed directly (det = -1: +e, +h, +n)
    mirrored = dataclasses.replace(ctx["world"], mapping=((1.0, 0), (1.0, 2), (1.0, 1)))
    with pytest.raises(alpine.AlpineError) as exc_mi:
        alpine.built_alpine_block(
            ctx["out"],
            ctx["alp"],
            ctx["sur"],
            ctx["shd"],
            mirrored,
            ctx["world_sha"],
            ctx["datasets"],
            ctx["lock"],
        )
    assert "x = +e, y = +h, z = -n" in str(exc_mi.value)
    assert STEP_CMD not in str(exc_mi.value)

    monkeypatch.setattr(alpine, "parse_world", lambda raw, path: mirrored)
    out_mir = tmp_path / "out_mir"
    with pytest.raises(alpine.AlpineError) as exc_mb:
        alpine.build_alpine(
            mirrored,
            ctx["datasets"],
            ctx["lock"],
            ctx["alp"],
            ctx["sur"],
            ctx["shd"],
            ctx["raw"],
            out_mir,
        )
    assert "x = +e, y = +h, z = -n" in str(exc_mb.value)
    assert not out_mir.exists()


def test_build_alpine_refuses_stale_world_file_modified_after_load(tmp_path):
    raw, made_lock = _raw_inputs(tmp_path)
    world_path = tmp_path / "world.json"
    data = json.loads((FIXTURE / "world.json").read_text("utf-8"))
    world_path.write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")
    world = load_world(world_path)
    alp, sur, shd = _recorded_configs(made_lock, world_sha=_sha(world_path.read_bytes()))

    data["height_offset_m"] = 1250.5
    world_path.write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")
    out = tmp_path / "out"
    with pytest.raises(alpine.AlpineError) as exc:
        alpine.build_alpine(world, _fixture_datasets(), made_lock, alp, sur, shd, raw, out)
    assert str(world_path) in str(exc.value)
    assert "changed while the alpine ring was built" in str(exc.value)
    assert not out.exists()


@pytest.mark.parametrize("part", ["heights", "colour", "shadows"])
def test_world_refusal_for_all_three_computed_for_blocks(tmp_path, part):
    ctx = _built_fixture(tmp_path)
    alp = copy.deepcopy(ctx["alp"])
    if part == "heights":
        alp["areas"]["fixture"]["computed_for"]["world_sha256"] = "1" * 64
    else:
        alp["areas"]["fixture"][part]["computed_for"]["world_sha256"] = "1" * 64

    out2 = tmp_path / "out2"
    for fn in (
        lambda: alpine.build_alpine(
            ctx["world"],
            ctx["datasets"],
            ctx["lock"],
            alp,
            ctx["sur"],
            ctx["shd"],
            ctx["raw"],
            out2,
        ),
        lambda: alpine.built_alpine_block(
            ctx["out"],
            alp,
            ctx["sur"],
            ctx["shd"],
            ctx["world"],
            ctx["world_sha"],
            ctx["datasets"],
            ctx["lock"],
        ),
    ):
        with pytest.raises(alpine.AlpineError) as exc:
            fn()
        text = str(exc.value)
        assert f"({part})" in text and "config/alpine.json" in text and "1" * 64 in text
        assert STEP_CMD not in text
    assert not out2.exists()


@pytest.mark.parametrize("part", ["heights", "colour", "shadows"])
def test_inputs_refusal_for_all_three_computed_for_blocks(tmp_path, part):
    ctx = _built_fixture(tmp_path)
    alp = copy.deepcopy(ctx["alp"])
    if part == "heights":
        alp["areas"]["fixture"]["computed_for"]["inputs_sha256"] = "2" * 64
    else:
        alp["areas"]["fixture"][part]["computed_for"]["inputs_sha256"] = "2" * 64

    out2 = tmp_path / "out2"
    for fn in (
        lambda: alpine.build_alpine(
            ctx["world"],
            ctx["datasets"],
            ctx["lock"],
            alp,
            ctx["sur"],
            ctx["shd"],
            ctx["raw"],
            out2,
        ),
        lambda: alpine.built_alpine_block(
            ctx["out"],
            alp,
            ctx["sur"],
            ctx["shd"],
            ctx["world"],
            ctx["world_sha"],
            ctx["datasets"],
            ctx["lock"],
        ),
    ):
        with pytest.raises(alpine.AlpineError) as exc:
            fn()
        text = str(exc.value)
        assert "config/alpine.json" in text and "2" * 64 in text and "design recomputes" in text
        assert STEP_CMD not in text
    assert not out2.exists()


def test_lock_fit_and_shape_problem_ordering(tmp_path, monkeypatch):
    ctx = _built_fixture(tmp_path)

    # Both regio and farphoto unfitting -> regio fit is named first
    both_bad = copy.deepcopy(ctx["lock"])
    both_bad["datasets"]["swissaltiregio"]["edition"] = "2025-06"
    both_bad["datasets"]["swissimage_far"]["edition"] = "2020"
    for fn in (
        lambda: alpine.build_alpine(
            ctx["world"],
            ctx["datasets"],
            both_bad,
            ctx["alp"],
            ctx["sur"],
            ctx["shd"],
            ctx["raw"],
            tmp_path / "o1",
        ),
        lambda: alpine.built_alpine_block(
            ctx["out"],
            ctx["alp"],
            ctx["sur"],
            ctx["shd"],
            ctx["world"],
            ctx["world_sha"],
            ctx["datasets"],
            both_bad,
        ),
    ):
        with pytest.raises(alpine.AlpineError) as exc:
            fn()
        assert LOCK_REGIO in str(exc.value) and LOCK_FAR not in str(exc.value)

    # Farphoto fit comes before shape_problem
    far_and_shape = copy.deepcopy(ctx["lock"])
    far_and_shape["datasets"]["swissimage_far"]["absent"].append("2700-1200")
    far_and_shape["datasets"]["swissaltiregio"]["tiles"]["2615-1094"]["size_bytes"] = 1
    with pytest.raises(alpine.AlpineError) as exc2:
        alpine.built_alpine_block(
            ctx["out"],
            ctx["alp"],
            ctx["sur"],
            ctx["shd"],
            ctx["world"],
            ctx["world_sha"],
            ctx["datasets"],
            far_and_shape,
        )
    assert LOCK_FAR in str(exc2.value) and "must have exactly the keys" not in str(exc2.value)

    # Fitting lock with malformed entry -> shape_problem before inputs_refusal
    malformed = copy.deepcopy(ctx["lock"])
    malformed["datasets"]["swissaltiregio"]["tiles"]["2615-1094"]["size_bytes"] = 1
    with pytest.raises(alpine.AlpineError) as exc3:
        alpine.built_alpine_block(
            ctx["out"],
            ctx["alp"],
            ctx["sur"],
            ctx["shd"],
            ctx["world"],
            ctx["world_sha"],
            ctx["datasets"],
            malformed,
        )
    assert str(exc3.value) == shape_problem(malformed)

    # DownloadError raised inside fit_problem becomes AlpineError
    monkeypatch.setattr(
        alpine,
        "fit_problem",
        lambda *a, **k: (_ for _ in ()).throw(
            download.DownloadError("simulated fit download error")
        ),
    )
    with pytest.raises(alpine.AlpineError, match="simulated fit download error"):
        alpine.built_alpine_block(
            ctx["out"],
            ctx["alp"],
            ctx["sur"],
            ctx["shd"],
            ctx["world"],
            ctx["world_sha"],
            ctx["datasets"],
            ctx["lock"],
        )


# ------------------------------------------------------------------- F2: 64-bit height_offset_m


def _oracle_alpine_grid(offset: float, *, offset_in_32_bits: bool = False) -> bytes:
    """Independent Fraction-based 64-bit oracle using closed square [E-s/2, E+s/2] x [N-s/2, N+s/2]."""
    alp = alpine.load_alpine_config(FIXTURE / "alpine.json")["areas"]["fixture"]
    w_data = json.loads((FIXTURE / "world.json").read_text("utf-8"))
    cut = w_data["areas"]["fixture"]
    margins = alp["margins_m"]
    s = alp["spacing_m"]
    box = (
        int(cut["e_min"]) - margins["west"],
        int(cut["e_max"]) + margins["east"],
        int(cut["n_min"]) - margins["south"],
        int(cut["n_max"]) + margins["north"],
    )
    cols = (box[1] - box[0]) // s + 1
    rows = (box[3] - box[2]) // s + 1

    samples: dict[tuple[int, int], int] = {}
    source = json.loads((FIXTURE / "source.json").read_text("utf-8"))
    for tile in source["regio"]["tiles"].values():
        for line in tile["text"].split("\r\n")[1:-1]:
            x_s, y_s, z_s = line.split(" ")
            samples[(int(x_s), int(y_s))] = int(Fraction(z_s) * 100)

    taken = float(np.float32(offset)) if offset_in_32_bits else float(offset)
    nan_bytes = np.uint32(NAN_BITS).astype("<u4").tobytes()
    out = bytearray()
    for row in range(rows):
        n = box[3] - row * s
        for col in range(cols):
            e = box[0] + col * s
            if cut["e_min"] < e < cut["e_max"] and cut["n_min"] < n < cut["n_max"]:
                out.extend(nan_bytes)
                continue
            mine = [
                z
                for (x, y), z in samples.items()
                if e - s // 2 <= x <= e + s // 2 and n - s // 2 <= y <= n + s // 2
            ]
            val = np.float32(sum(mine) / (100 * len(mine)) - taken).astype("<f4").tobytes()
            out.extend(val)
    return bytes(out)


def test_height_offset_float32_cannot_hold_is_subtracted_in_64_bits(tmp_path):
    """1250.1 is not exact in IEEE-754 float32; rejects (mean - np.float32(offset)).astype('<f4')."""
    offset = 1250.1
    expected = _oracle_alpine_grid(offset)
    assert _oracle_alpine_grid(offset, offset_in_32_bits=True) != expected

    raw, made_lock = _raw_inputs(tmp_path)
    world, world_sha = _write_world(tmp_path, lambda d: d.update(height_offset_m=offset))
    alp, sur, shd = _recorded_configs(made_lock, world_sha=world_sha)
    alp["areas"]["fixture"]["expected_sha256"] = _sha(expected)

    out = tmp_path / "generated"
    block = alpine.build_alpine(world, _fixture_datasets(), made_lock, alp, sur, shd, raw, out)
    assert block["sha256"] == _sha(expected)
    assert (out / "alpine" / "fixture.f32").read_bytes() == expected


# ------------------------------------------------------------------- Prover vacuous gates


def test_inspect_alpine_alias_works_for_absent_valid_and_tampered(tmp_path):
    """Twin 28: inspect_alpine is an active validated entrypoint matching built_alpine_block."""
    assert alpine.inspect_alpine is alpine.built_alpine_block
    ctx = _built_fixture(tmp_path)
    assert (
        alpine.inspect_alpine(
            tmp_path / "absent",
            ctx["alp"],
            ctx["sur"],
            ctx["shd"],
            ctx["world"],
            ctx["world_sha"],
            ctx["datasets"],
            ctx["lock"],
        )
        is None
    )
    assert (
        alpine.inspect_alpine(
            ctx["out"],
            ctx["alp"],
            ctx["sur"],
            ctx["shd"],
            ctx["world"],
            ctx["world_sha"],
            ctx["datasets"],
            ctx["lock"],
        )
        == ctx["block"]
    )
    target = ctx["out"] / "alpine" / "fixture.f32"
    target.write_bytes(target.read_bytes()[:-1] + b"\x00")
    with pytest.raises(alpine.AlpineError, match="python -m mattini alpine"):
        alpine.inspect_alpine(
            ctx["out"],
            ctx["alp"],
            ctx["sur"],
            ctx["shd"],
            ctx["world"],
            ctx["world_sha"],
            ctx["datasets"],
            ctx["lock"],
        )


def _sidecar_tamper_cases() -> list:
    base = json.loads((FIXTURE / "generated" / "alpine" / "fixture.json").read_text("utf-8"))
    cases = []
    for key in sorted(base):
        val = base[key]
        if isinstance(val, str):
            bad = "x" if len(val) != 64 else ("0" * 64 if val != "0" * 64 else "1" * 64)
        elif type(val) is int:
            bad = val + 1
        elif type(val) is float:
            bad = val + 1.0
        elif isinstance(val, dict):
            bad = dict(val)
            first = next(iter(bad))
            bad[first] = "tampered" if isinstance(bad[first], str) else bad[first] + 1.0
        else:
            raise AssertionError(f"unexpected type for {key}: {type(val)}")
        cases.append(pytest.param(key, bad, id=f"value-{key}"))

    # Top-level int-vs-float / float-vs-int / bool-vs-int type checks
    cases.extend(
        [
            pytest.param("spacing_m", int(base["spacing_m"]), id="type-int-spacing_m"),
            pytest.param("colour_cell_m", int(base["colour_cell_m"]), id="type-int-colour_cell_m"),
            pytest.param(
                "shadows_cell_m", int(base["shadows_cell_m"]), id="type-int-shadows_cell_m"
            ),
            pytest.param("columns", float(base["columns"]), id="type-float-columns"),
            pytest.param("rows", float(base["rows"]), id="type-float-rows"),
            pytest.param(
                "colour_columns", float(base["colour_columns"]), id="type-float-colour_columns"
            ),
            pytest.param("colour_rows", float(base["colour_rows"]), id="type-float-colour_rows"),
            pytest.param(
                "shadows_columns", float(base["shadows_columns"]), id="type-float-shadows_columns"
            ),
            pytest.param("shadows_rows", float(base["shadows_rows"]), id="type-float-shadows_rows"),
        ]
    )
    return cases


@pytest.mark.parametrize(("key", "bad_value"), _sidecar_tamper_cases())
def test_sidecar_checks_every_one_of_29_keys_and_types(tmp_path, key, bad_value):
    """Twin 27: tampering any of the 29 sidecar keys or numeric types is refused."""
    ctx = _built_fixture(tmp_path)
    sidecar = ctx["out"] / "alpine" / "fixture.json"
    data = json.loads(sidecar.read_text("utf-8"))
    data[key] = bad_value
    sidecar.write_text(json.dumps(data, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    with pytest.raises(alpine.AlpineError, match="python -m mattini alpine"):
        alpine.built_alpine_block(
            ctx["out"],
            ctx["alp"],
            ctx["sur"],
            ctx["shd"],
            ctx["world"],
            ctx["world_sha"],
            ctx["datasets"],
            ctx["lock"],
        )


@pytest.mark.parametrize(
    "raw_bytes",
    [
        b"{not json",
        b"\xff\xfe",
        b"[]\n",
        json.dumps({"area": "fixture"}).encode("utf-8"),
        None,  # extra key
    ],
    ids=["bad-json", "bad-utf8", "not-object", "missing-keys", "extra-key"],
)
def test_sidecar_shape_and_json_refusals(tmp_path, raw_bytes):
    ctx = _built_fixture(tmp_path)
    sidecar = ctx["out"] / "alpine" / "fixture.json"
    if raw_bytes is None:
        data = json.loads(sidecar.read_text("utf-8"))
        data["extra"] = 1
        raw_bytes = json.dumps(data).encode("utf-8")
    sidecar.write_bytes(raw_bytes)
    with pytest.raises(alpine.AlpineError, match="python -m mattini alpine"):
        alpine.built_alpine_block(
            ctx["out"],
            ctx["alp"],
            ctx["sur"],
            ctx["shd"],
            ctx["world"],
            ctx["world_sha"],
            ctx["datasets"],
            ctx["lock"],
        )


@pytest.mark.parametrize(
    ("field_path", "bad_value", "marker"),
    [
        (("expected_sha256",), "0" * 64, "nothing was written"),
        (("colour", "expected_pixels_sha256"), "0" * 64, "rasterio"),
        (("colour", "expected_filled_fraction"), 0.25, "filled fraction"),
        (("colour", "expected_sha256"), "0" * 64, "writes JPEG SHA-256"),
        (("shadows", "expected_pixels_sha256"), "0" * 64, "shadow mask built here"),
        (("shadows", "expected_png_sha256"), "0" * 64, "zlib"),
    ],
    ids=[
        "heights-sha",
        "colour-pixels-sha",
        "colour-filled-fraction",
        "colour-jpg-sha",
        "shadows-pixels-sha",
        "shadows-png-sha",
    ],
)
def test_build_alpine_refuses_every_expected_value_mismatch_and_writes_nothing(
    tmp_path, field_path, bad_value, marker
):
    """Twin 29: build_alpine enforces all 6 expected checksums/fractions before writing anything."""
    raw, made_lock = _raw_inputs(tmp_path)
    alp, sur, shd = _recorded_configs(made_lock)
    target = alp["areas"]["fixture"]
    for key in field_path[:-1]:
        target = target[key]
    target[field_path[-1]] = bad_value

    out = tmp_path / "generated"
    with pytest.raises(alpine.AlpineError) as exc:
        alpine.build_alpine(
            load_world(FIXTURE / "world.json"),
            _fixture_datasets(),
            made_lock,
            alp,
            sur,
            shd,
            raw,
            out,
        )
    assert marker in str(exc.value)
    assert "nothing was written" in str(exc.value)
    assert not out.exists()


@pytest.mark.parametrize(
    ("band", "with_colour", "expected"),
    [
        (5, [3, 7], 3),  # tie: below wins
        (6, [3, 7], 3),  # 7 is nearer above, 3 below still wins
        (4, [3, 7], 3),
        (1, [3, 7], 3),  # none below: nearest above
        (9, [3, 7], 7),  # nearest below (rejects with_colour[0] == 3)
        (7, [3, 7], 7),
        (-2, [-5, -1], -5),
    ],
)
def test_donor_band_prefers_nearest_below_then_nearest_above(band, with_colour, expected):
    """Twin 21: _donor_band selects nearest band below before any above."""
    assert alpine._donor_band(band, with_colour) == expected


def test_fill_alpine_colour_floors_negative_bands_and_uses_donor_fallback():
    """Twin 21 end-to-end: uncovered bands absent from covered_bands & negative elevations."""
    plan = dataclasses.replace(
        alpine._Plan(
            area="x",
            settings={},
            colour={"band_m": 100},
            shadows={},
            sun={},
            threshold_m=0.05,
            spacing=100,
            cut=(200, 300, 200, 300),
            box=(0, 200, 0, 200),
            columns=3,
            rows=3,
            sur_grid=alpine.Grid("x", 100, (0, 200, 0, 200), (0, 200, 0, 200), 3, 3),
            colour_cell=100,
            colour_columns=2,
            colour_rows=2,
            shadows_cell=100,
            shadows_columns=2,
            shadows_rows=2,
            regio={"resolution_m": 100},
            far={},
            regio_tiles=[],
            far_tiles=[],
        )
    )
    pixels = np.zeros((2, 2, 3), dtype=np.uint8)
    pixels[0, 0] = (10, 20, 30)  # -50 cm -> band -1
    pixels[0, 1] = (200, 100, 50)  # +75000 cm -> band 7
    covered = np.array([[True, True], [False, False]], dtype=bool)
    # (1, 0): -9999 cm -> band -1 (truncated it would be 0); (1, 1): +65000 cm -> band 6 (donor -1)
    shadows_cents = np.array([[-50, 75000], [-9999, 65000]], dtype=np.int64)
    alpine._fill_alpine_colour(plan, pixels, covered, shadows_cents)
    assert pixels[1, 0].tolist() == [10, 20, 30]
    assert pixels[1, 1].tolist() == [10, 20, 30]


def test_far_cast_shadow_honours_threshold_m_and_own_shadow_boundary():
    """Twin 24: threshold_m suppresses tiny positive ray excesses."""
    # Sun due south (180 deg): sin(180) > 0, cos(180) = -1 -> dy = +1, dx ~= +1.2e-16
    heights = np.array([[0.0, 0.0, 0.0], [10.03, 10.08, 0.0], [0.0, 0.0, 0.0]], dtype=np.float64)
    sh_zero = alpine._far_cast_shadow(heights, 180.0, 45.0, 0.0, 10.0)
    sh_005 = alpine._far_cast_shadow(heights, 180.0, 45.0, 0.05, 10.0)
    sh_010 = alpine._far_cast_shadow(heights, 180.0, 45.0, 0.10, 10.0)
    assert bool(sh_zero[0, 0]) is True
    assert bool(sh_005[0, 0]) is False
    assert bool(sh_005[0, 1]) is True
    assert bool(sh_010[0, 1]) is False

    # Own shadow grazing boundary: slope == tan(45 deg) == 1.0 -> shadowed; 0.995 -> lit
    slope_hit = np.tile(np.array([[0.0, 10.0, 20.0]], dtype=np.float64), (2, 1))
    slope_miss = np.tile(np.array([[0.0, 10.0, 19.9]], dtype=np.float64), (2, 1))
    assert bool(alpine._far_own_shadow(slope_hit, 90.0, 45.0, 10.0)[0, 1]) is True
    assert bool(alpine._far_own_shadow(slope_miss, 90.0, 45.0, 10.0)[0, 1]) is False


@pytest.mark.parametrize(
    "bad_val",
    [True, False, 0, -1, 1.0, "10", None],
    ids=["true", "false", "zero", "negative", "float", "str", "none"],
)
@pytest.mark.parametrize(
    "path",
    [
        ("spacing_m",),
        ("expected_columns",),
        ("expected_rows",),
        ("colour", "band_m"),
        ("colour", "cell_m"),
        ("colour", "expected_columns"),
        ("colour", "expected_rows"),
        ("shadows", "cell_m"),
        ("shadows", "expected_columns"),
        ("shadows", "expected_rows"),
    ],
)
def test_check_alpine_config_refuses_bools_and_non_positive_ints(path, bad_val):
    """Twin 30: every positive-int field rejects bools, zero, negatives, floats, strings, None."""
    data = json.loads((REPO / "config" / "alpine.json").read_text("utf-8"))
    target = data["areas"]["village"]
    for k in path[:-1]:
        target = target[k]
    target[path[-1]] = bad_val
    with pytest.raises(alpine.AlpineError):
        alpine.check_alpine_config(data, "config/alpine.json")


@pytest.mark.parametrize(
    "mutate_box",
    [
        lambda a: a.update(expected_lv95_box=None),
        lambda a: a.update(expected_lv95_box=[]),
        lambda a: a["expected_lv95_box"].pop("e_min"),
        lambda a: a["expected_lv95_box"].update(extra=1.0),
        lambda a: a["expected_lv95_box"].update(e_min=float("nan")),
        lambda a: a["expected_lv95_box"].update(e_max=float("inf")),
        lambda a: a["expected_lv95_box"].update(n_min=True),
        lambda a: a["expected_lv95_box"].update(n_max="1102000"),
        lambda a: a["expected_lv95_box"].update(e_min=a["expected_lv95_box"]["e_max"]),
        lambda a: a["expected_lv95_box"].update(e_min=a["expected_lv95_box"]["e_max"] + 1.0),
        lambda a: a["expected_lv95_box"].update(n_min=a["expected_lv95_box"]["n_max"]),
        lambda a: a["expected_lv95_box"].update(n_min=a["expected_lv95_box"]["n_max"] + 1.0),
    ],
    ids=[
        "none",
        "list",
        "missing-key",
        "extra-key",
        "nan",
        "inf",
        "bool",
        "str",
        "e-equal",
        "e-inverted",
        "n-equal",
        "n-inverted",
    ],
)
def test_check_alpine_config_refuses_invalid_lv95_box(mutate_box):
    """Probe 33: _check_lv95_box rejects bad types, non-finite numbers, and empty/inverted boxes."""
    data = json.loads((REPO / "config" / "alpine.json").read_text("utf-8"))
    mutate_box(data["areas"]["village"])
    with pytest.raises(alpine.AlpineError, match="expected_lv95_box"):
        alpine.check_alpine_config(data, "config/alpine.json")


def test_check_alpine_config_other_shape_guards_and_load_errors(tmp_path):
    base = json.loads((REPO / "config" / "alpine.json").read_text("utf-8"))

    # schema True (bool == 1 in Python)
    d = copy.deepcopy(base)
    d["schema"] = True
    with pytest.raises(alpine.AlpineError, match="schema"):
        alpine.check_alpine_config(d)

    # margins_m bool / float
    for val in (True, 10.0):
        d = copy.deepcopy(base)
        d["areas"]["village"]["margins_m"]["west"] = val
        with pytest.raises(alpine.AlpineError, match="margins_m"):
            alpine.check_alpine_config(d)

    # expected_filled_fraction boundaries and invalid types/values
    for ok_frac in (0.0, 1.0):
        d = copy.deepcopy(base)
        d["areas"]["village"]["colour"]["expected_filled_fraction"] = ok_frac
        alpine.check_alpine_config(d)
    for bad_frac in (0, True, -0.01, 1.01, float("nan"), float("inf")):
        d = copy.deepcopy(base)
        d["areas"]["village"]["colour"]["expected_filled_fraction"] = bad_frac
        with pytest.raises(alpine.AlpineError, match="expected_filled_fraction"):
            alpine.check_alpine_config(d)

    # load_alpine_config missing / invalid JSON
    with pytest.raises(alpine.AlpineError, match="cannot read"):
        alpine.load_alpine_config(tmp_path / "missing.json")
    bad_json = tmp_path / "bad.json"
    bad_json.write_text("{", encoding="utf-8")
    with pytest.raises(alpine.AlpineError, match="not valid JSON"):
        alpine.load_alpine_config(bad_json)


def test_write_files_removes_part_leftovers_only_in_alpine_and_photo(tmp_path):
    """Probe 35: stale *.part files in alpine/ and photo/ are cleaned; sibling dirs & dirs kept."""
    raw, made_lock = _raw_inputs(tmp_path)
    alp, sur, shd = _recorded_configs(made_lock)
    world = load_world(FIXTURE / "world.json")
    out = tmp_path / "generated"

    (out / "alpine").mkdir(parents=True)
    (out / "photo").mkdir(parents=True)
    (out / "terrain").mkdir(parents=True)
    (out / "alpine" / "old.f32.part").write_bytes(b"cut")
    (out / "photo" / "old.jpg.part").write_bytes(b"cut")
    (out / "terrain" / "keep.f32.part").write_bytes(b"keep")
    (out / "alpine" / "subdir.part").mkdir()

    msgs: list[str] = []
    alpine.build_alpine(
        world, _fixture_datasets(), made_lock, alp, sur, shd, raw, out, progress=msgs.append
    )
    assert not (out / "alpine" / "old.f32.part").exists()
    assert not (out / "photo" / "old.jpg.part").exists()
    assert (out / "terrain" / "keep.f32.part").read_bytes() == b"keep"
    assert (out / "alpine" / "subdir.part").is_dir()
    assert any("removed 2 .part files left behind" in m for m in msgs), msgs

    # Singular grammar when 1 .part file is cleaned
    (out / "alpine" / "one.part").write_bytes(b"cut")
    msgs_one: list[str] = []
    alpine.build_alpine(
        world, _fixture_datasets(), made_lock, alp, sur, shd, raw, out, progress=msgs_one.append
    )
    assert any("removed 1 .part file left behind" in m for m in msgs_one), msgs_one


def test_build_alpine_serves_non_fixture_area_name(tmp_path):
    """Confirm alpine.py has no hard-coded area name by building under area 'valley'."""
    raw, made_lock = _raw_inputs(tmp_path)
    world, world_sha = _write_world(
        tmp_path,
        lambda d: d["areas"].update({"valley": d["areas"].pop("fixture")}),
        name="valley_world.json",
    )
    alp, sur, shd = _recorded_configs(made_lock, world_sha=world_sha, area="valley")
    out = tmp_path / "generated"
    block = alpine.build_alpine(world, _fixture_datasets(), made_lock, alp, sur, shd, raw, out)
    assert block["area"] == "valley"
    assert (out / "alpine" / "valley.f32").is_file()
    assert (out / "alpine" / "valley_shadows.png").is_file()
    assert (out / "photo" / "valley_alpine.jpg").is_file()
    assert (
        alpine.inspect_alpine(out, alp, sur, shd, world, world_sha, _fixture_datasets(), made_lock)
        == block
    )
