"""Pinning tests for brief v0.7.0-05: the manifest's `alpine` block (docs/SPEC.md §8)."""

import hashlib
import json
import shutil
from pathlib import Path

import pytest

from mattini.alpine import AlpineError
from mattini.manifest import build_manifest, write_manifest

REPO = Path(__file__).resolve().parents[2]
FIXTURE = REPO / "tests" / "shared" / "alpine_fixture"
GENERATED = FIXTURE / "generated"
ALPINE_FIXTURE_MANIFEST = (
    "136c84ccb0565e463d837fdae925e7d0ba61ace09e36756b1e96fb900cca7cfc",
    2842,
)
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


def _copy_generated(tmp_path: Path, *, leave_out: tuple[str, ...] = ()) -> Path:
    out = tmp_path / "generated"
    shutil.copytree(
        GENERATED,
        out,
        ignore=shutil.ignore_patterns("manifest.json", *leave_out),
    )
    return out


def _write(out: Path, **overrides) -> Path:
    kwargs = {
        "datasets_path": FIXTURE / "datasets.json",
        "lock_path": FIXTURE / "datasets.lock.json",
        "alpine_config_path": FIXTURE / "alpine.json",
        "surroundings_config_path": FIXTURE / "surroundings.json",
        "shadows_config_path": FIXTURE / "shadows.json",
    }
    kwargs.update(overrides)
    return write_manifest(out, FIXTURE / "world.json", **kwargs)


def test_the_alpine_fixture_manifest_is_what_write_manifest_writes(tmp_path):
    committed = (GENERATED / "manifest.json").read_bytes()
    assert (hashlib.sha256(committed).hexdigest(), len(committed)) == ALPINE_FIXTURE_MANIFEST
    written = _write(_copy_generated(tmp_path)).read_bytes()
    assert written == committed
    manifest = json.loads(written)
    assert set(manifest) == TOP_LEVEL
    assert manifest["alpine"] == json.loads((GENERATED / "alpine" / "fixture.json").read_bytes())
    for key in TOP_LEVEL - {"alpine", "schema", "world", "world_sha256"}:
        assert manifest[key] is None, key


def test_without_an_alpine_description_the_block_is_null(tmp_path):
    out = _copy_generated(tmp_path, leave_out=("fixture.json",))
    manifest = json.loads(_write(out).read_bytes())
    assert manifest["alpine"] is None


@pytest.mark.parametrize(
    "damaged",
    [
        "alpine/fixture.f32",
        "photo/fixture_alpine.jpg",
        "alpine/fixture_shadows.png",
    ],
)
def test_a_damaged_alpine_output_is_refused_naming_alpine_command(tmp_path, damaged):
    out = _copy_generated(tmp_path)
    target = out / damaged
    target.write_bytes(target.read_bytes()[:-1] + b"\x00")
    with pytest.raises(AlpineError) as refusal:
        _write(out)
    assert "python -m mattini alpine" in str(refusal.value)
    assert not (out / "manifest.json").exists()


def test_an_alpine_config_the_reader_refuses_is_refused_with_nothing_built(tmp_path):
    config = json.loads((REPO / "config" / "alpine.json").read_bytes())
    config["schema"] = 2
    bad = tmp_path / "alpine.json"
    bad.write_text(json.dumps(config), encoding="utf-8")
    with pytest.raises(AlpineError) as refusal:
        build_manifest(out_dir=tmp_path / "empty", alpine_config_path=bad)
    assert str(bad) in str(refusal.value)
    with pytest.raises(AlpineError):
        write_manifest(tmp_path / "empty", alpine_config_path=bad)
    assert not (tmp_path / "empty" / "manifest.json").exists()


def test_a_lock_without_regio_tile_is_refused_before_alpine_block(tmp_path):
    lock = json.loads((FIXTURE / "datasets.lock.json").read_bytes())
    tiles = lock["datasets"]["swissaltiregio"]["tiles"]
    first_tile = next(iter(tiles))
    tiles["2700-1200"] = tiles.pop(first_tile)
    bad_lock = tmp_path / "datasets.lock.json"
    bad_lock.write_text(json.dumps(lock), encoding="utf-8")
    out = _copy_generated(tmp_path)
    with pytest.raises(AlpineError) as refusal:
        _write(out, lock_path=bad_lock)
    assert "python -m mattini lock regio" in str(refusal.value)
    assert not (out / "manifest.json").exists()
