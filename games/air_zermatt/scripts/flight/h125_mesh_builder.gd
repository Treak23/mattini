class_name H125MeshBuilder
extends RefCounted
## Authentic flat-shaded Airbus H125 (AS350 B3e) exterior, Starflex hub & animated interior.

const H125_GLB_PATH := "res://assets/models/helicopters/h125.glb"
const H125_LENGTH_M := 10.93
const H125_ROTOR_DIAMETER_M := 10.69
const H125_CABIN_WIDTH_M := 1.65


static func build_h125_visuals(
	root: Node3D,
	brand: BrandCatalog,
	spec: HeliSpec
) -> Dictionary:
	var glb_nodes := _try_load_h125_glb(root)
	var main_socket := root.get_node("MainRotorSocket") as Node3D
	var tail_socket := root.get_node("TailRotorSocket") as Node3D

	var body_inst := glb_nodes.get("fuselage") as MeshInstance3D
	if body_inst == null:
		body_inst = _ensure_mesh_instance(root, "FuselageMesh", build_fuselage_mesh(brand))
	body_inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON

	var canopy_inst := glb_nodes.get("canopy") as MeshInstance3D
	if canopy_inst == null:
		canopy_inst = _ensure_mesh_instance(root, "CanopyMesh", build_canopy_mesh(brand))
	canopy_inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF

	var main_inst := glb_nodes.get("main_rotor") as MeshInstance3D
	if main_inst == null:
		var mr := build_main_rotor_mesh(brand, spec)
		main_inst = _ensure_mesh_instance(main_socket, "MainRotorBlades", mr)
	main_inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON

	var rdisc := build_rotor_disc_mesh(spec)
	var disc_inst := _ensure_mesh_instance(main_socket, "MainRotorBlurDisc", rdisc)
	disc_inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF

	var tail_inst := glb_nodes.get("tail_rotor") as MeshInstance3D
	if tail_inst == null:
		tail_inst = _ensure_mesh_instance(tail_socket, "TailRotorBlades", build_tail_rotor_mesh(brand))
	tail_inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON

	var tdisc := build_tail_rotor_blur_disc_mesh(brand)
	var tail_disc_inst := _ensure_mesh_instance(tail_socket, "TailRotorBlurDisc", tdisc)
	tail_disc_inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF

	var visuals := {
		"fuselage": body_inst,
		"canopy": canopy_inst,
		"main_rotor": main_inst,
		"rotor_disc": disc_inst,
		"tail_rotor": tail_inst,
		"tail_rotor_disc": tail_disc_inst,
		"swashplate_upper": _build_swashplate_upper(root, brand),
		"decals": _build_exterior_decals(root, brand),
	}
	visuals.merge(_build_cockpit_interior_and_controls(root, brand))
	visuals.merge(_build_exterior_lights(root))
	return visuals


static func _try_load_h125_glb(root: Node3D) -> Dictionary:
	var result: Dictionary = {}
	if not ResourceLoader.exists(H125_GLB_PATH):
		return result
	var packed := ResourceLoader.load(H125_GLB_PATH) as PackedScene
	if packed == null:
		return result
	var glb_root := packed.instantiate()
	if glb_root == null:
		return result

	var main_socket := root.get_node_or_null("MainRotorSocket") as Node3D
	var tail_socket := root.get_node_or_null("TailRotorSocket") as Node3D
	var mappings := [
		{"src": "Fuselage", "parent": root, "name": "FuselageMesh", "key": "fuselage"},
		{"src": "CanopyGlass", "parent": root, "name": "CanopyMesh", "key": "canopy"},
		{"src": "MainRotor", "parent": main_socket, "name": "MainRotorBlades", "key": "main_rotor"},
		{"src": "TailRotor", "parent": tail_socket, "name": "TailRotorBlades", "key": "tail_rotor"},
		{"src": "CockpitConsole", "parent": root, "name": "CockpitConsole", "key": "console"},
	]
	for item in mappings:
		var parent := item["parent"] as Node3D
		if parent == null:
			continue
		var found := _find_node_recursive(glb_root, str(item["src"]))
		if found == null:
			continue
		if found.get_parent() != null:
			found.get_parent().remove_child(found)
		found.name = str(item["name"])
		parent.add_child(found)
		if found is MeshInstance3D:
			result[str(item["key"])] = found
		else:
			var nested := _find_first_mesh_instance(found)
			if nested != null:
				result[str(item["key"])] = nested
	glb_root.free()
	return result


static func _find_node_recursive(node: Node, target_name: String) -> Node:
	if node.name == target_name:
		return node
	for child in node.get_children():
		var hit := _find_node_recursive(child, target_name)
		if hit != null:
			return hit
	return null


static func _find_first_mesh_instance(node: Node) -> MeshInstance3D:
	if node is MeshInstance3D:
		return node as MeshInstance3D
	for child in node.get_children():
		var hit := _find_first_mesh_instance(child)
		if hit != null:
			return hit
	return null


