class_name H125MeshBuilder
extends RefCounted
## Scripted flat-shaded low-poly Airbus H125 geometry builder & drop-in .glb loader.

const H125_GLB_PATH := "res://assets/models/helicopters/h125.glb"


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
		var fuselage_mesh := build_fuselage_mesh(brand)
		body_inst = _ensure_mesh_instance(root, "FuselageMesh", fuselage_mesh)
	body_inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON

	var canopy_inst := glb_nodes.get("canopy") as MeshInstance3D
	if canopy_inst == null:
		var canopy_mesh := build_canopy_mesh(brand)
		canopy_inst = _ensure_mesh_instance(root, "CanopyMesh", canopy_mesh)
	canopy_inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF

	var main_inst := glb_nodes.get("main_rotor") as MeshInstance3D
	if main_inst == null:
		var main_rotor_mesh := build_main_rotor_mesh(brand, spec)
		main_inst = _ensure_mesh_instance(main_socket, "MainRotorBlades", main_rotor_mesh)
	main_inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON

	var rotor_disc_mesh := build_rotor_disc_mesh(spec)
	var disc_inst := _ensure_mesh_instance(main_socket, "MainRotorBlurDisc", rotor_disc_mesh)
	disc_inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF

	var tail_inst := glb_nodes.get("tail_rotor") as MeshInstance3D
	if tail_inst == null:
		var tail_rotor_mesh := build_tail_rotor_mesh(brand)
		tail_inst = _ensure_mesh_instance(tail_socket, "TailRotorBlades", tail_rotor_mesh)
	tail_inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON

	var tail_disc_mesh := build_tail_rotor_blur_disc_mesh(brand)
	var tail_disc_inst := _ensure_mesh_instance(
		tail_socket, "TailRotorBlurDisc", tail_disc_mesh
	)
	tail_disc_inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF

	return {
		"fuselage": body_inst,
		"canopy": canopy_inst,
		"main_rotor": main_inst,
		"rotor_disc": disc_inst,
		"tail_rotor": tail_inst,
		"tail_rotor_disc": tail_disc_inst,
	}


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
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_smooth_group(-1)

	var red := brand.primary_red
	var white := brand.secondary_white
	var slate := brand.slate_dark
	var interior := Color(0.22, 0.24, 0.27, 1.0)
	var seat_col := Color(0.16, 0.18, 0.21, 1.0)

	# 1. Multi-station lofted octagonal lower hull & streamlined nose prow.
	var hull_rings := [
		_make_oct_ring(Vector3(0.0, 0.80, -2.54), 0.22, 0.11),
		_make_oct_ring(Vector3(0.0, 0.79, -2.26), 0.50, 0.19),
		_make_oct_ring(Vector3(0.0, 0.76, -1.78), 0.74, 0.23),
		_make_oct_ring(Vector3(0.0, 0.68, -1.08), 0.83, 0.21),
		_make_oct_ring(Vector3(0.0, 0.68, 0.36), 0.85, 0.22),
	]
	var hull_face_cols := [
		[slate, red, red, red, red, red, red, slate],
		[slate, white, red, red, red, red, white, slate],
		[interior, red, red, red, red, red, red, interior],
		[interior, red, red, red, red, red, red, interior],
	]
	_add_lofted_rings(st, hull_rings, hull_face_cols, true, true)

	# Nose white cheatline & crisp 5-point star emblem on prow.
	_add_box(st, Vector3(0.0, 0.81, -2.545), Vector3(0.38, 0.05, 0.03), white)
	_add_star_motif(
		st,
		Vector3(0.0, 0.81, -2.565),
		Vector3(1.0, 0.0, 0.0),
		Vector3(0.0, 1.0, 0.0),
		Vector3(0.0, 0.0, -1.0),
		0.11,
		white
	)

	# 2. Aft cabin bulkhead tapering smoothly into tailboom root.
	var aft_rings := [
		_make_oct_ring(Vector3(0.0, 1.18, 0.28), 0.85, 0.62),
		_make_oct_ring(Vector3(0.0, 1.24, 0.78), 0.76, 0.56),
		_make_oct_ring(Vector3(0.0, 1.29, 1.18), 0.58, 0.46),
		_make_oct_ring(Vector3(0.0, 1.32, 1.48), 0.41, 0.36),
	]
	var aft_cols := [
		[white, white, red, red, red, red, red, white],
		[white, white, red, red, red, red, red, white],
		[white, white, red, red, red, red, red, white],
	]
	_add_lofted_rings(st, aft_rings, aft_cols, true, false)

	# 3. Sculpted beveled roof cap above windshield (clears pilot eye line y = 1.48).
	var roof_rings := [
		_make_oct_ring(Vector3(0.0, 1.79, -1.24), 0.63, 0.07),
		_make_oct_ring(Vector3(0.0, 1.84, -0.58), 0.72, 0.09),
		_make_oct_ring(Vector3(0.0, 1.84, 0.34), 0.74, 0.10),
	]
	var roof_cols := [
		[white, white, white, white, interior, interior, white, white],
		[white, white, white, white, interior, interior, white, white],
	]
	_add_lofted_rings(st, roof_rings, roof_cols, true, true)

	# 4. Curved lofted doghouse turbine cowling + front intake + aft exhaust nozzle.
	var doghouse_rings := [
		_make_oct_ring(Vector3(0.0, 1.93, -0.56), 0.32, 0.11),
		_make_oct_ring(Vector3(0.0, 1.98, -0.22), 0.44, 0.19),
		_make_oct_ring(Vector3(0.0, 1.99, 0.46), 0.43, 0.20),
		_make_oct_ring(Vector3(0.0, 1.91, 1.18), 0.30, 0.15),
		_make_oct_ring(Vector3(0.0, 1.86, 1.48), 0.20, 0.12),
	]
	var doghouse_cols := [
		[white, white, white, slate, slate, slate, white, white],
		[white, white, white, white, white, white, white, white],
		[white, white, white, white, white, white, white, white],
		[white, white, slate, slate, slate, slate, slate, white],
	]
	_add_lofted_rings(st, doghouse_rings, doghouse_cols, false, false)
	# Intake cowl recess & aft exhaust tailpipe.
	_add_taper_tube_hex(
		st, Vector3(0.0, 1.93, -0.52), Vector3(0.0, 1.93, -0.66), 0.26, 0.22, slate
	)
	_add_taper_tube_hex(
		st, Vector3(0.0, 1.86, 1.44), Vector3(0.0, 1.84, 1.76), 0.15, 0.12, slate
	)
	# Sculpted hexagonal main rotor mast fairing.
	var mast_rings := [
		_make_oct_ring_y(Vector3(0.0, 2.08, 0.0), 0.18, 0.18),
		_make_oct_ring_y(Vector3(0.0, 2.34, 0.0), 0.13, 0.13),
		_make_oct_ring_y(Vector3(0.0, 2.50, 0.0), 0.11, 0.11),
	]
	_add_lofted_rings(
		st,
		mast_rings,
		[[slate, slate, slate, slate, slate, slate, slate, slate],
		[slate, slate, slate, slate, slate, slate, slate, slate]],
		false,
		true
	)

	# 5. Lower side doors with white diagonal stripe + angled wrap-around windshield frames.
	for side_sign in [-1.0, 1.0]:
		var sx: float = side_sign * 0.82
		_add_box(st, Vector3(sx, 0.88, -0.45), Vector3(0.08, 0.42, 1.72), red)
		_add_box(
			st, Vector3(sx + side_sign * 0.01, 1.05, -0.45), Vector3(0.07, 0.09, 1.66), white
		)
		# Forward angled cheek pillar & windshield A-pillar.
		_add_beam(
			st,
			Vector3(side_sign * 0.56, 0.94, -1.86),
			Vector3(side_sign * 0.61, 1.77, -1.24),
			0.042,
			slate
		)
		_add_beam(
			st,
			Vector3(side_sign * 0.74, 0.94, -1.58),
			Vector3(side_sign * 0.65, 1.77, -1.16),
			0.040,
			slate
		)
		_add_beam(
			st,
			Vector3(side_sign * 0.80, 0.95, 0.24),
			Vector3(side_sign * 0.72, 1.81, 0.24),
			0.052,
			slate
		)
	_add_beam(st, Vector3(0.0, 0.95, -1.92), Vector3(0.0, 1.78, -1.25), 0.032, slate)

	# 6. Cockpit interior (open right chin window, console hood, pilot & passenger seats).
	_add_box(st, Vector3(-0.34, 0.58, -1.15), Vector3(0.68, 0.06, 1.15), interior)
	_add_box(st, Vector3(0.34, 0.58, -0.82), Vector3(0.68, 0.06, 0.62), interior)
	_add_box(st, Vector3(0.28, 1.06, -1.68), Vector3(0.56, 0.26, 0.22), slate)
	_add_box(st, Vector3(0.28, 1.32, -1.70), Vector3(0.58, 0.04, 0.28), slate)
	for sx_seat in [-0.36, 0.36]:
		_add_box(st, Vector3(sx_seat, 0.80, -0.95), Vector3(0.42, 0.12, 0.42), seat_col)
		_add_box(st, Vector3(sx_seat, 1.14, -0.76), Vector3(0.40, 0.58, 0.10), seat_col)
	_add_beam(st, Vector3(0.36, 0.62, -1.22), Vector3(0.36, 1.02, -1.14), 0.035, slate)
	_add_beam(st, Vector3(0.12, 0.66, -0.92), Vector3(0.12, 0.86, -1.18), 0.03, slate)

	# 7. Smooth multi-station tapered octagonal tailboom.
	var boom_rings := [
		_make_oct_ring(Vector3(0.0, 1.32, 1.44), 0.41, 0.36),
		_make_oct_ring(Vector3(0.0, 1.34, 3.10), 0.29, 0.28),
		_make_oct_ring(Vector3(0.0, 1.36, 5.05), 0.18, 0.20),
		_make_oct_ring(Vector3(0.0, 1.38, 6.82), 0.11, 0.13),
	]
	var boom_cols := [
		[white, white, red, red, red, red, red, white],
		[white, white, red, red, red, red, red, white],
		[white, white, red, red, red, red, red, white],
	]
	_add_lofted_rings(st, boom_rings, boom_cols, false, true)

	# Horizontal stabilizer with tapered wingtip endplates.
	_add_taper_box(
		st,
		Vector3(0.0, 1.34, 5.05),
		Vector3(0.0, 1.34, 5.48),
		Vector2(2.12, 0.07),
		Vector2(1.94, 0.04),
		red
	)
	_add_box(st, Vector3(-1.05, 1.38, 5.26), Vector3(0.06, 0.24, 0.44), white)
	_add_box(st, Vector3(1.05, 1.38, 5.26), Vector3(0.06, 0.24, 0.44), white)

	# Swept vertical tail fin + ventral fin + white tip + crisp 5-point stars on both sides.
	_add_taper_box(
		st,
		Vector3(0.0, 1.40, 6.62),
		Vector3(0.0, 2.38, 7.18),
		Vector2(0.14, 0.92),
		Vector2(0.10, 0.56),
		red
	)
	_add_taper_box(
		st,
		Vector3(0.0, 2.38, 7.18),
		Vector3(0.0, 2.68, 7.36),
		Vector2(0.10, 0.56),
		Vector2(0.08, 0.40),
		white
	)
	_add_taper_box(
		st,
		Vector3(0.0, 1.15, 6.55),
		Vector3(0.0, 0.74, 6.90),
		Vector2(0.10, 0.65),
		Vector2(0.06, 0.34),
		red
	)
	_add_star_motif(
		st,
		Vector3(0.082, 1.88, 6.92),
		Vector3(0.0, 0.0, -1.0),
		Vector3(0.0, 1.0, 0.0),
		Vector3(1.0, 0.0, 0.0),
		0.28,
		white
	)
	_add_star_motif(
		st,
		Vector3(-0.082, 1.88, 6.92),
		Vector3(0.0, 0.0, 1.0),
		Vector3(0.0, 1.0, 0.0),
		Vector3(-1.0, 0.0, 0.0),
		0.28,
		white
	)

	# 8. Rounded hexagonal skid tubes & arched cross-struts (resting at y = 0.0).
	for side_x in [-0.98, 0.98]:
		_add_taper_tube_hex(
			st,
			Vector3(side_x, 0.048, 1.58),
			Vector3(side_x, 0.048, -2.24),
			0.048,
			0.048,
			slate
		)
		_add_taper_tube_hex(
			st,
			Vector3(side_x, 0.048, -2.22),
			Vector3(side_x, 0.28, -2.58),
			0.046,
			0.036,
			slate
		)
	for cz in [-1.18, 0.85]:
		for side_sign2 in [-1.0, 1.0]:
			var knee := Vector3(side_sign2 * 0.86, 0.34, cz)
			_add_taper_tube_hex(
				st, Vector3(side_sign2 * 0.98, 0.06, cz), knee, 0.040, 0.038, slate
			)
			_add_taper_tube_hex(
				st, knee, Vector3(side_sign2 * 0.62, 0.52, cz), 0.038, 0.036, slate
			)
		_add_taper_tube_hex(
			st, Vector3(-0.62, 0.50, cz), Vector3(0.62, 0.50, cz), 0.038, 0.038, slate
		)

	# Tailboom skid guard.
	_add_taper_tube_hex(
		st, Vector3(0.0, 1.24, 5.45), Vector3(0.0, 0.82, 5.95), 0.026, 0.022, slate
	)

	# Starboard side rescue hoist boom & winch drum.
	_add_taper_tube_hex(
		st, Vector3(0.74, 1.56, -0.35), Vector3(1.18, 1.58, -0.35), 0.032, 0.030, slate
	)
	_add_taper_tube_hex(
		st, Vector3(0.74, 1.28, -0.35), Vector3(1.12, 1.54, -0.35), 0.024, 0.024, slate
	)
	_add_box(st, Vector3(1.16, 1.52, -0.35), Vector3(0.14, 0.16, 0.18), white)

	st.generate_normals()
	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.vertex_color_is_srgb = true
	mat.roughness = 0.48
	mat.metallic = 0.12
	var mesh := st.commit()
	mesh.surface_set_material(0, mat)
	return mesh


