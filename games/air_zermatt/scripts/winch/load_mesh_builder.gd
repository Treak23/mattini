class_name LoadMeshBuilder
extends RefCounted
## Scripted flat-shaded low-poly ArrayMesh builders for Air Zermatt sling & hoist loads.
##
## All meshes use unshared flat triangles (smooth group -1), clockwise front-face
## winding, and sRGB vertex colors (vertex_color_is_srgb = true).

enum LoadType {
	SUPPLY_NET,
	CONCRETE_BUCKET,
	STEEL_LIFT_TOWER,
	RESCUE_MEDIC_STRETCHER,
}


static func get_load_spec(load_type: LoadType) -> Dictionary:
	match load_type:
		LoadType.SUPPLY_NET:
			return {
				"name": "Supply Net",
				"mass_kg": 350.0,
				"drag_area_m2": 1.6,
				"hook_offset": Vector3(0.0, 1.15, 0.0),
				"collider_size": Vector3(1.4, 1.3, 1.4),
				"collider_center": Vector3(0.0, 0.0, 0.0),
				"shadow_radius_m": 0.95,
			}
		LoadType.CONCRETE_BUCKET:
			return {
				"name": "Concrete Bucket",
				"mass_kg": 650.0,
				"drag_area_m2": 1.25,
				"hook_offset": Vector3(0.0, 1.45, 0.0),
				"collider_size": Vector3(1.15, 1.6, 1.15),
				"collider_center": Vector3(0.0, -0.05, 0.0),
				"shadow_radius_m": 0.8,
			}
		LoadType.STEEL_LIFT_TOWER:
			return {
				"name": "Steel Lift Tower",
				"mass_kg": 800.0,
				"drag_area_m2": 2.4,
				"hook_offset": Vector3(0.0, 2.35, 0.0),
				"collider_size": Vector3(1.1, 4.2, 1.1),
				"collider_center": Vector3(0.0, 0.0, 0.0),
				"shadow_radius_m": 1.1,
			}
		LoadType.RESCUE_MEDIC_STRETCHER:
			return {
				"name": "Rescue Medic + Stretcher",
				"mass_kg": 180.0,
				"drag_area_m2": 0.95,
				"hook_offset": Vector3(0.0, 1.35, 0.0),
				"collider_size": Vector3(0.9, 1.4, 1.9),
				"collider_center": Vector3(0.0, 0.05, 0.0),
				"shadow_radius_m": 0.85,
			}
	return {}


static func get_load_glb_path(load_type: LoadType) -> String:
	match load_type:
		LoadType.SUPPLY_NET:
			return "res://assets/models/loads/supply_net.glb"
		LoadType.CONCRETE_BUCKET:
			return "res://assets/models/loads/concrete_bucket.glb"
		LoadType.STEEL_LIFT_TOWER:
			return "res://assets/models/loads/lift_pylon.glb"
		LoadType.RESCUE_MEDIC_STRETCHER:
			return "res://assets/models/loads/rescue_medic_stretcher.glb"
	return ""


static func build_load_mesh(load_type: LoadType) -> Mesh:
	var glb_path := get_load_glb_path(load_type)
	if not glb_path.is_empty() and ResourceLoader.exists(glb_path):
		var packed := ResourceLoader.load(glb_path) as PackedScene
		if packed != null:
			var glb_root := packed.instantiate()
			if glb_root != null:
				var glb_mesh := _find_first_mesh(glb_root)
				glb_root.free()
				if glb_mesh != null:
					return glb_mesh

	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_smooth_group(-1)

	match load_type:
		LoadType.SUPPLY_NET:
			_build_supply_net(st)
		LoadType.CONCRETE_BUCKET:
			_build_concrete_bucket(st)
		LoadType.STEEL_LIFT_TOWER:
			_build_steel_lift_tower(st)
		LoadType.RESCUE_MEDIC_STRETCHER:
			_build_rescue_medic_stretcher(st)

	st.generate_normals()
	var mesh := st.commit()
	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.vertex_color_is_srgb = true
	mat.roughness = 0.78
	mat.metallic = 0.15
	mesh.surface_set_material(0, mat)
	return mesh