static func build_fuselage_mesh(brand: BrandCatalog) -> ArrayMesh:
	var st := _begin_flat_st()

	var red := brand.primary_red
	var white := brand.secondary_white
	var slate := brand.slate_dark
	var interior := Color(0.20, 0.22, 0.25, 1.0)
	var stainless := Color(0.72, 0.70, 0.67, 1.0)
	var half_w := H125_CABIN_WIDTH_M * 0.5

	# 1. Lower hull & streamlined nose prow (z = -2.75 m .. +0.36 m, cabin width 1.65 m).
	var hull_rings := [
		_make_oct_ring(Vector3(0.0, 0.80, -2.75), 0.14, 0.08),
		_make_oct_ring(Vector3(0.0, 0.79, -2.42), 0.44, 0.16),
		_make_oct_ring(Vector3(0.0, 0.76, -1.85), 0.72, 0.22),
		_make_oct_ring(Vector3(0.0, 0.68, -1.08), half_w, 0.21),
		_make_oct_ring(Vector3(0.0, 0.68, 0.36), half_w, 0.22),
	]
	var hull_cols := [
		[slate, red, red, red, red, red, red, slate],
		[slate, white, red, red, red, red, white, slate],
		[interior, red, red, red, red, red, red, interior],
		[interior, red, red, red, red, red, red, interior],
	]
	_add_lofted_rings(st, hull_rings, hull_cols, true, true)
	_add_box(st, Vector3(0.0, 0.81, -2.755), Vector3(0.26, 0.045, 0.03), white)
	_add_star_motif(
		st, Vector3(0.0, 0.81, -2.775),
		Vector3(1.0, 0.0, 0.0), Vector3(0.0, 1.0, 0.0), Vector3(0.0, 0.0, -1.0), 0.10, white
	)

	# 2. Aft cabin bulkhead & roof cap.
	var aft_rings := [
		_make_oct_ring(Vector3(0.0, 1.18, 0.28), half_w, 0.62),
		_make_oct_ring(Vector3(0.0, 1.24, 0.82), 0.75, 0.56),
		_make_oct_ring(Vector3(0.0, 1.29, 1.26), 0.56, 0.46),
		_make_oct_ring(Vector3(0.0, 1.32, 1.62), 0.41, 0.36),
	]
	var aft_row := [white, white, red, red, red, red, red, white]
	_add_lofted_rings(st, aft_rings, [aft_row, aft_row, aft_row], true, false)

	var roof_rings := [
		_make_oct_ring(Vector3(0.0, 1.79, -1.24), 0.63, 0.07),
		_make_oct_ring(Vector3(0.0, 1.84, -0.58), 0.72, 0.09),
		_make_oct_ring(Vector3(0.0, 1.84, 0.34), 0.74, 0.10),
	]
	var roof_row := [white, white, white, white, interior, interior, white, white]
	_add_lofted_rings(st, roof_rings, [roof_row, roof_row], true, true)

	_add_doghouse_and_doors(st, red, white, slate)
	_add_wsps_and_antennas(st, slate, stainless)
	_add_tail_empennage(st, red, white, slate)
	_add_skids_and_hoist(st, white, slate)

	st.generate_normals()
	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.vertex_color_is_srgb = true
	mat.roughness = 0.46
	mat.metallic = 0.14
	var mesh := st.commit()
	mesh.surface_set_material(0, mat)

	# Surface 1: Angled brushed stainless steel turbine exhaust tailpipe.
	var st_ex := _begin_flat_st()
	_add_taper_tube_hex(
		st_ex, Vector3(0.0, 1.87, 1.52), Vector3(0.06, 1.94, 1.94), 0.155, 0.135, stainless
	)
	st_ex.generate_normals()
	st_ex.commit(mesh)
	var ex_mat := StandardMaterial3D.new()
	ex_mat.vertex_color_use_as_albedo = true
	ex_mat.vertex_color_is_srgb = true
	ex_mat.metallic = 0.88
	ex_mat.roughness = 0.24
	mesh.surface_set_material(1, ex_mat)
	return mesh


static func _add_doghouse_and_doors(
	st: SurfaceTool, red: Color, white: Color, slate: Color
) -> void:
	var doghouse_rings := [
		_make_oct_ring(Vector3(0.0, 1.93, -0.62), 0.31, 0.11),
		_make_oct_ring(Vector3(0.0, 1.99, -0.24), 0.45, 0.20),
		_make_oct_ring(Vector3(0.0, 2.00, 0.48), 0.44, 0.21),
		_make_oct_ring(Vector3(0.0, 1.92, 1.22), 0.31, 0.16),
		_make_oct_ring(Vector3(0.0, 1.87, 1.56), 0.21, 0.12),
	]
	var doghouse_cols := [
		[white, white, white, slate, slate, slate, white, white],
		[white, white, white, white, white, white, white, white],
		[white, white, white, white, white, white, white, white],
		[white, white, slate, slate, slate, slate, slate, white],
	]
	_add_lofted_rings(st, doghouse_rings, doghouse_cols, false, false)
	_add_taper_tube_hex(
		st, Vector3(0.0, 1.93, -0.56), Vector3(0.0, 1.93, -0.70), 0.24, 0.20, slate
	)
	for sx in [-1.0, 1.0]:
		_add_taper_box(
			st, Vector3(sx * 0.42, 1.96, -0.22), Vector3(sx * 0.44, 1.96, 0.32),
			Vector2(0.16, 0.20), Vector2(0.14, 0.18), white
		)
		_add_box(st, Vector3(sx * 0.48, 1.96, -0.02), Vector3(0.04, 0.14, 0.34), slate)

	var mast_rings := [
		_make_oct_ring_y(Vector3(0.0, 2.08, 0.0), 0.18, 0.18),
		_make_oct_ring_y(Vector3(0.0, 2.34, 0.0), 0.13, 0.13),
		_make_oct_ring_y(Vector3(0.0, 2.50, 0.0), 0.10, 0.10),
	]
	var slate_row := [slate, slate, slate, slate, slate, slate, slate, slate]
	_add_lofted_rings(st, mast_rings, [slate_row, slate_row], false, true)
	_add_taper_tube_hex(st, Vector3(0.0, 2.31, 0.0), Vector3(0.0, 2.36, 0.0), 0.24, 0.24, slate)

	for s in [-1.0, 1.0]:
		_add_box(st, Vector3(s * 0.805, 0.88, -0.45), Vector3(0.06, 0.42, 1.72), red)
		_add_box(st, Vector3(s * 0.815, 1.05, -0.45), Vector3(0.055, 0.09, 1.66), white)
		_add_beam(st, Vector3(s * 0.56, 0.94, -1.86), Vector3(s * 0.61, 1.77, -1.24), 0.042, slate)
		_add_beam(st, Vector3(s * 0.74, 0.94, -1.58), Vector3(s * 0.65, 1.77, -1.16), 0.040, slate)
		_add_beam(st, Vector3(s * 0.80, 0.95, 0.24), Vector3(s * 0.72, 1.81, 0.24), 0.052, slate)
	_add_beam(st, Vector3(0.0, 0.95, -1.92), Vector3(0.0, 1.78, -1.25), 0.032, slate)


