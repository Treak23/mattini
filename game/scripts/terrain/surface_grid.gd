class_name SurfaceGrid
extends RefCounted
## The manifest's surfaces block and its class/flow PNG(s), checked, decoded and placed in the
## world (docs/SPEC.md §8, the surfaces; CLAUDE.md Hard Rules 2 and 4).
##
## Texel (c, r) is the cell_m square whose north-west corner lies c·cell_m east and
## r·cell_m south of the box's north-west corner, as the photo's: columns run west to east
## (+x), rows north to south (+z), image row 0 is the north edge. Its value is the class of
## that square: 0 none, 1 rock, 2 water, 3 path, 4 road, 5 glacier. The rectangle is placed
## through the WorldConfig it is given (to_local of the box's north-west corner), never by
## subtracting an origin here. Every problem is refused with one push_error naming the manifest and
## a null result, never a plausible grid.
##
## The PNG is 8-bit greyscale, which Godot decodes natively to L8; the decoded bytes are the
## classes, kept here for class_at and made into an ImageTexture (single-image) or
## Texture2DArray layers (tiled mode: valley 0.2 m, outer 1.0 m) the shader reads with
## texelFetch (a class value is never filtered).

const FORMAT := "png-l8"
const TILED_FORMAT := "tiled-png-l8"
const CELLS := [0.2, 0.5, 1.0]
const CLASSES := {"0": "none", "1": "rock", "2": "water", "3": "path", "4": "road", "5": "glacier"}
const DATASET := "swisstlm3d"
const DOWNLOAD_COMMAND := "python -m mattini download tlm"
const SURFACES_COMMAND := "python -m mattini surfaces"
const BOX_TOLERANCE_M := 0.001
const MAX_TEXTURE := 16384
const MAX_ARRAY_LAYERS := 65535
const TIER_NONE := 0
const TIER_VALLEY := 1
const TIER_OUTER := 2
const TIER_NAME_VALLEY := "valley"
const TIER_NAME_OUTER := "outer"
const NO_FLOW := [128, 128, 0]
const KEYS := [
	"area",
	"cell_m",
	"classes",
	"columns",
	"file",
	"flow",
	"format",
	"lv95_box",
	"pixels_sha256",
	"rows",
	"sha256",
	"source",
	"world_sha256",
]
const TILED_KEYS := [
	"area",
	"classes",
	"format",
	"lv95_box",
	"source",
	"tile_m",
	"tiles",
	"world_sha256",
]
const TILED_OPTIONAL_KEYS := ["flow_cell_m", "flow_encoding"]
const TILE_REQUIRED_KEYS := [
	"cell_m",
	"columns",
	"file",
	"pixels_sha256",
	"rows",
	"sha256",
	"tier",
	"tile",
]
const TILE_OPTIONAL_KEYS := ["flow", "lv95_box"]
const BOX_KEYS := ["e_max", "e_min", "n_max", "n_min"]
const SOURCE_KEYS := ["attribution", "collection", "dataset", "edition", "file", "sha256"]
const TILED_SOURCE_REQUIRED := ["attribution", "collection", "dataset", "edition"]
const TILED_SOURCE_OPTIONAL := ["file", "sha256"]
const FLOW_KEYS := ["cell_m", "columns", "encoding", "file", "pixels_sha256", "rows", "sha256"]
const FLOW_CELLS := [2.0]
const FLOW_ENCODING := "downstream-bearing-1.5deg"
const FLOW_STEP_DEG := 1.5
const FLOW_CODES := 240

var area: String
var cell_m: float
var columns: int
var rows: int
var x0: float
var z0: float
var width_m: float
var depth_m: float
var dataset: String
var edition: String
var attribution: String
var texture: ImageTexture
var flow_cell_m: float
var flow_columns: int
var flow_rows: int
var flow_texture: ImageTexture
var is_tiled := false
var tile_m := 0.0
var tiles_e := 0
var tiles_n := 0
var valley_cell_m := 0.0
var outer_cell_m := 0.0
var tile_count := 0
var valley_tile_count := 0
var outer_tile_count := 0
var valley_texture: Texture2DArray
var outer_texture: Texture2DArray
var flow_valley_texture: Texture2DArray
var flow_outer_texture: Texture2DArray
var index_texture: ImageTexture

var _classes: PackedByteArray
var _flow: PackedByteArray
var _tile_e_min := 0
var _tile_n_max := 0
var _tile_slots: PackedInt32Array
var _tile_entries: Array[Dictionary] = []
var _flow_colours_table: PackedByteArray


## Reads the surfaces block of the manifest at [param path] and its PNG(s), placed through
## [param world]. Returns null and calls push_error naming the path on every problem.
static func from_manifest(path: String, world: WorldConfig) -> SurfaceGrid:
	var grid := SurfaceGrid.new()
	var problem := grid._read(path, world)
	if not problem.is_empty():
		push_error("SurfaceGrid: %s: %s" % [path, problem])
		return null
	return grid


## The rectangle the shader's surfaces_rect takes: (x0, z0, width_m, depth_m).
func rect() -> Vector4:
	return Vector4(x0, z0, width_m, depth_m)


