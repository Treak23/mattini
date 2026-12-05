class_name TransitAnimator
extends Node3D
## Animates batched MultiMeshInstance3D GGB/MGB trains, gondolas, and Pendelbahns
## along 3D splines parsed from `manifest["transit"]` or mock route arrays.

const TRANSIT_GLB_DIR := "res://assets/models/transit"
const TRAIN_CAR_GLB := "res://assets/models/transit/train_car.glb"
const GONDOLA_CABIN_GLB := "res://assets/models/transit/gondola_cabin.glb"
const PENDELBAHN_CABIN_GLB := "res://assets/models/transit/pendelbahn_cabin.glb"
const TRICABLE_3S_CABIN_GLB := "res://assets/models/transit/tricable_3s_cabin.glb"
const CHAIRLIFT_GLB := "res://assets/models/transit/chairlift.glb"

const TRAIN_CAR_SPACING_M := 12.8
const GONDOLA_LATERAL_OFFSET_M := 1.4
const GONDOLA_CABIN_SPACING_M := 115.0
const GONDOLA_SPEED_MPS := 5.6
const TRICABLE_3S_LATERAL_OFFSET_M := 2.4
const TRICABLE_3S_CABIN_SPACING_M := 260.0
const TRICABLE_3S_SPEED_MPS := 7.5
const CHAIRLIFT_LATERAL_OFFSET_M := 1.4
const CHAIRLIFT_SPACING_M := 55.0
const CHAIRLIFT_SPEED_MPS := 5.0
const PENDELBAHN_LATERAL_OFFSET_M := 3.2
const PENDELBAHN_SPEED_MPS := 9.2
const TRAIN_SPEED_COG_MPS := 7.8
const TRAIN_SPEED_VALLEY_MPS := 12.2

const _TRANSIT_SHADER_CODE := """
shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, diffuse_burley, specular_schlick_ggx;

uniform float night_factor : hint_range(0.0, 1.0) = 0.0;

varying flat vec3 v_col;
varying flat float v_is_window;

vec3 srgb_to_linear(vec3 c) {
	return mix(
		pow((c + 0.055) / 1.055, vec3(2.4)),
		c / 12.92,
		lessThanEqual(c, vec3(0.04045))
	);
}

void vertex() {
	vec3 c = COLOR.rgb;
	if (!OUTPUT_IS_SRGB) {
		c = srgb_to_linear(c);
	}
	v_col = c;
	v_is_window = UV.x;
}

void fragment() {
	vec3 face_n = cross(dFdx(VERTEX), dFdy(VERTEX));
	float n_len = length(face_n);
	if (n_len > 1e-6) {
		face_n /= n_len;
		if (dot(face_n, NORMAL) < 0.0) {
			face_n = -face_n;
		}
		NORMAL = face_n;
	}
	if (v_is_window > 0.5) {
		vec3 day_glass = vec3(0.05, 0.08, 0.12);
		vec3 warm_cabin = vec3(1.0, 0.72, 0.34);
		ALBEDO = mix(day_glass, warm_cabin, night_factor * 0.85);
		ROUGHNESS = mix(0.14, 0.30, night_factor);
		SPECULAR = 0.85;
		EMISSION = warm_cabin * night_factor * 2.2;
	} else {
		ALBEDO = v_col;
		ROUGHNESS = 0.45;
		SPECULAR = 0.42;
		METALLIC = 0.15;
		EMISSION = vec3(0.0);
	}
}
"""

var _sim_time: float = 0.0
var _train_material: ShaderMaterial = null
var _cable_cabin_material: ShaderMaterial = null

var _rail_routes: Array[Dictionary] = []
var _gondola_routes: Array[Dictionary] = []
var _pendelbahn_routes: Array[Dictionary] = []
var _tricable_3s_routes: Array[Dictionary] = []
var _chairlift_routes: Array[Dictionary] = []

var _train_units: Array[Dictionary] = []
var _gondola_units: Array[Dictionary] = []
var _pendelbahn_units: Array[Dictionary] = []
var _tricable_3s_units: Array[Dictionary] = []
var _chairlift_units: Array[Dictionary] = []

var _train_mmi: MultiMeshInstance3D = null
var _gondola_mmi: MultiMeshInstance3D = null
var _pendelbahn_mmi: MultiMeshInstance3D = null
var _tricable_3s_mmi: MultiMeshInstance3D = null
var _chairlift_mmi: MultiMeshInstance3D = null

