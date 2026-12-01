"""Gap tests for brief v0.7.0-10: close prover vacuous gates on pipeline side.

Keeps pinned `pipeline/tests/test_v070_10_review_fixes.py` byte-identical to
`docs/briefs/pinning/v0.7.0-10/pipeline/tests/test_v070_10_review_fixes.py` per Lesson 51.
Closes:
- `M16b` (`R1-D`): all four alpine LV95 box corners (`west`, `east`, `south`, `north`) must align
  with `sur_grid.spacing`.
- `M7` / `M17a` (`R1-E`): recursive `_exact_match` scalar type checks across `sun` (`int` vs
  `float` and `bool` vs `int`), `source`, `colour_source`, and all four corners of `cut_box`,
  `lv95_box`, and `shadows_box`.
"""

from __future__ import annotations

import copy
import hashlib
import json
import shutil

import pytest

from mattini import alpine
from mattini.shadows import load_shadows_config
from mattini.surroundings import load_surroundings_config
from mattini.world import REPO, load_world

FIXTURE = REPO / "tests" / "shared" / "alpine_fixture"


def _sha_hex(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _sidecar_inputs(tmp_path):
    out = tmp_path / "generated"
    shutil.copytree(FIXTURE / "generated", out)
    sidecar_path = out / "alpine" / "fixture.json"
    sidecar = json.loads(sidecar_path.read_text("utf-8"))
    world = load_world(FIXTURE / "world.json")
    world_sha = _sha_hex((FIXTURE / "world.json").read_bytes())
    alp = alpine.load_alpine_config(FIXTURE / "alpine.json")
    sur = load_surroundings_config(FIXTURE / "surroundings.json")
    shd = copy.deepcopy(load_shadows_config(FIXTURE / "shadows.json"))
    datasets = json.loads((FIXTURE / "datasets.json").read_text("utf-8"))["datasets"]
    return out, sidecar_path, sidecar, alp, sur, shd, world, world_sha, datasets


@pytest.mark.parametrize(
    ("edge", "margin_m"),
    [
        ("west", 900),
        ("east", 900),
        ("south", 900),
        ("north", 100),
    ],
)
def test_r1_d_all_four_alpine_box_corners_must_align_with_surroundings_spacing(
    tmp_path, edge, margin_m
):
    world = load_world(FIXTURE / "world.json")
    alp = copy.deepcopy(alpine.load_alpine_config(FIXTURE / "alpine.json"))
    sur = load_surroundings_config(FIXTURE / "surroundings.json")
    shd = load_shadows_config(FIXTURE / "shadows.json")
    datasets = json.loads((FIXTURE / "datasets.json").read_text("utf-8"))["datasets"]

    # Shifting any single margin by 100 m preserves 100 m regio_res and 20 m colour_cell_m
    # alignment and keeps box inside sur_grid.box while misaligning that corner with 500 m.
    alp["areas"]["fixture"]["margins_m"][edge] = margin_m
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
        ("sun", "elevation_deg", 22),
        ("sun", "azimuth_grid_deg", 215),
        *[
            (box_key, corner, val)
            for box_key, corners in (
                (
                    "cut_box",
                    (
                        ("e_min", 2616000),
                        ("e_max", 2617000),
                        ("n_min", 1095000),
                        ("n_max", 1096000),
                    ),
                ),
                (
                    "lv95_box",
                    (
                        ("e_min", 2615000),
                        ("e_max", 2618000),
                        ("n_min", 1094000),
                        ("n_max", 1096000),
                    ),
                ),
                (
                    "shadows_box",
                    (
                        ("e_min", 2615000),
                        ("e_max", 2618000),
                        ("n_min", 1094000),
                        ("n_max", 1097000),
                    ),
                ),
            )
            for corner, val in corners
        ],
        ("source", "edition", 2026),
        ("source", "dataset", True),
        ("colour_source", "edition", 2023),
        ("colour_source", "collection", False),
    ],
)
def test_r1_e_sidecar_rejects_equal_numeric_or_wrong_scalar_types_in_nested_dicts(
    tmp_path, field, subfield, bad_value
):
    out, sidecar_path, sidecar, alp, sur, shd, world, world_sha, datasets = _sidecar_inputs(
        tmp_path
    )
    sidecar[field][subfield] = bad_value
    sidecar_path.write_text(json.dumps(sidecar, indent=2, sort_keys=True) + "\n", encoding="utf-8")

    with pytest.raises(alpine.AlpineError) as exc_info:
        alpine.built_alpine_block(
            out, alp, sur, shd, world, world_sha, datasets, FIXTURE / "datasets.lock.json"
        )
    assert "python -m mattini alpine" in str(exc_info.value)


@pytest.mark.parametrize(
    ("subfield", "expected_int", "sidecar_bool"),
    [
        ("elevation_deg", 1, True),
        ("azimuth_grid_deg", 0, False),
    ],
)
def test_r1_e_sidecar_rejects_bool_matching_int_in_sun(
    tmp_path, subfield, expected_int, sidecar_bool
):
    out, sidecar_path, sidecar, alp, sur, shd, world, world_sha, datasets = _sidecar_inputs(
        tmp_path
    )
    shd["sun"][subfield] = expected_int
    sidecar["sun"][subfield] = sidecar_bool
    sidecar_path.write_text(json.dumps(sidecar, indent=2, sort_keys=True) + "\n", encoding="utf-8")

    with pytest.raises(alpine.AlpineError) as exc_info:
        alpine.built_alpine_block(
            out, alp, sur, shd, world, world_sha, datasets, FIXTURE / "datasets.lock.json"
        )
    assert "python -m mattini alpine" in str(exc_info.value)


def test_r1_e_exact_match_rejects_nested_scalar_type_mismatches():
    assert alpine._exact_match({"a": 22.0, "b": "x"}, {"a": 22.0, "b": "x"})
    assert not alpine._exact_match({"a": 22}, {"a": 22.0})
    assert not alpine._exact_match({"a": True}, {"a": 1})
    assert not alpine._exact_match({"a": False}, {"a": 0})
    assert not alpine._exact_match({"a": 2023}, {"a": "2023"})
    assert not alpine._exact_match({"nested": {"k": 1.0}}, {"nested": {"k": 1}})
    assert not alpine._exact_match({"a": 1}, {"a": 1, "b": 2})