## The tiled surfaces grid descriptor: (x0, z0, tile_m, 0.0).
func tile_grid_rect() -> Vector4:
	return Vector4(x0, z0, tile_m, 0.0)


## Shader parameters for terrain_photo.gdshader in tiled mode.
func shader_params() -> Dictionary:
	if not is_tiled:
		return {}
	return {
		"tiled_surface_valley": valley_texture,
		"tiled_surface_outer": outer_texture,
		"tiled_surface_index": index_texture,
		"tiled_surface_grid": tile_grid_rect(),
		"tiled_flow_valley": flow_valley_texture,
		"tiled_flow_outer": flow_outer_texture,
	}


## The class (0 to 5) of the texel holding ([param x], [param z]); -1 outside coverage.
func class_at(x: float, z: float) -> int:
	if is_tiled:
		return _tiled_class_at(x, z)
	var column := floori((x - x0) / cell_m)
	var row := floori((z - z0) / cell_m)
	if column < 0 or row < 0 or column >= columns or row >= rows:
		return -1
	return _classes[row * columns + column]


func _tiled_class_at(x: float, z: float) -> int:
	var slot := _tile_slot_at(x, z)
	if slot < 0:
		return -1
	var entry: Dictionary = _tile_entries[slot]
	var tile_cell := float(entry["cell_m"])
	var cols := int(entry["columns"])
	var rws := int(entry["rows"])
	var col := clampi(floori((x - float(entry["x0"])) / tile_cell), 0, cols - 1)
	var row := clampi(floori((z - float(entry["z0"])) / tile_cell), 0, rws - 1)
	return (entry["classes"] as PackedByteArray)[row * cols + col]


## The downstream direction, local (x, z), of the flow cell holding ([param x], [param z]).
func flow_at(x: float, z: float) -> Vector2:
	if is_tiled:
		return _tiled_flow_at(x, z)
	var column := floori((x - x0) / flow_cell_m)
	var row := floori((z - z0) / flow_cell_m)
	if column < 0 or row < 0 or column >= flow_columns or row >= flow_rows:
		return Vector2.ZERO
	var at := 3 * (row * flow_columns + column)
	var mask := _flow[at + 2] / 255.0
	return Vector2((_flow[at] - 128) / 127.0, (_flow[at + 1] - 128) / 127.0) * mask


func _tiled_flow_at(x: float, z: float) -> Vector2:
	var slot := _tile_slot_at(x, z)
	if slot < 0:
		return Vector2.ZERO
	var entry: Dictionary = _tile_entries[slot]
	var codes: PackedByteArray = entry["flow_codes"]
	if codes.is_empty():
		return Vector2.ZERO
	var fcell := float(entry["flow_cell_m"])
	var fcols := int(entry["flow_columns"])
	var frows := int(entry["flow_rows"])
	var col := clampi(floori((x - float(entry["x0"])) / fcell), 0, fcols - 1)
	var row := clampi(floori((z - float(entry["z0"])) / fcell), 0, frows - 1)
	var at := 3 * codes[row * fcols + col]
	var mask := _flow_colours_table[at + 2] / 255.0
	return (
		Vector2(
			(_flow_colours_table[at] - 128) / 127.0, (_flow_colours_table[at + 1] - 128) / 127.0
		)
		* mask
	)


func _tile_slot_at(x: float, z: float) -> int:
	var tx := floori((x - x0) / tile_m)
	var tz := floori((z - z0) / tile_m)
	if tx < 0 or tz < 0 or tx >= tiles_e or tz >= tiles_n:
		return -1
	return _tile_slots[tz * tiles_e + tx]


func _read(path: String, world: WorldConfig) -> String:
	if world == null:
		return "no WorldConfig was given (read it with WorldConfig.from_manifest first)"
	var manifest: Variant = _load_manifest(path)
	if typeof(manifest) == TYPE_STRING:
		return manifest
	var problem := _check_built(manifest)
	if problem.is_empty():
		problem = _check_world(world, manifest.get("world"))
	if problem.is_empty():
		var surfaces: Dictionary = manifest["surfaces"]
		if surfaces.has("tiles"):
			problem = _read_tiled(path.get_base_dir(), surfaces, world)
		else:
			problem = _read_single(path.get_base_dir(), surfaces, world)
	return problem


func _read_single(folder: String, surfaces: Dictionary, world: WorldConfig) -> String:
	var problem := _read_block(surfaces)
	if problem.is_empty():
		problem = _place(surfaces["lv95_box"], world)
	if problem.is_empty():
		problem = _read_image(folder, surfaces)
	if problem.is_empty():
		problem = _read_flow(folder, surfaces["flow"], world)
	return problem


func _read_tiled(folder: String, surfaces: Dictionary, world: WorldConfig) -> String:
	var problem := _read_tiled_block(surfaces)
	if problem.is_empty():
		problem = _place_tiled(surfaces["lv95_box"], world)
	if problem.is_empty():
		problem = _read_tiled_images(folder, surfaces["tiles"], world)
	return problem


static func _load_manifest(path: String) -> Variant:
	return PhotoGrid._load_manifest(path)