var _train_buf := PackedFloat32Array()
var _gondola_buf := PackedFloat32Array()
var _pendelbahn_buf := PackedFloat32Array()
var _tricable_3s_buf := PackedFloat32Array()
var _chairlift_buf := PackedFloat32Array()
var _train_colors: Array[Color] = []
var _gondola_colors: Array[Color] = []
var _pendelbahn_colors: Array[Color] = []
var _tricable_3s_colors: Array[Color] = []
var _chairlift_colors: Array[Color] = []


func _init() -> void:
	physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF


func _ready() -> void:
	physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
	set_process(true)


func _process(delta: float) -> void:
	advance(delta)


## Loads all transit and 4-class aerialway routes from `manifest["transit"]`.
func load_from_manifest_dict(transit_dict: Dictionary) -> int:
	var rails: Variant = transit_dict.get("rail_routes", [])
	var gondolas: Variant = transit_dict.get("gondola_routes", [])
	var pendels: Variant = transit_dict.get("pendelbahn_routes", [])
	var tricable: Variant = transit_dict.get("tricable_3s_routes", [])
	var chairs: Variant = transit_dict.get("chairlift_routes", [])
	return setup_from_routes(
		rails if rails is Array else [],
		gondolas if gondolas is Array else [],
		pendels if pendels is Array else [],
		tricable if tricable is Array else [],
		chairs if chairs is Array else [],
	)


## Builds batched MultiMesh instances directly from route arrays (supports mock test splines).
func setup_from_routes(
	rail: Array,
	gondola: Array,
	pendelbahn: Array,
	tricable_3s: Array = [],
	chairlift: Array = [],
) -> int:
	clear_transit()
	_ensure_material()

	_rail_routes = _parse_routes(rail, true)
	_gondola_routes = _parse_routes(gondola, false)
	_pendelbahn_routes = _parse_routes(pendelbahn, false)
	_tricable_3s_routes = _parse_routes(tricable_3s, false)
	_chairlift_routes = _parse_routes(chairlift, false)

	_build_trains()
	_build_gondolas()
	_build_tricable_3s()
	_build_chairlifts()
	_build_pendelbahns()
	advance(0.0)
	return (
		_rail_routes.size()
		+ _gondola_routes.size()
		+ _pendelbahn_routes.size()
		+ _tricable_3s_routes.size()
		+ _chairlift_routes.size()
	)


## Clears all spawned transit MultiMeshes and route state.
func clear_transit() -> void:
	for child in get_children():
		remove_child(child)
		child.queue_free()
	_rail_routes.clear()
	_gondola_routes.clear()
	_pendelbahn_routes.clear()
	_tricable_3s_routes.clear()
	_chairlift_routes.clear()
	_train_units.clear()
	_gondola_units.clear()
	_pendelbahn_units.clear()
	_tricable_3s_units.clear()
	_chairlift_units.clear()
	_train_mmi = null
	_gondola_mmi = null
	_pendelbahn_mmi = null
	_tricable_3s_mmi = null
	_chairlift_mmi = null
	_train_buf = PackedFloat32Array()
	_gondola_buf = PackedFloat32Array()
	_pendelbahn_buf = PackedFloat32Array()
	_tricable_3s_buf = PackedFloat32Array()
	_chairlift_buf = PackedFloat32Array()
	_train_colors.clear()
	_gondola_colors.clear()
	_pendelbahn_colors.clear()
	_tricable_3s_colors.clear()
	_chairlift_colors.clear()


## Advances all trains and 4-class aerialways by [param delta] seconds.
func advance(delta: float) -> void:
	_sim_time += maxf(delta, 0.0)
	_update_trains()
	_update_circulating_units(
		_gondola_units, _gondola_routes, _gondola_buf, _gondola_colors,
		_gondola_mmi, GONDOLA_LATERAL_OFFSET_M,
	)
	_update_circulating_units(
		_tricable_3s_units, _tricable_3s_routes, _tricable_3s_buf, _tricable_3s_colors,
		_tricable_3s_mmi, TRICABLE_3S_LATERAL_OFFSET_M,
	)
	_update_circulating_units(
		_chairlift_units, _chairlift_routes, _chairlift_buf, _chairlift_colors,
		_chairlift_mmi, CHAIRLIFT_LATERAL_OFFSET_M,
	)
	_update_pendelbahns()


## Updates window glow on the train ShaderMaterial; aerialways stay dark at night.
func set_night_factor(nf: float) -> void:
	_ensure_material()
	_train_material.set_shader_parameter("night_factor", clampf(nf, 0.0, 1.0))
	_cable_cabin_material.set_shader_parameter("night_factor", 0.0)


## Returns the train ShaderMaterial so `DayNightController` can register it.
func get_transit_material() -> ShaderMaterial:
	_ensure_material()
	return _train_material


