class_name PhotoGrid
extends RefCounted
## The manifest's photo block and its JPEG(s), checked, decoded and placed in the world
## (docs/SPEC.md §8, the photo; CLAUDE.md Hard Rules 2 and 4).
##
## Texel (c, r) is the cell_m square whose north-west corner lies c·cell_m east and
## r·cell_m south of the box's north-west corner: columns run west to east (+x), rows north
## to south (+z), and image row 0 is the north edge. The rectangle is placed through the
## WorldConfig it is given (to_local of the box's north-west corner), never by subtracting
## an origin here; its size is columns·cell_m by rows·cell_m. The shader's uv is
## (world.xz − (x0, z0)) / (width_m, depth_m). Every problem is refused with one push_error
## naming the manifest and a null result, never a plausible photo.
##
## The JPEG is decoded and given mipmaps here, uncompressed: an exported build cannot
## compress an image at runtime (brain.md H21). A texture wider or taller than 16384 texels
## draws black under the Compatibility renderer with no error (H21); the village's 0.2 m
## photo is 10000 × 15000, and tiled municipality mode loads 1 km tiles (5000 × 5000 valley
## at 0.2 m, 1000 × 1000 outer at 1.0 m) into Texture2DArray layers with an RGBA8 index
## texture mapping (col_tile, row_tile) to (layer_lo, layer_hi, tier, 255).

const FORMAT := "jpeg"
const TILED_FORMAT := "tiled-jpeg"
const CELLS := [0.2, 0.5, 1.0]
const DATASET := "swissimage"
const DOWNLOAD_COMMAND := "python -m mattini download photo"
const PHOTO_COMMAND := "python -m mattini photo"
## How far columns × cell_m and rows × cell_m may be off the box's sides.
const BOX_TOLERANCE_M := 0.001
const MAX_TEXTURE := 16384
const MAX_ARRAY_LAYERS := 65535
const TIER_NONE := 0
const TIER_VALLEY := 1
const TIER_OUTER := 2
const TIER_NAME_VALLEY := "valley"
const TIER_NAME_OUTER := "outer"
const KEYS := [
	"area",
	"cell_m",
	"columns",
	"file",
	"format",
	"jpeg",
	"lv95_box",
	"pixels_sha256",
	"rows",
	"sha256",
	"source",
	"world_sha256",
]
const TILED_KEYS := ["area", "format", "lv95_box", "source", "tile_m", "tiles", "world_sha256"]
const TILED_OPTIONAL_KEYS := ["jpeg"]
const TILE_REQUIRED_KEYS := ["cell_m", "columns", "file", "rows", "sha256", "tier", "tile"]
const TILE_OPTIONAL_KEYS := ["lv95_box", "pixels_sha256", "source"]
const JPEG_KEYS := ["quality", "subsampling"]
const BOX_KEYS := ["e_max", "e_min", "n_max", "n_min"]
const SOURCE_KEYS := ["attribution", "collection", "dataset", "edition", "resolution_m", "tiles"]
const TILED_SOURCE_REQUIRED := ["attribution", "dataset", "edition"]
const TILED_SOURCE_OPTIONAL := ["collection", "datasets", "resolution_m", "sentinel2_l2a", "tiles"]

var area: String
var cell_m: float
var columns: int
var rows: int
## Local x and z of the north-west corner, and the extent along +x and +z in metres.
var x0: float
var z0: float
var width_m: float
var depth_m: float
var dataset: String
var edition: String
var attribution: String
## Single-image photo, RGB8, columns × rows, with mipmaps; image row 0 is the north edge.
var texture: ImageTexture
## Tiled mode fields (inactive when is_tiled is false).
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
var index_texture: ImageTexture

var _tile_e_min := 0
var _tile_n_max := 0


## Reads the photo block of the manifest at [param path] and its JPEG(s), placed through
## [param world], which must be read from the same manifest. Returns null and calls
## push_error naming the path on every problem.
static func from_manifest(path: String, world: WorldConfig) -> PhotoGrid:
	var grid := PhotoGrid.new()
	var problem := grid._read(path, world)
	if not problem.is_empty():
		push_error("PhotoGrid: %s: %s" % [path, problem])
		return null
	return grid