static func build_canopy_mesh(brand: BrandCatalog) -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_smooth_group(-1)
	var glass := brand.canopy_tint

	# Multi-pane angled wrap-around windshield (center + left/right cheek panes).
	var cl := Vector3(-0.56, 0.95, -1.86)
	var cr := Vector3(0.56, 0.95, -1.86)
	var tr := Vector3(0.60, 1.72, -1.24)
	var tl := Vector3(-0.60, 1.72, -1.24)
	_add_quad_outward(st, cl, cr, tr, tl, glass, Vector3(0.0, 0.45, -1.0))

	for sx in [-1.0, 1.0]:
		var b0 := Vector3(sx * 0.56, 0.95, -1.86)
		var b1 := Vector3(sx * 0.74, 0.95, -1.58)
		var t1 := Vector3(sx * 0.65, 1.72, -1.16)
		var t0 := Vector3(sx * 0.60, 1.72, -1.24)
		_add_quad_outward(st, b0, b1, t1, t0, glass, Vector3(sx * 0.65, 0.35, -0.75))

	# Upper side door glazing.
	for sx in [-1.0, 1.0]:
		var p0 := Vector3(sx * 0.72, 1.08, -1.16)
		var p1 := Vector3(sx * 0.78, 1.08, 0.22)
		var p2 := Vector3(sx * 0.72, 1.70, 0.22)
		var p3 := Vector3(sx * 0.64, 1.70, -1.16)
		_add_quad_outward(st, p0, p1, p2, p3, glass, Vector3(sx, 0.1, 0.0))

	# Chin-bubble downward floor window (under right pilot feet).
	var cb0 := Vector3(0.04, 0.56, -1.72)
	var cb1 := Vector3(0.64, 0.56, -1.72)
	var cb2 := Vector3(0.64, 0.56, -1.14)
	var cb3 := Vector3(0.04, 0.56, -1.14)
	var cb_col := Color(glass.r, glass.g, glass.b, 0.12)
	_add_quad_outward(st, cb0, cb1, cb2, cb3, cb_col, Vector3(0, -1, 0))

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
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_smooth_group(-1)

	var slate := brand.slate_dark
	var red := brand.primary_red
	var white := brand.secondary_white

	_add_box(st, Vector3(0.0, 0.0, 0.0), Vector3(0.42, 0.16, 0.42), slate)

	var count := maxi(spec.blade_count, 2)
	var radius := spec.rotor_radius_m
	for i in count:
		var angle := TAU * float(i) / float(count)
		var dir := Vector3(cos(angle), 0.0, sin(angle))
		var perp := Vector3(-sin(angle), 0.0, cos(angle))
		_add_blade_segment(st, dir, perp, 0.25, radius * 0.84, 0.16, 0.035, slate)
		_add_blade_segment(st, dir, perp, radius * 0.84, radius * 0.93, 0.15, 0.032, white)
		_add_blade_segment(st, dir, perp, radius * 0.93, radius, 0.14, 0.030, red)

	st.generate_normals()
	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.vertex_color_is_srgb = true
	mat.roughness = 0.45
	mat.metallic = 0.2
	var mesh := st.commit()
	mesh.surface_set_material(0, mat)
	return mesh


