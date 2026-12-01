"""Gap tests for brief v0.7.0-05: alpine manifest lock validation, check order, and vacuous gates.

Closes standing findings and prover vacuous gates while keeping all 24 pinned files
byte-identical to `docs/briefs/pinning/v0.7.0-05/`:
- `V070-05-O1` / `F-01`: `manifest.build_manifest` validates `datasets.lock.json` via
  `load_lock` (`LockError` naming the lock path and all seven `python -m mattini lock ...`
  commands) when `alpine/<area>.json` alone is built, rather than passing raw `lock_path` to
  `alpine.inspect_alpine` (`read_lock` / `AlpineError`).
- `F-02`: `manifest` runs `computed_for.world_sha256` (heights, colour, shadows), sorted
  `lock.fit_problem` (`swissaltiregio`, `swissimage_far`), and `computed_for.inputs_sha256`
  (heights against `swissaltiregio`; colour and shadows against both) before calling
  `alpine.inspect_alpine`, and skips `fit_problem` when `area not in world.areas`.
- Vacuous gates: `alpine.inspect_alpine` called on the `alpine` module (`T24_probe`), lazy
  lock reading when `alpine` is absent or world is refused (`T19_brief`), and `__main__.py`
  passing the committed `world`, `datasets`, and `lock` to `alpine.build_alpine` (`T25_probe`).
"""

from __future__ import annotations

import functools
import json
import re
import shutil
import subprocess
import sys
from pathlib import Path

import pytest

import mattini.__main__ as cli
from mattini import alpine
from mattini import manifest as manifest_module
from mattini.alpine import AlpineError
from mattini.datasets import load_datasets
from mattini.lock import LOCK_COMMANDS, LOCK_PATH, LockError, fit_problem, load_lock, write_lock
from mattini.manifest import build_manifest, write_manifest
from mattini.world import REPO, load_world

CONFIG = REPO / "config"
FIXTURE = REPO / "tests" / "shared" / "alpine_fixture"
GENERATED = FIXTURE / "generated"
REGIO = "swissaltiregio"
FAR = "swissimage_far"
LOCK_REGIO = "python -m mattini lock regio"
LOCK_FAR = "python -m mattini lock farphoto"
COMMAND = re.compile(r"python -m mattini (?:(?:lock|download) )?[a-z]+")
DESIGN = "design's step"


def _copy_generated(tmp_path: Path, *, leave_out: tuple[str, ...] = ()) -> Path:
    out = tmp_path / "generated"
    shutil.copytree(
        GENERATED,
        out,
        ignore=shutil.ignore_patterns("manifest.json", *leave_out),
    )
    return out


def _manifest_kwargs(out: Path, **overrides) -> dict:
    kwargs = {
        "out_dir": out,
        "config_path": FIXTURE / "world.json",
        "datasets_path": FIXTURE / "datasets.json",
        "lock_path": FIXTURE / "datasets.lock.json",
        "alpine_config_path": FIXTURE / "alpine.json",
        "surroundings_config_path": FIXTURE / "surroundings.json",
        "shadows_config_path": FIXTURE / "shadows.json",
    }
    kwargs.update(overrides)
    return kwargs


def _named(message: str) -> set[str]:
    named = set(COMMAND.findall(message))
    if "design recomputes" in message:
        named.add(DESIGN)
    return named


def _write_json(path: Path, data: object) -> Path:
    path.write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")
    return path


def _stand_in_out(tmp_path: Path, area: str = "village") -> Path:
    out = tmp_path / "out"
    (out / "alpine").mkdir(parents=True, exist_ok=True)
    (out / "alpine" / f"{area}.json").write_text("{}\n", encoding="utf-8")
    return out


# ------------------------------------------------------------------- V070-05-O1 & F-01