static func _add_wsps_and_antennas(st: SurfaceTool, slate: Color, stainless: Color) -> void:
	_add_taper_box(
		st, Vector3(0.0, 1.82, -1.24), Vector3(0.0, 2.08, -1.04),
		Vector2(0.035, 0.20), Vector2(0.020, 0.08), slate
	)
	_add_beam(st, Vector3(0.0, 1.82, -1.25), Vector3(0.0, 2.08, -1.05), 0.025, slate)
	_add_taper_box(
		st, Vector3(0.0, 0.58, -1.96), Vector3(0.0, 0.34, -1.78),
		Vector2(0.035, 0.18), Vector2(0.020, 0.07), slate
	)
	_add_taper_tube_hex(
		st, Vector3(0.14, 0.78, -2.72), Vector3(0.14, 0.78, -3.04), 0.016, 0.010, stainless
	)
	_add_taper_box(
		st, Vector3(0.0, 1.46, 3.25), Vector3(0.0, 1.82, 3.44),
		Vector2(0.018, 0.12), Vector2(0.010, 0.04), slate
	)
	_add_taper_box(
		st, Vector3(0.0, 1.12, 2.40), Vector3(0.0, 0.88, 2.54),
		Vector2(0.018, 0.10), Vector2(0.010, 0.04), slate
	)


static func _add_tail_empennage(
	st: SurfaceTool, red: Color, white: Color, slate: Color
) -> void:
	var boom_rings := [
		_make_oct_ring(Vector3(0.0, 1.32, 1.56), 0.41, 0.36),
		_make_oct_ring(Vector3(0.0, 1.34, 3.30), 0.29, 0.28),
		_make_oct_ring(Vector3(0.0, 1.36, 5.25), 0.18, 0.20),
		_make_oct_ring(Vector3(0.0, 1.38, 7.12), 0.11, 0.13),
	]
	var boom_row := [white, white, red, red, red, red, red, white]
	_add_lofted_rings(st, boom_rings, [boom_row, boom_row, boom_row], false, true)

	_add_taper_box(
		st, Vector3(0.0, 1.34, 5.25), Vector3(0.0, 1.34, 5.68),
		Vector2(2.14, 0.07), Vector2(1.96, 0.04), red
	)
	_add_box(st, Vector3(-1.06, 1.38, 5.46), Vector3(0.06, 0.24, 0.44), white)
	_add_box(st, Vector3(1.06, 1.38, 5.46), Vector3(0.06, 0.24, 0.44), white)

	# Swept vertical tail fin (trailing edge at z = 8.18 m => total length 10.93 m).
	_add_taper_box(
		st, Vector3(0.0, 1.40, 6.95), Vector3(0.0, 2.38, 7.62),
		Vector2(0.14, 0.94), Vector2(0.10, 0.62), red
	)
	_add_taper_box(
		st, Vector3(0.0, 2.38, 7.62), Vector3(0.0, 2.72, 7.92),
		Vector2(0.10, 0.62), Vector2(0.08, 0.52), white
	)
	_add_taper_box(
		st, Vector3(0.0, 1.15, 6.85), Vector3(0.0, 0.74, 7.22),
		Vector2(0.10, 0.65), Vector2(0.06, 0.34), red
	)
	for sx in [-1.0, 1.0]:
		_add_star_motif(
			st, Vector3(sx * 0.078, 1.90, 7.30),
			Vector3(0.0, 0.0, -sx), Vector3(0.0, 1.0, 0.0), Vector3(sx, 0.0, 0.0), 0.25, white
		)
		_add_box(st, Vector3(sx * 0.056, 2.55, 7.77), Vector3(0.012, 0.26, 0.28), red)
		_add_box(st, Vector3(sx * 0.062, 2.55, 7.77), Vector3(0.010, 0.18, 0.055), white)
		_add_box(st, Vector3(sx * 0.062, 2.55, 7.77), Vector3(0.010, 0.055, 0.18), white)
	_add_taper_tube_hex(
		st, Vector3(0.0, 1.24, 5.65), Vector3(0.0, 0.82, 6.15), 0.026, 0.022, slate
	)


static func _add_skids_and_hoist(st: SurfaceTool, white: Color, slate: Color) -> void:
	for side_x in [-0.98, 0.98]:
		_add_taper_tube_hex(
			st, Vector3(side_x, 0.048, 1.58), Vector3(side_x, 0.048, -2.24), 0.048, 0.048, slate
		)
		_add_taper_tube_hex(
			st, Vector3(side_x, 0.048, -2.22), Vector3(side_x, 0.28, -2.58), 0.046, 0.036, slate
		)
		_add_box(st, Vector3(side_x, 0.025, 1.04), Vector3(0.42, 0.032, 0.88), slate)
		_add_box(st, Vector3(side_x, 0.045, 1.04), Vector3(0.36, 0.018, 0.10), white)
		var step_x: float = side_x - signf(side_x) * 0.06
		_add_taper_tube_hex(
			st, Vector3(step_x, 0.28, -0.82), Vector3(step_x, 0.28, -0.32), 0.024, 0.024, slate
		)
		_add_taper_tube_hex(
			st, Vector3(step_x, 0.28, -0.82), Vector3(side_x, 0.06, -0.82), 0.020, 0.020, slate
		)
		_add_taper_tube_hex(
			st, Vector3(step_x, 0.28, -0.32), Vector3(side_x, 0.06, -0.32), 0.020, 0.020, slate
		)

	for cz in [-1.18, 0.85]:
		for s in [-1.0, 1.0]:
			var knee := Vector3(s * 0.86, 0.34, cz)
			_add_taper_tube_hex(st, Vector3(s * 0.98, 0.06, cz), knee, 0.040, 0.038, slate)
			_add_taper_tube_hex(st, knee, Vector3(s * 0.62, 0.52, cz), 0.038, 0.036, slate)
		_add_taper_tube_hex(st, Vector3(-0.62, 0.50, cz), Vector3(0.62, 0.50, cz), 0.038, 0.038, slate)

	# Goodrich starboard rescue hoist drum & boom.
	_add_taper_tube_hex(
		st, Vector3(0.74, 1.56, -0.35), Vector3(1.18, 1.58, -0.35), 0.032, 0.030, slate
	)
	_add_taper_tube_hex(
		st, Vector3(0.74, 1.28, -0.35), Vector3(1.12, 1.54, -0.35), 0.024, 0.024, slate
	)
	_add_taper_tube_hex(
		st, Vector3(1.16, 1.53, -0.52), Vector3(1.16, 1.53, -0.18), 0.12, 0.12, white
	)
	_add_box(st, Vector3(1.16, 1.53, -0.35), Vector3(0.20, 0.18, 0.24), white)
	_add_taper_tube_hex(
		st, Vector3(1.18, 1.44, -0.35), Vector3(1.18, 1.38, -0.35), 0.035, 0.024, slate
	)


