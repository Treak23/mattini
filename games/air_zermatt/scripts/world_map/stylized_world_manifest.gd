class_name StylizedWorldManifest
extends RefCounted
## Manifest reader and validator for `--profile stylized_lowpoly` assets (M3/v0.3.0).
##
## Validates the manifest schema, the embedded `world` coordinate contract
## (matching `config/world.json` with 64-bit LV95 origin subtraction before
## narrowing to `Vector3`), chunk metadata, collision heightmaps, transit splines,
## byte sizes, and SHA-256 hashes.

const MANIFEST_SCHEMA := 1
const WORLD_SCHEMA := 1
const PROFILE_NAME := "stylized_lowpoly"
const MESH_FORMAT := "mesh-rgba-f32-u32-le"
const MESH_LEGACY_FORMAT := "mesh-f32-u32-le"
const CHALET_MESH_FORMAT := "mesh-chalet-f32-u32-le"
const WATER_MESH_FORMAT := "mesh-water-f32-u32-le"
const PISTE_MESH_FORMAT := "mesh-piste-f32-u32-le"
const PISTE_MARKERS_FORMAT := "stylized-piste-markers-f32x4-le"
const TREES_FORMAT := "stylized-trees-f32x4-le"
const MESH_VERTEX_BYTES := 16
const CHALET_VERTEX_BYTES := 24
const WATER_VERTEX_BYTES := 24
const PISTE_VERTEX_BYTES := 24
const MESH_TRIANGLE_BYTES := 12
const TREE_RECORD_BYTES := 16
const PISTE_MARKER_RECORD_BYTES := 16
const DEFAULT_COL_SIDE := 501
const DEFAULT_COL_SPACING_M := 10.0
const CRS := {"horizontal": "EPSG:2056", "vertical": "EPSG:5728"}
const SOURCE_AXES := ["e", "n", "h"]
const GAME_AXES := ["x", "y", "z"]
const LANDMARK_KINDS := ["peak", "pass", "hut", "station", "heliport"]

var base_dir := ""
var profile := ""
var attribution := ""
var world_sha256 := ""
var world: WorldFrame = null
var terrain_chunks: Array = []
var surroundings: Dictionary = {}
var roads_rivers_chunks: Array = []
var roads_rivers_format: String = MESH_FORMAT
var building_chunks: Array = []
var buildings_format: String = MESH_FORMAT
var bridge_chunks: Array = []
var infrastructure_chunks: Array = []
var cable_marker_positions: PackedVector3Array = PackedVector3Array()
var trees: Dictionary = {}
var landmarks: Array = []
var transit: Dictionary = {}
var pistes: Dictionary = {}
var piste_chunks: Array = []
var piste_map_polylines: Array = []
var piste_markers: Dictionary = {}


