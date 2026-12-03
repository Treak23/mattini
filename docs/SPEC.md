# SPEC.md — mattini, design of record (v0, 2026-09-24; amended at the M0 close, at M1 planning, at the M1 close, at M2 planning and at M2's review, 2026-09-25, at M3 planning, 2026-10-14, and at the process change of 2026-10-24)

Written by the design realm with the owner from `docs/start.md` Part 1 / 1A and the
owner's day-one answers. Only the release session or a `design` conversation edits this
file (DESIGN.md standing rule 8). `CLAUDE.md` holds the
rules; this file holds what is built and why. Markers: **OPEN** = not decided (asked,
never picked silently); **PROPOSED** = suggested, not yet confirmed by the owner.

## 1. What and why

A desktop game set in Zermatt (Mattertal, Valais), built on swisstopo's open geodata, in a
realistic look made from that data: the aerial photo on the ground, roof colours from it,
trees where the LiDAR found them (the owner, 2026-10-14, FB-001: "it's definitely too
white"; until then the look was a stylised "diorama / architectural model", §13 row 29).
What the data does not give (walls, tree species) is a labelled placeholder, never
invented as if it were data. It is the owner's learning project (game development, and
what real open Swiss geodata makes possible), shared later with a few people who have
powerful PCs. A commercial release is undecided and not ruled out, so everything stays
licence-clean.

## 2. v1 scope

**In v1 (`1.0.0`, "Zermatt Base Map v1", amended 2026-12-02, §13 rows 50, 62–65):**

- A pure measured-data sandbox of the full Zermatt municipality (466 tiles, mixed-resolution
  0.5 m valley / 2.0 m outer terrain, 0.2 m / 1.0 m aerial photo, swissBUILDINGS3D 3.0 + roof
  colours, swissTLM3D surfaces/flowing water and 3D bridge decks, 60 × 50 km Sentinel-2-filled
  surroundings, and capture-shadow lifting) with a free-fly camera.
- The real day/night cycle (real solar and lunar positions for Zermatt, time control, clear
  alpine physical sky, stars, dynamic shadows).

**Moved to game branches/forks (§13 rows 50, 62–63):** procedural 3D trees, walking /
first-person collision, weather effects (M6), procedural steep-wall grain / close-range detail
below 30 m, and any game mode. **Postponed past v1:** Godot 4.8 migration.

**Not in v1:** browser and mobile builds; photorealism beyond what the data gives (hand-made
or procedural detail everywhere: the owner chose the data-made look, option (a), not (c),
2026-10-14); any game mode; Google Maps / Google 3D Tiles data (its licence forbids
shipping or deriving from it); hand-modelled façades for every building.

**Milestones:** M0 Setup · M1 Terrain · M2 Buildings · M3 Surfaces · M4 Sun cycle · M5 Scale up
(all complete in `1.0.0`). M6 Weather and walking move to game branches/forks (§13 row 63).

## 3. Platforms and machines

Desktop only: Windows and Linux (owner's machines: Windows and EndeavourOS, RTX 4090).
macOS is **OPEN**. Browser and mobile are dropped.

## 4. Stack (pinned)

| Part | Pin | Source (reachable from a cloud container) | Why |
|---|---|---|---|
| Engine | Godot **4.6.3-stable**, standard build (not .NET) | `downloads.godotengine.org` mirror; Linux zip SHA-256 `d0bc2113065e481c9c2c2b2c37daa4e8be3fe9e27f0ab9ab0b6096e9a37907f3` | Owner's choice; Terrain3D 1.0.2 officially supports 4.4–4.6 |
| Language | GDScript | — | Owner's choice |
| Terrain | **Terrain3D 1.0.2** (MIT, C++ GDExtension) | Godot Asset Store: `store.godotengine.org/asset/tokisangames/terrain3d/`, download `https://store.godotengine.org/asset/tokisangames/terrain3d/download/1377/`, file `Terrain3D_v1.0.2-stable-2.zip`, SHA-256 `a071850250ec5e596aa54da61c01d75768774eb379ee997584d426a45f4884a2` (re-measured 2026-09-25) | Owner's choice |
| Renderer | Forward+ (Godot's desktop default) | — | Design (reversible): the owner's GPUs are desktop RTX-class |
| Game tests | **GUT 9.6.1** (MIT) | git tag `v9.6.1` of `github.com/bitwes/Gut` (commit `c80954f47bed74a0a2c471d472c0389f98e0a8f6`); `git clone` works in containers | Design, delegated by the owner (§13) |
| GDScript lint | gdtoolkit **4.5.0** (`gdlint`, `gdformat`) | PyPI, as a pipeline dev dependency | One tool environment for all linting |
| Pipeline | Python **3.13** via **uv**, lockfile committed | uv installs Python itself (works in containers) | Design, delegated by the owner (§13) |
| Python checks | pytest, ruff | PyPI | — |
| Raster reading | **rasterio** (bundles GDAL) and **numpy**, the versions uv resolves, locked (confirmed by design at M1 planning, 2026-09-25) | PyPI wheels for Python 3.13 on Linux and Windows | Reads swisstopo's GeoTIFF tiles with their georeference, which the terrain step checks; measured: rasterio 1.5.1 (GDAL 3.12.4) and numpy 2.5.3 read the real 2024 tiles |
| Vector reading | **fiona** (bundles GDAL), the version uv resolves, locked (confirmed by design at M2 planning, 2026-09-25) | PyPI wheels for Python 3.13 on Linux and Windows (`fiona-1.10.1-cp313-cp313-win_amd64.whl` exists) | Reads swissBUILDINGS3D 3.0's zipped FileGDB from memory (`fiona.io.ZipMemoryFile`); measured: fiona 1.10.1 (GDAL 3.9.2) reads the layer `Building_solid` as MultiPolygon Z triangles, and works beside rasterio's GDAL 3.12.4 in one process. pyogrio cannot: it refuses the layer's geometry type, TIN Z (measured) |

Measured on 2026-09-24 in a cloud container: Godot 4.6.3 runs headless; GUT 9.6.1 runs
headless with a non-zero exit on a failing test; Terrain3D 1.0.2 loads headless in 4.6.3
and heights imported through its API read back exactly; gdlint/gdformat run; `uv python
install 3.13` works. Binary wheels exist for Python 3.12 and 3.13 on Linux and Windows for
numpy, rasterio (bundles GDAL), pyproj (bundles PROJ), shapely (bundles GEOS), pyogrio,
laspy + lazrs and trimesh; rasterio and numpy were confirmed at M1 planning (the table
above), the others not yet (CLAUDE.md §Stack: each is confirmed by the design realm before
it is added). The hazards found while measuring are
in brain.md §Hazards.

github.com release downloads and codeload are refused inside cloud containers (HTTP 403);
`git clone` of public repositories works. That is why Godot comes from its mirror and
Terrain3D from the Asset Store.

## 5. Data sources and licence

**Terms:** "Terms of use for free geodata and geoservices (OGD) from swisstopo", version
1.3.2021 (published 26 August 2022): the data may be used, distributed, made accessible,
enriched, processed and used commercially; a reference to the source is mandatory
(`©swisstopo` or "Federal Office of Topography swisstopo" among the accepted wordings).
Different wording is required only for swissALTIRegio and swissEO. mattini uses swissALTIRegio
from 0.6.0 (the mountains around the area, drawn, which also shade the village; SPEC §13 rows 42 and 59): its own source text, which
names swisstopo and the foreign height models it includes, is printed whole in the credits
(`docs/briefs/sketches/m4-design.md` §1a; brief M4-01). The credits carry `© swisstopo` for the
other datasets (CLAUDE.md Hard Rule 3).

Access: the STAC API at `https://data.geo.admin.ch/api/stac/v1/` (STAC 1.0.0, no key).
Items are addressed by id; assets carry `file:checksum` as a multihash (`1220` + SHA-256).

| Dataset | STAC collection | What we measured (2026-09-24) | Used for |
|---|---|---|---|
| swissALTI3D | `ch.swisstopo.swissalti3d` | 1 km tiles, editions 2019 and 2024 for all six village tiles; COG GeoTIFF at 0.5 m (18.1 MB per tile) and 2 m (1.2 MB); EPSG:2056 + EPSG:5728 (LN02 heights) | Terrain (M1) |
| swissSURFACE3D | `ch.swisstopo.swisssurface3d` / `…-raster` | LAZ point cloud 169–287 MB per tile; the 0.5 m surface-model COG per tile, 15.5–16.9 MB, one edition per tile (2623-1095 2022, the five others 2021; flown 2021–2022) | Capture-shadow mask (0.5.0+, `shadows`; procedural 3D trees removed in `1.0.0` per §13 row 62) |
| swissBUILDINGS3D 3.0 | `ch.swisstopo.swissbuildings3d_3_0` | Current edition (2026) only as ONE national FileGDB of 14.1 GB; per-map-sheet items exist for 2015/2016 and 2020 (sheet 1348-11: 9.1 MB GDB zip; the village's six sheets 14.2 MB together, 14'210'379 bytes, measured 2026-09-25). 2.0 (`ch.swisstopo.swissbuildings3d_2`) has per-sheet DXF up to 2024-05, but 1'272 of its 2'376 village parts are open meshes (measured) | Buildings (M2): the 2020 edition per map sheet, the owner's choice (§8 *The buildings*; §13 row 22) |
| SWISSIMAGE 10 cm | `ch.swisstopo.swissimage-dop10` | 1 km tiles, editions 2017, 2020, 2023; 2023 flown 6–7 Sep 2023 (~11:30 UTC), its real detail over Zermatt 25 cm published at 10 cm; 43–45 MB per tile (0.1 m, JPEG-in-COG), 0.2 MB (2 m) | The photo on the terrain and the roof colours (M3): edition 2023 at 0.1 m, the owner's choice (§13 rows 29, 30) |
| swissALTIRegio | `ch.swisstopo.swissaltiregio` | 10 km XYZ zips (z in whole centimetres, no nodata), edition 2026-06; the 30 tiles E 2595 to 2645, N 1074 to 1114 cover the village's 42 x 43 km window (179'684'396 bytes), Italy included; its own source text is credited whole | The far terrain's heights (0.6.0) |
| SWISSIMAGE 2 m (`swissimage_far`) | `ch.swisstopo.swissimage-dop10` | The `_2_2056.tif` asset of each 1 km item, edition 2023: 500 x 500 px RGB JPEG-in-COG, about 165 kB; 1220 of the window's 1806 cells have an item, 586 (Italy) none; 201'117'688 bytes | The far terrain's colour (0.6.0) |
| swissTLM3D | `ch.swisstopo.swisstlm3d` | National only (2026-02): 2.88 GB FileGDB zip (per-table deflated members), 4.8 GB GeoPackage zip (one deflated 10.8 GB member, unreadable in part) | Roads, paths, water, rock on the terrain (M3) and 3D bridge decks (1.0.0): the FileGDB, read from its zip (§13 rows 33, 65) |
| swissNAMES3D | `ch.swisstopo.swissnames3d` | National (2026): CSV/GDB/GPKG/SHP | Place names |

Pinned editions live in `config/datasets.json`; the pipeline never asks for "the latest"
(Hard Rule 5: same inputs, same outputs). A new edition is a deliberate config change.
swisstopo can also republish a tile inside an edition (its STAC item carries an `updated`
time); the M0 download would then fetch the new file and `provenance.json` would change,
visibly but without anyone deciding it. Decided at the M0 close, built in M1: the
repository pins the SHA-256 of every tile the pipeline uses, and the download refuses a
published checksum that differs from the pinned one, so a republished tile is a deliberate
change like a new edition.

**The lock** (form chosen at M1 planning, 2026-09-25, brief M1-01; the buildings' entry
since M2-03): `config/datasets.lock.json`, written only by `python -m mattini lock terrain`
and `python -m mattini lock buildings` from the checksums swisstopo publishes (STAC items
only, no file is downloaded) and committed, like `uv.lock`. Each command replaces its own
entry and keeps the other. `{"schema": 1, "datasets": {"swissalti3d": {"collection",
"edition", "resolution_m", "tiles": {"<tile>": {"file", "sha256"}}}, "swissbuildings3d":
{"collection", "edition", "sheets": {"<sheet>": {"file", "sha256"}}}}}`, exact key sets,
sorted keys, 2-space indent, LF. `download terrain` and `download buildings` compare every
published checksum with the lock before they fetch or delete anything, and refuse a
difference, naming the tile or sheet, both values and the command. A lock written by a
command (rather than checksums typed into `datasets.json`) scales to M5's many tiles. The
six 2024 village tiles' checksums were re-read from the live STAC items on 2026-09-25 and
equal those brief M0-04 recorded; the six 2020 village sheets' were read at M2 planning
and again by the M2 review (identical). Adopting a new edition or a republished file is a
design change, not a command: after `lock`, design recomputes the expected values in
`config/terrain.json` and `config/buildings.json` and their `computed_for` (§8), and until
it does, the steps and `manifest` refuse, saying so (M2 R1 P-02, I-01).

**The photo, the surface model and swissTLM3D (M3 planning, 2026-10-14; brief M3-03).**

*Datasets.* `config/datasets.json` gains `swissimage` (`ch.swisstopo.swissimage-dop10`,
edition `2023`, `resolution_m` 0.1), `swisssurface3d` (`ch.swisstopo.swisssurface3d-raster`,
`editions` `["2021", "2022"]`, `resolution_m` 0.5) and `swisstlm3d` (`ch.swisstopo.swisstlm3d`,
edition `2026-02`), each `© swisstopo`. A dataset names its collection, its attribution and
exactly one of `edition` (a year `YYYY`, or `YYYY-MM` with the month 01 to 12, as the
national products are named) or `editions` (a non-empty list of distinct years in ascending
order: the editions a tile may be published in, exactly one per tile; swissSURFACE3D covers
the village with two flights, 2623-1095 in 2022 and the five others in 2021, measured).
Both or neither is refused as "exactly one of edition and editions", naming the file and
the dataset. A command or step that needs one edition refuses a list, and the other way
round, naming config/datasets.json (a refusal, not a traceback; M2 R1 I-05).

*Items and assets.* Items are addressed by id: `swissimage-dop10_<edition>_<tile>`,
`swisssurface3d-raster_<year>_<tile>`, `swisstlm3d_<edition>`; the asset is the one whose key
ends `_<resolution>_2056.tif` (the photo; not the 2 m one), `_<resolution>_2056_5728.tif` (the
surface; not the `.xyz.zip`) or `_2056_5728.gdb.zip` (the TLM; not the GeoPackage, Shapefile
or INTERLIS zip). A surface item that answers HTTP 404 is absent; any other failure to read
an item is "cannot read the STAC item", never an absence. `file:checksum` comes in
upper-case hex (all 28 assets read); the lock stores lower-case.

*The lock.* Three more entries, exact key sets: `swissimage` {collection, edition,
resolution_m, tiles: {<tile>: {file, sha256}}}; `swisssurface3d` {collection, resolution_m,
tiles: {<tile>: {edition, file, sha256}}}; `swisstlm3d` {collection, edition, file, sha256}.
They are written only by `python -m mattini lock photo`, `lock surface` and `lock tlm`,
from the STAC items only (no request to the file host, not even a HEAD), each replacing its
own entry and keeping every other, sorted, 2-space indent, LF. `lock surface` reads, for
every tile of the area, the item of every year in `editions`; exactly one must exist, else
it refuses naming the tile and the years found (`found none`, `found ['2021', '2022']`) and
writes nothing. A malformed lock is refused naming the file and the five lock commands.

*The downloads.* `download photo`, `download surface` and `download tlm` (`--out`, default
data/raw) write `swissimage/<edition>/`, `swisssurface3d/<editions joined by "-">/`
(`2021-2022`) and `swisstlm3d/<edition>/` under the root, each holding the files under
swisstopo's names and a provenance.json like the terrain's: swissimage with exactly the
terrain's keys; swisssurface3d with `editions` (the config's list) for `edition` and each
tile's `edition` added; swisstlm3d flat, exactly {attribution, collection, dataset,
edition, file, item, schema, sha256, size_bytes, url}. The command prints the provenance
path. Each first checks that the lock's entry is for the config (collection, edition or
editions, resolution; exactly the area's tiles; every surface tile's edition one of
`editions`), naming its lock command; then it compares every published file name and
SHA-256 with the lock before any request for a file and before anything on disk changes,
and refuses a difference naming the tile (`swisstlm3d <edition>` for the TLM), both
checksums and "nothing was fetched", then "A republished tile (file) is adopted only on
purpose: `python -m mattini lock <x>`, then commit the lock, then design recomputes the
expected values in <configs> (docs/SPEC.md §8)", the configs being those whose expected
values record the entry: photo config/photo.json and config/roofs.json, surface
config/trees.json, tlm config/surfaces.json and config/trees.json. `download surface` reads,
for each tile, only the item of the edition the lock pins: choosing the edition is the
lock's, so an edition swisstopo publishes later stops no download of the pinned files (the
next `lock surface` refuses it, and design decides). The photo's and the surface's files
download as the terrain's: `.part`, verified, renamed, one retry, a verified file kept.

