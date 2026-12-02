class_name CaptureShadowGrid
extends RefCounted
## The manifest's shadows block and its mask PNG(s), checked, decoded and placed in the world
## (docs/SPEC.md §13 row 41; CLAUDE.md Hard Rules 2 and 4; brief v0.5.0-03).
##
## The mask is the 0.5 m (valley) / 2.0 m (outer) L8 PNG of where the 2023 photo lay in shadow
## when it was flown (the pipeline's shadows step): 0 lit, 255 shadow. Texel (c, r) is the
## cell_m square whose north-west corner lies c·cell_m east and r·cell_m south of the box's
## north-west corner, as the photo's and the classes': columns run west to east (+x), rows
## north to south (+z), image row 0 is the north edge. The rectangle is placed through the
## WorldConfig it is given (to_local of the box's north-west corner), never by subtracting an
## origin here. Every problem is refused with one push_error naming the manifest and a null
## result, never a plausible grid.
##
## The PNG is 8-bit greyscale, which Godot decodes natively to L8; the decoded bytes are kept
## here for value_at (level 0, before any mipmap is made) and made into an ImageTexture
## (single-image) or Texture2DArray layers (tiled mode) with a full mip chain.

const FORMAT := "png-l8"
const TILED_FORMAT := "tiled-png-l8"
const CELL_M := 0.5
const TILED_CELLS := [0.5, 1.0, 2.0]
const DATASET := "swisssurface3d"
const DOWNLOAD_COMMAND := "python -m mattini download surface"
const SHADOWS_COMMAND := "python -m mattini shadows"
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
	"lv95_box",
	"pixels_sha256",
	"rows",
	"sha256",
	"source",
	"sun",
	"world_sha256",
]
const TILED_KEYS := [
	"area",
	"format",
	"lv95_box",
	"source",
	"sun",
	"tile_m",
	"tiles",
	"world_sha256",
]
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
const TILE_OPTIONAL_KEYS := ["lv95_box", "source"]
const BOX_KEYS := ["e_max", "e_min", "n_max", "n_min"]
const SOURCE_KEYS := ["attribution", "collection", "dataset", "editions", "entry_sha256"]
const SUN_KEYS := ["azimuth_grid_deg", "elevation_deg", "note"]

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
var editions: PackedStringArray
var attribution: String
## The mask as an L8 texture, columns × rows with a full mip chain; image row 0 is the north
## edge; level 0 is the decoded PNG.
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

## Level 0, row-major, rows from the north: byte r·columns + c is texel (c, r).
var _mask: PackedByteArray
var _tile_e_min := 0
var _tile_n_max := 0
var _tile_slots: PackedInt32Array
var _tile_entries: Array[Dictionary] = []


## Reads the shadows block of the manifest at [param path] and its PNG(s), placed through
## [param world], which must be read from the same manifest. Returns null and calls
## push_error naming the path on every problem.
static func from_manifest(path: String, world: WorldConfig) -> CaptureShadowGrid:
	var grid := CaptureShadowGrid.new()
	var problem := grid._read(path, world)
	if not problem.is_empty():
		push_error("CaptureShadowGrid: %s: %s" % [path, problem])
		return null
	return grid


## The mask's rectangle: (x0, z0, width_m, depth_m).
func rect() -> Vector4:
	return Vector4(x0, z0, width_m, depth_m)


## The tiled capture-shadow grid descriptor: (x0, z0, tile_m, 0.0).
func tile_grid_rect() -> Vector4:
	return Vector4(x0, z0, tile_m, 0.0)


## Shader parameters for terrain_photo.gdshader in tiled mode.
func shader_params() -> Dictionary:
	if not is_tiled:
		return {}
	return {
		"tiled_shadow_valley": valley_texture,
		"tiled_shadow_outer": outer_texture,
		"tiled_shadow_index": index_texture,
		"tiled_shadow_grid": tile_grid_rect(),
	}


## The byte (0 lit, 255 shadow) of the texel holding the local point ([param x], [param z]):
## column floor((x − x0) / cell_m), row floor((z − z0) / cell_m). The rectangle is half-open:
## its west and north edges are in, its east and south edges out. Outside it (or on an absent
## tile) the result is −1.
func value_at(x: float, z: float) -> int:
	if is_tiled:
		return _tiled_value_at(x, z)
	var column := floori((x - x0) / cell_m)
	var row := floori((z - z0) / cell_m)
	if column < 0 or row < 0 or column >= columns or row >= rows:
		return -1
	return _mask[row * columns + column]