## Returns the train ShaderMaterial (`night_factor` driven by DayNightController).
func get_train_material() -> ShaderMaterial:
	_ensure_material()
	return _train_material


## Returns the cable cabin ShaderMaterial (`night_factor` locked at 0.0).
func get_cable_cabin_material() -> ShaderMaterial:
	_ensure_material()
	return _cable_cabin_material


func get_route_counts() -> Dictionary:
	return {
		"rail": _rail_routes.size(),
		"gondola": _gondola_routes.size(),
		"pendelbahn": _pendelbahn_routes.size(),
		"tricable_3s": _tricable_3s_routes.size(),
		"chairlift": _chairlift_routes.size(),
	}


func get_train_count() -> int:
	return _train_units.size()


func get_gondola_count() -> int:
	return _gondola_units.size()


func get_pendelbahn_count() -> int:
	return _pendelbahn_units.size()


func get_tricable_3s_count() -> int:
	return _tricable_3s_units.size()


func get_chairlift_count() -> int:
	return _chairlift_units.size()


func get_train_multimesh() -> MultiMeshInstance3D:
	return _train_mmi


func get_gondola_multimesh() -> MultiMeshInstance3D:
	return _gondola_mmi


func get_pendelbahn_multimesh() -> MultiMeshInstance3D:
	return _pendelbahn_mmi


func get_tricable_3s_multimesh() -> MultiMeshInstance3D:
	return _tricable_3s_mmi


func get_chairlift_multimesh() -> MultiMeshInstance3D:
	return _chairlift_mmi


## Reads the live instance origin directly from the MultiMesh PackedFloat32Array buffer.
static func get_buffered_position(mmi: MultiMeshInstance3D, idx: int) -> Vector3:
	if mmi == null or mmi.multimesh == null:
		return Vector3.ZERO
	var buf := mmi.multimesh.buffer
	var b := idx * 16
	if b + 11 >= buf.size():
		return Vector3.ZERO
	return Vector3(buf[b + 3], buf[b + 7], buf[b + 11])


func _ensure_material() -> void:
	var shader: Shader = null
	if _train_material == null or _cable_cabin_material == null:
		shader = Shader.new()
		shader.code = _TRANSIT_SHADER_CODE
	if _train_material == null:
		_train_material = ShaderMaterial.new()
		_train_material.shader = shader
	if _cable_cabin_material == null:
		_cable_cabin_material = ShaderMaterial.new()
		_cable_cabin_material.shader = shader
		_cable_cabin_material.set_shader_parameter("night_factor", 0.0)


func _parse_routes(raw_routes: Array, is_rail: bool) -> Array[Dictionary]:
	var parsed: Array[Dictionary] = []
	for raw in raw_routes:
		if not (raw is Dictionary):
			continue
		var rd: Dictionary = raw
		var raw_pts: Variant = rd.get("points", [])
		if not (raw_pts is Array):
			continue
		var pts := PackedVector3Array()
		for p in (raw_pts as Array):
			var v := _to_vec3(p)
			if is_finite(v.x) and (pts.is_empty() or pts[pts.size() - 1].distance_to(v) > 0.25):
				pts.append(v)
		if pts.size() < 2:
			continue

		var cum := PackedFloat32Array()
		cum.resize(pts.size())
		cum[0] = 0.0
		var total_len := 0.0
		for i in range(1, pts.size()):
			total_len += pts[i - 1].distance_to(pts[i])
			cum[i] = total_len
		if total_len < 15.0:
			continue

		parsed.append({
			"id": String(rd.get("id", "route_%d" % parsed.size())),
			"name": String(rd.get("name", "")),
			"is_cog": bool(rd.get("is_cog", false)) if is_rail else false,
			"points": pts,
			"cum_dist": cum,
			"length_m": total_len,
		})
	return parsed


func _build_trains() -> void:
	if _rail_routes.is_empty():
		return
	var car_colors: Array[Color] = []
	for r_idx in _rail_routes.size():
		var route := _rail_routes[r_idx]
		var len_m: float = route["length_m"]
		if len_m < 80.0:
			continue
		var train_count := clampi(int(floor(len_m / 2400.0)) + 1, 1, 4)
		var speed := TRAIN_SPEED_COG_MPS if bool(route["is_cog"]) else TRAIN_SPEED_VALLEY_MPS
		var col := (
			Color(0.84, 0.11, 0.14)
			if bool(route["is_cog"])
			else Color(0.92, 0.14, 0.16)
		)
		for t_idx in train_count:
			var phase := (float(t_idx) + 0.35) / float(train_count)
			_train_units.append({
				"route_idx": r_idx,
				"phase": phase,
				"speed": speed,
				"car_start": car_colors.size(),
			})
			for _car in 3:
				car_colors.append(col)

	if car_colors.is_empty():
		return

	_train_colors = car_colors
	_train_buf.resize(car_colors.size() * 16)
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.mesh = _load_glb_mesh_or_fallback(TRAIN_CAR_GLB, _build_train_car_mesh())
	mm.instance_count = car_colors.size()

	_train_mmi = MultiMeshInstance3D.new()
	_train_mmi.name = "TrainCarsMultiMesh"
	_train_mmi.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
	_train_mmi.multimesh = mm
	_train_mmi.material_override = _train_material
	add_child(_train_mmi)


