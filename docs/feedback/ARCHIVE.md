# ARCHIVE.md — feedback whose fix shipped, or that was declined

Moved here from `INBOX.md` §Open by the design realm's drain, each with its disposition and
version. Entries keep their original text; nothing is deleted.

### FB-013 · 2026-12-02 · bug · Sky / 0.8.0 dull slate-grey daytime sky and olive-yellow valley horizon band
Machine: linux (RTX 4090, Vulkan 1.4.357, Forward+)
Build: 0.8.0 (`build/release-0.8.0/mattini-0.8.0-linux/mattini.x86_64`)
Impact: degraded
Owner's words: "also sky colour is weird, should be blue? is that the haze again? note the horizon down the valley"
What happened: Daytime sky reads dark muted slate-grey (`RGB ~72, 86, 105`) with a wide grey sun halo instead of clear alpine blue, and looking down the open Mattertal valley shows a glowing yellowish-olive band (`RGB 123, 133, 120`) at the horizon. Root cause in `game/shaders/sky_physical.gdshader` and `game/scripts/sky/sky_rig.gd`: (1) stock Godot `PhysicalSkyMaterial` defaults (`turbidity = 10.0`, dim `exposure = 1.0`) combined with `SkyRig.EXPOSURE_DAY = 0.70` and Filmic tonemapping crush the daytime sky to grey-slate; (2) `SkyRig.GROUND_COLOUR = Color(2.946, 3.032, 1.999)` (`SPEC §13 row 52`, bright yellow-green valley bounce) bleeds up to `+5.7°` above the geometric horizon via `smoothstep(-0.1, 0.1, dot(UP, EYEDIR))` and also tints the distant valley fog through `fog_aerial_perspective = 1.0`.
Expected: Clear alpine blue daytime sky and clean horizon down the valley without yellow-green ground-bounce bleed (while preserving shaded vertical wall ambient light).
Repro / where exactly: Free-fly camera in 0.8.0 looking toward the sun over the Matterhorn/peaks (`FB-013-a.png`) and looking north down the open Mattertal valley toward the 0° horizon (`FB-013-b.png`). Time of day not stated (daytime).
Screenshots: shots/FB-013-a.png (daytime view toward the sun showing dark slate-grey sky and pale grey solar halo); shots/FB-013-b.png (elevated view north down the Mattertal valley showing dark slate upper sky and a yellowish-olive horizon band and distant valley haze).
Possibly same as: FB-004 (item 1 READ note: "dull grey-blue sky")
Disposition (1.0.0, 2026-12-03): shipped in `1.0.0` (`docs/releases/v1.0.0.md`, built from `main` `0c75bc0`, published as GitHub Release `v1.0.0`), owner interactive RTX 4090 sign-off passed 2026-12-03 ("tested, feels great good job"): `SkyRig` alpine daytime sky scattering (`RAYLEIGH_COEFFICIENT = 2.6`, `MIE_COEFFICIENT = 0.0025`, `TURBIDITY = 2.2`, `SKY_DAY_EXPOSURE = 1.65`, neutral-cool `GROUND_COLOUR = Color(0.55, 0.62, 0.66)`) and `sky_physical.gdshader` ground blend lowered below the geometric horizon (`smoothstep(-0.25, -0.02, dot(UP, EYEDIR))`).

