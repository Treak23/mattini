class_name TerrainGrid
extends RefCounted
## The manifest's terrain block and its heights file(s), checked, and placed in the world
## (docs/SPEC.md §8, the terrain grid; CLAUDE.md Hard Rules 2 and 4).
##
## Row r, column c is the vertex at LV95 (e_min + c·s, n_max − r·s), which is local
## x = x_min + c·s, z = z_min + r·s: rows run north to south (+z), columns west to east
## (+x). The grid is placed through the WorldConfig it is given (to_local of the box's
## north-west corner), never by subtracting an origin here. Heights are local y
## (H − height_offset_m) as the pipeline wrote them: 32-bit floats, row-major. Every
## problem is refused with one push_error naming the manifest and a null result, never a
## plausible grid.
##
## Supports both legacy single-file terrain blocks (village) and tiled / dual-tier terrain
## blocks (municipality: e.g. 2.0 m outer tiles plus optional 0.5 m valley tiles in
## valley_grid).

const FORMAT := "float32-le"
const SPACINGS := [0.5, 1.0, 2.0]
const TERRAIN_COMMAND := "python -m mattini terrain"
const DOWNLOAD_COMMAND := "python -m mattini download terrain"
const TIER_KEYS := ["outer", "valley"]
const LINE_TOLERANCE := 1e-4


## One tile of a tiled TerrainGrid, covering a rectangular LV95 box at spacing_m.
class TerrainTile:
	extends RefCounted

	var tile: String
	var spacing_m: float
	var columns: int
	var rows: int
	var x_min: float
	var z_min: float
	var heights: PackedFloat32Array
	var has_holes := false

	## Local height (y) of vertex (column, row) in this tile.
	func height(column: int, row: int) -> float:
		return heights[row * columns + column]

	## True when local (x, z) lies within this tile's closed vertex rectangle.
	func covers_point(x: float, z: float) -> bool:
		var x_max := x_min + (columns - 1) * spacing_m
		var z_max := z_min + (rows - 1) * spacing_m
		var tol := spacing_m * LINE_TOLERANCE
		return x >= x_min - tol and x <= x_max + tol and z >= z_min - tol and z <= z_max + tol

	## Bilinear local height at (x, z) inside this tile, or NAN if outside or touching a NaN.
	func height_at(x: float, z: float) -> float:
		return TerrainGrid._bilinear_height(heights, columns, rows, x_min, z_min, spacing_m, x, z)


var area: String
var spacing_m: float
var columns: int
var rows: int
## Local x of column 0 and local z of row 0: the box's north-west corner.
var x_min: float
var z_min: float
var height_offset_m: float
## columns × rows local heights, row-major, rows along +z (empty for tiled grids).
var heights: PackedFloat32Array
var attribution: String
## Non-empty for tiled grids; each tile holds its own heights array.
var tiles: Array[TerrainTile] = []
var has_holes := false
## Optional higher-resolution valley tier (0.5 m) attached to an outer tier (2.0 m).
var valley_grid: TerrainGrid = null
var _tile_map: Dictionary = {}
var _tile_span_m := 0.0


## Reads the terrain block of the manifest at [param path] and its heights file(s), placed
## through [param world], which must be read from the same manifest. Supports both legacy
## single-file blocks and tiled / dual-tier blocks. Returns null and calls push_error naming
## the path on every problem.
static func from_manifest(path: String, world: WorldConfig) -> TerrainGrid:
	var grid := TerrainGrid.new()
	var problem := grid._read(path, world)
	if not problem.is_empty():
		push_error("TerrainGrid: %s: %s" % [path, problem])
		return null
	return grid


## Reads a tiled or dual-tier terrain block from the manifest at [param path], placed through
## [param world]. Refuses non-tiled blocks. Returns null and calls push_error on any problem.
static func from_tiled_manifest(path: String, world: WorldConfig) -> TerrainGrid:
	var grid := TerrainGrid.new()
	var problem := grid._read_tiled_only(path, world)
	if not problem.is_empty():
		push_error("TerrainGrid: %s: %s" % [path, problem])
		return null
	return grid


