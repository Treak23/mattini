extends RefCounted
## Test helper for the main scene's tests (briefs M2-05, M2-08; M3-14's full replacement; the
## flow from brief v0.4.0-02, the sun's place from brief v0.4.0-08, the capture shadows from brief
## v0.5.0-03, M4-06 decision 7): a complete world, every block the main scene reads, in one world,
## written into a folder under user://. Not a test script: GUT runs only scripts named test_*.
##
## - The terrain: the shared terrain fixture's manifest and heights (its world: origin
##   E 2'600'000 / N 1'200'000, height offset 1000 m, the owner's axes).
## - The buildings: one closed box, 2 m wide and BOX_HEIGHT tall, standing on the terrain's
##   centre, as the pinned test_main_scene_buildings.gd built it (brief M2-08: its floor
##   below the ground, its roof above).
## - The photo: the shared photo fixture's block and JPEG (80 x 40 texels at 0.2 m), its box
##   moved into this world's area at PHOTO_BOX (local rectangle PHOTO_RECT), its world_sha256
##   this world's.
## - The surfaces: the shared surfaces fixture's block, its class PNG (200 x 150 cells at 0.2 m)
##   and its flow PNG (block "flow", 20 x 15 cells at 2 m; brief v0.4.0-02), its box moved to
##   SURFACES_BOX (local SURFACES_RECT), its world_sha256 this world's. The flow grid covers
##   the same box, so it moves with it.
## - The trees: the shared trees fixture's block (its source and parameters), its world_sha256
##   and box this world's, and ONE chunk written here, in the box's tile: the TREES below, each
##   standing on this world's own terrain (brief M3-R1-fix-1, M2 R1 P-01's lesson for the
##   trees): x and z the centre of one pixel of the 0.5 m terrain grid, y the mean of that
##   pixel's four vertices, which is the pipeline's rule for a tree's base height (SPEC §8, the
##   trees, item 7) written again here as test data, and the same as Terrain3D's height there
##   (tree_records(); the shared fixture's chunks are for another world and are not used).
## - The roofs: a block written here for the box, its colour ROOF.
## - The sun's place (brief v0.4.0-08, from M4-10): SKY, config/sky.json's village values
##   (latitude, longitude, true_to_grid_deg) under this world's area and world_sha256, so that the
##   start's sun stands where it stands over Zermatt: test data, not this world's own place
##   (test_main_scene_light.gd checks that SKY is config/sky.json's village values).
## - The capture shadows (brief v0.5.0-03, M4-06 decision 7): the shared shadows fixture's
##   description and PNG (64 x 96 cells at 0.5 m), its box moved to SHADOWS_BOX, its
##   world_sha256 this world's.
## - The far terrain (brief v0.6.0-09, from M4-10 decision 9): the shared surroundings fixture's
##   block, its 6 x 7 heights at 3000 m and its 15 x 18 colour at 1000 m (synthetic, and labelled
##   so in its two attributions), its lv95_box moved to SURROUNDINGS_BOX, its cut_box
##   SURROUNDINGS_CUT, its world_sha256 this world's. The fixture's six NaN vertices (columns 2
##   and 3, rows 2 to 4) then stand around this world's area, so the squares the far terrain does
##   not draw (E 2'596'500 - 2'605'500, N 1'194'000 - 1'206'000) hold the whole terrain: its
##   nearest drawn square is 4.47 km from the area, and its highest vertex (1870.27 m local,
##   4.5 km west) stands 15.6 degrees above the terrain's middle, below every sun the render
##   checks use. The heights are the fixture's local heights, test data for another world, not
##   this one's ground.
##   SURROUNDINGS_CUT is that undrawn square, not this world's area: the reader refuses heights
##   whose NaN are not exactly the vertices strictly inside cut_box (design §3, the release
##   session's ruling of 2026-11-02), and an area of 20 m x 11.5 m between vertices 3000 m apart
##   holds no vertex, so with the area as the cut the six NaN would be refused. The pipeline cuts
##   the area box (SPEC §13 row 59); this hand-made world's cut is test data, not the rule.
## The rectangles differ on purpose: the photo's is not the terrain grid's, the surfaces' is
## neither, and the capture shadows' is none of the three. The moved boxes, the box, its roof
## colour and the trees' places and sizes are test data, invented here, not swisstopo's (Hard
## Rule 2).