@pytest.mark.parametrize(
    "kind",
    ["missing", "directory", "invalid-json", "non-dict", "malformed-other-dataset"],
)
def test_alpine_only_built_validates_lock_via_load_lock(tmp_path, kind):
    """V070-05-O1 / F-01: missing/unreadable/invalid/malformed lock raises LockError, not AlpineError."""
    out = _copy_generated(tmp_path)
    if kind == "missing":
        bad_lock = tmp_path / "missing.lock.json"
    elif kind == "directory":
        bad_lock = tmp_path / "dir.lock.json"
        bad_lock.mkdir()
    elif kind == "invalid-json":
        bad_lock = tmp_path / "bad.lock.json"
        bad_lock.write_text("{not valid json", encoding="utf-8")
    elif kind == "non-dict":
        bad_lock = tmp_path / "list.lock.json"
        bad_lock.write_text("[]", encoding="utf-8")
    else:
        lock = json.loads((FIXTURE / "datasets.lock.json").read_bytes())
        lock["datasets"]["swissalti3d"] = {
            "collection": "ch.swisstopo.swissalti3d",
            "edition": "2024",
            "resolution_m": 0.5,
            "tiles": {"2623-1096": {"file": "a.tif", "sha256": "0" * 64, "size_bytes": 1}},
        }
        bad_lock = _write_json(tmp_path / "malformed.lock.json", lock)

    with pytest.raises(LockError) as refusal:
        build_manifest(**_manifest_kwargs(out, lock_path=bad_lock))
    text = str(refusal.value)
    assert str(bad_lock) in text, text
    for cmd in LOCK_COMMANDS:
        assert cmd in text, (cmd, text)

    with pytest.raises(LockError):
        write_manifest(**_manifest_kwargs(out, lock_path=bad_lock))
    assert not (out / "manifest.json").exists()


def test_cli_manifest_with_alpine_only_and_corrupt_lock_prints_lock_error(
    tmp_path, monkeypatch, capsys
):
    out = _copy_generated(tmp_path)
    bad_lock = tmp_path / "datasets.lock.json"
    bad_lock.write_text("{bad json", encoding="utf-8")
    monkeypatch.setattr(
        cli,
        "write_manifest",
        functools.partial(
            write_manifest,
            config_path=FIXTURE / "world.json",
            datasets_path=FIXTURE / "datasets.json",
            lock_path=bad_lock,
            alpine_config_path=FIXTURE / "alpine.json",
            surroundings_config_path=FIXTURE / "surroundings.json",
            shadows_config_path=FIXTURE / "shadows.json",
        ),
    )
    status = cli.main(["manifest", "--out", str(out)])
    captured = capsys.readouterr()
    assert status == 1 and captured.out == ""
    lines = captured.err.splitlines()
    assert len(lines) == 1 and lines[0].startswith("mattini: error: "), captured.err
    assert str(bad_lock) in lines[0]
    assert "python -m mattini lock regio" in lines[0]
    assert not (out / "manifest.json").exists()


# ------------------------------------------------------------------- F-02: check order


@pytest.fixture(params=["real-inspect", "stand-in-inspect"])
def alpine_inspect_mode(request, monkeypatch):
    if request.param == "stand-in-inspect":

        def fail_if_reached(*args, **kwargs):
            raise AssertionError("manifest reached alpine.inspect_alpine before pre-checks")

        monkeypatch.setattr(alpine, "inspect_alpine", fail_if_reached)
    return request.param


@pytest.mark.parametrize("part", ["heights", "colour", "shadows"])
def test_alpine_world_sha256_checked_before_lock_fit_and_inspect(
    tmp_path, part, alpine_inspect_mode
):
    """Step 1: stale world_sha256 in any part is refused before reading lock or inspect_alpine."""
    out = _copy_generated(tmp_path)
    alp = json.loads((FIXTURE / "alpine.json").read_bytes())
    if part == "heights":
        alp["areas"]["fixture"]["computed_for"]["world_sha256"] = "0" * 64
    else:
        alp["areas"]["fixture"][part]["computed_for"]["world_sha256"] = "0" * 64
    alp_path = _write_json(tmp_path / "alpine.json", alp)
    # Also shrink surroundings margin and pass a missing lock path: world check still wins.
    sur = json.loads((FIXTURE / "surroundings.json").read_bytes())
    sur["areas"]["fixture"]["margin_m"] = 0
    sur_path = _write_json(tmp_path / "surroundings.json", sur)

    with pytest.raises(AlpineError) as refusal:
        build_manifest(
            **_manifest_kwargs(
                out,
                alpine_config_path=alp_path,
                surroundings_config_path=sur_path,
                lock_path=tmp_path / "no-such-lock.json",
            )
        )
    text = str(refusal.value)
    assert f"({part})" in text and "config/alpine.json" in text
    assert _named(text) == {DESIGN}, text


def test_edited_surroundings_margin_fails_with_lock_regio_before_box_check(
    tmp_path, alpine_inspect_mode
):
    """F-02 harm 1: edited surroundings margin_m refuses with `lock regio`, not box containment."""
    out = _copy_generated(tmp_path)
    sur = json.loads((FIXTURE / "surroundings.json").read_bytes())
    sur["areas"]["fixture"]["margin_m"] = 0
    sur_path = _write_json(tmp_path / "surroundings.json", sur)

    with pytest.raises(AlpineError) as refusal:
        build_manifest(**_manifest_kwargs(out, surroundings_config_path=sur_path))
    text = str(refusal.value)
    assert _named(text) == {LOCK_REGIO}, text
    assert "must lie inside" not in text