## The rectangle the shader's photo_rect takes: (x0, z0, width_m, depth_m).
func rect() -> Vector4:
	return Vector4(x0, z0, width_m, depth_m)


## The tiled photo grid descriptor: (x0, z0, tile_m, 0.0).
func tile_grid_rect() -> Vector4:
	return Vector4(x0, z0, tile_m, 0.0)


## Shader parameters for terrain_photo.gdshader and tree_conifer.gdshader in tiled mode.
func shader_params() -> Dictionary:
	if not is_tiled:
		return {}
	return {
		"tiled_enabled": true,
		"tiled_photo_valley": valley_texture,
		"tiled_photo_outer": outer_texture,
		"tiled_photo_index": index_texture,
		"tiled_photo_grid": tile_grid_rect(),
	}


## Reads and checks everything and fills this object; returns what is wrong, or "".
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
		var photo: Dictionary = manifest["photo"]
		if photo.has("tiles"):
			problem = _read_tiled(path.get_base_dir(), photo, world)
		else:
			problem = _read_single(path.get_base_dir(), photo, world)
	return problem


func _read_single(folder: String, photo: Dictionary, world: WorldConfig) -> String:
	var problem := _read_block(photo)
	if problem.is_empty():
		problem = _place(photo["lv95_box"], world)
	if problem.is_empty():
		problem = _read_image(folder, photo)
	return problem


func _read_tiled(folder: String, photo: Dictionary, world: WorldConfig) -> String:
	var problem := _read_tiled_block(photo)
	if problem.is_empty():
		problem = _place_tiled(photo["lv95_box"], world)
	if problem.is_empty():
		problem = _read_tiled_images(folder, photo["tiles"])
	return problem


## The manifest as a Dictionary, or what is wrong with it as a String.
static func _load_manifest(path: String) -> Variant:
	var text := FileAccess.get_file_as_string(path)
	if text.is_empty():
		var open_error := FileAccess.get_open_error()
		if open_error == OK:
			return "the manifest is empty"
		return "cannot read the manifest (%s)" % error_string(open_error)
	var json := JSON.new()
	if json.parse(text) != OK:
		return "not valid JSON, line %d: %s" % [json.get_error_line(), json.get_error_message()]
	if typeof(json.data) != TYPE_DICTIONARY:
		return "the manifest is not a JSON object"
	return json.data


## A photo was built, and for this manifest's world config.
static func _check_built(manifest: Dictionary) -> String:
	var photo: Variant = manifest.get("photo")
	if photo == null:
		return "no photo has been built: run %s, then %s" % [DOWNLOAD_COMMAND, PHOTO_COMMAND]
	if typeof(photo) != TYPE_DICTIONARY:
		return "photo must be an object or null, found %s" % [photo]
	if (
		typeof(photo.get("world_sha256")) != TYPE_STRING
		or ManifestValue.differs(photo["world_sha256"], manifest.get("world_sha256"))
	):
		return (
			(
				"the photo was built for another world config (photo.world_sha256 %s,"
				% [photo.get("world_sha256")]
			)
			+ " the manifest's %s): run %s" % [manifest.get("world_sha256"), PHOTO_COMMAND]
		)
	return ""


## The world given must be this manifest's own, with the owner's axes: the photo is defined
## for x = +e, y = +h, z = −n only (SPEC §8), so a rotated world is refused rather than
## mis-placed.
func _check_world(world: WorldConfig, block: Variant) -> String:
	return _check_world_axes(world, block, "the photo")


