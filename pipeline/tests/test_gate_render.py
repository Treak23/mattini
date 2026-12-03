"""Tests for brief M3-R1-fix-3: what tools/gate.sh's render step requires and refuses.

Pinned decisions (CLAUDE.md, the standard gate; brief M3-R1-fix-3, Decisions 1 and 3; the flow
script and the fixed frame rate from brief v0.5.0-09; the SKIPPED line's words from brief
v0.5.0-12: the water class, not "the classes", and whether the crowns are drawn):
tools/gate.sh, run as the owner runs it (here in a scratch tree, fake_tools.py: a stand-in
Godot whose render scripts print the lines a test gives them, a stand-in xvfb-run, or none):
- where xvfb-run is not on PATH the step fails, naming xvfb-run and MATTINI_SKIP_RENDER=1, and
  runs no script; with MATTINI_SKIP_RENDER=1 it prints the SKIPPED line, to the log and to the
  terminal, and the gate passes; only the value 1 skips;
- where xvfb-run is found the step runs the four scripts whatever the variable says, and says
  that it is set;
- every script runs with --fixed-fps 60 (render_flow.gd's two frames are a known time apart only
  so: brain.md H29), the flow's after the lift's and before the trees';
- it passes only when every check prints its "RENDER <check>: PASS" line (photo, classes,
  lift since brief M4-06, flow since brief v0.5.0-09, trees) and none a "RENDER ...: FAIL" line,
  the script exits 0, and no Godot error line
  appears that the allowlist does not except (a global entry does; one scoped to a GUT script
  does not: it applies in the GUT step only);
- it is the last step.

Each case differs from the positive control in one respect. The mutations that prove these
tests are in the brief's Findings.

Does NOT prove: that the real scripts' numbers hold or that a mutated shader fails them (the
briefs' mutation rows, run on the real render); that Godot honours --fixed-fps (render_flow.gd
checks its own frame steps); what a machine without Mesa but with
xvfb-run prints (the scripts' own result lines are missing there, which is the refusal tested
below as a missing line); anything on Windows (these tests run where bash is, and skip
elsewhere).
"""

import os
import shutil
import stat
import subprocess
import sys

import pytest
from fake_tools import BASH, FAKE_XVFB, REPO, calls, gate_tree, gut_output, run_gate

pytestmark = pytest.mark.skipif(
    BASH is None or sys.platform != "linux", reason="runs tools/gate.sh with bash, on Linux"
)

ALPHA = ("res://tests/test_alpha.gd", [("test_one", [])])
PASSED = "== gate: all steps passed"
FAILED = "== gate: FAILED at step: render"
SKIPPED = (
    "== render: SKIPPED (MATTINI_SKIP_RENDER=1): where the photo, the water class, the lift and "
    "the bridges land, which way the ripples drift, distant terrain and shadows and surroundings "
    "cut, lift, skirt and rock are not checked"
)
PHOTO = "RENDER photo: PASS correlation 0.9761"
CLASSES = "RENDER classes: PASS agreement 83091 of 83427"
LIFT = "RENDER lift: PASS correlation 1.0000"
FLOW = "RENDER flow: PASS the ripples' shift in 0.25 s"
BRIDGES = "RENDER bridges: PASS changed_samples=412 max_diff=0.3120"
INFRASTRUCTURE = (
    "RENDER infrastructure: PASS day_concrete_lum=197.9 night_amber_lum=248.0 "
    "night_green_lum=226.3 labels=2 label_px=426"
)
DISTANCE = "RENDER distance: PASS visible at 2 km (8420 px), 6 km (2140 px), 25 km (420 px)"
SURROUNDINGS = "RENDER surroundings: PASS cut=0/45698px lift_corr=1.0000"
SCRIPT = "--rendering-method gl_compatibility --resolution 1280x720 -s res://tests/render/"
FIXED = "--audio-driver Dummy --fixed-fps 60 --rendering-method"


def _gate(tmp_path, *, allowlist="", **kwargs):
    root = gate_tree(tmp_path, ["test_alpha.gd"], allowlist)
    return run_gate(tmp_path, root, gut_output([ALPHA]), **kwargs)


def _passes(done):
    assert done.returncode == 0 and PASSED in done.stdout, done.stdout[-3000:]


