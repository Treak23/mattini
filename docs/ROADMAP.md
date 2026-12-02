# ROADMAP.md — the board

Open items only. Shipped and answered items live in `docs/history/` and
`docs/releases/`. Sources cited (`FB-nnn`, brief ids). Effort: **S** = part of a brief,
**M** = one brief, **ARC** = several.

## Open now

**Release 0.8.0 ("The Zermatt Municipality & Distant Shadow Fix") — published by the owner 2026-12-02 (https://github.com/Treak23/mattini/releases/tag/v0.8.0; `docs/releases/v0.8.0.md`), built from `main` `b5908b6`.** `FB-011` fixed and archived; owner RTX 4090 test feedback (`FB-012`: glacier trees / removing placeholder 3D trees, decided as Option A `SPEC §13 row 62`; `FB-013`: dull slate daytime sky and valley horizon olive bleed) filed in `docs/feedback/INBOX.md` for `0.9.0`.

**Release 0.7.0 ("The Alpine Ring & Far Shadows") — published by the owner 2026-12-02 (https://github.com/Treak23/mattini/releases/tag/v0.7.0; `docs/releases/v0.7.0.md`).** Owner RTX 4090 feedback `FB-011` addressed in `0.8.0` and archived.

**Release 0.6.0 — published by the owner 2026-11-30 (https://github.com/Treak23/mattini/releases/tag/v0.6.0; `docs/releases/v0.6.0.md`).** The far mountains drawn from swissALTIRegio and SWISSIMAGE 2 m (SPEC §13
row 59), the camera over them, the Release notes' placeholders, the Release's pinned Python and sha-on-main check; twelve briefs
DONE in two lanes (`docs/briefs/v0.6.0-plan.md`); the whole-range review's one P1 (the camera) fixed; the release gate from a fresh
clone green (pytest 4309, GUT 78 scripts, 561 tests, 23'084 asserts; the manifest 328'184 bytes `a5a3ef65…`); the dry run (17 min)
and the real run (12 min) green on GitHub. `mattini.pck` differs between builds (brain.md H15), so does each build's archives.

**Next up:** `0.9.0`: `FB-012` Option A — remove generic placeholder 3D trees from the base map (`SPEC §13 row 62`, keeping the base map strictly true to real measured geodata and deferring 3D tree objects to specific game branches/forks); `FB-013` — alpine blue daytime sky and fix `GROUND_COLOUR` valley horizon olive bleed into sky and aerial perspective. M5 Stages 1 and 2 are complete in `0.8.0` (466-tile Zermatt municipality source map, mixed-resolution derived game with 25 valley 0.5 m tiles + 441 outer 2.0 m tiles, `1,972,453` trees, `2,554` buildings, `60 × 50 km` `Surroundings` with `42.10%` Sentinel-2 colour, `90 km` camera far, `FB-011` distant shadow fix). Subsequent releases: bridges as decks from swissTLM3D (about 3 batches); the move to Godot 4.8 when it is stable and GUT supports it (Terrain3D 1.1.0-stable, 2026-10-30, supports 4.5 to 4.8; GUT's latest 9.7.1 names no 4.8; Godot 4.8 beta 2, 2026-10-29); M6 weather and walking.

**Release 0.5.0 — published by the owner 2026-10-31 (https://github.com/Treak23/mattini/releases/tag/v0.5.0; `docs/releases/v0.5.0.md`).**

**Process override (2026-12-02):** Owner approved the local desktop `/swarm` 0.8.0 build (1A, 2B, 3A), lifting the cloud-container 2-lane cap.

**The owner's first look at 0.3.1 (2026-10-26):** it starts with 4× MSAA, 60 fps and 15 paused, the GPU at
40 % against 0.3.0's 94 % (68 °C against 87 °C), the log fills while running; "everything else is good"; the
river "flows but side to side, we will need to give it a direction" (FB-008, for 0.4.0's triage).

**Waiting on the owner:** (none for `0.9.0` — `FB-012` settled as Option A, `SPEC §13 row 62`). A
second developer may join: how a person works beside the release sessions (the process assumes only agents commit to `main`)
and the licence of mattini's own code are a `design` conversation when they do. The Windows build's first start stays deferred by
the owner ("not a priority" until sharing). Done 2026-10-26: the repository is public, and ruleset 25920774 blocks deletion and
non-fast-forward pushes on `main` and `dist` with no bypass actors.

**The stars' licence (SPEC §13 row 51, settled 2026-10-27):** the Hipparcos Catalogue under CC BY-NC 3.0 IGO,
"Credit: ESA"; the open condition is a sale, which needs ESA's permission (data.licences@esa.int) or section S's
files removed. The Yale catalogue was refused (no licence; the ADC's recorded word forbids altered copies). Known limits (v0.4.0-06): positions are J1991.25, not precessed to the date (0.13 to 0.35°); no star colours. The licence's §7(b) reinstates it if a breach is cured within 30 days (the triage said otherwise).

**Decisions for the owner to audit** (the session's reversible calls, DESIGN.md §How the session
decides 2), release 0.6.0 (the plan's audit list, the record's Question 2): the pin authors' taken options for every open question
of the PINSPECs; the skirt double-sided; the reader's NaN check; the fixtures' colour as game-only data; the test world's hole by its
own grid; the camera's far plane at 40'000 m; `directional_shadow_max_distance` left at 3000; the band fill's rounding; the panel
entry reading "the far terrain"; the 100 MiB per-file limit kept. Release 0.5.0 (the plan's audit list, the record's Question 2): the clock note stays shown while outside 2020 to
2035; the render checks at a fixed 60 fps; the flow check's 5° and 0.5 to 1 m/s; the trees drawn at 20 of 20 crowns 8.0 from bare
ground; the classes check's gaps 100 and 10; 06's two Release-notes findings raised to P1. Kept by the owner's "6a yes", 2026-10-29, release 0.4.0 (the plan): SkyClock (v0.4.0-04) at tier 1 although it reads no world config; the sky rig and
the stars (05, 06) at tier 2, their frame reviewed in 08 at tier 1; the river's ripples run in real time whatever the
game clock does. Release 0.3.1, kept at 0.4.0's go (2026-10-27, shown to the owner, no objection): four water screenshots instead of M4-06's two (v0.3.1-01); the copied
pins' comments re-pinned with the 0.3.1 brief ids (v0.3.1-02 to -05); if a render check fails under
MSAA, the render scripts turn MSAA off (they measure placement, not edges); ReleaseBuild's comment
names no caller, so v0.3.1-05 edits no file of v0.3.1-03; the three new release-gate checks are
permanent in `docs/RELEASE.md` §C. The briefs' Findings carry both options of each. At the publish: `dist`
pushed without a separate "push dist" (DESIGN.md step 6 publishes; it added 21 MB, `mattini.pck`, every
other file 0.3.0's; RULINGS 2026-10-26); `mattini-0.1.0/` left `dist`'s tree (the last three kept).

**Last shipped:** 0.8.0 (built locally 2026-12-02 in `build/release-0.8.0/` from `main` `b5908b6`, published 2026-12-02; owner PC test filed as `FB-012`; `docs/releases/v0.8.0.md`): M5 Stages 1 & 2 (`466`-tile Zermatt municipality source map and mixed-resolution derived game with `25` valley `0.5 m` tiles + `441` outer `2.0 m` tiles, dual-tier `Terrain3D` with `128 m` overlap collar, tiled `Texture2DArray` + `textureGrad` shaders, `1,972,453` trees, `2,554` buildings, `60 x 50 km` `Surroundings` with `42.10%` Sentinel-2 colour, `90 km` camera far) and `FB-011` distant shadow stability fix. Published before it: 0.7.0, published 2026-12-02 (`docs/releases/v0.7.0.md`; built 2026-12-01 from `main` `0b08728`); 0.6.0, built 2026-11-05 from `main` `8d4fa3f` (published 2026-11-30); 0.5.0, 2026-10-30 (published 2026-10-31); 0.4.0, 2026-10-29, recorded but never delivered on its own; 0.3.1, 2026-10-26 (`dist` `5b51347`), kept as `mattini-0.3.1/`, the rollback; 0.3.0 and 0.2.0 as their folders on `dist`.

Arc M3 — Surfaces and trees: closed 2026-10-16, shipped 0.3.0; the close in full is `docs/history/ARCS.md` §M3. Arc M2 — Buildings: closed 2026-09-26, shipped 0.2.0; the close in full is
`docs/history/ARCS.md` §M2. Arc M1 — Terrain: closed 2026-09-25, shipped 0.1.0 (ARCS §M1).

**Parked questions:** none.

**Open decisions (SPEC §14):**
- macOS builds — OPEN.
- Licence of mattini's own code — OPEN.
- Weather: simulated or real data — OPEN (M6).
- Backdrop and larger-area extents and resolutions — OPEN (M5), with the buildings' missing
  sheets near Zermatt (M2 R1 I-07, SPEC §14).
- Delivery when the data outgrows packs on `dist` — settled in 0.5.0 by GitHub Releases (SPEC §13 row 54, §14): each file
  under 2 GB; M5's extents keep that constraint.
- Game type — OPEN (later; the owner: "keep open, lets just build the map first", §13 row 34).

## Next, in order (confirmed by the owner, 2026-09-24)

v1 = M0–M6: walking, the day/night cycle and weather are in v1 (owner, 2026-09-24). M0 to M3
are closed.

The project's direction (the owner, 2026-10-27; SPEC §13 row 50): this repository is the map, as detailed and
accurate as the data allows; each game is a branch or fork that takes what it needs.

1. (0.4.0 to 0.8.0, shipped/built: the river's direction, the moving sun, the softened photo shadows, the haze, GitHub Releases, the far mountains drawn, the 16 x 12 km alpine ring and 8K 30 km shadows, and M5 Stages 1 & 2 — the 466-tile Zermatt municipality with mixed-resolution terrain, trees, buildings, Sentinel-2 border/surroundings colour, 90 km camera far, and FB-011 distant shadow fix)
2. 0.9.0: Remove generic placeholder 3D trees from the base map (`FB-012` Option A, `SPEC §13 row 62` — pure measured map data; 3D trees deferred to game branches/forks) and fix daytime alpine sky colour + valley horizon olive bleed (`FB-013`)
3. Bridges as decks from swissTLM3D (about 3 batches)
4. M6 Weather and walking
- When Godot 4.8 is out of beta: the move to it (the owner, 2026-10-27), a release of its own once Terrain3D and
  GUT support it (SPEC §4's pins)

## DEFERRED, said out loud

0.5.0's list, with reasons and costs, is in `docs/briefs/v0.5.0-plan.md` §DEFERRED (0.4.0's in its plan, M4's in
`docs/briefs/M4-plan.md`). FB-004 stays Open for its look items (the photo stretched on steep walls, bridges, detail below 30 m)
and the Windows first start (deferred by the owner); every other inbox entry is closed.

## Residues and hazards

- Terrain3D 1.0.2's traps (brain.md H11) and its deprecation warning, printed once per
  process (H4). Collision over holes prints ERROR lines: M1 runs without collision, and
  walking (M6) needs an answer.
- swissTLM3D comes only as a national 2.88 GB FileGDB: M3 reads it straight from its zip
  (brain.md H20; SPEC §13 row 33). swissBUILDINGS3D's is the 2020 edition per map sheet (the
  owner, 2026-09-25).
- The export's size: Godot's Windows template alone is 99.81 MiB, 198 KB under GitHub's
  limit; from M3 the large data ships in packs (`mattini-terrain.pck` 96 MB, 8.4 MiB under,
  `mattini-photo.pck` 50 MB; SPEC §11). M5's larger area needs more (SPEC §14).
- Software screenshots use the Compatibility renderer, evidence of what is drawn, not of the
  look; Forward+ on lavapipe works since M3's review (brain.md H12). From M3-R1-fix-3 the gate's
  render step measures placement (SPEC §12).
- A session's checkout is shallow, and its local `main` can be an old ref that `git pull`
  calls diverged (brain.md H14): the spawn prompts' sync line handles it since M2
  planning.
- 0.4.0's release gate and renders (2026-10-29): the Controls list clears Resume by 9.5 px at 1280 x 720 (software render); two time keys read "Period" on the pause screen under the render container's keyboard map (check on the owner's PC); water more than 12 m from every drawn stream line stands still; a straight-down view from 300 m was rendered with its casters on screen only.
- 0.3.1's whole-range review, P3 (`docs/reviews/v0.3.1-round1.md`): R1-02 the packs' folder computed in
  `data_packs.gd` and `main.gd` separately; F7 the frame-cap test's engine half has a second
  writer since v0.3.1-05; F10 `test_m4_08_data_packs_expected.gd` leaves scratch subfolders in `user://`.
- 0.4.0's whole-range review, P3 (`docs/reviews/v0.4.0-round1.md`): the sky shader assumes up = +y (S-07); `config/sky.json` names
  only the world's SHA-256 (CD-6).
- 0.5.0's whole-range review, P3 (`docs/reviews/v0.5.0-round1.md`): `tools/gate_allowlist.txt` line 20 excuses every error on the
  buildings fixture's path, so CaptureShadowGrid's and SkySite's refusals there are excused unnamed (S-09); `star_image`'s
  declination guard refuses exactly ±90 only: just inside, the run width `floor(0.5 / cos dec)` is unbounded (a hang at
  89.9999999, a doubled star at 89.99; the shipped table tops out at Polaris, +89.26) (correctness N2); the
  mask reader's tests use LV95 values a float32 holds exactly, so a 32-bit origin subtraction passes (R1-CD-02, H5).
- 0.6.0's review and batches, P3 and one P2 (`docs/reviews/v0.6.0-round1.md`, `docs/briefs/v0.6.0-plan.md` §The residue after the
  review): a STAC item read has no retry (`download._published_asset`; `download farphoto` reads 1806 items on every run; a
  P2, fixed in a follow-up batch if the runner flakes: the dry run and the real run did not meet it); seven digest shape
  checks in six readers (`tree_chunks.gd`, `building_chunks.gd`, `surface_grid.gd` twice, `terrain_grid.gd`, `shadow_grid.gd`,
  `photo_grid.gd`) accept a leading plus or minus; no commit-gate test crosses the pipeline's 20-key `surroundings` block to the
  game's reader; the new commands' help is thin (no sizes, no progress for the first 65 s of `lock farphoto`, `farcolour` before
  `surroundings` fails only at the manifest write); `tools/export.sh` step 6 bounds a start at 300 s and no gate times the far
  mesh's build in a window; two unreachable `except DownloadError` handlers kept with true words; the colour band's "100 m"
  is a literal in the game tied to `config/surroundings.json` by a text census only.
- 0.5.0's batches, P3 (`docs/briefs/v0.5.0-plan.md`, the batch log): the readers' world guard says "its origin differs" when only
  the height offset differs (v0.5.0-03, in every reader that copies it: `shadow_grid.gd`, `surface_grid.gd`); RENDER lift's
  east-west and transposed comparators read 0.0 and never decide (v0.5.0-04, a pinned file); the mask's credit takes the
  config's first and last edition unsorted where TreeChunks sorts (v0.5.0-05); RENDER flow encodes the band bearings with its
  own copy of the axis mapping (labels only; v0.5.0-09) and does not see where the flow is read
  (a north-south or an east-west shift within the bands), ripple map b reversed alone (only the 0.60 correlation floor) or a
  dropped validity factor (said in its words by v0.5.0-15, not gated); the classes check resolves the water's placement in z to about 0.2 m only (a 0.1 m shift passes;
  v0.5.0-12); `tools/export.sh`: 16 of 31 refusal mutations still survive its tests (R12, R13, R16 to R23, R26 to R31; R22 the
  started build's exit status and R23 its error scan first; v0.5.0-13), the rest of M3's G-05.
- Process residue (the 0.3.1 triage, 2026-10-25): the clerk's gate is settled (WORKFLOW §Gates, 2026-10-27); no tool reads the weekly allowance (DESIGN.md step 3 reports the five-hour status and
  the API-equivalent cost); the lane-session path is not written (one lane per release until it
  is); WORKFLOW's "a tier-1 batch runs alone in
  its lane" has no testable meaning with one lane; builder worktrees that hold commits stay in
  the session's container (the harness removes only unchanged ones).

## M3 R1 residue (P2 and P3 of round R1, `docs/reviews/M3-round1.md`)

I-01 (P2, the PNG's bytes and zlib) is fix brief `M3-R1-fix-6`; P-01 and P-03 are `M3-R1-fix-2` and `-3` (all three DONE, 2026-10-16).
For design (fix wave): the render step's trees check sees a synthetic flat world and 20 trees, not the village's relief or its MultiMesh cells (fix-3 Findings 10d).
P2: **G-02** `source_color` of the photo, detail textures and tree colours is pinned by no test;
**G-04** (the part that is not Hard Rule 4) the readers' refusal tests assert refusal, not cause;
**G-05** 16 of 31 mutations of `tools/export.sh`'s refusals leave its tests green (22 before
v0.5.0-13, which pinned step 5's 100 MiB check and part of 4c; the survivors are 0.5.0's batches line above).
P3: P-04 roof/wall split on float32 local coordinates; G-06 the terrain's credits line unvalidated;
G-07 build messages still say "run pipeline commands", a damaged pack reads "missing"; G-08 the photo
shader's wiring and loaders' look parameters mostly unpinned; G-09 `BuildingLoader.roofs_problem`'s
refusing branch and the tile check untested; G-10 two gate behaviours unpinned; G-11 the steps' JSON
copies ship in the packs; G-12 the manifest's `world` block not bound to `world_sha256` at read time
(by design); I-06
a step runs to its end before the manifest refuses another step's damaged config; wave 1 and 2's
carried items: `PhotoGrid` does not refuse a photo wider than 16384 texels (M3-09 Findings 5),
`trees.py` imports private grid helpers from `surfaces.py`, a manifest write cut before its rename
leaves `manifest.json.part` (M3-13 Findings 8).

Round R2 (`docs/reviews/M3-round2.md`, closed clean), all P3: P-02 the render world is 16 m wide, flat and positive-coordinates-only (an `abs()`, a scale of 1.002, a shift of the terrain's vertices pass; nine edits move it north-west); S-03 SPEC §8's config shape omits `expected_png_sha256`; V1-2 and V1-3 below stay open.

Round V1 (`docs/reviews/M3-V1.md`, the verification pass: every R1 fix verified, no P0 to P2), all P3: V1-2 fix-4's normal census counts lines that begin with `NORMAL` (a braced second statement passes, a correct `dFdyCoarse` spelling fails); V1-3 the scene-level tree tests see one cell south-east of the origin (a sign error that shows only at x < 0 passes); V1-4 `ManifestValue.differs` calls a String and a StringName different types (no site passes a StringName).

## Later

- First game-mode prototype (type OPEN).

## Ideas (the owner's, unshaped)

- Game types discussed: co-op builder, walking game, shooter; also mountain guide, rescue
  helicopter, freeride, photography, historical Zermatt, glacier time-travel, mystery,
  trail race, lift or hotel management.
- A collaborative "Zermatt builder" usable for a variety of projects (FB-002, 2026-10-14; the
  owner: "keep open, lets just build the map first"). What it would need early: the same base
  world on every machine (true already: Hard Rule 5, every file checked by SHA-256), each
  building's id in the game (from M3-05 and M3-12), then saved edits as a layer over the
  read-only world, and networking.

## The tester's look notes (FB-004, not the owner's report; triaged 2026-10-31)

- The photo stretched on steep walls (top-down projection; options: slope-driven triplanar grain on any steep face, plus
  de-streaking; about 1 to 1.5 batches, tier 2; a reach beyond SPEC §13 row 29's "steep rock" needs the owner's word).
- The bridge as a hump (no bridge geometry; the open bridge's road is painted onto the river): decks from swissTLM3D's 3D lines,
  a height measurement first; about 3 batches, partly tier 1 (after 0.6.0, on the board above).
- The blur near the ground (0.2 m bilinear): bicubic magnification, 1 batch, tier 2; a generic CC0 ground detail would reopen row
  29's "not taken (b)".

## Not planned (with the reason)

- Browser and mobile builds — owner's decision, desktop only.
- Photorealism beyond what the data gives (hand-made or procedural detail everywhere) —
  the owner chose the look made from the data, option (a), 2026-10-14 (SPEC §13 row 29).
- Google Maps / 3D Tiles data — licence forbids shipping or deriving from it.

## Shipped

- **0.8.0** — 2026-12-02 (built, reviewed, and release-gated locally in `build/release-0.8.0/` from `main` `b5908b6`, awaiting owner PC test before `git push` and GitHub Release `v0.8.0` upload) — The Zermatt Municipality & Distant Shadow Fix (`FB-011`, M5 Stages 1 & 2): tightened 4-split directional shadow cascades (`0.015 / 0.06 / 0.25`, `shadow_normal_bias = 0.75`, `shadow_bias = 0.04`, `pancake_size = 20.0`), `466`-tile `BFS 6300` + `2 km` source map (`388` Swiss + `78` Italian/absent, `25` valley + `441` outer, `43` present + `29` absent building sheets, `2023-09-06` Sentinel-2A L2A), mixed-resolution `derive.py` game (`1,972,453` trees, `2,554` buildings / `302,130` tris, dual-tier `Terrain3D` with batched `add_region` & `128 m` collar, tiled `Texture2DArray` + `textureGrad` shaders, `60 x 50 km` `Surroundings` with `42.10%` Sentinel-2 colour, `90 km` camera far) (`docs/releases/v0.8.0.md`).
- **0.7.0** — 2026-12-01 (published 2026-12-02, `v0.7.0`) — The Alpine Ring & Far Shadows (`FB-009`, `FB-010`, STAC retry, XDG isolation): 8192 32-bit 30 km
  directional shadows, Terrain3D 32.7 km reach and border clamping, `HAZE_DENSITY = 1.8e-5` keeping sunrise/sunset colours,
  15 km conifers, and the 16 x 12 km 10 m alpine ring with 2 m colour, inner/outer skirts, rock shading, and 42 x 43 km
  far capture-shadow mask (`docs/releases/v0.7.0.md`).
- **0.6.0** — 2026-11-05 (published 2026-11-30, `v0.6.0`) — the far mountains drawn from swissALTIRegio and SWISSIMAGE 2 m, shading the village; the camera over
  them; the Release's pinned Python and sha-on-main check (`docs/releases/v0.6.0.md`).
- **0.5.0** — 2026-10-30 — the photo's own shadows softened, the haze, the clock's note, the first GitHub Release
  (`docs/releases/v0.5.0.md`).
- **0.4.0** — 2026-10-29 — the river flows downstream; the sun and the moon move, a physical sky, the stars
  (`docs/releases/v0.4.0.md`; never delivered on its own: 0.5.0 contains it).
- **0.3.1** — 2026-10-26 — the 0.3.0 test's fixes: the river, the frame cap, the log, MSAA, a missing
  pack named (`docs/releases/v0.3.1.md`).
- **0.3.0** — 2026-10-16 — arc M3: the village in a realistic look made from the data
  (`docs/releases/v0.3.0.md`).
- **0.2.0** — 2026-09-26 — arc M2: the village's 1'486 buildings as a white architectural
  model, the real sample as a test fixture, godot-cpp's notice in the credits
  (`docs/releases/v0.2.0.md`).
- **0.1.0** — 2026-09-25 — arc M1: the village terrain at 0.5 m, the free-fly camera, the
  pause screen and credits (`docs/releases/v0.1.0.md`).
