class_name SiteApproachBeacon
extends Node3D
## Long-range diegetic approach marker: pulsing strobe + wind-drifted 8-puff smoke plume (SPEC §8).

const SMOKE_PUFF_COUNT: int = 8
const DEFAULT_SMOKE_COLOR := Color(0.98, 0.44, 0.09)
const DEFAULT_STROBE_COLOR := Color(1.0, 0.42, 0.08)
const DEFAULT_PLUME_HEIGHT_M: float = 30.0
const WIND_DRIFT_SECONDS: float = 3.6

@export var wind_vector: Vector3 = Vector3(4.2, 0.0, -3.2)
@export var smoke_color: Color = DEFAULT_SMOKE_COLOR
@export var strobe_color: Color = DEFAULT_STROBE_COLOR
@export var plume_height_m: float = DEFAULT_PLUME_HEIGHT_M
@export var strobe_active: bool = true
@export var plume_active: bool = true

var _time_s: float = 0.0
var _strobe_lens: MeshInstance3D
var _strobe_mat: StandardMaterial3D
var _strobe_light: OmniLight3D
var _plume_root: Node3D
var _smoke_puffs: Array[MeshInstance3D] = []
var _smoke_mats: Array[StandardMaterial3D] = []


func _ready() -> void:
	_ensure_nodes()
	step(0.05)


func _process(delta: float) -> void:
	step(delta)


func set_wind_vector(wind: Vector3) -> void:
	wind_vector = wind
	if not _smoke_puffs.is_empty():
		_update_plume()


func get_wind_vector() -> Vector3:
	return wind_vector


func set_colors(new_smoke_color: Color, new_strobe_color: Color) -> void:
	smoke_color = new_smoke_color
	strobe_color = new_strobe_color
	if _strobe_mat != null:
		_strobe_mat.emission = strobe_color
	if _strobe_light != null:
		_strobe_light.light_color = strobe_color
	_update_plume()


func set_beacon_active(active: bool) -> void:
	strobe_active = active
	plume_active = active
	visible = active
	if not _smoke_puffs.is_empty():
		_update_strobe()
		_update_plume()


func get_strobe_light() -> OmniLight3D:
	_ensure_nodes()
	return _strobe_light


func get_strobe_lens() -> MeshInstance3D:
	_ensure_nodes()
	return _strobe_lens


func get_smoke_puffs() -> Array[MeshInstance3D]:
	_ensure_nodes()
	return _smoke_puffs


func step(delta: float) -> void:
	_ensure_nodes()
	_time_s += maxf(delta, 0.0)
	_update_strobe()
	_update_plume()


func _update_strobe() -> void:
	if _strobe_lens == null or _strobe_light == null or _strobe_mat == null:
		return
	var pulse := 0.15 + 0.85 * pow(maxf(sin(_time_s * 4.5), 0.0), 2.0)
	_strobe_lens.visible = strobe_active
	_strobe_light.visible = strobe_active
	_strobe_lens.scale = Vector3.ONE * (0.85 + 0.45 * pulse)
	_strobe_mat.emission = strobe_color
	_strobe_mat.emission_energy_multiplier = (0.8 + 6.8 * pulse) if strobe_active else 0.0
	_strobe_light.light_color = strobe_color
	_strobe_light.light_energy = (0.4 + 7.6 * pulse) if strobe_active else 0.0


