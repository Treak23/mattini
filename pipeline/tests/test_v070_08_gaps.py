"""Gap tests for brief v0.7.0-08 (Lesson 51; keeping the 6 pinned files byte-identical).

Closes standing findings and vacuous gates:
- V070-08-F1, V070-08-O2, V1, V2: runtime XDG isolation across every Godot/binary call in
  tools/export.sh (step 4 --export-release, step 4b pack.gd, step 6 mattini.x86_64) plus
  $SCRATCH/{data,config,cache} creation and EXIT cleanup under ambient XDG_* dirs.
- V070-08-F1, V070-08-O2, V3: runtime XDG isolation and cleanup in .github/workflows/release.yml
  `first import`.
- V070-08-F2, V070-08-O3: non-village asymmetric fractional alpine manifest fields and number()
  decimal formatting in tools/export.sh step 6 (disjoint from surroundings and real-village
  values).
- V4: tools/release_notes.md `## Placeholders and limits` section (never the attribution line)
  names the inner alpine ring dimensions, height spacing, and colour cell from config/alpine.json.
- V5: docs/RELEASE.md §C 0.7.0 manifest pair matches docs/briefs/v0.7.0-plan.md and §C names the
  0.7.0 alpine pack split (mattini.pck vs mattini-photo.pck).
- V6_pytest: game/export_presets.cfg matches tools/export.sh's PACKED_FOLDERS so alpine/* ships in
  mattini.pck and photo/village_alpine.jpg ships in mattini-photo.pck.

Does NOT prove: real Godot export or live GitHub Actions execution (docs/RELEASE.md §C release
gate proves those); Forward+ GPU rendering on the owner's PC.
"""

from __future__ import annotations

import configparser
import fnmatch
import json
import platform
import re
import shutil
import subprocess
import sys
from pathlib import Path

import fake_tools
import pytest
from test_export_startup_lines import LINES, MANIFEST, PACK_LINES, V, _run, _tree
from test_release_workflow import _steps
from test_v060_03_gaps import _bullet_and_command
from test_v060_12_notes import _section_text

REPO = fake_tools.REPO
EXPORT_SH = REPO / "tools" / "export.sh"
EXPORT_PRESETS = REPO / "game" / "export_presets.cfg"
RELEASE_MD = REPO / "docs" / "RELEASE.md"
PLAN_MD = REPO / "docs" / "briefs" / "v0.7.0-plan.md"
ALPINE_CFG = REPO / "config" / "alpine.json"

linux_bash = pytest.mark.skipif(
    fake_tools.BASH is None or platform.system() != "Linux",
    reason="runs bash scripts on Linux",
)

_XDG_LOGGER_PY = """import json, os, sys
d = os.environ.get("XDG_DATA_HOME")
c = os.environ.get("XDG_CONFIG_HOME")
ca = os.environ.get("XDG_CACHE_HOME")
with open(os.environ["XDG_LOG"], "a", encoding="utf-8") as f:
    f.write(json.dumps({
        "cmd": sys.argv[1],
        "args": sys.argv[2:],
        "data": d,
        "config": c,
        "cache": ca,
        "data_exists": bool(d) and os.path.isdir(d),
        "config_exists": bool(c) and os.path.isdir(c),
        "cache_exists": bool(ca) and os.path.isdir(ca),
    }) + "\\n")
"""

_GODOT_XDG_WRAPPER = r"""#!/usr/bin/env bash
"$FAKE_PYTHON" -c "$XDG_LOGGER_PY" "godot" "$@"
rc=0
"$(dirname "$0")/godot-stand-in" "$@" || rc=$?
args=("$@")
for ((i = 0; i < ${#args[@]}; i++)); do
	if [ "${args[$i]}" = "--export-release" ] && [ "${args[$((i + 1))]:-}" = "Linux" ]; then
		out="${args[$((i + 2))]}"
		if [ -f "$out" ]; then
			cat > "$out" << 'BIN'
#!/usr/bin/env bash
"$FAKE_PYTHON" -c "$XDG_LOGGER_PY" "mattini.x86_64" "$@"
cat "$FAKE_START_OUTPUT"
BIN
			chmod +x "$out"
		fi
	fi
done
exit "$rc"
"""