@pytest.mark.parametrize(
    ("dataset", "new_res", "expected_cmd"),
    [
        (REGIO, 5, LOCK_REGIO),
        (FAR, 1, LOCK_FAR),
    ],
)
def test_edited_datasets_resolution_fails_with_lock_command_before_alignment_check(
    tmp_path, dataset, new_res, expected_cmd, alpine_inspect_mode
):
    """F-02 harm 2: edited datasets.json resolution_m refuses with `lock <x>`, not cell alignment."""
    out = _copy_generated(tmp_path)
    ds = json.loads((FIXTURE / "datasets.json").read_bytes())
    ds["datasets"][dataset]["resolution_m"] = new_res
    ds_path = _write_json(tmp_path / "datasets.json", ds)

    with pytest.raises(AlpineError) as refusal:
        build_manifest(**_manifest_kwargs(out, datasets_path=ds_path))
    text = str(refusal.value)
    assert _named(text) == {expected_cmd}, text
    assert "must equal" not in text


def test_unfitting_far_lock_runs_before_expected_columns_and_inputs_sha256(
    tmp_path, alpine_inspect_mode
):
    """Step 2 (`fit_problem`) runs before `inputs_sha256` and before `expected_columns`."""
    out = _copy_generated(tmp_path)
    lock = json.loads((FIXTURE / "datasets.lock.json").read_bytes())
    lock["datasets"][FAR]["absent"] = sorted([*lock["datasets"][FAR]["absent"], "2700-1200"])
    lock_path = write_lock(lock, tmp_path / "datasets.lock.json")

    alp = json.loads((FIXTURE / "alpine.json").read_bytes())
    alp["areas"]["fixture"]["expected_columns"] = 999
    alp["areas"]["fixture"]["computed_for"]["inputs_sha256"] = "a" * 64
    alp_path = _write_json(tmp_path / "alpine.json", alp)

    with pytest.raises(AlpineError) as refusal:
        build_manifest(**_manifest_kwargs(out, lock_path=lock_path, alpine_config_path=alp_path))
    text = str(refusal.value)
    assert _named(text) == {LOCK_FAR}, text


def test_regio_fit_runs_before_farphoto_fit_and_is_exact_fit_problem_text(
    tmp_path, alpine_inspect_mode
):
    """Sorted step 2 checks `swissaltiregio` before `swissimage_far`, with exact `fit_problem` text."""
    out = _copy_generated(tmp_path)
    lock = json.loads((FIXTURE / "datasets.lock.json").read_bytes())
    lock["datasets"][REGIO]["edition"] = "2019-01"
    lock["datasets"][FAR]["edition"] = "2020"
    lock_path = write_lock(lock, tmp_path / "datasets.lock.json")

    world = load_world(FIXTURE / "world.json")
    datasets = json.loads((FIXTURE / "datasets.json").read_bytes())["datasets"]
    sur = json.loads((FIXTURE / "surroundings.json").read_bytes())
    wanted = fit_problem(lock, datasets, world, "fixture", REGIO, surroundings=sur)
    assert wanted and LOCK_REGIO in wanted

    with pytest.raises(AlpineError) as refusal:
        build_manifest(**_manifest_kwargs(out, lock_path=lock_path))
    assert str(refusal.value) == wanted
    assert _named(str(refusal.value)) == {LOCK_REGIO}


def test_farphoto_fit_runs_before_heights_inputs_sha256(tmp_path, alpine_inspect_mode):
    """All step-2 fits (`REGIO`, `FARPHOTO`) run before any step-3 `inputs_sha256` check."""
    out = _copy_generated(tmp_path)
    lock = json.loads((FIXTURE / "datasets.lock.json").read_bytes())
    lock["datasets"].pop(FAR)
    lock_path = _write_json(tmp_path / "datasets.lock.json", lock)

    alp = json.loads((FIXTURE / "alpine.json").read_bytes())
    alp["areas"]["fixture"]["computed_for"]["inputs_sha256"] = "e" * 64
    alp_path = _write_json(tmp_path / "alpine.json", alp)

    with pytest.raises(AlpineError) as refusal:
        build_manifest(**_manifest_kwargs(out, lock_path=lock_path, alpine_config_path=alp_path))
    assert _named(str(refusal.value)) == {LOCK_FAR}