static func _check_built(manifest: Dictionary) -> String:
	var surfaces: Variant = manifest.get("surfaces")
	if surfaces == null:
		return "no surfaces have been built: run %s, then %s" % [DOWNLOAD_COMMAND, SURFACES_COMMAND]
	if typeof(surfaces) != TYPE_DICTIONARY:
		return "surfaces must be an object or null, found %s" % [surfaces]
	if (
		typeof(surfaces.get("world_sha256")) != TYPE_STRING
		or ManifestValue.differs(surfaces["world_sha256"], manifest.get("world_sha256"))
	):
		return (
			(
				"the surfaces were built for another world config (surfaces.world_sha256 %s,"
				% [surfaces.get("world_sha256")]
			)
			+ " the manifest's %s): run %s" % [manifest.get("world_sha256"), SURFACES_COMMAND]
		)
	return ""


func _check_world(world: WorldConfig, block: Variant) -> String:
	return PhotoGrid._check_world_axes(world, block, "the surfaces")


func _read_block(surfaces: Dictionary) -> String:
	var problem := _check_labels(surfaces)
	if problem.is_empty():
		problem = _check_size(surfaces)
	if problem.is_empty():
		problem = _check_nested(surfaces)
	if problem.is_empty():
		problem = _check_flow(surfaces["flow"])
	if problem.is_empty():
		var source: Dictionary = surfaces["source"]
		area = surfaces["area"]
		cell_m = float(surfaces["cell_m"])
		columns = int(surfaces["columns"])
		rows = int(surfaces["rows"])
		var flow: Dictionary = surfaces["flow"]
		flow_cell_m = float(flow["cell_m"])
		flow_columns = int(flow["columns"])
		flow_rows = int(flow["rows"])
		dataset = source["dataset"]
		edition = source["edition"]
		attribution = source["attribution"]
	return problem


func _read_tiled_block(surfaces: Dictionary) -> String:
	var problem := _check_tiled_scalars(surfaces)
	if problem.is_empty():
		problem = _check_tiled_source(surfaces["source"])
	if problem.is_empty():
		problem = _check_box(surfaces["lv95_box"], "surfaces.lv95_box")
	if problem.is_empty():
		var tiles: Variant = surfaces["tiles"]
		if typeof(tiles) != TYPE_ARRAY or tiles.is_empty():
			problem = "surfaces.tiles must be a non-empty list of tile objects"
	if problem.is_empty():
		var source: Dictionary = surfaces["source"]
		is_tiled = true
		area = surfaces["area"]
		tile_m = float(surfaces["tile_m"])
		dataset = source["dataset"]
		edition = source["edition"]
		attribution = source["attribution"]
	return problem


static func _check_tiled_scalars(surfaces: Dictionary) -> String:
	var problem := _check_keys_allowed(surfaces, TILED_KEYS, TILED_OPTIONAL_KEYS, "surfaces")
	if not problem.is_empty():
		return problem
	if typeof(surfaces["area"]) != TYPE_STRING or surfaces["area"].is_empty():
		return "surfaces.area must be a name, found %s" % [surfaces["area"]]
	if (
		ManifestValue.differs(surfaces["format"], FORMAT)
		and ManifestValue.differs(surfaces["format"], TILED_FORMAT)
	):
		return (
			"surfaces.format must be %s or %s, found %s"
			% [FORMAT, TILED_FORMAT, surfaces["format"]]
		)
	if ManifestValue.differs(surfaces["classes"], CLASSES):
		return "surfaces.classes must be %s, found %s" % [CLASSES, surfaces["classes"]]
	if not _is_finite_number(surfaces["tile_m"]) or float(surfaces["tile_m"]) <= 0.0:
		return "surfaces.tile_m must be a positive number, found %s" % [surfaces["tile_m"]]
	return ""


static func _check_labels(surfaces: Dictionary) -> String:
	if not _has_exactly(surfaces, KEYS):
		return "surfaces must hold exactly the keys %s, found %s" % [KEYS, _sorted_keys(surfaces)]
	if typeof(surfaces["area"]) != TYPE_STRING or surfaces["area"].is_empty():
		return "surfaces.area must be a name, found %s" % [surfaces["area"]]
	if ManifestValue.differs(surfaces["format"], FORMAT):
		return "surfaces.format must be %s, found %s" % [FORMAT, surfaces["format"]]
	if ManifestValue.differs(surfaces["classes"], CLASSES):
		return "surfaces.classes must be %s, found %s" % [CLASSES, surfaces["classes"]]
	return ""


static func _check_size(surfaces: Dictionary) -> String:
	var cell: Variant = surfaces["cell_m"]
	if not _is_number(cell) or float(cell) not in CELLS:
		return "surfaces.cell_m must be 0.2, 0.5 or 1, found %s" % [cell]
	for key in ["columns", "rows"]:
		var count: Variant = surfaces[key]
		if not _is_number(count) or float(count) != floorf(count) or count < 1:
			return "surfaces.%s must be a whole number of at least 1, found %s" % [key, count]
	return ""


