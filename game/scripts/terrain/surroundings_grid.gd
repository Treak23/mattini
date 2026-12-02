class_name SurroundingsGrid
extends RefCounted
## The manifest's surroundings block, its 50 m heights and its 10 m colour, checked, decoded
## and placed in the world (docs/SPEC.md §8; CLAUDE.md Hard Rules 2 and 4; brief v0.6.0-08).
##
## Vertex (c, r) of the heights is the point of lv95_box at E = e_min + c·spacing_m and
## N = n_max − r·spacing_m: columns run west to east (+x), rows north to south (+z). The file
## holds one local height (h − height_offset_m) per vertex, row-major, NaN at the vertices
## strictly inside cut_box (legacy rectangular cutout) or cut_tiles (per-1 km-tile cutout mask),
## where the near terrain is. The grid is placed through the WorldConfig it is given (to_local of
## the box's north-west corner), never by subtracting an origin here. The colour covers lv95_box
## itself: image row 0 is its north edge, and its columns × colour_cell_m and rows ×
## colour_cell_m are the box's sides.
##
## Every problem is refused with one push_error naming the manifest and a null result, never
## a plausible grid. The JPEG is decoded and given mipmaps here, uncompressed: an exported
## build cannot compress an image at runtime (brain.md H21). A texture wider or taller than
## 16384 texels draws black under the Compatibility renderer with no error (H21).
##
## The reader checks the heights only where they are NaN; it does not look at their values or
## at the colour's pixels, whose SHA-256s tie them to the pipeline's steps.

const FORMAT := "f32-le"
const DATASET := "swissaltiregio"
const COLOUR_FORMAT := "jpeg"
const COLOUR_DATASET := "swissimage_far"
const SHADOWS_FORMAT := "png-l8"
const SENTINEL_DATASET := "sentinel2_l2a"
const DOWNLOAD_HEIGHTS_COMMAND := "python -m mattini download regio"
const DOWNLOAD_COLOUR_COMMAND := "python -m mattini download farphoto"
const HEIGHTS_COMMAND := "python -m mattini surroundings"
const COLOUR_COMMAND := "python -m mattini farcolour"
## How far colour_columns × colour_cell_m and colour_rows × colour_cell_m may be off the box's
## sides.
const BOX_TOLERANCE_M := 0.001
## The widest and tallest texture the Compatibility renderer draws (brain.md H21).
const MAX_TEXTURE_SIDE := 16384
const TILE_M := 1000.0
const CUT_TILE_EPS_M := 1e-6
const HEX_DIGITS := "0123456789abcdefABCDEF"
const DECIMAL_DIGITS := "0123456789"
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
	"source",
	"spacing_m",
	"world_sha256",
]
const SHADOWS_KEYS := [
	"shadows_box",
	"shadows_cell_m",
	"shadows_columns",
	"shadows_file",
	"shadows_format",
	"shadows_pixels_sha256",
	"shadows_rows",
	"shadows_sha256",
]
const OPTIONAL_KEYS := ["cut_tiles", "sentinel_attribution", "sentinel_source", "sun"]
const SOURCE_KEYS := ["attribution", "collection", "dataset", "edition", "entry_sha256"]
const COLOUR_SOURCE_KEYS := ["attribution", "collection", "dataset", "edition"]
const BOX_KEYS := ["e_max", "e_min", "n_max", "n_min"]
const SUN_KEYS := ["azimuth_grid_deg", "elevation_deg", "note"]
## How every square of the heights is drawn: the one convention of SurroundingsLoader's mesh and
## of height_at, so that the surface the camera rests on is the surface that is drawn (brief
## v0.6.0-12). The corners of a square are numbered 0 the north-west one (a), 1 the north-east
## (b), 2 the south-west (c) and 3 the south-east (d); corner k lies (k & 1) columns east and
## (k >> 1) rows south of the north-west one. The square is the two triangles (a, b, c) and
## (b, d, c), so its diagonal runs from b to c; their front faces are clockwise seen from above
## (brain.md H16).
const SQUARE_TRIANGLES := [[0, 1, 2], [1, 3, 2]]
## How far, in squares, a point may lie off a grid line and still be on it: WorldConfig.to_local
## returns 32-bit Vector3, so boundary coordinates >= 16384 m under fractional origins differ
## from x_min + c · spacing_m by up to a few 1e-4 spacing units (shared with AlpineGrid).
const LINE_TOLERANCE := 5e-4