def _fails_at_render(done):
    assert done.returncode != 0 and PASSED not in done.stdout, done.stdout[-3000:]
    assert FAILED in done.stdout, done.stdout[-3000:]


def _scripts_run(tmp_path):
    return [line for line in calls(tmp_path) if line.startswith("xvfb-run") and SCRIPT in line]


def test_five_passing_scripts_pass_and_each_runs_under_xvfb_run(tmp_path):
    """Positive control: every case below differs from this run in one respect."""
    done = _gate(tmp_path)
    _passes(done)
    scripts = _scripts_run(tmp_path)
    names = [script.rsplit("/", 1)[-1] for script in scripts]
    assert names == [
        "render_photo.gd",
        "render_lift.gd",
        "render_flow.gd",
        "render_bridges.gd",
        "render_distance.gd",
        "render_surroundings.gd",
        "render_infrastructure.gd",
    ]
    photo, lift, flow, bridges, distance, surroundings, infrastructure = scripts
    for script in (photo, lift, flow, bridges, distance, surroundings, infrastructure):
        assert script.startswith("xvfb-run -d timeout --kill-after=10 180 "), script
        assert "--audio-driver Dummy" in script
    assert photo.endswith(SCRIPT + "render_photo.gd")
    assert lift.endswith(SCRIPT + "render_lift.gd")
    assert flow.endswith(SCRIPT + "render_flow.gd")
    assert bridges.endswith(SCRIPT + "render_bridges.gd")
    assert distance.endswith(SCRIPT + "render_distance.gd")
    assert surroundings.endswith(SCRIPT + "render_surroundings.gd")
    assert infrastructure.endswith(SCRIPT + "render_infrastructure.gd")
    assert PHOTO in done.stdout and CLASSES in done.stdout and LIFT in done.stdout
    assert FLOW in done.stdout and BRIDGES in done.stdout and DISTANCE in done.stdout
    assert SURROUNDINGS in done.stdout and INFRASTRUCTURE in done.stdout


@pytest.mark.parametrize(("auto_display", "expected_flag"), [("1", "-d"), ("0", "-a")])
def test_gate_selects_xvfb_flag_by_auto_display_support(tmp_path, auto_display, expected_flag):
    """tools/gate.sh passes -d when xvfb-run --help advertises --auto-display, else -a."""
    done = _gate(tmp_path, env={"FAKE_XVFB_AUTO_DISPLAY": auto_display})
    _passes(done)
    scripts = _scripts_run(tmp_path)
    assert len(scripts) == 7
    for script in scripts:
        assert script.startswith(f"xvfb-run {expected_flag} timeout --kill-after=10 180 "), script


@pytest.mark.parametrize(("auto_display", "expected_flag"), [("1", "-d"), ("0", "-a")])
def test_shot_selects_xvfb_flag_by_auto_display_support(tmp_path, auto_display, expected_flag):
    """tools/shot.sh passes -d when xvfb-run --help advertises --auto-display, else -a."""
    root = tmp_path / "repo"
    (root / "tools").mkdir(parents=True)
    (root / "game").mkdir()
    shot_sh = root / "tools" / "shot.sh"
    shutil.copy2(REPO / "tools" / "shot.sh", shot_sh)

    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    xvfb = bin_dir / "xvfb-run"
    xvfb.write_text(FAKE_XVFB, encoding="utf-8", newline="\n")
    xvfb.chmod(xvfb.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)

    godot = bin_dir / "godot"
    godot.write_text(
        """#!/usr/bin/env bash
printf 'godot %s\\n' "$*" >> "$FAKE_CALLS"
out_dir="${@: -2:1}"
mkdir -p "$out_dir"
printf 'jpg' > "$out_dir/start.jpg"
""",
        encoding="utf-8",
        newline="\n",
    )
    godot.chmod(godot.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)

    manifest = tmp_path / "manifest.json"
    manifest.write_text("{}", encoding="utf-8")
    out_dir = tmp_path / "shots"
    env = dict(os.environ)
    env.update(
        PATH=f"{bin_dir}{os.pathsep}{env.get('PATH', '')}",
        GODOT=str(godot),
        FAKE_CALLS=str(tmp_path / "calls.txt"),
        FAKE_XVFB_AUTO_DISPLAY=auto_display,
    )
    done = subprocess.run(
        [BASH, str(shot_sh), str(manifest), str(out_dir), "start"],
        cwd=tmp_path,
        env=env,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        timeout=60,
        check=False,
    )
    assert done.returncode == 0, done.stdout
    shot_calls = [
        line
        for line in calls(tmp_path)
        if line.startswith("xvfb-run ") and "-s res://tools/shot.gd" in line
    ]
    assert len(shot_calls) == 1, calls(tmp_path)
    assert shot_calls[0].startswith(f"xvfb-run {expected_flag} timeout --kill-after=10 300 "), (
        shot_calls[0]
    )