## True when this grid is composed of per-tile grids rather than a single monolithic array.
func is_tiled() -> bool:
	return not tiles.is_empty()


## True when this grid carries a finer valley_grid tier alongside the outer tier.
func has_dual_tiers() -> bool:
	return valley_grid != null


## The local height (y) of the vertex at [param column], [param row].
func height(column: int, row: int) -> float:
	if tiles.is_empty():
		return heights[row * columns + column]
	var x := x_min + column * spacing_m
	var z := z_min + row * spacing_m
	var found := _find_tile(x, z)
	if found == null:
		return NAN
	var tc := roundi((x - found.x_min) / found.spacing_m)
	var tr := roundi((z - found.z_min) / found.spacing_m)
	return found.height(tc, tr)


## Bilinear local height at ([param x], [param z]), preferring [member valley_grid] where
## finite and falling back to this grid; returns NAN outside valid finite triangles.
func height_at(x: float, z: float) -> float:
	if valley_grid != null:
		var vh := valley_grid.height_at(x, z)
		if is_finite(vh):
			return vh
	return _single_height_at(x, z)


## True when ([param x], [param z]) lies strictly inside this grid's finite coverage
## (all four surrounding half-spacing offsets return finite heights). Used to punch out
## overlapping outer terrain vertices without leaving a seam at the boundary.
func is_interior(x: float, z: float) -> bool:
	var eps := spacing_m * 0.5
	return (
		is_finite(_single_height_at(x - eps, z - eps))
		and is_finite(_single_height_at(x + eps, z - eps))
		and is_finite(_single_height_at(x - eps, z + eps))
		and is_finite(_single_height_at(x + eps, z + eps))
	)


func _single_height_at(x: float, z: float) -> float:
	if tiles.is_empty():
		return _bilinear_height(heights, columns, rows, x_min, z_min, spacing_m, x, z)
	var found := _find_tile(x, z)
	if found == null:
		return NAN
	return found.height_at(x, z)


func _find_tile(x: float, z: float) -> TerrainTile:
	if _tile_span_m > 0.0 and not _tile_map.is_empty():
		var kx := floori((x - x_min) / _tile_span_m)
		var kz := floori((z - z_min) / _tile_span_m)
		for dx in [0, -1, 1]:
			for dz in [0, -1, 1]:
				var candidate: Variant = _tile_map.get(Vector2i(kx + dx, kz + dz))
				if candidate != null and (candidate as TerrainTile).covers_point(x, z):
					return candidate as TerrainTile
		return null
	for tile in tiles:
		if tile.covers_point(x, z):
			return tile
	return null


static func _bilinear_height(
	data: PackedFloat32Array,
	cols: int,
	row_count: int,
	x0: float,
	z0: float,
	s: float,
	x: float,
	z: float
) -> float:
	if cols < 1 or row_count < 1 or data.is_empty():
		return NAN
	var u := (x - x0) / s
	var v := (z - z0) / s
	if u < -LINE_TOLERANCE or u > (cols - 1) + LINE_TOLERANCE:
		return NAN
	if v < -LINE_TOLERANCE or v > (row_count - 1) + LINE_TOLERANCE:
		return NAN
	u = clampf(u, 0.0, float(cols - 1))
	v = clampf(v, 0.0, float(row_count - 1))
	var c0 := mini(floori(u), maxi(0, cols - 2))
	var r0 := mini(floori(v), maxi(0, row_count - 2))
	var c1 := mini(c0 + 1, cols - 1)
	var r1 := mini(r0 + 1, row_count - 1)
	var fx := u - float(c0)
	var fz := v - float(r0)
	var eps := 1e-5
	var need_c0 := fx < 1.0 - eps or c0 == c1
	var need_c1 := fx > eps and c1 != c0
	var need_r0 := fz < 1.0 - eps or r0 == r1
	var need_r1 := fz > eps and r1 != r0
	var h00 := data[r0 * cols + c0]
	var h10 := data[r0 * cols + c1]
	var h01 := data[r1 * cols + c0]
	var h11 := data[r1 * cols + c1]
	if need_c0 and need_r0 and not is_finite(h00):
		return NAN
	if need_c1 and need_r0 and not is_finite(h10):
		return NAN
	if need_c0 and need_r1 and not is_finite(h01):
		return NAN
	if need_c1 and need_r1 and not is_finite(h11):
		return NAN
	var top := h00 if not need_c1 else (h10 if not need_c0 else lerpf(h00, h10, fx))
	var bottom := h01 if not need_c1 else (h11 if not need_c0 else lerpf(h01, h11, fx))
	return top if not need_r1 else (bottom if not need_r0 else lerpf(top, bottom, fz))