var area: String
var columns: int
var rows: int
var spacing_m: float
## Local x of column 0 and z of row 0: the box's north-west corner through the WorldConfig.
var x_min: float
var z_min: float
## Local heights (h − height_offset_m), row-major, rows north to south, NaN in the cut.
var heights: PackedFloat32Array
var lv95_box: Dictionary
## The area box the heights are cut around, LV95: {e_max, e_min, n_max, n_min}.
var cut_box: Dictionary
## Optional 1 km LV95 tile IDs ("<e_km>-<n_km>") cut out of the surroundings grid.
var cut_tiles: PackedStringArray
var dataset: String
var edition: String
var attribution: String
var colour_cell_m: float
var colour_columns: int
var colour_rows: int
## The share of the colour's pixels that are placeholders, 0 to 1 (the block's own word).
var filled_fraction: float
var colour_dataset: String
var colour_edition: String
var colour_attribution: String
## Optional Copernicus Sentinel-2 fill attribution metadata.
var sentinel_dataset: String
var sentinel_edition: String
var sentinel_attribution: String
## The colour, RGB8, colour_columns × colour_rows, with mipmaps; image row 0 is the north edge.
var colour_texture: ImageTexture
## Optional far capture-shadow mask (municipality 60 x 50 km surroundings).
var shadows_box: Dictionary
var shadows_cell_m: float
var shadows_columns: int
var shadows_rows: int
var shadows_x0: float
var shadows_z0: float
var shadows_width_m: float
var shadows_depth_m: float
var shadows_texture: ImageTexture

var _uses_cut_tiles := false
var _tile_e0_km := 0
var _tile_n0_km := 0
var _tile_cols := 0
var _tile_rows := 0
var _tile_x0 := 0.0
var _tile_z0 := 0.0
var _tile_mask := PackedByteArray()


## Reads the surroundings block of the manifest at [param path], its heights and its colour,
## placed through [param world], which must be read from the same manifest. Returns null and
## calls push_error naming the path on every problem.
static func from_manifest(path: String, world: WorldConfig) -> SurroundingsGrid:
	var grid := SurroundingsGrid.new()
	var problem := grid._read(path, world)
	if not problem.is_empty():
		push_error("SurroundingsGrid: %s: %s" % [path, problem])
		return null
	return grid


## Local rectangle of the optional far capture-shadow mask: (x0, z0, width_m, depth_m).
func shadows_rect() -> Vector4:
	if shadows_texture == null:
		return Vector4.ZERO
	return Vector4(shadows_x0, shadows_z0, shadows_width_m, shadows_depth_m)


## True when the grid carries an explicit per-1 km-tile cutout mask.
func has_cut_tiles() -> bool:
	return _uses_cut_tiles or not cut_tiles.is_empty()


## True when the local point ([param x], [param z]) lies inside any tile of [member cut_tiles].
func is_local_in_cut_tiles(x: float, z: float) -> bool:
	if cut_tiles.is_empty():
		return false
	if _tile_mask.is_empty() and not _ensure_local_tile_index():
		return false
	var tc := floori((x - _tile_x0) / TILE_M)
	var tr := floori((_tile_z0 - z) / TILE_M)
	if tc < 0 or tc >= _tile_cols or tr < 0 or tr >= _tile_rows:
		return false
	return _tile_mask[tr * _tile_cols + tc] == 1


## The height of the vertex at [param column], [param row]; NaN in the cut.
func height(column: int, row: int) -> float:
	return heights[row * columns + column]


## The local height of the surface the far terrain is drawn as under local ([param x],
## [param z]), or NaN where nothing is drawn there: outside the box, in the cut, and in a square
## with a NaN corner (SurroundingsLoader draws no triangle there). The square is found from
## x_min, z_min and spacing_m, which the reader took from the WorldConfig: no origin and no LV95
## number is used here (Hard Rule 4). The height is linear between the three corners of the
## triangle of SQUARE_TRIANGLES that holds the point. A point on the line between two squares
## belongs to either of them that is drawn, and the box's last row and column belong to the last
## square (brief v0.6.0-12: the free-fly camera's floor outside the area box).
func height_at(x: float, z: float) -> float:
	var east := (x - x_min) / spacing_m
	var south := (z - z_min) / spacing_m
	# Written so that a NaN, which compares false with everything, ends as NaN.
	var inside := east >= -LINE_TOLERANCE and east <= (columns - 1) + LINE_TOLERANCE
	inside = inside and south >= -LINE_TOLERANCE and south <= (rows - 1) + LINE_TOLERANCE
	if not inside:
		return NAN
	var column_first := clampi(floori(east - LINE_TOLERANCE), 0, columns - 2)
	var column_last := clampi(floori(east + LINE_TOLERANCE), 0, columns - 2)
	var row_first := clampi(floori(south - LINE_TOLERANCE), 0, rows - 2)
	var row_last := clampi(floori(south + LINE_TOLERANCE), 0, rows - 2)
	for row in range(row_first, row_last + 1):
		for column in range(column_first, column_last + 1):
			var found := _square_height(column, row, east - column, south - row)
			if not is_nan(found):
				return found
	return NAN


