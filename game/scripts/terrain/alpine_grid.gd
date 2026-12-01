class_name AlpineGrid
extends RefCounted
## The manifest's alpine block: 10 m heights, 2 m colour, and 10 m far capture shadows,
## checked, decoded and placed in the world (docs/SPEC.md §8; CLAUDE.md Hard Rules 2 and 4;
## brief v0.7.0-06).
##
## Vertex (c, r) of the heights is the point of lv95_box at E = e_min + c * spacing_m and
## N = n_max - r * spacing_m: columns run west to east (+x), rows north to south (+z), with
## NaN strictly inside cut_box. Colour covers lv95_box; the far capture-shadow mask covers
## shadows_box (row 0 at its north edge), placed through the WorldConfig given.
##
## Every problem is refused with one push_error naming the manifest and a null result.

const FORMAT := "f32-le"
const DATASET := "swissaltiregio"
const COLOUR_FORMAT := "jpeg"
const COLOUR_DATASET := "swissimage_far"
const SHADOWS_FORMAT := "png-l8"
const DOWNLOAD_HEIGHTS_COMMAND := "python -m mattini download regio"
const DOWNLOAD_COLOUR_COMMAND := "python -m mattini download farphoto"
const STEP_COMMAND := "python -m mattini alpine"
const BOX_TOLERANCE_M := 0.001
const MAX_TEXTURE_SIDE := 16384
const HEX_DIGITS := "0123456789abcdefABCDEF"
const KEYS := [
	"area",
	"colour_cell_m",
	"colour_columns",
	"colour_file",
	"colour_format",
	"colour_pixels_sha256",
	"colour_rows",
	"colour_sha256",
	"colour_source",
	"columns",
	"cut_box",
	"file",
	"filled_fraction",
	"format",
	"lv95_box",
	"rows",
	"sha256",
	"shadows_box",
	"shadows_cell_m",
	"shadows_columns",
	"shadows_file",
	"shadows_format",
	"shadows_pixels_sha256",
	"shadows_rows",
	"shadows_sha256",
	"source",
	"spacing_m",
	"sun",
	"world_sha256",
]
const SOURCE_KEYS := ["attribution", "collection", "dataset", "edition", "entry_sha256"]
const COLOUR_SOURCE_KEYS := ["attribution", "collection", "dataset", "edition"]
const BOX_KEYS := ["e_max", "e_min", "n_max", "n_min"]
const SUN_KEYS := ["azimuth_grid_deg", "elevation_deg", "note"]

var area: String
var columns: int
var rows: int
var spacing_m: float
var x_min: float
var z_min: float
var heights: PackedFloat32Array
var lv95_box: Dictionary
var cut_box: Dictionary
var dataset: String
var edition: String
var attribution: String
var colour_cell_m: float
var colour_columns: int
var colour_rows: int
var filled_fraction: float
var colour_dataset: String
var colour_edition: String
var colour_attribution: String
var colour_texture: ImageTexture
var shadows_box: Dictionary
var shadows_cell_m: float
var shadows_columns: int
var shadows_rows: int
var shadows_x0: float
var shadows_z0: float
var shadows_width_m: float
var shadows_depth_m: float
var shadows_texture: ImageTexture


## Reads the alpine block of the manifest at [param path], its heights, colour JPEG, and far
## capture-shadow PNG, placed through [param world] (read from the same manifest). Returns null
## and calls push_error naming the path on every refusal.
static func from_manifest(path: String, world: WorldConfig) -> AlpineGrid:
	var grid := AlpineGrid.new()
	var problem := grid._read(path, world)
	if not problem.is_empty():
		push_error("AlpineGrid: %s: %s" % [path, problem])
		return null
	return grid


## Local rectangle of the far capture-shadow mask: (x0, z0, width_m, depth_m).
func shadows_rect() -> Vector4:
	return Vector4(shadows_x0, shadows_z0, shadows_width_m, shadows_depth_m)


## The height of the vertex at [param column], [param row]; NaN in the cut.
func height(column: int, row: int) -> float:
	return heights[row * columns + column]