## Reads and checks everything and fills this object; returns what is wrong, or "".
func _read(path: String, world: WorldConfig) -> String:
	var prepared: Variant = _prepare_manifest(path, world)
	if typeof(prepared) == TYPE_STRING:
		return prepared
	var manifest: Dictionary = prepared
	var terrain: Dictionary = manifest["terrain"]
	if terrain.has("tiers") or terrain.has("tiles"):
		return _read_tiled(path.get_base_dir(), terrain, world)
	var problem := _read_block(terrain)
	if problem.is_empty():
		problem = _place(terrain["lv95_box"], world)
	if problem.is_empty():
		problem = _read_heights(path.get_base_dir(), terrain)
	return problem


func _read_tiled_only(path: String, world: WorldConfig) -> String:
	var prepared: Variant = _prepare_manifest(path, world)
	if typeof(prepared) == TYPE_STRING:
		return prepared
	var manifest: Dictionary = prepared
	var terrain: Dictionary = manifest["terrain"]
	if not terrain.has("tiers") and not terrain.has("tiles"):
		return "terrain must define tiers or tiles for a tiled manifest"
	return _read_tiled(path.get_base_dir(), terrain, world)


func _prepare_manifest(path: String, world: WorldConfig) -> Variant:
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
	return manifest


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


## A terrain was built, and for this manifest's world config.
static func _check_built(manifest: Dictionary) -> String:
	var terrain: Variant = manifest.get("terrain")
	if terrain == null:
		return "no terrain has been built: run %s, then %s" % [DOWNLOAD_COMMAND, TERRAIN_COMMAND]
	if typeof(terrain) != TYPE_DICTIONARY:
		return "terrain must be an object or null, found %s" % [terrain]
	if (
		typeof(terrain.get("world_sha256")) != TYPE_STRING
		or ManifestValue.differs(terrain["world_sha256"], manifest.get("world_sha256"))
	):
		return (
			(
				"the terrain was built for another world config (terrain.world_sha256 %s,"
				% [terrain.get("world_sha256")]
			)
			+ " the manifest's %s): run %s" % [manifest.get("world_sha256"), TERRAIN_COMMAND]
		)
	return ""


## The world given must be this manifest's own, with the owner's axes: the terrain grid is
## defined for x = +e, y = +h, z = −n only (SPEC §8), so a rotated world is refused rather
## than mis-placed.
func _check_world(world: WorldConfig, block: Variant) -> String:
	if typeof(block) != TYPE_DICTIONARY or typeof(block.get("origin_lv95")) != TYPE_DICTIONARY:
		return "the manifest has no world block with an origin"
	var origin: Dictionary = block["origin_lv95"]
	if (
		ManifestValue.differs(origin.get("e"), world.origin_e)
		or ManifestValue.differs(origin.get("n"), world.origin_n)
		or ManifestValue.differs(block.get("height_offset_m"), world.height_offset)
	):
		return (
			"the WorldConfig given was not read from this manifest"
			+ " (its origin or height offset differs)"
		)
	var e := world.origin_e
	var n := world.origin_n
	var h := world.height_offset
	var base := world.to_local(e, n, h)
	var east := world.to_local(e + 1.0, n, h) - base
	var north := world.to_local(e, n + 1.0, h) - base
	var up := world.to_local(e, n, h + 1.0) - base
	if east != Vector3.RIGHT or north != Vector3.FORWARD or up != Vector3.UP:
		return (
			"the terrain grid needs the axes x=+e, y=+h, z=-n; this world maps east to %s," % [east]
			+ " north to %s and up to %s" % [north, up]
		)
	return ""


