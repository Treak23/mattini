"""Pinning tests for brief v0.7.0-05: `python -m mattini alpine` on the command line."""

import copy
import json
import subprocess
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]

DRIVER = """
import copy, json, sys
from pathlib import Path
import mattini.__main__ as cli
from mattini import alpine, download

spec = json.loads(sys.argv[1])

def no_network(*args, **kwargs):
    raise AssertionError("the test reached for the network")

download.urllib_fetch_json = no_network
download.urllib_fetch_file = no_network
real_load = alpine.load_alpine_config
if spec.get("config_path"):
    def load_given(*args, **kwargs):
        return real_load(spec["config_path"])

    alpine.load_alpine_config = load_given
if spec.get("spacing_m") is not None:
    def load_marked(*args, **kwargs):
        data = copy.deepcopy(real_load(*args, **kwargs))
        (area,) = data["areas"].values()
        area["spacing_m"] = spec["spacing_m"]
        return data

    alpine.load_alpine_config = load_marked
if spec.get("interrupt"):
    def interrupted(*args, **kwargs):
        raise KeyboardInterrupt

    alpine.build_alpine = interrupted
if spec.get("record_to"):
    def record(
        world, datasets, lock, alpine_config, surroundings_config, shadows_config,
        raw_root, out_dir, *, progress=None
    ):
        Path(spec["record_to"]).write_text(json.dumps({
            "world": str(world.path),
            "datasets": sorted(datasets),
            "lock": sorted(lock["datasets"]),
            "alpine_config": alpine_config,
            "surroundings_config": surroundings_config,
            "shadows_config": shadows_config,
            "raw_root": str(raw_root),
            "out_dir": str(out_dir),
            "progress": callable(progress),
        }))
        return {}

    alpine.build_alpine = record
sys.exit(cli.main(spec["argv"]))
"""

PIPELINE_ORDER = [
    "lock",
    "download",
    "terrain",
    "buildings",
    "photo",
    "roofs",
    "surfaces",
    "bridges",
    "infrastructure",
    "surroundings",
    "farcolour",
    "alpine",
    "shadows",
    "sky",
    "manifest",
    "source",
    "derive",
    "stylized",
]


def _run(tmp_path, argv, **spec):
    spec["argv"] = argv
    return subprocess.run(
        [sys.executable, "-c", DRIVER, json.dumps(spec)],
        capture_output=True,
        text=True,
        cwd=tmp_path,
        timeout=120,
        check=False,
    )


def _one_line(done, status: int, prefix: str = "mattini: error: ") -> str:
    assert "Traceback" not in done.stderr and "KeyboardInterrupt" not in done.stderr, done.stderr
    assert done.returncode == status, (done.returncode, done.stderr)
    assert done.stdout == ""
    lines = done.stderr.splitlines()
    assert len(lines) == 1 and lines[0].startswith(prefix), done.stderr
    return lines[0]


def _argv(tmp_path):
    (tmp_path / "raw").mkdir(exist_ok=True)
    return ["alpine", "--raw", str(tmp_path / "raw"), "--out", str(tmp_path / "out")]


def test_the_help_lists_alpine_between_farcolour_and_shadows(tmp_path):
    done = _run(tmp_path, ["--help"])
    assert done.returncode == 0, done.stderr
    assert "{" + ",".join(PIPELINE_ORDER) + "}" in done.stdout, done.stdout


def test_alpine_without_its_downloads_is_one_error_line(tmp_path):
    line = _one_line(_run(tmp_path, _argv(tmp_path)), 1)
    assert "python -m mattini download regio" in line or (
        "python -m mattini download farphoto" in line
    ), line
    assert not (tmp_path / "out").exists()


def test_alpine_builds_with_committed_configs_then_writes_manifest(tmp_path):
    raw, out = tmp_path / "raw", tmp_path / "out"
    argv = ["alpine", "--raw", str(raw), "--out", str(out)]
    done = _run(tmp_path, argv, record_to=str(tmp_path / "called.json"))
    assert done.returncode == 0, done.stderr
    assert "Traceback" not in done.stderr
    assert done.stdout == f"{out / 'manifest.json'}\n"
    called = json.loads((tmp_path / "called.json").read_text())
    assert called["alpine_config"] == json.loads((REPO / "config" / "alpine.json").read_bytes())
    assert called["surroundings_config"] == json.loads(
        (REPO / "config" / "surroundings.json").read_bytes()
    )
    assert called["shadows_config"] == json.loads((REPO / "config" / "shadows.json").read_bytes())
    assert called["raw_root"] == str(raw) and called["out_dir"] == str(out)
    assert called["progress"] is True
    manifest = json.loads((out / "manifest.json").read_bytes())
    assert manifest["alpine"] is None


def test_alpine_reads_its_config_through_load_alpine_config(tmp_path):
    done = _run(tmp_path, _argv(tmp_path), record_to=str(tmp_path / "called.json"), spacing_m=10.5)
    assert done.returncode == 0, done.stderr
    cfg = json.loads((tmp_path / "called.json").read_text())["alpine_config"]
    assert copy.deepcopy(cfg)["areas"]["village"]["spacing_m"] == 10.5


def test_an_alpine_config_the_reader_refuses_is_one_error_line(tmp_path):
    data = json.loads((REPO / "config" / "alpine.json").read_bytes())
    data["areas"]["village"]["spacing_m"] = 10.5
    path = tmp_path / "alpine.json"
    path.write_text(json.dumps(data), encoding="utf-8")
    line = _one_line(_run(tmp_path, _argv(tmp_path), config_path=str(path)), 1)
    assert str(path) in line and "spacing_m" in line, line
    assert not (tmp_path / "out").exists()


def test_a_ctrl_c_in_alpine_names_the_command_to_run_again(tmp_path):
    line = _one_line(_run(tmp_path, _argv(tmp_path), interrupt=True), 130, prefix="mattini: ")
    assert "python -m mattini alpine" in line, line