## 64-bit LV95 <-> Godot local coordinate frame parsed from `manifest.world`.
class WorldFrame:
	extends RefCounted

	var origin_e := NAN
	var origin_n := NAN
	var height_offset := NAN
	var _source_index := PackedInt32Array([0, 0, 0])
	var _sign := PackedFloat64Array([0.0, 0.0, 0.0])
	var _built := false

	## Converts LV95 (e, n, h) to Godot local Vector3 using 64-bit subtraction first.
	func to_local(e: float, n: float, h: float) -> Vector3:
		if not _built:
			push_error("StylizedWorldManifest.WorldFrame: not built from manifest")
			return Vector3(NAN, NAN, NAN)
		var src := PackedFloat64Array([e - origin_e, n - origin_n, h - height_offset])
		return Vector3(
			_sign[0] * src[_source_index[0]],
			_sign[1] * src[_source_index[1]],
			_sign[2] * src[_source_index[2]],
		)

	## Converts Godot local Vector3 back to 64-bit LV95 [e, n, h].
	func to_lv95(p: Vector3) -> PackedFloat64Array:
		if not _built:
			push_error("StylizedWorldManifest.WorldFrame: not built from manifest")
			return PackedFloat64Array([NAN, NAN, NAN])
		var src := PackedFloat64Array([0.0, 0.0, 0.0])
		for axis in GAME_AXES.size():
			src[_source_index[axis]] = _sign[axis] * p[axis]
		return PackedFloat64Array([
			src[0] + origin_e,
			src[1] + origin_n,
			src[2] + height_offset,
		])

	func validate_and_build(world_dict: Variant) -> String:
		var err := ""
		if typeof(world_dict) != TYPE_DICTIONARY:
			err = "manifest.world must be an object"
		else:
			var w: Dictionary = world_dict
			var origin: Variant = w.get("origin_lv95")
			if not StylizedWorldManifest._is_int_value(w.get("schema"), WORLD_SCHEMA):
				err = "world.schema must be %d" % WORLD_SCHEMA
			elif typeof(w.get("crs")) != TYPE_DICTIONARY or not _crs_matches(w.get("crs")):
				err = "world.crs mismatch"
			elif typeof(origin) != TYPE_DICTIONARY:
				err = "world.origin_lv95 must be an object"
			elif (
				not StylizedWorldManifest._is_finite_num(origin.get("e"))
				or not StylizedWorldManifest._is_finite_num(origin.get("n"))
			):
				err = "world.origin_lv95 must hold finite e and n"
			elif not StylizedWorldManifest._is_finite_num(w.get("height_offset_m")):
				err = "world.height_offset_m must be finite"
			else:
				origin_e = float(origin["e"])
				origin_n = float(origin["n"])
				height_offset = float(w["height_offset_m"])
				err = _parse_axes(w.get("axes"))
				if err.is_empty():
					_built = true
		return err

	static func _crs_matches(crs_val: Dictionary) -> bool:
		return (
			typeof(crs_val.get("horizontal")) == TYPE_STRING
			and typeof(crs_val.get("vertical")) == TYPE_STRING
			and String(crs_val["horizontal"]) == CRS["horizontal"]
			and String(crs_val["vertical"]) == CRS["vertical"]
		)

	func _parse_axes(axes_val: Variant) -> String:
		var err := ""
		if typeof(axes_val) != TYPE_DICTIONARY:
			return "world.axes must be an object"
		var axes: Dictionary = axes_val
		if axes.size() != GAME_AXES.size():
			return "world.axes must map x, y, z"
		var used := {}
		for axis in GAME_AXES.size():
			var spec: Variant = axes.get(GAME_AXES[axis])
			if typeof(spec) != TYPE_STRING or String(spec).length() != 2:
				err = "world.axes.%s invalid" % GAME_AXES[axis]
				break
			var s := String(spec)
			if s[0] not in ["+", "-"] or s[1] not in SOURCE_AXES:
				err = "world.axes.%s invalid spec %s" % [GAME_AXES[axis], s]
				break
			_sign[axis] = 1.0 if s[0] == "+" else -1.0
			_source_index[axis] = SOURCE_AXES.find(s[1])
			used[s[1]] = true
		if err.is_empty() and used.size() != SOURCE_AXES.size():
			err = "world.axes must use e, n, h once each"
		if err.is_empty() and _determinant() != 1.0:
			err = "world.axes mirror the world (determinant != 1)"
		return err

	func _determinant() -> float:
		var m := []
		for axis in GAME_AXES.size():
			var row := [0.0, 0.0, 0.0]
			row[_source_index[axis]] = _sign[axis]
			m.append(row)
		return (
			m[0][0] * (m[1][1] * m[2][2] - m[1][2] * m[2][1])
			- m[0][1] * (m[1][0] * m[2][2] - m[1][2] * m[2][0])
			+ m[0][2] * (m[1][0] * m[2][1] - m[1][1] * m[2][0])
		)


## Validates and loads `manifest.json`, returning `{"manifest": StylizedWorldManifest|null,
## "error": String}` without pushing an engine error.
static func load_result(path: String, verify_hashes: bool = true) -> Dictionary:
	var result := StylizedWorldManifest.new()
	var problem := result._load(path, verify_hashes)
	if not problem.is_empty():
		return {"manifest": null, "error": "%s: %s" % [path, problem]}
	return {"manifest": result, "error": ""}


## Loads and validates `manifest.json` at [param path]. When [param verify_hashes] is true,
## checks SHA-256 and byte length of every referenced binary file. Returns null on error.
static func from_manifest(path: String, verify_hashes: bool = true) -> StylizedWorldManifest:
	var res := load_result(path, verify_hashes)
	var err: String = res["error"]
	if not err.is_empty():
		push_error("StylizedWorldManifest: %s" % err)
		return null
	return res["manifest"] as StylizedWorldManifest


