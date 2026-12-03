mattini @VERSION@, built from a clean clone of `main` commit @SHA@ per `docs/RELEASE.md`
§C2 (desktop release build: the pipeline from the pinned inputs, `tools/export.sh`, then
`tools/release_checks.sh` and `tools/release_pack.sh`). What this version changes is in
`docs/releases/v@VERSION@.md` on `main`; that record also lists what the build does not
prove, and those are the things to look at first.

## Download and start

Download the archive for your platform and unpack it into one folder. It holds five files
that belong together: the game, `mattini.pck` (the program's data), the two data packs
`mattini-terrain.pck` and `mattini-photo.pck`, and Terrain3D's library. Keep them in one
folder with their names unchanged.

- **Windows:** `mattini-@VERSION@-windows.zip`. Unpack it and double-click `mattini.exe`.
  The file is not signed, so Windows may say "Windows protected your PC": More info, then
  Run anyway.
- **Linux:** `mattini-@VERSION@-linux.tar.gz`. Unpack it (`tar xzf`), then run
  `./mattini.x86_64` from the unpacked folder; the archive keeps the executable bit.

## If it does not start

1. Check that the five files are in one folder, with their names unchanged. Without a data
   pack the game opens its error panel, and the panel and the log name the missing pack
   (for example "the data pack mattini-photo.pck (the aerial photo) is missing from <the
   folder>"). The fix is to download the archive again.
2. Godot writes a log on every start, line by line while the game runs:
   - Windows: `%APPDATA%\Godot\app_userdata\mattini\logs\godot.log`
   - Linux: `~/.local/share/godot/app_userdata/mattini/logs/godot.log`
3. If the game closes or shows nothing at the start (a possible cause: 4x MSAA on your GPU),
   try it without MSAA before rolling back: put a text file named `override.cfg` beside the
   executable holding these two lines, then start the game again:

       [rendering]
       anti_aliasing/quality/msaa_3d=0

   Delete the file to have MSAA again.
4. Send the log and a screenshot to the `feedback` session.

The rollback is the previous version's Release: download its archive and unpack it into a
folder of its own. For 1.1.0 it is Release v1.0.0
(https://github.com/Treak23/mattini/releases/tag/v1.0.0). A later release's session rewrites
this line.

## Checksums

SHA-256 of the two archives and of the ten files inside them (`sha256sum -c --ignore-missing SHA256SUMS`
beside the unpacked archives checks them; `SHA256SUMS` is also attached to this Release):

```
@SHA256SUMS@
```

## Credits

© swisstopo

Geodata from the Swiss Federal Office of Topography (open government data, swisstopo):

```
sentinel2_l2a 2023-09, Contains modified Copernicus Sentinel data [2023]
swissalti3d 2024, © swisstopo
swissaltiregio 2026-06, Bundesamt für Landestopografie swisstopo; Tarquini S., I. Isola, M. Favalli, A. Battistini, G. Dotta (2023). TINITALY, a digital elevation model of Italy with a 10 meters cell size (Version 1.1). Istituto Nazionale di Geofisica e Vulcanologia (INGV). https://doi.org/10.13127/tinitaly/1.1; DGM Österreich, geoland.at; DGM1, Bayerische Vermessungsverwaltung – www.geodaten.bayern.de; DGM1, Baden-Württemberg: LGL, www.lgl-bw.de, dl-de/by-2-0; RGEAlti, Institut National de l'information géographique et forestière, données originales téléchargées sur https://geoservices.ign.fr/rgealti#telechargement5m, mise à jour du juillet 2023
swissboundaries3d 2026-01, © swisstopo
swissbuildings3d 2020, © swisstopo
swissimage 2023, © swisstopo
swisssurface3d 2021-2022, © swisstopo
swisstlm3d 2026-02, © swisstopo
```

Sky:

Sun: NOAA's solar position calculations (Meeus, Astronomical Algorithms), https://gml.noaa.gov/grad/solcalc/calcdetails.html

Moon: Paul Schlyter, How to compute planetary positions, https://stjarnhimlen.se/comp/ppcomp.html

Stars derived from the Hipparcos Catalogue (ESA 1997, ESA SP-1200): stars to V 6.0, positions rounded and reformatted. Credit: ESA. CC BY-NC 3.0 IGO, https://creativecommons.org/licenses/by-nc/3.0/igo/

Detail textures for rock, roads and paths: Poly Haven, CC0 1.0 Universal (public domain).

Software: Godot Engine, Terrain3D and godot-cpp (compiled into Terrain3D's library), all MIT; their licences, and the other components'
copyright notices, are shown on the game's pause screen (Escape) and sit in the repository:
Terrain3D's beside its addon (`game/addons/terrain_3d/`), godot-cpp's in `game/credits/`.

## Placeholders and limits

What the picture holds that is not measured data. The game lists the first five on its pause
screen (Escape), under Placeholders, in these words:

Walls: one neutral plaster colour, a placeholder: no open data shows the façades.

Bridges: deck thickness (0.6 m road, 0.9 m rail), railway deck widths, and neutral concrete sides/undersides are assumed placeholders: swissTLM3D gives 3D centrelines and road widths, not structural profiles.

Infrastructure: railway track/catenary profiles, cableway/power-line cable and pylon dimensions, barrier/dam profiles, summit crosses, and night beacons are assumed placeholders along measured swissTLM3D 3D coordinates.

Streams: drawn 2 m wide, an assumed width: swissTLM3D gives none.

Far colour: less than 1 % of its pixels are a placeholder, not SWISSIMAGE data: where swisstopo has no 2023 image they are filled with the mean colour of the 2023 pixels at the same 100 m of altitude.

Beyond SWISSIMAGE coverage, 42 % of the 60 km x 50 km `Surroundings` colour is filled with Sentinel-2 L2A 2023-09 true-colour imagery (`Contains modified Copernicus Sentinel data [2023]`), leaving less than 1 % (isolated boundary pixels) on the altitude-band fallback; 78 of 466 outer near-photo tiles (`photo/`) also use 10 m Copernicus Sentinel-2 L2A imagery instead of SWISSIMAGE.

The near terrain covers the entire 466-tile Zermatt municipality (31 km x 21 km) at mixed resolution: 25 valley tiles at 0.5 m height spacing (0.2 m photo and surface classes, 0.5 m capture shadows) and 441 outer tiles at 2 m height spacing (1 m photo and surface classes, 2 m capture shadows), with 2,554 buildings across 84 chunks, 3D road and railway bridge decks, alpine infrastructure (railways, cableways, snow barriers, summit crosses, heliport beacons), and glacier surface shading from swissTLM3D (no placeholder 3D trees); directional shadows reach 30 km across the scene.

The far terrain (`Surroundings`, 60 km x 50 km outside the 466 near tiles) is a surface of 50 m means at 10 m colour and 10 m capture-shadow resolution, so summits beyond the near tiles are lower than measured heights and smooth up close rather than high-frequency ground.

At the start the window may stay blank for several seconds while the tiled terrain tiers, buildings, bridges and far terrain are built.
