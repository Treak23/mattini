class_name AzWorldConfig
extends RefCounted
## Air Zermatt world coordinate reader (CLAUDE.md Hard Rule 4; brain.md H5).
##
## Reads res://assets/generated/manifest.json when present, or falls back to
## ../../config/world.json. Subtracts the LV95 origin in 64-bit float before
## constructing any 32-bit Vector3.

const MANIFEST_PATH := "res://assets/generated/manifest.json"
const WORLD_CONFIG_FALLBACK := "res://../../config/world.json"
const WORLD_SCHEMA := 1
const CRS := {"horizontal": "EPSG:2056", "vertical": "EPSG:5728"}
const SOURCE_AXES := ["e", "n", "h"]
const GAME_AXES := ["x", "y", "z"]
const UNBUILT_ERROR := "AzWorldConfig: not initialized (call load_default or from_path)"

var origin_e := NAN
var origin_n := NAN
var height_offset := NAN
var _source_index := PackedInt32Array([0, 0, 0])
var _sign := PackedFloat64Array([0.0, 0.0, 0.0])
var _built := false


static func load_default() -> AzWorldConfig:
	if FileAccess.file_exists(MANIFEST_PATH):
		var from_manifest := from_path(MANIFEST_PATH)
		if from_manifest != null:
			return from_manifest
	return from_path(WORLD_CONFIG_FALLBACK)


static func from_path(path: String) -> AzWorldConfig:
	var text := FileAccess.get_file_as_string(path)
	if text.is_empty():
		var err := FileAccess.get_open_error()
		push_error("AzWorldConfig: cannot read %s (%s)" % [path, error_string(err)])
		return null
	var json := JSON.new()
	if json.parse(text) != OK:
		push_error(
			"AzWorldConfig: invalid JSON in %s line %d: %s"
			% [path, json.get_error_line(), json.get_error_message()]
		)
		return null
	var cfg := AzWorldConfig.new()
	var problem := cfg._parse_root(json.data)
	if not problem.is_empty():
		push_error("AzWorldConfig: %s: %s" % [path, problem])
		return null
	cfg._built = true
	return cfg


func is_valid() -> bool:
	return _built


func to_local(e: float, n: float, h: float) -> Vector3:
	if not _built:
		push_error(UNBUILT_ERROR)
		return Vector3(NAN, NAN, NAN)
	# 64-bit subtraction first so large LV95 coordinates do not lose precision in 32-bit Vector3.
	var source := PackedFloat64Array([e - origin_e, n - origin_n, h - height_offset])
	return Vector3(
		_sign[0] * source[_source_index[0]],
		_sign[1] * source[_source_index[1]],
		_sign[2] * source[_source_index[2]],
	)


func to_lv95(p: Vector3) -> PackedFloat64Array:
	if not _built:
		push_error(UNBUILT_ERROR)
		return PackedFloat64Array([NAN, NAN, NAN])
	var source := PackedFloat64Array([0.0, 0.0, 0.0])
	for axis in GAME_AXES.size():
		source[_source_index[axis]] = _sign[axis] * float(p[axis])
	return PackedFloat64Array(
		[source[0] + origin_e, source[1] + origin_n, source[2] + height_offset]
	)


func _parse_root(data: Variant) -> String:
	if typeof(data) != TYPE_DICTIONARY:
		return "root is not a JSON object"
	var root: Dictionary = data
	if root.has("world") and typeof(root["world"]) == TYPE_DICTIONARY:
		return _read_world(root["world"])
	return _read_world(root)


func _read_world(world: Dictionary) -> String:
	if not _is_number(world.get("schema")) or int(world["schema"]) != WORLD_SCHEMA:
		return "world schema must be %d, found %s" % [WORLD_SCHEMA, world.get("schema")]
	if typeof(world.get("crs")) != TYPE_DICTIONARY or world["crs"] != CRS:
		return "world crs mismatch: %s" % [world.get("crs")]
	var origin_err := _read_origin(world.get("origin_lv95"), world.get("height_offset_m"))
	if not origin_err.is_empty():
		return origin_err
	return _read_axes(world.get("axes"))


func _read_origin(origin: Variant, offset: Variant) -> String:
	if typeof(origin) != TYPE_DICTIONARY:
		return "origin_lv95 must be an object"
	for key in ["e", "n"]:
		if not _is_finite_number(origin.get(key)):
			return "origin_lv95.%s must be finite" % key
	if not _is_finite_number(offset):
		return "height_offset_m must be finite"
	origin_e = float(origin["e"])
	origin_n = float(origin["n"])
	height_offset = float(offset)
	return ""


func _read_axes(axes: Variant) -> String:
	if typeof(axes) != TYPE_DICTIONARY or axes.size() != GAME_AXES.size():
		return "axes must map x, y, z"
	var used := {}
	for axis in GAME_AXES.size():
		var spec: Variant = axes.get(GAME_AXES[axis])
		if (
			typeof(spec) != TYPE_STRING
			or spec.length() != 2
			or spec[0] not in ["+", "-"]
			or spec[1] not in SOURCE_AXES
		):
			return "axes.%s invalid: %s" % [GAME_AXES[axis], spec]
		_sign[axis] = 1.0 if spec[0] == "+" else -1.0
		_source_index[axis] = SOURCE_AXES.find(spec[1])
		used[spec[1]] = true
	if used.size() != SOURCE_AXES.size():
		return "axes must use each of e, n, h once"
	if not is_equal_approx(_determinant(), 1.0):
		return "axes determinant must be +1 (proper rotation)"
	return ""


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


static func _is_number(value: Variant) -> bool:
	return typeof(value) == TYPE_FLOAT or typeof(value) == TYPE_INT


static func _is_finite_number(value: Variant) -> bool:
	return _is_number(value) and is_finite(float(value))