func _tiled_value_at(x: float, z: float) -> int:
	var tx := floori((x - x0) / tile_m)
	var tz := floori((z - z0) / tile_m)
	if tx < 0 or tz < 0 or tx >= tiles_e or tz >= tiles_n:
		return -1
	var slot := _tile_slots[tz * tiles_e + tx]
	if slot < 0:
		return -1
	var entry: Dictionary = _tile_entries[slot]
	var tile_cell := float(entry["cell_m"])
	var cols := int(entry["columns"])
	var rws := int(entry["rows"])
	var col := clampi(floori((x - float(entry["x0"])) / tile_cell), 0, cols - 1)
	var row := clampi(floori((z - float(entry["z0"])) / tile_cell), 0, rws - 1)
	return (entry["mask"] as PackedByteArray)[row * cols + col]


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
		var shadows: Dictionary = manifest["shadows"]
		if shadows.has("tiles"):
			problem = _read_tiled(path.get_base_dir(), shadows, world)
		else:
			problem = _read_single(path.get_base_dir(), shadows, world)
	return problem


func _read_single(folder: String, shadows: Dictionary, world: WorldConfig) -> String:
	var problem := _read_block(shadows)
	if problem.is_empty():
		problem = _place(shadows["lv95_box"], world)
	if problem.is_empty():
		problem = _read_image(folder, shadows)
	return problem


func _read_tiled(folder: String, shadows: Dictionary, world: WorldConfig) -> String:
	var problem := _read_tiled_block(shadows)
	if problem.is_empty():
		problem = _place_tiled(shadows["lv95_box"], world)
	if problem.is_empty():
		problem = _read_tiled_images(folder, shadows["tiles"])
	return problem


static func _load_manifest(path: String) -> Variant:
	return PhotoGrid._load_manifest(path)


## The mask was built, and for this manifest's world config.
static func _check_built(manifest: Dictionary) -> String:
	var shadows: Variant = manifest.get("shadows")
	if shadows == null:
		return "no shadows have been built: run %s, then %s" % [DOWNLOAD_COMMAND, SHADOWS_COMMAND]
	if typeof(shadows) != TYPE_DICTIONARY:
		return "shadows must be an object or null, found %s" % [shadows]
	if (
		typeof(shadows.get("world_sha256")) != TYPE_STRING
		or ManifestValue.differs(shadows["world_sha256"], manifest.get("world_sha256"))
	):
		return (
			(
				"the shadows were built for another world config (shadows.world_sha256 %s,"
				% [shadows.get("world_sha256")]
			)
			+ " the manifest's %s): run %s" % [manifest.get("world_sha256"), SHADOWS_COMMAND]
		)
	return ""


func _check_world(world: WorldConfig, block: Variant) -> String:
	return PhotoGrid._check_world_axes(world, block, "the shadows")


## Checks the single-image block's own fields and fills area, cell_m, columns, rows, dataset,
## editions and attribution.
func _read_block(shadows: Dictionary) -> String:
	var problem := _check_labels(shadows)
	if problem.is_empty():
		problem = _check_size(shadows)
	if problem.is_empty():
		problem = _check_nested(shadows)
	if problem.is_empty():
		var source: Dictionary = shadows["source"]
		area = shadows["area"]
		cell_m = float(shadows["cell_m"])
		columns = int(shadows["columns"])
		rows = int(shadows["rows"])
		dataset = source["dataset"]
		editions = PackedStringArray(source["editions"])
		attribution = source["attribution"]
	return problem


func _read_tiled_block(shadows: Dictionary) -> String:
	var problem := _check_tiled_scalars(shadows)
	if problem.is_empty():
		problem = _check_source(shadows["source"])
	if problem.is_empty():
		problem = _check_sun(shadows["sun"])
	if problem.is_empty():
		problem = _check_box(shadows["lv95_box"], "shadows.lv95_box")
	if problem.is_empty():
		var tiles: Variant = shadows["tiles"]
		if typeof(tiles) != TYPE_ARRAY or tiles.is_empty():
			problem = "shadows.tiles must be a non-empty list of tile objects"
	if problem.is_empty():
		var source: Dictionary = shadows["source"]
		is_tiled = true
		area = shadows["area"]
		tile_m = float(shadows["tile_m"])
		dataset = source["dataset"]
		editions = PackedStringArray(source["editions"])
		attribution = source["attribution"]
	return problem