static func build_rotor_disc_mesh(spec: HeliSpec) -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_smooth_group(-1)
	var r_in := spec.rotor_radius_m * 0.28
	var r_out := spec.rotor_radius_m * 0.98
	var segs := 28
	var disc_col := Color(0.85, 0.88, 0.92, 0.13)
	for i in segs:
		var a0 := TAU * float(i) / float(segs)
		var a1 := TAU * float(i + 1) / float(segs)
		var p0 := Vector3(cos(a0) * r_in, 0.0, sin(a0) * r_in)
		var p1 := Vector3(cos(a0) * r_out, 0.0, sin(a0) * r_out)
		var p2 := Vector3(cos(a1) * r_out, 0.0, sin(a1) * r_out)
		var p3 := Vector3(cos(a1) * r_in, 0.0, sin(a1) * r_in)
		_add_quad_outward(st, p0, p1, p2, p3, disc_col, Vector3.UP)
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
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_smooth_group(-1)
	var slate := brand.slate_dark
	var red := brand.primary_red
	var white := brand.secondary_white

	_add_box(st, Vector3(0.0, 0.0, 0.0), Vector3(0.14, 0.14, 0.14), slate)
	for i in 2:
		var angle := PI * float(i)
		var dir := Vector3(0.0, cos(angle), sin(angle))
		var perp := Vector3(0.0, -sin(angle), cos(angle))
		_add_blade_segment_x(st, dir, perp, 0.08, 0.72, 0.09, 0.024, slate)
		_add_blade_segment_x(st, dir, perp, 0.72, 0.84, 0.085, 0.022, white)
		_add_blade_segment_x(st, dir, perp, 0.84, 0.94, 0.08, 0.020, red)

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
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_smooth_group(-1)
	var segs := 24
	var inner_col := Color(0.75, 0.78, 0.84, 0.22)
	var white_band := Color(
		brand.secondary_white.r, brand.secondary_white.g, brand.secondary_white.b, 0.32
	)
	var red_band := Color(brand.primary_red.r, brand.primary_red.g, brand.primary_red.b, 0.40)

	var bands := [
		{"r0": 0.14, "r1": 0.72, "col": inner_col},
		{"r0": 0.72, "r1": 0.84, "col": white_band},
		{"r0": 0.84, "r1": 0.94, "col": red_band},
	]
	for band in bands:
		var r0: float = band["r0"]
		var r1: float = band["r1"]
		var col: Color = band["col"]
		for i in segs:
			var a0 := TAU * float(i) / float(segs)
			var a1 := TAU * float(i + 1) / float(segs)
			var p0 := Vector3(0.0, cos(a0) * r0, sin(a0) * r0)
			var p1 := Vector3(0.0, cos(a0) * r1, sin(a0) * r1)
			var p2 := Vector3(0.0, cos(a1) * r1, sin(a1) * r1)
			var p3 := Vector3(0.0, cos(a1) * r0, sin(a1) * r0)
			_add_quad_outward(st, p0, p1, p2, p3, col, Vector3.LEFT)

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


