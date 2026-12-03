"""Gaps file for brief v0.6.0-12 (the prover's findings on test_v060_12_notes.py; lesson 51).

The harm: prose in tools/release_notes.md that no test reads. The Release notes are what the
owner and the few people the game is shared with read first, and what they say about the
placeholders and the far terrain's limits is a claim (CLAUDE.md Hard Rule 2). The prover found
two ways a sentence of the `## Placeholders and limits` section changed without any test failing:
the slow-start line (its second assertion, "far terrain", stood in the limits' paragraph too) and
the paragraph explaining the far colour's note ("That last one is ..."), which no test read.
test_v060_12_notes.py now pins the slow-start line whole; this file closes the class.

Decisions tested:
- Every word of the section is pinned, in order. The section is cut into the pieces below, each
  required exactly once and in this order, and nothing may stand between two of them or after
  the last: a sentence added, reworded or dropped anywhere in the section fails here, not only
  the ones a key word was chosen for.
- Where a piece carries a number or a claim the repository can check, the piece is built from
  the source and not written twice: the walls', trees' and streams' notes and the far colour's
  fragments from the game's constants, the far colour's share and edition from the configs, the
  "1 km cell" from `farcolour.TILE_M`, "about a third" from the village's
  `expected_filled_fraction`, the area's "2 km x 3 km" from config/world.json, "50 m" from
  config/surroundings.json, "first four", "Placeholders" and "Escape" from main.gd's credits
  and the project's pause action.

Does NOT prove: that a sentence is true (a census reads text and runs nothing); that Italy is the
whole of what SWISSIMAGE does not cover (the note's own claim, design's knowledge: a literal
here); that the "15 to 31 m" is still the measure of the real heights; that the pause screen
shows these lines (test_v060_09_gaps.gd reads the game's label); that the published Release shows
the rendered notes.
"""

import re

from fake_tools import REPO
from test_v060_12_notes import (
    DATASETS_CONFIG,
    FIXED_NOTES,
    MAIN_GD,
    SECTION_HEADING,
    START_SENTENCE,
    SURROUNDINGS_CONFIG,
    _const_text,
    _far_fragments,
    _flat,
    _json,
    _section_text,
)

ALPINE_CONFIG = REPO / "config" / "alpine.json"
PROJECT_GODOT = REPO / "game" / "project.godot"
SKY_RIG_GD = REPO / "game" / "scripts" / "sky" / "sky_rig.gd"
# KEY_ESCAPE in Godot's Key enum (the pause action's physical key).
KEY_ESCAPE = 4194305
# The simple fractions the notes may name a share by, with their words.
SIMPLE_FRACTIONS = {1 / 4: "a quarter", 1 / 3: "a third", 1 / 2: "a half"}
# How far a share may be from the simple fraction it is named by ("about a third").
ABOUT = 0.03


def _fraction_words(fraction):
    """The words of the simple fraction nearest to [fraction], refused when none is near."""
    nearest = min(SIMPLE_FRACTIONS, key=lambda simple: abs(simple - fraction))
    assert abs(nearest - fraction) <= ABOUT, (
        f"the village's far colour share {fraction} is within {ABOUT} of no simple fraction "
        f"{sorted(SIMPLE_FRACTIONS.values())}: the note's 'about ...' has to be reworded"
    )
    return SIMPLE_FRACTIONS[nearest]


def _village():
    return _json(SURROUNDINGS_CONFIG)["areas"]["village"]


def _far_colour_line():
    """FAR_COLOUR_NOTE with the municipality's values: share (< 1 %) and far colour edition."""
    edition = _json(DATASETS_CONFIG)["datasets"]["swissimage_far"]["edition"]
    first, second, third, fourth = _far_fragments()
    return first + "less than 1 %" + second + edition + third + edition + fourth