static func build_canopy_mesh(brand: BrandCatalog) -> ArrayMesh:
	var st := _begin_flat_st()
	var glass := brand.canopy_tint

	_add_quad_outward(
		st, Vector3(-0.56, 0.95, -1.86), Vector3(0.56, 0.95, -1.86),
		Vector3(0.60, 1.72, -1.24), Vector3(-0.60, 1.72, -1.24),
		glass, Vector3(0.0, 0.45, -1.0)
	)
	for sx in [-1.0, 1.0]:
		_add_quad_outward(
			st, Vector3(sx * 0.56, 0.95, -1.86), Vector3(sx * 0.74, 0.95, -1.58),
			Vector3(sx * 0.65, 1.72, -1.16), Vector3(sx * 0.60, 1.72, -1.24),
			glass, Vector3(sx * 0.65, 0.35, -0.75)
		)
		_add_quad_outward(
			st, Vector3(sx * 0.72, 1.08, -1.16), Vector3(sx * 0.78, 1.08, 0.22),
			Vector3(sx * 0.72, 1.70, 0.22), Vector3(sx * 0.64, 1.70, -1.16),
			glass, Vector3(sx, 0.1, 0.0)
		)

	var cb_col := Color(glass.r, glass.g, glass.b, 0.12)
	_add_quad_outward(
		st, Vector3(0.04, 0.56, -1.72), Vector3(0.64, 0.56, -1.72),
		Vector3(0.64, 0.56, -1.14), Vector3(0.04, 0.56, -1.14), cb_col, Vector3(0, -1, 0)
	)
	st.generate_normals()
	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.vertex_color_is_srgb = true
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.roughness = 0.08
	mat.metallic = 0.1
	mat.cull_mode = BaseMaterial3D.CULL_BACK
	var mesh := st.commit()
	mesh.surface_set_material(0, mat)
	return mesh


static func build_main_rotor_mesh(brand: BrandCatalog, spec: HeliSpec) -> ArrayMesh:
	var st := _begin_flat_st()
	var slate := brand.slate_dark
	var red := brand.primary_red
	var white := brand.secondary_white
	var star_col := Color(0.28, 0.30, 0.34, 1.0)

	_add_taper_tube_hex(st, Vector3(0.0, -0.06, 0.0), Vector3(0.0, 0.09, 0.0), 0.14, 0.11, slate)
	var count := maxi(spec.blade_count, 3)
	var radius := H125_ROTOR_DIAMETER_M * 0.5 if spec.id == "h125" else spec.rotor_radius_m
	for i in count:
		var angle := TAU * float(i) / float(count)
		var dir := Vector3(cos(angle), 0.0, sin(angle))
		var perp := Vector3(-sin(angle), 0.0, cos(angle))
		var up_v := Vector3(0.0, 0.032, 0.0)
		_add_blade_segment(st, dir, perp, 0.08, 0.42, 0.11, up_v, star_col)
		_add_box(st, dir * 0.44, Vector3(0.14, 0.09, 0.14), slate)
		var horn_pos := dir * 0.30 + perp * 0.12
		_add_beam(st, horn_pos, horn_pos + Vector3(0.0, -0.18, 0.0), 0.020, white)
		_add_blade_segment(st, dir, perp, 0.46, radius * 0.84, 0.16, up_v, slate)
		_add_blade_segment(st, dir, perp, radius * 0.84, radius * 0.93, 0.15, up_v, white)
		_add_blade_segment(st, dir, perp, radius * 0.93, radius, 0.14, up_v, red)

	st.generate_normals()
	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.vertex_color_is_srgb = true
	mat.roughness = 0.42
	mat.metallic = 0.22
	var mesh := st.commit()
	mesh.surface_set_material(0, mat)
	return mesh


static func build_rotor_disc_mesh(spec: HeliSpec) -> ArrayMesh:
	var st := _begin_flat_st()
	var radius := H125_ROTOR_DIAMETER_M * 0.5 if spec.id == "h125" else spec.rotor_radius_m
	var r_in := radius * 0.28
	var r_out := radius * 0.98
	var segs := 28
	var disc_col := Color(0.85, 0.88, 0.92, 0.13)
	for i in segs:
		var a0 := TAU * float(i) / float(segs)
		var a1 := TAU * float(i + 1) / float(segs)
		_add_quad_outward(
			st,
			Vector3(cos(a0) * r_in, 0.0, sin(a0) * r_in),
			Vector3(cos(a0) * r_out, 0.0, sin(a0) * r_out),
			Vector3(cos(a1) * r_out, 0.0, sin(a1) * r_out),
			Vector3(cos(a1) * r_in, 0.0, sin(a1) * r_in),
			disc_col, Vector3.UP
		)
	st.generate_normals()
	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.vertex_color_is_srgb = true
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	mat.roughness = 0.4
	var mesh := st.commit()
	mesh.surface_set_material(0, mat)
	return mesh


static func build_tail_rotor_mesh(brand: BrandCatalog) -> ArrayMesh:
	var st := _begin_flat_st()
	_add_box(st, Vector3.ZERO, Vector3(0.14, 0.14, 0.14), brand.slate_dark)
	for i in 2:
		var angle := PI * float(i)
		var dir := Vector3(0.0, cos(angle), sin(angle))
		var perp := Vector3(0.0, -sin(angle), cos(angle))
		_add_blade_segment(st, dir, perp, 0.08, 0.72, 0.09, Vector3(0.024, 0, 0), brand.slate_dark)
		_add_blade_segment(st, dir, perp, 0.72, 0.84, 0.085, Vector3(0.022, 0, 0), brand.secondary_white)
		_add_blade_segment(st, dir, perp, 0.84, 0.94, 0.08, Vector3(0.020, 0, 0), brand.primary_red)
	st.generate_normals()
	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.vertex_color_is_srgb = true
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.albedo_color = Color(1.0, 1.0, 1.0, 0.38)
	mat.roughness = 0.45
	var mesh := st.commit()
	mesh.surface_set_material(0, mat)
	return mesh