## The height at ([param u], [param v]) squares east and south of the north-west vertex of the
## square at [param column], [param row] (clamped to the square), or NaN when one of the square's
## four corners is NaN or its centre lies inside a cut-out tile.
func _square_height(column: int, row: int, u: float, v: float) -> float:
	if (
		not cut_tiles.is_empty()
		and is_local_in_cut_tiles(
			x_min + (column + 0.5) * spacing_m, z_min + (row + 0.5) * spacing_m
		)
	):
		return NAN
	var at := row * columns + column
	var corners := [heights[at], heights[at + 1], heights[at + columns], heights[at + columns + 1]]
	for corner: float in corners:
		if is_nan(corner):
			return NAN
	var east := clampf(u, 0.0, 1.0)
	var south := clampf(v, 0.0, 1.0)
	# The two triangles tile the square: the one the point is most inside of holds it (a point on
	# the diagonal is on both, and both give its height).
	var best := -INF
	var found := NAN
	for triangle: Array in SQUARE_TRIANGLES:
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


## The barycentric weights, three floats, of the point ([param u], [param v]) (squares east and
## south of the north-west corner) in the triangle of the square's corners numbered
## [param triangle] (SQUARE_TRIANGLES). All three are 0 or more where the point is on the triangle.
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
	if not problem.is_empty():
		return problem
	var block: Dictionary = manifest["surroundings"]
	problem = _read_block(block)
	if problem.is_empty():
		problem = _read_colour_block(block)
	if problem.is_empty() and block.has("shadows_box"):
		problem = _read_shadows_block(block)
	if problem.is_empty():
		_place(block, world)
		problem = _read_heights(path.get_base_dir(), block)
	if problem.is_empty():
		problem = _read_colour(path.get_base_dir(), block)
	if problem.is_empty() and block.has("shadows_box"):
		problem = _read_shadows(path.get_base_dir(), block)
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


## Surroundings were built, and for this manifest's world config.
static func _check_built(manifest: Dictionary) -> String:
	var block: Variant = manifest.get("surroundings")
	if block == null:
		return (
			"no surroundings have been built: run %s and %s, then %s and %s"
			% [DOWNLOAD_HEIGHTS_COMMAND, DOWNLOAD_COLOUR_COMMAND, HEIGHTS_COMMAND, COLOUR_COMMAND]
		)
	if typeof(block) != TYPE_DICTIONARY:
		return "surroundings must be an object or null, found %s" % [block]
	if (
		typeof(block.get("world_sha256")) != TYPE_STRING
		or ManifestValue.differs(block["world_sha256"], manifest.get("world_sha256"))
	):
		return (
			(
				"the surroundings were built for another world config (surroundings.world_sha256 %s,"
				% [block.get("world_sha256")]
			)
			+ " the manifest's %s): run %s" % [manifest.get("world_sha256"), HEIGHTS_COMMAND]
		)
	return ""


## The world given must be this manifest's own, with the owner's axes: the grid is defined for
## x = +e, y = +h, z = −n only (SPEC §8), so a rotated world is refused rather than mis-placed.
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
			"the surroundings need the axes x=+e, y=+h, z=-n; this world maps east to %s," % [east]
			+ " north to %s and up to %s" % [north, up]
		)
	return ""


## Validates the block's key set: legacy KEYS (cut_box optional when cut_tiles is given) plus
## allowed OPTIONAL_KEYS, and all-or-none for SHADOWS_KEYS.
static func _check_block_keys(block: Dictionary) -> String:
	var keys_ok := block.has("cut_box") or block.has("cut_tiles")
	for key in block:
		keys_ok = keys_ok and (KEYS.has(key) or OPTIONAL_KEYS.has(key) or SHADOWS_KEYS.has(key))
	for key: String in KEYS:
		keys_ok = keys_ok and (key == "cut_box" or block.has(key))
	if not keys_ok:
		return "surroundings must hold exactly the keys %s, found %s" % [KEYS, _sorted_keys(block)]
	var shadow_count := 0
	for key: String in SHADOWS_KEYS:
		if block.has(key):
			shadow_count += 1
	if shadow_count > 0 and shadow_count < SHADOWS_KEYS.size():
		var smsg := "surroundings shadow fields must hold all of %s, found %s"
		return smsg % [SHADOWS_KEYS, _sorted_keys(block)]
	return ""


## Checks the block's heights fields and fills area, spacing_m, columns, rows, lv95_box,
## cut_box, cut_tiles, dataset, edition and attribution.
func _read_block(block: Dictionary) -> String:
	var problem := _check_block_keys(block)
	if problem.is_empty():
		var src_keys := ["attribution", "collection", "edition", "entry_sha256"]
		problem = _check_source_dict(block["source"], "source", SOURCE_KEYS, src_keys, DATASET)
	if problem.is_empty():
		problem = _check_box(block, "lv95_box")
	if problem.is_empty() and block.has("cut_box"):
		problem = _check_box(block, "cut_box")
	if problem.is_empty():
		problem = _check_heights_fields(block)
	var parsed_tiles := []
	if problem.is_empty() and block.has("cut_tiles"):
		var checked := _check_cut_tiles(block["cut_tiles"], block["lv95_box"])
		problem = checked[1]
		parsed_tiles = checked[0]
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
	_uses_cut_tiles = block.has("cut_tiles")
	if _uses_cut_tiles:
		cut_tiles = PackedStringArray(block["cut_tiles"])
		_build_tile_mask(parsed_tiles)
		cut_box = (
			_copy_box(block["cut_box"]) if block.has("cut_box") else _tiles_bounding_box(lv95_box)
		)
	else:
		cut_tiles = PackedStringArray()
		_tile_mask = PackedByteArray()
		cut_box = _copy_box(block["cut_box"])
	dataset = source["dataset"]
	edition = source["edition"]
	attribution = source["attribution"]
	return ""