## Local height of the drawn alpine surface under local ([param x], [param z]), or NaN outside
## bounds, inside cut_box, or in any square with a NaN corner.
func height_at(x: float, z: float) -> float:
	var east := (x - x_min) / spacing_m
	var south := (z - z_min) / spacing_m
	var inside := (
		east >= -SurroundingsGrid.LINE_TOLERANCE
		and east <= (columns - 1) + SurroundingsGrid.LINE_TOLERANCE
		and south >= -SurroundingsGrid.LINE_TOLERANCE
		and south <= (rows - 1) + SurroundingsGrid.LINE_TOLERANCE
	)
	if not inside:
		return NAN
	var column_first := clampi(floori(east - SurroundingsGrid.LINE_TOLERANCE), 0, columns - 2)
	var column_last := clampi(floori(east + SurroundingsGrid.LINE_TOLERANCE), 0, columns - 2)
	var row_first := clampi(floori(south - SurroundingsGrid.LINE_TOLERANCE), 0, rows - 2)
	var row_last := clampi(floori(south + SurroundingsGrid.LINE_TOLERANCE), 0, rows - 2)
	for row in range(row_first, row_last + 1):
		for column in range(column_first, column_last + 1):
			var found := _square_height(column, row, east - column, south - row)
			if not is_nan(found):
				return found
	return NAN


func _square_height(column: int, row: int, u: float, v: float) -> float:
	var at := row * columns + column
	var corners := [heights[at], heights[at + 1], heights[at + columns], heights[at + columns + 1]]
	for corner: float in corners:
		if is_nan(corner):
			return NAN
	var east := clampf(u, 0.0, 1.0)
	var south := clampf(v, 0.0, 1.0)
	var best := -INF
	var found := NAN
	for triangle: Array in SurroundingsGrid.SQUARE_TRIANGLES:
		var weights := _weights(east, south, triangle)
		var worst := minf(weights[0], minf(weights[1], weights[2]))
		if worst > best:
			best = worst
			found = (
				weights[0] * corners[triangle[0]]
				+ weights[1] * corners[triangle[1]]
				+ weights[2] * corners[triangle[2]]
			)
	return found


static func _weights(u: float, v: float, triangle: Array) -> Array:
	var x0 := float(triangle[0] & 1)
	var y0 := float(triangle[0] >> 1)
	var x1 := float(triangle[1] & 1)
	var y1 := float(triangle[1] >> 1)
	var x2 := float(triangle[2] & 1)
	var y2 := float(triangle[2] >> 1)
	var span := (y1 - y2) * (x0 - x2) + (x2 - x1) * (y0 - y2)
	var w0 := ((y1 - y2) * (u - x2) + (x2 - x1) * (v - y2)) / span
	var w1 := ((y2 - y0) * (u - x2) + (x0 - x2) * (v - y2)) / span
	return [w0, w1, 1.0 - w0 - w1]


func _read(path: String, world: WorldConfig) -> String:
	if world == null:
		return "no WorldConfig was given (read it with WorldConfig.from_manifest first)"
	var manifest: Variant = _load_manifest(path)
	if typeof(manifest) == TYPE_STRING:
		return manifest
	var problem := _check_built(manifest)
	if problem.is_empty():
		problem = _check_world(world, manifest.get("world"))
	if not problem.is_empty():
		return problem
	var block: Dictionary = manifest["alpine"]
	problem = _read_block(block)
	if problem.is_empty():
		problem = _read_colour_and_shadows_blocks(block)
	if problem.is_empty():
		_place(block, world)
		problem = _read_heights(path.get_base_dir(), block)
	if problem.is_empty():
		problem = _read_colour(path.get_base_dir(), block)
	if problem.is_empty():
		problem = _read_shadows(path.get_base_dir(), block)
	return problem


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


static func _check_built(manifest: Dictionary) -> String:
	var block: Variant = manifest.get("alpine")
	if block == null:
		return (
			"no alpine ring has been built: run %s and %s, then %s"
			% [DOWNLOAD_HEIGHTS_COMMAND, DOWNLOAD_COLOUR_COMMAND, STEP_COMMAND]
		)
	if typeof(block) != TYPE_DICTIONARY:
		return "alpine must be an object or null, found %s" % [block]
	if (
		typeof(block.get("world_sha256")) != TYPE_STRING
		or ManifestValue.differs(block["world_sha256"], manifest.get("world_sha256"))
	):
		return (
			(
				"the alpine ring was built for another world config (alpine.world_sha256 %s,"
				% [block.get("world_sha256")]
			)
			+ " the manifest's %s): run %s" % [manifest.get("world_sha256"), STEP_COMMAND]
		)
	return ""