## Reads a `mesh-rgba-f32-u32-le`, `mesh-f32-u32-le`, `mesh-chalet-f32-u32-le`,
## or `mesh-water-f32-u32-le` chunk.
static func read_mesh_bin(
	folder: String, entry: Dictionary, format_hint: String = ""
) -> Dictionary:
	var rel := String(entry["file"])
	var full_path := folder.path_join(rel)
	var vertices := int(entry["vertices"])
	var triangles := int(entry["triangles"])
	var fmt := String(entry.get("format", format_hint))
	var data := FileAccess.get_file_as_bytes(full_path)

	var is_24 := (
		fmt == CHALET_MESH_FORMAT
		or fmt == WATER_MESH_FORMAT
		or fmt == PISTE_MESH_FORMAT
	)
	if not is_24 and fmt.is_empty():
		is_24 = data.size() == vertices * WATER_VERTEX_BYTES + triangles * MESH_TRIANGLE_BYTES
	var vert_bytes := WATER_VERTEX_BYTES if is_24 else MESH_VERTEX_BYTES
	var expected_size := vertices * vert_bytes + triangles * MESH_TRIANGLE_BYTES
	if data.size() != expected_size:
		push_error("StylizedWorldManifest: %s byte size %d != %d" % [
			full_path, data.size(), expected_size
		])
		return {}

	var v_bytes := vertices * vert_bytes
	var floats := data.slice(0, v_bytes).to_float32_array()
	var positions := PackedVector3Array()
	positions.resize(vertices)
	var colors := PackedColorArray()
	colors.resize(vertices)
	var kinds := PackedByteArray()
	kinds.resize(vertices)
	var uvs := PackedVector2Array()
	if is_24:
		uvs.resize(vertices)

	for v in vertices:
		if is_24:
			var fbase := v * 6
			positions[v] = Vector3(floats[fbase], floats[fbase + 1], floats[fbase + 2])
			uvs[v] = Vector2(floats[fbase + 3], floats[fbase + 4])
			var bbase := v * WATER_VERTEX_BYTES + 20
			colors[v] = Color(
				data[bbase] / 255.0,
				data[bbase + 1] / 255.0,
				data[bbase + 2] / 255.0,
				data[bbase + 3] / 255.0,
			)
			kinds[v] = data[bbase + 3]
		else:
			var fbase := v * 4
			positions[v] = Vector3(floats[fbase], floats[fbase + 1], floats[fbase + 2])
			var bbase := v * MESH_VERTEX_BYTES + 12
			colors[v] = Color(
				data[bbase] / 255.0,
				data[bbase + 1] / 255.0,
				data[bbase + 2] / 255.0,
				1.0,
			)
			kinds[v] = data[bbase + 3]

	var indices := data.slice(v_bytes).to_int32_array()
	var resolved_fmt := fmt
	if resolved_fmt.is_empty():
		resolved_fmt = WATER_MESH_FORMAT if is_24 else MESH_FORMAT
	return {
		"format": resolved_fmt,
		"positions": positions,
		"colors": colors,
		"kinds": kinds,
		"uvs": uvs,
		"indices": indices,
	}


## Reads a terrain `col_file` (`501 x 501` float32 heights in local space) into a Dictionary.
static func read_col_grid(folder: String, entry: Dictionary) -> Dictionary:
	var rel := String(entry.get("col_file", ""))
	if rel.is_empty():
		return {}
	var side := int(entry.get("col_side", DEFAULT_COL_SIDE))
	var spacing_m := float(entry.get("col_spacing_m", DEFAULT_COL_SPACING_M))
	if side < 2 or spacing_m <= 0.0:
		return {}
	var full_path := folder.path_join(rel)
	var data := FileAccess.get_file_as_bytes(full_path)
	var expected := side * side * 4
	if data.size() != expected:
		push_error("StylizedWorldManifest: %s col_file byte size %d != %d" % [
			full_path, data.size(), expected
		])
		return {}
	var center := Vector3.ZERO
	var raw_center: Variant = entry.get("col_center_local")
	if raw_center is Array and (raw_center as Array).size() >= 3:
		var arr: Array = raw_center
		center = Vector3(float(arr[0]), float(arr[1]), float(arr[2]))
	return {
		"heights": data.to_float32_array(),
		"side": side,
		"spacing_m": spacing_m,
		"center_local": center,
	}