static func _copy_box(raw: Dictionary) -> Dictionary:
	var out := {}
	for key: String in BOX_KEYS:
		out[key] = float(raw[key])
	return out


func _tiles_bounding_box(box: Dictionary) -> Dictionary:
	if _tile_mask.is_empty():
		var e0 := float(box["e_min"])
		var n0 := float(box["n_min"])
		return {"e_min": e0, "e_max": e0, "n_min": n0, "n_max": n0}
	return {
		"e_min": float(_tile_e0_km) * TILE_M,
		"e_max": float(_tile_e0_km + _tile_cols) * TILE_M,
		"n_min": float(_tile_n0_km) * TILE_M,
		"n_max": float(_tile_n0_km + _tile_rows) * TILE_M,
	}


func _build_tile_mask(parsed_tiles: Array) -> void:
	if parsed_tiles.is_empty():
		_tile_cols = 0
		_tile_rows = 0
		_tile_mask = PackedByteArray()
		return
	var e0: int = parsed_tiles[0].x
	var e1 := e0
	var n0: int = parsed_tiles[0].y
	var n1 := n0
	for coords: Vector2i in parsed_tiles:
		e0 = mini(e0, coords.x)
		e1 = maxi(e1, coords.x)
		n0 = mini(n0, coords.y)
		n1 = maxi(n1, coords.y)
	_tile_e0_km = e0
	_tile_n0_km = n0
	_tile_cols = e1 - e0 + 1
	_tile_rows = n1 - n0 + 1
	_tile_mask = PackedByteArray()
	_tile_mask.resize(_tile_cols * _tile_rows)
	for coords: Vector2i in parsed_tiles:
		_tile_mask[(coords.y - n0) * _tile_cols + (coords.x - e0)] = 1


func _ensure_local_tile_index() -> bool:
	if cut_tiles.is_empty() or lv95_box.is_empty():
		return false
	var parsed := []
	for tile: String in cut_tiles:
		var coords := _parse_tile_id(tile)
		if coords.x < 0:
			return false
		parsed.append(coords)
	_build_tile_mask(parsed)
	_tile_x0 = x_min + (_tile_e0_km * TILE_M - float(lv95_box["e_min"]))
	_tile_z0 = z_min + (float(lv95_box["n_max"]) - _tile_n0_km * TILE_M)
	return true


func _tile_is_cut(e_km: int, n_km: int) -> bool:
	var tc := e_km - _tile_e0_km
	var tr := n_km - _tile_n0_km
	if tc < 0 or tc >= _tile_cols or tr < 0 or tr >= _tile_rows:
		return false
	return _tile_mask[tr * _tile_cols + tc] == 1


## Parses "<e_km>-<n_km>" into Vector2i(e_km, n_km), or Vector2i(-1, -1) if malformed.
static func _parse_tile_id(value: Variant) -> Vector2i:
	if typeof(value) != TYPE_STRING:
		return Vector2i(-1, -1)
	var parts := (value as String).split("-")
	if parts.size() != 2 or parts[0].is_empty() or parts[1].is_empty():
		return Vector2i(-1, -1)
	for part in parts:
		for ch in part:
			if not DECIMAL_DIGITS.contains(ch):
				return Vector2i(-1, -1)
	return Vector2i(int(parts[0]), int(parts[1]))


## Validates cut_tiles is an array of unique "<e_km>-<n_km>" ids inside lv95_box.
static func _check_cut_tiles(raw: Variant, box: Dictionary) -> Array:
	if typeof(raw) != TYPE_ARRAY:
		return [[], "surroundings.cut_tiles must be a list of '<e>-<n>' tile ids, found %s" % [raw]]
	var e_min := float(box["e_min"])
	var e_max := float(box["e_max"])
	var n_min := float(box["n_min"])
	var n_max := float(box["n_max"])
	var parsed := []
	var seen := {}
	for entry: Variant in raw:
		var coords := _parse_tile_id(entry)
		if coords.x < 0:
			return [[], "surroundings.cut_tiles contains invalid tile id %s" % [entry]]
		if seen.has(coords):
			return [[], "surroundings.cut_tiles repeats tile %s" % [entry]]
		seen[coords] = true
		var te0 := float(coords.x) * TILE_M
		var tn0 := float(coords.y) * TILE_M
		if te0 < e_min or te0 + TILE_M > e_max or tn0 < n_min or tn0 + TILE_M > n_max:
			return [
				[], "surroundings.cut_tiles tile %s does not lie inside lv95_box %s" % [entry, box]
			]
		parsed.append(coords)
	return [parsed, ""]