const TERRAIN_FIXTURE := "tests/shared/terrain_fixture/generated/manifest.json"
const PHOTO_FIXTURE := "tests/shared/photo_fixture/generated/manifest.json"
const SURFACES_FIXTURE := "tests/shared/surfaces_fixture/generated/manifest.json"
const SHADOWS_FIXTURE := "tests/shared/shadows_fixture/generated/shadows/fixture.json"
const SURROUNDINGS_FIXTURE := "tests/shared/surroundings_fixture/generated/manifest.json"
const ALPINE_FIXTURE := "tests/shared/alpine_fixture/generated/manifest.json"
const TILE := "2601-1199"
const CHUNK_FILE := "buildings/2601-1199.bin"
const BRIDGES_FILE := "bridges/2601-1199.bin"
const INFRASTRUCTURE_FILE := "infrastructure/2601-1199.bin"
## The box's floor, local: at the fixture terrain's centre, 603 m (LN02 1603 m). The
## fixture's ground under the box lies from about 604.2 to 606.7 m (605.4 m at its middle),
## between the floor and the roof, as a building stands on its terrain (brief M2-08, M2 R1
## P-01: until then the box's roof lay 4 m under the ground).
const BOX_FLOOR := Vector3(1024.0, 603.0, 15.5)
## The box's height from its floor to its roof, in metres.
const BOX_HEIGHT := 6.0
## One synthetic bridge deck (6 m x 2 m x 0.6 m) spanning cleanly above the fixture terrain,
## away from the building box (local x 1018..1024, y 608.4..609.0, z 12.0..14.0).
const BRIDGE_ORIGIN := Vector3(1018.0, 608.4, 12.0)
const BRIDGE_SIZE := Vector3(6.0, 0.6, 2.0)
const INFRA_ORIGIN := Vector3(1012.0, 608.0, 12.0)
const INFRA_SIZE := Vector3(2.0, 1.5, 2.0)
## The photo's box in LV95: 16 m x 8 m (80 x 40 texels at 0.2 m), inside the terrain's area
## (E 2'601'015 - 2'601'035, N 1'199'978 - 1'199'989.5), 2 m east and 1 m south of its
## north-west corner.
const PHOTO_BOX := {"e_max": 2601033.0, "e_min": 2601017.0, "n_max": 1199988.5, "n_min": 1199980.5}
## The surfaces' box in LV95: 40 m x 30 m (200 x 150 cells at 0.2 m), over the terrain.
const SURFACES_BOX := {
	"e_max": 2601053.0, "e_min": 2601013.0, "n_max": 1199991.0, "n_min": 1199961.0
}
## The capture shadows' box in LV95: 32 m x 48 m (64 x 96 cells at 0.5 m). The photo (local
## x 1017 to 1033, z 11.5 to 19.5) lies over the mask's rows 32 to 47 and columns -4 to 27 (the
## first four outside the mask): the block's shadow (rows 33 to 48, columns 7 to 16, its west
## side stepped at rows 40 and 41) under the photo's middle, its north edge 0.5 m inside the
## photo, its south edge 0.5 m outside; nothing else of the mask lies under the photo.
const SHADOWS_BOX := {
	"e_max": 2601051.0, "e_min": 2601019.0, "n_max": 1200004.5, "n_min": 1199956.5
}
## The far terrain's box in LV95: the shared fixture's 15 km x 18 km (6 x 7 vertices at 3000 m),
## moved so that this world's area lies in the middle of the fixture's undrawn squares.
const SURROUNDINGS_BOX := {
	"e_max": 2608500.0, "e_min": 2593500.0, "n_max": 1209000.0, "n_min": 1191000.0
}
## The far terrain's cut in LV95: the undrawn square around this world's area, whose strictly
## inner vertices are the fixture's six NaN (columns 2 and 3, rows 2 to 4 of SURROUNDINGS_BOX).
const SURROUNDINGS_CUT := {
	"e_max": 2605500.0, "e_min": 2596500.0, "n_max": 1206000.0, "n_min": 1194000.0
}
## The alpine ring in LV95: the shared fixture's 3 km x 2 km (31 x 21 at 100 m), inside
## SURROUNDINGS_CUT, with its 1 km x 1 km cut wrapping the terrain's area box.
const ALPINE_BOX := {"e_max": 2602500.0, "e_min": 2599500.0, "n_max": 1200500.0, "n_min": 1198500.0}
const ALPINE_CUT := {"e_max": 2601500.0, "e_min": 2600500.0, "n_max": 1200500.0, "n_min": 1199500.0}
const ALPINE_SHADOWS_BOX := {
	"e_max": 2602500.0, "e_min": 2599500.0, "n_max": 1201500.0, "n_min": 1198500.0
}
## The box's roof colour, sRGB, as the roofs block writes it.
const ROOF := "b4532a"
const ROOF_UUID := "{0F1E2D3C-4B5A-4978-8796-A5B4C3D2E1F0}"
## The sun's place: config/sky.json's village values (computed for config/world.json
## d2607d13…, M4-03), as test data.
const SKY := {"latitude_deg": 46.0196233, "longitude_deg": 7.7485397, "true_to_grid_deg": -0.2258}