### FB-012 · 2026-12-02 · design · Trees and performance / 0.8.0 owner test: trees on glacier, lag, and removing placeholder 3D trees from base map
Machine: linux (RTX 4090, Vulkan 1.4.357, Forward+)
Build: 0.8.0 (`build/release-0.8.0/mattini-0.8.0-linux/mattini.x86_64`)
Impact: degraded
Owner's words: "i can feel the lag a bit, but it looks great the details, just why are there trees growin on the glaicer ? 
looking at the trees, i feel they are not in line with our current objective of just creating the most detailed and true to source map as possible. i feel tree objects should get implemented later when building an actual game. because now they are more or less guess work of the same tree everywhere right?
this release works and can be pushed, our discussion goes into the next release"
What happened: Dense generic 3D conifers appear across the Gornergletscher glacier surface (where 2021-2022 swissSURFACE3D DSM minus 2024 swissALTI3D DTM reads glacier ablation/ice ridges as 3-40 m height deltas because glacier polygons are not excluded), inflating the municipality tree count to 1,972,453 and causing noticeable frame lag. The owner also questions keeping generic placeholder 3D trees in the pure source-accurate base map versus moving 3D tree objects to game branches/forks later.
Expected: Either no placeholder 3D trees in the pure source-accurate base map (0.9.0 direction discussion) or trees strictly excluded from glaciers / outside mapped forest.
Repro / where exactly: Free-fly camera over Gornergletscher looking up-glacier toward Monte Rosa / Grenzgletscher in 0.8.0. Time of day not stated.
Screenshots: shots/FB-012-a.png (wide view up Gornergletscher in 0.8.0 showing dense generic conifers covering the snow/ice glacier surface and moraines).
Possibly same as: —
Disposition (1.0.0, 2026-12-03): shipped in `1.0.0` (`docs/releases/v1.0.0.md`, built from `main` `0c75bc0`, published as GitHub Release `v1.0.0`), Option A (`SPEC §13 row 62`), owner interactive RTX 4090 sign-off passed 2026-12-03 ("tested, feels great good job"): generic procedural 3D trees removed cleanly across game, pipeline, manifest, export, and CI (`swissSURFACE3D` retained solely for capture-shadow masks and credits); `mattini.pck` reduced from `92.74 MiB` (`0.8.0`) to `54.73 MiB` (`1.0.0`), startup `37.133 s` on RTX 4090.