static func _check_nested(surfaces: Dictionary) -> String:
	for key in ["sha256", "pixels_sha256"]:
		if not _is_digest(surfaces[key]):
			return "surfaces.%s must be 64 hex digits, found %s" % [key, surfaces[key]]
	var source: Variant = surfaces["source"]
	if typeof(source) != TYPE_DICTIONARY or not _has_exactly(source, SOURCE_KEYS):
		return "surfaces.source must hold exactly the keys %s, found %s" % [SOURCE_KEYS, source]
	for key in ["attribution", "collection", "edition", "file"]:
		if typeof(source[key]) != TYPE_STRING or source[key].is_empty():
			return "surfaces.source.%s must be text, found %s" % [key, source[key]]
	if ManifestValue.differs(source["dataset"], DATASET):
		return "surfaces.source.dataset must be %s, found %s" % [DATASET, source["dataset"]]
	return _check_box(surfaces["lv95_box"], "surfaces.lv95_box")


static func _check_tiled_source(source: Variant) -> String:
	if typeof(source) != TYPE_DICTIONARY:
		return "surfaces.source must be an object, found %s" % [source]
	var problem := _check_keys_allowed(
		source, TILED_SOURCE_REQUIRED, TILED_SOURCE_OPTIONAL, "surfaces.source"
	)
	if not problem.is_empty():
		return problem
	for key: String in TILED_SOURCE_REQUIRED:
		if typeof(source[key]) != TYPE_STRING or source[key].is_empty():
			return "surfaces.source.%s must be text, found %s" % [key, source[key]]
	if ManifestValue.differs(source["dataset"], DATASET):
		return "surfaces.source.dataset must be %s, found %s" % [DATASET, source["dataset"]]
	return ""


static func _check_box(box: Variant, label: String) -> String:
	if typeof(box) != TYPE_DICTIONARY or not _has_exactly(box, BOX_KEYS):
		return "%s must hold exactly the keys %s, found %s" % [label, BOX_KEYS, box]
	for key in BOX_KEYS:
		if not _is_finite_number(box[key]):
			return "%s.%s must be a finite number, found %s" % [label, key, box[key]]
	return ""


static func _check_flow(flow: Variant, prefix := "surfaces.flow") -> String:
	if typeof(flow) != TYPE_DICTIONARY or not _has_exactly(flow, FLOW_KEYS):
		return "%s must hold exactly the keys %s, found %s" % [prefix, FLOW_KEYS, flow]
	var cell: Variant = flow["cell_m"]
	if not _is_number(cell) or float(cell) not in FLOW_CELLS:
		return "%s.cell_m must be 2, found %s" % [prefix, cell]
	if ManifestValue.differs(flow["encoding"], FLOW_ENCODING):
		return "%s.encoding must be %s, found %s" % [prefix, FLOW_ENCODING, flow["encoding"]]
	for key in ["columns", "rows"]:
		var count: Variant = flow[key]
		if not _is_number(count) or float(count) != floorf(count) or count < 1:
			return "%s.%s must be a whole number of at least 1, found %s" % [prefix, key, count]
	if not _is_plain_relative_path(flow["file"]):
		return (
			"%s.file must be a plain relative path inside the manifest's folder, found %s"
			% [prefix, flow["file"]]
		)
	for key in ["sha256", "pixels_sha256"]:
		if not _is_digest(flow[key]):
			return "%s.%s must be 64 hex digits, found %s" % [prefix, key, flow[key]]
	return ""


func _place(box: Dictionary, world: WorldConfig) -> String:
	var wide := float(box["e_max"]) - float(box["e_min"])
	var deep := float(box["n_max"]) - float(box["n_min"])
	var fit_width := columns * cell_m
	var fit_depth := rows * cell_m
	if absf(wide - fit_width) > BOX_TOLERANCE_M or absf(deep - fit_depth) > BOX_TOLERANCE_M:
		return (
			"surfaces.columns and rows (%d × %d) at %s m (%s × %s m) do not fit lv95_box (%s × %s m)"
			% [columns, rows, cell_m, fit_width, fit_depth, wide, deep]
		)
	var flow_width := flow_columns * flow_cell_m
	var flow_depth := flow_rows * flow_cell_m
	if absf(wide - flow_width) > BOX_TOLERANCE_M or absf(deep - flow_depth) > BOX_TOLERANCE_M:
		return (
			(
				"surfaces.flow.columns and rows (%d × %d) at %s m (%s × %s m)"
				% [flow_columns, flow_rows, flow_cell_m, flow_width, flow_depth]
			)
			+ " do not fit lv95_box (%s × %s m)" % [wide, deep]
		)
	var north_west := world.to_local(box["e_min"], box["n_max"], world.height_offset)
	x0 = north_west.x
	z0 = north_west.z
	width_m = fit_width
	depth_m = fit_depth
	return ""


func _place_tiled(box: Dictionary, world: WorldConfig) -> String:
	var placed: Variant = PhotoGrid._compute_tiled_placement(box, world, tile_m, "surfaces")
	if typeof(placed) == TYPE_STRING:
		return placed
	tiles_e = placed["tiles_e"]
	tiles_n = placed["tiles_n"]
	_tile_e_min = placed["e_idx_min"]
	_tile_n_max = placed["n_idx_max"]
	x0 = placed["x0"]
	z0 = placed["z0"]
	width_m = placed["width_m"]
	depth_m = placed["depth_m"]
	return ""