## Reads `stylized_trees.bin` (`<4f`: x, y, z, scale_and_tint) into a PackedFloat32Array.
static func read_trees_bin(folder: String, trees_block: Dictionary) -> PackedFloat32Array:
	var count := int(trees_block.get("count", 0))
	if count <= 0:
		return PackedFloat32Array()
	var full_path := folder.path_join(String(trees_block["file"]))
	var data := FileAccess.get_file_as_bytes(full_path)
	if data.size() != count * TREE_RECORD_BYTES:
		push_error("StylizedWorldManifest: %s byte size mismatch" % full_path)
		return PackedFloat32Array()
	return data.to_float32_array()


## Reads `piste_markers.bin` (`<4f`: x, y, z, difficulty_f32) into a PackedFloat32Array.
static func read_piste_markers_bin(
	folder: String, markers_block: Dictionary
) -> PackedFloat32Array:
	var count := int(markers_block.get("count", 0))
	if count <= 0:
		return PackedFloat32Array()
	var full_path := folder.path_join(String(markers_block.get("file", "")))
	var data := FileAccess.get_file_as_bytes(full_path)
	if data.size() != count * PISTE_MARKER_RECORD_BYTES:
		push_error("StylizedWorldManifest: %s byte size mismatch" % full_path)
		return PackedFloat32Array()
	return data.to_float32_array()


func _load(path: String, verify_hashes: bool) -> String:
	var text := FileAccess.get_file_as_string(path)
	if text.is_empty():
		var err := FileAccess.get_open_error()
		return "cannot read manifest (%s)" % error_string(err) if err != OK else "empty manifest"
	var json := JSON.new()
	if json.parse(text) != OK:
		return "invalid JSON at line %d: %s" % [json.get_error_line(), json.get_error_message()]
	if typeof(json.data) != TYPE_DICTIONARY:
		return "manifest root must be a JSON object"
	var root: Dictionary = json.data
	var problem := _validate_manifest_header(root)
	var wf := WorldFrame.new()
	if problem.is_empty():
		problem = wf.validate_and_build(root.get("world"))
	if not problem.is_empty():
		return problem

	base_dir = path.get_base_dir()
	profile = String(root["profile"])
	attribution = String(root["attribution"])
	world_sha256 = String(root["world_sha256"])
	world = wf

	roads_rivers_chunks.clear()
	roads_rivers_format = MESH_FORMAT
	transit.clear()
	buildings_format = MESH_FORMAT
	pistes.clear()
	piste_chunks.clear()
	piste_map_polylines.clear()
	piste_markers.clear()
	var steps := [
		_load_terrain(root.get("terrain"), verify_hashes),
		_load_surroundings(root.get("surroundings"), verify_hashes),
		_load_roads_rivers(root.get("roads_rivers"), verify_hashes),
		_load_buildings(root.get("buildings"), verify_hashes),
		_load_mesh_group("bridges", root.get("bridges"), bridge_chunks, verify_hashes),
		_load_infrastructure(root.get("infrastructure"), verify_hashes),
		_load_trees(root.get("trees"), verify_hashes),
		_load_landmarks(root.get("landmarks")),
		_load_transit(root.get("transit")),
		_load_pistes(root.get("pistes"), verify_hashes),
		_load_piste_markers(root.get("piste_markers"), verify_hashes),
	]
	var out_err := ""
	for step_err: String in steps:
		if not step_err.is_empty():
			out_err = step_err
			break
	return out_err


static func _validate_manifest_header(root: Dictionary) -> String:
	var err := ""
	if not _is_int_value(root.get("schema"), MANIFEST_SCHEMA):
		err = "manifest schema must be %d" % MANIFEST_SCHEMA
	elif typeof(root.get("profile")) != TYPE_STRING or String(root["profile"]) != PROFILE_NAME:
		err = "profile must be %s" % PROFILE_NAME
	elif not _is_sha256_hex(root.get("world_sha256")):
		err = "world_sha256 must be 64 hex chars"
	elif typeof(root.get("attribution")) != TYPE_STRING or String(root["attribution"]).is_empty():
		err = "attribution missing"
	return err


