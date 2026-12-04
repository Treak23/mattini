class_name RotorWashVfx
extends Node3D
## Dynamic pooled flat-shaded rotor-wash snow/dust ring below target_heli (SPEC §3 & §8).

const PUFF_COUNT: int = 14
const MAX_AGL_M: float = 16.0
const MIN_COLLECTIVE: float = 0.16
const DEFAULT_SNOWLINE_ELEVATION_M: float = 2900.0

const SNOW_COLOR := Color(0.88, 0.95, 1.0)
const DUST_COLOR := Color(0.72, 0.60, 0.43)

@export var target_heli: HeliBody
@export var snowline_elevation_m: float = DEFAULT_SNOWLINE_ELEVATION_M
@export var is_snow: bool = false
@export var ground_y: float = 1620.0
@export var agl_m: float = 999.0
@export var collective: float = 0.0

var _puffs: Array[MeshInstance3D] = []
var _puff_mats: Array[StandardMaterial3D] = []
var _puff_angles: PackedFloat32Array = PackedFloat32Array()
var _puff_phase_offsets: PackedFloat32Array = PackedFloat32Array()
var _puff_mesh: ArrayMesh
var _phase_accum: float = 0.0
var _active: bool = false
var _last_intensity: float = 0.0
var _current_ring_radius_m: float = 0.0
var _current_outward_speed_mps: float = 0.0
var _current_puff_scale: float = 0.0


func _ready() -> void:
	_ensure_pool()
	step(0.0)


func _process(delta: float) -> void:
	step(delta)


func set_surface_conditions(
	snow: bool,
	new_ground_y: float = -1e9,
	new_snowline_m: float = -1e9,
) -> void:
	is_snow = snow
	if new_ground_y > -1e8:
		ground_y = new_ground_y
	if new_snowline_m > -1e8:
		snowline_elevation_m = new_snowline_m


func set_snowline_elevation(elevation_m: float) -> void:
	snowline_elevation_m = elevation_m


func is_snow_surface() -> bool:
	return is_snow or ground_y >= snowline_elevation_m


func get_active_color() -> Color:
	return SNOW_COLOR if is_snow_surface() else DUST_COLOR


func is_active() -> bool:
	return _active


func get_puff_meshes() -> Array[MeshInstance3D]:
	_ensure_pool()
	return _puffs


func get_intensity() -> float:
	return _last_intensity


func get_ring_radius_m() -> float:
	return _current_ring_radius_m


func get_outward_drift_speed_mps() -> float:
	return _current_outward_speed_mps


func get_puff_scale() -> float:
	return _current_puff_scale


func step(delta: float) -> void:
	_ensure_pool()
	var crashed := false
	var rotor_r := 5.35
	if target_heli != null and is_instance_valid(target_heli):
		agl_m = maxf(target_heli.agl_m, 0.0)
		collective = target_heli.collective
		ground_y = target_heli.global_position.y - agl_m
		crashed = target_heli.is_crashed
		if target_heli.spec != null:
			rotor_r = maxf(target_heli.spec.rotor_radius_m, 2.5)
		if is_inside_tree():
			global_position = Vector3(
				target_heli.global_position.x,
				ground_y,
				target_heli.global_position.z,
			)
			global_basis = Basis.IDENTITY

	_active = not crashed and agl_m >= 0.0 and agl_m <= MAX_AGL_M and collective >= MIN_COLLECTIVE
	if not _active:
		visible = false
		_last_intensity = 0.0
		_current_ring_radius_m = 0.0
		_current_outward_speed_mps = 0.0
		_current_puff_scale = 0.0
		for puff in _puffs:
			puff.visible = false
		return

	visible = true
	var prox := clampf(1.0 - agl_m / MAX_AGL_M, 0.0, 1.0)
	var wash_factor := prox * clampf(collective, 0.0, 1.0)
	_last_intensity = wash_factor

	var inner_r := rotor_r * (0.45 + 0.35 * wash_factor)
	var outer_r := rotor_r * (1.20 + 2.10 * wash_factor)
	var cycle_rate := 0.55 + 1.55 * wash_factor
	_current_ring_radius_m = outer_r
	_current_outward_speed_mps = (outer_r - inner_r) * cycle_rate
	_current_puff_scale = 0.42 + 0.95 * wash_factor

	_phase_accum = fposmod(_phase_accum + maxf(delta, 0.0) * cycle_rate, 1.0)
	var tint := get_active_color()

	for i in range(_puffs.size()):
		var puff := _puffs[i]
		var mat := _puff_mats[i]
		var r_phase := fposmod(_phase_accum + _puff_phase_offsets[i], 1.0)
		var angle := _puff_angles[i] + _phase_accum * 0.45
		var radius := lerpf(inner_r, outer_r, r_phase)
		var arc := sin(r_phase * PI)
		var height := 0.22 + arc * (0.45 + 0.85 * wash_factor)

		puff.visible = true
		puff.position = Vector3(cos(angle) * radius, height, sin(angle) * radius)
		var s := _current_puff_scale * (0.62 + 0.78 * arc)
		puff.scale = Vector3(s * 1.25, s * 0.78, s * 1.25)
		puff.rotation = Vector3(r_phase * 0.6, angle, 0.0)

		var alpha := clampf(arc * (0.38 + 0.48 * wash_factor), 0.05, 0.88)
		mat.albedo_color = Color(tint.r, tint.g, tint.b, alpha)