_FIRST_IMPORT_FAKE_GODOT = r"""#!/usr/bin/env bash
"$FAKE_PYTHON" -c "$XDG_LOGGER_PY" "godot" "$@"
echo "Godot Engine v4.6.3.stable - https://godotengine.org"
"""

NON_VILLAGE_ALPINE = {
    "area": "fixture",
    "colour_cell_m": 2.25,
    "colour_columns": 4004,
    "colour_rows": 3003,
    "columns": 801,
    "rows": 601,
    "spacing_m": 15.5,
}
NON_VILLAGE_ALPINE_LINE = (
    f"mattini {V}: alpine fixture loaded, 801 x 601 vertices at 15.5 m, "
    "colour 4004 x 3003 at 2.25 m"
)


def _assert_scratch_xdg(
    entry: dict,
    *,
    keys: tuple[str, ...],
    ambient: dict[str, Path],
    scratch_tmp: Path,
) -> Path:
    parents = set()
    for key in keys:
        val = entry[key]
        assert val, f"missing XDG_{key.upper()}_HOME on {entry['cmd']} {entry['args']}"
        assert val != str(ambient[key]), (
            f"leaked ambient XDG_{key.upper()}_HOME on {entry['cmd']} {entry['args']}"
        )
        assert entry[f"{key}_exists"] is True, (
            f"scratch {key} dir was not created before {entry['cmd']} {entry['args']}"
        )
        path = Path(val)
        assert path.is_relative_to(scratch_tmp), (
            f"{key}={val} is not under scratch TMPDIR {scratch_tmp}"
        )
        parents.add(path.parent)
    assert len(parents) == 1, f"XDG dirs do not share one scratch dir: {entry}"
    return parents.pop()


@linux_bash
def test_export_isolates_xdg_config_and_cache_at_runtime(tmp_path):
    """tools/export.sh isolates XDG_CONFIG_HOME and XDG_CACHE_HOME on step 4 (--export-release),
    and all three XDG_* dirs on step 4b (pack.gd) and step 6 (mattini.x86_64), creating them
    under $SCRATCH and removing $SCRATCH on exit."""
    ambient_data = tmp_path / "ambient_data"
    ambient_cfg = tmp_path / "ambient_config"
    ambient_cache = tmp_path / "ambient_cache"
    scratch_tmp = tmp_path / "scratch_tmp"
    for d in (ambient_data, ambient_cfg, ambient_cache, scratch_tmp):
        d.mkdir()
    ambient = {"data": ambient_data, "config": ambient_cfg, "cache": ambient_cache}

    templates = ambient_data / "godot" / "export_templates" / "4.6.3.stable"
    root = fake_tools.export_tree(tmp_path, templates)
    gen = root / "game" / "assets" / "generated"
    alp = gen / "alpine"
    alp.mkdir()
    (alp / "village.f32").write_bytes(bytes(range(64)))
    (alp / "village.json").write_bytes(b'{"a stand-in alpine description": true}\n')
    (alp / "village_shadows.png").write_bytes(b"\x89PNG\r\n\x1a\n stand-in")
    (gen / "photo" / "village_alpine.jpg").write_bytes(b"\xff\xd8 alpine \xff\xd9")

    bin_dir = fake_tools._stand_ins(tmp_path)
    shutil.move(bin_dir / "godot", bin_dir / "godot-stand-in")
    fake_tools._executable(bin_dir / "godot", _GODOT_XDG_WRAPPER)

    start = tmp_path / "start-output.txt"
    start.write_bytes(fake_tools.start_output().encode("utf-8"))
    xdg_log = tmp_path / "export_xdg.jsonl"
    env = fake_tools._env(
        tmp_path,
        bin_dir,
        FAKE_START_OUTPUT=start,
        XDG_LOG=xdg_log,
        XDG_LOGGER_PY=_XDG_LOGGER_PY,
        XDG_DATA_HOME=ambient_data,
        XDG_CONFIG_HOME=ambient_cfg,
        XDG_CACHE_HOME=ambient_cache,
        TMPDIR=scratch_tmp,
    )
    done = subprocess.run(
        [fake_tools.BASH, str(root / "tools" / "export.sh")],
        cwd=tmp_path,
        env=env,
        capture_output=True,
        text=True,
        timeout=120,
        check=False,
    )
    assert done.returncode == 0, done.stdout + done.stderr

    entries = [json.loads(line) for line in xdg_log.read_text(encoding="utf-8").splitlines()]
    exports = [e for e in entries if e["cmd"] == "godot" and "--export-release" in e["args"]]
    packs = [e for e in entries if e["cmd"] == "godot" and "res://tools/pack.gd" in e["args"]]
    starts = [e for e in entries if e["cmd"] == "mattini.x86_64"]

    assert len(exports) == 2, entries
    assert len(packs) == 2, entries
    assert len(starts) == 1, entries

    scratch_roots = set()
    for entry in exports:
        scratch_roots.add(
            _assert_scratch_xdg(
                entry, keys=("config", "cache"), ambient=ambient, scratch_tmp=scratch_tmp
            )
        )
        assert entry["data"] == str(ambient_data), (
            "step 4 must keep XDG_DATA_HOME so Godot locates export templates"
        )
    for entry in [*packs, *starts]:
        scratch_roots.add(
            _assert_scratch_xdg(
                entry,
                keys=("data", "config", "cache"),
                ambient=ambient,
                scratch_tmp=scratch_tmp,
            )
        )
    assert len(scratch_roots) == 1, f"expected one shared $SCRATCH dir: {scratch_roots}"
    assert list(scratch_tmp.iterdir()) == [], "tools/export.sh EXIT trap did not clean up $SCRATCH"