func _load_terrain(block: Variant, verify_hashes: bool) -> String:
	if typeof(block) != TYPE_DICTIONARY:
		return "terrain block missing"
	var b: Dictionary = block
	var err := _load_mesh_group("terrain", b, terrain_chunks, verify_hashes)
	if not err.is_empty():
		return err
	for i in terrain_chunks.size():
		var item: Dictionary = terrain_chunks[i]
		if item.has("col_file") and item["col_file"] != null:
			var col_err := _verify_col_entry("terrain.chunks[%d]" % i, item, verify_hashes)
			if not col_err.is_empty():
				return col_err
		if item.has("albedo_file") and item["albedo_file"] != null:
			var alb_err := _verify_albedo_entry("terrain.chunks[%d]" % i, item, verify_hashes)
			if not alb_err.is_empty():
				return alb_err
	return ""


func _load_roads_rivers(block: Variant, verify_hashes: bool) -> String:
	if block == null:
		roads_rivers_chunks.clear()
		roads_rivers_format = MESH_FORMAT
		return ""
	if typeof(block) != TYPE_DICTIONARY:
		return "roads_rivers must be an object"
	var b: Dictionary = block
	var fmt := String(b.get("format", ""))
	if not _is_supported_mesh_format(fmt, false, true):
		return "roads_rivers.format unsupported: %s" % fmt
	roads_rivers_format = fmt
	var vert_bytes := WATER_VERTEX_BYTES if fmt == WATER_MESH_FORMAT else MESH_VERTEX_BYTES
	return _load_mesh_group_with_stride(
		"roads_rivers", b, roads_rivers_chunks, verify_hashes, vert_bytes
	)


func _load_buildings(block: Variant, verify_hashes: bool) -> String:
	if typeof(block) != TYPE_DICTIONARY:
		return "buildings must be an object"
	var b: Dictionary = block
	var fmt := String(b.get("format", ""))
	if not _is_supported_mesh_format(fmt, true):
		return "buildings.format unsupported: %s" % fmt
	buildings_format = fmt
	var vert_bytes := CHALET_VERTEX_BYTES if fmt == CHALET_MESH_FORMAT else MESH_VERTEX_BYTES
	return _load_mesh_group_with_stride(
		"buildings", b, building_chunks, verify_hashes, vert_bytes
	)


func _load_surroundings(block: Variant, verify_hashes: bool) -> String:
	if block == null:
		surroundings = {}
		return ""
	if typeof(block) != TYPE_DICTIONARY:
		return "surroundings must be object or null"
	var b: Dictionary = block
	var fmt := String(b.get("format", ""))
	if not _is_supported_mesh_format(fmt, false):
		return "surroundings.format must be %s" % MESH_FORMAT
	var err := _verify_mesh_entry("surroundings", b, verify_hashes, MESH_VERTEX_BYTES)
	if not err.is_empty():
		return err
	surroundings = b.duplicate(true)
	return ""


func _load_optional_mesh_group(
	label: String, block: Variant, target: Array, verify_hashes: bool
) -> String:
	if block == null:
		target.clear()
		return ""
	return _load_mesh_group(label, block, target, verify_hashes)


func _load_mesh_group(
	label: String, block: Variant, target: Array, verify_hashes: bool
) -> String:
	if typeof(block) != TYPE_DICTIONARY:
		return "%s must be an object" % label
	var b: Dictionary = block
	var fmt := String(b.get("format", ""))
	if not _is_supported_mesh_format(fmt, false):
		return "%s.format must be %s" % [label, MESH_FORMAT]
	return _load_mesh_group_with_stride(label, b, target, verify_hashes, MESH_VERTEX_BYTES)


func _load_mesh_group_with_stride(
	label: String,
	b: Dictionary,
	target: Array,
	verify_hashes: bool,
	vert_bytes: int,
) -> String:
	var chunks: Variant = b.get("chunks")
	if typeof(chunks) != TYPE_ARRAY:
		return "%s.chunks must be an array" % label
	target.clear()
	for i in chunks.size():
		var item: Variant = chunks[i]
		if typeof(item) != TYPE_DICTIONARY:
			return "%s.chunks[%d] must be an object" % [label, i]
		var err := _verify_mesh_entry(
			"%s.chunks[%d]" % [label, i], item, verify_hashes, vert_bytes
		)
		if not err.is_empty():
			return err
		target.append((item as Dictionary).duplicate(true))
	return ""