func _read_image(folder: String, surfaces: Dictionary) -> String:
	var file: Variant = surfaces["file"]
	if not _is_plain_relative_path(file):
		return (
			"surfaces.file must be a plain relative path inside the manifest's folder, found %s"
			% [file]
		)
	var png_path := folder.path_join(file)
	var data: Variant = _read_verified_file(
		png_path, surfaces["sha256"].to_lower(), "the class image", "surfaces.sha256"
	)
	if typeof(data) == TYPE_STRING:
		return data
	return _make_texture(data, png_path, surfaces["pixels_sha256"].to_lower())


func _make_texture(data: PackedByteArray, png_path: String, pixels_sha256: String) -> String:
	var decoded: Variant = _decode_l8_png(
		data, png_path, columns, rows, pixels_sha256, "class image", "surfaces.pixels_sha256"
	)
	if typeof(decoded) == TYPE_STRING:
		return decoded
	var image: Image = decoded
	texture = ImageTexture.create_from_image(image)
	if texture == null:
		return "the class image %s could not be made into a texture" % png_path
	_classes = image.get_data()
	return ""


func _read_flow(folder: String, flow: Dictionary, world: WorldConfig) -> String:
	var png_path := folder.path_join(flow["file"])
	var data: Variant = _read_verified_file(
		png_path, flow["sha256"].to_lower(), "the flow image", "surfaces.flow.sha256"
	)
	if typeof(data) == TYPE_STRING:
		return data
	return _make_flow(data, png_path, flow["pixels_sha256"].to_lower(), world)


func _make_flow(
	data: PackedByteArray, png_path: String, pixels_sha256: String, world: WorldConfig
) -> String:
	var decoded: Variant = _decode_l8_png(
		data,
		png_path,
		flow_columns,
		flow_rows,
		pixels_sha256,
		"flow image",
		"surfaces.flow.pixels_sha256"
	)
	if typeof(decoded) == TYPE_STRING:
		return decoded
	var pixels: PackedByteArray = (decoded as Image).get_data()
	var colours := _flow_colours(world)
	var rgb: Variant = _encode_flow_rgb(pixels, colours, png_path, flow_columns)
	if typeof(rgb) == TYPE_STRING:
		return rgb
	var flow_image := Image.create_from_data(flow_columns, flow_rows, false, Image.FORMAT_RGB8, rgb)
	flow_texture = ImageTexture.create_from_image(flow_image)
	if flow_texture == null:
		return "the flow image %s could not be made into a texture" % png_path
	_flow = rgb
	return ""


func _read_tiled_images(folder: String, tiles: Array, world: WorldConfig) -> String:
	_flow_colours_table = _flow_colours(world)
	_tile_slots = PackedInt32Array()
	_tile_slots.resize(tiles_e * tiles_n)
	_tile_slots.fill(-1)
	_tile_entries.clear()
	var state := {
		"valley": [] as Array[Image],
		"outer": [] as Array[Image],
		"flow_valley": [] as Array[Image],
		"flow_outer": [] as Array[Image],
		"valley_spec": Vector3(-1.0, 0.0, 0.0),
		"outer_spec": Vector3(-1.0, 0.0, 0.0),
		"fvalley_spec": Vector3(-1.0, 0.0, 0.0),
		"fouter_spec": Vector3(-1.0, 0.0, 0.0),
		"index_bytes": _zero_rgba_bytes(tiles_e * tiles_n),
	}
	for entry: Variant in tiles:
		var problem := _load_one_tile(folder, entry, state)
		if not problem.is_empty():
			return problem
	return _finalize_tiled_textures(state, tiles.size())


func _load_one_tile(folder: String, entry: Variant, state: Dictionary) -> String:
	var problem := _validate_tile_entry(entry)
	if not problem.is_empty():
		return problem
	var tile_dict: Dictionary = entry
	var slot_info: Variant = _resolve_slot(tile_dict["tile"])
	if typeof(slot_info) == TYPE_STRING:
		return slot_info
	var info: Vector3i = slot_info
	var is_valley: bool = tile_dict["tier"] == TIER_NAME_VALLEY
	var cls_img_or_err: Variant = _load_tile_classes(folder, tile_dict, is_valley, state)
	if typeof(cls_img_or_err) == TYPE_STRING:
		return cls_img_or_err
	var flow_or_err: Variant = _load_tile_flow(folder, tile_dict, is_valley, state)
	if typeof(flow_or_err) == TYPE_STRING:
		return flow_or_err
	var flow_data: Dictionary = flow_or_err
	return _append_tile_layer(tile_dict, info, is_valley, cls_img_or_err, flow_data, state)


func _resolve_slot(tile_id: String) -> Variant:
	var coords := _parse_tile_id(tile_id)
	var col_tile := coords.x - _tile_e_min
	var row_tile := (_tile_n_max - 1) - coords.y
	if col_tile < 0 or row_tile < 0 or col_tile >= tiles_e or row_tile >= tiles_n:
		return "surfaces.tiles entry %s lies outside lv95_box" % [tile_id]
	var slot_idx := row_tile * tiles_e + col_tile
	if _tile_slots[slot_idx] >= 0:
		return "surfaces.tiles has duplicate tile %s" % [tile_id]
	return Vector3i(col_tile, row_tile, slot_idx)