@pytest.mark.parametrize("part", ["heights", "colour", "shadows"])
def test_alpine_inputs_sha256_checked_before_expected_values_and_inspect(
    tmp_path, part, alpine_inspect_mode
):
    """Step 3 (`inputs_sha256`) runs for all 3 parts before step 5 (`alpine.inspect_alpine`)."""
    out = _copy_generated(tmp_path)
    alp = json.loads((FIXTURE / "alpine.json").read_bytes())
    alp["areas"]["fixture"]["expected_columns"] = 999
    if part == "heights":
        alp["areas"]["fixture"]["computed_for"]["inputs_sha256"] = "b" * 64
    else:
        alp["areas"]["fixture"][part]["computed_for"]["inputs_sha256"] = "b" * 64
    alp_path = _write_json(tmp_path / "alpine.json", alp)

    with pytest.raises(AlpineError) as refusal:
        build_manifest(**_manifest_kwargs(out, alpine_config_path=alp_path))
    text = str(refusal.value)
    assert "config/alpine.json" in text and "b" * 64 in text
    assert _named(text) == {DESIGN}, text


def test_fitting_lock_with_republished_tile_hash_names_design_before_inspect(
    tmp_path, alpine_inspect_mode
):
    """A fitting lock whose regio tile hash changed fails in step 3 before `inspect_alpine`."""
    out = _copy_generated(tmp_path)
    lock = json.loads((FIXTURE / "datasets.lock.json").read_bytes())
    first_tile = min(lock["datasets"][REGIO]["tiles"])
    lock["datasets"][REGIO]["tiles"][first_tile]["sha256"] = "cd" * 32
    lock_path = write_lock(lock, tmp_path / "datasets.lock.json")

    with pytest.raises(AlpineError) as refusal:
        build_manifest(**_manifest_kwargs(out, lock_path=lock_path))
    text = str(refusal.value)
    assert _named(text) == {DESIGN} and "config/alpine.json" in text


@pytest.mark.parametrize("missing_dataset", [REGIO, FAR])
def test_datasets_without_alpine_dataset_raises_alpine_error(
    tmp_path, missing_dataset, alpine_inspect_mode
):
    """DownloadError from `fit_problem` on missing dataset turns into `AlpineError`."""
    out = _copy_generated(tmp_path)
    ds = json.loads((FIXTURE / "datasets.json").read_bytes())
    del ds["datasets"][missing_dataset]
    ds_path = _write_json(tmp_path / "datasets.json", ds)

    with pytest.raises(AlpineError) as refusal:
        build_manifest(**_manifest_kwargs(out, datasets_path=ds_path))
    assert type(refusal.value) is AlpineError and not isinstance(refusal.value, RuntimeError)
    assert "config/datasets.json" in str(refusal.value)
    assert repr(missing_dataset) in str(refusal.value)


def test_surroundings_for_another_area_raises_alpine_error_before_inspect(
    tmp_path, alpine_inspect_mode
):
    """DownloadError from `fit_problem` when surroundings lacks alpine area turns into `AlpineError`."""
    out = _copy_generated(tmp_path)
    sur = json.loads((FIXTURE / "surroundings.json").read_bytes())
    sur["areas"] = {"elsewhere": sur["areas"].pop("fixture")}
    sur_path = _write_json(tmp_path / "surroundings.json", sur)

    with pytest.raises(AlpineError) as refusal:
        build_manifest(**_manifest_kwargs(out, surroundings_config_path=sur_path))
    assert type(refusal.value) is AlpineError
    assert "config/surroundings.json" in str(refusal.value)


def test_built_alpine_for_area_missing_from_world_raises_alpine_error(tmp_path):
    """When `area not in world.areas`, skip `fit_problem` (avoid WorldConfigError) and raise AlpineError."""
    world_data = json.loads((CONFIG / "world.json").read_bytes())
    world_data["areas"] = {"elsewhere": world_data["areas"].pop("village")}
    world_path = _write_json(tmp_path / "world.json", world_data)

    committed_world_sha = manifest_module.hashlib.sha256(
        (CONFIG / "world.json").read_bytes()
    ).hexdigest()
    new_world_sha = manifest_module.hashlib.sha256(world_path.read_bytes()).hexdigest()
    alp_text = (CONFIG / "alpine.json").read_text(encoding="utf-8")
    alp_path = tmp_path / "alpine.json"
    alp_path.write_text(
        alp_text.replace(committed_world_sha, new_world_sha),
        encoding="utf-8",
    )

    out = _stand_in_out(tmp_path, "village")
    with pytest.raises(AlpineError) as refusal:
        build_manifest(world_path, out, alpine_config_path=alp_path)
    assert type(refusal.value) is AlpineError
    assert "village" in str(refusal.value)


