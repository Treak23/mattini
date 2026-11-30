"""Pinning tests for batch v0.7.0-01: XDG isolation in tool scripts and urllib_fetch_json retry.

Pinned decisions:
- `tools/gate.sh` (`run_godot` and `render_script`), `tools/shot.sh`, and `tools/release_checks.sh`
  (`run_game` and `check_live_log`) isolate `XDG_CONFIG_HOME` and `XDG_CACHE_HOME` alongside
  `XDG_DATA_HOME` inside their scratch/`$home` directory so Godot never writes into the user's or
  ambient XDG config/cache directories.
- `download.urllib_fetch_json` retries up to `download.ATTEMPTS` (2) on transient `FETCH_ERRORS`
  (excluding `urllib.error.HTTPError` with `400 <= code < 500` except `429`), plus `ValueError` and
  `http.client.HTTPException`, raising the final exception unchanged when all attempts fail.
"""

from __future__ import annotations

import http.client
import io
import json
import os
import stat
import subprocess
import sys
import urllib.error
import urllib.request
from pathlib import Path

import pytest
from fake_release import release_tree, run_checks
from fake_tools import BASH, gate_tree, gut_output

from mattini import download

REPO = Path(__file__).resolve().parents[2]
pytestmark_bash = pytest.mark.skipif(
    BASH is None or sys.platform != "linux", reason="runs bash scripts on Linux"
)


class _Reply(io.BytesIO):
    def __init__(self, body: bytes = b"") -> None:
        super().__init__(body)
        self.headers = http.client.HTTPMessage()


def _write_exec(path: Path, text: str) -> None:
    path.write_text(text, encoding="utf-8", newline="\n")
    path.chmod(path.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)


@pytestmark_bash
def test_gate_isolates_xdg_config_and_cache(tmp_path):
    """Both `run_godot` and `render_script` in tools/gate.sh override ambient XDG_CONFIG_HOME and
    XDG_CACHE_HOME to stay under the gate's scratch folder."""
    root = gate_tree(tmp_path, ["test_alpha.gd"])
    ambient_cfg = tmp_path / "ambient_cfg"
    ambient_cache = tmp_path / "ambient_cache"
    ambient_data = tmp_path / "ambient_data"
    xdg_log = tmp_path / "xdg_seen.jsonl"

    # Wrap fake godot via GODOT? run_gate overrides GODOT, so wrap xvfb-run / check gate_tree:
    # Actually we can test directly with a custom GODOT and uv in bin_dir.
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    _write_exec(
        bin_dir / "godot",
        """#!/usr/bin/env bash
python3 -c 'import json, os, sys
with open(os.environ["XDG_LOG"], "a") as f:
    f.write(json.dumps({"args": sys.argv[1:], "data": os.environ.get("XDG_DATA_HOME"), "config": os.environ.get("XDG_CONFIG_HOME"), "cache": os.environ.get("XDG_CACHE_HOME")}) + "\\n")
' "$@"
for arg in "$@"; do
  case "$arg" in
    --version) echo "4.6.3.stable.official.7d41c59c4"; exit 0 ;;
    addons/gut/gut_cmdln.gd) cat "$FAKE_GUT_OUTPUT"; exit 0 ;;
    res://tests/render/*.gd) name="${arg##*/}"; cat "$FAKE_RENDER_DIR/${name%.gd}.txt"; exit 0 ;;
  esac
done
exit 0
""",
    )
    _write_exec(bin_dir / "uv", "#!/usr/bin/env bash\nexit 0\n")
    _write_exec(
        bin_dir / "xvfb-run", '#!/usr/bin/env bash\n[ "${1:-}" = "-a" ] && shift\nexec "$@"\n'
    )
    from fake_tools import RENDER_PASSING, render_text

    gut = tmp_path / "gut.txt"
    gut.write_text(
        gut_output([("res://tests/test_alpha.gd", [("test_one", [])])]), encoding="utf-8"
    )
    render_dir = tmp_path / "render"
    render_dir.mkdir()
    for name, lines in RENDER_PASSING.items():
        (render_dir / f"{name}.txt").write_text(render_text(lines), encoding="utf-8")

    env = dict(os.environ)
    env.update(
        PATH=f"{bin_dir}{os.pathsep}{env.get('PATH', '')}",
        GODOT=str(bin_dir / "godot"),
        FAKE_GUT_OUTPUT=str(gut),
        FAKE_RENDER_DIR=str(render_dir),
        XDG_LOG=str(xdg_log),
        XDG_DATA_HOME=str(ambient_data),
        XDG_CONFIG_HOME=str(ambient_cfg),
        XDG_CACHE_HOME=str(ambient_cache),
    )
    done = subprocess.run(
        [BASH, str(root / "tools" / "gate.sh")],
        cwd=tmp_path,
        env=env,
        capture_output=True,
        text=True,
        timeout=120,
        check=False,
    )
    assert done.returncode == 0, done.stdout + done.stderr
    entries = [json.loads(line) for line in xdg_log.read_text(encoding="utf-8").splitlines()]
    assert len(entries) >= 5
    for entry in entries:
        for key, ambient in (
            ("data", str(ambient_data)),
            ("config", str(ambient_cfg)),
            ("cache", str(ambient_cache)),
        ):
            assert entry[key], f"missing {key} on {entry['args']}"
            assert entry[key] != ambient, f"leaked ambient {key} on {entry['args']}"