*The TLM file* (2'882'823'552 bytes, national). A verified file already there is kept with
no request to the file host. Otherwise the download asks the file host first (HEAD): its
Content-Length is the size, and an `x-amz-meta-sha256` that is present and not the lock's
is refused before any GET, naming the URL and both checksums ("nothing was fetched"; the
file host and the STAC item disagree, try again later). The file downloads to
`<file>.part`. Each GET asks `Range: bytes=<part size>-` once the part holds bytes; a 206
must start there (else the part is deleted), a 200 is the whole file and rewrites the part.
Python's urllib ends a cut body without an error (brain.md H9), so the part's size, not an
exception, shows a cut: a short part is resumed, up to five GETs per round. A part that
reaches the size is verified: equal to the lock's SHA-256 it takes the file's name;
otherwise it is deleted and fetched again once, in a second round with five GETs of its own
(ten at most per run; M3-03 Findings 4, kept 2026-10-15, §13 row 40), then refused. A run that cannot finish
keeps its part and says so, naming `python -m mattini download tlm`, which resumes it; a
Ctrl-C or a crash keeps it too. provenance.json is removed before the first change on disk
and written at the end, as the terrain's. Measured: the host answers Range with 206 and
Content-Range (its HEAD sends no Accept-Ranges) and a range at the end with 416; a real
download stopped at 1.08 GB (Ctrl-C, and `kill -9`) resumed with one Range request and
verified.

*Measured entries (2026-10-14):* `entry_sha256` swissimage 415ed9bc…, swisssurface3d
f73033b1…, swisstlm3d aa909f98… (every file's SHA-256 is in brief M3-03's pinned `test_measured_photo_surface_tlm.py`,
which compares the committed lock with them, and in design's notes
`docs/briefs/sketches/m3-design.md` §1; the entries', the lock's and the provenance files'
SHA-256s are in the brief's decision 7).

*Decided at M3 planning with the measurements:* `resolution_m` is required for `swissimage` and
`swisssurface3d`, as for `swissalti3d` (M3-01); the terrain's and the buildings' republish
refusals name their new dependants too (swissalti3d: config/terrain.json and
config/trees.json; swissbuildings3d: config/buildings.json, config/roofs.json and
config/trees.json); a Ctrl-C in `download tlm` keeps the part and says how to resume, with no
traceback.

## 6. Coordinates (confirmed by the owner on day one)

- Source: Swiss LV95 (EPSG:2056) with LN02 heights (EPSG:5728).
- **Local origin: E 2'623'000 / N 1'096'000** (owner: option c), the south-west corner of
  swissALTI3D tile 2623-1096, which holds the church square. Game chunks line up with
  swisstopo's 1 km tiles and every offset is a whole number.
- 1 Godot unit = 1 m. Godot is Y-up, −Z forward: **x = E − 2'623'000, y = H (real LN02
  metres, no vertical offset), z = −(N − 1'096'000).** This mapping is a rotation, not a
  mirror (east × north = up holds after mapping).
- `height_offset_m` in `config/world.json` is the vertical part of the origin:
  y = H − height_offset_m, and H = y + height_offset_m back, as both halves compute it and
  their tests pin (ruled at the M0 close). It is 0.0, which gives y = H as above; a
  non-zero value lowers the whole world in Godot by that many metres and is a design
  change.
- The one home is `config/world.json` (CLAUDE.md Hard Rule 4). The pipeline reads it; the
  pipeline copies it verbatim into the generated manifest with its SHA-256; the game reads
  the origin and axes only from the manifest (an exported game cannot read files outside
  its own project). A test ties the manifest's copy to `config/world.json`.
- Precision: Godot's `Vector3` is 32-bit; an LV95 coordinate near 2.6 million loses about
  0.25 m in 32 bits. The origin is always subtracted in 64-bit (`float` in GDScript, Python
  floats) before a `Vector3` is built. 32-bit floats keep about 2 mm at 20 km from the
  origin; the Matterhorn summit is 8.3 km from the church square.
- Shared test vectors: `tests/shared/world_vectors.json`, read by the pipeline's and the
  game's tests (the seam between the two halves).

## 7. Areas

**Village area (the M1 test area):** "The entire village" (owner, day one), measured as the
tile-aligned box **E 2'623'000–2'625'000 / N 1'095'000–1'098'000** (2 km × 3 km, six
swissALTI3D tiles: 2623-1095 … 2624-1097). Local coordinates: x 0 … 2000, z −2000 … +1000.

How it was measured: the Federal Register of Buildings and Dwellings (BFS public extract
for Valais, 23 September 2026) lists 1'913 existing buildings in the municipality of
Zermatt (BFS no. 6300). Grouping buildings that lie within 60–100 m of each other gives
one main village cluster of 1'455–1'500 buildings spanning E 2'623'222–2'624'857 /
N 1'095'445–1'097'750; the hamlets (Furi, Zmutt, Findeln and others) form separate
clusters. The box holds the whole main cluster and 1'524 of the 1'913 buildings (80%).
The register was used only to measure the box; it is not a game input.

**Backdrop and the larger area (M5):** the municipality of Zermatt plus 2 km, staged: a per-tile source map, then a mixed-resolution game (§13 row 58); the far mountains drawn from swissALTIRegio (§13 row 59).
**In-game terrain resolution for the village: 0.5 m** (owner, 2026-09-25: "just do 0.5
first for the demo at least, I want to see the capabilities, then I can still soften it
later if needed"). It is one value in `config/terrain.json`; for the terrain, 1 or 2 m is a
config change and a pipeline re-run, no code change. The trees tie it to 0.5 m: they take
their base heights from the 0.5 m grid and refuse any other spacing (the owner, 2026-10-15,
§13 row 37), so softening the terrain first needs the trees step to take its heights at that
spacing, built when it is wanted. Measured at 0.5 m: 4001 × 6001 vertices, a 96 MB
heights file, 2.9 s to load into Terrain3D and about 540 MB of memory in a headless run.

## 8. Architecture (confirmed by the owner on day one)

```
swisstopo STAC API
  → pipeline/  (Python package `mattini`, offline, re-runnable)
       download → crop → re-origin → terrain for Terrain3D (+ LODs where needed)
       → buildings per 1 km chunk (a raw mesh file) → splat maps (SWISSIMAGE + land cover)
       → tree points (surface model − terrain) → vectors (paths, rivers, rail, lifts)
       → manifest
  → game/assets/generated/   chunks + manifest.json
  → game/  Godot: chunk loading, Terrain3D terrain, buildings, materials from the data,
           sun/moon cycle, sky, weather, free-fly camera, walking
```

The game reads only `game/assets/generated/` and its manifest. Start with the village area
end to end before scaling up.

**The manifest** (`game/assets/generated/manifest.json`) is written by the pipeline and is
the game's only source of generated data. It carries at least: `schema` (1), `world` (a
verbatim copy of `config/world.json`) and `world_sha256`; later the datasets used (each
with its edition, inputs' checksums and attribution) and the chunk lists. The credits
screen is generated from it. From M1 its top level is exactly `schema`, `terrain`,
`world` and `world_sha256`; from M2 `buildings` joins them (null until built); from M3 (brief
M3-13) it is exactly `buildings`, `photo`, `roofs`, `schema`, `surfaces`, `terrain`, `trees`,
`world` and `world_sha256`, each block null until built.

**The terrain grid (M1; designed at M1 planning, 2026-09-25).** Tier 1 territory: it
places heights in the world (WORKFLOW §Review policy).

- *Config:* `config/terrain.json`, `{"schema": 1, "areas": {"village": {"computed_for":
  {…}, "expected_sha256": {"0.5": …, "1": …, "2": …}, "spacing_m": 0.5}}}`: one area,
  which is also the area the download, the lock and the buildings serve (M2-01, M1 R1
  T-06); spacing 0.5, 1 or 2 m (the source is 0.5 m); the expected output per spacing and
  what it was computed for (below).
- *Inputs:* the tiles listed in the download's `provenance.json` only (D9), refused
  unless its edition, resolution and tile list match the config; every file's SHA-256
  equal to the lock's; every tile where its id says (EPSG:2056, 2000 × 2000 pixels of
  0.5 m, its 1 km square); no nodata and no non-finite value. Each refusal names the tile
  and the command that fixes it.
- *The grid:* a vertex every `spacing_m` from the area's north-west corner, its edges
  included: `(e_max − e_min) / s + 1` columns by `(n_max − n_min) / s + 1` rows (the village
  at 0.5 m: 4001 × 6001). Row r, column c is the vertex at LV95 (e_min + c·s, n_max − r·s),
  which is local x = x_min + c·s, z = z_min + r·s. Only the owner's mapping (x = +e,
  y = +h, z = −n) is supported for terrain; both halves refuse another, so a rotated world
  cannot be mis-placed silently.
- *The heights:* each vertex's height is the area-weighted mean of the source pixels under
  the s × s square centred on it, clipped to the area, minus `height_offset_m` (so local
  y), computed in 64-bit and rounded once to 32-bit. For 0.5 and 1 m that is the mean of
  the 2 × 2 pixels around the vertex; for 2 m of the 4 × 4; at the area's edges only the
  pixels inside count. Why: swissALTI3D pixels are areas whose centres lie 0.25 m off the
  metre grid, while Terrain3D's vertices sit at whole multiples of the spacing (measured
  2026-09-24). The sums of up to 16 32-bit heights are exact in 64-bit, and so is the
  subtraction of every offset in use (0, 1000 and −12.25 m; an offset with many binary
  fraction digits would round twice, by at most one 32-bit step, M1 R1 T-08), so every
  correct implementation gives the same bits on every machine: the village at 0.5 m is
  `b6334c1fdc992f0576bc59efd51484db2178cbe399ad46512a4bf510abb9411a` (96'040'004 bytes),
  measured with two independent implementations; seven flat and sloped points agree with
  swisstopo's height service within 0.19 m.
- *The files:* `game/assets/generated/terrain/<area>.f32`, little-endian 32-bit floats,
  row-major, rows north to south (+z), columns west to east (+x), no header; its
  description `terrain/<area>.json` next to it, which `manifest` copies verbatim into the
  manifest's `terrain` block: exactly `area`, `columns`, `file` (relative to the manifest's
  folder), `format` (`float32-le`), `lv95_box`, `rows`, `sha256`, `source` (`attribution`,
  `collection`, `dataset`, `edition`, `resolution_m`, `tiles` [`sha256`, `tile`]),
  `spacing_m`, `world_sha256`. `terrain` is null until a terrain is built.
  `python -m mattini terrain` builds it and rewrites the manifest; `manifest` refuses a
  built terrain whose `world_sha256`, spacing, edition, resolution or heights file no
  longer match, naming `python -m mattini terrain` (a changed height offset would
  otherwise lift or sink the world, Hard Rule 4). From M2 it also refuses a `source` that
  is not exactly the datasets config's attribution, collection, edition and resolution
  and, in order, the tiles covering the area with the SHA-256s the lock pins (exact key
  sets; M1 R1 T-03, T-04).
- *The expected output (M2 planning, 2026-09-25; lesson 38):* the SHA-256 of every
  heights file the configured area can be built to is design data in
  `config/terrain.json`, keyed by spacing as swisstopo writes it (`"0.5"`, `"1"`, `"2"`).
  The village: 0.5 m `b6334c1f…` (above), 1 m
  `71bd4f174dfc3d07a3becace073c62bdf6b5cc010072a5e483a484210e8bc333` (24'020'004 bytes),
  2 m `d6c1d558fee28c91472f2fea9c5db06d9b74480dd22f77554bf7037beec794ce` (6'010'004 bytes),
  each computed two independent ways (the pipeline's code and an exact area-overlap
  implementation that shares none of it). `terrain` compares its output with the value
  for its spacing before writing anything and refuses a difference, naming both;
  `manifest` refuses any other file. So the owner's switch to 1 or 2 m (§7) stays a
  config change for the terrain (the trees refuse it, §7), and a machine or a code change that computes other heights says so
  itself (M1 R1 T-01). A gate test builds a terrain from 2 × 2 synthetic tiles cut by
  its area, pinned to exact bytes at 2 m and 0.5 m.
  Each area also records what its values were computed for (M2 R1 P-02, I-01; brief
  M2-07): `computed_for`, exactly `{"inputs_sha256", "world_sha256"}`, the SHA-256 of
  `config/world.json`'s bytes and of the lock's entry for the dataset rendered canonically
  (`json.dumps(entry, sort_keys=True, separators=(",", ":"), ensure_ascii=False)`, UTF-8).
  The step and `manifest` compare both before any output, and refuse a difference as what
  it is: a changed world or adopted new inputs, a design change after which design
  recomputes the expected values, never a fault of the machine or the code. Their order
  (from brief M3-01, M2 V1-P-01 and P-07): the world, then the lock's fit, then the inputs,
  then provenance and files (the step) or the block (`manifest`). The fit is one rule for
  download, step and `manifest`: the entry's collection, edition and resolution are the
  datasets config's, and it pins exactly the area's tiles or sheets; an unfitting lock is
  refused naming `python -m mattini lock <x>` and no other command. A missing download is
  refused naming `python -m mattini download <x>`, before anything is written: no
  provenance before any progress line, a file it lists absent when that file is read. An area's keys are
  exactly `computed_for`, `expected_sha256` and `spacing_m`.