## Checks a source dictionary with [param keys] and expected [param expected_dataset].
static func _check_source_dict(
	source: Variant, field: String, keys: Array, text_keys: Array, expected_dataset: String
) -> String:
	if typeof(source) != TYPE_DICTIONARY or not _has_exactly(source, keys):
		return "surroundings.%s must hold exactly the keys %s, found %s" % [field, keys, source]
	for key: String in text_keys:
		if typeof(source[key]) != TYPE_STRING or source[key].is_empty():
			return "surroundings.%s.%s must be text, found %s" % [field, key, source[key]]
	if ManifestValue.differs(source["dataset"], expected_dataset):
		var msg := "surroundings.%s.dataset must be %s, found %s"
		return msg % [field, expected_dataset, source["dataset"]]
	return ""


## [param name] (lv95_box, cut_box, or shadows_box): exactly four finite numbers.
static func _check_box(block: Dictionary, name: String) -> String:
	var box: Variant = block[name]
	if typeof(box) != TYPE_DICTIONARY or not _has_exactly(box, BOX_KEYS):
		return "surroundings.%s must hold exactly the keys %s, found %s" % [name, BOX_KEYS, box]
	for key in BOX_KEYS:
		if not _is_number(box[key]) or not is_finite(float(box[key])):
			return "surroundings.%s.%s must be a finite number, found %s" % [name, key, box[key]]
	return ""


## The area, the format, the spacing, the counts, the digest, and the cut inside the box.
static func _check_heights_fields(block: Dictionary) -> String:
	if typeof(block["area"]) != TYPE_STRING or block["area"].is_empty():
		return "surroundings.area must be a name, found %s" % [block["area"]]
	if ManifestValue.differs(block["format"], FORMAT):
		return "surroundings.format must be %s, found %s" % [FORMAT, block["format"]]
	var spacing: Variant = block["spacing_m"]
	if not _is_number(spacing) or not is_finite(float(spacing)) or float(spacing) <= 0.0:
		return "surroundings.spacing_m must be a positive finite number, found %s" % [spacing]
	for key in ["columns", "rows"]:
		var count: Variant = block[key]
		# Godot's JSON reads every number as a float: a whole float is a count.
		if not _is_number(count) or float(count) != floorf(count) or count < 2:
			return "surroundings.%s must be a whole number of at least 2, found %s" % [key, count]
	if not _is_digest(block["sha256"]):
		return "surroundings.sha256 must be 64 hex digits, found %s" % [block["sha256"]]
	if block.has("cut_box"):
		var box: Dictionary = block["lv95_box"]
		var cut: Dictionary = block["cut_box"]
		if (
			float(cut["e_min"]) < float(box["e_min"])
			or float(cut["e_max"]) > float(box["e_max"])
			or float(cut["n_min"]) < float(box["n_min"])
			or float(cut["n_max"]) > float(box["n_max"])
		):
			return "surroundings.cut_box %s does not lie inside lv95_box %s" % [cut, box]
	return ""


## columns and rows are the vertices of lv95_box at spacing_m: (e_max − e_min) / s + 1 and
## (n_max − n_min) / s + 1, in 64 bits.
static func _check_fit(block: Dictionary) -> String:
	var box: Dictionary = block["lv95_box"]
	var s := float(block["spacing_m"])
	var fit_columns := (float(box["e_max"]) - float(box["e_min"])) / s + 1.0
	var fit_rows := (float(box["n_max"]) - float(box["n_min"])) / s + 1.0
	if fit_columns != float(block["columns"]):
		return (
			"surroundings.columns %s does not fit lv95_box: its east-west side holds %s vertices at %s m"
			% [block["columns"], fit_columns, s]
		)
	if fit_rows != float(block["rows"]):
		return (
			"surroundings.rows %s does not fit lv95_box: its north-south side holds %s vertices at %s m"
			% [block["rows"], fit_rows, s]
		)
	return ""


