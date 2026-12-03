"""Pinning tests for brief M3-13: the manifest's M3 shape, reproduced from every fixture.

Pinned decisions (docs/SPEC.md §8, *The manifest*; brief M3-13): the manifest's top level
is exactly `buildings`, `photo`, `roofs`, `schema`, `surfaces`, `terrain`, `trees`, `world`
and `world_sha256`, since brief v0.4.0-07 `sky`, since brief v0.5.0-02 `shadows` and since
brief v0.6.0-07 `surroundings` (null in every fixture here: none of those steps has run in them;
their manifests gained the one line `  "sky": null,`, then `  "shadows": null,`, then
`  "surroundings": null,`, test_m4_09_manifest.py and test_v060_07_manifest.py); `schema`
stays 1; each block is the description its step wrote,
verbatim, or null when that step has not been run in the folder; the text is
`json.dumps(manifest, indent=2, sort_keys=True, ensure_ascii=False)` and a final LF, in
UTF-8. Every shared fixture's committed `generated/manifest.json` is what `write_manifest`
writes from that fixture's committed generated files and configs, byte for byte: the
photo, roofs, surfaces and trees fixtures (design wrote them in this shape with the plan)
and the three M2 fixtures, whose manifests design rewrote in this shape for M3-13 (the
pinned copies under docs/briefs/pinning/M3-13/tests/shared/, made two ways: the M2
manifest with the four null blocks added, and design's throwaway; identical). Roof colours
need the buildings they colour: built roofs without built buildings are refused, naming
`python -m mattini buildings`, and nothing is written.

Each fixture's manifest also carries its SHA-256 here, so a fixture rewritten by the code
under test fails even where the bytes comparison would follow it (lesson 33).

Does NOT prove: that the game reads the new blocks (M3-09 to M3-12 and M3-14); that the
real village's blocks are design's (the real run, against config/*.json).
"""

import hashlib
import json
import shutil
from pathlib import Path

import pytest

from mattini.manifest import write_manifest

REPO = Path(__file__).resolve().parents[2]
SHARED = REPO / "tests" / "shared"
BUILDINGS_FIXTURE = SHARED / "buildings_fixture"
TOP_LEVEL = {
    "alpine",
    "bridges",
    "buildings",
    "infrastructure",
    "photo",
    "roofs",
    "schema",
    "shadows",
    "sky",
    "surfaces",
    "surroundings",
    "terrain",
    "world",
    "world_sha256",
}
BLOCKS = sorted(TOP_LEVEL - {"schema", "world", "world_sha256"})

# Each fixture: the configs write_manifest reads from it (a config a fixture does not hold
# is the committed one, for a step not run there), which blocks are built, and the SHA-256
# of its committed manifest.
FIXTURES = {
    "terrain_fixture": {
        "world": "world.json",
        "configs": {"terrain_config_path": "terrain.json"},
        "built": ["terrain"],
        "sha256": "9bf1e571a9071c1a4b0cd3a9097c2a5e41e1b7fde0daf5bab6942520f78068b3",
    },
    "terrain_fixture_nw": {
        "world": "world.json",
        "configs": {"terrain_config_path": "terrain.json"},
        "built": ["terrain"],
        "sha256": "72c91232914e68011b1d8842c3cada9214ed749cb1fdcaa85c6571be37e64f9c",
    },
    "buildings_fixture": {
        "world": "world.json",
        "configs": {
            "terrain_config_path": "terrain.json",
            "buildings_config_path": "buildings.json",
        },
        "built": ["buildings"],
        "sha256": "6bb4b3f2920172c020a80c42d32bd52d4cc2fad20c860c779053a12f4bfb3004",
    },
    "photo_fixture": {
        "world": "world.json",
        "configs": {"photo_config_path": "photo.json"},
        "built": ["photo"],
        "sha256": "cd520fe14155536001297adc650e71b19e275f0bbc5f54f120214c827b70057a",
    },
    "roofs_fixture": {
        # the buildings fixture's world and area (its photo.json describes the synthetic
        # photo's windows: it is not a photo config)
        "world": BUILDINGS_FIXTURE / "world.json",
        "configs": {
            "terrain_config_path": BUILDINGS_FIXTURE / "terrain.json",
            "buildings_config_path": "buildings.json",
            "roofs_config_path": "roofs.json",
        },
        "built": ["buildings", "roofs"],
        "sha256": "62201e7eda67cd9f4fa85b86e2216fbbf8f8379ddf120d70183083d9e51c07ab",
    },
    "surfaces_fixture": {
        "world": "world.json",
        "configs": {"surfaces_config_path": "surfaces.json"},
        "built": ["surfaces"],
        "sha256": "798296f11d1c8cca598fc886c762a00a1b86c2d53f6ad6e20a976d911bd4b66d",
    },
}