static func _find_first_mesh(node: Node) -> Mesh:
	if node is MeshInstance3D and (node as MeshInstance3D).mesh != null:
		return (node as MeshInstance3D).mesh
	for child in node.get_children():
		var hit := _find_first_mesh(child)
		if hit != null:
			return hit
	return null


static func build_shadow_disc_mesh(radius_m: float = 1.0, sides: int = 12) -> ArrayMesh:
	## Build a flat ground-shadow / target-marker disc facing +Y.
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_smooth_group(-1)
	var center := Vector3(0.0, 0.0, 0.0)
	var col := Color(0.05, 0.07, 0.1, 0.55)
	for i in range(sides):
		var a0 := TAU * float(i) / float(sides)
		var a1 := TAU * float(i + 1) / float(sides)
		var p0 := Vector3(cos(a0) * radius_m, 0.0, sin(a0) * radius_m)
		var p1 := Vector3(cos(a1) * radius_m, 0.0, sin(a1) * radius_m)
		_add_tri_outward(st, center, p0, p1, Vector3.UP, col)
	st.generate_normals()
	var mesh := st.commit()
	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.vertex_color_is_srgb = true
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mesh.surface_set_material(0, mat)
	return mesh


static func _build_supply_net(st: SurfaceTool) -> void:
	var wood := Color(0.62, 0.45, 0.25)
	var crate_tan := Color(0.76, 0.64, 0.44)
	var crate_olive := Color(0.32, 0.44, 0.28)
	var net_orange := Color(0.92, 0.36, 0.08)
	var steel := Color(0.25, 0.28, 0.32)

	# Pallet base
	_add_box(st, Vector3(0.0, -0.52, 0.0), Vector3(1.32, 0.14, 1.32), wood)
	# Cargo crates
	_add_box(st, Vector3(-0.24, -0.15, -0.18), Vector3(0.66, 0.58, 0.66), crate_tan)
	_add_box(st, Vector3(0.28, -0.18, 0.2), Vector3(0.58, 0.52, 0.64), crate_olive)
	_add_box(st, Vector3(0.0, 0.32, 0.0), Vector3(0.74, 0.44, 0.72), crate_tan)
	# Orange cargo net straps + bridle struts
	_add_box(st, Vector3(0.0, 0.02, 0.0), Vector3(1.28, 0.08, 0.12), net_orange)
	_add_box(st, Vector3(0.0, 0.02, 0.0), Vector3(0.12, 0.08, 1.28), net_orange)
	for sx in [-0.52, 0.52]:
		for sz in [-0.52, 0.52]:
			_add_strut(
				st,
				Vector3(sx, -0.45, sz),
				Vector3(0.0, 1.12, 0.0),
				0.035,
				net_orange
			)
	# Top lifting ring block
	_add_box(st, Vector3(0.0, 1.12, 0.0), Vector3(0.14, 0.14, 0.14), steel)


static func _build_concrete_bucket(st: SurfaceTool) -> void:
	var bucket_yellow := Color(0.92, 0.68, 0.12)
	var slate_steel := Color(0.22, 0.25, 0.29)
	var concrete_grey := Color(0.56, 0.58, 0.6)

	# Bottom discharge chute
	_add_frustum(st, -0.82, 0.18, -0.46, 0.3, 8, slate_steel)
	# Main conical hopper
	_add_frustum(st, -0.46, 0.3, 0.48, 0.58, 8, bucket_yellow)
	# Top collar & wet concrete fill
	_add_frustum(st, 0.48, 0.58, 0.58, 0.56, 8, slate_steel)
	_add_frustum(st, 0.45, 0.5, 0.52, 0.48, 8, concrete_grey)
	# Bail arch & top shackle
	_add_strut(st, Vector3(-0.54, 0.52, 0.0), Vector3(-0.22, 1.32, 0.0), 0.05, slate_steel)
	_add_strut(st, Vector3(0.54, 0.52, 0.0), Vector3(0.22, 1.32, 0.0), 0.05, slate_steel)
	_add_box(st, Vector3(0.0, 1.36, 0.0), Vector3(0.54, 0.12, 0.12), slate_steel)