def test_every_script_runs_at_a_fixed_60_frames_per_second(tmp_path):
    """Shader TIME is the drawn frames / 60 only under --fixed-fps 60 (brain.md H29): without it
    render_flow.gd's two frames are not a known time apart."""
    _passes(_gate(tmp_path))
    scripts = _scripts_run(tmp_path)
    assert scripts, "no render script ran"
    for script in scripts:
        assert FIXED in script, f"not at --fixed-fps 60: {script}"
        assert script.count("--fixed-fps") == 1, script


def test_the_render_step_comes_after_gdformat_and_last(tmp_path):
    done = _gate(tmp_path)
    steps = [line for line in done.stdout.splitlines() if line.startswith("== gate: step: ")]
    assert steps[-2:] == ["== gate: step: gdformat --check", "== gate: step: render"], steps


# ---------------------------------------------------------------- xvfb-run and the skip


def test_without_xvfb_run_the_step_fails_naming_it_and_the_skip(tmp_path):
    done = _gate(tmp_path, xvfb=False)
    _fails_at_render(done)
    refusal = [line for line in done.stdout.splitlines() if "xvfb-run is missing" in line]
    assert len(refusal) == 1, done.stdout[-3000:]
    assert "MATTINI_SKIP_RENDER=1" in refusal[0]
    assert "SKIPPED" not in done.stdout
    assert _scripts_run(tmp_path) == []


def test_with_the_variable_set_to_1_and_no_xvfb_run_the_step_is_skipped_and_says_so(tmp_path):
    done = _gate(tmp_path, xvfb=False, env={"MATTINI_SKIP_RENDER": "1"})
    _passes(done)
    assert SKIPPED in done.stdout.splitlines()
    assert _scripts_run(tmp_path) == []
    # on the terminal as well as in the log: the gate's stdout is redirected, its stderr is not
    assert done.stdout.splitlines().count(SKIPPED) == 2


@pytest.mark.parametrize("value", ["", "0", "true", "yes", " 1", "1 "])
def test_only_the_value_1_skips(tmp_path, value):
    done = _gate(tmp_path, xvfb=False, env={"MATTINI_SKIP_RENDER": value})
    _fails_at_render(done)
    assert "SKIPPED" not in done.stdout


def test_where_xvfb_run_is_found_the_variable_changes_nothing(tmp_path):
    done = _gate(tmp_path / "passing", env={"MATTINI_SKIP_RENDER": "1"})
    _passes(done)
    assert len(_scripts_run(tmp_path / "passing")) == 7
    assert "SKIPPED" not in done.stdout
    assert "MATTINI_SKIP_RENDER=1 is set but xvfb-run is here" in done.stdout
    failing = _gate(
        tmp_path / "failing",
        render={"render_bridges": ["RENDER bridges: FAIL bridge deck not visibly drawn"]},
        render_status=1,
        env={"MATTINI_SKIP_RENDER": "1"},
    )
    _fails_at_render(failing)


# ---------------------------------------------------------------- what a script must print