# ------------------------------------------------------------------- Vacuous gate T24_probe


def test_manifest_calls_alpine_inspect_alpine_on_module_with_validated_lock(tmp_path, monkeypatch):
    """T24_probe: monkeypatching `alpine.inspect_alpine` on the module intercepts built alpine check."""
    out = _copy_generated(tmp_path)
    seen = []
    sentinel = {"area": "fixture", "sentinel": "from-alpine-inspect"}

    def fake_inspect(
        out_dir_arg,
        alpine_cfg,
        sur_cfg,
        shd_cfg,
        world,
        world_sha,
        datasets,
        lock,
    ):
        seen.append((out_dir_arg, alpine_cfg, sur_cfg, shd_cfg, world, world_sha, datasets, lock))
        return sentinel

    monkeypatch.setattr(alpine, "inspect_alpine", fake_inspect)
    manifest = build_manifest(**_manifest_kwargs(out))
    assert manifest["alpine"] == sentinel
    assert len(seen) == 1
    assert isinstance(seen[0][7], dict)
    assert seen[0][7] == load_lock(FIXTURE / "datasets.lock.json")


# ------------------------------------------------------------------- Vacuous gate T19_brief


@pytest.mark.parametrize("lock_kind", ["missing", "corrupt"])
def test_without_built_alpine_lock_is_never_read(tmp_path, lock_kind):
    """T19_brief: when `alpine/<area>.json` is absent, missing or corrupt lock_path is ignored."""
    out = _copy_generated(tmp_path, leave_out=("fixture.json",))
    if lock_kind == "missing":
        bad_lock = tmp_path / "no-such-lock.json"
    else:
        bad_lock = tmp_path / "corrupt.lock.json"
        bad_lock.write_text("{not json", encoding="utf-8")

    manifest = build_manifest(**_manifest_kwargs(out, lock_path=bad_lock))
    assert manifest["alpine"] is None
    written = write_manifest(**_manifest_kwargs(out, lock_path=bad_lock))
    assert json.loads(written.read_bytes())["alpine"] is None


# ------------------------------------------------------------------- Vacuous gate T25_probe


def test_cli_alpine_passes_committed_world_datasets_and_lock(tmp_path):
    """T25_probe: `python -m mattini alpine` passes exact committed world, datasets, and lock."""
    record_file = tmp_path / "recorded.json"
    driver = """
import json, sys
from pathlib import Path
import mattini.__main__ as cli
from mattini import alpine, download

def no_network(*args, **kwargs):
    raise AssertionError("network reached")

download.urllib_fetch_json = no_network
download.urllib_fetch_file = no_network

def record(world, datasets, lock, alpine_cfg, sur_cfg, shd_cfg, raw_root, out_dir, *, progress=None):
    Path(sys.argv[1]).write_text(json.dumps({
        "world_path": str(world.path),
        "world_origin": [world.origin_e, world.origin_n, world.height_offset],
        "world_areas": {k: list(v) for k, v in world.areas.items()},
        "datasets": datasets,
        "lock": lock,
    }), encoding="utf-8")
    return {}

alpine.build_alpine = record
sys.exit(cli.main(["alpine", "--raw", sys.argv[2], "--out", sys.argv[3]]))
"""
    raw, out = tmp_path / "raw", tmp_path / "out"
    raw.mkdir()
    done = subprocess.run(
        [sys.executable, "-c", driver, str(record_file), str(raw), str(out)],
        capture_output=True,
        text=True,
        cwd=tmp_path,
        timeout=120,
        check=False,
    )
    assert done.returncode == 0, done.stderr
    recorded = json.loads(record_file.read_text(encoding="utf-8"))
    committed_world = load_world()
    assert recorded["world_path"] == str(committed_world.path)
    assert recorded["world_origin"] == [
        committed_world.origin_e,
        committed_world.origin_n,
        committed_world.height_offset,
    ]
    assert recorded["world_areas"] == {k: list(v) for k, v in committed_world.areas.items()}
    assert recorded["datasets"] == load_datasets()
    assert recorded["lock"] == load_lock(LOCK_PATH)
