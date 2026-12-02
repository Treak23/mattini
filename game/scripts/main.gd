extends Node3D
## The main scene (docs/SPEC.md §10, M1's to M3's game; briefs M1-05, M2-05, M3-14, v0.3.1-05,
## v0.6.0-09, v0.7.0-07).
## Reads the manifest at manifest_path and builds, in this order, its terrain (TerrainLoader,
## node "Terrain", the aerial photo on it with the surfaces drawn on the photo), its trees
## (TreeLoader, "Trees"), its buildings (BuildingLoader, "Buildings", each roof in its
## measured colour), the far terrain around the area (SurroundingsLoader, "Surroundings",
## cutting the alpine box and shaded with the far shaders when alpine is loaded, brief v0.7.0-07)
## and the 10 m alpine ring (SurroundingsLoader.create_alpine, "Alpine"), beside each other, under
## a sun, a moon and a sky that follow the game's clock (the sky rig, below). It starts the
## free-fly camera START_ABOVE_M above the ground at the grid's centre, facing
## START_BEARING_DEG, pitched START_PITCH_DOWN_DEG down. The pause action opens UI/PauseMenu:
## the version (shown nowhere else, owner 2026-09-25), the controls, the credits, Resume and
## Quit. While it is open the frame rate is capped at PAUSED_MAX_FPS (15); closing it, or the
## scene leaving the tree, gives back the project's cap (application/run/max_fps). A missing,
## refused or stale manifest or block (the terrain, buildings, photo, surfaces, trees, roofs, the
## capture mask, the far terrain, the alpine terrain or the sky)
## opens UI/ErrorPanel: its first line names what cannot be shown, then each refusal with the
## commands that fix it, or in an exported build the release folder (Hard Rule 2). In an
## exported build (ReleaseBuild.is_exported()) the data packs missing beside the executable
## (DataPacks.missing_pack_errors, asked before the manifest is read) are listed after the
## first line, before the refusals, and open the panel on their own, its first line then
## "mattini cannot find every data pack."; main logs nothing more about them (DataPacks logged
## them at start). What can be shown still is: without the photo the terrain in M2's clay look
## and the trees in their placeholder green, without the surfaces the photo without their
## classes, without the trees no "Trees", without the roof colours M2's roofs, without the capture
## mask the photo unlifted (the mask is read after the roof colours and handed to the terrain as
## TerrainLoader.create's fifth argument, brief v0.5.0-05; without a photo or a terrain it is
## still read, so its refusal is its own entry), without the far terrain no "Surroundings" (it is
## read after the mask, whatever else was read or refused, so its refusal is its own entry
## too), without the alpine terrain no "Alpine" and "Surroundings" keeps StandardMaterial3D (it is
## read after the far terrain, whatever else was read or refused, so its refusal is its own entry
## too); the terrain
## without its buildings, and the buildings without their terrain, the camera then starting
## START_ABOVE_M above the highest of their vertices, over the centre of their bounds, with
## the same bearing and pitch (brief M2-08, M2 R1 G-02). Without the buildings the roof
## colours are not read: one cause, one entry. With nothing, the camera starts at the scene's
## origin. It flies either way. Each refusal is logged once, by the reader that refuses it
## (WorldConfig, TerrainGrid, BuildingChunks, PhotoGrid, SurfaceGrid, TreeChunks,
## BuildingRoofs, CaptureShadowGrid, SurroundingsGrid, AlpineGrid, SkySite); the panel shows what
## they logged. Every direction
## (the start view, the sun and the moon) is measured through WorldConfig, never assumed, and the
## buildings, the trees, the far terrain and the alpine ring stand
## where the pipeline placed them for the world config the manifest pins (Hard Rule 4): the
## Buildings, Trees, Surroundings and Alpine nodes and their meshes sit at the scene's origin,
## unturned and unscaled (test_scene_placement.gd, test_v060_09_far_terrain.gd,
## test_v070_07_alpine_in_scene.gd); nothing here sets their
## transform. From anywhere in the area box the camera's far plane (FreeFlyCamera, 90 km) reaches
## every corner of the far terrain (test_v060_09_far_terrain.gd computes it); from outside the
## box it may not (the village's far window is 42 km by 43 km). The camera's floor
## (_ground_height, briefs v0.6.0-12, v0.7.0-07) is the near terrain's inside the area box, then
## the alpine ring's (AlpineGrid.height_at), then the far terrain's (SurroundingsGrid.height_at,
## the surface the far mesh draws): the camera
## is kept FreeFlyCamera.clearance_m above it, lifted at the step where two rings meet and never
## lowered, and flies freely where none has ground (both rings are read whatever else is
## refused, so with the terrain refused their floors still hold).
## Once everything is built, one startup line per block
## its reader accepted is printed, in the order terrain, buildings, photo, surfaces, trees,
## roofs, shadows, surroundings, alpine (tools/export.sh checks them in an exported build).
## The pause screen's credits name every placeholder: the walls', the trees' and the streams'
## notes always and, when the far terrain or alpine ring was read and any pixel of its colour was
## filled where SWISSIMAGE has no image, one more note each with the share of those pixels
## (FAR_COLOUR_NOTE and ALPINE_COLOUR_NOTE, from each block's filled_fraction).
##
## The sky (brief v0.4.0-08, from M4-10): the clock, time_unix, starts at SkyClock.START_UNIX (the
## photo's moment) and runs at 1x (SPEEDS), standing still while the pause screen is
## open. Every frame the
## sun and the moon stand where SkyClock puts them for the clock's time at the manifest's sky
## block (SkySite): the true azimuth plus the block's true_to_grid_deg is a grid azimuth, turned
## into a local direction through WorldConfig's east, north and up, and the SkyRig lights the
## scene from them (the physical sky, the exposure by day and night, and the stars when
## res://sky/stars.csv exists, credited on the pause screen). Without a sky block the sun stands
## still at a labelled placeholder and the panel says why. Without a world config no sky is made:
## the directions need it, and the owner's axes written here would be a second home for the axis
## mapping (Hard Rule 4).
##
## The time keys (brief v0.4.0-09): time_earlier and time_later move the clock 15 minutes,
## day_earlier and day_later a day (held keys repeat), time_speed steps SPEEDS (1x, 60x, 600x,
## stopped) and time_now sets the computer's clock; they do nothing while the pause screen is
## open. UI/Clock says
## the time and the speed (clock_text) for CLOCK_SHOWN_S real seconds after a key, and always while
## the pause screen is open. While the clock is outside the range the sky was checked in
## (SkyClock.in_validated_range is false) the label also carries CLOCK_NOTE and stays shown at
## every frame, however the clock got there; the keys are not clamped.