- *The game:* `TerrainGrid` reads the block and the file, checks the file's size and
  SHA-256 and the block against its own manifest (not the box against the world config's
  area: `manifest` is the one check of the box, rows and columns, M2-06, and every
  manifest the game reads is written by it), and places the grid through
  `WorldConfig` (x_min, z_min from the box's north-west corner), never by subtracting an
  origin itself. `TerrainLoader` builds the Terrain3D node: vertex spacing = the grid's
  spacing; regions 1024 m wide (region size 1024 / spacing vertices; with Terrain3D's 32 × 32
  region map that allows ±16 km around the origin); the heights imported as region-aligned
  images, because `import_images` snaps an image to the corner of its region; vertices of
  the loaded regions outside the grid are holes; world background none and no collision in
  M1; the ordering Terrain3D needs (brain.md H11).
- *Shared fixture:* `tests/shared/terrain_fixture/` and `tests/shared/terrain_vectors.json`
  (a synthetic world with a different origin and a 1000 m height offset, a 23 × 40 pixel
  source and the expected output, computed by design two independent ways): the pipeline
  must reproduce it byte for byte and the game must read its heights back from Terrain3D
  on their own vertices. That is the seam between the halves (lesson 3). A second one
  since M2 (M1 R1 T-02): `tests/shared/terrain_fixture_nw/` and
  `tests/shared/terrain_vectors_nw.json`, a world whose grid lies north-west of its origin
  (x −1036 … −1012, z −1034 … −1008), at 2 m, across the edges of four Terrain3D regions,
  with a height offset of −12.25 m, where the village's placement differs from the first
  fixture's. Each fixture folder holds a `datasets.lock.json` pinning its source as the
  1 km tile it lies in (M2-01, for T-04's check).

**The buildings (M2; designed at M2 planning, 2026-09-25, on the source of §13 row 22,
which the owner chose).** Tier 1 territory: it places buildings in the world (WORKFLOW §Review
policy).

- *Source:* swissBUILDINGS3D 3.0 beta, edition 2020, per map sheet: STAC collection
  `ch.swisstopo.swissbuildings3d_3_0`, item `swissbuildings3d_3_0_2020_<sheet>`, asset
  `swissbuildings3d_3_0_2020_<sheet>_2056_5728.gdb.zip`, a zipped FileGDB holding one
  folder `<name>.gdb`; its layer `Building_solid` holds one closed triangle solid per
  building (an Esri MultiPatch, which fiona reads as a MultiPolygon Z whose every polygon
  is one triangle), EPSG:2056 with LN02 heights, attributes including `UUID` and
  `OBJEKTART`.
- *Sheets:* the LK25 sheet `1000 + 20 r + c` covers E 2'480'000 + 17'500 c to
  2'480'000 + 17'500 (c + 1), N 1'302'000 − 12'000 (r + 1) to 1'302'000 − 12'000 r. Its
  sixteenth `<sheet>-<q><s>` is quadrant q (1 north-west, 2 north-east, 3 south-west,
  4 south-east; 8'750 m × 6'000 m), then sub-quadrant s of it (same order;
  4'375 m × 3'000 m). Example: 1348-11 is E 2'620'000–2'624'375, N 1'095'000–1'098'000.
  The buildings step uses every sheet whose box comes within 100 m of the area's box
  (distance ≤ 100 m, touching included), sorted by sheet id as text, and selects buildings
  by the area, never by their sheet. Measured at M2 planning: the grid matches all 34
  sheets of the 2020 edition around Zermatt within 7 mm; buildings overhang their sheet by
  up to about 12 m; three of the 2'134 in the village's six sheets have their bounding-box
  centre up to 3.6 m outside their own sheet; no building is in two sheets. The grid
  places only the sheets 1000 to 1999 and nothing east of E 2'830'000: `sheet_box` refuses
  an id of 2000 or above, and `sheets_near` a box within the margin of that edge, since
  other ids follow another scheme (M2 R1 I-06). The lock's `swissbuildings3d` entry pins
  exactly the area's sheets: `download buildings` and the step refuse another set, naming
  `python -m mattini lock buildings`, and `manifest` refuses it too (I-04). The download's refusal of
  a republished file adds design's step: after the lock, design recomputes the expected
  values (P-02, I-01).
- *Reading:* each zip is opened from the very bytes whose SHA-256 was checked against the
  lock; its one `.gdb` folder, layer `Building_solid`. Every feature must have a
  non-empty text `UUID`, and a geometry that is a MultiPolygon Z whose every polygon is
  exactly one ring of four points with the first equal to the last (a triangle), else the
  feature is refused (naming sheet and UUID).
- *Snapping:* every coordinate is snapped to the file's storage grid in 64-bit:
  E' = round(E × 1000) / 1000, N' = round(N × 1000) / 1000 (1 mm), H' = round(H × 10000) /
  10000 (0.1 mm), where round is round-half-to-even to an integer and the division is the
  correctly rounded 64-bit division. A coordinate whose |v − v'| exceeds 1e-6 m is refused
  (a finer grid is a design change).
- *Which buildings:* those whose bounding-box centre ((E'min + E'max) / 2, (N'min +
  N'max) / 2), over all its snapped vertices, in 64-bit, lies in the area box with the
  west and south edges included and the east and north edges excluded:
  e_min ≤ Ec < e_max and n_min ≤ Nc < n_max. A UUID seen twice among the selected
  buildings is refused.
- *Each building:*
  1. Its vertices are welded by exact equality of (E', N', H') and numbered from 0 in the
     order of their first appearance, reading the triangles in the order fiona gives them
     and each triangle's three points in ring order (the ring's closing point dropped).
  2. It must be a closed, consistently oriented triangle mesh: no triangle repeats a
     vertex number, and every directed edge (a, b) of its triangles occurs exactly once and
     its reverse (b, a) exactly once. Otherwise it is refused (naming sheet and UUID).
  3. Its signed volume V = Σ over triangles (a, b, c) of a · (b × c) / 6, computed in
     64-bit on the vertices minus the building's vertex 0, in triangle order, left to
     right. V = 0 is refused. If V < 0, every triangle (a, b, c) becomes (a, c, b); the
     vertex numbering does not change. So the output is counter-clockwise seen from outside:
     (b − a) × (c − a) points out of the building. (swisstopo's 2020 solids all read V < 0,
     measured.)
- *Placement:* each vertex's local (x, y, z) is the world config's to_local(E', N', H') in
  64-bit (x = E' − origin_e, y = H' − height_offset_m, z = −(N' − origin_n) for the
  owner's axes; generally the configured rotation), then each component rounded once to
  32-bit float (round-half-to-even).
- *Chunks:* a building belongs to the 1 km tile holding its bounding-box centre:
  `<floor(Ec / 1000)>-<floor(Nc / 1000)>`. Within a chunk, buildings are ordered by UUID,
  compared as text (Python string order). A tile with no building has no chunk.
- *The chunk file* `buildings/<tile>.bin`: the chunk's vertex positions, then its triangles,
  no header. Vertices: each building's vertices in their numbering order, buildings in
  chunk order, each vertex as x, y, z little-endian float32 (12 bytes). Triangles: each
  building's triangles in their order, buildings in chunk order, each as three
  little-endian uint32 indices into the chunk's vertex list (a building's vertex number
  plus the count of vertices of the buildings before it in the chunk) (12 bytes). File size
  = 12 × vertices + 12 × triangles.
- *The description* `buildings/<area>.json` (sorted keys, 2-space indent, UTF-8, LF, final
  newline, like the terrain's), exactly: `area`; `chunks`, a list sorted by tile, each
  exactly `{"buildings": <count>, "file": "buildings/<tile>.bin", "sha256": <hex>, "tile":
  <tile>, "triangles": <count>, "vertices": <count>}`; `format`: `"mesh-f32-u32-le"`;
  `lv95_box`: `{"e_max", "e_min", "n_max", "n_min"}` of the area (floats); `source`:
  `{"attribution": "© swisstopo", "collection": "ch.swisstopo.swissbuildings3d_3_0",
  "dataset": "swissbuildings3d", "edition": "2020", "sheets": [{"sha256": <zip's sha256>,
  "sheet": <sheet id>} … sorted by sheet]}`; `world_sha256`: the SHA-256 of the world
  config's bytes.
- *Expected output (lesson 38):* `config/buildings.json`, `{"schema": 1, "areas":
  {"village": {"computed_for": {…}, "expected_sha256": {"<tile>": "<sha256>", …}}}}`, the
  one area being the terrain config's, `computed_for` as the terrain's (above, for the
  `swissbuildings3d` entry). The village's six chunks were computed by design two
  independent ways at M2 planning (identical bytes): 1'486 buildings, 92'594 vertices,
  178'910 triangles, 3'258'048 bytes in all. The buildings step compares every chunk with it before writing
  anything; `manifest` refuses any other file. `manifest` also refuses a block whose key
  sets are not exact, whose `world_sha256` is not the world config's, whose `source` is not
  the datasets config's attribution, collection and edition and the lock's sheets with
  their SHA-256s in order, or whose chunk files' sizes or SHA-256s differ; each refusal
  names `python -m mattini buildings`. It also refuses a `lv95_box` other than the world
  config's box for the area (M2 R1 P-03). A build removes the chunk files of an earlier
  build that its block no longer lists (M2 R1 G-06).
- *The game:* `BuildingChunks` reads the block and the files, checks each file's path, size
  and SHA-256, the indices, and the block's `world_sha256` against its manifest, and that
  the `WorldConfig` it is given was read from that manifest (the same origin, height
  offset, and local vectors for one metre east, north and up; M2 R1 P-04), and never
  converts a coordinate: the pipeline wrote local coordinates for the world config that
  `world_sha256` pins. `BuildingLoader` makes one flat-shaded mesh per chunk under a
  `Buildings` node. Each triangle's normal is `normalize((b − a) × (c − a))` in the file's
  order, pointing out. The triangle goes into Godot's arrays as (a, c, b), because Godot's
  front faces are clockwise (measured: `SurfaceTool.generate_normals` gives (0, 1, 0) for
  the triangle (0,0,0), (1,0,0), (0,0,1), whose right-hand normal is (0, −1, 0)). A
  triangle whose normal has y ≥ 0.5 is roof, the rest wall.
- *How the buildings meet the terrain (measured on the real village, 2026-09-25):* every
  solid has a flat floor (spread under 1 cm) below the terrain around it, typically 2.4 m
  below its lowest corner. So no building floats and nothing is added under them. Twelve
  of 1'486 stand above the 2024 terrain at a corner, by up to 4.1 m (four by more than
  1 m, two of them marked *Im Bau*). The terrain is 2024, the buildings' survey mostly
  2012. The other way round, eight have their roof below the 2024 ground at their
  bounding-box centre, so the game shows them barely or not at all (M2 R1 P-05): one is
  *Gebaeude unsichtbar* (swisstopo's own invisible class,
  `{B7632268-A860-45C7-B4F7-8A5A24657354}`), one *Im Bau*
  (`{CEB91F2C-E78C-4334-885C-6E386C2E6B8B}`), and six *Gebaeude Einzelhaus*
  (`{051BEC10-3D8E-4FE3-8B36-F759B9BFE607}`, `{0D9071AA-1931-406C-B945-635254849B3F}`,
  `{2CA4128A-BFC7-4E4B-859D-8BE908BFD458}`, `{366C806F-F781-43DD-A7E5-6F46D0D0A1F5}`,
  `{93962B42-C282-4FB5-A849-802A203901F1}`, `{E4B87A5D-EEC6-4C07-B910-622D217D1EC7}`).
  In all, 1'475 of the 1'486 have the ground at their centre between floor and roof, the
  same count in the game with Terrain3D loaded and on the pipeline's grid. They are shown
  as the data has them (Hard Rule 2), and the release record names both groups for the
  owner to look at.
- *Shared fixture:* `tests/shared/buildings_fixture/` and
  `tests/shared/buildings_vectors.json`: a synthetic world (origin E 2'650'000 /
  N 1'150'000, height offset 500 m) with eleven buildings as the reader hands them over.
  They cover a solid to reverse and one to keep, centres exactly on the area's west, east
  and north edges and on a tile boundary, and a building whose vertex mean lies in
  another tile than its bounding-box centre. Its expected output was computed two
  independent ways. The pipeline must reproduce it byte for byte, and the game must find
  its named vertices at `WorldConfig.to_local` of their LV95 points: the seam (lesson 3).

**The photo (M3; designed at M3 planning, 2026-10-14; the owner's 0.2 m, §13 row 30).** Tier 1
territory where it places the photo in the world (the rectangle), Tier 2 elsewhere.

- *Inputs:* the area's SWISSIMAGE 2023 tiles at 0.1 m (§5), the tiles the area box meets,
  read from `<raw>/swissimage/2023/` and its provenance; each file's SHA-256 equal to the
  provenance's and the lock's, read from the very bytes hashed; refused unless EPSG:2056,
  10'000 × 10'000 pixels, 3 uint8 bands and the transform exactly (0.1, 0, E0, 0, −0.1,
  N0 + 1000) for its tile. Measured: three JPEG decoders give the tiles' pixels identically.
- *The grid:* `cell_m` from `config/photo.json`, one of 0.2, 0.5, 1 (k = 2, 5, 10). Box
  arithmetic in integer decimetres: an edge off the 0.1 m grid by more than 1e-6 m, or a side
  not a whole number of cells, is refused. Texel (r, c), r from the north, c from the west, is
  the k × k block of 0.1 m source pixels from the area's north-west corner (rows r·k … r·k +
  k − 1, columns c·k … c·k + k − 1); per channel its value is round-half-to-even(S / k²) of
  the exact integer sum S. The raw grid (rows north to south, columns west to east, RGB
  interleaved, uint8) hashes to `pixels_sha256`. A step may compute it in strips of whole
  texel rows; the bytes are the same.
- *The JPEG:* Pillow, `Image.frombuffer("RGB", (columns, rows), raw, "raw", "RGB", 0, 1)
  .save(f, "JPEG", quality=92, subsampling=2, optimize=False, progressive=False)`: baseline,
  4:2:0, no EXIF or ICC. Measured byte-identical across Pillow 10.4.0, 11.0.0, 12.3.0 and with
  libjpeg-turbo's SIMD off; Godot 4.6.3's decoder (libjpeg-turbo 3.1.0) gives the same pixels
  as Pillow's for the village.
- *The files:* `photo/<area>.jpg`, then `photo/<area>.jpg.import` holding exactly
  `[remap]\n\nimporter="keep"\n` (brain.md H24), then `photo/<area>.json`, each through a
  `.part` rename. The description is exactly {area, cell_m, columns, file
  (`photo/<area>.jpg`), format (`jpeg`), jpeg: {quality: 92, subsampling: "4:2:0"}, lv95_box,
  pixels_sha256, rows, sha256 (the JPEG's), source: {attribution, collection, dataset
  (`swissimage`), edition, resolution_m (0.1), tiles: [{sha256, tile}] by tile},
  world_sha256}; it does not list the `.import`.
- *The expected output (lesson 38):* `config/photo.json`, `{"schema": 1, "areas": {<area>:
  {"cell_m", "computed_for", "expected_pixels_sha256": {"0.2", "0.5", "1"},
  "expected_sha256": {"0.2", "0.5", "1"}}}}`, computed two independent ways for the village
  (identical bytes, and a third time by another agent): 0.2 m pixels `00533bc6…`, JPEG
  `cf83c705…` (50'222'573 bytes); 0.5 m `1e105d47…`, `5035fe52…`; 1 m `b99f0710…`,
  `db1d1b78…`. The step compares `computed_for` (world, then inputs once the lock fits), then
  the pixels ("this machine or this code computes other pixels than design's"), then the
  JPEG ("the pixels are design's; this machine's JPEG encoder writes other bytes: Pillow <v>,
  libjpeg-turbo <v>"), before it writes anything; `manifest` refuses any other file, a
  `.import` missing or different, or a description that does not fit the configs and the
  lock, naming `python -m mattini photo`.
- *The API (brief M3-04):* `pipeline/mattini/photo.py`: `photo_grid(mosaic, box, cell_m)`,
  `encode_jpeg(pixels)`, `write_photo(...)`, `build_photo(world, datasets, lock,
  photo_config, raw_root, out_dir, *, progress=None)`, `built_photo_block(out_dir,
  photo_config, world, world_sha256, datasets, lock=LOCK_PATH)`.
- *The game (brief M3-09):* `PhotoGrid.from_manifest(path, world)` reads the `photo` block
  and checks its key set, its `world_sha256` against its manifest, that the WorldConfig is the
  manifest's with the owner's axes (another mapping is refused, as the terrain's), the cell,
  columns × cell and rows × cell against the box within 1 mm, the file's path and SHA-256, and the decoded size (columns ×
  rows, RGB8); it makes an `ImageTexture` with mipmaps (RGB8: about 0.8 GB of GPU memory as
  RGBA8 on Vulkan; an exported build cannot compress at runtime, H21). The rectangle comes
  from WorldConfig only: its north-west corner is `to_local(e_min, n_max, h)` (x0, z0); it
  spans x0 … x0 + columns·cell, z0 … z0 + rows·cell; the shader's uv is (world.xz − (x0, z0))
  / (columns·cell, rows·cell), texel (c, r) centred at ((c + 0.5)/columns, (r + 0.5)/rows).
  Measured: decoding the village JPEG takes 1.3–1.6 s headless, mipmaps 0.3 s; a 16384-wide
  texture draws, a 16385-wide one is black with no error (H21).
- *Shared fixture:* `tests/shared/photo_fixture/` and `tests/shared/photo_vectors.json`: a
  synthetic world (origin E 2'610'000 / N 1'170'000, height offset 250 m), a 16 m × 8 m area
  whose north-west corner is off the 0.2 m lattice from the origin, a synthetic 0.1 m source
  of grey 8 × 8-texel blocks (lossless through the JPEG) and one coloured 16 × 16 corner (a
  channel swap shows), with designed rounding ties; the expected output at all three cells,
  computed two ways; 13 named points that catch half a texel, flips, swapped axes and the
  wrong corner. The pipeline reproduces it byte for byte; the game reads the named texels.

**Roof colours (M3; designed at M3 planning, 2026-10-14; brief M3-05, the game M3-12).** Each
selected building's roof colour from the 2023 photo, and its id and counts in its chunk.

- *Inputs:* the buildings' sheets and the photo's 0.1 m tiles (§5), each checked as their
  own steps check them; `computed_for.inputs_sha256` is the SHA-256 of the canonical
  `{"swissbuildings3d": <entry>, "swissimage": <entry>}` object (json.dumps with sorted keys,
  separators "," and ":", UTF-8; the same for every step with several datasets).
- *Buildings:* exactly the buildings step's selection, snapping, orientation, chunks and
  order (above). In integer units of 0.1 mm (E_u = round(E' · 10000), likewise N and H; exact
  on the snapped grids):
  - a *roof triangle*, with a, b, c in triangle order (counter-clockwise from outside) and
    n = (b − a) × (c − a): n_H > 0 and 4·n_H² ≥ n_E² + n_N² + n_H² (the unit normal's up
    component at least 0.5, the game's rule; an exact 60° cannot occur with integer normals);
  - its *roof pixels*: the photo's 0.1 m pixels whose centre (E0 + 0.05 + 0.1 i, likewise N
    from the tile's top) lies inside or on the boundary of the plan projection of at least one
    roof triangle, by exact integer orientation tests; pixels outside the photo are not
    counted, never refused;
  - its *colour*: per channel the lower median of its roof pixels (sorted ascending, the
    element at floor((n − 1) / 2)); null when n = 0.
- *The file* `roofs/<area>.json` (sorted keys, 2-space indent, UTF-8, LF, final newline): exactly
  {area, chunks: [{buildings: [{roof: "rrggbb" (lower-case) or null, roof_pixels, triangles,
  uuid, vertices}] in chunk order, tile}] by tile, format "roofs-v1", lv95_box, source:
  {buildings, photo}, world_sha256}; `triangles` and `vertices` are the building's counts in
  its chunk file, so each chunk's sums equal the chunk's. The manifest carries it verbatim as
  its `roofs` block (the block is the data, as the buildings' block is their description);
  `manifest` refuses it when no buildings are built or its chunks do not match theirs.
- *The expected output:* `config/roofs.json`, `{"schema": 1, "areas": {<area>:
  {"computed_for", "expected_sha256"}}}`; the village computed two independent ways:
  `8d9664b6…` (290'006 bytes), every one of the 1'486 buildings coloured, 32'452 roof
  triangles, 30'392'135 roof pixels. Measured: the 2020 outlines sit 1–2 m off the 2023
  photo in places; the median tolerates most of it.
- *The game:* `BuildingRoofs.from_manifest(path, world, chunks)` checks the block against
  BuildingChunks (the chunks in order, per chunk the building count and the sums of
  triangles and vertices, every building's triangles inside its own vertex range, UUIDs
  ascending) and against the manifest's buildings source. `BuildingLoader.create(chunks,
  parent, roofs)` gives each roof triangle (normal.y ≥ 0.5) of a coloured building its colour
  as an sRGB vertex colour; a building without a colour keeps `building_roofs.tres`. Every
  wall is one neutral plaster, albedo (0.78, 0.76, 0.72), roughness 0.9: a placeholder,
  labelled in the loader and the credits (the owner's "neutral", §13 row 31).
- *Shared fixture:* `tests/shared/roofs_fixture/` and `tests/shared/roofs_vectors.json`: the
  buildings fixture's world and eleven buildings, plus six built to tell the slope rule, the
  orientation, the pixel-centre and boundary rules and the median from their likeliest wrong
  twins; a synthetic photo in four `.u8` windows; the expected `roofs/fixture.json`
  computed two ways.

**The surfaces (M3; designed at M3 planning, 2026-10-14; the owner's "bring into m3 now", §13 row
33; brief M3-06, the game M3-10).** Roads, paths, water and rock from swissTLM3D as a class grid
on the photo's grid. Tier 1 where it places the grid (the rectangle), Tier 2 elsewhere.

- *Input:* the swisstlm3d FileGDB zip (§5), read with fiona straight from the zip (GDAL
  3.9.2 reads its backslash member names; measured), never unzipped; its size against the
  provenance's `size_bytes`, then its SHA-256 against the lock's, then the read, after which
  its (size, mtime_ns, inode) must be unchanged. Layers TLM_STRASSE, TLM_BODENBEDECKUNG,
  TLM_FLIESSGEWAESSER. A feature is read when its 2-D geometry meets the area box grown by
  10 m (GDAL's box filter, grown by 1 m, only pre-filters; the decision is exact).
  Coordinates are integer millimetres (the file's own grid; measured within 1.86e-9 m); one
  more than 1e-6 m off is refused. The codes are read from the FileGDB's own subtypes and
  domains.
- *The grid:* `cell_m` from `config/surfaces.json` (0.2, 0.5 or 1); texel centres exact in
  integer mm. Classes, highest wins: **4 road** > **3 path** > **2 water** > **1 rock** > 0:
  - road and path: TLM_STRASSE with BELAGSART 100 (Hart) → road, 200 (Natur) → path, whose
    OBJEKTART has a width (8 → 10 m, 9 → 6, 10 → 4, 11 → 3, 15 → 2, 16 → 1, 17 → 1, 18 → 2,
    20 → 8), drawn where a texel's centre lies within width/2 of a segment (exact rational
    test); not drawn: KUNSTBAUTE 300, 400 (roofed bridges), 700 (gallery), 1000 (tunnel),
    1100, 1200 (underpasses), 1400 (in or on a building);
  - water: TLM_BODENBEDECKUNG OBJEKTART 5 (Fliessgewaesser) or 10 (Stehende Gewaesser), the
    centre inside; and TLM_FLIESSGEWAESSER OBJEKTART 4 with VERLAUF 100 (above ground) or 500
    (waterfall), within 1.0 m of the line: an **assumed** width of 2 m (TLM gives none), a
    labelled placeholder; not water: Bisse/Suone (0), a stream on a bridge (VERLAUF 400);
  - rock: TLM_BODENBEDECKUNG OBJEKTART 1–4 (Fels, Fels locker, Felsbloecke, Felsbloecke
    locker), the centre inside.

  Point in polygon: per feature, even-odd over its rings by the half-open crossing rule (an
  edge counts when (y1 > yc) ≠ (y2 > yc) and xc lies left of the crossing, compared
  exactly); OR-ed across features.
- *The PNG:* written without Pillow, by the standard library: 8-bit grey, no interlace,
  filter 0 on every row, one zlib stream at level 9 in IDAT chunks of at most 1 MiB, values
  0–4. Its content is pinned (`pixels_sha256`); its bytes depend on the zlib build (zlib 1.3 and
  1.3.2 write the same bytes, zlib-ng does not: measured 2026-10-15), so they are design's
  too: `expected_png_sha256` in the surfaces config, per cell, and the step refuses another
  PNG before writing, naming the machine's zlib (§13 row 39; brief M3-R1-fix-6). Files: `surfaces/<area>.png.import` (the keep file, H24), then
  `surfaces/<area>.png`, then `surfaces/<area>.json`, each through a `.part` rename; the
  description is exactly {area, cell_m, classes: {"0": "none", "1": "rock", "2": "water",
  "3": "path", "4": "road"}, columns, file, format "png-l8", lv95_box, pixels_sha256, rows,
  sha256 (the PNG's), source: {attribution, collection, dataset, edition, file, sha256},
  world_sha256}.
- *The expected output:* `config/surfaces.json`, `{"schema": 1, "areas": {<area>: {"cell_m",
  "computed_for", "expected_pixels_sha256": {"0.2", "0.5", "1"}}}}`, the village computed
  two independent ways: 0.2 m `93d78ba6…`, 0.5 m `adda417b…`, 1 m `4ea3d1e6…`; at 0.2 m
  road 74'744 m², path 47'654 m², water 40'737 m², rock 408'266 m². `manifest` decodes the
  PNG (standard library), checks its content and refuses anything else, naming `python -m
  mattini surfaces`.
- *The game (M3-10):* `SurfaceGrid.from_manifest(path, world)`: the photo's checks (the
  rectangle within 1 mm, the owner's axes), the file's SHA-256 before decoding,
  `Image.load_png_from_buffer` to L8 (the village's 1.15 MB PNG decodes in 277 ms), the
  decoded bytes' SHA-256 against `pixels_sha256`; `class_at(x, z)` gives the class, −1
  outside the half-open rectangle. The texture is sampled with nearest filtering.
- *Shared fixture:* `tests/shared/surfaces_fixture/` and `tests/shared/surfaces_vectors.json`:
  40 synthetic features in the reader's form covering every class and priority, the not-drawn
  cases, holes, overlaps, a two-part line, features outside reaching in and deliberate ties;
  the expected PNG at all three cells, computed two ways; 53 named points.

**The trees (M3; designed at M3 planning, 2026-10-14; the owner's look (a), §13 row 29; brief
M3-07, the game M3-11).** Where the LiDAR surface model shows a tree, its position, base
height, height and crown radius. Tier 1 where it places a tree (position and base height),
Tier 2 elsewhere.

- *Inputs:* swisssurface3d (the DSM), swissalti3d (the DTM: the terrain's tiles),
  swissbuildings3d (the sheets) and swisstlm3d (TLM_GEBAEUDE_FOOTPRINT and
  TLM_BODENBEDECKUNG), each checked as its own step checks it; `computed_for.inputs_sha256`
  over the four entries (the several-datasets rule, as roof colours). DSM and DTM tiles are
  2000 × 2000 float32 at 0.5 m, the transform exactly (0.5, 0, E0, 0, −0.5, N0 + 1000), no
  nodata pixel. TLM features reach the rule as {uuid, objektart, polygons} (MultiPolygon
  coordinates as read, rings closed), through the surfaces step's reader; E and N snapped to
  1 mm, one more than 1e-6 m off is refused. Only the owner's axes: the base height is the
  terrain grid's, defined for them only.
- *The rule,* on the area's 0.5 m pixels, (i, j) from the north-west, centre E = e_min +
  0.25 + 0.5 j, N = n_max − 0.25 − 0.5 i; exact integer arithmetic throughout:
  1. chm = DSM − DTM per pixel, in 64-bit (exact for float32 inputs).
  2. Masks by pixel centres, exact in integer mm. F: inside or on the boundary of the plan
     projection of a non-degenerate triangle of any building of the area's sheets whose
     bounding box meets the area (selected or not), or inside a TLM_GEBAEUDE_FOOTPRINT polygon
     of any OBJEKTART but 16 (underground buildings have no roof above ground). B: within
     2.0 m of a pixel of F, centre to centre (di² + dj² ≤ 16), over the area's pixels only.
     R: inside a TLM_BODENBEDECKUNG polygon of OBJEKTART 1–4 (rock). Inside: even-odd by the
     half-open crossing rule, OR-ed across features (as the surfaces').
  3. v = chm where chm > 0 and the pixel is not in B, else 0. Each v must be a whole multiple
     of 2⁻¹³ m (true for float32 heights in [1024, 4096) m; measured on every village value);
     otherwise refused, naming the pixel's LV95 centre and both heights. V = v · 2¹³.
  4. S = K ⊛ V, K = outer([1, 4, 6, 4, 1], [1, 4, 6, 4, 1]) (weights sum 256), pixels outside
     the area counted 0: integers in units of 2⁻²¹ m.
  5. A top: a pixel p not on the area's outermost ring, not in B, not in R, with S(p) ≥ 3 m,
     such that within the disc of radius ρ = 3 + floor(S(p) / 10 m) pixels (di² + dj² ≤ ρ²,
     inside the area) every other q has S(q) < S(p), or S(q) = S(p) and q after p in raster
     order (rows from the north, then columns from the west).
  6. Dropped: a top whose chm is above 40 m (a cliff: the DSM takes a face's top, the DTM
     its foot) or below 3 m (a gap in a crown), or where the DTM's slope is 60° or more (gx =
     DTM(i, j+1) − DTM(i, j−1), gy = DTM(i+1, j) − DTM(i−1, j), dropped when gx² + gy² ≥ 3).
  7. A tree: E, N the top's centre; x, z = `to_local(E, N)` in 64-bit, then float32; y = the
     mean of the four vertices of the 0.5 m terrain grid around the centre (heights minus
     `height_offset_m`), in 64-bit, rounded once to float32; the trees step and the manifest's trees
     block refuse a terrain config whose spacing is not 0.5, naming `config/terrain.json`
     (§7, §13 row 37; brief M3-R1-fix-2); height = chm at the top; crown radius = clamp(min(d / 2, height / 4), 1.0,
     6.0) m, d the 2-D distance to the nearest other tree kept in the area (+∞ when none),
     in 64-bit with a correctly rounded square root, then float32.
  8. Chunks: the 1 km tile of (E, N); within a chunk, the top pixels' raster order. A tile
     without a tree has no chunk.
- *The files:* `trees/<tile>.bin`, per tree x, y, z, height_m, crown_radius_m as
  little-endian float32 (20 bytes), no header; then `trees/<area>.json`, exactly {area,
  chunks: [{file, sha256, tile, trees}] by tile, format "trees-f32x5-le", lv95_box,
  parameters: {building_margin_m 2.0, crown_radius "min(d / 2, height / 4), clamped to 1.0-6.0 m; d to the nearest other tree, infinite when none", max_height_m 40.0,
  max_slope_deg 60.0, min_height_m 3.0, smoothing "binomial-5x5", window "3 + floor(h / 10
  m) pixels"}, source: {swissalti3d, swissbuildings3d, swisssurface3d, swisstlm3d},
  world_sha256}, each through a `.part` rename; a stale chunk is removed. The sources are
  each dataset's own block's (the terrain's, the buildings', the surfaces'); swisssurface3d's
  is {attribution, collection, dataset, editions, resolution_m 0.5, tiles: [{edition,
  sha256, tile}] by tile}.
- *The expected output:* `config/trees.json`, `{"schema": 1, "areas": {<area>:
  {"computed_for", "expected_sha256": {<tile>: …}}}}`; the village computed two independent
  ways (identical bytes): 34'412 trees in six chunks, 688'240 bytes; the height / 4 cap decides 6'781 crowns (19.7 %), the median radius 2.69 m. Measured on the village:
  every DSM and DTM value on the 2⁻¹³ m grid; the building masks remove 4'539 trees, rock
  1'465, the TLM footprints 1'690 beyond swissBUILDINGS3D's; 987 tops dropped (27 above
  40 m, 952 too steep, 12 below 3 m, some for two reasons). Known residue, kept as data (Hard
  Rule 2): a few false trees where neither building dataset has a structure (vehicles and
  train cars in the 2021 surface, a canopy newer than both); the margin stops at the area's
  edge (it matters when areas tile, M5).
- *The game (M3-11):* `TreeChunks.from_manifest(path, world)` checks the block's key sets,
  format, `world_sha256` against its manifest, that the WorldConfig is the manifest's with
  the owner's axes, each file's path, its size (20 × trees) and SHA-256; it never converts a
  coordinate. Its `edition` is the first and last of the tiles' editions ("2021-2022").
  `TreeLoader.create(chunks, parent, photo, photo_rect)`: node "Trees", one
  MultiMeshInstance3D per 250 m cell "<cx>_<cz>" (floor(x / 250), floor(z / 250)), each
  instance Basis(up, yaw).scaled(r, h, r) at (x, y, z), the yaw a hash of the position, the
  MultiMesh filled through one `buffer` assignment (brain.md H25); one procedural conifer of
  at most 256 triangles, three variants picked in the shader by a hash of the instance's
  origin; the crown colour from the photo at the tree's position, at the mip level of its
  crown; without a photo, a labelled placeholder green; shadows on.
- *Shared fixture:* `tests/shared/trees_fixture/` and `tests/shared/trees_vectors.json`: a
  synthetic world, 96 × 96-pixel DSM and DTM, buildings and TLM features; 35 named cases
  giving 19 trees in three chunks, a tile with crowns but no tree (so no chunk), and an
  area across both tile and 250 m cell boundaries; computed two ways; 53 of 54 likely
  wrong implementations change its bytes (the one left cannot differ by construction).

**The surroundings, the capture shadows and the sky (M4; designed at M4 planning, 2026-10-17;
§13 rows 41–43; briefs M4-01 to M4-03, M4-09).** Three steps, each with design's expected values
and `computed_for` like every step above; their rules in full are `docs/briefs/sketches/m4-design.md`
§1 to §4 and the briefs' Decisions:
- `surroundings`: swissALTIRegio's 10 km XYZ tiles (30 for the village, edition 2026-06, locked by
  `lock regio`, fetched by `download regio`) to a 50 m grid of local heights over the area grown by
  20 km, each vertex the mean of the 25 samples of its half-open square computed exactly from whole
  centimetres, the area box cut out as NaN (from 0.6.0, §13 row 59, `docs/briefs/sketches/v0.6.0/design.md`
  §1; M4 designed a 100 m grid of maxima for a shadows-only mesh); `surroundings/<area>.f32` and `.json`
  (`config/surroundings.json`). From 0.6.0 also `farcolour`: SWISSIMAGE 2023's 2 m tiles over the same box
  (`swissimage_far`, `lock farphoto`, `download farphoto`) to a 10 m colour JPEG, every cell without an item
  filled by the photo's mean colour of its 100 m altitude band, a labelled placeholder (design §2);
  `surroundings/<area>_colour.jpg`.
- `shadows`: where the photo was in shadow when flown (the flight's sun, grid azimuth 184.67°,
  elevation 50.1°), marched over swissSURFACE3D on a 1 m grid, written at 0.5 m with a 0.5 m inset;
  `shadows/<area>.png` (8-bit, the surfaces' zlib rule) and `.json` (`config/shadows.json`).
- `sky`: the area's latitude, longitude and true-to-grid angle (−0.2258° for the village: a grid
  azimuth is the true azimuth minus 0.2258) from `config/sky.json`, for the game's sun;
  `sky/<area>.json`.
The manifest gains the `surroundings`, `shadows` and `sky` blocks (twelve keys at the top); 0.4.0 adds `sky`
alone (ten keys) and the surfaces block's `flow` object (briefs v0.4.0-01, -07); 0.5.0 adds `shadows`
(eleven keys: `buildings`, `photo`, `roofs`, `schema`, `shadows`, `sky`, `surfaces`, `terrain`, `trees`,
`world`, `world_sha256`; null until built; briefs v0.5.0-01, -02). 0.6.0 adds `surroundings` (twelve keys;
briefs v0.6.0-07, its shape in v0.6.0-08). 0.7.0 adds `alpine` (thirteen keys; briefs v0.7.0-03, -05):
an inner 16 × 12 km ring (`margins_m`: west 8000, east 6000, south 5000, north 4000 in `config/alpine.json`)
from the already-locked `swissaltiregio` and `swissimage_far` inputs: 10 m heights (`alpine/<area>.f32`,
1601 × 1201, exact mean of the four surrounding cell centres in closed `[E − s/2, E + s/2] × [N − s/2, N + s/2]`
minus `height_offset_m`, area box cut as quiet NaN), 2 m colour (`photo/<area>_alpine.jpg`, 8000 × 6000,
packed in `mattini-photo.pck`), and a 10 m far capture-shadow mask (`alpine/<area>_shadows.png`, 4200 × 4300
over `config/surroundings.json`'s box at `config/shadows.json`'s flight sun, zeroed on `absent` cells);
when `alpine` is loaded, `SurroundingsLoader` draws `"Alpine"` (10 × 8 chunks of 160 × 160 squares plus inner
and outer skirts) and cuts `alpine.lv95_box` out of outer `"Surroundings"`, shading both rings with `surroundings.gdshader`
(3× capture-shadow lift, `roughness = 0.95` Schlick-GGX, and triplanar CC0 `rock_face_03` on steep non-snow
faces). `TerrainLoader` uses 10 clipmap LODs of size 64 (32.7 km reach) with `grid_rect` `2 * scale` border
clamping in both terrain shaders; `SkyRig` sets 30 km 4-split blended directional shadows in an 8192 32-bit
atlas and `HAZE_DENSITY = 1.8e-5` (sunrise/sunset colours unchanged); `TreeLoader` keeps conifers visible to 15 km.

**Determinism (Hard Rule 5):** pinned editions and checksummed inputs; outputs carry no
wall-clock times and no absolute paths; stable ordering; running a step twice on the same
inputs gives identical bytes, and tests say so.

## 9. Storage

- **Raw downloads:** `data/` (git-ignored). Checked against swisstopo's published
  checksums; a provenance file per dataset edition records what was fetched.
- **Generated assets:** `game/assets/generated/` (git-ignored), regenerated on each machine
  by running the pipeline (owner, day one: option b). The owner's PCs and every cloud
  container run the pipeline themselves; determinism makes the results identical.
- **Vendored plugins (committed):** `game/addons/terrain_3d/` (from the Asset Store zip
  above) and `game/addons/gut/` (about 3 MB). Each vendoring commit names the source and
  checksum. Terrain3D's runtime part only, bytes unchanged from the zip (decided at M1
  planning, 2026-09-25): `LICENSE.txt`, `README.md`, `terrain.gdextension` and its `.uid`,
  `icons/`, and the Linux and Windows x86_64 binaries, debug and release (about 15 MB).
  Not its other platforms' binaries, and not its editor plugin (`plugin.cfg`, `src/`,
  `menu/`, `tools/`, `utils/`, `brushes/`, `extras/`): enabled, the plugin makes every
  headless import print leak ERROR lines at exit (measured), and mattini's terrain comes
  from data, not from sculpting.
- **Generated terrain:** `game/assets/generated/terrain/` (git-ignored, like all generated
  assets), written by `python -m mattini terrain` (§8).
- **Generated buildings:** `game/assets/generated/buildings/` (git-ignored), written by
  `python -m mattini buildings` (§8): about 3.1 MiB for the village, which the export's
  `.pck` holds beside the heights.
- **Detail textures (committed, from M3-10):** `game/textures/`, seven CC0 JPGs from Poly
  Haven (15.05 MiB, each under 10 MB), unchanged, pinned by SHA-256, with `LICENSE.txt`
  naming every file, its author and asset page; their `.import` files are committed too
  (mipmaps).
- **Screenshots:** software-rendered evidence from builders of visual briefs (§12) in
  `docs/briefs/shots/<brief>-<view>.jpg`, JPEG, 1280 × 720, a few per brief.
- **Test data:** synthetic data generated inside the tests, and the small shared files in
  `tests/shared/`. One file of real swisstopo data, by the owner's word (§13 row 24):
  `tests/shared/buildings_sample/`, sheet 1328-33 of swissBUILDINGS3D 3.0, edition 2020,
  45'668 bytes, © swisstopo, with a README naming its source and terms (brief M2-09).
- Nothing over 10 MB is committed without a design decision naming it; GitHub rejects any
  file over 100 MB.

## 10. Game (outline; each milestone's briefs refine it)

Free-fly camera (M1); walking with collision against terrain and buildings (M6);
Terrain3D terrain with triplanar or separate rock for near-vertical faces (the Matterhorn
faces cannot be a heightmap overhang); buildings from swissBUILDINGS3D (plain shapes, the
model look of M1–M2 read that as intentional; from M3 the look is realistic, made from the
data); real sun position for
Zermatt with time control (M4); weather (M6); a credits screen from the manifest (before
the first shared build); the version on the pause screen.

**M1's game (planned 2026-09-25; the owner does not design screens or visuals, so the
design realm proposes and the owner reacts through `feedback`):**

- *Look:* the terrain as a light, warm-grey clay surface, rough (no shine), with thin
  contour lines every 10 m of real height and stronger ones every 100 m, like a relief
  model; it invents no surface types (the real ones come from swisstopo data in M3).
  Nothing is drawn where there is no data: no ground plane, and a neutral sky below the
  horizon. One fixed sun (elevation 35°, from azimuth 150°, with shadows) and a procedural
  sky; the real sun is M4's. Reference: `docs/briefs/shots/M1-look-proposal-*.jpg`, design's
  software-rendered prototype on the real village heights.
- *Camera:* like the Godot editor's fly mode (owner kept the proposal): hold the right
  mouse button to look; W/S fly along the view, A/D sideways, E/Q straight up and down;
  Shift five times faster; the mouse wheel changes the speed by 1.25 per notch between 2 and
  1000 m/s, starting at 30 m/s; pitch stops at 89°; the camera stays 1.5 m above the ground
  where there is ground (no physics in M1). It starts 150 m above the centre of the
  terrain, facing bearing 235° (towards the Matterhorn), 20° down. Every control is an
  InputMap action; Escape is `pause`.
- *Pause screen (Escape):* the version (the only place it shows, owner's choice
  2026-09-25), the controls, the credits (every dataset's attribution from the manifest,
  the licences of Godot and its components and of Terrain3D), Resume and Quit.
- *Errors on screen:* a missing, refused or stale manifest or terrain opens a message
  naming the command that fixes it (Hard Rule 2).

**M2's game (planned 2026-09-25; design proposes, the owner reacts through `feedback`):**

- *Look:* the buildings as a white architectural model. Walls matte off-white
  (0.93, 0.92, 0.89), roofs a shade darker and warmer (0.76, 0.72, 0.68); roughness 1,
  no metal, flat-shaded facets, casting shadows in the fixed sun, back faces culled. No
  textures and no per-building colours: M2 has no data for them, and nothing is invented.
  The two materials are `.tres` files the owner can tune in the editor.
- *Loading:* after the terrain; a refusal opens the error panel with the refusal and the
  commands (`download buildings`, then `buildings`) while the terrain stays; the panel
  names what cannot be shown. A second startup line counts the buildings. With the
  terrain refused and the buildings loaded, the camera starts over the centre of the
  buildings' bounds, 150 m above the highest vertex, at the same bearing and pitch (M2 R1
  G-02; brief M2-08).
- *Tests of the look (M2 R1 G-01):* on the meshes the loader built, every surface is
  lit per pixel, back faces culled, opaque and untextured, and the roofs' luminance lies
  below the walls' and above 0.3. The colours themselves stay the owner's to tune.
- *Credits:* one line per loaded dataset (`swissalti3d 2024, © swisstopo`,
  `swissbuildings3d 2020, © swisstopo`), then the software licences, godot-cpp's included
  (D17).
- *Not in M2:* collision and walking (M6), names or picking of buildings.

**M3's game (planned 2026-10-14; the owner's look (a), §13 rows 29–34; briefs M3-09 to
M3-12, M3-14):**

- *Look:* realistic, from data.
  - The terrain shows the 2023 aerial photo at 0.2 m (`PhotoGrid`, the override shader
    `terrain_photo.gdshader`: uv from the world position, roughness 0.95, a neutral colour
    outside the photo).
  - On it, swissTLM3D's classes (`SurfaceGrid`): roads with a CC0 asphalt grain and paths
    with gravel, both fading out by 150 m; water in the photo's own colour (albedo × 0.9),
    roughness 0.3, two noise normal maps tiling every 2 m and 3.4 m, its edge eased over 1 m; from
    0.4.0 (§13 row 53, briefs v0.4.0-01 to -03) both maps drift downstream (0.8 and 0.5 m/s, look
    values) along a 2 m flow grid the surfaces step paints from swissTLM3D's watercourse lines (the
    nearest line's downstream bearing within 12 m, one byte per cell), read by `SurfaceGrid` through the
    world config, in two crossfaded phases of 2 s so nothing jumps when TIME wraps (0.3.1: drifting apart
    at 0.8 m/s with no net direction) (from 0.3.1, brief v0.3.1-01; 0.3.0: × 0.6, roughness 0.05, a 0.2 m
    edge); steep rock (blended in between 35° and 55°)
    with a triplanar CC0 rock texture tinted to the photo's colour.
  - Roofs in the colour the photo gives each building (an sRGB vertex colour). Walls one
    neutral plaster (0.78, 0.76, 0.72), roughness 0.9: a labelled placeholder (§13 row 31).
  - Trees: one procedural conifer per tree the LiDAR found, scaled to its height and crown
    radius, its crown coloured from the photo at its position. A generic conifer, labelled:
    the data gives no species.
  - Colours enter only through `source_color` samplers and uniforms, or vertex colours
    marked sRGB, never as raw instance data (brain.md H21).
- *Light:* the sun at azimuth 183°, elevation 52°, measured from the photo's shadows, so the
  photo's baked shadows agree with the game's. The flight time (7 September 2023, about
  11:30 UTC) gives 181° and 50° by the solar position formulas, within the shadows'
  measuring error; the shadows' values are kept. Tonemap exposure 0.54 and sky ambient
  contribution 0.25 (Filmic, as M2's): calibrated under the Compatibility renderer so that
  flat sunlit ground renders at the photo's brightness (measured 1.06×). Forward+ on the
  owner's GPU is the real check.
- *Loading:* after the terrain and the buildings come the photo, the surfaces, the trees and
  the roof colours, each read by its own reader and checked against its manifest and
  world. A refused or missing block opens the error panel with the refusal and the commands
  that fix it, and the rest still shows: the terrain falls back to M2's clay without its
  photo, the trees take a placeholder green, the roofs M2's roof colour. In an exported
  build the panel says instead to keep `mattini.pck` and the `mattini-*.pck` packs beside
  the executable and to download the release folder again. One startup line per block,
  after the packs' lines. From 0.3.1 an exported build names each missing data pack, the
  folder and what it holds, in the log (DataPacks) and first on the panel, and every reader's
  file message in an export ends "download the release folder again" (`ReleaseBuild`).
- *Frame rate, log, edges (from 0.3.1, `project.godot`):* at most 60 frames a second, 15 while
  the pause screen is open; every printed line flushed to the console and `godot.log`; 4× MSAA
  on 3D. An `override.cfg` beside the exported executable overrides them (measured at the
  0.3.1 release gate).
- *Credits:* the dataset lines from the blocks (`swissalti3d 2024`, `swissbuildings3d
  2020`, `swissimage 2023`, `swisssurface3d 2021-2022`, `swisstlm3d 2026-02`, each
  `© swisstopo`; from 0.5.0 the capture-shadow mask's line is the trees' `swisssurface3d 2021-2022`,
  listed once), the CC0 textures by name and author (`game/textures/LICENSE.txt`), the
  placeholder notes (the walls, the trees, the streams' assumed width; from 0.6.0 the far colour's: "about N %
  of its pixels are a placeholder, not SWISSIMAGE data", N from the block's `filled_fraction`, §13 row 59; from 0.7.0 also the alpine colour's when `filled_fraction > 0`, §13 row 60),
  from 0.4.0 the Sky section (the
  sun and the moon's source, and, when `res://sky/stars.csv` is present and read, the Hipparcos Catalogue's
  credit word for word as the table's first line: "Credit: ESA", CC BY-NC 3.0 IGO and its URL; §13 row 51),
  then the software licences.
- *Cost, measured in software:* the village scene builds in about 6 s (2.9 s in M2) and
  peaks at about 2.4 GiB, with 1'171 MiB of texture memory; the trees are about 34'000
  instances of 192 triangles in 250 m cells, each cell drawn to 3 km. GPU time is the
  owner's PC's to measure.
- *Not in M3:* close-range detail for meadows, scree and forest floor (option b), façades,
  species, railways, cable cars, names; the moving sun (M4); walking (M6).

**M4's game (planned 2026-10-17; §13 rows 41–46; briefs M4-04 to M4-08, M4-10; the details are
`docs/briefs/sketches/m4-design.md` §5 to §9):**

- *Time:* the game starts at the photo's moment, 6 September 2023, 13:40 CEST, running at 1×.
  Comma and period move it 15 minutes, [ and ] a day, T cycles 1×, 60×, 600× and stopped, N sets
  the computer's clock; a label shows the date and time after a key and while paused. Swiss time
  (CET, CEST by the EU rule). Pausing stops the time. From 0.5.0, while the clock is outside the
  range the sky was checked for (2020 to 2035 UTC), the label adds " · the sky is unchecked outside
  2020 to 2035 UTC" and stays shown; nothing is clamped (§13 row 57).
- *Sun, moon, stars:* the sun by NOAA's solar position, the moon by Paul Schlyter's method with its
  phase, the local sidereal time, all for the manifest's `sky` site; directions turned from true to
  grid north and through the world config's axes (Hard Rule 4). The stars (the owner's catalogue
  answer) turn with the sky.
- *Light:* Godot's physical sky as a sky shader with a twilight, a night-sky glow and the sun's
  disk; the sun light fades below 10° and hides below −1°, sharp shadows; a moon light by phase;
  exposure 0.70 by day (measured in software Forward+), 4.0 at night, between them by the sun's
  height. No auto exposure. From 0.5.0 a light haze: exponential fog coloured by the sky's radiance
  (aerial perspective), about 10 % at 2 km, the sky itself unfogged (§13 row 56).
- *The far mountains:* from 0.6.0 a drawn far terrain from the `surroundings` block, which also
  casts the mountains' shadows (Forward+; Compatibility draws none); the shadows-only mesh M4 designed
  is not built (§13 row 59).
- *The photo's baked shadows* lifted 3× inside the capture mask (§13 rows 41, 47; built in 0.5.0, the
  mask mipmapped, row 55: the main scene reads it after the roof colours, prints `shadows <area>
  loaded, <columns> x <rows> cells at 0.5 m`, and a missing or refused mask opens the error panel
  with the photo shown unlifted); *the water* in the
  photo's colour × 0.9, roughness 0.3, ripples flowing downstream (0.4.0), a soft bank.
- *The machine:* a frame cap of 60 (15 while paused), the log flushed per line, MSAA 4×; in an
  export a missing data pack is named, and the readers say to download the release folder again.
- *Not in M4:* the far mountains drawn (0.6.0, row 59), weather and snow (M6), lit windows, bridges.

## 11. Delivery (from 0.5.0 GitHub Releases, the owner's "1a"; day one to 0.3.1 the `dist` shelf)

**GitHub Releases (the owner, 2026-10-29: "1a"; §13 row 54; brief v0.5.0-06).**
`.github/workflows/release.yml`, started by hand only (`workflow_dispatch`) with a `main` commit,
the version and the manifest pair the release's plan names, builds that commit on a GitHub-hosted
runner (`ubuntu-24.04`) as the release gate builds it in a container: Godot and uv from
`tools/pins.sh` (the pins' one home, also sourced by the session-start hook), the downloads, the
pipeline from the pinned inputs (each step comparing with design's values before it writes), the
manifest pair, `tools/export.sh`, `tools/release_checks.sh` (`docs/RELEASE.md` §C's runtime
checks as a script with an exit status), then `tools/release_pack.sh`: a Windows zip and a Linux
tar of the five files that belong together, and `SHA256SUMS` of both archives and the ten files
inside them, printed in the log. A dry run (the default) keeps them as the run's artifact for
three days; a real run creates a **draft** Release `v<version>` with the two archives,
`SHA256SUMS` and notes rendered from `tools/release_notes.md` (start, rollback, checksums and every
credit the pause screen shows); the owner publishes it. The only token is the runner's
`GITHUB_TOKEN` (`contents: write`). Release assets may be up to 2 GB each, so packs need no
further split; `tools/export.sh` still refuses a file over 100 MiB until M5 decides its extents
(§14). Measured (the session's dry run of 0.4.0's tree, 2026-10-30): 7 min 35 s, and the runner's
manifest equals design's pair byte for byte (the surfaces PNG's zlib included). The rollback is the
previous version's Release; for 0.5.0, the first, `dist`'s `mattini-0.3.1/` (`docs/RELEASE.md` §E).

**The `dist` shelf (day one to 0.3.1; the old shelf, kept as the record of 0.1.0 to 0.3.1, nothing
pushed to it from 0.5.0 on).** Exported Windows and Linux builds on a `dist` shelf branch (orphan,
never merged, never deleted): `windows/` and `linux/` hold the current version under fixed names,
`mattini-<version>/` each version under its own name (the last three kept; the one before
the current is the rollback), and a `README.md` says how to download, start and roll back
(`docs/RELEASE.md` §C up to 0.3.1; ruled at the M1 close, D15: files cannot be renamed per version,
since an executable finds its `.pck` by its own name and Terrain3D's library has a fixed
one).
Consequences: Godot 4.6.3 export templates are downloaded from the mirror at release time;
the pipeline regenerates the assets from pinned inputs before export; binaries accumulate
in the `dist` history, which a plain `git clone` or `git fetch` of every branch downloads
too (about 140 MB per release; `--single-branch --branch main` avoids it). GitHub rejects
files over 100 MiB: the first release measured the export size, and a larger export is a
design question (split the pack file, or LFS on `dist`) — **OPEN** until M5 (the owner,
2026-09-25; data packs from M3, §13 row 32; Releases from 0.5.0, row 54, lift the limit for
assets to 2 GB, §14). Measured at 0.1.0: nothing over; the largest file is `mattini.exe`, Godot's
own Windows template, 198 KB under the limit, and each `.pck` had 8.3 MiB of room (D16).
At 0.2.0, with the buildings: each `.pck` is 99'405'400 bytes, 5.2 MiB of room.

**Data packs (the owner, 2026-10-14, §13 row 32; brief M3-08).** `tools/export.sh` writes
the generated folders `terrain/` and `photo/` (whole folders, but names starting with `.` or
ending `.part` or `.import`) each into `mattini-<folder>.pck` with Godot's PCKPacker
(`game/tools/pack.gd`; the files in code-point order, so the same files give the same bytes:
measured) beside each executable; the presets keep those folders and every `*.part` out of
`mattini.pck`; the autoload `DataPacks` (`res://scripts/data_packs.gd`) loads every
`mattini-*.pck` beside the executable of an exported build, in name order and never
replacing a file already loaded, before the main scene, and prints one line per pack; step
4c checks that every generated file ships once, unchanged, and that no generated file of
10 MiB or more stays in `mattini.pck`. Measured on the village with a 0.2 m photo:
`mattini.pck` 3.4 MB before M3-10's textures (21'267'996 bytes with them and M3's other
generated files, in design's M3-14 rehearsal), `mattini-terrain.pck`
96'041'728 bytes (8.4 MiB under the limit), `mattini-photo.pck` about 50.2 MB (50'224'444
bytes in design's last rehearsal, with the final photo description); the Linux build starts
as fast and as large as without packs. Linux's and Windows' packs are the same bytes, and stay the same across
releases while the data does not change, so `dist`'s history stores them once.

**Version scheme (confirmed by the owner, 2026-09-25):** `0.<n>.<patch>` for releases
before v1; `1.0.0` when the v1 scope (§2) is complete. The version lives in
`game/project.godot` (`application/config/version`). **Where it shows:** only on the pause
screen (owner, 2026-09-25: option b), so a screenshot sent to `feedback` shows the version
only when the pause screen is open.

**The first version, 0.1.0,** shipped at M1's close (2026-09-25; `docs/releases/v0.1.0.md`),
the first milestone with something to look at; M0 closed without one, because it had
nothing to play (ruled at the M0 close). **0.2.0** shipped at M2's close (2026-09-26;
`docs/releases/v0.2.0.md`): the village's buildings.
Exports go to `build/` (git-ignored) through `tools/export.sh` (brief M1-06): Linux and
Windows x86_64 with the `.pck` beside the executable. At 0.5 m the village heights alone
are 96 MB, so the `.pck` sits just under GitHub's 100 MB file limit; the script measures
every file and the close decides if one is over.

## 12. What cloud sessions can and cannot verify

Builders and reviewers run in containers without a GPU. They prove the pipeline, data
transforms, coordinate maths, scene loading and game logic headless. They cannot prove
that anything renders or looks right: every brief that changes what is drawn carries
*"does NOT prove: that it renders or looks right"*, and the owner's PC is the visual test
(bugs return through `feedback`).

**Software screenshots (owner, 2026-09-25: yes, as evidence, never as a gate).** Measured
2026-09-25 in a cloud container: Godot's Compatibility renderer on Mesa's llvmpipe under
Xvfb (both preinstalled in the container image) renders Terrain3D and saves a 1280 × 720
screenshot in a few seconds; the Forward+ renderer on Mesa's lavapipe crashes as soon as
Terrain3D draws. So builders of visual briefs render a few views with the Compatibility
renderer (`tools/shot.sh`, brief M1-04) and commit them with their Findings under
`docs/briefs/shots/`. They show that something is drawn, and where; not how it looks in
Forward+ on the owner's RTX 4090. The "does NOT prove: that it renders or looks right"
line stays on every visual gate.

**The render step (owner, 2026-10-15: §13 row 38).** Where an image lies on the ground is a
number, not a look. From brief M3-R1-fix-3 on, `tools/gate.sh` ends with a render step: four
SceneTree scripts in `game/tests/render/` render the complete test world (flat, 16 m, positive
coordinates) under the Compatibility renderer (Mesa llvmpipe under Xvfb), every one at
`--fixed-fps 60` so that shader `TIME` advances exactly 1/60 s per drawn frame (brain.md H29), and
print five `RENDER <check>: PASS|FAIL …` lines. Each decides by number, against flipped, swapped
and shifted alternatives:

- *photo*: where the photo shader puts the photo (correlation against the mirrored and swapped
  photo). It does not see the lift (`render_photo.gd` sets `shadow_lift` 1).
- *classes*: where it puts the water class, and only the water (not rock, road or path: M3 round R2
  P-03): the agreement at no shift may lie below the best of a scan of shifts by at most 100
  samples in x and 10 in z, both printed (brief v0.5.0-12). A 0.05 m shift in x fails it; in z it
  resolves the water's placement to about 0.2 m only (a 0.1 m shift passes).
- *lift* (from v0.5.0-04): where the capture-shadow lift lands (against the mask mirrored,
  transposed, read at the nearest texel and shifted in 0.05 m steps) and its strength (3 where the
  mask is full, 1 where it is empty). Not its linear-light arithmetic (Compatibility shows no sRGB
  conversion), and its east-west and transposed comparators read 0.0, so they never decide.
- *flow* (from v0.5.0-09): which way and how fast the river's ripples drift on three bands (east,
  north, south-west): within 5° of each band's flow, at 0.50 to 1.00 m/s, from two frames 15 drawn
  frames apart. It does not see where the flow is read: a north-south shift that keeps the windows
  on band rows passes, and so does an east-west shift within the bands; nor ripple map b reversed
  alone (only the 0.60 correlation floor), nor a dropped validity factor (every test texel is
  valid).
- *trees*: where the tree shader reads the crowns' colour (correlation over 20 trees), and from
  v0.5.0-12 that the crowns are drawn: a second render with the Trees node hidden, and every
  crown's disc at least 8.0 from the bare ground's, printed as `20 of 20 crowns drawn`. It sees 20
  synthetic trees on flat ground, not the village's relief or its MultiMesh cells.

The two scripts that draw the main scene (photo and classes, trees) switch off what would move
their numbers without moving placement: ambient light and, from v0.5.0-07, the haze (§13 row 56);
the classes check also the light's highlight. The step
refuses where `xvfb-run` is missing unless `MATTINI_SKIP_RENDER=1`, which it prints. It gates
placement and the drift only: not the look, not the colour encoding (brain.md H21), not Forward+,
not distance or the terrain's mesh, not the owner's GPU.

## 13. Decision record (day one, 2026-09-24)

| # | Question | Answer | Source |
|---|---|---|---|
| 0 | Work on `main`? | Yes, push to `main` | Owner |
| 1 | Never-happen rule | None; the licence attribution (b) as a soft rule | Owner |
| 2 | GDScript or C# | GDScript | Owner |
| 3 | Godot version, terrain | 4.6.3, Terrain3D plugin | Owner |
| 4 | Godot test framework | GUT 9.6.1: GDScript-only project, simplest, clean headless runner with a failing exit code (measured) | Design, delegated by the owner |
| 5 | Python tooling | uv, Python 3.13, lockfile: identical environments on the container and both PCs (Hard Rule 5); uv installs Python itself (measured) | Design, delegated by the owner |
| 6 | Local origin | E 2'623'000 / N 1'096'000 (tile corner) | Owner |
| 7 | Generated assets | Git-ignored, regenerated on each machine | Owner |
| 8 | Delivery | Exported builds on a `dist` shelf; **amended by row 54 (2026-10-29): GitHub Releases from 0.5.0**, `dist` kept as the record of 0.1.0 to 0.3.1 | Owner |
| 9 | Owner-implemented briefs | None | Owner |
| 10 | v1 scope | Walking, day/night cycle and weather are in v1 | Owner |
| 11 | Test area | The entire village (measured box in §7) | Owner; box measured by design |
| 12 | PROPOSED items (Python pipeline, architecture, coordinates, milestone order) | Confirmed | Owner |
| 13 | Working-style defaults (testing, pace, no day rule, models and effort) | Accepted | Owner |
| 14 | In-game terrain resolution for the village (M1 planning, 2026-09-25) | 0.5 m, "for the demo at least"; 1 or 2 m later is a config change | Owner |
| 15 | Where the game shows its version | Only on the pause screen (option b) | Owner |
| 16 | Version scheme | `0.<n>.<patch>` until v1, `1.0.0` at v1; 0.1.0 at M1's close (confirmed) | Owner |
| 17 | Does the owner design screens or visuals? | No; the design realm proposes, the owner reacts through `feedback` | Owner |
| 18 | Software rendering in containers for smoke screenshots | Yes, as evidence in Findings, never as a gate; amended by row 38 (a render gates placement) | Owner |
| 19 | Camera controls (the design's proposal) | Kept as proposed (Godot editor fly mode) | Owner (no change asked) |
| 20 | Form of the tile pin (D7) | `config/datasets.lock.json`, written by `python -m mattini lock terrain` | Design (M0 close: "M1 planning picks the form") |
| 21 | Raster libraries | rasterio and numpy confirmed | Design, delegated (CLAUDE.md §Stack) |
| 22 | swissBUILDINGS3D access route (M2 planning, 2026-09-25) | (a) swissBUILDINGS3D 3.0, edition 2020, per map sheet (the village's six sheets, 14.2 MB: closed solids with attributes), as design proposed. Not taken: (b) 2.0, 2024-05, per sheet (DXF; 1'272 of the village's 2'376 parts are open meshes, measured); (c) the 3.0 national file, 2026 (14.1 GB for about 1'500 buildings) | Owner ("a", 2026-09-25) |
| 23 | An export over 100 MiB (D16) | Stays open until M5 (§14), as design proposed: the village's buildings add 3.1 MiB to a `.pck` with 8.3 MiB of room, and `tools/export.sh` refuses any file over 100 MiB | Owner ("later", 2026-09-25) |
| 24 | A committed sample of real swisstopo data | Yes: sheet 1328-33 of the 2020 edition (45'668 bytes, three buildings, © swisstopo) in `tests/shared/buildings_sample/` as the buildings reader's fixture, the one file of raw geodata in git, named with its SHA-256 by `test_repo_hygiene.py` (brief M2-09). Hard Rule 3's "never enter git history" is overridden for that one file | Owner ("yes", 2026-09-25) |
| 25 | Vector library | fiona confirmed (pyogrio cannot read the layer) | Design, delegated (CLAUDE.md §Stack) |
| 26 | The buildings' file format | A raw mesh per 1 km chunk (`.bin`, float32 vertices then uint32 triangles), not glTF: Godot imports a `.glb` under `res://` and an export ships the imported copy, not the file (measured), while a `.bin` ships as it is, like the terrain's `.f32`, and the game checks its SHA-256 | Design (the architecture's "glTF" was a sketch; the owner may reverse) |
| 27 | How M2 is run | In one session: design, build, review and close with in-session agents; no spawned waker, ticks or builders. The session pushes to `main` as usual | Owner (RULINGS 2026-09-25; "push to main") |
| 28 | The process (2026-10-14) | No model named in the repo: the one the owner picks for the chat applies, spawns inherit it (replaces row 13's models). No supervisor. Design is everything before the build and plans each arc for parallel sessions; the `ultracode build` orchestrator spawns builders per wave, integrates, runs the design's review plan and ships. No limit of two builders | Owner (RULINGS 2026-10-14) |
| 29 | The look (FB-001; M3 planning, 2026-10-14) | (a) the realistic look made from the data: the aerial photo (SWISSIMAGE) on the terrain, a colour per roof from it, 3D trees where the LiDAR found them, a rock texture on steep rock, procedural conifers, the fixed sun moved to the photo's sun, the lighting matched to the photo's brightness; it replaces the stylised diorama (§1, §10). Read back to the owner as (a) with the slope rock and the conifers; not corrected. Not taken: (b) textured materials for walls and close-range ground everywhere; (c) photorealism beyond what the data gives | Owner ("a", 2026-10-14) |
| 30 | The photo's resolution | 0.2 m (the 2023 photo's real detail over Zermatt is 25 cm), a separate texture over the area (§8, the photo), not Terrain3D's 0.5 m colour map; about 0.6–0.8 GB of GPU memory. Not taken: 0.5 m | Owner ("0.2") |
| 31 | Walls | One neutral plaster for every wall, a labelled placeholder (no open wall data exists). Not taken: a rule-based chalet look (stone base, larch wood above), which would be invented | Owner ("neutral") |
| 32 | An export over 100 MiB (row 23, D16) | Data packs beside the executable, each file under 100 MiB (§11). Not taken: Git LFS on `dist` (its free quota counts every download, over it downloads give pointer files, its objects cannot be deleted short of the repository, and cloud pushes through the proxy are unmeasured), GitHub Releases (then; taken for delivery by row 54, 2026-10-29, and the packs kept), terrain and photo at 1 m. M5's larger area revisits delivery | Owner ("do packs", after design's list of LFS's costs) |
| 33 | swissTLM3D's access route and use (§14) | The national FileGDB, edition 2026-02 (2.88 GB), pinned by SHA-256 in the lock, downloaded once per machine and read straight from its zip (§5); used in M3 for water, roads, paths and rock on the terrain (§8, the surfaces) and to clean the trees (rock, building footprints). Not taken: the REST API (no edition, 2-D, 0.1 m), the GeoPackage (one deflated 10.8 GB member, unreadable in part) | Owner ("bring into m3 now"); the route measured by design |
| 34 | The game type (FB-002, a collaborative builder) | Stays OPEN: "keep open, lets just build the map first. i want it as detailed and beautiful as possible". The idea is on the board | Owner |
| 35 | An image library for the pipeline | Pillow, for the photo's JPEG (the surfaces' PNG is written with Python's own zlib, so the lane that builds it needs no new dependency); its JPEG output measured byte-identical across Pillow 10.4.0, 11.0.0 and 12.3.0 and with libjpeg-turbo's SIMD off | Design, delegated (CLAUDE.md §Stack) |
| 36 | M2's residue | M3's first two briefs (M3-01 pipeline, M3-02 game and tools), as D25 decided; V1-G-04 (the buildings' look test) moves to M3-12, which rewrites that test | Design |
| 37 | The trees on a 1 m or 2 m terrain (M3 R1 P-01; 2026-10-15) | (b) the trees step and the manifest's trees block refuse a terrain spacing other than 0.5, naming `config/terrain.json`; row 14's "1 or 2 m later is a config change" holds for the terrain, and softening needs the trees step first (§7; brief M3-R1-fix-2). Not taken: (a) the trees' heights interpolated at the terrain's spacing, with expected chunks per spacing | Owner ("I follow your recommendations", design recommended b) |
| 38 | A software render in the gate (M3 R1 P-03) | (a) the gate's render step asserts the placement of the photo, the surface classes and the crowns' colour (§12; brief M3-R1-fix-3); amends row 18 and BUILD.md rule 2b for placement only. Not taken: (b) the shaders' placement expressions pinned by text alone | Owner (same answer, design recommended a) |
| 39 | The surfaces PNG's bytes and zlib (M3 R1 I-01) | `expected_png_sha256` per cell in the surfaces config; the step refuses another PNG before writing, naming the zlib; the manifest compares it; RELEASE.md §C compares the manifest (brief M3-R1-fix-6). Not taken: dropping the PNG's SHA-256 from the description (a schema and game change), a deflate of mattini's own | Design (put to the owner 2026-10-15, no objection) |
| 40 | The build's decisions of M3 for design to audit (the board's list, 2026-10-15) | All ten kept; SPEC §5 reworded for the TLM's GETs per round (§5) | Design (put to the owner, no objection; RULINGS 2026-10-15) |
| 41 | The photo's baked shadows under a moving sun (M4 planning, 2026-10-17) | (b) soften them: a capture-time shadow mask (the sun of the flight, az 184.9°, el 50.1°, ray-cast on swissSURFACE3D) and a capped lift of the photo inside it, so the moving sun's shadows read and the photo's do not darken a second time; an experiment the owner judges from design's comparison images before the GO, falling back to (a) if rejected. Not taken: (a) the photo unchanged; (c) full removal (measured: shadows are about 20× darker than lit ground and JPEG 4:2:0 noise turns lifted grass into speckle, `docs/briefs/sketches/M4-deshadow/`) | Owner ("i follow your recommendation", 2026-10-17) |
| 42 | The mountains outside the area and the sun (M4) | (b) the sun hides behind the real mountains: heights from swissALTIRegio 10 m (it covers the Italian side) over a 40 × 40 km window shade the village; the mechanism is chosen at planning from measurements. The far mountains are not drawn until M5. Not taken: (a) only the 2 × 3 km terrain casts shadows (measured: the sun appears or leaves 10 to 62 minutes wrong) | Owner (same answer) |
| 43 | When the game starts (M4) | The photo's moment, 6 September 2023 at 13:40 CEST (11:40 UTC), where the photo's shadows agree; one key sets the computer's real date and time in Zermatt; date and time change by keys. Not taken: the real time at start; a clock kept between runs | Owner (same answer) |
| 44 | Night (M4) | Stars and the moon at their real positions, the moon lighting the scene by its phase. No lit windows: no data says which windows are lit, so they would be invented | Owner (same answer) |
| 45 | The 0.3.0 test's fixes (FB-003, FB-005 to FB-007) | All in M4: a frame cap (60, 15 while the pause screen is open), the log flushed line by line, the log naming the missing pack, anti-aliasing on, and the water reworked (the photo's own colour, less mirror, a visible flow, a soft bank edge) | Owner (same answer) |
| 46 | The church's pale green nave roof (FB-004 item 6) | Correct: the roof is green in reality (the owner). The roofs step stays as built; no tree mask on roofs | Owner ("the churches roof is actually green", 2026-10-17) |
| 47 | The softened photo shadows (row 41's experiment) | Kept: G = 3 with the inset feather, as design's comparisons showed (`docs/briefs/sketches/M4-soften/`); `shadow_lift` 3.0 in M4-06 | Owner ("1 ok g=3 seems fine", 2026-10-24) |
| 48 | The star catalogue (m4-design §10) | **Amended by row 51 (2026-10-27): the Hipparcos Catalogue instead.** Was: (a) the Yale Bright Star Catalogue (BSC5, CDS V/50), with its citation (Hoffleit & Warren 1991): M4-05's section S and M4-10's credit line are built. Its licence is stated nowhere authoritative: the question is on the board, to settle before any commercial release. Not taken: (b) no stars until a clean source is confirmed | Owner ("2a", 2026-10-24) |
| 49 | The process (2026-10-24; replaces row 28) | One session per release (`ultracode design`): two-list triage, a release of two days of build and about half a week's allowance with the owner's inbox first and the list frozen at the go, batch-sized briefs built by helper agents (one builder per brief, its own worktree), reviews by tier per batch and over the whole range, three gate levels, the record with the report-back; `design` is a conversation, `feedback` the clerk. No model or effort pinned anywhere; the helpers' model is one line of the go. Lanes are separate sessions, one build-running agent per container (`docs/WORKFLOW.md`; the source handoff `docs/history/WORKFLOW-SEED.md`) | Owner ("adapt yourself to it", 2026-10-24; RULINGS 2026-10-24) |
| 50 | The project's direction (2026-10-27) | This repository is the map: Zermatt as detailed and accurate as the data allows. A game is a branch or fork of it that takes what it needs (a voxel conversion with MagicaVoxel assets; a part of the village for a shooter). The engine moves to Godot 4.8 once 4.8 is out of beta (a release of its own; §4's pins and Terrain3D's support decide when) | Owner ("then depending the game we can create a branch or fork …", 2026-10-27; RULINGS) |
| 51 | The star catalogue, the repository public (amends row 48) | The Hipparcos Catalogue (ESA 1997, ESA SP-1200, CDS I/239) under CC BY-NC 3.0 IGO with "Credit: ESA"; the shipped table is labelled as derived (selected to V ≤ 6, rounded, reformatted). Free sharing and the public repository are covered; a sale needs ESA's permission (data.licences@esa.int) or M4-05's section S removed. Not taken: the BSC5 (no licence stated anywhere authoritative; the ADC's recorded word, kept in Debian's non-free `yale` package, forbids redistributing altered copies without the authors' permission); no stars | Owner ("2a", 2026-10-27) |
| 52 | The physical sky's ground (0.4.0) | The sky below the horizon takes the valley's own colour instead of Godot's default `ground_color` (0.1, 0.07, 0.034), which gives faces that look sideways about a third of 0.3.1's ambient light (computed); a software Forward+ check keeps a shaded vertical face at no less than 0.3.1's light relative to lit flat ground | Owner ("3a", 2026-10-27) |
| 53 | The river's direction (FB-008) | A flow direction per stretch from swissTLM3D's watercourse lines, which the object catalogue draws downstream (OKSTLM 2.4 §8.1; 56 of 56 stretches in the village box measured downhill): the surfaces step writes a flow grid, the game reads it through the world config, and both ripple patterns drift downstream along it. Not taken: one direction for the whole village (the Vispa's 31°, wrong on 13 % of the water); downhill from the terrain (70–80° wrong on the Vispa, measured) | Owner ("1b", 2026-10-27) |
| 54 | Delivery (0.5.0's triage, 2026-10-29; amends rows 8 and 32) | (a) GitHub Releases: `.github/workflows/release.yml` (`workflow_dispatch` only, `contents: write`, only the runner's `GITHUB_TOKEN`) builds a `main` commit on a GitHub-hosted runner from the pinned inputs and attaches a Windows zip, a Linux tar and `SHA256SUMS` to a draft Release the owner publishes (§11; brief v0.5.0-06; `docs/RELEASE.md` §C). `dist` stays as the record of 0.1.0 to 0.3.1 and 0.5.0's rollback (`mattini-0.3.1/`); 0.4.0 is not delivered on its own ("2c"). Proved by the session's dry run of 0.4.0's tree (7 min 35 s; the runner's manifest equal to design's pair). Not taken: (b) a staging branch of built files turned into a Release; (c) the owner builds and uploads by hand; (d) keep `dist` | Owner ("1a", "2c", 2026-10-29; `docs/history/blocked/2026-10-29-2.md`) |
| 55 | The softened photo shadows built (rows 41, 47) | Shipped in 0.5.0 (briefs v0.5.0-01 to -05): the `shadows` step writes the capture-shadow mask (`config/shadows.json`, §8), the main scene reads it (`CaptureShadowGrid`) and the photo shader lifts the photo inside it, G = 3 in linear light, clipped at 1. The mask has a full mip chain like the photo's, by the session's call on the owner's "3a": a distant software render of the village, with mipmaps against without, measured the speckle beyond 350 m 23 to 28 % lower and the frame-to-frame flicker 6 to 7.5 % lower. Not taken: the mask without mipmaps, as M4-06 pinned it | Owner ("3a", 2026-10-29); the mipmaps the session's, from the measurement |
| 56 | The trees' haze (FB-004 item 5) | Variant V2: an aerial-perspective haze, Godot's exponential fog of density 5.27e-5 per metre (`SkyRig.HAZE_DENSITY`, measured in software Forward+ so ground 2 km away is about 10 % the sky's colour: 0.0999), aerial perspective 1.0 (its colour the sky's radiance, following the sun, dark at night), sky affect 0 (the sky itself unfogged); the gate's render checks switch it off (§12), and their numbers did not move (brief v0.5.0-07) | Owner ("question A OK", 2026-10-29) |
| 57 | The sky's clock outside the validated 2020 to 2035 (0.4.0 review S-06) | A note, not a clamp: outside `SkyClock`'s validated range the clock label reads its usual text followed by " · the sky is unchecked outside 2020 to 2035 UTC" and stays shown until the clock is back inside; every key keeps working (brief v0.5.0-08). The label staying shown is the session's reversible call (the board's audit list). Not taken: a clamp | Owner ("question A OK", 2026-10-29) |
| 58 | M5's direction: the whole municipality and a source map (0.6.0's go, 2026-11-02; answers §14's extents) | Staged. Stage 1: the pipeline, rebuilt to work per 1 km tile, writes a full-resolution source map of the municipality of Zermatt (swissBOUNDARIES3D, BFS 6300, 242.72 km²) plus a 2 km buffer (the east side under 2.9 km, inside Terrain3D's ±16.384 km), deterministic and pinned like every output; a derive step makes the game's files from it, first exactly today's area. The 0.1 m photo tiles are kept as downloaded; 0.2 m is the finest the game's files use. Stage 2: a mixed-resolution game of the whole municipality, all in memory (full detail over the village and the valley floor, about 2 m terrain and 1 m photo elsewhere). Stage 3, only when a game needs it: streaming or per-game derived versions (row 50). The origin stays (`config/world.json`; the municipality spans x −12.4 to +13.4 km, z −5.5 to +10.9 km, float32 under 1 mm). The source map is built on the owner's PC (about 24 GB of inputs); still to decide at stage 1: the 2020 building sheets without an item, nodata at the Italian border. Not taken: full detail everywhere, streamed, from the start (6 to 8 releases); mixed resolution without the source-map stage; an 8 × 8 km box | Owner ("I follow your recommendations for everything"; RULINGS 2026-11-02; docs/history/blocked/2026-11-02-1.md) |
| 59 | The far mountains drawn (0.6.0's go, 2026-11-02; amends row 42) | swissALTIRegio's heights around the area are drawn as a far terrain, not a shadows-only mesh; drawn, it also casts the shadows that row 42 asked for. Coloured from SWISSIMAGE 2023's 2 m tiles at 10 m where the data is Swiss; where swisstopo has no image (Italy, every 1 km cell without an item, 32 % of the village's far colour) the pixels are filled with the photo's own mean colour of the same 100 m of altitude, a labelled placeholder (the owner's "Follow your recommendation, go" of 2026-11-03: (a) the band fill, not plain shading, not Sentinel-2, which stays M5's stage 2). Its cut is today's area box; at M5's stage 2 it grows to the municipality plus buffer and the mesh becomes the backdrop beyond it (measured: with the municipality drawn, outside terrain changes the village's direct sun by 0 to 2 minutes a day, while 60 to 84 % of the skyline from the high points lies outside). Not taken: the shadows-only mesh as briefed in M4-07; no far terrain | Owner (same answer) |
| 60 | The Alpine Ring, far shadows and steep-rock detail (`0.7.0`, 2026-11-30; FB-009, FB-010) | Addresses all five open owner items via an autonomous `/goal` run (WORKFLOW rule 2; `docs/history/blocked/2026-11-30-1.md`): (1) 16 × 12 km inner Alpine Ring (`alpine` step, `config/alpine.json`: 10 m heights without 5 m sample shift, 2 m native colour `photo/<area>_alpine.jpg`, 10 m far capture-shadow mask `alpine/<area>_shadows.png` zeroed on `absent` cells); (2) `surroundings.gdshader` applying 3× shadow lift, `0.95` roughness, and triplanar CC0 `rock_face_03` on steep non-snow slopes (35°–55°) to both `"Alpine"` and `"Surroundings"`; (3) `TerrainLoader` 10 LODs × size 64 (32.7 km reach) with `grid_rect` `2 * scale` border clamping in `terrain_photo.gdshader` and `terrain_clay.gdshader`; (4) 8192 32-bit 4-split 30 km directional shadows on sun & moon (`TreeLoader` 15 km range); (5) `HAZE_DENSITY = 1.8e-5` preserving sunrise and sunset colours. M5's 298-tile source map remains deferred to `0.8.0`+. | Owner ("work until /goal next big release is reached/goal", 2026-11-30) |
| 61 | M5 Stage 1 + Stage 2: the full municipality, dual-tier rendering and Sentinel-2 Surroundings (`0.8.0`, 2026-12-02) | Choices `1A`, `2B`, `3A`: (`1A`) desktop clean-clone release build (`tools/export.sh` pack limit raised to `1.5 GiB` / `1'610'612'736` bytes, unpacked limit to `32 MiB` / `33'554'432` bytes; archive contract stays the five files via `tools/release_pack.sh`); (`2B`) per-tile `source_*` cache (`data/source/`) + `derive` producing the 466-tile mixed-resolution municipality (25 valley tiles at 0.5 m terrain / 0.2 m photo & surfaces / 0.5 m shadows; 441 outer tiles at 2.0 m terrain / 1.0 m photo & surfaces / 2.0 m shadows; 84 building/roof chunks; 368 tree chunks) rendered via dual-tier `TerrainLoader.create_tiered` + `Texture2DArray` tiled shaders in terrain and conifer crowns; (`3A`) 60 × 50 km Sentinel-2-filled `Surroundings` (`surroundings` with `cut_tiles`, 10 m shadows, Copernicus Sentinel-2 attribution when `sentinel_attribution` non-empty, `alpine: null` skipped cleanly) while keeping legacy `village` configs and pipeline tests intact (`config/municipality.json`, `config/municipality.lock.json`). | Owner (M5 integration `1A, 2B, 3A`, 2026-12-02) |
| 62 | 3D trees in the base map (FB-012; 2026-12-02; amends row 29, aligns with row 50) | Option A: remove generic procedural 3D conifer meshes from the base map repo (for `1.0.0`). This repository focuses strictly on real measured map data (terrain, aerial photography, swissTLM3D surfaces/water and 3D bridges, swissBUILDINGS3D buildings, sky/shadows, and surroundings); real trees appear in the aerial photo without invented geometry, eliminating both the `2021–2022` `swissSURFACE3D` DSM vs `2024` `swissALTI3D` DTM glacier-melt false positives (`1,972,453` trees in `0.8.0`) and MultiMesh frame lag. Specific game branches or forks can add 3D tree objects later if needed (and if LiDAR canopy tooling is ever re-enabled or kept for forks, it should filter out glaciers and non-forest land cover). Not taken: Option B (keeping generic placeholder conifers filtered to swissTLM3D `Wald` polygons or toggleable in the base map). | Owner ("ok record Option A as a solution, we focus on real map data, trees can be added later if needed by the specific game.", 2026-12-02) |
| 63 | `1.0.0` ("Zermatt Base Map v1") scope and Cloud VM / Desktop PC split (2026-12-02; amends rows 10, 50) | Ship `1.0.0` directly from `0.8.0` as the pure measured-data Zermatt municipality base map (`FB-012` Option A, `FB-013` alpine sky, `FB-004` 3D bridge decks, and P2/P3 code/test residue). M6 weather & walking, procedural 3D trees, steep-wall procedural grain, and close-range (< 30 m) bicubic magnification move to game branches/forks; Godot 4.8 migration postponed past v1; `surfaces` / `source_surfaces` left untouched so all 466 cached `0.8.0` `data/source/surfaces/` tiles stay valid. Cloud VM completes code/tests/docs/gate; desktop PC runs `bridges --inspect`, `source bridges`, `derive --target municipality`, pins `config/bridges.json` & `config/municipality.json`, exports (`docs/RELEASE.md §C2`), and signs off visually on RTX 4090. | Owner (approved `1.0.0` plan, 2026-12-02) |
| 64 | Alpine blue daytime sky and clean valley horizon (FB-013; 2026-12-02; amends row 52) | Tune `SkyRig` daytime atmosphere to alpine clarity (`RAYLEIGH_COEFFICIENT = 2.6`, `MIE_COEFFICIENT = 0.0025`, `TURBIDITY = 2.2`, `SKY_DAY_EXPOSURE = 1.65`, neutral-cool `GROUND_COLOUR = Color(0.55, 0.62, 0.66)`) and lower `sky_physical.gdshader`'s ground-colour blend strictly below the geometric horizon (`smoothstep(-0.25, -0.02, dot(UP, EYEDIR))`) so daytime sky reads crisp alpine blue and neither the open Mattertal horizon nor distant aerial perspective carries an olive-yellow tint, while preserving sunlit ground brightness (`EXPOSURE_DAY = 0.70`), twilight warmth, and night sky/stars. | Owner (approved `1.0.0` plan, 2026-12-02) |
| 65 | 3D bridge decks from `swissTLM3D` (FB-004; 2026-12-02) | Extract 3D road (`TLM_STRASSE`) and railway (`TLM_EISENBAHN`) polylines with `KUNSTBAUTE` in `{200, 300, 400}` (`Bruecke`, `Bruecke mit Galerie`, `Steg`) from locked `swissTLM3D` (`bridges.py`, `source_bridges.py`, `config/bridges.json`), extruding closed outward-oriented `mesh-f32-u32-le` deck solids per 1 km chunk (snapped in 64-bit LV95, road widths from `surfaces.ROAD_WIDTH_MM`, assumed default rail widths `4.5 m` single / `8.5 m` double track and assumed deck thickness `0.60 m` road / `0.90 m` rail, all labelled as placeholders). Rendered by `BridgeChunks` / `BridgeLoader` / `bridge_deck.gdshader` with SWISSIMAGE aerial-photo + capture-shadow lift on top surfaces (`normal.y >= 0.5`) and neutral matte concrete (`rgb(0.46, 0.45, 0.43)`, roughness `0.90`) on sides and undersides. Includes `python -m mattini bridges --inspect` to audit real `H_tlm - H_dtm` heights on desktop before pinning release hashes. | Owner (approved `1.0.0` plan, 2026-12-02) |
| 66 | Unified 3D alpine infrastructure & landmarks (`1.1.0`, 2026-12-03) | Extract measured 3D infrastructure across `infrastructure.py`, `infra_railways.py`, `infra_cableways.py`, `infra_barriers.py`, `infra_pois.py`, and `source_infrastructure.py` (`config/infrastructure.json`) from locked `swissTLM3D` (`mesh-rgba-f32-u32-le` chunks with 64-bit LV95/LN02 snapping and outward signed-volume verification: `91` municipality chunks, `203,852` triangles, `119,258` vertices, `232` landmarks). Rendered by `InfrastructureChunks` / `InfrastructureLoader` / `infrastructure.gdshader` (`0` mineral/concrete, `1` weathered steel, `2` amber night beacon, `3` green heliport night beacon) with screen-space `LandmarkLabels` toggled by `L` (`toggle_labels`) and placeholder disclosure in `InfrastructureLoader.INFRASTRUCTURE_NOTE`. | Owner (`1.1.0` build) |
| 67 | Glacier & snowfield surface class `5` (`1.1.0`, 2026-12-03) | Extend `surfaces` (`surfaces.py`, `source_surfaces.py`, `derive.py` with `surfaces.MAX_CLASS`) with lowest-priority class `5` (`glacier`) from `swissTLM3D` `TLM_BODENBEDECKUNG` `OBJEKTART` `9` (`Gletscher`) and `15` (`Schneefeld Toteis`), exposed to `terrain_photo.gdshader` through `SurfaceGrid` and triggering a full `466`-tile `source surfaces` rebuild (`__main__.py` fixed to use `_default_source_tiles`). | Owner (`1.1.0` build) |
| 68 | Forward+ lake SSR, glacier ice shading, SSAO & night chalet/beacon glow (`1.1.0`, 2026-12-03) | Enable `SkyRig` Forward+ SSR (`ssr_max_steps = 48`) and SSAO (`ssao_radius = 2.5`, `ssao_intensity = 1.2`, `ssao_power = 1.5`), calm alpine lake mirror finish (`flow < 0.5` -> `LAKE_ROUGHNESS = 0.06`) vs flowing streams (`0.3`), crystalline glacier surface shading (`GLACIER_ROUGHNESS = 0.62`), and `night_factor` global shader uniform driving deterministic warm tungsten chalet window glow + wall contact darkening in `building_walls.gdshader` and heliport/station night beacons in `infrastructure.gdshader`. | Owner (`1.1.0` build) |

Readings the design realm took from those answers (the owner may reverse any):
"soft rule" = the licence rule is an ordinary rule (the owner's word can override it), not
an absolute; it is enforced by a test and the release checklist and reviewed at Tier 2
(WORKFLOW §Review policy). With no never-happen rule, Tier 1 review covers
`config/world.json` and the coordinate transforms, and full discipline (mutation proofs)
covers those plus the pipeline's determinism (Hard Rules 4 and 5).

## 14. Open decisions

Asked when the milestone that needs them is planned; each is also on the board.

- macOS builds.
- Licence of mattini's own code (the repository is public since 2026-10-26; the README says "all rights
  reserved" and there is no licence file; games will be branches or forks, §13 row 50, and a second
  developer may join: a `design` conversation when they do).
- Weather: simulated, or real data (MeteoSwiss open data, Open-Meteo) — M6.
- Backdrop and larger-area extents and resolutions — answered 2026-11-02 (§13 rows 58, 59): the
  municipality plus 2 km, staged. Still open inside it, for M5's stage 1: the 2020 per-sheet
  buildings have gaps near Zermatt (1348-22, -32, -34, -43 have no item), and `lock
  buildings` refuses a sheet without one as a failed read; M5 decides whether such a
  sheet means "no buildings" (M2 R1 I-07); and how nodata at the Italian border is filled.
- Game type — later (§13 row 34).

Answered at M1 planning (2026-09-25; §13 rows 14–19): the terrain resolution, where the
version shows, the version scheme, whether the owner designs visuals, software rendering
in containers. Answered in M2 (2026-09-25; §13 rows 22–24, 27): the access route for
swissBUILDINGS3D, the committed real sample, where the session pushes. Answered at M3 planning
(2026-10-14; §13 rows 29–34): the look, the photo's resolution, the walls, an export over
100 MiB (data packs), swissTLM3D's access route and its use in M3. Settled in 0.5.0 (2026-10-29;
§13 row 54): delivery when the data outgrows packs on `dist`, by GitHub Releases (assets up to 2 GB
each; `dist` kept as the record of 0.1.0 to 0.3.1). M5's extents keep that constraint: every file
under 2 GB, and from `0.8.0` `tools/export.sh` allows packs up to `1.5 GiB` (`1'610'612'736` bytes, §13 row 61) and unpacked assets up to `32 MiB` (`33'554'432` bytes); the 100 MiB limit of a git push stays whether the repository is public or not.