static func build_tail_rotor_blur_disc_mesh(brand: BrandCatalog) -> ArrayMesh:
	var st := _begin_flat_st()
	var segs := 24
	var bands := [
		{"r0": 0.14, "r1": 0.72, "col": Color(0.75, 0.78, 0.84, 0.22)},
		{"r0": 0.72, "r1": 0.84, "col": Color(
			brand.secondary_white.r, brand.secondary_white.g, brand.secondary_white.b, 0.32
		)},
		{"r0": 0.84, "r1": 0.94, "col": Color(
			brand.primary_red.r, brand.primary_red.g, brand.primary_red.b, 0.40
		)},
	]
	for band in bands:
		var r0: float = band["r0"]
		var r1: float = band["r1"]
		var col: Color = band["col"]
		for i in segs:
			var a0 := TAU * float(i) / float(segs)
			var a1 := TAU * float(i + 1) / float(segs)
			_add_quad_outward(
				st,
				Vector3(0.0, cos(a0) * r0, sin(a0) * r0),
				Vector3(0.0, cos(a0) * r1, sin(a0) * r1),
				Vector3(0.0, cos(a1) * r1, sin(a1) * r1),
				Vector3(0.0, cos(a1) * r0, sin(a1) * r0),
				col, Vector3.LEFT
			)
	st.generate_normals()
	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.vertex_color_is_srgb = true
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.cull_mode = BaseMaterial3D.CULL_DISABLED
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	var mesh := st.commit()
	mesh.surface_set_material(0, mat)
	return mesh


static func _build_swashplate_upper(root: Node3D, brand: BrandCatalog) -> Node3D:
	var swash := _ensure_pivot(root, "SwashplateUpper", Vector3(0.0, 2.38, 0.0))
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_smooth_group(-1)
	_add_taper_tube_hex(
		st, Vector3(0.0, -0.02, 0.0), Vector3(0.0, 0.03, 0.0), 0.25, 0.25, brand.secondary_white
	)
	_ensure_mesh_instance(swash, "SwashplateMesh", _commit_flat_mesh(st))
	return swash


static func _build_cockpit_interior_and_controls(root: Node3D, brand: BrandCatalog) -> Dictionary:
	var interior_inst := _ensure_mesh_instance(
		root, "CockpitInteriorMesh", _build_interior_static_mesh(brand)
	)
	interior_inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF

	var slate := brand.slate_dark
	var yellow := Color(0.95, 0.80, 0.12, 1.0)

	var cyclic_pivot := _ensure_pivot(root, "CyclicStickPivot", Vector3(0.38, 0.68, -1.38))
	var st_cyc := _begin_flat_st()
	_add_taper_tube_hex(st_cyc, Vector3.ZERO, Vector3(0.0, 0.26, -0.06), 0.018, 0.016, slate)
	_add_taper_tube_hex(
		st_cyc, Vector3(0.0, 0.26, -0.06), Vector3(0.0, 0.45, 0.02), 0.022, 0.026, slate
	)
	_add_box(st_cyc, Vector3(0.0, 0.46, 0.02), Vector3(0.055, 0.045, 0.065), slate)
	_add_box(st_cyc, Vector3(0.0, 0.485, 0.02), Vector3(0.020, 0.015, 0.020), brand.primary_red)
	_ensure_mesh_instance(cyclic_pivot, "CyclicStickMesh", _commit_flat_mesh(st_cyc))

	var col_pivot := _ensure_pivot(root, "CollectiveLeverPivot", Vector3(0.08, 0.72, -1.04))
	var st_col := _begin_flat_st()
	_add_taper_tube_hex(st_col, Vector3.ZERO, Vector3(0.0, 0.24, -0.32), 0.018, 0.018, slate)
	_add_taper_tube_hex(
		st_col, Vector3(0.0, 0.24, -0.32), Vector3(0.0, 0.32, -0.44),
		0.028, 0.028, Color(0.18, 0.20, 0.24)
	)
	_add_box(st_col, Vector3(0.0, 0.33, -0.47), Vector3(0.06, 0.04, 0.07), slate)
	_ensure_mesh_instance(col_pivot, "CollectiveLeverMesh", _commit_flat_mesh(st_col))

	var pedal_l := _ensure_pivot(root, "PedalLeftPivot", Vector3(0.24, 0.66, -1.58))
	var pedal_r := _ensure_pivot(root, "PedalRightPivot", Vector3(0.48, 0.66, -1.58))
	for p_pivot in [pedal_l, pedal_r]:
		var st_p := _begin_flat_st()
		_add_box(st_p, Vector3(0.0, 0.04, 0.0), Vector3(0.09, 0.12, 0.025), slate)
		_add_taper_tube_hex(st_p, Vector3(0.0, -0.04, 0.0), Vector3(0.0, 0.04, 0.0), 0.014, 0.014, slate)
		_ensure_mesh_instance(p_pivot, "PedalMesh", _commit_flat_mesh(st_p))

	var brake_pivot := _ensure_pivot(root, "RotorBrakePivot", Vector3(0.04, 1.74, -1.16))
	var st_brk := _begin_flat_st()
	_add_taper_tube_hex(st_brk, Vector3.ZERO, Vector3(0.0, -0.08, -0.18), 0.015, 0.014, yellow)
	_add_box(st_brk, Vector3(0.0, -0.09, -0.20), Vector3(0.04, 0.03, 0.05), yellow)
	_ensure_mesh_instance(brake_pivot, "RotorBrakeMesh", _commit_flat_mesh(st_brk))

	return {
		"interior": interior_inst,
		"cyclic_pivot": cyclic_pivot,
		"collective_pivot": col_pivot,
		"pedal_left_pivot": pedal_l,
		"pedal_right_pivot": pedal_r,
		"rotor_brake_pivot": brake_pivot,
	}