## Collects the errors logged while the generated data is read, so that the error panel
## shows the refusal itself and not only the command.
class ErrorCatcher:
	extends Logger

	var _messages := PackedStringArray()
	var _mutex := Mutex.new()

	func _log_error(
		_function: String,
		_file: String,
		_line: int,
		code: String,
		rationale: String,
		_editor_notify: bool,
		_error_type: int,
		_script_backtraces: Array[ScriptBacktrace]
	) -> void:
		# push_error's text arrives as code; an engine error's own message as rationale.
		_mutex.lock()
		_messages.append(code if rationale.is_empty() else rationale)
		_mutex.unlock()

	func messages() -> PackedStringArray:
		_mutex.lock()
		var copy := _messages.duplicate()
		_mutex.unlock()
		return copy


const RUN := "uv run --project pipeline python -m mattini "
const MANIFEST_FIX := [RUN + "manifest"]
const TERRAIN_FIX := [RUN + "download terrain", RUN + "terrain"]
const BUILDINGS_FIX := [RUN + "download buildings", RUN + "buildings"]
const PHOTO_FIX := [RUN + "download photo", RUN + "photo"]
const SURFACES_FIX := [RUN + "download tlm", RUN + "surfaces"]
const TREES_FIX := [RUN + "download surface", RUN + "download tlm", RUN + "trees"]
const ROOFS_FIX := [RUN + "download photo", RUN + "roofs"]
const SHADOWS_FIX := [RUN + "download surface", RUN + "shadows"]
## Every command that builds the far terrain's block, in the order its reader names them (brief
## v0.6.0-08 decision 3): each step writes the manifest itself, so there is no `manifest` command.
const SURROUNDINGS_FIX := [
	RUN + "download regio", RUN + "download farphoto", RUN + "surroundings", RUN + "farcolour"
]
const ALPINE_FIX := [RUN + "download regio", RUN + "download farphoto", RUN + "alpine"]
const SKY_FIX := [RUN + "sky"]
## What the error panel's first line names when it cannot be shown.
const TERRAIN_WHAT := "the terrain"
const BUILDINGS_WHAT := "the buildings"
const PHOTO_WHAT := "the aerial photo"
const SURFACES_WHAT := "the surfaces (roads, paths, water and rock)"
const TREES_WHAT := "the trees"
const ROOFS_WHAT := "the roof colours"
const SHADOWS_WHAT := "the photo's softened shadows"
const SURROUNDINGS_WHAT := "the far terrain"
const ALPINE_WHAT := "the alpine terrain"
const SKY_WHAT := "the sun's and the moon's course"
## The dataset name the far colour is credited under: SWISSIMAGE's, the photo's (design §2), never
## the dataset's key in config/datasets.json (swissimage_far). With the photo's edition and
## attribution its line is the photo's, listed once.
const FAR_COLOUR_CREDIT := "swissimage"
## The credits' note on the far colour's filled pixels, a placeholder (Hard Rule 2; SPEC §10):
## the far colour step gives every pixel of a cell without a SWISSIMAGE item the mean colour of the
## covered pixels at the same 100 m of altitude, and the block records their share
## (filled_fraction). The first %s is the share in words, the other two the colour's edition. The
## "100 m" is a literal here, a copy of colour.band_m in config/surroundings.json: nothing reads the
## config at run time, and pipeline/tests/test_v060_12_notes.py ties the two (a census of text: it
## proves the numbers agree, not that the step uses the band).
const FAR_COLOUR_NOTE := (
	"Far colour: %s of its pixels are a placeholder, not SWISSIMAGE data: where swisstopo has no %s"
	+ " image they are filled with the mean colour of the %s pixels at the same 100 m of altitude."
)
const ALPINE_COLOUR_NOTE := (
	"Alpine colour: %s of its pixels are a placeholder, not SWISSIMAGE data: where swisstopo"
	+ " has no %s image they are filled with the mean colour of the %s pixels at the same"
	+ " 100 m of altitude."
)
## In an exported build a player has no pipeline: every fix is the release folder.
const EXPORTED_FIX := (
	"keep mattini.pck and the data packs mattini-*.pck beside the executable:"
	+ " download the release folder again and keep its files together."
)
## The script of the autoload DataPacks, preloaded because it has no class_name and the gate's
## parse step (--check-only) knows no autoload.
const DATA_PACKS := preload("res://scripts/data_packs.gd")
const START_ABOVE_M := 150.0
## Clockwise from LV95 north: towards the Matterhorn.
const START_BEARING_DEG := 235.0
## Below the horizon.
const START_PITCH_DOWN_DEG := 20.0
## A PLACEHOLDER, not the clock's sun (Hard Rule 2): where the sun stands without a sky block,
## the flight's mean sun from config/shadows.json (grid azimuth clockwise from LV95 north, and
## elevation); the two numbers were copied by hand from that file, nothing reads it here, and they
## are this placeholder's only use. The clock still runs; the panel says why the sun does not move.
const FALLBACK_SUN_AZIMUTH_GRID_DEG := 184.67
const FALLBACK_SUN_ELEVATION_DEG := 50.1
## The stars' table: its presence switches the stars on (brief v0.4.0-06). The rig's script is
## loaded by path so that this script parses without it.
const STARS_TABLE := "res://sky/stars.csv"
const SKY_RIG_SCRIPT := "res://scripts/sky/sky_rig.gd"
## The credits' "Sky" section: the sun's and the moon's formulas and, with the stars, the
## Hipparcos credit (the first line of game/sky/stars.csv without its "# ").
const SUN_NOTE := (
	"Sun: NOAA's solar position calculations (Meeus, Astronomical Algorithms),"
	+ " https://gml.noaa.gov/grad/solcalc/calcdetails.html"
)
const MOON_NOTE := (
	"Moon: Paul Schlyter, How to compute planetary positions,"
	+ " https://stjarnhimlen.se/comp/ppcomp.html"
)
const STARS_NOTE := (
	"Stars derived from the Hipparcos Catalogue (ESA 1997, ESA SP-1200): stars to V 6.0,"
	+ " positions rounded and reformatted. Credit: ESA. CC BY-NC 3.0 IGO,"
	+ " https://creativecommons.org/licenses/by-nc/3.0/igo/"
)
const TERRAIN3D_TITLE := "Terrain3D 1.0.2"
const TERRAIN3D_LICENSE := "res://addons/terrain_3d/LICENSE.txt"
## godot-cpp is compiled into Terrain3D's library (M1 close, D17). Its LICENSE.md, verbatim,
## at the godot-cpp commit Terrain3D 1.0.2 builds with (brief M2-02's Findings name it).
const GODOT_CPP_TITLE := "godot-cpp (compiled into Terrain3D's library)"
const GODOT_CPP_LICENSE := "res://credits/godot-cpp-LICENSE.txt"
## The CC0 textures' names, authors and asset pages, whole (brief M3-10).
const TEXTURES_LICENSE := "res://textures/LICENSE.txt"
## The streams' placeholder, always in the credits: the surfaces step draws a stream 2 m wide
## (its STREAM_WIDTH_MM), because swissTLM3D gives lines and no width.
const STREAMS_NOTE := "Streams: drawn 2 m wide, an assumed width: swissTLM3D gives none."
## Sentinel-2 attribution fallback when tiles declare sentinel2_l2a without source metadata.
const SENTINEL_ATTRIBUTION := "Contains modified Copernicus Sentinel data [2023]"
## The frame cap while the pause screen is open (SPEC §13 row 45). The scene behind the pause
## screen still draws, at most this many times a second.
const PAUSED_MAX_FPS := 15
## The clock's speeds, stepped in this order by time_speed, the first at the start: the game's
## seconds per real second; 0 is stopped. They move the sun, the moon and the stars only: the
## river's ripples run on the terrain shader's TIME, in real time, at every speed and when stopped
## (brief v0.4.0-08 decision 6).
const SPEEDS := [1.0, 60.0, 600.0, 0.0]
## What time_earlier and time_later move the clock by, in seconds.
const TIME_STEP_S := 900.0
## What day_earlier and day_later move the clock by, in seconds.
const DAY_STEP_S := 86400.0
## How long UI/Clock stays shown after a time key, in real seconds.
const CLOCK_SHOWN_S := 4.0
## What UI/Clock adds to its text while the clock is outside the range SkyClock checked the sky in.
const CLOCK_NOTE := " · the sky is unchecked outside 2020 to 2035 UTC"
## The pause screen's list of controls: each InputMap action and what it does.
const CONTROLS := [
	[&"fly_forward", "fly forward, along the view"],
	[&"fly_back", "fly back"],
	[&"fly_left", "fly left"],
	[&"fly_right", "fly right"],
	[&"fly_up", "fly straight up"],
	[&"fly_down", "fly straight down"],
	[&"fly_fast", "hold to fly %s times faster"],
	[&"fly_look", "hold and move the mouse to look around"],
	[&"time_earlier", "the time 15 minutes earlier"],
	[&"time_later", "the time 15 minutes later"],
	[&"day_earlier", "the date one day earlier"],
	[&"day_later", "the date one day later"],
	[&"time_speed", "the time's speed: 1×, 60×, 600×, stopped"],
	[&"time_now", "the time and date now, this computer's clock"],
	[&"pause", "this screen; again to resume"],
]