func _check_world(world: WorldConfig, block: Variant) -> String:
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
			"the alpine ring needs the axes x=+e, y=+h, z=-n; this world maps east to %s," % [east]
			+ " north to %s and up to %s" % [north, up]
		)
	return ""


func _read_block(block: Dictionary) -> String:
	if not _has_exactly(block, KEYS):
		return "alpine must hold exactly the keys %s, found %s" % [KEYS, _sorted_keys(block)]
	var problem := _check_source(block["source"])
	for name: String in ["lv95_box", "cut_box", "shadows_box"]:
		if problem.is_empty():
			problem = _check_box(block, name)
	if problem.is_empty():
		problem = _check_heights_fields(block)
	if problem.is_empty():
		problem = _check_fit(block)
	if not problem.is_empty():
		return problem
	var source: Dictionary = block["source"]
	area = block["area"]
	spacing_m = float(block["spacing_m"])
	columns = int(block["columns"])
	rows = int(block["rows"])
	lv95_box = _copy_box(block["lv95_box"])
	cut_box = _copy_box(block["cut_box"])
	shadows_box = _copy_box(block["shadows_box"])
	dataset = source["dataset"]
	edition = source["edition"]
	attribution = source["attribution"]
	return ""


static func _copy_box(raw: Dictionary) -> Dictionary:
	var out := {}
	for key: String in BOX_KEYS:
		out[key] = float(raw[key])
	return out


static func _check_source(source: Variant) -> String:
	if typeof(source) != TYPE_DICTIONARY or not _has_exactly(source, SOURCE_KEYS):
		return "alpine.source must hold exactly the keys %s, found %s" % [SOURCE_KEYS, source]
	for key in ["attribution", "collection", "edition", "entry_sha256"]:
		if typeof(source[key]) != TYPE_STRING or source[key].is_empty():
			return "alpine.source.%s must be text, found %s" % [key, source[key]]
	if not _is_digest(source["entry_sha256"]):
		return (
			"alpine.source.entry_sha256 must be 64 hex digits, found %s" % [source["entry_sha256"]]
		)
	if ManifestValue.differs(source["dataset"], DATASET):
		return "alpine.source.dataset must be %s, found %s" % [DATASET, source["dataset"]]
	return ""


static func _check_box(block: Dictionary, name: String) -> String:
	var box: Variant = block[name]
	if typeof(box) != TYPE_DICTIONARY or not _has_exactly(box, BOX_KEYS):
		return "alpine.%s must hold exactly the keys %s, found %s" % [name, BOX_KEYS, box]
	for key in BOX_KEYS:
		if not _is_finite_number(box[key]):
			return "alpine.%s.%s must be a finite number, found %s" % [name, key, box[key]]
	if float(box["e_min"]) >= float(box["e_max"]) or float(box["n_min"]) >= float(box["n_max"]):
		return "alpine.%s %s must have min < max on both axes" % [name, box]
	return ""


static func _check_heights_fields(block: Dictionary) -> String:
	if typeof(block["area"]) != TYPE_STRING or block["area"].is_empty():
		return "alpine.area must be a name, found %s" % [block["area"]]
	if ManifestValue.differs(block["format"], FORMAT):
		return "alpine.format must be %s, found %s" % [FORMAT, block["format"]]
	var spacing: Variant = block["spacing_m"]
	if not _is_finite_number(spacing) or float(spacing) <= 0.0:
		return "alpine.spacing_m must be a positive finite number, found %s" % [spacing]
	for key in ["columns", "rows"]:
		var count: Variant = block[key]
		if not _is_number(count) or float(count) != floorf(count) or count < 2:
			return "alpine.%s must be a whole number of at least 2, found %s" % [key, count]
	if not _is_digest(block["sha256"]):
		return "alpine.sha256 must be 64 hex digits, found %s" % [block["sha256"]]
	var box: Dictionary = block["lv95_box"]
	var cut: Dictionary = block["cut_box"]
	if (
		float(cut["e_min"]) < float(box["e_min"])
		or float(cut["e_max"]) > float(box["e_max"])
		or float(cut["n_min"]) < float(box["n_min"])
		or float(cut["n_max"]) > float(box["n_max"])
	):
		return "alpine.cut_box %s does not lie inside lv95_box %s" % [cut, box]
	return ""