func _update_plume() -> void:
	if _plume_root != null:
		_plume_root.visible = plume_active
	var horiz_wind := Vector3(wind_vector.x, 0.0, wind_vector.z)
	var rise_h := maxf(plume_height_m + clampf(wind_vector.y, -5.0, 8.0) * 1.6, 8.0)

	for i in range(_smoke_puffs.size()):
		var puff := _smoke_puffs[i]
		var mat := _smoke_mats[i]
		puff.visible = plume_active
		if not plume_active:
			continue

		var phase := float(i) / float(SMOKE_PUFF_COUNT)
		var life := fposmod(phase + _time_s * 0.22, 1.0)
		var drift := horiz_wind * (life * WIND_DRIFT_SECONDS)
		var swirl := Vector3(
			sin(_time_s * 1.3 + phase * TAU) * 0.35,
			0.0,
			cos(_time_s * 1.1 + phase * TAU) * 0.30,
		) * life

		puff.position = Vector3(0.0, 0.85 + life * rise_h, 0.0) + drift + swirl
		var puff_scale := 0.85 + life * 2.15
		puff.scale = Vector3(puff_scale * 1.12, puff_scale * 0.92, puff_scale * 1.12)
		puff.rotation.y = phase * TAU + _time_s * 0.55

		var alpha := clampf((1.0 - pow(life, 2.2)) * 0.82, 0.08, 0.84)
		mat.albedo_color = Color(smoke_color.r, smoke_color.g, smoke_color.b, alpha)


func _ensure_nodes() -> void:
	if _strobe_light != null:
		return

	var lens_mesh := _build_octahedron_mesh(0.55, Color(1.0, 0.72, 0.38))
	_strobe_mat = StandardMaterial3D.new()
	_strobe_mat.vertex_color_use_as_albedo = true
	_strobe_mat.vertex_color_is_srgb = true
	_strobe_mat.emission_enabled = true
	_strobe_mat.emission = strobe_color
	_strobe_mat.emission_energy_multiplier = 4.2
	lens_mesh.surface_set_material(0, _strobe_mat)

	_strobe_lens = MeshInstance3D.new()
	_strobe_lens.name = "ApproachStrobeLens"
	_strobe_lens.position = Vector3(0.0, 0.45, 0.0)
	_strobe_lens.mesh = lens_mesh
	_strobe_lens.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_strobe_lens)

	_strobe_light = OmniLight3D.new()
	_strobe_light.name = "ApproachStrobeLight"
	_strobe_light.position = Vector3(0.0, 1.0, 0.0)
	_strobe_light.light_color = strobe_color
	_strobe_light.omni_range = 85.0
	_strobe_light.light_energy = 4.5
	add_child(_strobe_light)

	_plume_root = Node3D.new()
	_plume_root.name = "ApproachSmokePlume"
	add_child(_plume_root)

	var puff_mesh := _build_octahedron_mesh(1.35, Color(1.0, 1.0, 1.0))
	for i in range(SMOKE_PUFF_COUNT):
		var mat := StandardMaterial3D.new()
		mat.vertex_color_use_as_albedo = true
		mat.vertex_color_is_srgb = true
		mat.roughness = 0.92
		mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
		mat.albedo_color = Color(smoke_color.r, smoke_color.g, smoke_color.b, 0.75)

		var puff := MeshInstance3D.new()
		puff.name = "SmokePuff_%d" % i
		puff.mesh = puff_mesh
		puff.material_override = mat
		puff.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_plume_root.add_child(puff)

		_smoke_puffs.append(puff)
		_smoke_mats.append(mat)


static func _build_octahedron_mesh(radius: float, base_col: Color) -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_smooth_group(-1)

	var top := Vector3(0.0, radius * 1.05, 0.0)
	var bot := Vector3(0.0, -radius * 0.75, 0.0)
	var ring: Array[Vector3] = [
		Vector3(radius, 0.0, 0.0),
		Vector3(0.0, 0.0, radius),
		Vector3(-radius, 0.0, 0.0),
		Vector3(0.0, 0.0, -radius),
	]
	var c_top := base_col
	var c_mid := base_col.darkened(0.08)
	var c_bot := base_col.darkened(0.20)

	for i in range(4):
		var a := ring[i]
		var b := ring[(i + 1) % 4]
		_add_tri(st, top, b, a, c_top, c_mid, c_mid)
		_add_tri(st, bot, a, b, c_bot, c_mid, c_mid)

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