## The stars' image, built once per process (4096 x 2048, 32 MiB: every main-scene test would
## otherwise build it again), and whether it was tried.
static var _star_image: Image = null
static var _stars_read := false

@export var manifest_path := "res://assets/generated/manifest.json"

## The game's clock, Unix seconds UTC: the photo's moment at the start, 1x (the time keys are
## brief v0.4.0-09's). Public: the tests and a probe set it.
var time_unix := SkyClock.START_UNIX
## The index into SPEEDS, and the label's remaining real seconds.
var _speed := 0
var _clock_left := 0.0

## LV95 east, north and up as local directions, once a WorldConfig was read.
var _east := Vector3.ZERO
var _north := Vector3.ZERO
var _up := Vector3.ZERO
var _terrain: Node3D
## The far terrain's grid as read (null when it was refused or absent): the camera's floor outside
## the alpine ring is its height_at (_ground_height).
var _far: SurroundingsGrid
## The alpine ring's grid as read (null when it was refused or absent): the camera's floor between
## the near terrain and the far terrain is its height_at (_ground_height).
var _alpine: AlpineGrid
## The messages of the data packs an exported build is missing, asked before the manifest is
## read; empty outside an exported build.
var _missing_packs := PackedStringArray()
## The credits' note on the far colour's filled pixels (FAR_COLOUR_NOTE); empty until the far
## terrain was read, and when none of its pixels was filled.
var _far_colour_note := ""
## The credits' note on the alpine colour's filled pixels (ALPINE_COLOUR_NOTE); empty until the
## alpine ring was read, and when none of its pixels was filled.
var _alpine_note := ""
## The sun's place and the rig that lights the scene; null until made.
var _site: SkySite
var _rig: SkyRig

@onready var _camera: FreeFlyCamera = $Camera
@onready var _sun: DirectionalLight3D = $Sun
@onready var _moon: DirectionalLight3D = $Moon
@onready var _environment: WorldEnvironment = $Environment
@onready var _ui: CanvasLayer = $UI
@onready var _error_panel: Control = $UI/ErrorPanel
@onready var _error_message: Label = $UI/ErrorPanel/Message
@onready var _pause_menu: Control = $UI/PauseMenu
@onready var _resume: Button = $UI/PauseMenu/Resume
@onready var _quit: Button = $UI/PauseMenu/Quit
@onready var _clock: Label = $UI/Clock


func _ready() -> void:
	_error_panel.hide()
	_pause_menu.hide()
	_clock.hide()
	_resume.pressed.connect(toggle_pause)
	_quit.pressed.connect(get_tree().quit)
	($UI/PauseMenu/Version as Label).text = "mattini %s" % _version()
	($UI/PauseMenu/Controls as Label).text = _controls_text()
	# The camera is in the tree and current by now: Terrain3D needs it on entering.
	var datasets := _load_world()
	_place_sky()
	# The Hipparcos credit is shown whenever the star table is present and read (the licence's
	# condition), not whenever stars are visible at this moment.
	var stars_drawn := _rig != null and _star_image != null
	($UI/PauseMenu/Credits as RichTextLabel).text = _credits_text(datasets, stars_drawn)