func _load_tile_classes(
	folder: String, tile_dict: Dictionary, is_valley: bool, state: Dictionary
) -> Variant:
	var cols := int(tile_dict["columns"])
	var rws := int(tile_dict["rows"])
	var key := "valley_spec" if is_valley else "outer_spec"
	var expected := Vector3(float(tile_dict["cell_m"]), cols, rws)
	if (state[key] as Vector3).x < 0.0:
		state[key] = expected
	elif state[key] != expected:
		return "surfaces.tiles tier %s has mismatched class dimensions" % [tile_dict["tier"]]
	var cls_path := folder.path_join(tile_dict["file"])
	var cls_bytes: Variant = _read_verified_file(
		cls_path, tile_dict["sha256"].to_lower(), "the class image"
	)
	if typeof(cls_bytes) == TYPE_STRING:
		return cls_bytes
	return _decode_l8_png(
		cls_bytes,
		cls_path,
		cols,
		rws,
		tile_dict["pixels_sha256"].to_lower(),
		"class image",
		"surfaces.tiles[].pixels_sha256"
	)


func _load_tile_flow(
	folder: String, tile_dict: Dictionary, is_valley: bool, state: Dictionary
) -> Variant:
	var fcell := 2.0
	var fcols := roundi(tile_m / fcell)
	var frows := roundi(tile_m / fcell)
	var flow_codes := PackedByteArray()
	var flow_img: Image
	var flow_val: Variant = tile_dict.get("flow")
	if flow_val != null:
		var flow_dict: Dictionary = flow_val
		fcell = float(flow_dict["cell_m"])
		fcols = int(flow_dict["columns"])
		frows = int(flow_dict["rows"])
		var flow_path := folder.path_join(flow_dict["file"])
		var flow_bytes: Variant = _read_verified_file(
			flow_path, flow_dict["sha256"].to_lower(), "the flow image"
		)
		if typeof(flow_bytes) == TYPE_STRING:
			return flow_bytes
		var decoded: Variant = _decode_l8_png(
			flow_bytes,
			flow_path,
			fcols,
			frows,
			flow_dict["pixels_sha256"].to_lower(),
			"flow image",
			"surfaces.tiles[].flow.pixels_sha256"
		)
		if typeof(decoded) == TYPE_STRING:
			return decoded
		flow_codes = (decoded as Image).get_data()
		var rgb: Variant = _encode_flow_rgb(flow_codes, _flow_colours_table, flow_path, fcols)
		if typeof(rgb) == TYPE_STRING:
			return rgb
		flow_img = Image.create_from_data(fcols, frows, false, Image.FORMAT_RGB8, rgb)
	else:
		flow_img = _blank_flow_image(fcols, frows)
	var fkey := "fvalley_spec" if is_valley else "fouter_spec"
	var fspec := Vector3(fcell, fcols, frows)
	if (state[fkey] as Vector3).x < 0.0:
		state[fkey] = fspec
	elif state[fkey] != fspec:
		return "surfaces.tiles tier %s has mismatched flow dimensions" % [tile_dict["tier"]]
	return {"cell": fcell, "cols": fcols, "rows": frows, "codes": flow_codes, "image": flow_img}


func _append_tile_layer(
	tile_dict: Dictionary,
	info: Vector3i,
	is_valley: bool,
	cls_img: Image,
	flow_data: Dictionary,
	state: Dictionary
) -> String:
	var target: Array[Image] = state["valley"] if is_valley else state["outer"]
	var ftarget: Array[Image] = state["flow_valley"] if is_valley else state["flow_outer"]
	var layer := target.size()
	if layer >= MAX_ARRAY_LAYERS:
		return "surfaces.tiles tier %s exceeds %d layers" % [tile_dict["tier"], MAX_ARRAY_LAYERS]
	target.append(cls_img)
	ftarget.append(flow_data["image"])
	_tile_slots[info.z] = _tile_entries.size()
	(
		_tile_entries
		. append(
			{
				"x0": x0 + info.x * tile_m,
				"z0": z0 + info.y * tile_m,
				"cell_m": float(tile_dict["cell_m"]),
				"columns": int(tile_dict["columns"]),
				"rows": int(tile_dict["rows"]),
				"classes": cls_img.get_data(),
				"flow_cell_m": flow_data["cell"],
				"flow_columns": flow_data["cols"],
				"flow_rows": flow_data["rows"],
				"flow_codes": flow_data["codes"],
			}
		)
	)
	var index_bytes: PackedByteArray = state["index_bytes"]
	var off := 4 * info.z
	index_bytes[off] = layer & 0xFF
	index_bytes[off + 1] = (layer >> 8) & 0xFF
	index_bytes[off + 2] = TIER_VALLEY if is_valley else TIER_OUTER
	index_bytes[off + 3] = 255
	return ""