func _build_gondolas() -> void:
	var built := _build_circulating_aerialway(
		_gondola_routes,
		GONDOLA_CABIN_SPACING_M,
		GONDOLA_SPEED_MPS,
		4,
		48,
		"GondolasMultiMesh",
		GONDOLA_CABIN_GLB,
		_build_gondola_cabin_mesh(),
		func(idx: int) -> Color:
			return Color(0.82, 0.12, 0.15) if (idx % 3 != 0) else Color(0.22, 0.25, 0.30),
	)
	if built.is_empty():
		return
	_gondola_units = built["units"]
	_gondola_colors = built["colors"]
	_gondola_buf = built["buf"]
	_gondola_mmi = built["mmi"]


func _build_tricable_3s() -> void:
	var built := _build_circulating_aerialway(
		_tricable_3s_routes,
		TRICABLE_3S_CABIN_SPACING_M,
		TRICABLE_3S_SPEED_MPS,
		4,
		32,
		"Tricable3SMultiMesh",
		TRICABLE_3S_CABIN_GLB,
		_build_tricable_3s_cabin_mesh(),
		func(idx: int) -> Color:
			return Color(0.20, 0.22, 0.26) if (idx % 5 != 0) else Color(0.62, 0.14, 0.16),
	)
	if built.is_empty():
		return
	_tricable_3s_units = built["units"]
	_tricable_3s_colors = built["colors"]
	_tricable_3s_buf = built["buf"]
	_tricable_3s_mmi = built["mmi"]


func _build_chairlifts() -> void:
	var built := _build_circulating_aerialway(
		_chairlift_routes,
		CHAIRLIFT_SPACING_M,
		CHAIRLIFT_SPEED_MPS,
		6,
		72,
		"ChairliftsMultiMesh",
		CHAIRLIFT_GLB,
		_build_chairlift_mesh(),
		func(idx: int) -> Color:
			return Color(0.18, 0.22, 0.28) if (idx % 2 == 0) else Color(0.78, 0.16, 0.16),
	)
	if built.is_empty():
		return
	_chairlift_units = built["units"]
	_chairlift_colors = built["colors"]
	_chairlift_buf = built["buf"]
	_chairlift_mmi = built["mmi"]


func _build_circulating_aerialway(
	routes: Array[Dictionary],
	spacing_m: float,
	speed_mps: float,
	min_count: int,
	max_count: int,
	mmi_name: String,
	glb_path: String,
	fallback_mesh: ArrayMesh,
	color_fn: Callable,
) -> Dictionary:
	if routes.is_empty():
		return {}
	var units: Array[Dictionary] = []
	var colors: Array[Color] = []
	for r_idx in routes.size():
		var route := routes[r_idx]
		var loop_len: float = float(route["length_m"]) * 2.0
		var count := clampi(int(floor(loop_len / spacing_m)), min_count, max_count)
		for idx in count:
			units.append({
				"route_idx": r_idx,
				"phase": float(idx) / float(count),
				"speed": speed_mps,
				"inst_idx": colors.size(),
			})
			colors.append(color_fn.call(idx))

	if colors.is_empty():
		return {}

	var buf := PackedFloat32Array()
	buf.resize(colors.size() * 16)
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.mesh = _load_glb_mesh_or_fallback(glb_path, fallback_mesh)
	mm.instance_count = colors.size()

	var mmi := MultiMeshInstance3D.new()
	mmi.name = mmi_name
	mmi.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
	mmi.multimesh = mm
	mmi.material_override = _cable_cabin_material
	add_child(mmi)
	return {"units": units, "colors": colors, "buf": buf, "mmi": mmi}