## The clock runs at SPEEDS[_speed] unless the pause screen is open; then, with the time after that
## step, the label is shown while the clock is outside the validated range and does not count down
## there; inside, it counts down in real time. It follows the clock while shown; then the sky is
## placed for it.
func _process(delta: float) -> void:
	if not _pause_menu.visible:
		time_unix += delta * SPEEDS[_speed]
	if not SkyClock.in_validated_range(time_unix):
		_clock.show()
	elif not _pause_menu.visible and _clock.visible:
		_clock_left -= delta
		if _clock_left <= 0.0:
			_clock.hide()
	if _clock.visible:
		_clock.text = clock_text()
	_place_sky()


func _exit_tree() -> void:
	Engine.max_fps = _project_max_fps()


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed(&"pause"):
		toggle_pause()
		get_viewport().set_input_as_handled()
		return
	if _pause_menu.visible:
		return
	if event.is_action_pressed(&"time_earlier", true):
		time_unix -= TIME_STEP_S
	elif event.is_action_pressed(&"time_later", true):
		time_unix += TIME_STEP_S
	elif event.is_action_pressed(&"day_earlier", true):
		time_unix -= DAY_STEP_S
	elif event.is_action_pressed(&"day_later", true):
		time_unix += DAY_STEP_S
	elif event.is_action_pressed(&"time_speed"):
		_speed = (_speed + 1) % SPEEDS.size()
	elif event.is_action_pressed(&"time_now"):
		time_unix = Time.get_unix_time_from_system()
	else:
		return
	get_viewport().set_input_as_handled()
	_clock_left = CLOCK_SHOWN_S
	_clock.text = clock_text()
	_clock.show()
	_place_sky()


## The label's text: the clock's local time and the speed, "6 Sep 2023 13:40 CEST · 1×"; outside
## the validated range (SkyClock.in_validated_range), at every speed, CLOCK_NOTE follows.
func clock_text() -> String:
	var speed: float = SPEEDS[_speed]
	var speed_text := "stopped" if speed == 0.0 else _number(speed) + "×"
	var text := "%s · %s" % [SkyClock.local_text(time_unix), speed_text]
	if not SkyClock.in_validated_range(time_unix):
		text += CLOCK_NOTE
	return text


## Opens the pause screen, or closes it when it is open. While it is open the camera
## ignores its controls, the mouse is free and the frame rate is capped at PAUSED_MAX_FPS;
## closing it gives back the project's cap (_project_max_fps).
func toggle_pause() -> void:
	var open := not _pause_menu.visible
	_pause_menu.visible = open
	_camera.input_enabled = not open
	Engine.max_fps = PAUSED_MAX_FPS if open else _project_max_fps()
	if open:
		_clock.text = clock_text()
		_clock.show()
		_resume.grab_focus()
	else:
		_clock.hide()
		_clock_left = 0.0


## The project's frame cap, application/run/max_fps, read each time this is called and never a
## literal.
static func _project_max_fps() -> int:
	return ProjectSettings.get_setting("application/run/max_fps")