@pytestmark_bash
def test_shot_isolates_xdg_vars(tmp_path):
    """tools/shot.sh isolates XDG_DATA_HOME, XDG_CONFIG_HOME, and XDG_CACHE_HOME."""
    root = tmp_path / "repo"
    (root / "tools").mkdir(parents=True)
    (root / "game").mkdir()
    (root / "tools" / "shot.sh").write_text(
        (REPO / "tools" / "shot.sh").read_text(encoding="utf-8"), encoding="utf-8"
    )
    (root / "tools" / "shot.sh").chmod(0o755)
    manifest = tmp_path / "manifest.json"
    manifest.write_text("{}", encoding="utf-8")
    xdg_log = tmp_path / "shot_xdg.json"
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    _write_exec(
        bin_dir / "xvfb-run", '#!/usr/bin/env bash\n[ "${1:-}" = "-a" ] && shift\nexec "$@"\n'
    )
    _write_exec(
        bin_dir / "godot",
        """#!/usr/bin/env bash
python3 -c 'import json, os, sys
out_dir = sys.argv[-2]
with open(os.environ["XDG_LOG"], "w") as f:
    json.dump({"data": os.environ.get("XDG_DATA_HOME"), "config": os.environ.get("XDG_CONFIG_HOME"), "cache": os.environ.get("XDG_CACHE_HOME")}, f)
with open(os.path.join(out_dir, "start.jpg"), "wb") as f:
    f.write(b"jpg")
' "$@"
""",
    )
    ambient_cfg = str(tmp_path / "ambient_cfg")
    ambient_cache = str(tmp_path / "ambient_cache")
    ambient_data = str(tmp_path / "ambient_data")
    env = dict(os.environ)
    env.update(
        PATH=f"{bin_dir}{os.pathsep}{env.get('PATH', '')}",
        GODOT=str(bin_dir / "godot"),
        XDG_LOG=str(xdg_log),
        XDG_DATA_HOME=ambient_data,
        XDG_CONFIG_HOME=ambient_cfg,
        XDG_CACHE_HOME=ambient_cache,
    )
    out_dir = tmp_path / "shots"
    done = subprocess.run(
        [BASH, str(root / "tools" / "shot.sh"), str(manifest), str(out_dir), "start"],
        cwd=tmp_path,
        env=env,
        capture_output=True,
        text=True,
        timeout=60,
        check=False,
    )
    assert done.returncode == 0, done.stdout + done.stderr
    seen = json.loads(xdg_log.read_text(encoding="utf-8"))
    assert seen["data"] and seen["data"] != ambient_data
    assert seen["config"] and seen["config"] != ambient_cfg
    assert seen["cache"] and seen["cache"] != ambient_cache