func _ensure_pool() -> void:
	if not _puffs.is_empty():
		return
	_puff_mesh = _build_octahedron_mesh()
	_puff_angles.resize(PUFF_COUNT)
	_puff_phase_offsets.resize(PUFF_COUNT)

	for i in range(PUFF_COUNT):
		var mat := StandardMaterial3D.new()
		mat.vertex_color_use_as_albedo = true
		mat.vertex_color_is_srgb = true
		mat.roughness = 0.92
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		mat.albedo_color = Color(DUST_COLOR.r, DUST_COLOR.g, DUST_COLOR.b, 0.65)

		var puff := MeshInstance3D.new()
		puff.name = "WashPuff_%d" % i
		puff.mesh = _puff_mesh
		puff.material_override = mat
		puff.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		puff.visible = false
		add_child(puff)

		_puffs.append(puff)
		_puff_mats.append(mat)
		_puff_angles[i] = TAU * float(i) / float(PUFF_COUNT)
		_puff_phase_offsets[i] = float((i * 3) % 6) / 6.0


static func _build_octahedron_mesh() -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_smooth_group(-1)

	var top := Vector3(0.0, 0.65, 0.0)
	var bot := Vector3(0.0, -0.45, 0.0)
	var ring: Array[Vector3] = [
		Vector3(0.62, 0.05, 0.0),
		Vector3(0.0, 0.05, 0.62),
		Vector3(-0.62, 0.05, 0.0),
		Vector3(0.0, 0.05, -0.62),
	]
	var top_col := Color(1.0, 1.0, 1.0)
	var mid_col := Color(0.92, 0.92, 0.92)
	var bot_col := Color(0.80, 0.80, 0.80)

	for i in range(4):
		var a := ring[i]
		var b := ring[(i + 1) % 4]
		_add_tri(st, top, b, a, top_col, mid_col, mid_col)
		_add_tri(st, bot, a, b, bot_col, mid_col, mid_col)

	st.generate_normals()
	var mesh := st.commit()
	var base_mat := StandardMaterial3D.new()
	base_mat.vertex_color_use_as_albedo = true
	base_mat.vertex_color_is_srgb = true
	base_mat.roughness = 0.92
	base_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mesh.surface_set_material(0, base_mat)
	return mesh


static func _add_tri(
	st: SurfaceTool,
	v0: Vector3,
	v1: Vector3,
	v2: Vector3,
	c0: Color,
	c1: Color,
	c2: Color,
) -> void:
	st.set_color(c0)
	st.add_vertex(v0)
	st.set_color(c1)
	st.add_vertex(v1)
	st.set_color(c2)
	st.add_vertex(v2)
