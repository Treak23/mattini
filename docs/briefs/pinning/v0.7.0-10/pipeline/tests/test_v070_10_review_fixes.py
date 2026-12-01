"""Pinning tests for brief v0.7.0-10: whole-range review round 1 pipeline & notes fixes."""

from __future__ import annotations

import copy
import hashlib
import json
import re
import shutil

import numpy as np
import pytest
from mattini import alpine
from mattini.shadows import load_shadows_config
from mattini.surroundings import load_surroundings_config
from mattini.world import REPO, load_world

FIXTURE = REPO / "tests" / "shared" / "alpine_fixture"
ALPINE_CFG = REPO / "config" / "alpine.json"
MAIN_GD = REPO / "game" / "scripts" / "main.gd"
NOTES_MD = REPO / "tools" / "release_notes.md"


def _sha_hex(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def test_r1_a_release_notes_say_beyond_inner_ring_and_mention_alpine_startup():
    text = NOTES_MD.read_text(encoding="utf-8")
    flat = " ".join(text.split())
    assert "And outside the area it is smooth up close" not in flat
    assert (
        "And beyond the inner ring it is smooth up close, a smear and not the real ground." in flat
    )
    assert (
        "At the start the window may stay blank for several seconds while the terrain, "
        "the alpine ring and the far terrain are built." in flat
    )
    assert "; directional shadows reach 30 km across the scene" in flat


def test_r1_c_alpine_colour_note_band_matches_config_band_m():
    bands = {
        area["colour"]["band_m"] for area in json.loads(ALPINE_CFG.read_text())["areas"].values()
    }
    assert len(bands) == 1
    (band,) = bands
    src = MAIN_GD.read_text(encoding="utf-8")
    match = re.search(r"^const ALPINE_COLOUR_NOTE := \((.*?)^\)", src, re.DOTALL | re.MULTILINE)
    assert match
    note = "".join(re.findall(r'"((?:[^"\\]|\\.)*)"', match.group(1)))
    found = re.findall(r"(\d+) m of altitude", note)
    assert found == [str(band)], (found, band)


def test_r1_d_alpine_refuses_margins_not_divisible_by_surroundings_spacing(tmp_path):
    world = load_world(FIXTURE / "world.json")
    alp = copy.deepcopy(alpine.load_alpine_config(FIXTURE / "alpine.json"))
    sur = load_surroundings_config(FIXTURE / "surroundings.json")
    shd = load_shadows_config(FIXTURE / "shadows.json")
    datasets = json.loads((FIXTURE / "datasets.json").read_text("utf-8"))["datasets"]

    # Fixture surroundings spacing_m is 500 m; shifting west margin by 10 m keeps 10 m
    # divisibility and containment inside sur.box while misaligning with 500 m outer squares.
    alp["areas"]["fixture"]["margins_m"]["west"] = 990
    with pytest.raises(alpine.AlpineError) as exc_info:
        alpine.build_alpine(
            world,
            datasets,
            FIXTURE / "datasets.lock.json",
            alp,
            sur,
            shd,
            tmp_path,
            tmp_path / "out",
        )
    assert "spacing" in str(exc_info.value) or "align" in str(exc_info.value)


@pytest.mark.parametrize(
    ("field", "subfield", "bad_value"),
    [
        ("cut_box", "e_min", 2616000),
        ("lv95_box", "n_max", 1097000),
        ("shadows_box", "e_max", 2618000),
        ("sun", "elevation_deg", True),
    ],
)
def test_r1_e_sidecar_rejects_non_float_or_bool_scalars_in_nested_dicts(
    tmp_path, field, subfield, bad_value
):
    out = tmp_path / "generated"
    shutil.copytree(FIXTURE / "generated", out)
    sidecar_path = out / "alpine" / "fixture.json"
    sidecar = json.loads(sidecar_path.read_text("utf-8"))
    sidecar[field][subfield] = bad_value
    sidecar_path.write_text(json.dumps(sidecar, indent=2, sort_keys=True) + "\n", encoding="utf-8")

    world = load_world(FIXTURE / "world.json")
    world_sha = _sha_hex((FIXTURE / "world.json").read_bytes())
    alp = alpine.load_alpine_config(FIXTURE / "alpine.json")
    sur = load_surroundings_config(FIXTURE / "surroundings.json")
    shd = load_shadows_config(FIXTURE / "shadows.json")
    datasets = json.loads((FIXTURE / "datasets.json").read_text("utf-8"))["datasets"]

    with pytest.raises(alpine.AlpineError) as exc_info:
        alpine.built_alpine_block(
            out, alp, sur, shd, world, world_sha, datasets, FIXTURE / "datasets.lock.json"
        )
    assert "python -m mattini alpine" in str(exc_info.value)


@pytest.mark.parametrize("shape", [(1, 4), (4, 1), (1, 1)])
def test_r1_f_far_own_shadow_guards_single_row_or_col_without_index_error(shape):
    heights = np.zeros(shape, dtype=np.float64)
    with pytest.raises(alpine.AlpineError):
        alpine._far_own_shadow(heights, 150.0, 35.0, 10.0)