func _build_pendelbahns() -> void:
	if _pendelbahn_routes.is_empty():
		return
	var cabin_colors: Array[Color] = []
	for r_idx in _pendelbahn_routes.size():
		var phase_offset := fmod(float(r_idx) * 0.31, 1.0)
		for side in [-1.0, 1.0]:
			_pendelbahn_units.append({
				"route_idx": r_idx,
				"side": side,
				"phase_offset": phase_offset,
				"speed": PENDELBAHN_SPEED_MPS,
				"inst_idx": cabin_colors.size(),
			})
			cabin_colors.append(Color(0.86, 0.14, 0.16))

	if cabin_colors.is_empty():
		return

	_pendelbahn_colors = cabin_colors
	_pendelbahn_buf.resize(cabin_colors.size() * 16)
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.mesh = _load_glb_mesh_or_fallback(PENDELBAHN_CABIN_GLB, _build_pendelbahn_cabin_mesh())
	mm.instance_count = cabin_colors.size()

	_pendelbahn_mmi = MultiMeshInstance3D.new()
	_pendelbahn_mmi.name = "PendelbahnMultiMesh"
	_pendelbahn_mmi.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
	_pendelbahn_mmi.multimesh = mm
	_pendelbahn_mmi.material_override = _cable_cabin_material
	add_child(_pendelbahn_mmi)


func _update_trains() -> void:
	if _train_mmi == null:
		return
	for unit in _train_units:
		var route := _rail_routes[int(unit["route_idx"])]
		var len_m: float = route["length_m"]
		var usable := maxf(len_m - TRAIN_CAR_SPACING_M * 2.4, 10.0)
		var cycle_period := (usable * 2.0) / maxf(float(unit["speed"]), 1.0)
		var u := fposmod(float(unit["phase"]) + _sim_time / cycle_period, 1.0)
		# Smooth ping-pong with gentle station dwell
		var dist_frac := 0.5 - 0.5 * cos(u * TAU)
		var center_dist := TRAIN_CAR_SPACING_M * 1.2 + dist_frac * usable
		var car_start := int(unit["car_start"])
		for c_i in 3:
			var offset := (float(c_i) - 1.0) * TRAIN_CAR_SPACING_M
			var d := clampf(center_dist + offset, 0.0, len_m)
			var sample := _sample_route(route, d)
			var tangent: Vector3 = sample["tangent"]
			if u >= 0.5:
				tangent = -tangent
			var basis := _basis_along_tangent(tangent)
			var pos := (sample["position"] as Vector3) + Vector3(0.0, 0.25, 0.0)
			var idx := car_start + c_i
			_write_mm_entry(_train_buf, idx, basis, pos, _train_colors[idx])
	_train_mmi.multimesh.buffer = _train_buf


func _update_circulating_units(
	units: Array[Dictionary],
	routes: Array[Dictionary],
	buf: PackedFloat32Array,
	colors: Array[Color],
	mmi: MultiMeshInstance3D,
	lateral_offset_m: float,
) -> void:
	if mmi == null:
		return
	for unit in units:
		var route := routes[int(unit["route_idx"])]
		var len_m: float = route["length_m"]
		var loop_len := len_m * 2.0
		var u := fposmod(
			float(unit["phase"]) + (_sim_time * float(unit["speed"])) / maxf(loop_len, 1.0),
			1.0,
		)
		var d: float
		var side_sign: float
		var dir_sign: float
		if u < 0.5:
			d = (u * 2.0) * len_m
			side_sign = 1.0
			dir_sign = 1.0
		else:
			d = (1.0 - (u - 0.5) * 2.0) * len_m
			side_sign = -1.0
			dir_sign = -1.0

		var sample := _sample_route(route, d)
		var tangent := (sample["tangent"] as Vector3) * dir_sign
		var horiz := Vector3(tangent.x, 0.0, tangent.z)
		if horiz.length_squared() < 1e-6:
			horiz = Vector3.FORWARD
		else:
			horiz = horiz.normalized()
		var right := horiz.cross(Vector3.UP).normalized()
		var pos := (sample["position"] as Vector3) + right * (side_sign * lateral_offset_m)
		var basis := Basis.looking_at(horiz, Vector3.UP)
		var idx := int(unit["inst_idx"])
		_write_mm_entry(buf, idx, basis, pos, colors[idx])
	mmi.multimesh.buffer = buf