static func _ensure_mesh_instance(
	parent: Node3D,
	node_name: String,
	mesh: ArrayMesh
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
		center + Vector3(-rx * 0.48, ry, 0.0),
		center + Vector3(rx * 0.48, ry, 0.0),
		center + Vector3(rx, ry * 0.38, 0.0),
		center + Vector3(rx, -ry * 0.38, 0.0),
		center + Vector3(rx * 0.52, -ry, 0.0),
		center + Vector3(-rx * 0.52, -ry, 0.0),
		center + Vector3(-rx, -ry * 0.38, 0.0),
		center + Vector3(-rx, ry * 0.38, 0.0),
	]


static func _make_oct_ring_y(center: Vector3, rx: float, rz: float) -> Array[Vector3]:
	var pts: Array[Vector3] = []
	for i in 8:
		var ang := TAU * float(i) / 8.0
		pts.append(center + Vector3(cos(ang) * rx, 0.0, sin(ang) * rz))
	return pts


static func _add_lofted_rings(
	st: SurfaceTool,
	rings: Array,
	face_colors: Array,
	cap_start: bool,
	cap_end: bool
) -> void:
	if rings.size() < 2:
		return
	var seg_count: int = (rings[0] as Array).size()
	for r_idx in rings.size() - 1:
		var r0: Array = rings[r_idx]
		var r1: Array = rings[r_idx + 1]
		var cols: Array = face_colors[mini(r_idx, face_colors.size() - 1)]
		var c0 := _ring_center(r0)
		var c1 := _ring_center(r1)
		var seg_mid := (c0 + c1) * 0.5
		for i in seg_count:
			var ni := (i + 1) % seg_count
			var a := r0[i] as Vector3
			var b := r0[ni] as Vector3
			var c := r1[ni] as Vector3
			var d := r1[i] as Vector3
			var fc := (a + b + c + d) * 0.25
			var col: Color = cols[i % cols.size()]
			_add_quad_outward(st, a, b, c, d, col, fc - seg_mid)

	if cap_start:
		var first_ring: Array = rings[0]
		var next_ring: Array = rings[1]
		var cap_c := _ring_center(first_ring)
		var out_dir := (cap_c - _ring_center(next_ring)).normalized()
		var col0: Color = (face_colors[0] as Array)[0]
		for i in seg_count:
			var ni := (i + 1) % seg_count
			_add_tri_outward(st, cap_c, first_ring[ni], first_ring[i], col0, out_dir)

	if cap_end:
		var last_ring: Array = rings[rings.size() - 1]
		var prev_ring: Array = rings[rings.size() - 2]
		var cap_c := _ring_center(last_ring)
		var out_dir := (cap_c - _ring_center(prev_ring)).normalized()
		var last_cols: Array = face_colors[face_colors.size() - 1]
		var col_end: Color = last_cols[0]
		for i in seg_count:
			var ni := (i + 1) % seg_count
			_add_tri_outward(st, cap_c, last_ring[i], last_ring[ni], col_end, out_dir)