static func _check_tiled_scalars(shadows: Dictionary) -> String:
	if not _has_exactly(shadows, TILED_KEYS):
		return (
			"shadows must hold exactly the keys %s, found %s" % [TILED_KEYS, _sorted_keys(shadows)]
		)
	if typeof(shadows["area"]) != TYPE_STRING or shadows["area"].is_empty():
		return "shadows.area must be a name, found %s" % [shadows["area"]]
	if (
		ManifestValue.differs(shadows["format"], FORMAT)
		and ManifestValue.differs(shadows["format"], TILED_FORMAT)
	):
		return (
			"shadows.format must be %s or %s, found %s" % [FORMAT, TILED_FORMAT, shadows["format"]]
		)
	if not _is_finite_number(shadows["tile_m"]) or float(shadows["tile_m"]) <= 0.0:
		return "shadows.tile_m must be a positive number, found %s" % [shadows["tile_m"]]
	return ""


## The block's key set, its area and its format.
static func _check_labels(shadows: Dictionary) -> String:
	if not _has_exactly(shadows, KEYS):
		return "shadows must hold exactly the keys %s, found %s" % [KEYS, _sorted_keys(shadows)]
	if typeof(shadows["area"]) != TYPE_STRING or shadows["area"].is_empty():
		return "shadows.area must be a name, found %s" % [shadows["area"]]
	if ManifestValue.differs(shadows["format"], FORMAT):
		return "shadows.format must be %s, found %s" % [FORMAT, shadows["format"]]
	return ""


## The block's cell and its column and row counts.
static func _check_size(shadows: Dictionary) -> String:
	var cell: Variant = shadows["cell_m"]
	if ManifestValue.differs(cell, CELL_M):
		return "shadows.cell_m must be 0.5, found %s" % [cell]
	for key in ["columns", "rows"]:
		var count: Variant = shadows[key]
		if not _is_number(count) or float(count) != floorf(count) or count < 1:
			return "shadows.%s must be a whole number of at least 1, found %s" % [key, count]
	return ""


## The block's digests, source, sun and box.
static func _check_nested(shadows: Dictionary) -> String:
	for key in ["sha256", "pixels_sha256"]:
		var digest: Variant = shadows[key]
		if not _is_digest(digest):
			return "shadows.%s must be 64 hex digits, found %s" % [key, digest]
	var problem := _check_source(shadows["source"])
	if problem.is_empty():
		problem = _check_sun(shadows["sun"])
	if not problem.is_empty():
		return problem
	return _check_box(shadows["lv95_box"], "shadows.lv95_box")


static func _check_box(box: Variant, label: String) -> String:
	if typeof(box) != TYPE_DICTIONARY or not _has_exactly(box, BOX_KEYS):
		return "%s must hold exactly the keys %s, found %s" % [label, BOX_KEYS, box]
	for key in BOX_KEYS:
		if not _is_finite_number(box[key]):
			return "%s.%s must be a finite number, found %s" % [label, key, box[key]]
	return ""


static func _check_source(source: Variant) -> String:
	if typeof(source) != TYPE_DICTIONARY or not _has_exactly(source, SOURCE_KEYS):
		return "shadows.source must hold exactly the keys %s, found %s" % [SOURCE_KEYS, source]
	for key in ["attribution", "collection"]:
		if typeof(source[key]) != TYPE_STRING or source[key].is_empty():
			return "shadows.source.%s must be text, found %s" % [key, source[key]]
	if not _is_digest(source["entry_sha256"]):
		return (
			"shadows.source.entry_sha256 must be 64 hex digits, found %s" % [source["entry_sha256"]]
		)
	if ManifestValue.differs(source["dataset"], DATASET):
		return "shadows.source.dataset must be %s, found %s" % [DATASET, source["dataset"]]
	var list: Variant = source["editions"]
	if typeof(list) != TYPE_ARRAY or list.is_empty():
		return "shadows.source.editions must be a non-empty list of texts, found %s" % [list]
	for edition: Variant in list:
		if typeof(edition) != TYPE_STRING or edition.is_empty():
			return "shadows.source.editions must be a non-empty list of texts, found %s" % [list]
	return ""