def _paths(name: str) -> tuple[Path, dict]:
    fixture = SHARED / name
    spec = FIXTURES[name]
    configs = {key: fixture / value for key, value in spec["configs"].items()}
    configs["datasets_path"] = fixture / "datasets.json"
    configs["lock_path"] = fixture / "datasets.lock.json"
    return fixture / spec["world"], configs


def _generated(tmp_path, name: str, *, leave_out: tuple[str, ...] = ()) -> Path:
    """A copy of the fixture's committed generated files, without its manifest."""
    out = tmp_path / "generated"
    shutil.copytree(
        SHARED / name / "generated",
        out,
        ignore=shutil.ignore_patterns("manifest.json", *leave_out),
    )
    return out


@pytest.mark.parametrize("name", sorted(FIXTURES))
def test_each_fixture_s_manifest_is_what_write_manifest_writes(tmp_path, name):
    committed = (SHARED / name / "generated" / "manifest.json").read_bytes()
    assert hashlib.sha256(committed).hexdigest() == FIXTURES[name]["sha256"], name
    world, configs = _paths(name)
    path = write_manifest(_generated(tmp_path, name), world, **configs)
    assert path.read_bytes() == committed
    manifest = json.loads(committed)
    assert set(manifest) == TOP_LEVEL
    assert [key for key in BLOCKS if manifest[key] is not None] == FIXTURES[name]["built"]
    text = json.dumps(manifest, indent=2, sort_keys=True, ensure_ascii=False) + "\n"
    assert committed == text.encode("utf-8")
    for key in FIXTURES[name]["built"]:  # each block is its description, verbatim
        description = SHARED / name / "generated" / key / f"{manifest[key]['area']}.json"
        assert manifest[key] == json.loads(description.read_bytes()), key


def test_with_nothing_built_every_block_is_null(tmp_path):
    """The committed configs (the village's), a world of another area, an empty folder:
    every step not run gives null, none is left out, none is an empty object."""
    world = SHARED / "terrain_fixture" / "world.json"
    raw = write_manifest(tmp_path / "empty", world).read_bytes()
    manifest = json.loads(raw)
    assert set(manifest) == TOP_LEVEL
    assert manifest["schema"] == 1
    assert {key: manifest[key] for key in BLOCKS} == dict.fromkeys(BLOCKS)
    for key in BLOCKS:
        assert f'  "{key}": null,\n'.encode() in raw, key
    assert manifest["world"] == json.loads(world.read_bytes())
    assert manifest["world_sha256"] == hashlib.sha256(world.read_bytes()).hexdigest()


def test_roof_colours_without_buildings_are_refused(tmp_path):
    """The roofs fixture's roofs, its buildings left out: refused, naming the buildings."""
    out = _generated(tmp_path, "roofs_fixture", leave_out=("buildings",))
    assert not (out / "buildings").exists() and (out / "roofs" / "fixture.json").exists()
    world, configs = _paths("roofs_fixture")
    with pytest.raises(ValueError) as refused:
        write_manifest(out, world, **configs)
    assert "python -m mattini buildings" in str(refused.value)
    assert not (out / "manifest.json").exists(), "a refusal writes nothing"