static func _build_interior_static_mesh(brand: BrandCatalog) -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_smooth_group(-1)

	var interior := Color(0.20, 0.22, 0.25, 1.0)
	var seat_col := Color(0.16, 0.18, 0.21, 1.0)
	var slate := brand.slate_dark
	var red := brand.primary_red
	var white := brand.secondary_white
	var orange := Color(0.96, 0.36, 0.06, 1.0)

	_add_box(st, Vector3(-0.34, 0.58, -1.15), Vector3(0.68, 0.06, 1.15), interior)
	_add_box(st, Vector3(0.34, 0.58, -0.82), Vector3(0.68, 0.06, 0.62), interior)
	_add_box(st, Vector3(0.0, 0.58, -0.12), Vector3(1.52, 0.06, 0.90), interior)

	_add_taper_box(
		st, Vector3(0.12, 0.60, -1.56), Vector3(0.18, 1.18, -1.66),
		Vector2(0.36, 0.24), Vector2(0.46, 0.20), slate
	)
	_add_box(st, Vector3(0.26, 1.33, -1.68), Vector3(0.62, 0.04, 0.28), slate)
	_add_box(st, Vector3(0.0, 1.78, -1.10), Vector3(0.26, 0.07, 0.38), slate)

	for sx in [-0.36, 0.36]:
		_add_box(st, Vector3(sx, 0.80, -0.95), Vector3(0.42, 0.12, 0.42), seat_col)
		_add_box(st, Vector3(sx, 1.14, -0.76), Vector3(0.40, 0.58, 0.10), seat_col)
		_add_box(st, Vector3(sx, 1.48, -0.76), Vector3(0.22, 0.14, 0.09), seat_col)
		_add_beam(st, Vector3(sx - 0.11, 1.38, -0.82), Vector3(sx - 0.04, 0.92, -0.84), 0.032, red)
		_add_beam(st, Vector3(sx + 0.11, 1.38, -0.82), Vector3(sx + 0.04, 0.92, -0.84), 0.032, red)
		_add_box(st, Vector3(sx, 0.90, -0.85), Vector3(0.10, 0.07, 0.04), white)

	# Rear 3-seat bench + orange medical rescue pack.
	_add_box(st, Vector3(0.0, 0.78, 0.02), Vector3(1.36, 0.12, 0.44), seat_col)
	_add_box(st, Vector3(0.0, 1.12, 0.22), Vector3(1.36, 0.54, 0.10), seat_col)
	for bx in [-0.42, 0.0, 0.42]:
		_add_beam(st, Vector3(bx - 0.08, 1.34, 0.16), Vector3(bx, 0.86, 0.14), 0.026, red)
		_add_beam(st, Vector3(bx + 0.08, 1.34, 0.16), Vector3(bx, 0.86, 0.14), 0.026, red)

	_add_box(st, Vector3(-0.42, 0.74, -0.44), Vector3(0.32, 0.22, 0.42), orange)
	_add_box(st, Vector3(-0.42, 0.855, -0.44), Vector3(0.14, 0.015, 0.045), white)
	_add_box(st, Vector3(-0.42, 0.855, -0.44), Vector3(0.045, 0.015, 0.14), white)
	return _commit_flat_mesh(st)


static func _build_exterior_decals(root: Node3D, brand: BrandCatalog) -> Node3D:
	var decals := _ensure_pivot(root, "ExteriorDecals", Vector3.ZERO)
	var company_lbl := brand.get_marking("company_upper", "AIR ZERMATT")
	var reg_lbl := brand.get_h125_registration()
	var model_lbl := brand.get_marking("aircraft_model", "AIRBUS H125")
	var eng_lbl := brand.get_marking("engine_brand", "SAFRAN")
	var hoist_lbl := brand.get_marking("hoist_brand", "GOODRICH")

	for sx in [-1.0, 1.0]:
		var tag := "R" if sx > 0.0 else "L"
		var yaw := 90.0 if sx > 0.0 else -90.0
		_ensure_decal_label(
			decals, "DecalAirZermatt_%s" % tag, company_lbl,
			Vector3(sx * 0.352, 1.44, 2.60), Vector3(0.0, yaw, 0.0), 56, brand.secondary_white
		)
		_ensure_decal_label(
			decals, "DecalReg_%s" % tag, reg_lbl,
			Vector3(sx * 0.222, 1.38, 4.75), Vector3(0.0, yaw, 0.0), 54, brand.secondary_white
		)
		_ensure_decal_label(
			decals, "DecalModel_%s" % tag, model_lbl,
			Vector3(sx * 0.855, 1.05, -0.45), Vector3(0.0, yaw, 0.0), 34, brand.slate_dark
		)
		_ensure_decal_label(
			decals, "DecalSafran_%s" % tag, eng_lbl,
			Vector3(sx * 0.455, 2.00, 0.48), Vector3(0.0, yaw, 0.0), 32, brand.slate_dark
		)

	_ensure_decal_label(
		decals, "DecalGoodrich", hoist_lbl,
		Vector3(1.27, 1.53, -0.35), Vector3(0.0, 90.0, 0.0), 24, brand.slate_dark
	)
	return decals


static func _ensure_decal_label(
	parent: Node3D, node_name: String, text_val: String,
	pos: Vector3, rot_deg: Vector3, font_sz: int, col: Color
) -> Label3D:
	var lbl := parent.get_node_or_null(node_name) as Label3D
	if lbl == null:
		lbl = Label3D.new()
		lbl.name = node_name
		parent.add_child(lbl)
	lbl.text = text_val
	lbl.position = pos
	lbl.rotation_degrees = rot_deg
	lbl.pixel_size = 0.0032
	lbl.font_size = font_sz
	lbl.modulate = col
	lbl.outline_size = 4
	lbl.outline_modulate = Color(0.08, 0.10, 0.12, 0.75)
	lbl.double_sided = false
	return lbl