func _load_infrastructure(block: Variant, verify_hashes: bool) -> String:
	var err := _load_mesh_group(
		"infrastructure", block, infrastructure_chunks, verify_hashes
	)
	if not err.is_empty():
		return err
	var markers: Variant = (block as Dictionary).get("cable_marker_positions")
	if typeof(markers) != TYPE_ARRAY:
		return "infrastructure.cable_marker_positions must be an array"
	var arr: Array = markers
	cable_marker_positions = PackedVector3Array()
	cable_marker_positions.resize(arr.size())
	for i in arr.size():
		var pt: Variant = arr[i]
		if typeof(pt) != TYPE_ARRAY or (pt as Array).size() != 3:
			return "cable_marker_positions[%d] must be [x, y, z]" % i
		var coords: Array = pt
		if (
			not _is_finite_num(coords[0])
			or not _is_finite_num(coords[1])
			or not _is_finite_num(coords[2])
		):
			return "cable_marker_positions[%d] must be finite" % i
		cable_marker_positions[i] = Vector3(
			float(coords[0]), float(coords[1]), float(coords[2])
		)
	return ""


func _load_trees(block: Variant, verify_hashes: bool) -> String:
	var err := ""
	if typeof(block) != TYPE_DICTIONARY:
		err = "trees block missing"
	else:
		var b: Dictionary = block
		if typeof(b.get("format")) != TYPE_STRING or String(b["format"]) != TREES_FORMAT:
			err = "trees.format must be %s" % TREES_FORMAT
		elif not _is_nonneg_int(b.get("count")):
			err = "trees.count must be >= 0"
		elif not _is_plain_rel_path(b.get("file")):
			err = "trees.file invalid"
		elif not _is_sha256_hex(b.get("sha256")):
			err = "trees.sha256 invalid"
		else:
			var expected_size := int(b["count"]) * TREE_RECORD_BYTES
			err = _verify_file_bytes_and_hash(
				"trees", String(b["file"]), expected_size, String(b["sha256"]), verify_hashes
			)
			if err.is_empty():
				trees = b.duplicate(true)
	return err


func _load_landmarks(entries: Variant) -> String:
	if typeof(entries) != TYPE_ARRAY:
		return "landmarks must be an array"
	landmarks.clear()
	var arr: Array = entries
	for i in arr.size():
		var err := _parse_one_landmark(arr[i], i)
		if not err.is_empty():
			return err
	return ""


func _load_transit(block: Variant) -> String:
	if block == null:
		transit = {}
		return ""
	if typeof(block) != TYPE_DICTIONARY:
		return "transit must be an object or null"
	var d: Dictionary = block
	for key in [
		"rail_routes",
		"gondola_routes",
		"pendelbahn_routes",
		"tricable_3s_routes",
		"chairlift_routes",
	]:
		if d.has(key) and d[key] != null and typeof(d[key]) != TYPE_ARRAY:
			return "transit.%s must be an array" % key
	transit = d.duplicate(true)
	return ""


func _load_pistes(block: Variant, verify_hashes: bool) -> String:
	if block == null:
		pistes.clear()
		piste_chunks.clear()
		piste_map_polylines.clear()
		return ""
	if typeof(block) != TYPE_DICTIONARY:
		return "pistes must be an object or null"
	var b: Dictionary = block
	var fmt := String(b.get("format", ""))
	if fmt != PISTE_MESH_FORMAT:
		return "pistes.format must be %s" % PISTE_MESH_FORMAT
	var err := _load_mesh_group_with_stride(
		"pistes", b, piste_chunks, verify_hashes, PISTE_VERTEX_BYTES
	)
	if not err.is_empty():
		return err
	var raw_polys: Variant = b.get("map_polylines", [])
	if raw_polys != null and typeof(raw_polys) != TYPE_ARRAY:
		return "pistes.map_polylines must be an array"
	piste_map_polylines = (raw_polys as Array).duplicate(true) if raw_polys is Array else []
	pistes = b.duplicate(true)
	return ""


