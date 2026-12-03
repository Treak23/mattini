class_name Marshaller
extends Node3D
## Low-poly flat-shaded Air Zermatt ground crew, rescue medic, flare, and collar props.
##
## Provides diegetic on-site visual cues (waving marshalling wands, orange cliff
## rescue smoke flare & strobe, and steel construction foundation collar) with zero
## floating arcade sky rings.

enum Role {
	GROUND_CREW,
	RESCUE_MEDIC,
	COLLAR_TARGET,
}

@export var role: Role = Role.GROUND_CREW
@export var signaling_active: bool = true

var _left_arm: Node3D = null
var _right_arm: Node3D = null
var _strobe_mesh: MeshInstance3D = null
var _smoke_particles: GPUParticles3D = null
var _time_s: float = 0.0


static func create(prop_role: Role) -> Marshaller:
	var m := Marshaller.new()
	m.role = prop_role
	m.build()
	return m


func _ready() -> void:
	if get_child_count() == 0:
		build()


func build() -> void:
	for child in get_children():
		child.queue_free()
	_left_arm = null
	_right_arm = null
	_strobe_mesh = null
	_smoke_particles = null

	match role:
		Role.GROUND_CREW:
			_build_person(Color(0.95, 0.42, 0.08), Color(0.16, 0.19, 0.24), true)
		Role.RESCUE_MEDIC:
			_build_person(Color(0.84, 0.12, 0.15), Color(0.2, 0.22, 0.25), false)
			_build_smoke_flare()
		Role.COLLAR_TARGET:
			_build_collar()


func _process(delta: float) -> void:
	_time_s += delta
	if _left_arm != null and _right_arm != null:
		var wave := sin(_time_s * 5.2) * 0.55 if signaling_active else 0.0
		_left_arm.rotation.z = 0.85 + wave
		_right_arm.rotation.z = -0.85 - wave
	if _strobe_mesh != null:
		var pulse := 0.25 + 0.75 * maxf(sin(_time_s * 6.5), 0.0)
		_strobe_mesh.scale = Vector3.ONE * (0.8 + 0.45 * pulse)


func _build_person(jacket_col: Color, pants_col: Color, with_wands: bool) -> void:
	var helmet_col := Color(0.96, 0.97, 0.98)
	var wand_col := Color(1.0, 0.55, 0.05)

	var body_st := SurfaceTool.new()
	body_st.begin(Mesh.PRIMITIVE_TRIANGLES)
	body_st.set_smooth_group(-1)
	LoadMeshBuilder._add_box(body_st, Vector3(-0.14, 0.45, 0.0), Vector3(0.2, 0.88, 0.22), pants_col)
	LoadMeshBuilder._add_box(body_st, Vector3(0.14, 0.45, 0.0), Vector3(0.2, 0.88, 0.22), pants_col)
	LoadMeshBuilder._add_box(body_st, Vector3(0.0, 1.18, 0.0), Vector3(0.52, 0.64, 0.3), jacket_col)
	LoadMeshBuilder._add_box(body_st, Vector3(0.0, 1.66, 0.0), Vector3(0.28, 0.28, 0.28), helmet_col)
	body_st.generate_normals()
	var body_mesh := body_st.commit()
	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.vertex_color_is_srgb = true
	mat.roughness = 0.82
	body_mesh.surface_set_material(0, mat)

	var body_inst := MeshInstance3D.new()
	body_inst.mesh = body_mesh
	add_child(body_inst)

	_left_arm = _make_arm(jacket_col, wand_col, with_wands, -1.0)
	_left_arm.position = Vector3(-0.34, 1.42, 0.0)
	add_child(_left_arm)

	_right_arm = _make_arm(jacket_col, wand_col, with_wands, 1.0)
	_right_arm.position = Vector3(0.34, 1.42, 0.0)
	add_child(_right_arm)


func _make_arm(
	sleeve_col: Color,
	wand_col: Color,
	with_wand: bool,
	side_sign: float
) -> Node3D:
	var pivot := Node3D.new()
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_smooth_group(-1)
	LoadMeshBuilder._add_box(
		st,
		Vector3(side_sign * 0.16, 0.0, 0.0),
		Vector3(0.42, 0.15, 0.15),
		sleeve_col
	)
	if with_wand:
		LoadMeshBuilder._add_box(
			st,
			Vector3(side_sign * 0.45, 0.05, 0.0),
			Vector3(0.26, 0.08, 0.08),
			wand_col
		)
	st.generate_normals()
	var mesh := st.commit()
	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.vertex_color_is_srgb = true
	mesh.surface_set_material(0, mat)
	var inst := MeshInstance3D.new()
	inst.mesh = mesh
	pivot.add_child(inst)
	return pivot