static func _build_exterior_lights(root: Node3D) -> Dictionary:
	var spot := root.get_node_or_null("SearchlightSpot") as SpotLight3D
	if spot == null:
		spot = SpotLight3D.new()
		spot.name = "SearchlightSpot"
		spot.position = Vector3(0.0, 0.44, -1.85)
		spot.rotation = Vector3(deg_to_rad(-58.0), 0.0, 0.0)
		spot.spot_range = 65.0
		spot.spot_angle = 26.0
		spot.spot_attenuation = 1.15
		spot.light_color = Color(0.95, 0.97, 1.0)
		spot.light_energy = 5.5
		spot.shadow_enabled = false
		spot.visible = false
		root.add_child(spot)

	var red_c := Color(1.0, 0.14, 0.12)
	var grn_c := Color(0.14, 0.98, 0.30)
	var tail_c := Color(0.96, 0.98, 1.0)
	var strb_c := Color(1.0, 0.20, 0.15)
	var p_port := Vector3(-1.09, 1.38, 5.46)
	var p_stbd := Vector3(1.09, 1.38, 5.46)
	var p_tail := Vector3(0.0, 1.38, 7.24)
	var p_top := Vector3(0.0, 2.75, 7.82)
	var p_bel := Vector3(0.0, 0.44, 0.95)
	return {
		"searchlight_spot": spot,
		"searchlight_bulb": _ensure_light_bulb(
			root, "SearchlightBulb", Vector3(0.0, 0.45, -1.84), 0.055, Color(0.95, 0.97, 1.0)
		),
		"nav_port": _ensure_omni_light(root, "NavLightPort", p_port, red_c, 1.5, 0.03, 1.8),
		"nav_starboard": _ensure_omni_light(
			root, "NavLightStarboard", p_stbd, grn_c, 1.5, 0.03, 1.8
		),
		"nav_port_bulb": _ensure_light_bulb(root, "NavBulbPort", p_port, 0.026, red_c, true),
		"nav_starboard_bulb": _ensure_light_bulb(
			root, "NavBulbStarboard", p_stbd, 0.026, grn_c, true
		),
		"nav_tail_bulb": _ensure_light_bulb(root, "NavBulbTail", p_tail, 0.026, tail_c, true),
		"strobe_top": _ensure_omni_light(root, "StrobeBeaconTop", p_top, strb_c, 14.0, 0.0),
		"strobe_top_bulb": _ensure_light_bulb(root, "StrobeBulbTop", p_top, 0.042, strb_c, true),
		"strobe_belly": _ensure_omni_light(root, "StrobeBeaconBelly", p_bel, strb_c, 12.0, 0.0),
		"strobe_belly_bulb": _ensure_light_bulb(root, "StrobeBulbBelly", p_bel, 0.038, strb_c, true),
	}


static func _ensure_omni_light(
	parent: Node3D, node_name: String, pos: Vector3, col: Color,
	lrange: float, energy: float, attenuation: float = 1.0
) -> OmniLight3D:
	var light := parent.get_node_or_null(node_name) as OmniLight3D
	if light == null:
		light = OmniLight3D.new()
		light.name = node_name
		light.position = pos
		light.light_color = col
		light.omni_range = lrange
		light.omni_attenuation = attenuation
		light.light_energy = energy
		light.shadow_enabled = false
		parent.add_child(light)
	return light


static func _ensure_light_bulb(
	parent: Node3D, node_name: String, pos: Vector3,
	radius: float, col: Color, emissive_on: bool = false
) -> MeshInstance3D:
	var bulb := parent.get_node_or_null(node_name) as MeshInstance3D
	if bulb == null:
		bulb = MeshInstance3D.new()
		bulb.name = node_name
		bulb.position = pos
		var sph := SphereMesh.new()
		sph.radius = radius
		sph.height = radius * 2.0
		sph.radial_segments = 8
		sph.rings = 4
		bulb.mesh = sph
		var mat := StandardMaterial3D.new()
		mat.albedo_color = col
		mat.emission_enabled = emissive_on
		mat.emission = col
		mat.emission_energy_multiplier = 2.5 if emissive_on else 0.0
		bulb.material_override = mat
		bulb.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		parent.add_child(bulb)
	return bulb


static func _ensure_pivot(parent: Node3D, node_name: String, pos: Vector3) -> Node3D:
	var pivot := parent.get_node_or_null(node_name) as Node3D
	if pivot == null:
		pivot = Node3D.new()
		pivot.name = node_name
		pivot.position = pos
		parent.add_child(pivot)
	return pivot


static func _begin_flat_st() -> SurfaceTool:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_smooth_group(-1)
	return st


static func _commit_flat_mesh(st: SurfaceTool) -> ArrayMesh:
	st.generate_normals()
	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.vertex_color_is_srgb = true
	mat.roughness = 0.55
	mat.metallic = 0.15
	var mesh := st.commit()
	mesh.surface_set_material(0, mat)
	return mesh


static func _ensure_mesh_instance(
	parent: Node3D, node_name: String, mesh: ArrayMesh
) -> MeshInstance3D:
	var existing := parent.get_node_or_null(node_name) as MeshInstance3D
	if existing == null:
		existing = MeshInstance3D.new()
		existing.name = node_name
		parent.add_child(existing)
	existing.mesh = mesh
	return existing


static func _make_oct_ring(center: Vector3, rx: float, ry: float) -> Array[Vector3]:
	return [
		center + Vector3(-rx * 0.48, ry, 0), center + Vector3(rx * 0.48, ry, 0),
		center + Vector3(rx, ry * 0.38, 0), center + Vector3(rx, -ry * 0.38, 0),
		center + Vector3(rx * 0.52, -ry, 0), center + Vector3(-rx * 0.52, -ry, 0),
		center + Vector3(-rx, -ry * 0.38, 0), center + Vector3(-rx, ry * 0.38, 0),
	]


static func _make_oct_ring_y(center: Vector3, rx: float, rz: float) -> Array[Vector3]:
	var pts: Array[Vector3] = []
	for i in 8:
		var ang := TAU * float(i) / 8.0
		pts.append(center + Vector3(cos(ang) * rx, 0.0, sin(ang) * rz))
	return pts


static func _add_lofted_rings(
	st: SurfaceTool, rings: Array, face_colors: Array, cap_start: bool, cap_end: bool
) -> void:
	if rings.size() < 2:
		return
	var seg_count: int = (rings[0] as Array).size()
	for r_idx in rings.size() - 1:
		var r0: Array = rings[r_idx]
		var r1: Array = rings[r_idx + 1]
		var cols: Array = face_colors[mini(r_idx, face_colors.size() - 1)]
		var seg_mid := (_ring_center(r0) + _ring_center(r1)) * 0.5
		for i in seg_count:
			var ni := (i + 1) % seg_count
			var a := r0[i] as Vector3
			var b := r0[ni] as Vector3
			var c := r1[ni] as Vector3
			var d := r1[i] as Vector3
			var col := cols[i % cols.size()] as Color
			_add_quad_outward(st, a, b, c, d, col, (a + b + c + d) * 0.25 - seg_mid)
	if cap_start:
		var r_first: Array = rings[0]
		var cap_c := _ring_center(r_first)
		var out_dir := (cap_c - _ring_center(rings[1] as Array)).normalized()
		var col0: Color = (face_colors[0] as Array)[0]
		for i in seg_count:
			_add_tri_outward(st, cap_c, r_first[(i + 1) % seg_count], r_first[i], col0, out_dir)
	if cap_end:
		var r_last: Array = rings[rings.size() - 1]
		var cap_c := _ring_center(r_last)
		var out_dir := (cap_c - _ring_center(rings[rings.size() - 2] as Array)).normalized()
		var col_e: Color = (face_colors[face_colors.size() - 1] as Array)[0]
		for i in seg_count:
			_add_tri_outward(st, cap_c, r_last[i], r_last[(i + 1) % seg_count], col_e, out_dir)