## In an exported build it first asks which data packs are missing. Reads the manifest and every
## block, then builds the terrain, the trees, the buildings, the far terrain and the alpine ring,
## and prints one startup line per block read. A refused manifest shows nothing; a refused block
## leaves the others shown (see the file's comment). Every refusal, and in an exported build every
## missing data pack, opens the error panel. Returns the credits' line of each dataset loaded, one
## per distinct line, sorted. It starts with the missing packs, the placeholder colour notes and the
## ring grids emptied, so a manifest refused here leaves none of an earlier call's (it runs once,
## from _ready; test_v060_12_gaps.gd pins the far resets and test_v070_07_gaps.gd pins the alpine
## resets on a refused reload, and neither claims a second good read is safe: the nodes it adds are
## not removed).
func _load_world() -> PackedStringArray:
	_missing_packs = PackedStringArray()
	_far_colour_note = ""
	_alpine_note = ""
	_far = null
	_alpine = null
	if ReleaseBuild.is_exported():
		_missing_packs = DATA_PACKS.missing_pack_errors(OS.get_executable_path().get_base_dir())
	var read_world := _caught(WorldConfig.from_manifest.bind(manifest_path))
	var world: WorldConfig = read_world[0]
	if world == null:
		var every := [
			TERRAIN_WHAT,
			BUILDINGS_WHAT,
			PHOTO_WHAT,
			SURFACES_WHAT,
			TREES_WHAT,
			ROOFS_WHAT,
			SHADOWS_WHAT,
			SURROUNDINGS_WHAT,
			ALPINE_WHAT,
			SKY_WHAT
		]
		_show_error([[_names(every), read_world[1], MANIFEST_FIX]])
		return PackedStringArray()
	_read_directions(world)
	var refusals := []
	var read_grid := _caught(TerrainGrid.from_manifest.bind(manifest_path, world))
	var grid: TerrainGrid = read_grid[0]
	if grid == null:
		refusals.append([TERRAIN_WHAT, read_grid[1], TERRAIN_FIX])
	var read_buildings := _caught(BuildingChunks.from_manifest.bind(manifest_path, world))
	var buildings: BuildingChunks = read_buildings[0]
	if buildings == null:
		refusals.append([BUILDINGS_WHAT, read_buildings[1], BUILDINGS_FIX])
	var read_photo := _caught(PhotoGrid.from_manifest.bind(manifest_path, world))
	var photo: PhotoGrid = read_photo[0]
	if photo == null:
		refusals.append([PHOTO_WHAT, read_photo[1], PHOTO_FIX])
	var read_surfaces := _caught(SurfaceGrid.from_manifest.bind(manifest_path, world))
	var surfaces: SurfaceGrid = read_surfaces[0]
	if surfaces == null:
		refusals.append([SURFACES_WHAT, read_surfaces[1], SURFACES_FIX])
	var read_trees := _caught(TreeChunks.from_manifest.bind(manifest_path, world))
	var trees: TreeChunks = read_trees[0]
	if trees == null:
		refusals.append([TREES_WHAT, read_trees[1], TREES_FIX])
	# The roof colours are checked against the buildings: without them there is one cause.
	var roofs: BuildingRoofs = null
	if buildings != null:
		var read_roofs := _caught(BuildingRoofs.from_manifest.bind(manifest_path, world, buildings))
		roofs = read_roofs[0]
		if roofs == null:
			refusals.append([ROOFS_WHAT, read_roofs[1], ROOFS_FIX])
	# The capture mask is read whether or not the terrain or the photo was: its refusal is its own
	# entry (without a photo the loader ignores it, without a terrain nothing takes it).
	var read_shadows := _caught(CaptureShadowGrid.from_manifest.bind(manifest_path, world))
	var shadows: CaptureShadowGrid = read_shadows[0]
	if shadows == null:
		refusals.append([SHADOWS_WHAT, read_shadows[1], SHADOWS_FIX])
	# The far terrain is read whatever else was read or refused, like the mask: its refusal is its
	# own entry, and a refused terrain, photo or buildings hide no broken far terrain.
	var read_far := _caught(SurroundingsGrid.from_manifest.bind(manifest_path, world))
	var far: SurroundingsGrid = read_far[0]
	_far = far
	if far == null:
		refusals.append([SURROUNDINGS_WHAT, read_far[1], SURROUNDINGS_FIX])
	# The alpine ring is read unless in municipality mode (alpine == null + tiled/cut_tiles).
	var alpine: AlpineGrid = null
	if not _is_municipality_without_alpine(grid, far):
		var read_alpine := _caught(AlpineGrid.from_manifest.bind(manifest_path, world))
		alpine = read_alpine[0]
		if alpine == null:
			refusals.append([ALPINE_WHAT, read_alpine[1], ALPINE_FIX])
	_alpine = alpine
	var read_sky := _caught(SkySite.from_manifest.bind(manifest_path, world))
	_site = read_sky[0]
	if _site == null:
		refusals.append([SKY_WHAT, read_sky[1], SKY_FIX])
	_create_sky()
	# One texture object for the photo, shared by the terrain and the trees: it is decoded
	# once (the village's is about 600 MiB of texture).
	if grid != null:
		_show_terrain(grid, photo, surfaces, shadows, world)
	if trees != null:
		_show_trees(trees, photo)
	if buildings != null:
		var node := _show_buildings(buildings, roofs)
		if grid == null:
			_start_view_over(node)
	if far != null:
		_show_surroundings(far, alpine)
		_far_colour_note = _colour_note(FAR_COLOUR_NOTE, far.filled_fraction, far.colour_edition)
	if alpine != null:
		_show_alpine(alpine)
		_alpine_note = _colour_note(
			ALPINE_COLOUR_NOTE, alpine.filled_fraction, alpine.colour_edition
		)
	_print_startup_lines(grid, buildings, photo, surfaces, trees, roofs, shadows, far, alpine)
	if not refusals.is_empty() or not _missing_packs.is_empty():
		_show_error(refusals)
	return _credited(grid, buildings, photo, surfaces, trees, roofs, shadows, far, alpine)


## Calls [param read] while an ErrorCatcher listens; returns [its result, the errors logged
## meanwhile].
static func _caught(read: Callable) -> Array:
	var catcher := ErrorCatcher.new()
	OS.add_logger(catcher)
	var result: Variant = read.call()
	OS.remove_logger(catcher)
	return [result, catcher.messages()]


## Builds the terrain (in the photo look when there is a photo, with the surfaces drawn on it
## when there are surfaces and the photo's baked shadows lifted when there is a capture mask) and
## starts the view over it.
func _show_terrain(
	grid: TerrainGrid,
	photo: PhotoGrid,
	surfaces: SurfaceGrid,
	shadows: CaptureShadowGrid,
	world: WorldConfig
) -> void:
	if grid.is_tiled():
		_terrain = TerrainLoader.create_tiered(grid, self, photo, surfaces, shadows)
	else:
		_terrain = TerrainLoader.create(grid, self, photo, surfaces, shadows)
	move_child(_terrain, _ui.get_index())
	_camera.height_at = _ground_height
	_start_view(grid, world)


## Builds the trees beside the terrain. With a photo they take their colour from it, from the
## very texture (or tiled arrays) the terrain holds; without one, their placeholder green.
func _show_trees(chunks: TreeChunks, photo: PhotoGrid) -> void:
	move_child(TreeLoader.create(chunks, self, photo), _ui.get_index())


## Builds the buildings beside the terrain, each roof in its colour when there are roof
## colours, and returns their node.
func _show_buildings(chunks: BuildingChunks, roofs: BuildingRoofs) -> Node3D:
	var node := BuildingLoader.create(chunks, self, roofs)
	move_child(node, _ui.get_index())
	return node


## Builds the far terrain around the area, on this thread, cutting the alpine box and using the
## far shaders when [param alpine] is loaded. The node "Surroundings" stays at the scene's
## origin, unturned and unscaled: the loader places every vertex through the WorldConfig (the
## grid's x_min and z_min), so nothing here sets a transform or subtracts an origin (Hard Rule 4).
## The camera's start does not depend on it, its floor does: the far terrain is ground to the
## camera wherever it is drawn, whether or not a terrain was built (_ground_height).
func _show_surroundings(far: SurroundingsGrid, alpine: AlpineGrid) -> void:
	move_child(SurroundingsLoader.create(far, self, alpine), _ui.get_index())
	_camera.height_at = _ground_height


## Builds the 10 m alpine ring around the area, on this thread. The node "Alpine" stays at the
## scene's origin, unturned and unscaled.
func _show_alpine(alpine: AlpineGrid) -> void:
	move_child(SurroundingsLoader.create_alpine(alpine, self), _ui.get_index())
	_camera.height_at = _ground_height


## The credits' note on a ring colour's placeholder pixels ([param template], FAR_COLOUR_NOTE or
## ALPINE_COLOUR_NOTE), naming their share of the colour whole ("about 32 %", "less than 1 %"
## below one percent) and the colour's edition, or an empty string when no pixel was filled.
static func _colour_note(
	template: String, filled_fraction: float, colour_edition: String
) -> String:
	if filled_fraction <= 0.0:
		return ""
	var percent := filled_fraction * 100.0
	var share := "less than 1 %" if percent < 1.0 else "about %d %%" % roundi(percent)
	return template % [share, colour_edition, colour_edition]