static func _build_steel_lift_tower(st: SurfaceTool) -> void:
	var az_red := Color(0.84, 0.12, 0.15)
	var az_white := Color(0.95, 0.96, 0.97)
	var steel_dark := Color(0.24, 0.27, 0.31)

	# Base flange collar (aligns into ridge foundation collar)
	_add_box(st, Vector3(0.0, -2.02, 0.0), Vector3(1.12, 0.16, 1.12), steel_dark)
	# Tapered lattice corner legs (red lower, white upper)
	var corners := [
		Vector2(-1.0, -1.0),
		Vector2(1.0, -1.0),
		Vector2(1.0, 1.0),
		Vector2(-1.0, 1.0),
	]
	for c in corners:
		var b_pt := Vector3(c.x * 0.42, -1.94, c.y * 0.42)
		var m_pt := Vector3(c.x * 0.28, 0.1, c.y * 0.28)
		var t_pt := Vector3(c.x * 0.18, 2.05, c.y * 0.18)
		_add_strut(st, b_pt, m_pt, 0.055, az_red)
		_add_strut(st, m_pt, t_pt, 0.05, az_white)

	# Cross bracing rings
	for ring_y: float in [-1.2, -0.35, 0.55, 1.4]:
		var frac: float = (ring_y + 1.94) / 3.99
		var half: float = lerpf(0.42, 0.18, frac)
		var ring_col: Color = az_red if ring_y < 0.0 else az_white
		_add_box(st, Vector3(0.0, ring_y, 0.0), Vector3(half * 2.0, 0.08, half * 2.0), ring_col)

	# Top crossarm & lifting lug
	_add_box(st, Vector3(0.0, 2.08, 0.0), Vector3(1.35, 0.14, 0.26), steel_dark)
	_add_box(st, Vector3(0.0, 2.28, 0.0), Vector3(0.18, 0.24, 0.18), az_red)


static func _build_rescue_medic_stretcher(st: SurfaceTool) -> void:
	var basket_orange := Color(0.92, 0.32, 0.08)
	var patient_bag := Color(0.85, 0.88, 0.92)
	var medic_red := Color(0.84, 0.12, 0.15)
	var helmet_white := Color(0.96, 0.97, 0.98)
	var harness := Color(0.18, 0.2, 0.24)

	# Stretcher basket
	_add_box(st, Vector3(0.0, -0.45, 0.0), Vector3(0.68, 0.18, 1.82), basket_orange)
	# Patient thermal wrap
	_add_box(st, Vector3(0.0, -0.28, 0.05), Vector3(0.46, 0.22, 1.56), patient_bag)
	# Medic standing/crouched alongside harness
	_add_box(st, Vector3(0.22, 0.16, -0.1), Vector3(0.32, 0.62, 0.26), medic_red)
	_add_box(st, Vector3(0.22, 0.58, -0.1), Vector3(0.22, 0.22, 0.22), helmet_white)
	# 4-point hoist bridle
	for sz in [-0.78, 0.78]:
		for sx in [-0.28, 0.28]:
			_add_strut(
				st,
				Vector3(sx, -0.36, sz),
				Vector3(0.0, 1.32, 0.0),
				0.025,
				harness
			)
	_add_box(st, Vector3(0.0, 1.32, 0.0), Vector3(0.12, 0.12, 0.12), harness)