@linux_bash
def test_release_workflow_first_import_isolates_xdg_dirs(tmp_path):
    """release.yml's `first import` step isolates XDG_DATA_HOME, XDG_CONFIG_HOME, and
    XDG_CACHE_HOME into a temporary scratch dir and cleans it up on exit."""
    matching = [s for s in _steps() if s.get("name") == "first import"]
    assert len(matching) == 1, "expected one `first import` step in release.yml"
    run = matching[0]["run"]

    work = tmp_path / "repo"
    ext = work / "game" / "addons" / "dummy" / "dummy.gdextension"
    ext.parent.mkdir(parents=True)
    ext.write_text('[configuration]\nentry_symbol = "dummy_init"\n', encoding="utf-8")

    ambient_data = tmp_path / "ambient_data"
    ambient_cfg = tmp_path / "ambient_config"
    ambient_cache = tmp_path / "ambient_cache"
    scratch_tmp = tmp_path / "scratch_tmp"
    for d in (ambient_data, ambient_cfg, ambient_cache, scratch_tmp):
        d.mkdir()
    ambient = {"data": ambient_data, "config": ambient_cfg, "cache": ambient_cache}

    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    fake_tools._executable(bin_dir / "godot", _FIRST_IMPORT_FAKE_GODOT)

    xdg_log = tmp_path / "first_import_xdg.jsonl"
    env = {
        "PATH": f"{bin_dir}:/usr/bin:/bin",
        "FAKE_PYTHON": sys.executable,
        "XDG_LOG": str(xdg_log),
        "XDG_LOGGER_PY": _XDG_LOGGER_PY,
        "XDG_DATA_HOME": str(ambient_data),
        "XDG_CONFIG_HOME": str(ambient_cfg),
        "XDG_CACHE_HOME": str(ambient_cache),
        "TMPDIR": str(scratch_tmp),
    }
    done = subprocess.run(
        [fake_tools.BASH, "-e", "-o", "pipefail", "-c", run],
        cwd=work,
        env=env,
        capture_output=True,
        text=True,
        timeout=60,
        check=False,
    )
    assert done.returncode == 0, done.stdout + done.stderr

    entries = [json.loads(line) for line in xdg_log.read_text(encoding="utf-8").splitlines()]
    assert len(entries) == 1, entries
    assert entries[0]["args"] == ["--headless", "--path", "game", "--import"]
    _assert_scratch_xdg(
        entries[0],
        keys=("data", "config", "cache"),
        ambient=ambient,
        scratch_tmp=scratch_tmp,
    )
    assert list(scratch_tmp.iterdir()) == [], "`first import` EXIT trap did not clean up $xdg"
    ext_list = (work / "game" / ".godot" / "extension_list.cfg").read_text(encoding="utf-8")
    assert "res://addons/dummy/dummy.gdextension" in ext_list