func _update_pendelbahns() -> void:
	if _pendelbahn_mmi == null:
		return
	for unit in _pendelbahn_units:
		var route := _pendelbahn_routes[int(unit["route_idx"])]
		var len_m: float = route["length_m"]
		var side: float = unit["side"]
		var cycle_period := (len_m * 2.0) / maxf(float(unit["speed"]), 1.0)
		var phase := fposmod(float(unit["phase_offset"]) + _sim_time / maxf(cycle_period, 1.0), 1.0)
		if side < 0.0:
			phase = fposmod(phase + 0.5, 1.0)
		var u := 0.5 - 0.5 * cos(phase * TAU)
		var d := clampf(u * len_m, 0.0, len_m)
		var sample := _sample_route(route, d)
		var tangent: Vector3 = sample["tangent"]
		if phase >= 0.5:
			tangent = -tangent
		var horiz := Vector3(tangent.x, 0.0, tangent.z)
		if horiz.length_squared() < 1e-6:
			horiz = Vector3.FORWARD
		else:
			horiz = horiz.normalized()
		var right := horiz.cross(Vector3.UP).normalized()
		var pos := (sample["position"] as Vector3) + right * (side * PENDELBAHN_LATERAL_OFFSET_M)
		var basis := Basis.looking_at(horiz, Vector3.UP)
		var idx := int(unit["inst_idx"])
		_write_mm_entry(_pendelbahn_buf, idx, basis, pos, _pendelbahn_colors[idx])
	_pendelbahn_mmi.multimesh.buffer = _pendelbahn_buf


static func _write_mm_entry(
	buf: PackedFloat32Array, idx: int, basis: Basis, pos: Vector3, col: Color
) -> void:
	var b := idx * 16
	buf[b + 0] = basis.x.x
	buf[b + 1] = basis.y.x
	buf[b + 2] = basis.z.x
	buf[b + 3] = pos.x
	buf[b + 4] = basis.x.y
	buf[b + 5] = basis.y.y
	buf[b + 6] = basis.z.y
	buf[b + 7] = pos.y
	buf[b + 8] = basis.x.z
	buf[b + 9] = basis.y.z
	buf[b + 10] = basis.z.z
	buf[b + 11] = pos.z
	buf[b + 12] = col.r
	buf[b + 13] = col.g
	buf[b + 14] = col.b
	buf[b + 15] = col.a


static func _sample_route(route: Dictionary, dist_m: float) -> Dictionary:
	var pts: PackedVector3Array = route["points"]
	var cum: PackedFloat32Array = route["cum_dist"]
	var total: float = route["length_m"]
	var d := clampf(dist_m, 0.0, total)
	if pts.size() < 2:
		return {"position": Vector3.ZERO, "tangent": Vector3.FORWARD}

	var lo := 0
	var hi := cum.size() - 2
	while lo < hi:
		var mid := (lo + hi + 1) >> 1
		if cum[mid] <= d:
			lo = mid
		else:
			hi = mid - 1

	var d0 := cum[lo]
	var d1 := cum[lo + 1]
	var seg_len := maxf(d1 - d0, 1e-4)
	var t := clampf((d - d0) / seg_len, 0.0, 1.0)
	var p0 := pts[lo]
	var p1 := pts[lo + 1]
	var tangent := (p1 - p0).normalized()
	return {"position": p0.lerp(p1, t), "tangent": tangent}


static func _basis_along_tangent(tangent: Vector3) -> Basis:
	var fwd := tangent.normalized() if tangent.length_squared() > 1e-6 else Vector3.FORWARD
	var up := Vector3.UP
	if absf(fwd.dot(up)) > 0.98:
		up = Vector3.RIGHT
	return Basis.looking_at(fwd, up)


static func _to_vec3(v: Variant) -> Vector3:
	if v is Vector3:
		return v as Vector3
	if v is Array and (v as Array).size() >= 3:
		var arr: Array = v
		return Vector3(float(arr[0]), float(arr[1]), float(arr[2]))
	return Vector3(NAN, NAN, NAN)


static func _load_glb_mesh_or_fallback(glb_path: String, fallback: ArrayMesh) -> ArrayMesh:
	if ResourceLoader.exists(glb_path):
		var packed := ResourceLoader.load(glb_path) as PackedScene
		if packed != null:
			var inst := packed.instantiate()
			if inst != null:
				var found := _find_first_mesh(inst)
				inst.free()
				if found != null and found is ArrayMesh:
					return found as ArrayMesh
	return fallback


static func _find_first_mesh(node: Node) -> Mesh:
	if node is MeshInstance3D and (node as MeshInstance3D).mesh != null:
		return (node as MeshInstance3D).mesh
	for child in node.get_children():
		var m := _find_first_mesh(child)
		if m != null:
			return m
	return null