static func _check_fit(block: Dictionary) -> String:
	var box: Dictionary = block["lv95_box"]
	var s := float(block["spacing_m"])
	var fit_columns := (float(box["e_max"]) - float(box["e_min"])) / s + 1.0
	var fit_rows := (float(box["n_max"]) - float(box["n_min"])) / s + 1.0
	if fit_columns != float(block["columns"]):
		return (
			"alpine.columns %s does not fit lv95_box: east-west holds %s vertices at %s m"
			% [block["columns"], fit_columns, s]
		)
	if fit_rows != float(block["rows"]):
		return (
			"alpine.rows %s does not fit lv95_box: north-south holds %s vertices at %s m"
			% [block["rows"], fit_rows, s]
		)
	return ""


func _read_colour_and_shadows_blocks(block: Dictionary) -> String:
	var problem := _check_image_grid(block, "colour", COLOUR_FORMAT, "lv95_box")
	if problem.is_empty():
		problem = _check_colour_extra(block)
	if problem.is_empty():
		problem = _check_image_grid(block, "shadows", SHADOWS_FORMAT, "shadows_box")
	if problem.is_empty():
		problem = _check_sun(block["sun"])
	if not problem.is_empty():
		return problem
	var csource: Dictionary = block["colour_source"]
	colour_cell_m = float(block["colour_cell_m"])
	colour_columns = int(block["colour_columns"])
	colour_rows = int(block["colour_rows"])
	filled_fraction = float(block["filled_fraction"])
	colour_dataset = csource["dataset"]
	colour_edition = csource["edition"]
	colour_attribution = csource["attribution"]
	shadows_cell_m = float(block["shadows_cell_m"])
	shadows_columns = int(block["shadows_columns"])
	shadows_rows = int(block["shadows_rows"])
	return ""


static func _check_image_grid(
	block: Dictionary, prefix: String, expected_format: String, box_key: String
) -> String:
	var fmt_key := prefix + "_format"
	if ManifestValue.differs(block[fmt_key], expected_format):
		return "alpine.%s must be %s, found %s" % [fmt_key, expected_format, block[fmt_key]]
	var cell_key := prefix + "_cell_m"
	var cell: Variant = block[cell_key]
	if not _is_finite_number(cell) or float(cell) <= 0.0:
		return "alpine.%s must be a positive finite number, found %s" % [cell_key, cell]
	var box: Dictionary = block[box_key]
	for pair: Array in [
		[prefix + "_columns", "e_min", "e_max"], [prefix + "_rows", "n_min", "n_max"]
	]:
		var key: String = pair[0]
		var count: Variant = block[key]
		if not _is_number(count) or float(count) != floorf(count) or count < 1:
			return "alpine.%s must be a whole number of at least 1, found %s" % [key, count]
		var side := float(box[pair[2]]) - float(box[pair[1]])
		if absf(float(count) * float(cell) - side) > BOX_TOLERANCE_M:
			return (
				"alpine.%s (%s) at %s %s m does not fit %s side (%s m)"
				% [key, count, cell_key, cell, box_key, side]
			)
		if count > MAX_TEXTURE_SIDE:
			return "alpine.%s is %s, above %d" % [key, count, MAX_TEXTURE_SIDE]
	for suffix: String in ["_sha256", "_pixels_sha256"]:
		var dkey := prefix + suffix
		if not _is_digest(block[dkey]):
			return "alpine.%s must be 64 hex digits, found %s" % [dkey, block[dkey]]
	return ""