@pytestmark_bash
def test_release_checks_isolates_xdg_config_and_cache(tmp_path):
    """tools/release_checks.sh sets XDG_CONFIG_HOME and XDG_CACHE_HOME under $home."""
    root = release_tree(tmp_path)
    game = root / "build" / "linux" / "mattini.x86_64"
    xdg_log = tmp_path / "release_xdg.jsonl"
    orig = game.read_text(encoding="utf-8")
    hook = (
        '\npython3 -c \'import json, os; open(os.environ["XDG_LOG"], "a").write('
        'json.dumps({"data": os.environ.get("XDG_DATA_HOME"), '
        '"config": os.environ.get("XDG_CONFIG_HOME"), '
        '"cache": os.environ.get("XDG_CACHE_HOME")}) + "\\n")\'\n'
    )
    game.write_text(
        orig.replace(
            'here="$(cd "$(dirname "$0")" && pwd -P)"\n',
            'here="$(cd "$(dirname "$0")" && pwd -P)"\n' + hook,
        ),
        encoding="utf-8",
    )
    game.chmod(0o755)
    ambient_cfg = str(tmp_path / "ambient_cfg")
    ambient_cache = str(tmp_path / "ambient_cache")
    done = run_checks(
        tmp_path,
        root,
        XDG_LOG=str(xdg_log),
        XDG_CONFIG_HOME=ambient_cfg,
        XDG_CACHE_HOME=ambient_cache,
    )
    assert done.returncode == 0, done.stdout
    entries = [json.loads(line) for line in xdg_log.read_text(encoding="utf-8").splitlines()]
    assert len(entries) >= 4
    for entry in entries:
        assert entry["data"]
        assert entry["config"] and entry["config"] != ambient_cfg
        assert entry["cache"] and entry["cache"] != ambient_cache
        assert entry["config"].startswith(entry["data"])
        assert entry["cache"].startswith(entry["data"])


@pytest.mark.parametrize(
    "exc_factory",
    [
        lambda: urllib.error.URLError("temporary dns glitch"),
        lambda: TimeoutError("timed out"),
        lambda: http.client.IncompleteRead(b"partial"),
        lambda: urllib.error.HTTPError(
            "https://example.invalid", 429, "Too Many Requests", {}, None
        ),
        lambda: urllib.error.HTTPError(
            "https://example.invalid", 503, "Service Unavailable", {}, None
        ),
        lambda: json.JSONDecodeError("bad json", "{", 1),
        lambda: ValueError("bad value"),
    ],
    ids=[
        "urlerror",
        "timeout",
        "http-incomplete",
        "http-429",
        "http-503",
        "json-decode",
        "value-error",
    ],
)
def test_urllib_fetch_json_retries_once_on_transient_errors(monkeypatch, exc_factory):
    assert download.ATTEMPTS == 2
    calls = 0

    def urlopen(request, timeout=None):
        nonlocal calls
        calls += 1
        if calls == 1:
            exc = exc_factory()
            if isinstance(exc, ValueError) and not isinstance(exc, urllib.error.HTTPError):
                return (
                    _Reply(b"{not-json") if isinstance(exc, json.JSONDecodeError) else _Reply(b"")
                )
            raise exc
        return _Reply(b'{"ok": true}')

    if exc_factory().__class__ is ValueError:
        orig_load = json.load

        def bad_once_load(fp):
            if calls == 1:
                raise ValueError("transient decode")
            return orig_load(fp)

        monkeypatch.setattr(json, "load", bad_once_load)

    monkeypatch.setattr(urllib.request, "urlopen", urlopen)
    assert download.urllib_fetch_json("https://example.invalid/item") == {"ok": True}
    assert calls == 2


@pytest.mark.parametrize("code", [400, 401, 403, 404, 410, 499])
def test_urllib_fetch_json_does_not_retry_non_429_4xx_http_errors(monkeypatch, code):
    calls = 0
    err = urllib.error.HTTPError("https://example.invalid", code, f"HTTP {code}", {}, None)

    def urlopen(request, timeout=None):
        nonlocal calls
        calls += 1
        raise err

    monkeypatch.setattr(urllib.request, "urlopen", urlopen)
    with pytest.raises(urllib.error.HTTPError) as raised:
        download.urllib_fetch_json("https://example.invalid/missing")
    assert calls == 1
    assert raised.value is err


def test_urllib_fetch_json_raises_final_exception_unchanged_after_attempts(monkeypatch):
    calls = 0
    first = urllib.error.URLError("first")
    second = urllib.error.HTTPError("https://example.invalid", 502, "Bad Gateway", {}, None)

    def urlopen(request, timeout=None):
        nonlocal calls
        calls += 1
        raise first if calls == 1 else second

    monkeypatch.setattr(urllib.request, "urlopen", urlopen)
    with pytest.raises(urllib.error.HTTPError) as raised:
        download.urllib_fetch_json("https://example.invalid/fail")
    assert calls == 2
    assert raised.value is second