func _finalize_tiled_textures(state: Dictionary, total_count: int) -> String:
	var valley_imgs: Array[Image] = state["valley"]
	var outer_imgs: Array[Image] = state["outer"]
	valley_tile_count = valley_imgs.size()
	outer_tile_count = outer_imgs.size()
	tile_count = total_count
	valley_cell_m = (state["valley_spec"] as Vector3).x if valley_tile_count > 0 else 0.0
	outer_cell_m = (state["outer_spec"] as Vector3).x if outer_tile_count > 0 else 0.0
	cell_m = valley_cell_m if valley_tile_count > 0 else outer_cell_m
	columns = roundi(width_m / cell_m)
	rows = roundi(depth_m / cell_m)
	var fspec: Vector3 = state["fvalley_spec"] if valley_tile_count > 0 else state["fouter_spec"]
	flow_cell_m = fspec.x
	flow_columns = roundi(width_m / flow_cell_m)
	flow_rows = roundi(depth_m / flow_cell_m)

	valley_texture = _make_texture_array(valley_imgs, Image.FORMAT_L8, Color(0, 0, 0, 1))
	outer_texture = _make_texture_array(outer_imgs, Image.FORMAT_L8, Color(0, 0, 0, 1))
	var no_flow := Color(NO_FLOW[0] / 255.0, NO_FLOW[1] / 255.0, NO_FLOW[2] / 255.0, 1.0)
	flow_valley_texture = _make_texture_array(state["flow_valley"], Image.FORMAT_RGB8, no_flow)
	flow_outer_texture = _make_texture_array(state["flow_outer"], Image.FORMAT_RGB8, no_flow)
	var index_img := Image.create_from_data(
		tiles_e, tiles_n, false, Image.FORMAT_RGBA8, state["index_bytes"]
	)
	index_texture = ImageTexture.create_from_image(index_img)
	if (
		valley_texture == null
		or outer_texture == null
		or flow_valley_texture == null
		or flow_outer_texture == null
		or index_texture == null
	):
		return "the tiled surfaces could not be packed into textures"
	return ""


func _validate_tile_entry(entry: Variant) -> String:
	if typeof(entry) != TYPE_DICTIONARY:
		return "surfaces.tiles entries must be objects, found %s" % [entry]
	var problem := _check_keys_allowed(
		entry, TILE_REQUIRED_KEYS, TILE_OPTIONAL_KEYS, "surfaces.tiles[]"
	)
	if not problem.is_empty():
		return problem
	var tile_dict: Dictionary = entry
	problem = _validate_tile_geom(tile_dict)
	if not problem.is_empty():
		return problem
	return _validate_tile_files(tile_dict)


func _validate_tile_geom(tile_dict: Dictionary) -> String:
	if typeof(tile_dict["tile"]) != TYPE_STRING or not _is_valid_tile_id(tile_dict["tile"]):
		return "surfaces.tiles[].tile must be '<e>-<n>', found %s" % [tile_dict["tile"]]
	if (
		ManifestValue.differs(tile_dict["tier"], TIER_NAME_VALLEY)
		and ManifestValue.differs(tile_dict["tier"], TIER_NAME_OUTER)
	):
		return "surfaces.tiles[].tier must be valley or outer, found %s" % [tile_dict["tier"]]
	var cell: Variant = tile_dict["cell_m"]
	if not _is_number(cell) or float(cell) not in CELLS:
		return "surfaces.tiles[].cell_m must be 0.2, 0.5 or 1, found %s" % [cell]
	return _validate_tile_dims(tile_dict, float(cell))


func _validate_tile_dims(tile_dict: Dictionary, cell: float) -> String:
	for key in ["columns", "rows"]:
		var count: Variant = tile_dict[key]
		if not _is_number(count) or float(count) != floorf(count) or count < 1:
			return (
				"surfaces.tiles[].%s must be a whole number of at least 1, found %s" % [key, count]
			)
		if int(count) > MAX_TEXTURE:
			return (
				"surfaces.tiles[].%s (%d) exceeds %d px renderer limit"
				% [key, int(count), MAX_TEXTURE]
			)
	var fit_w := int(tile_dict["columns"]) * cell
	var fit_d := int(tile_dict["rows"]) * cell
	if absf(fit_w - tile_m) > BOX_TOLERANCE_M or absf(fit_d - tile_m) > BOX_TOLERANCE_M:
		return (
			"surfaces.tiles[] %s size (%s × %s m) does not match tile_m (%s m)"
			% [tile_dict["tile"], fit_w, fit_d, tile_m]
		)
	return ""


func _validate_tile_files(tile_dict: Dictionary) -> String:
	if not _is_plain_relative_path(tile_dict["file"]):
		return (
			"surfaces.tiles[].file must be a plain relative path in manifest's folder, found %s"
			% [tile_dict["file"]]
		)
	for key in ["sha256", "pixels_sha256"]:
		if not _is_digest(tile_dict[key]):
			return "surfaces.tiles[].%s must be 64 hex digits, found %s" % [key, tile_dict[key]]
	var flow_val: Variant = tile_dict.get("flow")
	if flow_val != null:
		var problem := _check_flow(flow_val, "surfaces.tiles[].flow")
		if not problem.is_empty():
			return problem
		var flow_dict: Dictionary = flow_val
		var fcell := float(flow_dict["cell_m"])
		var fw := int(flow_dict["columns"]) * fcell
		var fd := int(flow_dict["rows"]) * fcell
		if absf(fw - tile_m) > BOX_TOLERANCE_M or absf(fd - tile_m) > BOX_TOLERANCE_M:
			return (
				"surfaces.tiles[].flow %s size (%s × %s m) does not match tile_m (%s m)"
				% [tile_dict["tile"], fw, fd, tile_m]
			)
	return ""