static func repo_file(rel: String) -> String:
	return ProjectSettings.globalize_path("res://").path_join("..").path_join(rel)


static func terrain_fixture_path() -> String:
	return repo_file(TERRAIN_FIXTURE)


## Writes the complete world into [param dir] (created if missing): manifest.json, the
## terrain's heights (the fixture's, or [param heights] when given), the box's chunk, the
## photo, the surfaces, the trees' chunk (standing on those heights), the sky block (SKY), the
## capture shadows' mask and the far terrain, with [param change] (a Callable taking the manifest
## Dictionary) applied last. Returns the manifest's path.
static func write(dir: String, change := Callable(), heights := PackedByteArray()) -> String:
	for folder in [
		"terrain",
		"buildings",
		"bridges",
		"infrastructure",
		"photo",
		"surfaces",
		"shadows",
		"surroundings",
		"alpine",
	]:
		DirAccess.make_dir_recursive_absolute(dir.path_join(folder))
	var source := terrain_fixture_path()
	var manifest := _parse(source)
	if heights.is_empty():
		heights = FileAccess.get_file_as_bytes(
			source.get_base_dir().path_join("terrain/fixture.f32")
		)
	_store(dir.path_join("terrain/fixture.f32"), heights)
	var chunk := box_chunk()
	_store(dir.path_join(CHUNK_FILE), chunk)
	var world_sha256: String = manifest["world_sha256"]
	var box: Dictionary = manifest["terrain"]["lv95_box"]
	manifest.erase("trees")
	manifest["buildings"] = {
		"area": "fixture",
		"chunks":
		[
			{
				"buildings": 1,
				"file": CHUNK_FILE,
				"sha256": sha256(chunk),
				"tile": TILE,
				"triangles": 12,
				"vertices": 8,
			}
		],
		"format": "mesh-f32-u32-le",
		"lv95_box": box,
		"source":
		{
			"attribution": "© swisstopo",
			"collection": "ch.swisstopo.swissbuildings3d_3_0",
			"dataset": "swissbuildings3d",
			"edition": "2020",
			"sheets": [{"sha256": "0".repeat(64), "sheet": "1166-44"}],
		},
		"world_sha256": world_sha256,
	}
	manifest["bridges"] = _bridges(dir, box, world_sha256)
	manifest["infrastructure"] = _infrastructure(dir, box, world_sha256)
	manifest["photo"] = _moved(PHOTO_FIXTURE, "photo", dir, PHOTO_BOX, world_sha256)
	manifest["surfaces"] = _moved(SURFACES_FIXTURE, "surfaces", dir, SURFACES_BOX, world_sha256)
	manifest["shadows"] = _moved_description(SHADOWS_FIXTURE, dir, SHADOWS_BOX, world_sha256)
	manifest["surroundings"] = _surroundings(dir, manifest, world_sha256)
	manifest["alpine"] = _alpine(dir, world_sha256)
	manifest["roofs"] = {
		"area": "fixture",
		"chunks":
		[
			{
				"buildings":
				[
					{
						"roof": ROOF,
						"roof_pixels": 37,
						"triangles": 12,
						"uuid": ROOF_UUID,
						"vertices": 8,
					}
				],
				"tile": TILE,
			}
		],
		"format": "roofs-v1",
		"lv95_box": box,
		"source":
		{
			"buildings": manifest["buildings"]["source"].duplicate(true),
			"photo": manifest["photo"]["source"].duplicate(true),
		},
		"world_sha256": world_sha256,
	}
	manifest["sky"] = SKY.duplicate()
	manifest["sky"]["area"] = "fixture"
	manifest["sky"]["world_sha256"] = world_sha256
	if change.is_valid():
		change.call(manifest)
	var path := dir.path_join("manifest.json")
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_string(JSON.stringify(manifest, "  ", true, true))
	file.close()
	return path