static func _check_colour_extra(block: Dictionary) -> String:
	var source: Variant = block["colour_source"]
	if typeof(source) != TYPE_DICTIONARY or not _has_exactly(source, COLOUR_SOURCE_KEYS):
		return (
			"alpine.colour_source must hold exactly the keys %s, found %s"
			% [COLOUR_SOURCE_KEYS, source]
		)
	for key in ["attribution", "collection", "edition"]:
		if typeof(source[key]) != TYPE_STRING or source[key].is_empty():
			return "alpine.colour_source.%s must be text, found %s" % [key, source[key]]
	if ManifestValue.differs(source["dataset"], COLOUR_DATASET):
		return (
			"alpine.colour_source.dataset must be %s, found %s"
			% [COLOUR_DATASET, source["dataset"]]
		)
	var fraction: Variant = block["filled_fraction"]
	if not _is_finite_number(fraction) or float(fraction) < 0.0 or float(fraction) > 1.0:
		return "alpine.filled_fraction must be a number from 0 to 1, found %s" % [fraction]
	return ""


static func _check_sun(sun: Variant) -> String:
	if typeof(sun) != TYPE_DICTIONARY or not _has_exactly(sun, SUN_KEYS):
		return "alpine.sun must hold exactly the keys %s, found %s" % [SUN_KEYS, sun]
	for key in ["azimuth_grid_deg", "elevation_deg"]:
		if not _is_finite_number(sun[key]):
			return "alpine.sun.%s must be a finite number, found %s" % [key, sun[key]]
	if typeof(sun["note"]) != TYPE_STRING:
		return "alpine.sun.note must be text, found %s" % [sun["note"]]
	return ""


func _place(block: Dictionary, world: WorldConfig) -> void:
	var box: Dictionary = block["lv95_box"]
	var north_west := world.to_local(box["e_min"], box["n_max"], world.height_offset)
	x_min = north_west.x
	z_min = north_west.z
	var sbox: Dictionary = block["shadows_box"]
	var snw := world.to_local(sbox["e_min"], sbox["n_max"], world.height_offset)
	shadows_x0 = snw.x
	shadows_z0 = snw.z
	shadows_width_m = shadows_columns * shadows_cell_m
	shadows_depth_m = shadows_rows * shadows_cell_m


func _read_verified_file(
	folder: String,
	block: Dictionary,
	file_key: String,
	sha_key: String,
	label: String,
	expected_size: int = -1
) -> Array:
	var file: Variant = block[file_key]
	if not _is_plain_relative_path(file):
		var msg := (
			"alpine.%s must be a plain relative path inside the manifest's folder, found %s"
			% [file_key, file]
		)
		return [PackedByteArray(), "", msg]
	var path := folder.path_join(file)
	var rebuild := ReleaseBuild.file_hint(STEP_COMMAND)
	if not FileAccess.file_exists(path):
		return [PackedByteArray(), "", "the %s %s is missing%s" % [label, path, rebuild]]
	var data := FileAccess.get_file_as_bytes(path)
	if expected_size >= 0 and data.size() != expected_size:
		var msg := (
			"the %s %s holds %d bytes, not %d%s"
			% [label, path, data.size(), expected_size, rebuild]
		)
		return [PackedByteArray(), "", msg]
	var found := _sha256(data)
	if found != block[sha_key].to_lower():
		var msg := (
			"the %s %s has SHA-256 %s, not alpine.%s %s%s"
			% [label, path, found, sha_key, block[sha_key], rebuild]
		)
		return [PackedByteArray(), "", msg]
	return [data, path, ""]


func _read_heights(folder: String, block: Dictionary) -> String:
	var result := _read_verified_file(
		folder, block, "file", "sha256", "heights file", columns * rows * 4
	)
	var err: String = result[2]
	if not err.is_empty():
		return err
	var data: PackedByteArray = result[0]
	heights = data.to_float32_array()
	return _check_cut(block["lv95_box"], result[1], ReleaseBuild.file_hint(STEP_COMMAND))


func _check_cut(box: Dictionary, heights_path: String, rebuild: String) -> String:
	var e_min := float(box["e_min"])
	var n_max := float(box["n_max"])
	var cut_e_min := float(cut_box["e_min"])
	var cut_e_max := float(cut_box["e_max"])
	var cut_n_min := float(cut_box["n_min"])
	var cut_n_max := float(cut_box["n_max"])
	var inside_columns := PackedByteArray()
	inside_columns.resize(columns)
	for c in columns:
		var e := e_min + c * spacing_m
		inside_columns[c] = 1 if e > cut_e_min and e < cut_e_max else 0
	for r in rows:
		var n := n_max - r * spacing_m
		var row_inside: bool = n > cut_n_min and n < cut_n_max
		var row_start := r * columns
		for c in columns:
			var in_cut: bool = row_inside and inside_columns[c] == 1
			var value := heights[row_start + c]
			if is_nan(value) == in_cut:
				continue
			var what := (
				"row %d, column %d is finite (%s), inside cut_box" % [r, c, value]
				if in_cut
				else "row %d, column %d is NaN, outside cut_box" % [r, c]
			)
			return (
				"the heights file %s must hold NaN strictly inside cut_box: %s%s"
				% [heights_path, what, rebuild]
			)
	return ""