func _load_piste_markers(block: Variant, verify_hashes: bool) -> String:
	if block == null:
		piste_markers.clear()
		return ""
	if typeof(block) != TYPE_DICTIONARY:
		return "piste_markers must be an object or null"
	var b: Dictionary = block
	var err := ""
	if typeof(b.get("format")) != TYPE_STRING or String(b["format"]) != PISTE_MARKERS_FORMAT:
		err = "piste_markers.format must be %s" % PISTE_MARKERS_FORMAT
	elif not _is_nonneg_int(b.get("count")):
		err = "piste_markers.count must be >= 0"
	elif not _is_plain_rel_path(b.get("file")):
		err = "piste_markers.file invalid"
	elif not _is_sha256_hex(b.get("sha256")):
		err = "piste_markers.sha256 invalid"
	else:
		var expected_size := int(b["count"]) * PISTE_MARKER_RECORD_BYTES
		err = _verify_file_bytes_and_hash(
			"piste_markers",
			String(b["file"]),
			expected_size,
			String(b["sha256"]),
			verify_hashes,
		)
		if err.is_empty():
			piste_markers = b.duplicate(true)
	return err


func _parse_one_landmark(item: Variant, i: int) -> String:
	var err := ""
	if typeof(item) != TYPE_DICTIONARY:
		return "landmarks[%d] must be an object" % i
	var lm: Dictionary = item
	var kind: Variant = lm.get("kind")
	var loc: Variant = lm.get("local")
	if typeof(lm.get("name")) != TYPE_STRING or String(lm["name"]).is_empty():
		err = "landmarks[%d].name invalid" % i
	elif typeof(kind) != TYPE_STRING or not (String(kind) in LANDMARK_KINDS):
		err = "landmarks[%d].kind invalid" % i
	elif not _is_finite_num(lm.get("elevation_m")):
		err = "landmarks[%d].elevation_m invalid" % i
	elif typeof(loc) != TYPE_ARRAY or (loc as Array).size() != 3:
		err = "landmarks[%d].local invalid" % i
	else:
		var coords: Array = loc
		if (
			not _is_finite_num(coords[0])
			or not _is_finite_num(coords[1])
			or not _is_finite_num(coords[2])
		):
			err = "landmarks[%d].local non-finite" % i
		else:
			landmarks.append({
				"elevation_m": int(lm["elevation_m"]),
				"kind": String(kind),
				"local": Vector3(float(coords[0]), float(coords[1]), float(coords[2])),
				"name": String(lm["name"]),
			})
	return err


func _verify_mesh_entry(
	where: String,
	entry: Dictionary,
	verify_hashes: bool,
	vert_bytes: int = MESH_VERTEX_BYTES,
) -> String:
	if not _is_nonneg_int(entry.get("vertices")) or int(entry.get("vertices", 0)) < 1:
		return "%s.vertices must be >= 1" % where
	if not _is_nonneg_int(entry.get("triangles")) or int(entry.get("triangles", 0)) < 1:
		return "%s.triangles must be >= 1" % where
	if not _is_plain_rel_path(entry.get("file")):
		return "%s.file invalid" % where
	if not _is_sha256_hex(entry.get("sha256")):
		return "%s.sha256 invalid" % where
	var expected_size := (
		int(entry["vertices"]) * vert_bytes
		+ int(entry["triangles"]) * MESH_TRIANGLE_BYTES
	)
	return _verify_file_bytes_and_hash(
		where, String(entry["file"]), expected_size, String(entry["sha256"]), verify_hashes
	)


func _verify_col_entry(where: String, entry: Dictionary, verify_hashes: bool) -> String:
	if not _is_plain_rel_path(entry.get("col_file")):
		return "%s.col_file invalid" % where
	var side := int(entry.get("col_side", DEFAULT_COL_SIDE))
	if side < 2:
		return "%s.col_side must be >= 2" % where
	var expected_size := side * side * 4
	var sha := String(entry.get("col_sha256", ""))
	if verify_hashes and not sha.is_empty() and not _is_sha256_hex(sha):
		return "%s.col_sha256 invalid" % where
	return _verify_file_bytes_and_hash(
		where,
		String(entry["col_file"]),
		expected_size,
		sha,
		verify_hashes and not sha.is_empty(),
	)