## The block [param key] of the shared fixture at [param fixture], its file (and its flow's
## file, when it has a flow) copied into [param dir], its box [param box] and its world_sha256
## [param world_sha256].
static func _moved(
	fixture: String, key: String, dir: String, box: Dictionary, world_sha256: String
) -> Dictionary:
	var source := repo_file(fixture)
	var block: Dictionary = _parse(source)[key]
	var files: Array[String] = [block["file"]]
	if typeof(block.get("flow")) == TYPE_DICTIONARY:
		files.append(block["flow"]["file"])
	for file in files:
		var data := FileAccess.get_file_as_bytes(source.get_base_dir().path_join(file))
		_store(dir.path_join(file), data)
	block["lv95_box"] = box.duplicate()
	block["world_sha256"] = world_sha256
	return block


## The step's description at [param fixture] as the block, its file copied into [param dir], its
## box [param box] and its world_sha256 [param world_sha256].
static func _moved_description(
	fixture: String, dir: String, box: Dictionary, world_sha256: String
) -> Dictionary:
	var source := repo_file(fixture)
	var block := _parse(source)
	var file: String = block["file"]
	var folder := source.get_base_dir().get_base_dir()
	_store(dir.path_join(file), FileAccess.get_file_as_bytes(folder.path_join(file)))
	block["lv95_box"] = box.duplicate()
	block["world_sha256"] = world_sha256
	return block


## The shared surroundings fixture's block, its heights and its colour copied into [param dir],
## its lv95_box SURROUNDINGS_BOX, its cut_box SURROUNDINGS_CUT and its world_sha256
## [param world_sha256].
static func _surroundings(dir: String, _manifest: Dictionary, world_sha256: String) -> Dictionary:
	var source := repo_file(SURROUNDINGS_FIXTURE)
	var block: Dictionary = _parse(source)["surroundings"]
	for key in ["file", "colour_file"]:
		var file: String = block[key]
		_store(
			dir.path_join(file), FileAccess.get_file_as_bytes(source.get_base_dir().path_join(file))
		)
	block["lv95_box"] = SURROUNDINGS_BOX.duplicate()
	block["cut_box"] = SURROUNDINGS_CUT.duplicate()
	block["world_sha256"] = world_sha256
	return block


## The shared alpine fixture's block, its heights, colour JPEG and far shadow PNG copied into
## [param dir], moved into SURROUNDINGS_CUT around this world's area.
static func _alpine(dir: String, world_sha256: String) -> Dictionary:
	var source := repo_file(ALPINE_FIXTURE)
	var block: Dictionary = _parse(source)["alpine"]
	for key in ["file", "colour_file", "shadows_file"]:
		var file: String = block[key]
		_store(
			dir.path_join(file), FileAccess.get_file_as_bytes(source.get_base_dir().path_join(file))
		)
	block["lv95_box"] = ALPINE_BOX.duplicate()
	block["cut_box"] = ALPINE_CUT.duplicate()
	block["shadows_box"] = ALPINE_SHADOWS_BOX.duplicate()
	block["world_sha256"] = world_sha256
	return block