## Checks the block's own fields and fills area, spacing_m, columns, rows, attribution.
func _read_block(terrain: Dictionary) -> String:
	var header_problem := _check_common_header(terrain)
	if not header_problem.is_empty():
		return header_problem
	var spacing: Variant = terrain.get("spacing_m")
	if not _is_number(spacing) or float(spacing) not in SPACINGS:
		return "terrain.spacing_m must be 0.5, 1 or 2, found %s" % [spacing]
	for key in ["columns", "rows"]:
		var count: Variant = terrain.get(key)
		# Godot's JSON reads every number as a float: a whole float is a count.
		if not _is_number(count) or float(count) != floorf(count) or count < 1:
			return "terrain.%s must be a whole number of at least 1, found %s" % [key, count]
	var problem := _check_box(terrain.get("lv95_box"), "terrain.lv95_box")
	if problem.is_empty():
		area = terrain["area"]
		spacing_m = float(spacing)
		columns = int(terrain["columns"])
		rows = int(terrain["rows"])
		attribution = terrain["source"]["attribution"]
	return problem


static func _check_common_header(terrain: Dictionary) -> String:
	if typeof(terrain.get("area")) != TYPE_STRING or terrain["area"].is_empty():
		return "terrain.area must be a name, found %s" % [terrain.get("area")]
	if ManifestValue.differs(terrain.get("format"), FORMAT):
		return "terrain.format must be %s, found %s" % [FORMAT, terrain.get("format")]
	var source: Variant = terrain.get("source")
	if (
		typeof(source) != TYPE_DICTIONARY
		or typeof(source.get("attribution")) != TYPE_STRING
		or source["attribution"].is_empty()
	):
		return "terrain.source.attribution must be text, found %s" % [source]
	return ""


static func _check_box(box: Variant, label: String) -> String:
	if typeof(box) != TYPE_DICTIONARY:
		return "%s must be an object, found %s" % [label, box]
	for key in ["e_min", "e_max", "n_min", "n_max"]:
		if not _is_number(box.get(key)) or not is_finite(float(box[key])):
			return "%s.%s must be a finite number, found %s" % [label, key, box.get(key)]
	return ""


## Places the grid through the world: column 0, row 0 at the box's north-west corner. The
## south-east corner must be the last vertex, and every vertex must sit on Terrain3D's
## vertex lattice (multiples of spacing_m).
func _place(box: Dictionary, world: WorldConfig) -> String:
	var placed: Variant = _place_box(box, columns, rows, spacing_m, world, "terrain")
	if typeof(placed) == TYPE_STRING:
		return placed
	var origin: Vector2 = placed
	x_min = origin.x
	z_min = origin.y
	height_offset_m = world.height_offset
	return ""