static func _check_sun(sun: Variant) -> String:
	if typeof(sun) != TYPE_DICTIONARY or not _has_exactly(sun, SUN_KEYS):
		return "shadows.sun must hold exactly the keys %s, found %s" % [SUN_KEYS, sun]
	for key in ["azimuth_grid_deg", "elevation_deg"]:
		if not _is_finite_number(sun[key]):
			return "shadows.sun.%s must be a finite number, found %s" % [key, sun[key]]
	if typeof(sun["note"]) != TYPE_STRING:
		return "shadows.sun.note must be text, found %s" % [sun["note"]]
	return ""


## Places the grid through the world: column 0, row 0 at the box's north-west corner.
func _place(box: Dictionary, world: WorldConfig) -> String:
	var wide := float(box["e_max"]) - float(box["e_min"])
	var deep := float(box["n_max"]) - float(box["n_min"])
	var fit_width := columns * cell_m
	var fit_depth := rows * cell_m
	if absf(wide - fit_width) > BOX_TOLERANCE_M or absf(deep - fit_depth) > BOX_TOLERANCE_M:
		return (
			"shadows.columns and rows (%d × %d) at %s m (%s × %s m) do not fit lv95_box (%s × %s m)"
			% [columns, rows, cell_m, fit_width, fit_depth, wide, deep]
		)
	var north_west := world.to_local(box["e_min"], box["n_max"], world.height_offset)
	x0 = north_west.x
	z0 = north_west.z
	width_m = fit_width
	depth_m = fit_depth
	return ""


func _place_tiled(box: Dictionary, world: WorldConfig) -> String:
	var placed: Variant = PhotoGrid._compute_tiled_placement(box, world, tile_m, "shadows")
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


## Checks the PNG's path, presence and SHA-256, then decodes it into the mask.
func _read_image(folder: String, shadows: Dictionary) -> String:
	var file: Variant = shadows["file"]
	if not _is_plain_relative_path(file):
		return (
			"shadows.file must be a plain relative path inside the manifest's folder, found %s"
			% [file]
		)
	var png_path := folder.path_join(file)
	var data: Variant = _read_verified_file(
		png_path, shadows["sha256"].to_lower(), "shadows.sha256"
	)
	if typeof(data) == TYPE_STRING:
		return data
	return _make_texture(data, png_path, shadows["pixels_sha256"].to_lower())


func _make_texture(data: PackedByteArray, png_path: String, pixels_sha256: String) -> String:
	var decoded: Variant = _decode_l8_png(
		data, png_path, columns, rows, pixels_sha256, "shadows.pixels_sha256"
	)
	if typeof(decoded) == TYPE_STRING:
		return decoded
	var image: Image = decoded
	var pixels := image.get_data()
	image.generate_mipmaps()
	texture = ImageTexture.create_from_image(image)
	if texture == null:
		return "the mask image %s could not be made into a texture" % png_path
	_mask = pixels
	return ""