@linux_bash
def test_non_village_asymmetric_fractional_alpine_startup_line_passes(tmp_path):
    """tools/export.sh step 6 computes alpine's startup line from manifest fields and number()
    even with a non-village area, asymmetric sizes, and fractional metre spacings."""
    manifest = {**MANIFEST, "alpine": NON_VILLAGE_ALPINE}
    root = _tree(tmp_path, manifest)
    lines = (*PACK_LINES, *LINES[:8], NON_VILLAGE_ALPINE_LINE)
    result = _run(tmp_path, root, lines)
    assert result.returncode == 0, result.stdout
    assert f"started: {NON_VILLAGE_ALPINE_LINE}" in result.stdout


@linux_bash
@pytest.mark.parametrize(
    "twin",
    [
        f"mattini {V}: alpine village loaded, 801 x 601 vertices at 15.5 m, colour 4004 x 3003 at 2.25 m",
        f"mattini {V}: alpine fixture loaded, 601 x 801 vertices at 15.5 m, colour 4004 x 3003 at 2.25 m",
        f"mattini {V}: alpine fixture loaded, 801 x 601 vertices at 15 m, colour 4004 x 3003 at 2.25 m",
        f"mattini {V}: alpine fixture loaded, 801 x 601 vertices at 15.5 m, colour 3003 x 4004 at 2.25 m",
        f"mattini {V}: alpine fixture loaded, 801 x 601 vertices at 15.5 m, colour 4004 x 3003 at 2 m",
        f"mattini {V}: alpine fixture loaded, 801 x 601 vertices at 15.5 m, colour 801 x 601 at 2.25 m",
        f"mattini {V}: alpine fixture loaded, 801 x 601 vertices at 15.5 m, colour 4004 x 3003 at 15.5 m",
        f"mattini {V}: alpine village loaded, 1601 x 1201 vertices at 10 m, colour 8000 x 6000 at 2 m",
        None,
    ],
    ids=[
        "wrong-area",
        "heights-swapped",
        "spacing-truncated",
        "colour-swapped",
        "colour-cell-truncated",
        "colour-size-the-heights",
        "colour-cell-the-spacing",
        "hardcoded-real-village",
        "missing",
    ],
)
def test_non_village_alpine_wrong_or_missing_line_fails(tmp_path, twin):
    manifest = {**MANIFEST, "alpine": NON_VILLAGE_ALPINE}
    root = _tree(tmp_path, manifest)
    expected = (*PACK_LINES, *LINES[:8], NON_VILLAGE_ALPINE_LINE)
    printed = [twin if line == NON_VILLAGE_ALPINE_LINE else line for line in expected]
    result = _run(tmp_path, root, [line for line in printed if line is not None])
    assert result.returncode != 0
    assert f"did not print its startup line: {NON_VILLAGE_ALPINE_LINE}" in result.stdout


def test_release_notes_placeholders_section_names_alpine_ring_from_config():
    """V4: check ## Placeholders and limits directly (never Credits attribution) against
    config/alpine.json dimensions and spacings."""
    village = json.loads(ALPINE_CFG.read_text(encoding="utf-8"))["areas"]["village"]
    box = village["expected_lv95_box"]
    e_km = (box["e_max"] - box["e_min"]) / 1000
    n_km = (box["n_max"] - box["n_min"]) / 1000
    spacing_m = village["spacing_m"]
    colour_cell_m = village["colour"]["cell_m"]
    section = _section_text()
    expected = (
        f"The inner alpine ring ({e_km:g} km x {n_km:g} km around the village) is drawn at "
        f"{spacing_m:g} m height spacing with {colour_cell_m:g} m colour"
    )
    assert expected in section, section