static func _place_box(
	box: Dictionary, cols: int, row_count: int, s: float, world: WorldConfig, label: String
) -> Variant:
	var north_west := world.to_local(box["e_min"], box["n_max"], world.height_offset)
	var south_east := world.to_local(box["e_max"], box["n_min"], world.height_offset)
	var fit_columns := (south_east.x - north_west.x) / s + 1.0
	var fit_rows := (south_east.z - north_west.z) / s + 1.0
	if fit_columns != cols or fit_rows != row_count:
		return (
			"%s.columns and rows (%d × %d) do not fit lv95_box at %s m (%s × %s)"
			% [label, cols, row_count, s, fit_columns, fit_rows]
		)
	var lattice_x := north_west.x / s
	var lattice_z := north_west.z / s
	if lattice_x != floorf(lattice_x) or lattice_z != floorf(lattice_z):
		return (
			"the grid's first vertex (local x %s, z %s) is not on the %s m vertex lattice"
			% [north_west.x, north_west.z, s]
		)
	return Vector2(north_west.x, north_west.z)


## Checks the heights file's path, size and SHA-256, then reads it.
func _read_heights(folder: String, terrain: Dictionary) -> String:
	var loaded: Variant = _load_f32_file(folder, terrain, columns, rows, "terrain")
	if typeof(loaded) == TYPE_STRING:
		return loaded
	heights = loaded
	has_holes = _scan_has_nan(heights)
	return ""


static func _load_f32_file(
	folder: String, block: Dictionary, cols: int, row_count: int, label: String
) -> Variant:
	var file: Variant = block.get("file")
	if not _is_plain_relative_path(file):
		return (
			"%s.file must be a plain relative path inside the manifest's folder, found %s"
			% [label, file]
		)
	var sha256: Variant = block.get("sha256")
	if typeof(sha256) != TYPE_STRING or sha256.length() != 64 or not sha256.is_valid_hex_number():
		return "%s.sha256 must be 64 hex digits, found %s" % [label, sha256]
	var heights_path := folder.path_join(file)
	var rebuild := ReleaseBuild.file_hint(TERRAIN_COMMAND)
	if not FileAccess.file_exists(heights_path):
		return "the heights file %s is missing%s" % [heights_path, rebuild]
	var expected_size := cols * row_count * 4
	var data := FileAccess.get_file_as_bytes(heights_path)
	if data.size() != expected_size:
		return (
			"the heights file %s holds %d bytes, not %d (%d × %d float32)%s"
			% [heights_path, data.size(), expected_size, cols, row_count, rebuild]
		)
	var found := FileAccess.get_sha256(heights_path)
	if found != sha256.to_lower():
		return (
			"the heights file %s has SHA-256 %s, not %s.sha256 %s%s"
			% [heights_path, found, label, sha256, rebuild]
		)
	# float32-le: every platform mattini builds for (x86_64) is little-endian.
	return data.to_float32_array()


func _read_tiled(folder: String, terrain: Dictionary, world: WorldConfig) -> String:
	var header_problem := _check_common_header(terrain)
	if not header_problem.is_empty():
		return header_problem
	if terrain.has("lv95_box"):
		var box_problem := _check_box(terrain.get("lv95_box"), "terrain.lv95_box")
		if not box_problem.is_empty():
			return box_problem
	var block_area: String = terrain["area"]
	var block_attr: String = terrain["source"]["attribution"]
	if terrain.has("tiers"):
		return _read_tiers(folder, terrain, block_area, block_attr, world)
	return _read_tier_into_self(
		folder, terrain, block_area, block_attr, world, "terrain", terrain.get("lv95_box")
	)