static func _ring_center(ring: Array) -> Vector3:
	var c := Vector3.ZERO
	for v in ring:
		c += v as Vector3
	return c / float(maxi(ring.size(), 1))


static func _add_taper_tube_hex(
	st: SurfaceTool, p0: Vector3, p1: Vector3, r0: float, r1: float, col: Color
) -> void:
	var axis := p1 - p0
	if axis.length_squared() < 1e-6:
		return
	var fwd := axis.normalized()
	var ref := Vector3.UP if absf(fwd.dot(Vector3.UP)) < 0.9 else Vector3.RIGHT
	var side := fwd.cross(ref).normalized()
	var up := side.cross(fwd).normalized()
	var ring0: Array[Vector3] = []
	var ring1: Array[Vector3] = []
	var cols: Array[Color] = []
	for i in 6:
		var dir := side * cos(TAU * float(i) / 6.0) + up * sin(TAU * float(i) / 6.0)
		ring0.append(p0 + dir * r0)
		ring1.append(p1 + dir * r1)
		cols.append(col)
	_add_lofted_rings(st, [ring0, ring1], [cols], true, true)


static func _add_blade_segment(
	st: SurfaceTool, dir: Vector3, perp: Vector3,
	r0: float, r1: float, half_chord: float, half_thick_vec: Vector3, col: Color
) -> void:
	var c0 := dir * r0
	var c1 := dir * r1
	var w := perp * half_chord
	_add_hex_from_corners(st, [
		c0 - w - half_thick_vec, c0 + w - half_thick_vec,
		c0 + w + half_thick_vec, c0 - w + half_thick_vec,
		c1 - w - half_thick_vec, c1 + w - half_thick_vec,
		c1 + w + half_thick_vec, c1 - w + half_thick_vec,
	], col)


static func _add_star_motif(
	st: SurfaceTool, center: Vector3, axis_u: Vector3, axis_v: Vector3,
	out_normal: Vector3, outer_r: float, col: Color
) -> void:
	var inner_r := outer_r * 0.39
	var ring: Array[Vector3] = []
	for i in 10:
		var ang := deg_to_rad(90.0 + float(i) * 36.0)
		var r := outer_r if (i % 2 == 0) else inner_r
		ring.append(center + axis_u * (cos(ang) * r) + axis_v * (sin(ang) * r))
	for i in 10:
		_add_tri_outward(st, center, ring[i], ring[(i + 1) % 10], col, out_normal)


static func _add_box(st: SurfaceTool, center: Vector3, size: Vector3, col: Color) -> void:
	_add_taper_box(
		st, center + Vector3(0.0, 0.0, size.z * 0.5), center - Vector3(0.0, 0.0, size.z * 0.5),
		Vector2(size.x, size.y), Vector2(size.x, size.y), col
	)


static func _add_taper_box(
	st: SurfaceTool, c0: Vector3, c1: Vector3, size0: Vector2, size1: Vector2, col: Color
) -> void:
	var hx0 := size0.x * 0.5
	var hy0 := size0.y * 0.5
	var hx1 := size1.x * 0.5
	var hy1 := size1.y * 0.5
	_add_hex_from_corners(st, [
		c0 + Vector3(-hx0, -hy0, 0.0), c0 + Vector3(hx0, -hy0, 0.0),
		c0 + Vector3(hx0, hy0, 0.0), c0 + Vector3(-hx0, hy0, 0.0),
		c1 + Vector3(-hx1, -hy1, 0.0), c1 + Vector3(hx1, -hy1, 0.0),
		c1 + Vector3(hx1, hy1, 0.0), c1 + Vector3(-hx1, hy1, 0.0),
	], col)


static func _add_beam(
	st: SurfaceTool, p0: Vector3, p1: Vector3, thickness: float, col: Color
) -> void:
	var axis := p1 - p0
	if axis.length_squared() < 1e-6:
		return
	var fwd := axis.normalized()
	var ref := Vector3.UP if absf(fwd.dot(Vector3.UP)) < 0.9 else Vector3.RIGHT
	var side := fwd.cross(ref).normalized() * (thickness * 0.5)
	var up := side.cross(fwd).normalized() * (thickness * 0.5)
	_add_hex_from_corners(st, [
		p0 - side - up, p0 + side - up, p0 + side + up, p0 - side + up,
		p1 - side - up, p1 + side - up, p1 + side + up, p1 - side + up,
	], col)


static func _add_hex_from_corners(st: SurfaceTool, p: Array, col: Color) -> void:
	var center := Vector3.ZERO
	for v in p:
		center += v
	center /= float(p.size())
	for f in [[0, 1, 2, 3], [4, 7, 6, 5], [0, 4, 5, 1], [2, 6, 7, 3], [0, 3, 7, 4], [1, 5, 6, 2]]:
		var a: Vector3 = p[f[0]]
		var b: Vector3 = p[f[1]]
		var c: Vector3 = p[f[2]]
		var d: Vector3 = p[f[3]]
		_add_quad_outward(st, a, b, c, d, col, (a + b + c + d) * 0.25 - center)

static func _add_quad_outward(
	st: SurfaceTool, a: Vector3, b: Vector3, c: Vector3, d: Vector3, col: Color, out_hint: Vector3
) -> void:
	_add_tri_outward(st, a, b, c, col, out_hint)
	_add_tri_outward(st, a, c, d, col, out_hint)

static func _add_tri_outward(
	st: SurfaceTool, a: Vector3, b: Vector3, c: Vector3, col: Color, out_hint: Vector3
) -> void:
	var n := (c - a).cross(b - a)
	st.set_color(col)
	if n.dot(out_hint) >= 0.0:
		st.add_vertex(a)
		st.add_vertex(b)
		st.add_vertex(c)
	else:
		st.add_vertex(a)
		st.add_vertex(c)
		st.add_vertex(b)
