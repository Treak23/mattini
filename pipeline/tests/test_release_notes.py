"""Pinning tests for brief v0.5.0-06: the Release's notes carry every credit the game shows.

Pinned decisions (CLAUDE.md Hard Rule 3: every shared build shows `© swisstopo` and any
dataset-specific wording; SPEC §13 row 51: the stars' credit word for word, "Credit: ESA",
CC BY-NC 3.0 IGO and its URL; docs/RELEASE.md §A Attribution; brief v0.5.0-06 decision 5):
the committed template tools/release_notes.md, from which tools/release_pack.sh renders every
Release's notes, holds
- `© swisstopo`;
- each dataset line the pause screen shows for the real village, `<dataset> <edition>,
  <attribution>` (game/scripts/main.gd `_dataset_line`), computed from config/datasets.json and
  the lock (swissSURFACE3D's edition is the first and last of its tiles' editions, as the trees
  block gives it) and equal to SPEC §10's list, on a line of its own; since brief v0.6.0-01
  the list holds swissALTIRegio's line, `swissaltiregio 2026-06, ` and its whole source text
  (the session's SPEC edit of 0.6.0 adds it to §10; the pause screen shows it from v0.6.0-09);
  since brief v0.6.0-05 a dataset that another dataset already credits with the same
  collection, edition and attribution adds no line: `swissimage_far` (SWISSIMAGE 2023's 2 m
  asset) is credited by `swissimage 2023, © swisstopo` (design §2: "the far colour adds no
  new line unless the editions differ"), so the list and tools/release_notes.md do not change;
- the stars' credit, game/sky/stars.csv's first line without its "# ", which is also
  main.gd's STARS_NOTE, on a line of its own, word for word;
- the CC0 textures' source (Poly Haven, CC0);
- the three placeholders @VERSION@, @SHA@ and the line @SHA256SUMS@, and no other.

Does NOT prove: that the pause screen shows these lines (the game's tests,
test_main_scene_data.gd); that the published Release shows the rendered notes (the session's
audit of the draft); that a dataset added later is credited here (the computed set fails then,
by design: the test reads the configs).
"""

import json
import re

from fake_tools import REPO

TEMPLATE = REPO / "tools" / "release_notes.md"
REGIO_SOURCE_TEXT = (  # config/datasets.json's swissaltiregio attribution (brief v0.6.0-01)
    "Bundesamt für Landestopografie swisstopo; Tarquini S., I. Isola, M. Favalli, "
    "A. Battistini, G. Dotta (2023). TINITALY, a digital elevation model of Italy with a 10 "
    "meters cell size (Version 1.1). Istituto Nazionale di Geofisica e Vulcanologia (INGV). "
    "https://doi.org/10.13127/tinitaly/1.1; DGM Österreich, geoland.at; DGM1, Bayerische "
    "Vermessungsverwaltung – www.geodaten.bayern.de; DGM1, Baden-Württemberg: LGL, "
    "www.lgl-bw.de, dl-de/by-2-0; RGEAlti, Institut National de l'information géographique "
    "et forestière, données originales téléchargées sur "
    "https://geoservices.ign.fr/rgealti#telechargement5m, mise à jour du juillet 2023"
)
SPEC_LINES = [
    "sentinel2_l2a 2023-09, Contains modified Copernicus Sentinel data [2023]",
    "swissalti3d 2024, © swisstopo",
    f"swissaltiregio 2026-06, {REGIO_SOURCE_TEXT}",
    "swissboundaries3d 2026-01, © swisstopo",
    "swissbuildings3d 2020, © swisstopo",
    "swissimage 2023, © swisstopo",
    "swisssurface3d 2021-2022, © swisstopo",
    "swisstlm3d 2026-02, © swisstopo",
]


def _template():
    assert TEMPLATE.is_file(), "tools/release_notes.md is missing"
    return TEMPLATE.read_text(encoding="utf-8")


def _dataset_lines():
    datasets = json.loads((REPO / "config" / "datasets.json").read_text(encoding="utf-8"))
    lock = json.loads((REPO / "config" / "datasets.lock.json").read_text(encoding="utf-8"))
    lines, credited = [], set()
    for name, entry in sorted(datasets["datasets"].items()):
        source = (entry["collection"], entry.get("edition"), entry["attribution"])
        if source in credited:  # the same product's line is already there (design §2)
            continue
        credited.add(source)
        edition = entry.get("edition")
        if edition is None:
            tiles = lock["datasets"][name]["tiles"].values()
            editions = sorted({tile["edition"] for tile in tiles})
            edition = editions[0] if len(editions) == 1 else f"{editions[0]}-{editions[-1]}"
        lines.append(f"{name} {edition}, {entry['attribution']}")
    return lines


def _stars_note():
    first = (REPO / "game" / "sky" / "stars.csv").read_text(encoding="utf-8").splitlines()[0]
    assert first.startswith("# Stars derived from the Hipparcos Catalogue"), first
    return first[2:]


def _main_gd_stars_note():
    text = (REPO / "game" / "scripts" / "main.gd").read_text(encoding="utf-8")
    block = re.search(r"^const STARS_NOTE := \((.*?)^\)", text, re.DOTALL | re.MULTILINE)
    assert block, "main.gd has no const STARS_NOTE := ( ... )"
    return "".join(re.findall(r'"((?:[^"\\]|\\.)*)"', block.group(1)))


def test_the_dataset_lines_are_the_configs_and_spec_s():
    assert _dataset_lines() == SPEC_LINES


def test_the_far_photo_is_credited_by_the_photo_s_line():
    datasets = json.loads((REPO / "config" / "datasets.json").read_text(encoding="utf-8"))
    far, photo = datasets["datasets"]["swissimage_far"], datasets["datasets"]["swissimage"]
    assert (far["collection"], far["edition"], far["attribution"]) == (
        photo["collection"],
        photo["edition"],
        photo["attribution"],
    )
    assert not any(line.startswith("swissimage_far ") for line in _template().splitlines())


def test_the_template_carries_swisstopo_and_every_dataset_line():
    lines = _template().splitlines()
    assert any("© swisstopo" in line for line in lines)
    for line in SPEC_LINES:
        assert line in lines, f"the notes lack the credit line: {line}"


def test_the_template_carries_the_stars_credit_word_for_word():
    note = _stars_note()
    assert note == _main_gd_stars_note(), "stars.csv's first line and main.gd's STARS_NOTE agree"
    assert "Credit: ESA. CC BY-NC 3.0 IGO" in note
    assert note in _template().splitlines(), "the stars' credit, on a line of its own"


def test_the_template_names_the_textures_source():
    text = _template()
    assert "Poly Haven" in text and "CC0" in text


def test_the_template_has_exactly_the_three_placeholders():
    text = _template()
    assert set(re.findall(r"@[A-Z0-9_]+@", text)) == {"@VERSION@", "@SHA@", "@SHA256SUMS@"}
    assert "@SHA256SUMS@" in text.splitlines(), "@SHA256SUMS@ is a line of its own"


def test_the_template_describes_desktop_release_and_sentinel_photo_tiles():
    text = _template()
    flat = " ".join(text.split())
    assert ".github/workflows/release.yml" not in text
    assert "GitHub-hosted runner" not in flat
    assert "docs/RELEASE.md" in flat and "§C2" in flat
    assert "78 of 466" in flat
    assert "photo/" in flat
    assert "Sentinel-2 L2A" in flat