func _read_tiers(
	folder: String, terrain: Dictionary, block_area: String, block_attr: String, world: WorldConfig
) -> String:
	var tiers: Variant = terrain.get("tiers")
	if typeof(tiers) != TYPE_DICTIONARY or tiers.is_empty():
		return "terrain.tiers must be a non-empty object, found %s" % [tiers]
	for key: Variant in tiers:
		if typeof(key) != TYPE_STRING or key not in TIER_KEYS:
			return "terrain.tiers has unknown tier %s" % [key]
	var parent_box: Variant = terrain.get("lv95_box")
	var outer_raw: Variant = tiers.get("outer")
	var valley_raw: Variant = tiers.get("valley")
	if outer_raw == null and valley_raw == null:
		return "terrain.tiers must define at least one of outer or valley"
	if outer_raw == null:
		return _read_checked_tier(
			self,
			folder,
			valley_raw,
			block_area,
			block_attr,
			world,
			"terrain.tiers.valley",
			parent_box
		)
	var problem := _read_checked_tier(
		self, folder, outer_raw, block_area, block_attr, world, "terrain.tiers.outer", parent_box
	)
	if problem.is_empty() and valley_raw != null:
		var vgrid := TerrainGrid.new()
		problem = _read_checked_tier(
			vgrid,
			folder,
			valley_raw,
			block_area,
			block_attr,
			world,
			"terrain.tiers.valley",
			parent_box
		)
		if problem.is_empty():
			valley_grid = vgrid
	return problem


static func _read_checked_tier(
	target: TerrainGrid,
	folder: String,
	tier_raw: Variant,
	block_area: String,
	block_attr: String,
	world: WorldConfig,
	label: String,
	parent_box: Variant
) -> String:
	if typeof(tier_raw) != TYPE_DICTIONARY:
		return "%s must be an object, found %s" % [label, tier_raw]
	return target._read_tier_into_self(
		folder, tier_raw, block_area, block_attr, world, label, parent_box
	)


func _read_tier_into_self(
	folder: String,
	tier: Dictionary,
	block_area: String,
	block_attr: String,
	world: WorldConfig,
	label: String,
	parent_box: Variant
) -> String:
	var spacing: Variant = tier.get("spacing_m")
	if not _is_number(spacing) or float(spacing) not in SPACINGS:
		return "%s.spacing_m must be 0.5, 1 or 2, found %s" % [label, spacing]
	var s := float(spacing)
	var raw_tiles: Variant = tier.get("tiles")
	if typeof(raw_tiles) != TYPE_ARRAY or raw_tiles.is_empty():
		return "%s.tiles must be a non-empty array, found %s" % [label, raw_tiles]

	var parsed_tiles: Array[TerrainTile] = []
	var seen_tiles := {}
	var min_x := INF
	var min_z := INF
	var max_x := -INF
	var max_z := -INF
	var any_holes := false
	for i in raw_tiles.size():
		var item: Variant = raw_tiles[i]
		var tile_label := "%s.tiles[%d]" % [label, i]
		var loaded: Variant = _read_single_tile(folder, item, s, world, tile_label, parent_box)
		if typeof(loaded) == TYPE_STRING:
			return loaded
		var t: TerrainTile = loaded
		if not t.tile.is_empty():
			if seen_tiles.has(t.tile):
				return "%s.tiles has duplicate tile %s" % [label, t.tile]
			seen_tiles[t.tile] = true
		parsed_tiles.append(t)
		min_x = minf(min_x, t.x_min)
		min_z = minf(min_z, t.z_min)
		max_x = maxf(max_x, t.x_min + (t.columns - 1) * s)
		max_z = maxf(max_z, t.z_min + (t.rows - 1) * s)
		if t.has_holes:
			any_holes = true

	area = block_area
	attribution = block_attr
	spacing_m = s
	height_offset_m = world.height_offset
	x_min = min_x
	z_min = min_z
	columns = roundi((max_x - min_x) / s) + 1
	rows = roundi((max_z - min_z) / s) + 1
	tiles = parsed_tiles
	has_holes = any_holes
	_build_tile_index()
	return ""