## One synthetic bridge deck chunk in [param dir], format mesh-f32-u32-le.
static func _bridges(dir: String, box: Dictionary, world_sha256: String) -> Dictionary:
	var data := prism_chunk(BRIDGE_ORIGIN, BRIDGE_SIZE)
	_store(dir.path_join(BRIDGES_FILE), data)
	return {
		"area": "fixture",
		"chunks":
		[
			{
				"bridges": 1,
				"file": BRIDGES_FILE,
				"sha256": sha256(data),
				"tile": TILE,
				"triangles": 12,
				"vertices": 8,
			}
		],
		"format": "mesh-f32-u32-le",
		"lv95_box": box.duplicate(),
		"source":
		{
			"attribution": "© swisstopo",
			"collection": "ch.swisstopo.swisstlm3d",
			"dataset": "swisstlm3d",
			"edition": "2026-02",
			"file": "swisstlm3d_2026-02_2056_5728.gdb.zip",
			"sha256": "0".repeat(64),
		},
		"world_sha256": world_sha256,
	}


## One synthetic infrastructure chunk in [param dir], format mesh-rgba-f32-u32-le.
static func _infrastructure(dir: String, box: Dictionary, world_sha256: String) -> Dictionary:
	var data := infra_prism_chunk(INFRA_ORIGIN, INFRA_SIZE, [200, 190, 175, 0])
	_store(dir.path_join(INFRASTRUCTURE_FILE), data)
	return {
		"area": "fixture",
		"chunks":
		[
			{
				"file": INFRASTRUCTURE_FILE,
				"sha256": sha256(data),
				"tile": TILE,
				"triangles": 12,
				"vertices": 8,
			}
		],
		"counts":
		{
			"barriers": 1,
			"cableways": 0,
			"crosses": 0,
			"dams": 0,
			"galleries": 0,
			"heliports": 0,
			"platforms": 0,
			"power_lines": 0,
			"railways": 2,
			"stations": 0,
		},
		"format": "mesh-rgba-f32-u32-le",
		"landmarks":
		[
			{
				"elevation_m": 1608,
				"kind": "station",
				"local": [INFRA_ORIGIN.x, INFRA_ORIGIN.y, INFRA_ORIGIN.z],
				"name": "Fixture",
			}
		],
		"lv95_box": box.duplicate(),
		"source":
		{
			"attribution": "© swisstopo",
			"collection": "ch.swisstopo.swisstlm3d",
			"dataset": "swisstlm3d",
			"edition": "2026-02",
			"file": "swisstlm3d_2026-02_2056_5728.gdb.zip",
			"sha256": "0".repeat(64),
		},
		"world_sha256": world_sha256,
	}


## One closed box prism at [param o] with dimensions [param size] and uint8 [param rgba],
## counter-clockwise from outside (16-byte <3f4B vertices + 12-byte <3I triangles).
static func infra_prism_chunk(o: Vector3, size: Vector3, rgba: Array) -> PackedByteArray:
	var corners := [
		o,
		o + Vector3(size.x, 0, 0),
		o + Vector3(size.x, 0, size.z),
		o + Vector3(0, 0, size.z),
		o + Vector3(0, size.y, 0),
		o + Vector3(size.x, size.y, 0),
		o + Vector3(size.x, size.y, size.z),
		o + Vector3(0, size.y, size.z),
	]
	var triangles := [
		[0, 1, 2],
		[0, 2, 3],
		[4, 7, 6],
		[4, 6, 5],
		[0, 4, 5],
		[0, 5, 1],
		[3, 2, 6],
		[3, 6, 7],
		[0, 3, 7],
		[0, 7, 4],
		[1, 5, 6],
		[1, 6, 2],
	]
	var data := PackedByteArray()
	data.resize(16 * corners.size() + 12 * triangles.size())
	var at := 0
	for corner: Vector3 in corners:
		for axis in 3:
			data.encode_float(at, corner[axis])
			at += 4
		for ch in 4:
			data[at + ch] = rgba[ch]
		at += 4
	for triangle: Array in triangles:
		for index: int in triangle:
			data.encode_u32(at, index)
			at += 4
	return data


