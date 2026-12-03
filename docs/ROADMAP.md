# ROADMAP.md — the board

Open items only. Shipped and answered items live in `docs/history/` and
`docs/releases/`. Sources cited (`FB-nnn`, brief ids). Effort: **S** = part of a brief,
**M** = one brief, **ARC** = several.

## Open now

**Release 1.1.0 ("Alpine Infrastructure, Glaciers & Realism") — published by the owner 2026-12-03 (https://github.com/Treak23/mattini/releases/tag/v1.1.0; `docs/releases/v1.1.0.md`), built from `main` `0651e25` and signed off on RTX 4090.**

**Release 1.0.0 ("Zermatt Base Map v1") — published by the owner 2026-12-03 (https://github.com/Treak23/mattini/releases/tag/v1.0.0; `docs/releases/v1.0.0.md`), built from `main` `0c75bc0`.** `FB-012` and `FB-013` archived; `FB-004` 3D bridges signed off (`FB-004` stays open only for Windows first start).

**Release 0.8.0 ("The Zermatt Municipality & Distant Shadow Fix") — published by the owner 2026-12-02 (https://github.com/Treak23/mattini/releases/tag/v0.8.0; `docs/releases/v0.8.0.md`), built from `main` `b5908b6`.** `FB-011` fixed and archived; owner RTX 4090 test feedback (`FB-012`, `FB-013`) implemented for `1.0.0`.

**Release 0.7.0 ("The Alpine Ring & Far Shadows") — published by the owner 2026-12-02 (https://github.com/Treak23/mattini/releases/tag/v0.7.0; `docs/releases/v0.7.0.md`).** Owner RTX 4090 feedback `FB-011` addressed in `0.8.0` and archived.

**Release 0.6.0 — published by the owner 2026-11-30 (https://github.com/Treak23/mattini/releases/tag/v0.6.0; `docs/releases/v0.6.0.md`).**

**Next up (post-`1.0.0` / game branches):** With `1.0.0` ("Zermatt Base Map v1"), the base map repository reaches its pure measured-data milestone (`SPEC §13 rows 50, 62–65`). M6 weather & walking, procedural 3D trees, steep-wall procedural grain, and close-range (< 30 m) magnification move to specific game branches/forks. Godot 4.8 migration stays postponed past v1 until Godot 4.8, Terrain3D, and GUT all support it.

**Release 0.5.0 — published by the owner 2026-10-31 (https://github.com/Treak23/mattini/releases/tag/v0.5.0; `docs/releases/v0.5.0.md`).**

**Process override (2026-12-02):** Owner approved the local desktop `/swarm` 0.8.0 build (1A, 2B, 3A), lifting the cloud-container 2-lane cap, and approved the `1.0.0` Cloud VM + Desktop PC split (`docs/RELEASE.md §C2`).

**The owner's first look at 0.3.1 (2026-10-26):** it starts with 4× MSAA, 60 fps and 15 paused, the GPU at
40 % against 0.3.0's 94 % (68 °C against 87 °C), the log fills while running; "everything else is good"; the
river "flows but side to side, we will need to give it a direction" (FB-008, fixed in 0.4.0).

**Waiting on the owner:** Next direction / game branch planning (`M6` weather & walking, procedural 3D trees if desired, or close-range detail in game branches/forks). A second developer may join later: how a person works beside the release sessions and the licence of mattini's own code are a `design` conversation when they do. The Windows build's first start stays deferred by the owner ("not a priority" until sharing). Done 2026-10-26: the repository is public, and ruleset 25920774 blocks deletion and non-fast-forward pushes on `main` and `dist` with no bypass actors.

**The stars' licence (SPEC §13 row 51, settled 2026-10-27):** the Hipparcos Catalogue under CC BY-NC 3.0 IGO,
"Credit: ESA"; the open condition is a sale, which needs ESA's permission (data.licences@esa.int) or section S's
files removed. The Yale catalogue was refused (no licence; the ADC's recorded word forbids altered copies). Known limits (v0.4.0-06): positions are J1991.25, not precessed to the date (0.13 to 0.35°); no star colours. The licence's §7(b) reinstates it if a breach is cured within 30 days (the triage said otherwise).

**Decisions for the owner to audit** (the session's reversible calls, DESIGN.md §How the session
decides 2): `1.1.0` — assumed railway track/catenary, cableway/pylon, barrier/dam, and summit-cross profiles plus station/heliport night beacon emitters along measured `swissTLM3D` 3D geometry (`InfrastructureLoader.INFRASTRUCTURE_NOTE`), `LandmarkLabels` distance cull (`25 km` peaks/passes, `8 km` stations/huts/heliports), `LAKE_ROUGHNESS = 0.06` vs flowing `0.3` (cutoff `flow < 0.5`), `GLACIER_ROUGHNESS = 0.62`, Forward+ SSR (`48` steps) & SSAO (`radius = 2.5`, `intensity = 1.2`), and deterministic `night_factor`-driven chalet window emission (`building_walls.gdshader`). `1.0.0` — assumed bridge deck thickness (`0.60 m` road / `0.90 m` rail), assumed default railway widths (`4.5 m` single / `8.5 m` double track where `swissTLM3D` gives no width), neutral matte concrete side/underside colour (`rgb(0.46, 0.45, 0.43)`, roughness `0.90`), and `SkyRig` alpine sky tuning constants. Previous releases' audit lists remain in `docs/releases/v0.5.0.md` and `docs/releases/v0.6.0.md`.

**Last shipped:** 1.1.0 (published 2026-12-03, https://github.com/Treak23/mattini/releases/tag/v1.1.0; built from `main` `0651e25`, `docs/releases/v1.1.0.md`): "Alpine Infrastructure, Glaciers & Realism" (`91` chunks / `203,852` triangles of `swissTLM3D` railways, cog-racks, catenary, galleries, platforms, cableways, snow barriers, dams, crosses, Air Zermatt Heliport, and `232` `LandmarkLabels`; `swissTLM3D` surface class `5` glacier/snowfield shading; Forward+ SSR mirror lakes, SSAO, and `night_factor` chalet/beacon glow). Published before it: 1.0.0, published 2026-12-03 (`docs/releases/v1.0.0.md`; built from `main` `0c75bc0`); 0.8.0, published 2026-12-02 (`docs/releases/v0.8.0.md`; built from `main` `b5908b6`); 0.7.0, published 2026-12-02 (`docs/releases/v0.7.0.md`; built 2026-12-01 from `main` `0b08728`); 0.6.0, built 2026-11-05 from `main` `8d4fa3f` (published 2026-11-30); 0.5.0, 2026-10-30 (published 2026-10-31); 0.4.0, 2026-10-29, recorded but never delivered on its own; 0.3.1, 2026-10-26 (`dist` `5b51347`), kept as `mattini-0.3.1/`; 0.3.0 and 0.2.0 as their folders on `dist`.

Arc M3 — Surfaces and trees: closed 2026-10-16, shipped 0.3.0; the close in full is `docs/history/ARCS.md` §M3 (procedural 3D trees later removed in `1.0.0` per `SPEC §13 row 62`). Arc M2 — Buildings: closed 2026-09-26, shipped 0.2.0; the close in full is
`docs/history/ARCS.md` §M2. Arc M1 — Terrain: closed 2026-09-25, shipped 0.1.0 (ARCS §M1).

**Parked questions:** none.

**Open decisions (SPEC §14):**
- macOS builds — OPEN.
- Licence of mattini's own code — OPEN.
- Weather: simulated or real data — moved to game forks (M6).
- Backdrop and larger-area extents and resolutions — answered in `0.8.0` (M5 Stages 1–2); missing 2020 building sheets near Zermatt (M2 R1 I-07, SPEC §14) remain skipped cleanly when absent.
- Delivery when the data outgrows packs on `dist` — settled in 0.5.0 by GitHub Releases (SPEC §13 row 54, §14) and `0.8.0` desktop clean-clone build (`1.5 GiB` pack limit, §13 row 61).
- Game type — OPEN (later; the owner: "keep open, lets just build the map first", §13 row 34).

## Next, in order (amended 2026-12-02, SPEC §13 row 63)

The project's direction (the owner, 2026-10-27; SPEC §13 rows 50, 62–63): this repository is the map, as detailed and
accurate as the data allows; each game is a branch or fork that takes what it needs.

1. (0.4.0 to 1.1.0, shipped: river direction, moving sun, softened photo shadows, haze, GitHub Releases, far mountains, 16 × 12 km alpine ring, 466-tile Zermatt municipality with mixed-resolution terrain, buildings, Sentinel-2 surroundings, 90 km camera far, `FB-011` shadow fix, `FB-012` Option A tree removal, `FB-013` alpine sky & clean valley horizon, `FB-004` 3D `swissTLM3D` bridges, and P2/P3 residue cleanup, and 1.1.0 swissTLM3D alpine infrastructure, glacier class 5 shading, Forward+ SSR mirror lakes, SSAO, and night chalet/beacon glow)
2. **Post-v1 / game branches:** M6 weather and walking, 3D trees if desired by a game, close-range detail / bicubic filtering below 30 m; Godot 4.8 migration once Godot 4.8, Terrain3D, and GUT all support it.

## DEFERRED, said out loud

0.5.0's list, with reasons and costs, is in `docs/briefs/v0.5.0-plan.md` §DEFERRED (0.4.0's in its plan, M4's in
`docs/briefs/M4-plan.md`). FB-004 stays Open only for Windows first start (deferred by the owner); steep-wall procedural grain and close-range (< 30 m) bicubic magnification are left to game forks (`SPEC §13 row 63`).

## Residues and hazards

- Terrain3D 1.0.2's traps (brain.md H11) and its deprecation warning, printed once per
  process (H4). Collision over holes prints ERROR lines: M1 runs without collision, and
  walking (M6, game forks) needs an answer.
- swissTLM3D comes only as a national 2.88 GB FileGDB: M3 and `1.0.0` bridges read it straight from its zip
  (brain.md H20; SPEC §13 rows 33, 65). swissBUILDINGS3D's is the 2020 edition per map sheet (the
  owner, 2026-09-25).
- The export's size: Godot's Windows template alone is 99.81 MiB, 198 KB under GitHub's
  limit; village exports keep packs under 100 MiB and municipality desktop exports allow packs up to `1.5 GiB` (`tools/export.sh` step 5, SPEC §13 row 61).
- Software screenshots use the Compatibility renderer, evidence of what is drawn, not of the
  look; Forward+ on lavapipe works since M3's review (brain.md H12). From M3-R1-fix-3 the gate's
  render step measures placement (SPEC §12).
- A session's checkout is shallow, and its local `main` can be an old ref that `git pull`
  calls diverged (brain.md H14).
- 0.4.0's release gate and renders (2026-10-29): the Controls list clears Resume by 9.5 px at 1280 x 720 (software render); two time keys read "Period" on the pause screen under the render container's keyboard map; water more than 12 m from every drawn stream line stands still.
- Remaining P3 residue after `1.0.0` cleanup (closed in `1.0.0`: R1-02 `DataPacks.packs_dir`, F10 `test_m4_08` scratch cleanup, S-09 `gate_allowlist.txt` line 20 catch-all, N2 near-pole `star_image` loop bound, R1-CD-02 64-bit LV95 trap in `test_m4_06_capture_shadow_grid.gd`, `ManifestValue.is_sha256_hex` across all readers, `surroundings` 20-key cross-seam test, `PhotoGrid` 16384-texel guard & split origin/height-offset messages, sorted `shadows.editions`, `G-02` `source_color` shader pin test, `G-05` `export.sh` step 6 exit/error-line refusal tests, and obsolete `trees.py` private-helper import):
  - 0.3.1 P3: F7 frame-cap test engine half has a second writer.
  - 0.4.0 P3: sky shader assumes up = +y (S-07); `config/sky.json` names only `world_sha256` (CD-6).
  - 0.6.0 P2/P3: `download._published_asset` has no retry (P2; no flake observed in CI); `farcolour` before `surroundings` fails at manifest write; `tools/export.sh` step 6 bounds start at 300 s; two unreachable `except DownloadError` handlers kept; colour band's "100 m" tied by text census only.
  - 0.5.0 P3: RENDER lift east-west/transposed comparators read 0.0; RENDER flow band bearings/ripple-b/validity limits; classes check z resolution ~0.2 m; remaining 14 of 31 `tools/export.sh` refusal mutations (R12, R13, R16–R21, R26–R31).
  - M3 R1/R2/V1 P3: P-04 roof/wall split on float32 local coords; G-06 terrain credits line unvalidated; G-07/G-08/G-09/G-10/G-11/G-12/I-06; `manifest.json.part` if cut before rename; P-02 render world 16 m flat; S-03 SPEC §8 config shape; V1-2 normal census; V1-4 `ManifestValue.differs` String vs StringName.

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

- **1.1.0** — 2026-12-03 (built, gated, packed, and RTX 4090 Forward+ verified locally in `build/release-1.1.0/` from `main` `0651e25`) — Alpine Infrastructure, Glaciers & Realism: unified `swissTLM3D` 3D railways, cog-racks, catenary, avalanche galleries, platforms, cableways & pylons, snow fences, walls, dams, summit crosses, and Air Zermatt Heliport (`91` chunks, `203,852` triangles, `119,258` vertices, `232` `LandmarkLabels` toggled with `L`); `swissTLM3D` surface class `5` (`Gletscher` & `Schneefeld Toteis`) with crystalline glacier shading; Forward+ SSR mirror lakes, SSAO, and `night_factor` chalet window + beacon glow (`docs/releases/v1.1.0.md`).
- **1.0.0** — 2026-12-03 (built, gated, and RTX 4090 verified locally in `build/release-1.0.0/` from `main` `0c75bc0`, published 2026-12-03 as `v1.0.0`) — Zermatt Base Map v1 (`FB-012` Option A, `FB-013`, `FB-004` bridges, P2/P3 cleanup): clean removal of procedural 3D conifers across game/pipeline/manifest/export/CI (`swissSURFACE3D` retained for capture shadows; `mattini.pck` reduced from `92.74 MiB` to `54.73 MiB`), clear alpine blue daytime sky and neutral-cool valley horizon without olive-yellow bleed (`SkyRig`, `sky_physical.gdshader`), real 3D road & railway bridge decks from `swissTLM3D` (`155` bridges across `52` chunks, `2,484` triangles, `BridgeChunks`/`BridgeLoader`/`bridge_deck.gdshader`), and P2/P3 test/code residue cleanup (`docs/releases/v1.0.0.md`).
- **0.8.0** — 2026-12-02 (built, reviewed, and release-gated locally in `build/release-0.8.0/` from `main` `b5908b6`, published 2026-12-02 as `v0.8.0`) — The Zermatt Municipality & Distant Shadow Fix (`FB-011`, M5 Stages 1 & 2): tightened 4-split directional shadow cascades (`0.015 / 0.06 / 0.25`, `shadow_normal_bias = 0.75`, `shadow_bias = 0.04`, `pancake_size = 20.0`), `466`-tile `BFS 6300` + `2 km` source map (`388` Swiss + `78` Italian/absent, `25` valley + `441` outer, `43` present + `29` absent building sheets, `2023-09-06` Sentinel-2A L2A), mixed-resolution `derive.py` game (`1,972,453` trees, `2,554` buildings / `302,130` tris, dual-tier `Terrain3D` with batched `add_region` & `128 m` collar, tiled `Texture2DArray` + `textureGrad` shaders, `60 x 50 km` `Surroundings` with `42.10%` Sentinel-2 colour, `90 km` camera far) (`docs/releases/v0.8.0.md`).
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