static func _ring_center(ring: Array) -> Vector3:
	var c := Vector3.ZERO
	for v in ring:
		c += v as Vector3
	return c / float(maxi(ring.size(), 1))


static func _add_taper_tube_hex(
	st: SurfaceTool,
	p0: Vector3,
	p1: Vector3,
	r0: float,
	r1: float,
	col: Color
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
		var ang := TAU * float(i) / 6.0
		var dir := side * cos(ang) + up * sin(ang)
		ring0.append(p0 + dir * r0)
		ring1.append(p1 + dir * r1)
		cols.append(col)
	_add_lofted_rings(st, [ring0, ring1], [cols], true, true)


static func _add_blade_segment(
	st: SurfaceTool,
	dir: Vector3,
	perp: Vector3,
	r0: float,
	r1: float,
	half_chord: float,
	half_thick: float,
	col: Color
) -> void:
	var c0 := dir * r0
	var c1 := dir * r1
	var up := Vector3(0.0, half_thick, 0.0)
	var w := perp * half_chord
	var pts := [
		c0 - w - up, c0 + w - up, c0 + w + up, c0 - w + up,
		c1 - w - up, c1 + w - up, c1 + w + up, c1 - w + up,
	]
	_add_hex_from_corners(st, pts, col)


static func _add_blade_segment_x(
	st: SurfaceTool,
	dir: Vector3,
	perp: Vector3,
	r0: float,
	r1: float,
	half_chord: float,
	half_thick: float,
	col: Color
) -> void:
	var c0 := dir * r0
	var c1 := dir * r1
	var side := Vector3(half_thick, 0.0, 0.0)
	var w := perp * half_chord
	var pts := [
		c0 - w - side, c0 + w - side, c0 + w + side, c0 - w + side,
		c1 - w - side, c1 + w - side, c1 + w + side, c1 - w + side,
	]
	_add_hex_from_corners(st, pts, col)


static func _add_star_motif(
	st: SurfaceTool,
	center: Vector3,
	axis_u: Vector3,
	axis_v: Vector3,
	out_normal: Vector3,
	outer_r: float,
	col: Color
) -> void:
	var inner_r := outer_r * 0.39
	var ring: Array[Vector3] = []
	for i in 10:
		var ang := deg_to_rad(90.0 + float(i) * 36.0)
		var r := outer_r if (i % 2 == 0) else inner_r
		ring.append(center + axis_u * (cos(ang) * r) + axis_v * (sin(ang) * r))
	for i in 10:
		var p1: Vector3 = ring[i]
		var p2: Vector3 = ring[(i + 1) % 10]
		_add_tri_outward(st, center, p1, p2, col, out_normal)


static func _add_box(st: SurfaceTool, center: Vector3, size: Vector3, col: Color) -> void:
	_add_taper_box(
		st,
		center + Vector3(0.0, 0.0, size.z * 0.5),
		center - Vector3(0.0, 0.0, size.z * 0.5),
		Vector2(size.x, size.y),
		Vector2(size.x, size.y),
		col
	)


static func _add_taper_box(
	st: SurfaceTool,
	c0: Vector3,
	c1: Vector3,
	size0: Vector2,
	size1: Vector2,
	col: Color
) -> void:
	var hx0 := size0.x * 0.5
	var hy0 := size0.y * 0.5
	var hx1 := size1.x * 0.5
	var hy1 := size1.y * 0.5
	var pts := [
		c0 + Vector3(-hx0, -hy0, 0.0),
		c0 + Vector3(hx0, -hy0, 0.0),
		c0 + Vector3(hx0, hy0, 0.0),
		c0 + Vector3(-hx0, hy0, 0.0),
		c1 + Vector3(-hx1, -hy1, 0.0),
		c1 + Vector3(hx1, -hy1, 0.0),
		c1 + Vector3(hx1, hy1, 0.0),
		c1 + Vector3(-hx1, hy1, 0.0),
	]
	_add_hex_from_corners(st, pts, col)


static func _add_beam(
	st: SurfaceTool,
	p0: Vector3,
	p1: Vector3,
	thickness: float,
	col: Color
) -> void:
	var axis := p1 - p0
	if axis.length_squared() < 1e-6:
		return
	var fwd := axis.normalized()
	var ref := Vector3.UP if absf(fwd.dot(Vector3.UP)) < 0.9 else Vector3.RIGHT
	var side := fwd.cross(ref).normalized() * (thickness * 0.5)
	var up := side.cross(fwd).normalized() * (thickness * 0.5)
	var pts := [
		p0 - side - up, p0 + side - up, p0 + side + up, p0 - side + up,
		p1 - side - up, p1 + side - up, p1 + side + up, p1 - side + up,
	]
	_add_hex_from_corners(st, pts, col)


static func _add_hex_from_corners(st: SurfaceTool, p: Array, col: Color) -> void:
	var center := Vector3.ZERO
	for v in p:
		center += v
	center /= float(p.size())
	var faces := [
		[0, 1, 2, 3],
		[4, 7, 6, 5],
		[0, 4, 5, 1],
		[2, 6, 7, 3],
		[0, 3, 7, 4],
		[1, 5, 6, 2],
	]
	for f in faces:
		var a: Vector3 = p[f[0]]
		var b: Vector3 = p[f[1]]
		var c: Vector3 = p[f[2]]
		var d: Vector3 = p[f[3]]
		var fc := (a + b + c + d) * 0.25
		_add_quad_outward(st, a, b, c, d, col, fc - center)


static func _add_quad_outward(
	st: SurfaceTool,
	a: Vector3,
	b: Vector3,
	c: Vector3,
	d: Vector3,
	col: Color,
	out_hint: Vector3
) -> void:
	_add_tri_outward(st, a, b, c, col, out_hint)
	_add_tri_outward(st, a, c, d, col, out_hint)


static func _add_tri_outward(
	st: SurfaceTool,
	a: Vector3,
	b: Vector3,
	c: Vector3,
	col: Color,
	out_hint: Vector3
) -> void:
	# Godot front faces are clockwise: (c - a).cross(b - a) aligns with outward normal.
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