func _read_colour(folder: String, block: Dictionary) -> String:
	var result := _read_verified_file(folder, block, "colour_file", "colour_sha256", "colour")
	var err: String = result[2]
	if not err.is_empty():
		return err
	var data: PackedByteArray = result[0]
	var colour_path: String = result[1]
	var rebuild := ReleaseBuild.file_hint(STEP_COMMAND)
	var image := Image.new()
	var decode_error := ERR_INVALID_DATA if data.is_empty() else image.load_jpg_from_buffer(data)
	if decode_error != OK:
		return (
			"the colour %s cannot be decoded (%s)%s"
			% [colour_path, error_string(decode_error), rebuild]
		)
	if (
		image.get_format() != Image.FORMAT_RGB8
		or image.get_size() != Vector2i(colour_columns, colour_rows)
	):
		return (
			"the colour %s decodes to %d x %d of format %d, not %d x %d RGB8%s"
			% [
				colour_path,
				image.get_width(),
				image.get_height(),
				image.get_format(),
				colour_columns,
				colour_rows,
				rebuild,
			]
		)
	image.generate_mipmaps()
	colour_texture = ImageTexture.create_from_image(image)
	if colour_texture == null:
		return "the colour %s could not be made into a texture" % colour_path
	return ""


func _read_shadows(folder: String, block: Dictionary) -> String:
	var result := _read_verified_file(
		folder, block, "shadows_file", "shadows_sha256", "shadows mask"
	)
	var err: String = result[2]
	if not err.is_empty():
		return err
	var data: PackedByteArray = result[0]
	var png_path: String = result[1]
	var rebuild := ReleaseBuild.file_hint(STEP_COMMAND)
	var image := Image.new()
	var decode_error := ERR_INVALID_DATA if data.is_empty() else image.load_png_from_buffer(data)
	if decode_error != OK:
		return (
			"the shadows mask %s cannot be decoded (%s)%s"
			% [png_path, error_string(decode_error), rebuild]
		)
	if (
		image.get_format() != Image.FORMAT_L8
		or image.get_size() != Vector2i(shadows_columns, shadows_rows)
	):
		return (
			"the shadows mask %s decodes to %d x %d of format %d, not %d x %d L8%s"
			% [
				png_path,
				image.get_width(),
				image.get_height(),
				image.get_format(),
				shadows_columns,
				shadows_rows,
				rebuild,
			]
		)
	var pixels := image.get_data()
	var decoded := _sha256(pixels)
	if decoded != block["shadows_pixels_sha256"].to_lower():
		return (
			"the shadows mask %s decodes to SHA-256 %s, not shadows_pixels_sha256 %s%s"
			% [png_path, decoded, block["shadows_pixels_sha256"], rebuild]
		)
	image.generate_mipmaps()
	shadows_texture = ImageTexture.create_from_image(image)
	if shadows_texture == null:
		return "the shadows mask %s could not be made into a texture" % png_path
	return ""


static func _sha256(data: PackedByteArray) -> String:
	var context := HashingContext.new()
	context.start(HashingContext.HASH_SHA256)
	if not data.is_empty():
		context.update(data)
	return context.finish().hex_encode()


static func _sorted_keys(dictionary: Dictionary) -> Array:
	var keys := dictionary.keys()
	keys.sort()
	return keys


static func _has_exactly(dictionary: Dictionary, keys: Array) -> bool:
	if dictionary.size() != keys.size():
		return false
	for key: String in keys:
		if not dictionary.has(key):
			return false
	return true


static func _is_digest(value: Variant) -> bool:
	if typeof(value) != TYPE_STRING or value.length() != 64:
		return false
	for character: String in value:
		if not HEX_DIGITS.contains(character):
			return false
	return true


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