## Validates a raster grid block (colour or shadows): format, cell_m, dimensions fitting box_key
## within BOX_TOLERANCE_M and <= MAX_TEXTURE_SIDE, and both SHA-256 digests.
static func _check_raster_grid(
	block: Dictionary, prefix: String, expected_format: String, box_key: String
) -> String:
	var fmt_key := prefix + "_format"
	if ManifestValue.differs(block[fmt_key], expected_format):
		return "surroundings.%s must be %s, found %s" % [fmt_key, expected_format, block[fmt_key]]
	var cell_key := prefix + "_cell_m"
	var cell: Variant = block[cell_key]
	if not _is_number(cell) or not is_finite(float(cell)) or float(cell) <= 0.0:
		return "surroundings.%s must be a positive finite number, found %s" % [cell_key, cell]
	var box: Dictionary = block[box_key]
	for pair: Array in [
		[prefix + "_columns", "e_min", "e_max"], [prefix + "_rows", "n_min", "n_max"]
	]:
		var key: String = pair[0]
		var count: Variant = block[key]
		if not _is_number(count) or float(count) != floorf(count) or count < 1:
			return "surroundings.%s must be a whole number of at least 1, found %s" % [key, count]
		var side := float(box[pair[2]]) - float(box[pair[1]])
		if absf(float(count) * float(cell) - side) > BOX_TOLERANCE_M:
			return (
				"surroundings.%s (%s) at %s %s m (%s m) does not fit the box's side (%s m)"
				% [key, count, cell_key, cell, float(count) * float(cell), side]
			)
		if count > MAX_TEXTURE_SIDE:
			return (
				"surroundings.%s is %s, above %d:" % [key, count, MAX_TEXTURE_SIDE]
				+ " the Compatibility renderer draws a wider or taller texture black"
			)
	for suffix: String in ["_sha256", "_pixels_sha256"]:
		var dkey := prefix + suffix
		if not _is_digest(block[dkey]):
			return "surroundings.%s must be 64 hex digits, found %s" % [dkey, block[dkey]]
	return ""


## Checks the colour's own fields (design §2) and optional Sentinel-2 metadata.
func _read_colour_block(block: Dictionary) -> String:
	var problem := _check_raster_grid(block, "colour", COLOUR_FORMAT, "lv95_box")
	if problem.is_empty():
		problem = _check_colour_and_sentinel(block)
	if not problem.is_empty():
		return problem
	var source: Dictionary = block["colour_source"]
	colour_cell_m = float(block["colour_cell_m"])
	colour_columns = int(block["colour_columns"])
	colour_rows = int(block["colour_rows"])
	filled_fraction = float(block["filled_fraction"])
	colour_dataset = source["dataset"]
	colour_edition = source["edition"]
	colour_attribution = source["attribution"]
	sentinel_dataset = ""
	sentinel_edition = ""
	sentinel_attribution = ""
	if block.has("sentinel_source"):
		var ssrc: Dictionary = block["sentinel_source"]
		sentinel_dataset = ssrc["dataset"]
		sentinel_edition = ssrc["edition"]
		sentinel_attribution = ssrc["attribution"]
	if block.has("sentinel_attribution"):
		sentinel_attribution = block["sentinel_attribution"]
	return ""


static func _check_colour_and_sentinel(block: Dictionary) -> String:
	var text_keys := ["attribution", "collection", "edition"]
	var problem := _check_source_dict(
		block["colour_source"], "colour_source", COLOUR_SOURCE_KEYS, text_keys, COLOUR_DATASET
	)
	if not problem.is_empty():
		return problem
	var fraction: Variant = block["filled_fraction"]
	if not _is_finite_number(fraction) or float(fraction) < 0.0 or float(fraction) > 1.0:
		return "surroundings.filled_fraction must be a number from 0 to 1, found %s" % [fraction]
	if block.has("sentinel_source"):
		var ssrc: Variant = block["sentinel_source"]
		problem = _check_source_dict(
			ssrc, "sentinel_source", COLOUR_SOURCE_KEYS, text_keys, SENTINEL_DATASET
		)
		if not problem.is_empty():
			return problem
	if block.has("sentinel_attribution"):
		var attr: Variant = block["sentinel_attribution"]
		if typeof(attr) != TYPE_STRING or attr.is_empty():
			return "surroundings.sentinel_attribution must be text, found %s" % [attr]
	return ""


## Optional far capture-shadow block (60 x 50 km municipality surroundings).
func _read_shadows_block(block: Dictionary) -> String:
	var problem := _check_box(block, "shadows_box")
	if problem.is_empty():
		var sbox: Dictionary = block["shadows_box"]
		var empty_box := (
			float(sbox["e_min"]) >= float(sbox["e_max"])
			or float(sbox["n_min"]) >= float(sbox["n_max"])
		)
		if empty_box:
			problem = "surroundings.shadows_box %s must have min < max on both axes" % [sbox]
	if problem.is_empty():
		problem = _check_raster_grid(block, "shadows", SHADOWS_FORMAT, "shadows_box")
	if problem.is_empty() and block.has("sun"):
		problem = _check_sun(block["sun"])
	if not problem.is_empty():
		return problem
	shadows_box = _copy_box(block["shadows_box"])
	shadows_cell_m = float(block["shadows_cell_m"])
	shadows_columns = int(block["shadows_columns"])
	shadows_rows = int(block["shadows_rows"])
	return ""


static func _check_sun(sun: Variant) -> String:
	if typeof(sun) != TYPE_DICTIONARY or not _has_exactly(sun, SUN_KEYS):
		return "surroundings.sun must hold exactly the keys %s, found %s" % [SUN_KEYS, sun]
	for key in ["azimuth_grid_deg", "elevation_deg"]:
		if not _is_number(sun[key]) or not is_finite(float(sun[key])):
			return "surroundings.sun.%s must be a finite number, found %s" % [key, sun[key]]
	if typeof(sun["note"]) != TYPE_STRING:
		return "surroundings.sun.note must be text, found %s" % [sun["note"]]
	return ""