## Prints one startup line per block that was read, together, in the order terrain,
## buildings, photo, surfaces, trees, roofs, shadows, surroundings, alpine: an exported build is
## checked by them, headless (tools/export.sh step 6; briefs M1-06, M2-05, M3-14, v0.7.0-07).
## The numbers are written as _number writes them. Each ring's line gives its heights' grid and
## its colour's: e.g. "surroundings village loaded, 841 x 861 vertices at 50 m, colour 4200 x 4300
## at 10 m".
func _print_startup_lines(
	grid: TerrainGrid,
	buildings: BuildingChunks,
	photo: PhotoGrid,
	surfaces: SurfaceGrid,
	trees: TreeChunks,
	roofs: BuildingRoofs,
	shadows: CaptureShadowGrid,
	far: SurroundingsGrid,
	alpine: AlpineGrid
) -> void:
	MunicipalityHelpers.print_startup_lines(
		_version(), grid, buildings, photo, surfaces, trees, roofs, shadows, far, alpine, _number
	)


## The credits' line of each dataset a block that was read comes from, once each, sorted:
## the photo and the roof colours share one, and the capture mask's is the trees' when their
## attribution agrees. Each ring (far terrain, alpine) adds its heights' line, its source
## attribution whole, and its colour's under the photo's dataset name (FAR_COLOUR_CREDIT): with
## the photo's edition and attribution that is the photo's line, listed once.
func _credited(
	grid: TerrainGrid,
	buildings: BuildingChunks,
	photo: PhotoGrid,
	surfaces: SurfaceGrid,
	trees: TreeChunks,
	roofs: BuildingRoofs,
	shadows: CaptureShadowGrid,
	far: SurroundingsGrid,
	alpine: AlpineGrid
) -> PackedStringArray:
	var lines := {}
	if grid != null:
		var source := _terrain_source()
		lines[_dataset_line(source.get("dataset"), source.get("edition"), grid.attribution)] = true
	for block: Variant in [buildings, photo, surfaces, trees, roofs]:
		if block != null:
			lines[_dataset_line(block.dataset, block.edition, block.attribution)] = true
	if photo != null:
		var photo_s2 := _photo_sentinel_credit_line()
		if not photo_s2.is_empty():
			lines[photo_s2] = true
	if shadows != null:
		# The editions as the trees' line writes them: the first and the last, or the one alone.
		var editions := shadows.editions
		var edition := editions[0]
		if editions.size() > 1 and editions[editions.size() - 1] != edition:
			edition += "-" + editions[editions.size() - 1]
		lines[_dataset_line(shadows.dataset, edition, shadows.attribution)] = true
	for ring: Variant in [far, alpine]:
		if ring != null:
			lines[_dataset_line(ring.dataset, ring.edition, ring.attribution)] = true
			var colour := _dataset_line(
				FAR_COLOUR_CREDIT, ring.colour_edition, ring.colour_attribution
			)
			lines[colour] = true
			if ring is SurroundingsGrid:
				var s2_line := MunicipalityHelpers.sentinel_credit_line(ring as SurroundingsGrid)
				if not s2_line.is_empty():
					lines[s2_line] = true
	var sorted := PackedStringArray(lines.keys())
	sorted.sort()
	return sorted


static func _version() -> String:
	return ProjectSettings.get_setting("application/config/version")


## A dataset's line in the credits: "<dataset> <edition>, <attribution>".
static func _dataset_line(dataset: Variant, edition: Variant, attribution: String) -> String:
	return "%s %s, %s" % [dataset, edition, attribution]


## The local height of the ground under (x, z) the camera rests on, or NaN where there is none: the
## near terrain's where that has a finite height (inside the area box; Terrain3D's is NaN outside
## its grid, which is holes), else the alpine ring's (AlpineGrid.height_at), else the far terrain's
## (SurroundingsGrid.height_at), else NaN: the camera then flies freely. Any may be missing (null).
## At a ring edge the camera is lifted and never lowered (FreeFlyCamera only raises), brief
## v0.6.0-12 decision 3 and v0.7.0-07.
func _ground_height(x: float, z: float) -> float:
	if _terrain != null:
		var near := TerrainLoader.height_at(_terrain, x, z)
		if is_finite(near):
			return near
	if _alpine != null:
		var alpine := _alpine.height_at(x, z)
		if is_finite(alpine):
			return alpine
	if _far != null:
		return _far.height_at(x, z)
	return NAN


## LV95 east, north and up in local coordinates, through the world config (to_local of
## points 1 m apart).
func _read_directions(world: WorldConfig) -> void:
	var e := world.origin_e
	var n := world.origin_n
	var h := world.height_offset
	var base := world.to_local(e, n, h)
	_east = world.to_local(e + 1.0, n, h) - base
	_north = world.to_local(e, n + 1.0, h) - base
	_up = world.to_local(e, n, h + 1.0) - base


## The local horizontal direction of a bearing in degrees clockwise from LV95 north.
func _bearing(degrees: float) -> Vector3:
	var bearing := deg_to_rad(degrees)
	return _east * sin(bearing) + _north * cos(bearing)


## The local direction of a grid azimuth [param azimuth_deg] (clockwise from LV95 north) and an
## elevation [param elevation_deg], through the world config's east, north and up.
func _direction(azimuth_deg: float, elevation_deg: float) -> Vector3:
	var elevation := deg_to_rad(elevation_deg)
	return _bearing(azimuth_deg) * cos(elevation) + _up * sin(elevation)


## Makes the rig, its frame at TRUE north: the rig uses its frame's north only for the stars'
## pole, which stands 0.23 degrees off true north in the grid frame. True north lies at grid
## azimuth true_to_grid_deg. Without a sky block: grid north and latitude 0, unused while the
## placeholder sun stands by day (the rig's stars strength is 0 then).
func _create_sky() -> void:
	var true_to_grid := _site.true_to_grid_deg if _site != null else 0.0
	var latitude := _site.latitude_deg if _site != null else 0.0
	var frame := Basis(_bearing(true_to_grid + 90.0), _bearing(true_to_grid), _up)
	_rig = SkyRig.create(_sun, _moon, _environment.environment, frame, latitude, _stars())