static func _check_world_axes(world: WorldConfig, block: Variant, label: String) -> String:
	if typeof(block) != TYPE_DICTIONARY or typeof(block.get("origin_lv95")) != TYPE_DICTIONARY:
		return "the manifest has no world block with an origin"
	var origin: Dictionary = block["origin_lv95"]
	if (
		ManifestValue.differs(origin.get("e"), world.origin_e)
		or ManifestValue.differs(origin.get("n"), world.origin_n)
	):
		return "the WorldConfig given was not read from this manifest (its origin differs)"
	if ManifestValue.differs(block.get("height_offset_m"), world.height_offset):
		return "the WorldConfig given was not read from this manifest (its height offset differs)"
	var e := world.origin_e
	var n := world.origin_n
	var h := world.height_offset
	var base := world.to_local(e, n, h)
	var east := world.to_local(e + 1.0, n, h) - base
	var north := world.to_local(e, n + 1.0, h) - base
	var up := world.to_local(e, n, h + 1.0) - base
	if east != Vector3.RIGHT or north != Vector3.FORWARD or up != Vector3.UP:
		return (
			"%s needs the axes x=+e, y=+h, z=-n; this world maps east to %s," % [label, east]
			+ " north to %s and up to %s" % [north, up]
		)
	return ""


## Checks the single-image block's own fields and fills area, cell_m, columns, rows, dataset,
## edition and attribution.
func _read_block(photo: Dictionary) -> String:
	if not _has_exactly(photo, KEYS):
		return "photo must hold exactly the keys %s, found %s" % [KEYS, _sorted_keys(photo)]
	if typeof(photo["area"]) != TYPE_STRING or photo["area"].is_empty():
		return "photo.area must be a name, found %s" % [photo["area"]]
	if ManifestValue.differs(photo["format"], FORMAT):
		return "photo.format must be %s, found %s" % [FORMAT, photo["format"]]
	var cell: Variant = photo["cell_m"]
	if not _is_number(cell) or float(cell) not in CELLS:
		return "photo.cell_m must be 0.2, 0.5 or 1, found %s" % [cell]
	var problem := _check_dimensions(photo)
	if problem.is_empty():
		problem = _check_nested(photo)
	if problem.is_empty():
		var source: Dictionary = photo["source"]
		area = photo["area"]
		cell_m = float(cell)
		columns = int(photo["columns"])
		rows = int(photo["rows"])
		dataset = source["dataset"]
		edition = source["edition"]
		attribution = source["attribution"]
	return problem


static func _check_dimensions(photo: Dictionary) -> String:
	for key in ["columns", "rows"]:
		var count: Variant = photo[key]
		# Godot's JSON reads every number as a float: a whole float is a count.
		if not _is_number(count) or float(count) != floorf(count) or count < 1:
			return "photo.%s must be a whole number of at least 1, found %s" % [key, count]
		if count > 16384:
			return "photo.%s (%s) exceeds the 16384 texel texture limit" % [key, count]
	return ""


## The block's JPEG description, source and box, and its two digests.
static func _check_nested(photo: Dictionary) -> String:
	if typeof(photo["jpeg"]) != TYPE_DICTIONARY or not _has_exactly(photo["jpeg"], JPEG_KEYS):
		return "photo.jpeg must hold exactly the keys %s, found %s" % [JPEG_KEYS, photo["jpeg"]]
	for key in ["sha256", "pixels_sha256"]:
		if not _is_digest(photo[key]):
			return "photo.%s must be 64 hex digits, found %s" % [key, photo[key]]
	var source: Variant = photo["source"]
	if typeof(source) != TYPE_DICTIONARY or not _has_exactly(source, SOURCE_KEYS):
		return "photo.source must hold exactly the keys %s, found %s" % [SOURCE_KEYS, source]
	for key in ["attribution", "collection", "edition"]:
		if typeof(source[key]) != TYPE_STRING or source[key].is_empty():
			return "photo.source.%s must be text, found %s" % [key, source[key]]
	if ManifestValue.differs(source["dataset"], DATASET):
		return "photo.source.dataset must be %s, found %s" % [DATASET, source["dataset"]]
	return _check_box(photo["lv95_box"], "photo.lv95_box")