@pytest.mark.parametrize(
    ("script", "lines", "missing"),
    [
        ("render_photo", [PHOTO], "classes"),
        ("render_photo", [CLASSES], "photo"),
        ("render_photo", [], "photo"),
        ("render_lift", [], "lift"),
        ("render_lift", ["RENDER lift: PASSED"], "lift"),
        ("render_lift", [PHOTO, CLASSES], "lift"),
        ("render_flow", [], "flow"),
        ("render_flow", ["RENDER flow: PASSED"], "flow"),
        ("render_flow", [LIFT], "flow"),
        ("render_bridges", [], "bridges"),
        ("render_bridges", ["RENDER bridges: PASSED"], "bridges"),
        ("render_bridges", ["render bridges: PASS"], "bridges"),
        ("render_bridges", [" RENDER bridges: PASS"], "bridges"),
        ("render_bridges", ["RENDER photo: PASS"], "bridges"),
        ("render_distance", [], "distance"),
        ("render_distance", ["RENDER distance: PASSED"], "distance"),
        ("render_distance", [BRIDGES], "distance"),
        ("render_surroundings", [], "surroundings"),
        ("render_surroundings", ["RENDER surroundings: PASSED"], "surroundings"),
        ("render_surroundings", [DISTANCE], "surroundings"),
    ],
    ids=[
        "no-classes-line",
        "no-photo-line",
        "photo-script-prints-nothing",
        "lift-script-prints-nothing",
        "lift-near-miss-word",
        "lift-script-prints-the-photo-s-lines",
        "flow-script-prints-nothing",
        "flow-near-miss-word",
        "flow-script-prints-the-lift-s-line",
        "bridges-script-prints-nothing",
        "a-near-miss-word",
        "lower-case-prefix",
        "indented-line",
        "another-check-s-line",
        "distance-script-prints-nothing",
        "distance-near-miss-word",
        "distance-script-prints-bridges-line",
        "surroundings-script-prints-nothing",
        "surroundings-near-miss-word",
        "surroundings-script-prints-distance-line",
    ],
)
def test_a_check_that_printed_no_pass_line_fails(tmp_path, script, lines, missing):
    done = _gate(tmp_path, render={script: lines})
    _fails_at_render(done)
    assert f"'RENDER {missing}: PASS' line" in done.stdout, done.stdout[-3000:]


@pytest.mark.parametrize("status", [0, 1])
def test_a_fail_line_fails_the_step_whatever_the_status_and_the_pass_lines(tmp_path, status):
    """Exit status 0 with a PASS line and a FAIL line: a script that lost its exit code."""
    fail = "RENDER photo: FAIL correlation 0.0554 below 0.95; the photo reads better mirrored"
    done = _gate(tmp_path, render={"render_photo": [fail, PHOTO, CLASSES]}, render_status=status)
    _fails_at_render(done)
    assert fail in done.stdout
    if status == 0:
        assert "a render check failed" in done.stdout


def test_a_script_that_exits_non_zero_after_its_pass_lines_fails(tmp_path):
    """A timeout kills the script (exit 124): the lines it printed before do not pass it."""
    done = _gate(tmp_path, render_status=124)
    _fails_at_render(done)
    assert "exit status 124" in done.stdout


# ---------------------------------------------------------------- the engine's error lines


@pytest.mark.parametrize(
    "line",
    [
        'ERROR: Condition "status < 0" is true. Returning: ERR_CANT_OPEN',
        'SCRIPT ERROR: Parse Error: Identifier "x" not declared in the current scope.',
    ],
    ids=["engine-error", "script-error"],
)
def test_an_engine_error_line_fails_even_with_every_pass_line_printed(tmp_path, line):
    done = _gate(tmp_path, render={"render_bridges": [line, BRIDGES]})
    _fails_at_render(done)
    assert "error lines in the output" in done.stdout


def test_a_global_allowlist_entry_excepts_an_error_line_and_a_scoped_one_does_not(tmp_path):
    line = "ERROR: the harness printed this line on purpose"
    render = {"render_bridges": [line, BRIDGES]}
    entry = "the harness printed this line on purpose"
    done = _gate(tmp_path / "global", render=render, allowlist=f"{entry} # a test\n")
    _passes(done)
    scoped = f"{entry} @ res://tests/test_alpha.gd # a test\n"
    _fails_at_render(_gate(tmp_path / "scoped", render=render, allowlist=scoped))


def test_a_flow_fail_line_fails_the_step_after_its_pass_line(tmp_path):
    """The flow script printing a FAIL line (the ripples drifting upstream) besides a PASS line
    fails the step, though it exits 0."""
    fail = (
        "RENDER flow: FAIL east: -179.7° off the flow; the ripples' shift in 0.25 s (15 frames at "
        "60 fps) against each band's flow: east -179.7° off at 0.71 m/s"
    )
    done = _gate(tmp_path, render={"render_flow": [FLOW, fail]})
    _fails_at_render(done)
    assert fail in done.stdout
    assert "a render check failed" in done.stdout