func _build_smoke_flare() -> void:
	var flare_st := SurfaceTool.new()
	flare_st.begin(Mesh.PRIMITIVE_TRIANGLES)
	flare_st.set_smooth_group(-1)
	LoadMeshBuilder._add_box(
		flare_st,
		Vector3(1.2, 0.15, 0.6),
		Vector3(0.24, 0.3, 0.24),
		Color(0.95, 0.32, 0.06)
	)
	flare_st.generate_normals()
	var fmesh := flare_st.commit()
	var fmat := StandardMaterial3D.new()
	fmat.vertex_color_use_as_albedo = true
	fmat.vertex_color_is_srgb = true
	fmat.emission_enabled = true
	fmat.emission = Color(1.0, 0.4, 0.08)
	fmat.emission_energy_multiplier = 2.5
	fmesh.surface_set_material(0, fmat)

	_strobe_mesh = MeshInstance3D.new()
	_strobe_mesh.name = "RescueStrobe"
	_strobe_mesh.mesh = fmesh
	add_child(_strobe_mesh)

	_smoke_particles = GPUParticles3D.new()
	_smoke_particles.name = "OrangeSmokePlume"
	_smoke_particles.position = Vector3(1.2, 0.35, 0.6)
	_smoke_particles.amount = 18
	_smoke_particles.lifetime = 2.6
	var pmat := ParticleProcessMaterial.new()
	pmat.direction = Vector3(0.25, 1.0, 0.1)
	pmat.spread = 12.0
	pmat.initial_velocity_min = 2.0
	pmat.initial_velocity_max = 3.5
	pmat.gravity = Vector3(0.6, 0.5, 0.0)
	pmat.scale_min = 0.25
	pmat.scale_max = 0.75
	pmat.color = Color(0.98, 0.42, 0.08, 0.65)
	_smoke_particles.process_material = pmat

	var puff_st := SurfaceTool.new()
	puff_st.begin(Mesh.PRIMITIVE_TRIANGLES)
	puff_st.set_smooth_group(-1)
	LoadMeshBuilder._add_box(puff_st, Vector3.ZERO, Vector3(0.32, 0.32, 0.32), Color(0.98, 0.44, 0.1))
	puff_st.generate_normals()
	var puff_mesh := puff_st.commit()
	var puff_mat := StandardMaterial3D.new()
	puff_mat.vertex_color_use_as_albedo = true
	puff_mat.vertex_color_is_srgb = true
	puff_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	puff_mat.albedo_color = Color(1.0, 1.0, 1.0, 0.65)
	puff_mesh.surface_set_material(0, puff_mat)
	_smoke_particles.draw_pass_1 = puff_mesh
	add_child(_smoke_particles)


func _build_collar() -> void:
	var concrete := Color(0.55, 0.57, 0.6)
	var hazard := Color(0.95, 0.68, 0.1)
	var steel := Color(0.26, 0.29, 0.33)
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_smooth_group(-1)
	# Concrete foundation pad
	LoadMeshBuilder._add_box(st, Vector3(0.0, 0.18, 0.0), Vector3(3.4, 0.36, 3.4), concrete)
	# 4 corner steel guide posts around 1.4 m collar opening
	for sx in [-0.72, 0.72]:
		for sz in [-0.72, 0.72]:
			LoadMeshBuilder._add_box(st, Vector3(sx, 0.62, sz), Vector3(0.22, 0.56, 0.22), hazard)
	# Center anchor plate
	LoadMeshBuilder._add_box(st, Vector3(0.0, 0.38, 0.0), Vector3(1.18, 0.08, 1.18), steel)
	st.generate_normals()
	var mesh := st.commit()
	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.vertex_color_is_srgb = true
	mat.roughness = 0.85
	mesh.surface_set_material(0, mat)

	var inst := MeshInstance3D.new()
	inst.mesh = mesh
	add_child(inst)