## Checks a tiled photo block's fields and metadata.
func _read_tiled_block(photo: Dictionary) -> String:
	var problem := _check_tiled_scalars(photo)
	if problem.is_empty():
		problem = _check_tiled_source(photo["source"])
	if problem.is_empty():
		problem = _check_box(photo["lv95_box"], "photo.lv95_box")
	if problem.is_empty():
		var tiles: Variant = photo["tiles"]
		if typeof(tiles) != TYPE_ARRAY or tiles.is_empty():
			problem = "photo.tiles must be a non-empty list of tile objects"
	if problem.is_empty():
		var source: Dictionary = photo["source"]
		is_tiled = true
		area = photo["area"]
		tile_m = float(photo["tile_m"])
		dataset = source["dataset"]
		edition = source["edition"]
		attribution = source["attribution"]
	return problem


static func _check_tiled_scalars(photo: Dictionary) -> String:
	var problem := _check_keys_allowed(photo, TILED_KEYS, TILED_OPTIONAL_KEYS, "photo")
	if not problem.is_empty():
		return problem
	if typeof(photo["area"]) != TYPE_STRING or photo["area"].is_empty():
		return "photo.area must be a name, found %s" % [photo["area"]]
	if (
		ManifestValue.differs(photo["format"], FORMAT)
		and ManifestValue.differs(photo["format"], TILED_FORMAT)
	):
		return "photo.format must be %s or %s, found %s" % [FORMAT, TILED_FORMAT, photo["format"]]
	if not _is_finite_number(photo["tile_m"]) or float(photo["tile_m"]) <= 0.0:
		return "photo.tile_m must be a positive number, found %s" % [photo["tile_m"]]
	if photo.has("jpeg"):
		var jpeg: Variant = photo["jpeg"]
		if typeof(jpeg) != TYPE_DICTIONARY or not _has_exactly(jpeg, JPEG_KEYS):
			return "photo.jpeg must hold exactly the keys %s, found %s" % [JPEG_KEYS, jpeg]
	return ""


static func _check_tiled_source(source: Variant) -> String:
	if typeof(source) != TYPE_DICTIONARY:
		return "photo.source must be an object, found %s" % [source]
	var problem := _check_keys_allowed(
		source, TILED_SOURCE_REQUIRED, TILED_SOURCE_OPTIONAL, "photo.source"
	)
	if not problem.is_empty():
		return problem
	for key: String in TILED_SOURCE_REQUIRED:
		if typeof(source[key]) != TYPE_STRING or source[key].is_empty():
			return "photo.source.%s must be text, found %s" % [key, source[key]]
	return ""


static func _check_box(box: Variant, label: String) -> String:
	if typeof(box) != TYPE_DICTIONARY or not _has_exactly(box, BOX_KEYS):
		return "%s must hold exactly the keys %s, found %s" % [label, BOX_KEYS, box]
	for key in BOX_KEYS:
		if not _is_finite_number(box[key]):
			return "%s.%s must be a finite number, found %s" % [label, key, box[key]]
	return ""


## Places the single-image photo through the world: column 0, row 0 at the box's north-west
## corner. The box's sides must be columns × cell_m and rows × cell_m.
func _place(box: Dictionary, world: WorldConfig) -> String:
	var wide := float(box["e_max"]) - float(box["e_min"])
	var deep := float(box["n_max"]) - float(box["n_min"])
	var fit_width := columns * cell_m
	var fit_depth := rows * cell_m
	if absf(wide - fit_width) > BOX_TOLERANCE_M or absf(deep - fit_depth) > BOX_TOLERANCE_M:
		return (
			"photo.columns and rows (%d × %d) at %s m (%s × %s m) do not fit lv95_box (%s × %s m)"
			% [columns, rows, cell_m, fit_width, fit_depth, wide, deep]
		)
	var north_west := world.to_local(box["e_min"], box["n_max"], world.height_offset)
	x0 = north_west.x
	z0 = north_west.z
	width_m = fit_width
	depth_m = fit_depth
	return ""