### FB-011 · 2026-12-02 · bug · Shadows and Alpine Ring / 0.7.0 owner test results: distant shadows still shift with camera, flat trees outside village box
Machine: linux (RTX 4090, Vulkan 1.4.357, Forward+)
Build: 0.7.0 (release-0.7.0 build launched from `build/release-0.7.0/mattini-0.7.0-linux/mattini.x86_64`; pause screen checked by owner, version not visible in the screenshots)
Impact: degraded
Owner's words: "test feedback:
daytime haze a lot better
still see shadows moving in and out far away but better than before
seems are not visible per se, just the absence of details is visible.
tree outside the box look a bit flat but not too bad
startup seemed fine pause screen aswell"
What happened: On 0.7.0, daytime haze is much improved, startup and the pause screen look fine, and no hard seam is visible at the 2 x 3 km village boundary (only the drop from 3D detail to the 10 m alpine ring's 2 m photo, where forest outside the box reads a bit flat). However, distant cast shadows on the ridges/slopes still visibly shift in and out as the camera moves, though less severely than before.
Expected: Distant shadows stay locked to the terrain as the camera moves; trees/detail outside the village box transition naturally (future M5 scale-up).
Repro / where exactly: Free-fly camera high above Zermatt village looking steeply down across the north/east valley wall and upper slopes, moving camera position slightly between three consecutive frames. Time of day not stated.
Screenshots: shots/FB-011-a.png, shots/FB-011-b.png, shots/FB-011-c.png (three consecutive high-angle shots over Zermatt and the wooded slopes above it; across a -> b -> c the dark cast shadows on the upper ridges and mid-slope visibly shift/retract as the camera moves, and the abrupt boundary where 3D MultiMesh conifers stop and flat 2 m aerial-photo forest begins is visible across the middle of the frame).
Possibly same as: FB-010 (distant shadow movement)
Disposition (0.8.0, 2026-12-02): shipped in 0.8.0 (`docs/releases/v0.8.0.md`, built and release-gated locally in `build/release-0.8.0/` from `main` `b5908b6`, awaiting owner PC test before `git push` and GitHub Release `v0.8.0` upload): 4-split directional shadow cascades tightened to `0.015 / 0.06 / 0.25` with `shadow_normal_bias = 0.75`, `shadow_bias = 0.04`, and `directional_shadow_pancake_size = 20.0` on `Sun` and `Moon` (`f1e8d0f`), plus full M5 Stages 1 and 2 scaling up the `466`-tile Zermatt municipality (`25` valley `0.5 m` tiles + `441` outer `2.0 m` tiles, `1,972,453` trees, `2,554` buildings, `60 x 50 km` `Surroundings` with `42.10%` Sentinel-2 colour, `90 km` camera far).

### FB-010 · 2026-11-30 · bug · Shadows and terrain / shadows move with camera and high-res box turns unicolour from far away
Machine: linux (Wayland, NVIDIA GeForce RTX 4090, Vulkan 1.4.341, Forward+)
Build: 0.6.0 (Release v0.6.0, main 8d4fa3f; Linux archive and all 5 files verified against SHA256SUMS)
Impact: degraded
Owner's words: "yes log it and also it seems like the shadow moves when i fly around, or more like only renders correctly when i get close? also the high res box becomes unicolor from very far away. see images, taken at same time, shadows very different"
What happened: Viewing the Zermatt valley from high up over the surrounding ridges at a fixed in-game time and flying closer along the same view shows two distance artefacts: (1) cast shadows cut off beyond a fixed distance from the camera and sweep across the valley and mountainsides as the camera approaches; (2) from far away, the farther part of the 2 x 3 km high-resolution village box stops drawing its terrain and photo inside the far terrain's cut-out, leaving a flat olive-grey unicolour area (with the further buildings still visible against it) that fills in once the camera gets closer.
Expected: Ridge and mountain shadows stay in place regardless of camera distance, and the 2 x 3 km village area remains drawn with terrain and colour from distant views rather than turning into a flat unicolour patch.
Repro / where exactly: 0.6.0 Linux release build, free-fly high over the south-eastern ridges (Gornergrat side, guess) looking north-west across the village and valley; compare a distant view with a closer view along the same line of sight at the same in-game time.
Screenshots: shots/FB-010-a.png (distant high oblique view looking north-west across the valley: the farther half of the 2 x 3 km village box shows as a flat olive-grey unicolour patch inside the far terrain's cut-out with buildings over it, and the valley floor and lower village are unshaded while foreground ridges are in shadow), shots/FB-010-b.png (closer view along the same line of sight at the same in-game time: the full 2 x 3 km village terrain and photo now render, and ridge shadows cover the foreground slopes and lower village that were lit in FB-010-a.png)
Possibly same as: FB-009 (high-resolution box visibility, same test session)
Disposition (0.7.0, 2026-12-01): shipped in 0.7.0 (`docs/releases/v0.7.0.md`): 8192 x 8192 32-bit directional shadow atlas and 30 km 4-split blended cascades (`0.01 / 0.04 / 0.20`) on Sun and Moon (`v0.7.0-02`), 15 km conifer visibility, and Terrain3D `mesh_lods = 10` / `mesh_size = 64` (32.7 km reach) with `2 * scale` `grid_rect` border clamping in `terrain_photo.gdshader` and `terrain_clay.gdshader` (`v0.7.0-04`), verified by `RENDER distance`. Owner PC verification pending in draft Release `v0.7.0`.

### FB-009 · 2026-11-30 · design · Look / 0.6.0 owner test: daytime haze, high-res box seam, ugly Matterhorn
Machine: linux (Wayland, NVIDIA GeForce RTX 4090, Vulkan 1.4.341, Forward+)
Build: 0.6.0 (Release v0.6.0, main 8d4fa3f; Linux archive and all 5 files verified against SHA256SUMS)
Impact: degraded
Owner's words: "It looks pretty good, especially the moving light and the shadows. on Day, the air looks somehow a bit foggy. Sunset and sunrise colors are a bit overstated, but don't change that. I kind of like it. The high resolution box is clearly visible apart from the other lower resolution ones. But Terran seems good, otherwise the matterhorn is pretty ugly though."
What happened: First look at 0.6.0 on the RTX 4090 PC. Moving light and shadows look good, terrain looks good overall, and sunrise/sunset colours are overstated in a way the owner explicitly wants kept ("don't change that"). Three visual issues reported: (1) by day the air looks somewhat foggy; (2) the 2 x 3 km high-resolution village box is clearly visible against the surrounding lower-resolution far terrain; (3) the Matterhorn looks ugly.
Expected: Clearer daytime air; less visible transition between high-res and surrounding terrain; a better-looking Matterhorn; sunrise and sunset colours left unchanged.
Repro / where exactly: 0.6.0 Linux release build, free-fly camera viewing the village, far mountains and Matterhorn by day and at sunrise/sunset.
Screenshots: none (distant views from the same session filed under FB-010)
Possibly same as: —
Disposition (0.7.0, 2026-12-01): shipped in 0.7.0 (`docs/releases/v0.7.0.md`): `SkyRig.HAZE_DENSITY = 1.8e-5` with sunrise/sunset colours untouched (`v0.7.0-02`), plus the 16 x 12 km 10 m corner-mean alpine ring (`alpine/village.f32`, 2 m `photo/village_alpine.jpg`, 10 m `42 x 43 km` capture-shadow mask `alpine/village_shadows.png`), inner/outer skirts, and `surroundings.gdshader` (`shadow_lift = 3.0`, `roughness = 0.95` Schlick-GGX, triplanar CC0 `rock_face_03` on 35-55 deg non-snow slopes; `v0.7.0-03`, `-05`, `-06`, `-07`, `-08`, `-10`). Owner PC verification pending in draft Release `v0.7.0`.

### FB-008 · 2026-10-26 · bug · Ground / the river flows side to side, it needs a direction
Machine: linux (the owner's laptop: RTX 3060 Laptop GPU 6 GB plus AMD Vega iGPU, EndeavourOS, KDE Plasma on Wayland, 1920x1080 at 300 Hz; as FB-003)
Build: 0.3.1 (dist 5b51347; the owner's local session verified the five Linux files and the mattini-0.3.0/ rollback against the README's checksums)
Impact: degraded
Owner's words: "river flows but side to side, we will need to give it a direction. everything else is good"
What happened: Filed by the 0.3.1 release session from the owner's message in its chat (the clerk was not in the loop). The river now visibly moves, but its two ripple patterns drift apart in opposite directions at 0.8 m/s with no net direction (0.3.1's design, the owner's answer at the go), which reads as side to side.
Expected: the river flows in one direction, downstream.
Repro / where exactly: 0.3.1, the Vispa in the village, any view.
Screenshots: none
Possibly same as: FB-003 (archived, shipped in 0.3.1)
Disposition: → the next release's triage (0.4.0): a flow direction per stretch from swissTLM3D's river lines (the option offered at 0.3.1's go, pipeline work), or one fixed downstream direction for the village's Vispa (a shader change, wrong wherever a stream runs another way). Release session, 2026-10-26.
Disposition (0.4.0 go): taken into 0.4.0, the owner's "1b": a direction per stretch from swissTLM3D's watercourse lines, which swisstopo draws downstream (SPEC §13 row 53; `docs/history/blocked/2026-10-27-1.md`). Release session, 2026-10-27.
Disposition (0.4.0, 2026-10-29): shipped in 0.4.0, the owner's "1b": a flow direction per stretch from swissTLM3D's watercourse lines (briefs v0.4.0-01 to -03); measured in a software render the ripples move downstream at 0.71 to 0.80 m/s within 0.4 degrees of the local flow; not seen by eye by anyone yet (`docs/releases/v0.4.0.md`). Release session, 2026-10-29.

### FB-007 · 2026-10-17 · bug · Performance / GPU runs flat out, also while paused (no frame cap)
Machine: linux (the owner's laptop: RTX 3060 Laptop GPU 6 GB plus AMD Vega iGPU, game on the NVIDIA GPU via prime-run; EndeavourOS, KDE Plasma on Wayland, NVIDIA driver 610.57.04, 1920x1080 at 300 Hz)
Build: 0.3.0 (dist 5f08379)
Impact: degraded
Owner's words: not stated (the owner said "fluid"; the GPU load is the tester's measurement)
What happened: MEASURED over ~15 min (432 samples every 2 s): GPU utilisation 94 % on average, 100 % at peak, also while paused in the Esc menu; 87 C and 111 W at peak. The display runs at 300 Hz and project.godot sets no frame cap, so the GPU renders flat out all the time: heat and fan noise on a laptop. No frame rate was measured (no counter in the game, no MangoHud installed).
Expected: not stated.
Repro / where exactly: 0.3.0 dist build on the laptop, windowed, any view including the Esc menu. Samples: ~/mattini-test-0.3.0/resources.csv on the owner's laptop.
Screenshots: none
Possibly same as: FB-004 (item 10)
Disposition: → M4-08 (frame cap 60 in the project) and M4-10 (15 while the pause screen is open); SPEC §13 row 45. Design, 2026-10-17.
Disposition (0.3.1): Shipped in 0.3.1 (2026-10-26, `docs/releases/v0.3.1.md`): at most 60 frames a second (v0.3.1-02, `b784d96`) and 15 while the pause screen is open (v0.3.1-05, `8dd6949`); the exported build printed `Project FPS: 60` at the release gate. The GPU load on the owner's laptop is the owner's to read. Release session, 2026-10-26.

### FB-006 · 2026-10-17 · bug · Log / output held back until the game exits
Machine: linux (the owner's laptop: RTX 3060 Laptop GPU 6 GB plus AMD Vega iGPU, game on the NVIDIA GPU via prime-run; EndeavourOS, KDE Plasma on Wayland, NVIDIA driver 610.57.04, 1920x1080 at 300 Hz)
Build: 0.3.0 (dist 5f08379)
Impact: degraded
Owner's words: not stated (tester's observation)
What happened: During ~3 minutes of running, godot.log and stdout showed only the first 2 "mattini" lines (the two data pack lines); the other 6 appeared only when the game quit. A crash would likely lose them, the moment they are needed. The tester notes Godot's project setting application/run/flush_stdout_on_print is off by default in release builds, likely relevant (the tester's guess).
Expected: not stated.
Repro / where exactly: 0.3.0 dist build on Linux; watch godot.log or stdout while the game runs.
Screenshots: none
Possibly same as: FB-004 (other observations)
Disposition: → M4-08 (`application/run/flush_stdout_on_print` true: release exports flush stdout and godot.log per line, measured in Godot's source); SPEC §13 row 45. Design, 2026-10-17.
Disposition (0.3.1): Shipped in 0.3.1 (2026-10-26, `docs/releases/v0.3.1.md`): `application/run/flush_stdout_on_print` true (v0.3.1-02, `b784d96`); the release gate saw the exported Linux build's pack and startup lines in the console and in `godot.log` while it was still running. Release session, 2026-10-26.

### FB-005 · 2026-10-17 · bug · Errors / missing photo pack message names the pipeline, not the pack
Machine: linux (the owner's laptop: RTX 3060 Laptop GPU 6 GB plus AMD Vega iGPU, game on the NVIDIA GPU via prime-run; EndeavourOS, KDE Plasma on Wayland, NVIDIA driver 610.57.04, 1920x1080 at 300 Hz)
Build: 0.3.0 (dist 5f08379)
Impact: degraded
Owner's words: not stated (the owner declined this test: "no i dont want to do that. if there are real errors i will screenshot them, i wont fabricate them"; found by the tester, MEASURED)
What happened: With mattini-photo.pck moved aside, the game did not crash and kept running; the log carries "ERROR: PhotoGrid: res://assets/generated/manifest.json: the photo res://assets/generated/photo/village.jpg is missing; python -m mattini photo rebuilds it". The message gives a developer hint (run the pipeline) and never names mattini-photo.pck, which is what a player of the shipped build would be missing. Whether an error panel appeared on screen: unknown (nobody looked; the tester closed the game after ~30 s). The pack was restored, checksum OK.
Expected: not stated.
Repro / where exactly: 0.3.0 dist build, start with mattini-photo.pck removed from the game folder. Log: ~/mattini-test-0.3.0/mattini-0.3.0-no-photo.log on the owner's laptop.
Screenshots: none
Possibly same as: FB-004 (item 9)
Disposition: → M4-08 (DataPacks names a missing pack, the folder and what it holds; in an export the readers' hint says to download the release folder again, not the pipeline) and M4-10 (DataPacks' errors on the error panel); SPEC §13 row 45. Design, 2026-10-17.
Disposition (0.3.1): Shipped in 0.3.1 (2026-10-26, `docs/releases/v0.3.1.md`): DataPacks names a missing pack, its folder and what it holds, and the readers' messages in a release say to download the release folder again (v0.3.1-03, `041c0d8`); the error panel lists the missing packs (v0.3.1-05, `8dd6949`); `tools/export.sh` refuses a release with other packs (v0.3.1-04, `f0b7df0`). The release gate's run with `mattini-photo.pck` moved aside logged both lines; the panel was seen only in a software render. Release session, 2026-10-26.

### FB-003 · 2026-10-17 · bug · Ground / river water effect (village, close up)
Machine: linux (the owner's laptop, not the RTX 4090 PC: RTX 3060 Laptop GPU 6 GB plus AMD Vega iGPU, game on the NVIDIA GPU via prime-run, Vulkan 1.4.341, Forward+; EndeavourOS, KDE Plasma on Wayland, NVIDIA driver 610.57.04, 15 GB RAM, 1920x1080 at 300 Hz, windowed, on AC, performance profile)
Build: 0.3.0 (dist 5f08379, all 10 files match the README's SHA-256 block; pause screen shows "mattini 0.3.0")
Impact: degraded
Owner's words: "water moves but very slightly and looks weird."
What happened: From the tester's report (Claude's reading of the shots, not the owner's verdict): up close the water is near-black with large white glints that change between two shots taken 5 s apart; a hard stepped edge with a jagged white rim where it meets the bank; the effect covers only a patch near the camera, the river beyond shows the flat photo.
Expected: not stated.
Repro / where exactly: Low over the river (the Vispa, guess) in the village, looking upstream along it, close to the water. Time of day and weather not stated. Item 4 (ground) of the 0.3.0 test.
Screenshots: shots/FB-003-a.png (11:47:45: low over the river, near-black water patch with white glints in the foreground, its jagged white rim at the bank; the river further up shows the flat photo; dark cone trees and pale block buildings either side), shots/FB-003-b.png (11:47:50, the same view 5 s later)
Possibly same as: —
Disposition: → M4-06 (measured: 94 % of the Vispa's channel carries the water class, so the "patch" is the shading: albedo × 0.9, roughness 0.3, turbulent ripples at 0.8 m/s, the bank eased over 1 m; docs/briefs/sketches/M4-soften/README.md); SPEC §13 row 45. Design, 2026-10-17.
Disposition (0.3.1): Shipped in 0.3.1 (2026-10-26, `docs/releases/v0.3.1.md`): the water in the photo's own colour (× 0.9), roughness 0.3, ripples at 2 m and 3.4 m drifting apart at 0.8 m/s with no net direction (the owner's answer at the go), the bank eased over 1 m (v0.3.1-01, `9793026`). Whether it reads right, and whether the near-black patch was a real or a baked shadow (not changed), is the owner's look. Release session, 2026-10-26.

### FB-002 · 2026-10-14 · idea · Game type / collaborative "Zermatt builder"
Machine: not stated
Build: 0.2.0 (same test session as FB-001)
Impact: wish
Owner's words: a collaborative "Zermatt builder" that could be used for a variety of projects (relayed in the tester's summary, not a verbatim owner quote).
What happened: Not a defect. An idea for the game type, which is still an open decision. The tester asks that it be raised at M3 planning, because "collaborative" implies networking and saved edits, which affect the architecture early.
Expected: not stated
Repro / where exactly: not applicable
Screenshots: none
Possibly same as: —
Disposition: declined for now (design, 2026-10-14): the game type stays OPEN by the owner's word, "keep open, lets just build the map first. i want it as detailed and beautiful as possible" (SPEC §13 row 34). The idea is on the board's Ideas list. Its two early architectural needs are noted there: every machine already rebuilds the same base world (Hard Rule 5, every file checked by SHA-256), and M3 gives the game each building's id (M3-05, M3-12).

### FB-001 · 2026-10-14 · design · Look / terrain and building colour (visual direction)
Machine: linux (EndeavourOS, kernel 7.1.9, KDE Plasma on Wayland, RTX 4090, NVIDIA driver 610.57.04, Vulkan 1.4.341)
Build: 0.2.0 (dist 5ce4888, all three files' SHA-256 equal to the README; pause screen shows 0.2.0)
Impact: degraded
Owner's words: "it's definitely too white." Owner's request, as relayed: buildings and terrain are nearly the same colour and the roofs barely differ from the walls; the owner now wants the realistic route instead of the stylised diorama look.
What happened: In the start view everything is near-white or pale grey; the buildings and the ground read as one colour, and the roofs are hardly distinguishable from the walls. This reverses SPEC §10's look and the board's "Photorealism: not planned", so it is for M3 planning.
Expected: Realistic colour (owner's direction, not a specified target).
Options the tester listed to put to the owner: (a) real colours from swisstopo data: SWISSIMAGE on the terrain, roof colours sampled from it, trees from the surface model; (b) (a) plus textured materials; (c) full photorealism. The tester suggested (a) first.
Repro / where exactly: Start view of the 0.2.0 build, looking up the valley with the village in the foreground. Time of day and weather not stated. Renderer was Forward+, as designed.
Same test, results the owner reported as all OK: (1) it starts: log has both startup lines (terrain village loaded, 4001 x 6001 vertices at 0.5 m; buildings village loaded, 1486 buildings in 6 chunks, 178910 triangles), no ERROR line, only the known Terrain3D deprecation warning; while running about 1.0 GB RAM, 1.1 GB VRAM, GPU around 44%. (2) The pause screen shows 0.2.0, the credits list both datasets, and the credits scroll. (3) The buildings sit right on the terrain: none floating, sunk, holed or inside-out; shadows and contour lines render. (4) Flight is smooth, including at Shift speed. (5) The controls are good. Not tested yet: the Windows build.
Screenshots: shots/FB-001-a.png (the start view: village houses in the foreground, the valley and a river or road running up the middle, steep slopes either side with contour lines; all pale grey-white, the sky pale blue-grey; the pause screen is not open)
Possibly same as: —
Disposition: → M3-04 to M3-07, M3-09 to M3-12 and M3-14 (arc M3, the realistic look the owner chose on 2026-10-14: SPEC §13 rows 29–33; docs/briefs/M3-plan.md). Design, 2026-10-14.
Closed: shipped in 0.3.0 (2026-10-16). The owner's first look at 0.3.0 (FB-004, 2026-10-17): "looks not bad"; the tester read it as not too white but flat and grey, which M4 takes up (FB-004's disposition). Design, 2026-10-17.