static func _add_box(
	st: SurfaceTool,
	center: Vector3,
	size: Vector3,
	col: Color
) -> void:
	var h := size * 0.5
	var p000 := center + Vector3(-h.x, -h.y, -h.z)
	var p100 := center + Vector3(h.x, -h.y, -h.z)
	var p101 := center + Vector3(h.x, -h.y, h.z)
	var p001 := center + Vector3(-h.x, -h.y, h.z)
	var p010 := center + Vector3(-h.x, h.y, -h.z)
	var p110 := center + Vector3(h.x, h.y, -h.z)
	var p111 := center + Vector3(h.x, h.y, h.z)
	var p011 := center + Vector3(-h.x, h.y, h.z)

	_add_quad_outward(st, p010, p110, p111, p011, Vector3.UP, col)
	_add_quad_outward(st, p001, p101, p100, p000, Vector3.DOWN, col)
	_add_quad_outward(st, p011, p111, p101, p001, Vector3.BACK, col)
	_add_quad_outward(st, p110, p010, p000, p100, Vector3.FORWARD, col)
	_add_quad_outward(st, p111, p110, p100, p101, Vector3.RIGHT, col)
	_add_quad_outward(st, p010, p011, p001, p000, Vector3.LEFT, col)


static func _add_frustum(
	st: SurfaceTool,
	y0: float,
	r0: float,
	y1: float,
	r1: float,
	sides: int,
	col: Color
) -> void:
	var c0 := Vector3(0.0, y0, 0.0)
	var c1 := Vector3(0.0, y1, 0.0)
	for i in range(sides):
		var a0 := TAU * float(i) / float(sides)
		var a1 := TAU * float(i + 1) / float(sides)
		var b0 := Vector3(cos(a0) * r0, y0, sin(a0) * r0)
		var b1 := Vector3(cos(a1) * r0, y0, sin(a1) * r0)
		var t0 := Vector3(cos(a0) * r1, y1, sin(a0) * r1)
		var t1 := Vector3(cos(a1) * r1, y1, sin(a1) * r1)
		var mid_angle := 0.5 * (a0 + a1)
		var out_dir := Vector3(cos(mid_angle), 0.0, sin(mid_angle))
		_add_quad_outward(st, t0, t1, b1, b0, out_dir, col)
		_add_tri_outward(st, c1, t0, t1, Vector3.UP, col)
		_add_tri_outward(st, c0, b1, b0, Vector3.DOWN, col)


static func _add_strut(
	st: SurfaceTool,
	start_pt: Vector3,
	end_pt: Vector3,
	radius: float,
	col: Color
) -> void:
	var delta := end_pt - start_pt
	var length := delta.length()
	if length < 1e-4:
		return
	var dir := delta / length
	var up_ref := Vector3.FORWARD if absf(dir.dot(Vector3.UP)) > 0.92 else Vector3.UP
	var right := dir.cross(up_ref).normalized() * radius
	var fwd := right.cross(dir).normalized() * radius

	var s: Array[Vector3] = [
		start_pt + right,
		start_pt + fwd,
		start_pt - right,
		start_pt - fwd,
	]
	var e: Array[Vector3] = [
		end_pt + right,
		end_pt + fwd,
		end_pt - right,
		end_pt - fwd,
	]
	for i in range(4):
		var ni := (i + 1) % 4
		var mid: Vector3 = ((s[i] + s[ni] + e[i] + e[ni]) * 0.25) - (start_pt + end_pt) * 0.5
		_add_quad_outward(st, e[i], e[ni], s[ni], s[i], mid, col)


static func _add_quad_outward(
	st: SurfaceTool,
	a: Vector3,
	b: Vector3,
	c: Vector3,
	d: Vector3,
	expected_outward: Vector3,
	col: Color
) -> void:
	_add_tri_outward(st, a, b, c, expected_outward, col)
	_add_tri_outward(st, a, c, d, expected_outward, col)


static func _add_tri_outward(
	st: SurfaceTool,
	a: Vector3,
	b: Vector3,
	c: Vector3,
	expected_outward: Vector3,
	col: Color
) -> void:
	# Godot front-face normal for clockwise (a, b, c) is (c - a).cross(b - a)
	var n := (c - a).cross(b - a)
	if n.dot(expected_outward) >= 0.0:
		st.set_color(col)
		st.add_vertex(a)
		st.set_color(col)
		st.add_vertex(b)
		st.set_color(col)
		st.add_vertex(c)
	else:
		st.set_color(col)
		st.add_vertex(a)
		st.set_color(col)
		st.add_vertex(c)
		st.set_color(col)
		st.add_vertex(b)