## Places the tiled grid through the world: checks that lv95_box is a whole number of tile_m
## squares aligned to whole tile_m multiples.
func _place_tiled(box: Dictionary, world: WorldConfig) -> String:
	var placed: Variant = _compute_tiled_placement(box, world, tile_m, "photo")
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


static func _compute_tiled_placement(
	box: Dictionary, world: WorldConfig, step_m: float, label: String
) -> Variant:
	var e_min := float(box["e_min"])
	var e_max := float(box["e_max"])
	var n_min := float(box["n_min"])
	var n_max := float(box["n_max"])
	var wide := e_max - e_min
	var deep := n_max - n_min
	var count_e := roundi(wide / step_m)
	var count_n := roundi(deep / step_m)
	if (
		count_e < 1
		or count_n < 1
		or absf(wide - count_e * step_m) > BOX_TOLERANCE_M
		or absf(deep - count_n * step_m) > BOX_TOLERANCE_M
	):
		return (
			"%s.lv95_box (%s × %s m) must be whole multiples of tile_m (%s m)"
			% [label, wide, deep, step_m]
		)
	var e_idx_min := roundi(e_min / step_m)
	var n_idx_max := roundi(n_max / step_m)
	if (
		absf(e_min - e_idx_min * step_m) > BOX_TOLERANCE_M
		or absf(n_max - n_idx_max * step_m) > BOX_TOLERANCE_M
	):
		return (
			"%s.lv95_box origin (%s, %s) must align to tile_m (%s m)"
			% [label, e_min, n_max, step_m]
		)
	var north_west := world.to_local(e_min, n_max, world.height_offset)
	return {
		"tiles_e": count_e,
		"tiles_n": count_n,
		"e_idx_min": e_idx_min,
		"n_idx_max": n_idx_max,
		"x0": north_west.x,
		"z0": north_west.z,
		"width_m": count_e * step_m,
		"depth_m": count_n * step_m,
	}


## Checks the JPEG's path, presence and SHA-256, then decodes it into the texture.
func _read_image(folder: String, photo: Dictionary) -> String:
	var file: Variant = photo["file"]
	if not _is_plain_relative_path(file):
		return (
			"photo.file must be a plain relative path inside the manifest's folder, found %s"
			% [file]
		)
	var jpeg_path := folder.path_join(file)
	var bytes_or_err: Variant = _read_verified_file(
		jpeg_path, photo["sha256"].to_lower(), "the photo", PHOTO_COMMAND, "photo.sha256"
	)
	if typeof(bytes_or_err) == TYPE_STRING:
		return bytes_or_err
	return _make_texture(bytes_or_err, jpeg_path)


## Decodes the JPEG (its SHA-256 already checked), checks its size and format, and makes the
## texture with mipmaps.
func _make_texture(data: PackedByteArray, jpeg_path: String) -> String:
	var image: Variant = _decode_jpeg(data, jpeg_path, columns, rows)
	if typeof(image) == TYPE_STRING:
		return image
	image.generate_mipmaps()
	texture = ImageTexture.create_from_image(image)
	if texture == null:
		return "the photo %s could not be made into a texture" % jpeg_path
	return ""


## Reads and validates every tiled JPEG into valley/outer Texture2DArray layers plus the RGBA8
## index texture.
func _read_tiled_images(folder: String, tiles: Array) -> String:
	var state := {
		"valley": [] as Array[Image],
		"outer": [] as Array[Image],
		"valley_spec": Vector3(-1.0, 0.0, 0.0),
		"outer_spec": Vector3(-1.0, 0.0, 0.0),
		"seen": {},
		"index_bytes": _zero_rgba_bytes(tiles_e * tiles_n),
	}
	for entry: Variant in tiles:
		var problem := _load_one_tile(folder, entry, state)
		if not problem.is_empty():
			return problem
	return _finalize_tiled_textures(
		state["valley"],
		state["outer"],
		state["valley_spec"],
		state["outer_spec"],
		state["index_bytes"],
		tiles.size()
	)