static func _build_train_car_mesh() -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_smooth_group(-1)
	var red_tint := Color(1.0, 1.0, 1.0, 1.0)
	var white_band := Color(0.96, 0.96, 0.97, 1.0)
	var roof_grey := Color(0.72, 0.75, 0.78, 1.0)
	var bogie_dark := Color(0.18, 0.20, 0.23, 1.0)
	var win_col := Color(0.10, 0.14, 0.20, 1.0)

	# Bogies
	_add_box(st, Vector3(0.0, 0.35, -3.6), Vector3(2.1, 0.55, 2.2), bogie_dark, false)
	_add_box(st, Vector3(0.0, 0.35, 3.6), Vector3(2.1, 0.55, 2.2), bogie_dark, false)
	# Red body lower & upper panels
	_add_box(st, Vector3(0.0, 1.25, 0.0), Vector3(2.55, 1.25, 11.6), red_tint, false)
	# Crisp Swiss white livery stripe
	_add_box(st, Vector3(0.0, 1.48, 0.0), Vector3(2.58, 0.32, 11.55), white_band, false)
	# Window belt (UV.x = 1.0 -> glowing glass at night)
	_add_box(st, Vector3(0.0, 2.22, 0.0), Vector3(2.52, 0.78, 10.6), win_col, true)
	# Roof + HVAC pods
	_add_box(st, Vector3(0.0, 2.84, 0.0), Vector3(2.42, 0.42, 11.3), roof_grey, false)
	_add_box(st, Vector3(0.0, 3.16, -2.5), Vector3(1.4, 0.22, 1.8), roof_grey, false)
	_add_box(st, Vector3(0.0, 3.16, 2.5), Vector3(1.4, 0.22, 1.8), roof_grey, false)
	st.generate_normals()
	return st.commit()


static func _build_gondola_cabin_mesh() -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_smooth_group(-1)
	var frame_col := Color(1.0, 1.0, 1.0, 1.0)
	var steel := Color(0.28, 0.30, 0.34, 1.0)
	var glass := Color(0.12, 0.16, 0.22, 1.0)

	# Grip + curved hanger arm down from cable origin (y=0)
	_add_box(st, Vector3(0.0, 0.0, 0.0), Vector3(0.35, 0.22, 0.55), steel, false)
	_add_box(st, Vector3(0.0, -0.68, 0.0), Vector3(0.12, 1.25, 0.14), steel, false)
	# Cabin roof & base pod
	_add_box(st, Vector3(0.0, -1.32, 0.0), Vector3(1.85, 0.18, 2.05), frame_col, false)
	_add_box(st, Vector3(0.0, -2.75, 0.0), Vector3(1.92, 0.72, 2.12), frame_col, false)
	# Panoramic wraparound glass
	_add_box(st, Vector3(0.0, -1.96, 0.0), Vector3(1.84, 0.92, 2.02), glass, true)
	st.generate_normals()
	return st.commit()


static func _build_pendelbahn_cabin_mesh() -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_smooth_group(-1)
	var red_col := Color(1.0, 1.0, 1.0, 1.0)
	var silver := Color(0.80, 0.83, 0.87, 1.0)
	var steel := Color(0.24, 0.27, 0.31, 1.0)
	var glass := Color(0.12, 0.16, 0.22, 1.0)

	# Overhead twin-wheel carriage + suspension boom
	_add_box(st, Vector3(0.0, 0.0, 0.0), Vector3(0.65, 0.35, 2.8), steel, false)
	_add_box(st, Vector3(0.0, -1.1, -0.9), Vector3(0.16, 2.1, 0.18), steel, false)
	_add_box(st, Vector3(0.0, -1.1, 0.9), Vector3(0.16, 2.1, 0.18), steel, false)
	# Large red/silver Pendelbahn cabin
	_add_box(st, Vector3(0.0, -2.2, 0.0), Vector3(2.9, 0.24, 5.2), silver, false)
	_add_box(st, Vector3(0.0, -4.15, 0.0), Vector3(3.0, 1.15, 5.4), red_col, false)
	_add_box(st, Vector3(0.0, -3.0, 0.0), Vector3(2.88, 1.25, 5.1), glass, true)
	st.generate_normals()
	return st.commit()