## One closed box prism at [param o] with dimensions [param size], counter-clockwise from outside.
static func prism_chunk(o: Vector3, size: Vector3) -> PackedByteArray:
	var corners := [
		o,
		o + Vector3(size.x, 0, 0),
		o + Vector3(size.x, 0, size.z),
		o + Vector3(0, 0, size.z),
		o + Vector3(0, size.y, 0),
		o + Vector3(size.x, size.y, 0),
		o + Vector3(size.x, size.y, size.z),
		o + Vector3(0, size.y, size.z),
	]
	var triangles := [
		[0, 1, 2],
		[0, 2, 3],
		[4, 7, 6],
		[4, 6, 5],
		[0, 4, 5],
		[0, 5, 1],
		[3, 2, 6],
		[3, 6, 7],
		[0, 3, 7],
		[0, 7, 4],
		[1, 5, 6],
		[1, 6, 2],
	]
	var data := PackedByteArray()
	data.resize(12 * corners.size() + 12 * triangles.size())
	var at := 0
	for corner: Vector3 in corners:
		for axis in 3:
			data.encode_float(at, corner[axis])
			at += 4
	for triangle: Array in triangles:
		for index: int in triangle:
			data.encode_u32(at, index)
			at += 4
	return data


## One closed box, 2 m wide and BOX_HEIGHT tall, its floor's corner at BOX_FLOOR,
## counter-clockwise from outside as the pipeline writes: 8 vertices as float32 x, y, z, then
## 12 triangles as uint32.
static func box_chunk() -> PackedByteArray:
	var o := BOX_FLOOR
	var corners := [
		o,
		o + Vector3(2, 0, 0),
		o + Vector3(2, 0, 2),
		o + Vector3(0, 0, 2),
		o + Vector3(0, BOX_HEIGHT, 0),
		o + Vector3(2, BOX_HEIGHT, 0),
		o + Vector3(2, BOX_HEIGHT, 2),
		o + Vector3(0, BOX_HEIGHT, 2),
	]
	# Each face as two triangles whose right-hand normal points out of the box: bottom (-y),
	# top (+y), the sides facing -z, +z, -x and +x.
	var triangles := [
		[0, 1, 2],
		[0, 2, 3],
		[4, 7, 6],
		[4, 6, 5],
		[0, 4, 5],
		[0, 5, 1],
		[3, 2, 6],
		[3, 6, 7],
		[0, 3, 7],
		[0, 7, 4],
		[1, 5, 6],
		[1, 6, 2],
	]
	var data := PackedByteArray()
	data.resize(12 * corners.size() + 12 * triangles.size())
	var at := 0
	for corner: Vector3 in corners:
		for axis in 3:
			data.encode_float(at, corner[axis])
			at += 4
	for triangle: Array in triangles:
		for index: int in triangle:
			data.encode_u32(at, index)
			at += 4
	return data


static func sha256(data: PackedByteArray) -> String:
	var context := HashingContext.new()
	context.start(HashingContext.HASH_SHA256)
	context.update(data)
	return context.finish().hex_encode()


## Removes [param dir] and everything under it.
static func remove_tree(dir: String) -> void:
	for sub in DirAccess.get_directories_at(dir):
		remove_tree(dir.path_join(sub))
	for file in DirAccess.get_files_at(dir):
		DirAccess.remove_absolute(dir.path_join(file))
	DirAccess.remove_absolute(dir)


## The manifest at [param path] as a Dictionary.
static func read_manifest(path: String) -> Dictionary:
	return _parse(path)


static func _parse(path: String) -> Dictionary:
	var json := JSON.new()
	json.parse(FileAccess.get_file_as_string(path))
	return json.data if typeof(json.data) == TYPE_DICTIONARY else {}


static func _store(path: String, data: PackedByteArray) -> void:
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_buffer(data)
	file.close()