func _load_one_tile(folder: String, entry: Variant, state: Dictionary) -> String:
	var problem := _validate_tile_entry(entry)
	if not problem.is_empty():
		return problem
	var tile_dict: Dictionary = entry
	var slot_or_err: Variant = _resolve_slot(tile_dict["tile"], state["seen"])
	if typeof(slot_or_err) == TYPE_STRING:
		return slot_or_err
	var slot: int = slot_or_err
	var is_valley: bool = tile_dict["tier"] == TIER_NAME_VALLEY
	problem = _check_tier_spec(tile_dict, is_valley, state)
	if not problem.is_empty():
		return problem
	var jpeg_path := folder.path_join(tile_dict["file"])
	var bytes_or_err: Variant = _read_verified_file(
		jpeg_path, tile_dict["sha256"].to_lower(), "the photo", PHOTO_COMMAND
	)
	if typeof(bytes_or_err) == TYPE_STRING:
		return bytes_or_err
	var decoded: Variant = _decode_jpeg(
		bytes_or_err, jpeg_path, int(tile_dict["columns"]), int(tile_dict["rows"])
	)
	if typeof(decoded) == TYPE_STRING:
		return decoded
	return _append_tile_layer(decoded, is_valley, tile_dict["tier"], slot, state)


func _resolve_slot(tile_id: String, seen: Dictionary) -> Variant:
	var coords := _parse_tile_id(tile_id)
	var col_tile := coords.x - _tile_e_min
	var row_tile := (_tile_n_max - 1) - coords.y
	if col_tile < 0 or row_tile < 0 or col_tile >= tiles_e or row_tile >= tiles_n:
		return "photo.tiles entry %s lies outside lv95_box" % [tile_id]
	var slot := row_tile * tiles_e + col_tile
	if seen.has(slot):
		return "photo.tiles has duplicate tile %s" % [tile_id]
	seen[slot] = true
	return slot


func _check_tier_spec(tile_dict: Dictionary, is_valley: bool, state: Dictionary) -> String:
	var key := "valley_spec" if is_valley else "outer_spec"
	var spec: Vector3 = state[key]
	var tile_cols := int(tile_dict["columns"])
	var tile_rows := int(tile_dict["rows"])
	var tile_cell := float(tile_dict["cell_m"])
	var expected := Vector3(tile_cell, tile_cols, tile_rows)
	if spec.x < 0.0:
		state[key] = expected
		return ""
	if spec != expected:
		return (
			"photo.tiles tier %s has mismatched dimensions (%d×%d at %s m vs %d×%d at %s m)"
			% [tile_dict["tier"], tile_cols, tile_rows, tile_cell, int(spec.y), int(spec.z), spec.x]
		)
	return ""


func _append_tile_layer(
	img: Image, is_valley: bool, tier_name: String, slot: int, state: Dictionary
) -> String:
	img.generate_mipmaps()
	var target: Array[Image] = state["valley"] if is_valley else state["outer"]
	var layer := target.size()
	if layer >= MAX_ARRAY_LAYERS:
		return "photo.tiles tier %s exceeds %d layers" % [tier_name, MAX_ARRAY_LAYERS]
	target.append(img)
	var index_bytes: PackedByteArray = state["index_bytes"]
	var off := 4 * slot
	index_bytes[off] = layer & 0xFF
	index_bytes[off + 1] = (layer >> 8) & 0xFF
	index_bytes[off + 2] = TIER_VALLEY if is_valley else TIER_OUTER
	index_bytes[off + 3] = 255
	return ""