## The stars' image, built once per process when the table exists, else null (4096 x 2048,
## 32 MiB: every main-scene test would otherwise build it again). star_image is called by name
## on the loaded script so that this file parses without SkyRig's star code.
static func _stars() -> Image:
	if not _stars_read:
		_stars_read = true
		if FileAccess.file_exists(STARS_TABLE):
			_star_image = load(SKY_RIG_SCRIPT).star_image(STARS_TABLE)
	return _star_image


## Places the sun, the moon and the stars for the clock's time at the sky block's site (the
## true azimuth plus true_to_grid_deg is the grid azimuth; moon.z is the illuminated fraction;
## the sidereal angle turns the stars). Without a sky block, the placeholder sun, still, and the
## moon below the horizon. Nothing without a rig (no world config).
func _place_sky() -> void:
	if _rig == null:
		return
	if _site == null:
		var still := _direction(FALLBACK_SUN_AZIMUTH_GRID_DEG, FALLBACK_SUN_ELEVATION_DEG)
		_rig.apply(still, -still, 0.0, 0.0)
		return
	var sun := SkyClock.sun(time_unix, _site.latitude_deg, _site.longitude_deg)
	var moon := SkyClock.moon(time_unix, _site.latitude_deg, _site.longitude_deg)
	_rig.apply(
		_direction(sun.x + _site.true_to_grid_deg, sun.y),
		_direction(moon.x + _site.true_to_grid_deg, moon.y),
		moon.z,
		SkyClock.sidereal_deg(time_unix, _site.longitude_deg)
	)


## The camera START_ABOVE_M above the ground at Zermatt village centre (tiled mode) or the grid's
## centre (legacy single-grid mode), facing the start bearing, pitched down.
func _start_view(grid: TerrainGrid, world: WorldConfig = null) -> void:
	var xz := Vector2(
		grid.x_min + (grid.columns - 1) * grid.spacing_m / 2.0,
		grid.z_min + (grid.rows - 1) * grid.spacing_m / 2.0
	)
	if grid.is_tiled():
		xz = MunicipalityHelpers.tiled_start_xz(grid, world, manifest_path, _ground_height)
	_start_view_at(Vector3(xz.x, _ground_height(xz.x, xz.y) + START_ABOVE_M, xz.y))


## Without a terrain: the camera START_ABOVE_M above the highest vertex of the buildings
## under [param buildings], over the centre of their bounds in the scene (every chunk mesh's
## box, through its global transform), facing the start bearing, pitched down.
func _start_view_over(buildings: Node3D) -> void:
	var bounds := AABB()
	var first := true
	for child in buildings.get_children():
		var mesh := child as MeshInstance3D
		if mesh == null:
			continue
		var box := mesh.global_transform * mesh.get_aabb()
		bounds = box if first else bounds.merge(box)
		first = false
	if first:
		return
	var centre := bounds.get_center()
	_start_view_at(Vector3(centre.x, bounds.end.y + START_ABOVE_M, centre.z))


## The camera at [param at], facing the start bearing, pitched START_PITCH_DOWN_DEG down.
func _start_view_at(at: Vector3) -> void:
	var facing := _bearing(START_BEARING_DEG)
	# A camera turned by yaw about +y faces (−sin yaw, 0, −cos yaw).
	var yaw := atan2(-facing.x, -facing.z)
	_camera.set_view(at, yaw, -deg_to_rad(START_PITCH_DOWN_DEG))


## The manifest's terrain.source block. TerrainGrid has just accepted this manifest, so it
## parses and holds the block.
func _terrain_source() -> Dictionary:
	var data := MunicipalityHelpers.manifest_dict(manifest_path)
	var terrain: Variant = data.get("terrain")
	if typeof(terrain) != TYPE_DICTIONARY or typeof(terrain.get("source")) != TYPE_DICTIONARY:
		return {}
	return terrain["source"]


## True when manifest sets alpine to null in municipality mode (tiled terrain or cut_tiles).
func _is_municipality_without_alpine(grid: TerrainGrid, far: SurroundingsGrid) -> bool:
	var data := MunicipalityHelpers.manifest_dict(manifest_path)
	if not data.has("alpine") or data["alpine"] != null:
		return false
	if (grid != null and grid.is_tiled()) or (far != null and far.has_cut_tiles()):
		return true
	var tb: Variant = data.get("terrain")
	var sb: Variant = data.get("surroundings")
	var tiled_t: bool = tb is Dictionary and (tb.has("tiers") or tb.has("tiles"))
	return tiled_t or (sb is Dictionary and sb.has("cut_tiles"))


## Copernicus Sentinel-2 credit line when PhotoGrid loaded Sentinel-2 tiles, or "" otherwise.
func _photo_sentinel_credit_line() -> String:
	var pb: Variant = MunicipalityHelpers.manifest_dict(manifest_path).get("photo")
	if not pb is Dictionary:
		return ""
	var src: Variant = pb.get("source")
	var s2: Variant = src.get("sentinel2_l2a") if src is Dictionary else null
	if s2 is Dictionary and s2.get("attribution") is String and not s2["attribution"].is_empty():
		var ds: Variant = s2.get("dataset")
		var ed: Variant = s2.get("edition")
		var s2_ds: String = (
			ds if ds is String and not ds.is_empty() else SurroundingsGrid.SENTINEL_DATASET
		)
		if ed is String and not ed.is_empty():
			return _dataset_line(s2_ds, ed, s2["attribution"])
		return s2["attribution"]
	if pb.get("tiles") is Array:
		for tile: Variant in pb["tiles"]:
			if tile is Dictionary and tile.get("source") == SurroundingsGrid.SENTINEL_DATASET:
				return SENTINEL_ATTRIBUTION
	return ""


## Opens the error panel with [method error_text]; an exported build (ReleaseBuild.is_exported())
## gets the missing data packs after the first line and the release folder as the fix, a source
## checkout the commands.
func _show_error(refusals: Array) -> void:
	_error_message.text = error_text(
		refusals, manifest_path, ReleaseBuild.is_exported(), _missing_packs
	)
	_error_panel.show()