## Places the grid through the world: column 0, row 0 at the box's north-west corner.
func _place(block: Dictionary, world: WorldConfig) -> void:
	var box: Dictionary = block["lv95_box"]
	var north_west := world.to_local(box["e_min"], box["n_max"], world.height_offset)
	x_min = north_west.x
	z_min = north_west.z
	if _uses_cut_tiles and not _tile_mask.is_empty():
		var tile_sw := world.to_local(
			_tile_e0_km * TILE_M, _tile_n0_km * TILE_M, world.height_offset
		)
		_tile_x0 = tile_sw.x
		_tile_z0 = tile_sw.z
	if block.has("shadows_box"):
		var sbox: Dictionary = block["shadows_box"]
		var snw := world.to_local(sbox["e_min"], sbox["n_max"], world.height_offset)
		shadows_x0 = snw.x
		shadows_z0 = snw.z
		shadows_width_m = shadows_columns * shadows_cell_m
		shadows_depth_m = shadows_rows * shadows_cell_m


## Reads a plain relative file inside [param folder], checking size (if non-empty) and SHA-256.
static func _read_verified_file(
	folder: String,
	block: Dictionary,
	file_key: String,
	sha_key: String,
	label: String,
	command: String,
	expected_size: int = -1,
	size_note: String = ""
) -> Array:
	var file: Variant = block[file_key]
	var empty := PackedByteArray()
	if not _is_plain_relative_path(file):
		var msg := "surroundings.%s must be a plain relative path inside the manifest's folder, found %s"
		return [empty, "", msg % [file_key, file]]
	var path := folder.path_join(file)
	var rebuild := ReleaseBuild.file_hint(command)
	if not FileAccess.file_exists(path):
		return [empty, "", "the %s %s is missing%s" % [label, path, rebuild]]
	var data := FileAccess.get_file_as_bytes(path)
	if expected_size >= 0 and data.size() != expected_size:
		var msg := "the %s %s holds %d bytes, not %d%s%s"
		return [empty, "", msg % [label, path, data.size(), expected_size, size_note, rebuild]]
	var found := _sha256(data)
	if found != block[sha_key].to_lower():
		var msg := "the %s %s has SHA-256 %s, not surroundings.%s %s%s"
		return [empty, "", msg % [label, path, found, sha_key, block[sha_key], rebuild]]
	return [data, path, ""]


## Checks the heights file's path, presence, size and SHA-256, reads it, and checks that its
## NaN are exactly the vertices strictly inside the cut.
func _read_heights(folder: String, block: Dictionary) -> String:
	var note := " (%d × %d float32)" % [columns, rows]
	var res := _read_verified_file(
		folder, block, "file", "sha256", "heights file", HEIGHTS_COMMAND, columns * rows * 4, note
	)
	if not res[2].is_empty():
		return res[2]
	# float32-le: every platform mattini builds for (x86_64) is little-endian.
	heights = (res[0] as PackedByteArray).to_float32_array()
	return _check_cut(block["lv95_box"], res[1], ReleaseBuild.file_hint(HEIGHTS_COMMAND))


## The heights are NaN at the vertices strictly inside the cut (cut_tiles when given, otherwise
## cut_box) and nowhere else (the outer edge of the cut is kept).
func _check_cut(box: Dictionary, heights_path: String, rebuild: String) -> String:
	var e_min := float(box["e_min"])
	var n_max := float(box["n_max"])
	var values := heights
	if _uses_cut_tiles:
		return _check_cut_tiles_heights(e_min, n_max, values, heights_path, rebuild)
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
			var value := values[row_start + c]
			if is_nan(value) != in_cut:
				return _cut_mismatch(heights_path, r, c, value, in_cut, "cut_box", rebuild)
	return ""


func _check_cut_tiles_heights(
	e_min: float, n_max: float, values: PackedFloat32Array, heights_path: String, rebuild: String
) -> String:
	var col_e_lo := PackedInt32Array()
	var col_e_hi := PackedInt32Array()
	col_e_lo.resize(columns)
	col_e_hi.resize(columns)
	for c in columns:
		var e := e_min + c * spacing_m
		col_e_lo[c] = floori((e - CUT_TILE_EPS_M) / TILE_M)
		col_e_hi[c] = floori((e + CUT_TILE_EPS_M) / TILE_M)
	for r in rows:
		var n := n_max - r * spacing_m
		var n_lo := floori((n - CUT_TILE_EPS_M) / TILE_M)
		var n_hi := floori((n + CUT_TILE_EPS_M) / TILE_M)
		var row_start := r * columns
		for c in columns:
			var e_lo := col_e_lo[c]
			var e_hi := col_e_hi[c]
			var in_cut := (
				_tile_is_cut(e_lo, n_lo)
				and _tile_is_cut(e_hi, n_lo)
				and _tile_is_cut(e_lo, n_hi)
				and _tile_is_cut(e_hi, n_hi)
			)
			var value := values[row_start + c]
			if is_nan(value) != in_cut:
				return _cut_mismatch(heights_path, r, c, value, in_cut, "cut_tiles", rebuild)
	return ""


