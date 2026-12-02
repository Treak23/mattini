"""Pinning tests for brief v0.7.0-08: export.sh, release.yml, RELEASE.md and release_notes.md
wire the alpine ring and XDG isolation cleanly."""

import hashlib
import json
import platform
import re
import struct

import fake_tools
import pytest

REPO = fake_tools.REPO
EXPORT = REPO / "tools" / "export.sh"
RELEASE_MD = REPO / "docs" / "RELEASE.md"
NOTES_MD = REPO / "tools" / "release_notes.md"
ALPINE_CFG = REPO / "config" / "alpine.json"

ALPINE_FILES = {
    "village.f32": bytes(range(64)),
    "village.json": b'{"a stand-in alpine description": true}\n',
    "village_shadows.png": b"\x89PNG\r\n\x1a\n stand-in",
}
ALPINE_JPG = b"\xff\xd8 stand-in alpine JPEG \xff\xd9"
KEEP_IMPORT = b'[remap]\n\nimporter="keep"\n'

linux_bash = pytest.mark.skipif(
    fake_tools.BASH is None or platform.system() != "Linux",
    reason="tools/export.sh runs on Linux with bash",
)


def _pack_directory(path):
    data = path.read_bytes()
    _, directory = struct.unpack_from("<QQ", data, 24)
    (count,) = struct.unpack_from("<I", data, directory)
    at, entries = directory + 4, {}
    for _ in range(count):
        (length,) = struct.unpack_from("<I", data, at)
        name = data[at + 4 : at + 4 + length].rstrip(b"\0").decode("utf-8")
        _, size = struct.unpack_from("<QQ", data, at + 4 + length)
        md5 = data[at + 20 + length : at + 36 + length].hex()
        entries[name.removeprefix("res://")] = (size, md5)
        at += 40 + length
    return entries


@linux_bash
def test_alpine_files_ship_in_mattini_pck_and_alpine_jpg_in_photo_pack(tmp_path):
    templates = tmp_path / "xdg" / "godot" / "export_templates" / "4.6.3.stable"
    root = fake_tools.export_tree(tmp_path, templates)
    gen = root / "game" / "assets" / "generated"
    alp = gen / "alpine"
    alp.mkdir()
    for name, data in ALPINE_FILES.items():
        (alp / name).write_bytes(data)
    (alp / "village_shadows.png.import").write_bytes(KEEP_IMPORT)
    (gen / "photo" / "village_alpine.jpg").write_bytes(ALPINE_JPG)
    (gen / "photo" / "village_alpine.jpg.import").write_bytes(KEEP_IMPORT)

    done = fake_tools.run_export(tmp_path, root, fake_tools.start_output())
    assert done.returncode == 0, done.stdout[-3000:]
    for folder in ("linux", "windows"):
        build = root / "build" / folder
        main_pck = _pack_directory(build / "mattini.pck")
        for name, data in ALPINE_FILES.items():
            assert main_pck.get(f"assets/generated/alpine/{name}") == (
                len(data),
                hashlib.md5(data).hexdigest(),
            )
        assert not any(p.endswith(".import") for p in main_pck)
        photo_pck = _pack_directory(build / "mattini-photo.pck")
        assert photo_pck.get("assets/generated/photo/village_alpine.jpg") == (
            len(ALPINE_JPG),
            hashlib.md5(ALPINE_JPG).hexdigest(),
        )
        assert not any(p.endswith(".import") for p in photo_pck)


def test_alpine_heights_size_is_under_unpacked_limit():
    text = EXPORT.read_text(encoding="utf-8")
    limit = int(re.search(r"^UNPACKED_LIMIT_BYTES=(\d+)$", text, re.MULTILINE).group(1))
    village = json.loads(ALPINE_CFG.read_text(encoding="utf-8"))["areas"]["village"]
    assert village["expected_columns"] * village["expected_rows"] * 4 < limit


def test_export_isolates_xdg_config_and_cache_in_scratch():
    text = EXPORT.read_text(encoding="utf-8")
    assert text.count('XDG_CONFIG_HOME="$SCRATCH/config"') >= 2
    assert text.count('XDG_CACHE_HOME="$SCRATCH/cache"') >= 2


def test_section_c_names_alpine_hashes_and_startup_line():
    text = RELEASE_MD.read_text(encoding="utf-8")
    sec_c = text[text.index("\n## C. ") : text.index("\n## ", text.index("\n## C. ") + 1)]
    village = json.loads(ALPINE_CFG.read_text(encoding="utf-8"))["areas"]["village"]
    for sha in (
        village["expected_sha256"],
        village["colour"]["expected_pixels_sha256"],
        village["colour"]["expected_sha256"],
        village["shadows"]["expected_pixels_sha256"],
        village["shadows"]["expected_png_sha256"],
    ):
        assert f"`{sha[:8]}…`" in sec_c, f"§C names {sha[:8]}…"
    assert "config/alpine.json" in sec_c
    flat = " ".join(sec_c.split())
    assert "alpine village loaded, 1601 x 1201 vertices at 10 m, colour 8000 x 6000 at 2 m" in flat
    assert "eleven startup lines" in flat


def test_release_notes_mention_alpine_ring():
    text = NOTES_MD.read_text(encoding="utf-8")
    assert "60 km x 50 km" in text and "10 m" in text and "466-tile" in text