static func _read_single_tile(
	folder: String,
	item: Variant,
	expected_spacing: float,
	world: WorldConfig,
	label: String,
	parent_box: Variant
) -> Variant:
	if typeof(item) != TYPE_DICTIONARY:
		return "%s must be an object, found %s" % [label, item]
	var tile_id := ""
	if item.has("tile"):
		var raw_id: Variant = item.get("tile")
		if typeof(raw_id) != TYPE_STRING or raw_id.is_empty():
			return "%s.tile must be text, found %s" % [label, raw_id]
		tile_id = raw_id
	if item.has("spacing_m"):
		var ts: Variant = item.get("spacing_m")
		if not _is_number(ts) or float(ts) != expected_spacing:
			return "%s.spacing_m must be %s, found %s" % [label, expected_spacing, ts]
	for key in ["columns", "rows"]:
		var count: Variant = item.get(key)
		if not _is_number(count) or float(count) != floorf(count) or count < 1:
			return "%s.%s must be a whole number of at least 1, found %s" % [label, key, count]
	var tile_cols := int(item["columns"])
	var tile_rows := int(item["rows"])
	var box: Variant = item.get("lv95_box")
	if box == null and not tile_id.is_empty():
		box = _tile_id_box(tile_id)
	var box_err := _check_box(box, "%s.lv95_box" % label)
	if not box_err.is_empty():
		return box_err
	var box_dict: Dictionary = box
	if typeof(parent_box) == TYPE_DICTIONARY:
		if (
			box_dict["e_min"] < parent_box["e_min"]
			or box_dict["e_max"] > parent_box["e_max"]
			or box_dict["n_min"] < parent_box["n_min"]
			or box_dict["n_max"] > parent_box["n_max"]
		):
			return "%s.lv95_box lies outside terrain.lv95_box" % label
	var placed: Variant = _place_box(box_dict, tile_cols, tile_rows, expected_spacing, world, label)
	if typeof(placed) == TYPE_STRING:
		return placed
	var origin: Vector2 = placed
	var loaded: Variant = _load_f32_file(folder, item, tile_cols, tile_rows, label)
	if typeof(loaded) == TYPE_STRING:
		return loaded
	var data: PackedFloat32Array = loaded
	var tile := TerrainTile.new()
	tile.tile = tile_id
	tile.spacing_m = expected_spacing
	tile.columns = tile_cols
	tile.rows = tile_rows
	tile.x_min = origin.x
	tile.z_min = origin.y
	tile.heights = data
	tile.has_holes = _scan_has_nan(data)
	return tile


static func _tile_id_box(tile_id: String) -> Variant:
	var parts := tile_id.split("-")
	if parts.size() != 2 or not parts[0].is_valid_int() or not parts[1].is_valid_int():
		return null
	var e_km := float(parts[0].to_int())
	var n_km := float(parts[1].to_int())
	return {
		"e_min": e_km * 1000.0,
		"e_max": (e_km + 1.0) * 1000.0,
		"n_min": n_km * 1000.0,
		"n_max": (n_km + 1.0) * 1000.0,
	}


func _build_tile_index() -> void:
	_tile_map.clear()
	_tile_span_m = 0.0
	if tiles.is_empty():
		return
	var first := tiles[0]
	var span_x := (first.columns - 1) * first.spacing_m
	var span_z := (first.rows - 1) * first.spacing_m
	if span_x <= 0.0 or absf(span_x - span_z) > 1e-4:
		return
	for tile in tiles:
		var tx := (tile.columns - 1) * tile.spacing_m
		var tz := (tile.rows - 1) * tile.spacing_m
		if absf(tx - span_x) > 1e-4 or absf(tz - span_z) > 1e-4:
			_tile_map.clear()
			return
		var rx := (tile.x_min - x_min) / span_x
		var rz := (tile.z_min - z_min) / span_x
		if absf(rx - roundf(rx)) > 1e-4 or absf(rz - roundf(rz)) > 1e-4:
			_tile_map.clear()
			return
		_tile_map[Vector2i(roundi(rx), roundi(rz))] = tile
	_tile_span_m = span_x


static func _scan_has_nan(data: PackedFloat32Array) -> bool:
	for v in data:
		if not is_finite(v):
			return true
	return false


## True for "a/b.f32": no scheme, no drive, no backslash, no absolute path, no empty,
## "." or ".." part, so the file cannot lie outside the manifest's folder.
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