## The error panel's text. Its first line names what cannot be shown; then, per refusal, what
## its reader logged and how to fix it. [param refusals] holds one [what, the messages logged,
## the commands] per refusal, in the order of the blocks (the terrain's first); [param path]
## is the manifest. [param exported]: a player has no pipeline (brief M3-14), so every fix
## line, the manifest's included, is the release folder and no command is named. [param packs]:
## the missing data packs' messages (DataPacks.missing_pack_errors, an exported build's), shown
## after the first line and an empty line, before the refusals; with no refusal the first line is
## "mattini cannot find every data pack." and the fix is the release folder (brief v0.3.1-05,
## M4-10 decision 5).
static func error_text(
	refusals: Array, path: String, exported: bool, packs := PackedStringArray()
) -> String:
	var what := PackedStringArray()
	for refusal: Array in refusals:
		what.append(refusal[0])
	var lines := PackedStringArray()
	if refusals.is_empty():
		lines.append("mattini cannot find every data pack.")
	else:
		lines.append("mattini cannot show %s." % _names(what))
	if not packs.is_empty():
		lines.append("")
		lines.append_array(packs)
	for refusal: Array in refusals:
		var messages: PackedStringArray = refusal[1]
		var fix: Array = refusal[2]
		lines.append("")
		if messages.is_empty():
			lines.append("The generated data at %s was refused." % path)
		else:
			lines.append_array(messages)
		lines.append("")
		var it: String = "it" if refusals.size() == 1 else refusal[0]
		if exported:
			lines.append("To fix %s, %s" % [it, EXPORTED_FIX])
		elif fix.size() == 1:
			lines.append("To fix %s, run this in the mattini folder:" % it)
		else:
			lines.append("To fix %s, run these in the mattini folder, in this order:" % it)
		if not exported:
			for command: String in fix:
				lines.append("    " + command)
	if refusals.is_empty():
		lines.append("")
		lines.append("To fix it, " + EXPORTED_FIX)
	return "\n".join(lines)


## The names joined as a sentence does: "A", "A and B", "A, B and C".
static func _names(names: PackedStringArray) -> String:
	if names.size() < 2:
		return "".join(names)
	return "%s and %s" % [", ".join(names.slice(0, names.size() - 1)), names[names.size() - 1]]


func _controls_text() -> String:
	var lines := PackedStringArray(["Controls", ""])
	for control: Array in CONTROLS:
		var action: StringName = control[0]
		var what: String = control[1]
		if what.contains("%s"):
			what = what % _number(_camera.fast_factor)
		lines.append("%s: %s" % [_bindings(action), what])
	var limits := [_camera.wheel_factor, _camera.min_speed_mps, _camera.max_speed_mps]
	var wheel := "Mouse Wheel: flying speed ×%s per notch, %s to %s m/s"
	lines.append(wheel % limits.map(_number))
	return "\n".join(lines)


## 5 for 5.0, 1.25 for 1.25: at most two decimals, no trailing zeros.
static func _number(value: float) -> String:
	return ("%.2f" % value).rstrip("0").rstrip(".")


## The keys and buttons bound to [param action], as this keyboard labels them.
func _bindings(action: StringName) -> String:
	var names := PackedStringArray()
	for event in InputMap.action_get_events(action):
		if event is InputEventKey:
			names.append(_key_name(event))
		elif event is InputEventMouseButton:
			names.append(event.as_text())
	return " or ".join(names)


## The actions are bound to physical keys (their place on the keyboard); the label shown is
## the one this keyboard layout puts there. A headless run has no keyboard layout (asking
## prints an ERROR there), so it shows the US QWERTY name of the place.
func _key_name(event: InputEventKey) -> String:
	var key := event.physical_keycode if event.physical_keycode != KEY_NONE else event.keycode
	if event.physical_keycode != KEY_NONE and DisplayServer.get_name() != "headless":
		var label := DisplayServer.keyboard_get_label_from_physical(event.physical_keycode)
		if label != KEY_NONE:
			key = label
	return OS.get_keycode_string(key)


## The credits: under "Data" one line per dataset loaded ([param datasets], sorted, each
## once), then "Textures" with the CC0 textures' note whole, then "Placeholders" (the walls,
## the trees and the streams: they describe the build, so they are always listed; then, when the
## far terrain or alpine ring was read and some of its colour was filled, its colour note), then
## "Sky" (the sun's and the moon's formulas, and the Hipparcos credit only when [param stars] is
## true: the stars were drawn, so the table res://sky/stars.csv exists), then the software's
## licences.
func _credits_text(datasets: PackedStringArray, stars: bool) -> String:
	var lines := PackedStringArray(["Credits", "", "Data"])
	if datasets.is_empty():
		lines.append("No generated data is loaded, so no dataset is shown.")
	else:
		lines.append_array(datasets)
	lines.append_array(["", "Textures", _licence(TEXTURES_LICENSE).strip_edges()])
	lines.append_array(
		["", "Placeholders", BuildingLoader.WALLS_NOTE, TreeLoader.TREES_NOTE, STREAMS_NOTE]
	)
	if not _far_colour_note.is_empty():
		lines.append(_far_colour_note)
	if not _alpine_note.is_empty():
		lines.append(_alpine_note)
	lines.append_array(["", "Sky", SUN_NOTE, MOON_NOTE])
	if stars:
		lines.append(STARS_NOTE)
	lines.append_array(["", "Godot Engine", Engine.get_license_text(), ""])
	lines.append("Godot Engine's components")
	for component: Dictionary in Engine.get_copyright_info():
		for part: Dictionary in component["parts"]:
			var holders := "; ".join(part["copyright"])
			lines.append("%s: © %s (%s)" % [component["name"], holders, part["license"]])
	var licences := Engine.get_license_info()
	for licence: String in licences:
		lines.append_array(["", "Licence %s" % licence, licences[licence]])
	lines.append_array(["", TERRAIN3D_TITLE, _licence(TERRAIN3D_LICENSE)])
	lines.append_array(["", GODOT_CPP_TITLE, _licence(GODOT_CPP_LICENSE)])
	return "\n".join(lines)


## The licence text in the file at [param path]; when it cannot be read, an ERROR line and a
## sentence saying so in its place (Hard Rule 2).
func _licence(path: String) -> String:
	var text := FileAccess.get_file_as_string(path)
	if text.is_empty():
		var reason := error_string(FileAccess.get_open_error())
		push_error("Main: cannot read %s (%s)" % [path, reason])
		return "Its licence text could not be read from %s." % path
	return text