static func _build_tricable_3s_cabin_mesh() -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_smooth_group(-1)
	var body_col := Color(1.0, 1.0, 1.0, 1.0)
	var steel := Color(0.22, 0.25, 0.29, 1.0)
	var silver := Color(0.72, 0.76, 0.80, 1.0)
	var glass := Color(0.08, 0.11, 0.16, 1.0)

	# Dual-track 3S carriage hanger + twin overhead track runners
	_add_box(st, Vector3(-0.45, 0.0, 0.0), Vector3(0.24, 0.26, 1.9), steel, false)
	_add_box(st, Vector3(0.45, 0.0, 0.0), Vector3(0.24, 0.26, 1.9), steel, false)
	_add_box(st, Vector3(0.0, 0.04, 0.0), Vector3(1.10, 0.14, 1.4), silver, false)
	_add_box(st, Vector3(-0.36, -0.78, 0.0), Vector3(0.12, 1.45, 0.22), steel, false)
	_add_box(st, Vector3(0.36, -0.78, 0.0), Vector3(0.12, 1.45, 0.22), steel, false)
	# Panoramic Pininfarina 28p cabin (3.4 x 2.45 x 2.35 m)
	_add_box(st, Vector3(0.0, -1.56, 0.0), Vector3(2.38, 0.22, 3.25), body_col, false)
	_add_box(st, Vector3(0.0, -2.35, 0.0), Vector3(2.35, 1.35, 3.20), glass, true)
	_add_box(st, Vector3(0.0, -3.41, 0.0), Vector3(2.45, 0.78, 3.40), body_col, false)
	_add_box(st, Vector3(0.0, -2.98, 0.0), Vector3(2.48, 0.12, 3.42), silver, false)
	st.generate_normals()
	return st.commit()


static func _build_chairlift_mesh() -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_smooth_group(-1)
	var seat_col := Color(1.0, 1.0, 1.0, 1.0)
	var steel := Color(0.26, 0.29, 0.33, 1.0)
	var cushion := Color(0.12, 0.13, 0.16, 1.0)
	var bubble := Color(0.14, 0.18, 0.24, 1.0)

	# Grip + curved overhead hanger bar down from cable (y=0)
	_add_box(st, Vector3(0.0, 0.0, 0.0), Vector3(0.28, 0.20, 0.42), steel, false)
	_add_box(st, Vector3(0.0, -0.68, 0.18), Vector3(0.10, 1.25, 0.12), steel, false)
	_add_box(st, Vector3(0.0, -1.30, 0.0), Vector3(0.14, 0.12, 0.48), steel, false)
	# 4/6-seater open bench (~2.2 x 1.3 x 1.5 m) + backrest + smoked weather bubble
	_add_box(st, Vector3(0.0, -2.38, 0.02), Vector3(2.20, 0.16, 0.56), cushion, false)
	_add_box(st, Vector3(0.0, -1.96, 0.28), Vector3(2.20, 0.68, 0.14), seat_col, false)
	_add_box(st, Vector3(-1.05, -2.14, -0.04), Vector3(0.08, 0.42, 0.62), steel, false)
	_add_box(st, Vector3(1.05, -2.14, -0.04), Vector3(0.08, 0.42, 0.62), steel, false)
	_add_box(st, Vector3(0.0, -2.68, -0.34), Vector3(1.98, 0.06, 0.08), steel, false)
	_add_box(st, Vector3(0.0, -1.78, -0.14), Vector3(2.14, 0.72, 0.96), bubble, true)
	st.generate_normals()
	return st.commit()


static func _add_box(
	st: SurfaceTool, center: Vector3, size: Vector3, col: Color, is_window: bool
) -> void:
	var hx := size.x * 0.5
	var hy := size.y * 0.5
	var hz := size.z * 0.5
	var p000 := center + Vector3(-hx, -hy, -hz)
	var p100 := center + Vector3(hx, -hy, -hz)
	var p101 := center + Vector3(hx, -hy, hz)
	var p001 := center + Vector3(-hx, -hy, hz)
	var p010 := center + Vector3(-hx, hy, -hz)
	var p110 := center + Vector3(hx, hy, -hz)
	var p111 := center + Vector3(hx, hy, hz)
	var p011 := center + Vector3(-hx, hy, hz)
	var uv := Vector2(1.0 if is_window else 0.0, 0.0)
	_tri_cw(st, p010, p110, p111, col, uv)
	_tri_cw(st, p010, p111, p011, col, uv)
	_tri_cw(st, p000, p101, p100, col, uv)
	_tri_cw(st, p000, p001, p101, col, uv)
	_tri_cw(st, p001, p011, p111, col, uv)
	_tri_cw(st, p001, p111, p101, col, uv)
	_tri_cw(st, p100, p110, p010, col, uv)
	_tri_cw(st, p100, p010, p000, col, uv)
	_tri_cw(st, p101, p111, p110, col, uv)
	_tri_cw(st, p101, p110, p100, col, uv)
	_tri_cw(st, p000, p010, p011, col, uv)
	_tri_cw(st, p000, p011, p001, col, uv)


static func _tri_cw(
	st: SurfaceTool, a: Vector3, b: Vector3, c: Vector3, col: Color, uv: Vector2
) -> void:
	for v in [a, b, c]:
		st.set_color(col)
		st.set_uv(uv)
		st.add_vertex(v)