def test_release_md_section_c_manifest_pair_matches_v070_plan():
    """V5: docs/RELEASE.md §C's 0.7.0 manifest pair prose and inline command match
    docs/briefs/v0.7.0-plan.md's measured pair."""
    plan = PLAN_MD.read_text(encoding="utf-8")
    plan_bytes = re.search(r"- `manifest\.json` bytes: `(\d+)`", plan).group(1)
    plan_sha = re.search(r"- `manifest\.json` SHA-256: `([0-9a-f]{64})`", plan).group(1)
    grouped_bytes = f"{int(plan_bytes):,}".replace(",", "'")

    bullet, command = _bullet_and_command()
    prose = " ".join(bullet.replace(command, "").split())
    assert f"(0.7.0: {grouped_bytes} bytes, `{plan_sha}`" in prose, prose

    cmd_sizes = re.findall(r"(?<![\w.])(\d{4,})(?![\w.])", re.sub(r"[0-9a-f]{64}", "", command))
    cmd_shas = re.findall(r"(?<![0-9a-fA-F])[0-9a-f]{64}(?![0-9a-fA-F])", command)
    assert cmd_sizes == [plan_bytes, plan_bytes], cmd_sizes
    assert cmd_shas == [plan_sha], cmd_shas


def test_release_md_section_c_names_alpine_pack_shipping_and_sizes():
    """V5: docs/RELEASE.md §C documents 0.7.0 alpine pack shipping in mattini.pck and
    mattini-photo.pck."""
    text = RELEASE_MD.read_text(encoding="utf-8")
    sec_c = text[text.index("\n## C. ") : text.index("\n## ", text.index("\n## C. ") + 1)]
    bullets = [
        b for b in re.split(r"\n- \[ \] ", sec_c) if "Windows and Linux exports built by" in b
    ]
    assert len(bullets) == 1
    flat = " ".join(bullets[0].split())

    village = json.loads(ALPINE_CFG.read_text(encoding="utf-8"))["areas"]["village"]
    heights_bytes = village["expected_columns"] * village["expected_rows"] * 4
    grouped_heights = f"{heights_bytes:,}".replace(",", "'")

    for required in (
        "From 0.7.0 the alpine ring's three files ship in `mattini.pck`",
        f"`alpine/village.f32` {grouped_heights} bytes",
        "`village.json`",
        "`village_shadows.png`",
        "and `photo/village_alpine.jpg`",
        "ships in `mattini-photo.pck`",
    ):
        assert required in flat, f"missing {required!r} in §C export bullet"


def _filter_holds(filter_str: str, path: str) -> bool:
    for glob in filter_str.split(","):
        pattern = glob.strip()
        if not pattern:
            continue
        if fnmatch.fnmatchcase(path.lower(), pattern.lower()) or fnmatch.fnmatchcase(
            path.removeprefix("res://").lower(), pattern.lower()
        ):
            return True
    return False


def test_export_presets_include_alpine_in_main_pck_and_exclude_packed_folders():
    """V6_pytest: game/export_presets.cfg aligns with tools/export.sh PACKED_FOLDERS so
    alpine/* ships in mattini.pck and photo/village_alpine.jpg ships in mattini-photo.pck."""
    export_text = EXPORT_SH.read_text(encoding="utf-8")
    packed_match = re.search(r"^PACKED_FOLDERS=\(([^)]+)\)$", export_text, re.MULTILINE)
    assert packed_match, "tools/export.sh missing PACKED_FOLDERS"
    packed_folders = packed_match.group(1).split()

    cfg = configparser.ConfigParser()
    cfg.read(EXPORT_PRESETS, encoding="utf-8")
    presets = {}
    for section in cfg.sections():
        if section.startswith("preset.") and section.count(".") == 1:
            presets[json.loads(cfg[section]["name"])] = cfg[section]

    for preset_name in ("Linux", "Windows Desktop"):
        assert preset_name in presets, f"missing preset {preset_name}"
        sec = presets[preset_name]
        assert json.loads(sec["export_filter"]) == "all_resources"
        include = json.loads(sec["include_filter"])
        exclude = json.loads(sec["exclude_filter"])
        exclude_globs = [g.strip() for g in exclude.split(",")]
        for folder in packed_folders:
            assert f"assets/generated/{folder}/*" in exclude_globs, (preset_name, folder)
        for main_path in (
            "res://assets/generated/alpine/village.f32",
            "res://assets/generated/alpine/village.json",
            "res://assets/generated/alpine/village_shadows.png",
        ):
            assert _filter_holds(include, main_path), (preset_name, main_path)
            assert not _filter_holds(exclude, main_path), (preset_name, main_path)
        alpine_jpg = "res://assets/generated/photo/village_alpine.jpg"
        assert _filter_holds(include, alpine_jpg), preset_name
        assert _filter_holds(exclude, alpine_jpg), preset_name