static func _cut_mismatch(
	heights_path: String,
	r: int,
	c: int,
	value: float,
	in_cut: bool,
	cut_name: String,
	rebuild: String
) -> String:
	var what := (
		"row %d, column %d is finite (%s), inside %s" % [r, c, value, cut_name]
		if in_cut
		else "row %d, column %d is NaN, outside %s" % [r, c, cut_name]
	)
	var msg := "the heights file %s must hold NaN exactly at the vertices strictly inside %s: %s%s"
	return msg % [heights_path, cut_name, what, rebuild]


## Checks the colour's path, presence and SHA-256, then decodes it into the texture.
func _read_colour(folder: String, block: Dictionary) -> String:
	var res := _read_verified_file(
		folder, block, "colour_file", "colour_sha256", "colour", COLOUR_COMMAND
	)
	if not res[2].is_empty():
		return res[2]
	var fmt_label := "RGB8 (%d)" % Image.FORMAT_RGB8
	var dec := _decode_texture(res[0], res[1], Image.FORMAT_RGB8, fmt_label, COLOUR_COMMAND, block)
	colour_texture = dec[0]
	return dec[1]


## Checks and decodes the optional far capture-shadow PNG-L8 mask into shadows_texture.
func _read_shadows(folder: String, block: Dictionary) -> String:
	var res := _read_verified_file(
		folder, block, "shadows_file", "shadows_sha256", "shadows mask", HEIGHTS_COMMAND
	)
	if not res[2].is_empty():
		return res[2]
	var dec := _decode_texture(res[0], res[1], Image.FORMAT_L8, "L8", HEIGHTS_COMMAND, block)
	shadows_texture = dec[0]
	return dec[1]


## Decodes a verified JPEG or PNG buffer, checks dimensions, format and optional pixels SHA-256,
## generates mipmaps, and returns [ImageTexture, error_string].
func _decode_texture(
	data: PackedByteArray,
	img_path: String,
	fmt: Image.Format,
	fmt_label: String,
	command: String,
	block: Dictionary
) -> Array:
	var is_png := fmt == Image.FORMAT_L8
	var cols := shadows_columns if is_png else colour_columns
	var rows_count := shadows_rows if is_png else colour_rows
	var label := "shadows mask" if is_png else "colour"
	var pixels_sha: String = block["shadows_pixels_sha256"].to_lower() if is_png else ""
	var rebuild := ReleaseBuild.file_hint(command)
	var image := Image.new()
	var err := ERR_INVALID_DATA
	if not data.is_empty():
		err = image.load_png_from_buffer(data) if is_png else image.load_jpg_from_buffer(data)
	if err != OK:
		return [
			null,
			"the %s %s cannot be decoded (%s)%s" % [label, img_path, error_string(err), rebuild]
		]
	if image.get_format() != fmt or image.get_size() != Vector2i(cols, rows_count):
		var sz := [image.get_width(), image.get_height(), image.get_format(), cols, rows_count]
		var msg := "the %s %s decodes to %d × %d pixels of image format %d, not %d × %d of %s%s"
		return [null, msg % ([label, img_path] + sz + [fmt_label, rebuild])]
	if not pixels_sha.is_empty():
		var actual := _sha256(image.get_data())
		if actual != pixels_sha:
			var smsg := "the %s %s decodes to SHA-256 %s, not shadows_pixels_sha256 %s%s"
			return [null, smsg % [label, img_path, actual, pixels_sha, rebuild]]
	image.generate_mipmaps()
	var tex := ImageTexture.create_from_image(image)
	var t_msg := (
		"the %s %s could not be made into a texture" % [label, img_path] if tex == null else ""
	)
	return [tex, t_msg]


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


## True when [param dictionary] holds exactly [param keys], in any order.
static func _has_exactly(dictionary: Dictionary, keys: Array) -> bool:
	if dictionary.size() != keys.size():
		return false
	for key: String in keys:
		if not dictionary.has(key):
			return false
	return true


## True for exactly 64 characters, each a hex digit. Every character is looked at:
## is_valid_hex_number() alone also takes a leading minus or plus.
static func _is_digest(value: Variant) -> bool:
	if typeof(value) != TYPE_STRING or value.length() != 64:
		return false
	for character: String in value:
		if not HEX_DIGITS.contains(character):
			return false
	return true


## True for "a/b.jpg": no scheme, no drive, no backslash, no absolute path, no empty, "." or
## ".." part, so the file cannot lie outside the manifest's folder.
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