func _finalize_tiled_textures(
	valley_images: Array[Image],
	outer_images: Array[Image],
	valley_spec: Vector3,
	outer_spec: Vector3,
	index_bytes: PackedByteArray,
	total_count: int
) -> String:
	valley_tile_count = valley_images.size()
	outer_tile_count = outer_images.size()
	tile_count = total_count
	valley_cell_m = valley_spec.x if valley_tile_count > 0 else 0.0
	outer_cell_m = outer_spec.x if outer_tile_count > 0 else 0.0
	cell_m = valley_cell_m if valley_tile_count > 0 else outer_cell_m
	columns = roundi(width_m / cell_m)
	rows = roundi(depth_m / cell_m)

	valley_texture = _make_texture_array(valley_images, Image.FORMAT_RGB8, true)
	if valley_texture == null:
		return "the valley photo tiles could not be packed into a Texture2DArray"
	outer_texture = _make_texture_array(outer_images, Image.FORMAT_RGB8, true)
	if outer_texture == null:
		return "the outer photo tiles could not be packed into a Texture2DArray"
	var index_img := Image.create_from_data(
		tiles_e, tiles_n, false, Image.FORMAT_RGBA8, index_bytes
	)
	index_texture = ImageTexture.create_from_image(index_img)
	if index_texture == null:
		return "the photo tile index could not be made into a texture"
	return ""