static func _zero_rgba_bytes(pixels: int) -> PackedByteArray:
	return PhotoGrid._zero_rgba_bytes(pixels)


static func _read_verified_file(
	path: String, expected_sha256: String, label: String, hash_label := ""
) -> Variant:
	return PhotoGrid._read_verified_file(path, expected_sha256, label, SURFACES_COMMAND, hash_label)


static func _decode_l8_png(
	data: PackedByteArray,
	png_path: String,
	exp_cols: int,
	exp_rows: int,
	pixels_sha256: String,
	label: String,
	hash_label: String
) -> Variant:
	var rebuild := ReleaseBuild.file_hint(SURFACES_COMMAND)
	var image := Image.new()
	var decode_error := image.load_png_from_buffer(data)
	if decode_error != OK:
		return (
			"the %s %s cannot be decoded (%s)%s"
			% [label, png_path, error_string(decode_error), rebuild]
		)
	if image.get_format() != Image.FORMAT_L8 or image.get_size() != Vector2i(exp_cols, exp_rows):
		return (
			"the %s %s decodes to %d × %d pixels of image format %d, not %d × %d of L8 (%d)%s"
			% [
				label,
				png_path,
				image.get_width(),
				image.get_height(),
				image.get_format(),
				exp_cols,
				exp_rows,
				Image.FORMAT_L8,
				rebuild,
			]
		)
	var pixels := image.get_data()
	var decoded := _sha256(pixels)
	if decoded != pixels_sha256:
		return (
			"the %s %s decodes to bytes with SHA-256 %s, not %s %s%s"
			% [label, png_path, decoded, hash_label, pixels_sha256, rebuild]
		)
	return image


static func _encode_flow_rgb(
	pixels: PackedByteArray, colours: PackedByteArray, png_path: String, flow_cols: int
) -> Variant:
	var rebuild := ReleaseBuild.file_hint(SURFACES_COMMAND)
	var rgb := PackedByteArray()
	rgb.resize(3 * pixels.size())
	for i in pixels.size():
		var code := pixels[i]
		if code > FLOW_CODES:
			return (
				"the flow image %s holds the code %d at column %d, row %d, above %d%s"
				% [png_path, code, i % flow_cols, i / flow_cols, FLOW_CODES, rebuild]
			)
		rgb[3 * i] = colours[3 * code]
		rgb[3 * i + 1] = colours[3 * code + 1]
		rgb[3 * i + 2] = colours[3 * code + 2]
	return rgb


static func _blank_flow_image(cols: int, rws: int) -> Image:
	var rgb := PackedByteArray()
	rgb.resize(3 * cols * rws)
	for i in cols * rws:
		rgb[3 * i] = NO_FLOW[0]
		rgb[3 * i + 1] = NO_FLOW[1]
		rgb[3 * i + 2] = NO_FLOW[2]
	return Image.create_from_data(cols, rws, false, Image.FORMAT_RGB8, rgb)


static func _make_texture_array(
	images: Array[Image], fmt: Image.Format, dummy_color: Color
) -> Texture2DArray:
	var arr := Texture2DArray.new()
	if images.is_empty():
		var dummy := Image.create(1, 1, false, fmt)
		dummy.fill(dummy_color)
		var err := arr.create_from_images([dummy])
		return arr if err == OK else null
	var err := arr.create_from_images(images)
	return arr if err == OK else null


static func _flow_colours(world: WorldConfig) -> PackedByteArray:
	var colours := PackedByteArray([128, 128, 0])
	for k in range(1, FLOW_CODES + 1):
		var bearing := deg_to_rad((k - 1) * FLOW_STEP_DEG)
		var local := world.to_local(
			world.origin_e + sin(bearing), world.origin_n + cos(bearing), world.height_offset
		)
		var x: float = local.x
		var z: float = local.z
		var length := sqrt(x * x + z * z)
		colours.append(roundi(128.0 + 127.0 * x / length))
		colours.append(roundi(128.0 + 127.0 * z / length))
		colours.append(255)
	return colours


static func _is_valid_tile_id(tile_id: String) -> bool:
	return PhotoGrid._is_valid_tile_id(tile_id)


static func _parse_tile_id(tile_id: String) -> Vector2i:
	return PhotoGrid._parse_tile_id(tile_id)


static func _check_keys_allowed(
	dict: Dictionary, required: Array, optional: Array, label: String
) -> String:
	return PhotoGrid._check_keys_allowed(dict, required, optional, label)


static func _sha256(data: PackedByteArray) -> String:
	return PhotoGrid._sha256(data)


static func _sorted_keys(dictionary: Dictionary) -> Array:
	return PhotoGrid._sorted_keys(dictionary)


static func _has_exactly(dictionary: Dictionary, keys: Array) -> bool:
	return PhotoGrid._has_exactly(dictionary, keys)


static func _is_digest(value: Variant) -> bool:
	return PhotoGrid._is_digest(value)


static func _is_plain_relative_path(value: Variant) -> bool:
	return PhotoGrid._is_plain_relative_path(value)


static func _is_number(value: Variant) -> bool:
	return PhotoGrid._is_number(value)


static func _is_finite_number(value: Variant) -> bool:
	return PhotoGrid._is_finite_number(value)