func _verify_albedo_entry(where: String, entry: Dictionary, verify_hashes: bool) -> String:
	var err := ""
	if not _is_plain_rel_path(entry.get("albedo_file")):
		err = "%s.albedo_file invalid" % where
	elif entry.has("albedo_width") and entry["albedo_width"] != null and (
		not _is_nonneg_int(entry["albedo_width"]) or int(entry["albedo_width"]) < 1
	):
		err = "%s.albedo_width must be >= 1" % where
	elif entry.has("albedo_rect_local") and entry["albedo_rect_local"] != null:
		err = _validate_albedo_rect(where, entry["albedo_rect_local"])

	if not err.is_empty():
		return err

	var full_path := base_dir.path_join(String(entry["albedo_file"]))
	if not FileAccess.file_exists(full_path):
		return "%s: missing file %s" % [where, full_path]
	var f := FileAccess.open(full_path, FileAccess.READ)
	if f == null:
		return "%s: cannot open %s" % [where, full_path]
	var size := f.get_length()
	f.close()
	if size <= 0:
		return "%s: empty albedo file %s" % [where, full_path]
	var sha := String(entry.get("albedo_sha256", ""))
	if not sha.is_empty() and not _is_sha256_hex(sha):
		err = "%s.albedo_sha256 invalid" % where
	elif verify_hashes and not sha.is_empty():
		var actual := FileAccess.get_sha256(full_path)
		if actual != sha.to_lower():
			err = "%s: %s SHA-256 %s != %s" % [where, full_path, actual, sha]
	return err


static func _validate_albedo_rect(where: String, rect_v: Variant) -> String:
	if typeof(rect_v) != TYPE_ARRAY or (rect_v as Array).size() != 4:
		return "%s.albedo_rect_local must be [x, z, w, h]" % where
	var arr: Array = rect_v
	for idx in 4:
		if not _is_finite_num(arr[idx]):
			return "%s.albedo_rect_local[%d] must be finite" % [where, idx]
	if float(arr[2]) <= 0.0 or float(arr[3]) <= 0.0:
		return "%s.albedo_rect_local width/height must be > 0" % where
	return ""


func _verify_file_bytes_and_hash(
	where: String,
	rel: String,
	expected_size: int,
	expected_sha256: String,
	verify_hashes: bool,
) -> String:
	var full_path := base_dir.path_join(rel)
	if not FileAccess.file_exists(full_path):
		return "%s: missing file %s" % [where, full_path]
	var f := FileAccess.open(full_path, FileAccess.READ)
	if f == null:
		return "%s: cannot open %s" % [where, full_path]
	var size := f.get_length()
	f.close()
	if size != expected_size:
		return "%s: %s size %d != %d" % [where, full_path, size, expected_size]
	if verify_hashes:
		var actual := FileAccess.get_sha256(full_path)
		if actual != expected_sha256.to_lower():
			return "%s: %s SHA-256 %s != %s" % [
				where, full_path, actual, expected_sha256
			]
	return ""


static func _is_supported_mesh_format(
	fmt: String, allow_chalet: bool, allow_water: bool = false, allow_piste: bool = false
) -> bool:
	if fmt == MESH_FORMAT or fmt == MESH_LEGACY_FORMAT:
		return true
	if allow_chalet and fmt == CHALET_MESH_FORMAT:
		return true
	if allow_water and fmt == WATER_MESH_FORMAT:
		return true
	return allow_piste and fmt == PISTE_MESH_FORMAT


static func _is_finite_num(value: Variant) -> bool:
	var t := typeof(value)
	return (t == TYPE_INT or t == TYPE_FLOAT) and is_finite(float(value))


static func _is_nonneg_int(value: Variant) -> bool:
	if not _is_finite_num(value):
		return false
	var num := float(value)
	return num >= 0.0 and floor(num) == num


static func _is_int_value(value: Variant, expected: int) -> bool:
	return _is_nonneg_int(value) and int(value) == expected


static func _is_plain_rel_path(value: Variant) -> bool:
	if typeof(value) != TYPE_STRING:
		return false
	var s := String(value)
	return not s.is_empty() and not s.begins_with("/") and not s.contains("..")


static func _is_sha256_hex(value: Variant) -> bool:
	if typeof(value) != TYPE_STRING:
		return false
	var s := String(value)
	if s.length() != 64:
		return false
	for i in 64:
		var code := s.unicode_at(i)
		var is_digit := code >= 48 and code <= 57
		var is_hex := (code >= 97 and code <= 102) or (code >= 65 and code <= 70)
		if not (is_digit or is_hex):
			return false
	return true