func _read_tiled_images(folder: String, tiles: Array) -> String:
	_tile_slots = PackedInt32Array()
	_tile_slots.resize(tiles_e * tiles_n)
	_tile_slots.fill(-1)
	_tile_entries.clear()
	var state := {
		"valley": [] as Array[Image],
		"outer": [] as Array[Image],
		"valley_spec": Vector3(-1.0, 0.0, 0.0),
		"outer_spec": Vector3(-1.0, 0.0, 0.0),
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
	var slot_info: Variant = _resolve_slot(tile_dict["tile"])
	if typeof(slot_info) == TYPE_STRING:
		return slot_info
	var info: Vector3i = slot_info
	var is_valley: bool = tile_dict["tier"] == TIER_NAME_VALLEY
	problem = _check_tier_spec(tile_dict, is_valley, state)
	if not problem.is_empty():
		return problem
	var png_path := folder.path_join(tile_dict["file"])
	var data: Variant = _read_verified_file(
		png_path, tile_dict["sha256"].to_lower(), "shadows.tiles[].sha256"
	)
	if typeof(data) == TYPE_STRING:
		return data
	var decoded: Variant = _decode_l8_png(
		data,
		png_path,
		int(tile_dict["columns"]),
		int(tile_dict["rows"]),
		tile_dict["pixels_sha256"].to_lower(),
		"shadows.tiles[].pixels_sha256"
	)
	if typeof(decoded) == TYPE_STRING:
		return decoded
	return _append_tile_layer(tile_dict, info, is_valley, decoded, state)


func _resolve_slot(tile_id: String) -> Variant:
	var coords := _parse_tile_id(tile_id)
	var col_tile := coords.x - _tile_e_min
	var row_tile := (_tile_n_max - 1) - coords.y
	if col_tile < 0 or row_tile < 0 or col_tile >= tiles_e or row_tile >= tiles_n:
		return "shadows.tiles entry %s lies outside lv95_box" % [tile_id]
	var slot_idx := row_tile * tiles_e + col_tile
	if _tile_slots[slot_idx] >= 0:
		return "shadows.tiles has duplicate tile %s" % [tile_id]
	return Vector3i(col_tile, row_tile, slot_idx)


func _check_tier_spec(tile_dict: Dictionary, is_valley: bool, state: Dictionary) -> String:
	var key := "valley_spec" if is_valley else "outer_spec"
	var expected := Vector3(
		float(tile_dict["cell_m"]), int(tile_dict["columns"]), int(tile_dict["rows"])
	)
	if (state[key] as Vector3).x < 0.0:
		state[key] = expected
		return ""
	if state[key] != expected:
		return "shadows.tiles tier %s has mismatched dimensions" % [tile_dict["tier"]]
	return ""


func _append_tile_layer(
	tile_dict: Dictionary, info: Vector3i, is_valley: bool, img: Image, state: Dictionary
) -> String:
	var level0 := img.get_data()
	img.generate_mipmaps()
	var target: Array[Image] = state["valley"] if is_valley else state["outer"]
	var layer := target.size()
	if layer >= MAX_ARRAY_LAYERS:
		return "shadows.tiles tier %s exceeds %d layers" % [tile_dict["tier"], MAX_ARRAY_LAYERS]
	target.append(img)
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
				"mask": level0,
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


func _finalize_tiled_textures(
	valley_imgs: Array[Image],
	outer_imgs: Array[Image],
	valley_spec: Vector3,
	outer_spec: Vector3,
	index_bytes: PackedByteArray,
	total_count: int
) -> String:
	valley_tile_count = valley_imgs.size()
	outer_tile_count = outer_imgs.size()
	tile_count = total_count
	valley_cell_m = valley_spec.x if valley_tile_count > 0 else 0.0
	outer_cell_m = outer_spec.x if outer_tile_count > 0 else 0.0
	cell_m = valley_cell_m if valley_tile_count > 0 else outer_cell_m
	columns = roundi(width_m / cell_m)
	rows = roundi(depth_m / cell_m)

	valley_texture = _make_texture_array(valley_imgs)
	if valley_texture == null:
		return "the valley shadow tiles could not be packed into a Texture2DArray"
	outer_texture = _make_texture_array(outer_imgs)
	if outer_texture == null:
		return "the outer shadow tiles could not be packed into a Texture2DArray"
	var index_img := Image.create_from_data(
		tiles_e, tiles_n, false, Image.FORMAT_RGBA8, index_bytes
	)
	index_texture = ImageTexture.create_from_image(index_img)
	if index_texture == null:
		return "the shadows tile index could not be made into a texture"
	return ""


func _validate_tile_entry(entry: Variant) -> String:
	if typeof(entry) != TYPE_DICTIONARY:
		return "shadows.tiles entries must be objects, found %s" % [entry]
	var problem := _check_keys_allowed(
		entry, TILE_REQUIRED_KEYS, TILE_OPTIONAL_KEYS, "shadows.tiles[]"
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
		return "shadows.tiles[].tile must be '<e>-<n>', found %s" % [tile_dict["tile"]]
	if (
		ManifestValue.differs(tile_dict["tier"], TIER_NAME_VALLEY)
		and ManifestValue.differs(tile_dict["tier"], TIER_NAME_OUTER)
	):
		return "shadows.tiles[].tier must be valley or outer, found %s" % [tile_dict["tier"]]
	var cell: Variant = tile_dict["cell_m"]
	if not _is_number(cell) or float(cell) not in TILED_CELLS:
		return "shadows.tiles[].cell_m must be 0.5, 1 or 2, found %s" % [cell]
	return _validate_tile_dims(tile_dict, float(cell))


func _validate_tile_dims(tile_dict: Dictionary, cell: float) -> String:
	for key in ["columns", "rows"]:
		var count: Variant = tile_dict[key]
		if not _is_number(count) or float(count) != floorf(count) or count < 1:
			return (
				"shadows.tiles[].%s must be a whole number of at least 1, found %s" % [key, count]
			)
		if int(count) > MAX_TEXTURE:
			return (
				"shadows.tiles[].%s (%d) exceeds %d px renderer limit"
				% [key, int(count), MAX_TEXTURE]
			)
	var fit_w := int(tile_dict["columns"]) * cell
	var fit_d := int(tile_dict["rows"]) * cell
	if absf(fit_w - tile_m) > BOX_TOLERANCE_M or absf(fit_d - tile_m) > BOX_TOLERANCE_M:
		return (
			"shadows.tiles[] %s size (%s × %s m) does not match tile_m (%s m)"
			% [tile_dict["tile"], fit_w, fit_d, tile_m]
		)
	return ""


static func _validate_tile_files(tile_dict: Dictionary) -> String:
	if not _is_plain_relative_path(tile_dict["file"]):
		return (
			"shadows.tiles[].file must be a plain relative path in manifest's folder, found %s"
			% [tile_dict["file"]]
		)
	for key in ["sha256", "pixels_sha256"]:
		if not _is_digest(tile_dict[key]):
			return "shadows.tiles[].%s must be 64 hex digits, found %s" % [key, tile_dict[key]]
	return ""


static func _zero_rgba_bytes(pixels: int) -> PackedByteArray:
	var bytes := PackedByteArray()
	bytes.resize(pixels * 4)
	bytes.fill(0)
	return bytes


static func _read_verified_file(
	path: String, expected_sha256: String, hash_label: String
) -> Variant:
	var rebuild := ReleaseBuild.file_hint(SHADOWS_COMMAND)
	if not FileAccess.file_exists(path):
		return "the mask image %s is missing%s" % [path, rebuild]
	var data := FileAccess.get_file_as_bytes(path)
	var found := _sha256(data)
	if found != expected_sha256:
		return (
			"the mask image %s has SHA-256 %s, not %s %s%s"
			% [path, found, hash_label, expected_sha256, rebuild]
		)
	return data


static func _decode_l8_png(
	data: PackedByteArray,
	png_path: String,
	exp_cols: int,
	exp_rows: int,
	pixels_sha256: String,
	hash_label: String
) -> Variant:
	var rebuild := ReleaseBuild.file_hint(SHADOWS_COMMAND)
	var image := Image.new()
	var decode_error := image.load_png_from_buffer(data)
	if decode_error != OK:
		return (
			"the mask image %s cannot be decoded (%s)%s"
			% [png_path, error_string(decode_error), rebuild]
		)
	if image.get_format() != Image.FORMAT_L8 or image.get_size() != Vector2i(exp_cols, exp_rows):
		return (
			"the mask image %s decodes to %d × %d pixels of image format %d, not %d × %d of L8 (%d)%s"
			% [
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
			"the mask image %s decodes to bytes with SHA-256 %s, not %s %s%s"
			% [png_path, decoded, hash_label, pixels_sha256, rebuild]
		)
	return image


static func _make_texture_array(images: Array[Image]) -> Texture2DArray:
	var arr := Texture2DArray.new()
	if images.is_empty():
		var dummy := Image.create(1, 1, true, Image.FORMAT_L8)
		dummy.fill(Color(0.0, 0.0, 0.0, 1.0))
		dummy.generate_mipmaps()
		var err := arr.create_from_images([dummy])
		return arr if err == OK else null
	var err := arr.create_from_images(images)
	return arr if err == OK else null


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