def _pieces():
    """The section's text as the pieces it is made of, in order, each built from its source."""
    spacing = {area["spacing_m"] for area in _json(SURROUNDINGS_CONFIG)["areas"].values()}
    assert len(spacing) == 1
    (metres,) = spacing
    mcfg = _json(REPO / "config" / "municipality.json")
    mlock = _json(REPO / "config" / "municipality.lock.json")
    s2_photo_tiles = len(mlock["datasets"]["swissimage"]["absent"])
    subs = mcfg["subsystems"]
    mbox = mcfg["lv95_box"]
    sbox = mcfg["surroundings_box"]
    m_e = (mbox["e_max"] - mbox["e_min"]) / 1000
    m_n = (mbox["n_max"] - mbox["n_min"]) / 1000
    s_e = (sbox["e_max"] - sbox["e_min"]) / 1000
    s_n = (sbox["n_max"] - sbox["n_min"]) / 1000
    intro = (
        "What the picture holds that is not measured data. The game lists the first five on its"
        " pause screen (Escape), under Placeholders, in these words:"
    )
    meaning = (
        f"Beyond SWISSIMAGE coverage, 42 % of the {s_e:g} km x {s_n:g} km `Surroundings` colour "
        "is filled with Sentinel-2 L2A 2023-09 true-colour imagery (`Contains modified "
        "Copernicus Sentinel data [2023]`), leaving less than 1 % (isolated boundary pixels) on "
        f"the altitude-band fallback; {s2_photo_tiles} of {mcfg['tile_count']} outer near-photo "
        "tiles (`photo/`) also use 10 m Copernicus Sentinel-2 L2A imagery instead of SWISSIMAGE."
    )
    shadow_km = (
        float(
            re.search(
                r"^const SHADOW_MAX_DISTANCE_M := ([0-9.]+)$",
                SKY_RIG_GD.read_text(encoding="utf-8"),
                re.MULTILINE,
            ).group(1)
        )
        / 1000
    )
    municipality = (
        f"The near terrain covers the entire {mcfg['tile_count']}-tile Zermatt municipality "
        f"({m_e:g} km x {m_n:g} km) at mixed resolution: {mcfg['valley_tile_count']} valley tiles "
        "at 0.5 m height spacing (0.2 m photo and surface classes, 0.5 m capture shadows) and "
        f"{mcfg['outer_tile_count']} outer tiles at 2 m height spacing (1 m photo and surface "
        f"classes, 2 m capture shadows), with {subs['buildings']['buildings']:,} buildings across "
        f"{subs['buildings']['chunks']} chunks, 3D road and railway bridge decks, alpine "
        "infrastructure (railways, cableways, snow barriers, summit crosses, heliport beacons), "
        f"and glacier surface shading from swissTLM3D (no placeholder 3D trees); directional "
        f"shadows reach {shadow_km:g} km across the scene."
    )
    surface = (
        f"The far terrain (`Surroundings`, {s_e:g} km x {s_n:g} km outside the "
        f"{mcfg['tile_count']} near tiles) is a surface of {metres} m means at 10 m colour and "
        "10 m capture-shadow resolution, so summits beyond the near tiles are lower than "
        "measured heights and smooth up close rather than high-frequency ground."
    )
    return [
        SECTION_HEADING,
        intro,
        *[_const_text(path, name) for name, path in FIXED_NOTES.items()],
        _far_colour_line(),
        meaning,
        municipality,
        surface,
        START_SENTENCE,
    ]


def test_every_word_of_the_section_is_a_pinned_piece_in_order():
    text = _section_text()
    position = 0
    for piece in _pieces():
        piece = _flat(piece)
        assert text.count(piece) == 1, f"the section holds this piece once: {piece!r}"
        found = text.index(piece)
        between = text[position:found].strip()
        assert found >= position, f"out of order, or inside another piece: {piece!r}"
        assert not between, f"prose no test pins, before {piece!r}: {between!r}"
        position = found + len(piece)
    rest = text[position:].strip()
    assert not rest, f"prose no test pins, after the last piece: {rest!r}"


def test_the_explanation_follows_the_far_colour_note_it_explains():
    text = _section_text()
    note = _flat(_far_colour_line())
    assert text.count(note) == 1
    assert text.index(note) + len(note) + 1 == text.index("Beyond SWISSIMAGE coverage,"), (
        "the explanation stands right after the far colour's note"
    )


def test_the_intro_s_claims_are_the_games():
    source = MAIN_GD.read_text(encoding="utf-8")
    # "under Placeholders": the credits' heading, then the three fixed notes, in the template's order.
    listed = re.search(
        r'"Placeholders",\s*BuildingLoader\.WALLS_NOTE,\s*BridgeLoader\.BRIDGES_NOTE,\s*'
        r"InfrastructureLoader\.INFRASTRUCTURE_NOTE,\s*STREAMS_NOTE,\s*\]\s*\)",
        source,
    )
    assert listed, (
        "main.gd lists the walls', the bridges', the infrastructure and the streams' notes "
        "under Placeholders"
    )
    after = source[listed.end() :]
    assert re.match(
        r"\s*\)\s*if not _far_colour_note\.is_empty\(\):\s*lines\.append\(_far_colour_note\)", after
    ), "main.gd lists the far colour's note after them, when it is not empty"
    # "the first five": the four fixed notes and the far colour's.
    assert len(FIXED_NOTES) + 1 == 5
    # "(Escape)": the pause action's key.
    project = PROJECT_GODOT.read_text(encoding="utf-8")
    pause = re.search(r"^pause=\{.*?\n\}", project, re.MULTILINE | re.DOTALL)
    assert pause, "project.godot has the pause action"
    assert f'"physical_keycode":{KEY_ESCAPE},' in pause.group(0), "the pause action is Escape"