func _validate_tile_entry(entry: Variant) -> String:
	if typeof(entry) != TYPE_DICTIONARY:
		return "photo.tiles entries must be objects, found %s" % [entry]
	var problem := _check_keys_allowed(
		entry, TILE_REQUIRED_KEYS, TILE_OPTIONAL_KEYS, "photo.tiles[]"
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
		return "photo.tiles[].tile must be '<e>-<n>', found %s" % [tile_dict["tile"]]
	if (
		ManifestValue.differs(tile_dict["tier"], TIER_NAME_VALLEY)
		and ManifestValue.differs(tile_dict["tier"], TIER_NAME_OUTER)
	):
		return "photo.tiles[].tier must be valley or outer, found %s" % [tile_dict["tier"]]
	var cell: Variant = tile_dict["cell_m"]
	if not _is_number(cell) or float(cell) not in CELLS:
		return "photo.tiles[].cell_m must be 0.2, 0.5 or 1, found %s" % [cell]
	return _validate_tile_dims(tile_dict, float(cell))


func _validate_tile_dims(tile_dict: Dictionary, cell: float) -> String:
	for key in ["columns", "rows"]:
		var count: Variant = tile_dict[key]
		if not _is_number(count) or float(count) != floorf(count) or count < 1:
			return "photo.tiles[].%s must be a whole number of at least 1, found %s" % [key, count]
		if int(count) > MAX_TEXTURE:
			return (
				"photo.tiles[].%s (%d) exceeds %d px renderer limit"
				% [key, int(count), MAX_TEXTURE]
			)
	var fit_w := int(tile_dict["columns"]) * cell
	var fit_d := int(tile_dict["rows"]) * cell
	if absf(fit_w - tile_m) > BOX_TOLERANCE_M or absf(fit_d - tile_m) > BOX_TOLERANCE_M:
		return (
			"photo.tiles[] %s size (%s × %s m) does not match tile_m (%s m)"
			% [tile_dict["tile"], fit_w, fit_d, tile_m]
		)
	return ""


static func _validate_tile_files(tile_dict: Dictionary) -> String:
	if not _is_plain_relative_path(tile_dict["file"]):
		return (
			"photo.tiles[].file must be a plain relative path inside the manifest's folder, found %s"
			% [tile_dict["file"]]
		)
	if not _is_digest(tile_dict["sha256"]):
		return "photo.tiles[].sha256 must be 64 hex digits, found %s" % [tile_dict["sha256"]]
	if tile_dict.has("pixels_sha256") and not _is_digest(tile_dict["pixels_sha256"]):
		return (
			"photo.tiles[].pixels_sha256 must be 64 hex digits, found %s"
			% [tile_dict["pixels_sha256"]]
		)
	return ""


static func _zero_rgba_bytes(pixels: int) -> PackedByteArray:
	var bytes := PackedByteArray()
	bytes.resize(pixels * 4)
	bytes.fill(0)
	return bytes


static func _read_verified_file(
	path: String, expected_sha256: String, label: String, command: String, hash_label := ""
) -> Variant:
	var rebuild := ReleaseBuild.file_hint(command)
	if not FileAccess.file_exists(path):
		return "%s %s is missing%s" % [label, path, rebuild]
	var data := FileAccess.get_file_as_bytes(path)
	var found := _sha256(data)
	if found != expected_sha256:
		var expected_desc := (
			expected_sha256 if hash_label.is_empty() else "%s %s" % [hash_label, expected_sha256]
		)
		return "%s %s has SHA-256 %s, not %s%s" % [label, path, found, expected_desc, rebuild]
	return data


static func _decode_jpeg(
	data: PackedByteArray, jpeg_path: String, exp_cols: int, exp_rows: int
) -> Variant:
	var rebuild := ReleaseBuild.file_hint(PHOTO_COMMAND)
	var image := Image.new()
	var decode_error := image.load_jpg_from_buffer(data)
	if decode_error != OK:
		return (
			"the photo %s cannot be decoded (%s)%s"
			% [jpeg_path, error_string(decode_error), rebuild]
		)
	if image.get_format() != Image.FORMAT_RGB8 or image.get_size() != Vector2i(exp_cols, exp_rows):
		return (
			"the photo %s decodes to %d × %d pixels of image format %d, not %d × %d of RGB8 (%d)%s"
			% [
				jpeg_path,
				image.get_width(),
				image.get_height(),
				image.get_format(),
				exp_cols,
				exp_rows,
				Image.FORMAT_RGB8,
				rebuild,
			]
		)
	return image


static func _make_texture_array(
	images: Array[Image], fmt: Image.Format, with_mipmaps: bool
) -> Texture2DArray:
	var arr := Texture2DArray.new()
	if images.is_empty():
		var dummy := Image.create(1, 1, with_mipmaps, fmt)
		dummy.fill(Color(0.0, 0.0, 0.0, 1.0))
		if with_mipmaps:
			dummy.generate_mipmaps()
		var err := arr.create_from_images([dummy])
		return arr if err == OK else null
	var err := arr.create_from_images(images)
	return arr if err == OK else null


static func _is_valid_tile_id(tile_id: String) -> bool:
	var parts := tile_id.split("-")
	if parts.size() != 2:
		return false
	return parts[0].is_valid_int() and parts[1].is_valid_int()


static func _parse_tile_id(tile_id: String) -> Vector2i:
	var parts := tile_id.split("-")
	return Vector2i(parts[0].to_int(), parts[1].to_int())


static func _check_keys_allowed(
	dict: Dictionary, required: Array, optional: Array, label: String
) -> String:
	for req: String in required:
		if not dict.has(req):
			return "%s missing required key %s" % [label, req]
	for key: Variant in dict.keys():
		if key not in required and key not in optional:
			return "%s has unexpected key %s" % [label, key]
	return ""


static func _sha256(data: PackedByteArray) -> String:
	var context := HashingContext.new()
	context.start(HashingContext.HASH_SHA256)
	context.update(data)
	return context.finish().hex_encode()


static func _sorted_keys(dictionary: Dictionary) -> Array:
	var keys := dictionary.keys()
	keys.sort()
	return keys


static func _has_exactly(dictionary: Dictionary, keys: Array) -> bool:
	return _sorted_keys(dictionary) == keys


static func _is_digest(value: Variant) -> bool:
	return ManifestValue.is_sha256_hex(value)


## True for "a/b.jpg": no scheme, no drive, no backslash, no absolute path, no empty, "."
## or ".." part, so the file cannot lie outside the manifest's folder.
static func _is_plain_relative_path(value: Variant) -> bool:
	if typeof(value) != TYPE_STRING or value.is_empty():
		return false
	if value.is_absolute_path() or value.contains("\\") or value.contains(":"):
		return false
	for part in value.split("/"):
		if part.is_empty() or part == "." or part == "..":
			return false
	return true


static func _is_number(value: Variant) -> bool:
	return typeof(value) == TYPE_FLOAT or typeof(value) == TYPE_INT


static func _is_finite_number(value: Variant) -> bool:
	return _is_number(value) and is_finite(float(value))
