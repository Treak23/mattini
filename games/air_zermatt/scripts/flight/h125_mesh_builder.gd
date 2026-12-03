class_name H125MeshBuilder
extends RefCounted
## Scripted flat-shaded low-poly Airbus H125 geometry builder (SPEC §3 & brain.md H16/H21).


static func build_h125_visuals(
	root: Node3D,
	brand: BrandCatalog,
	spec: HeliSpec
) -> Dictionary:
	var fuselage_mesh := build_fuselage_mesh(brand)
	var canopy_mesh := build_canopy_mesh(brand)
	var main_rotor_mesh := build_main_rotor_mesh(brand, spec)
	var rotor_disc_mesh := build_rotor_disc_mesh(spec)
	var tail_rotor_mesh := build_tail_rotor_mesh(brand)

	var body_inst := _ensure_mesh_instance(root, "FuselageMesh", fuselage_mesh)
	body_inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON

	var canopy_inst := _ensure_mesh_instance(root, "CanopyMesh", canopy_mesh)
	canopy_inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF

	var main_socket := root.get_node("MainRotorSocket") as Node3D
	var main_inst := _ensure_mesh_instance(main_socket, "MainRotorBlades", main_rotor_mesh)
	main_inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	var disc_inst := _ensure_mesh_instance(main_socket, "MainRotorBlurDisc", rotor_disc_mesh)
	disc_inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF

	var tail_socket := root.get_node("TailRotorSocket") as Node3D
	var tail_inst := _ensure_mesh_instance(tail_socket, "TailRotorBlades", tail_rotor_mesh)
	tail_inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON

	return {
		"fuselage": body_inst,
		"canopy": canopy_inst,
		"main_rotor": main_inst,
		"rotor_disc": disc_inst,
		"tail_rotor": tail_inst,
	}


static func build_fuselage_mesh(brand: BrandCatalog) -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_smooth_group(-1)

	var red := brand.primary_red
	var white := brand.secondary_white
	var slate := brand.slate_dark
	var interior := Color(0.22, 0.24, 0.27, 1.0)
	var seat_col := Color(0.16, 0.18, 0.21, 1.0)

	# Lower cabin tub (skid cross-tubes attach at y=0.52; chin floor leaves right-front open).
	_add_box(st, Vector3(0.0, 0.56, -0.25), Vector3(1.64, 0.24, 2.55), red)
	# Nose lower prow (tapered forward wedge, shifted left slightly to clear right chin window).
	_add_taper_box(
		st,
		Vector3(0.0, 0.62, -1.52),
		Vector3(0.0, 0.72, -2.42),
		Vector2(1.56, 0.24),
		Vector2(0.84, 0.22),
		red
	)
	# Upper nose cowling / glare-shield cowl in front of windshield base.
	_add_taper_box(
		st,
		Vector3(0.0, 0.90, -1.78),
		Vector3(0.0, 0.84, -2.42),
		Vector2(1.42, 0.24),
		Vector2(0.80, 0.20),
		red
	)
	# White nose cheatline band and 5-point nose star.
	_add_box(st, Vector3(0.0, 0.80, -2.43), Vector3(0.68, 0.08, 0.04), white)
	_add_star_motif(
		st,
		Vector3(0.0, 0.79, -2.455),
		Vector3(1.0, 0.0, 0.0),
		Vector3(0.0, 1.0, 0.0),
		Vector3(0.0, 0.0, -1.0),
		0.14,
		white
	)

	# Cabin rear bulkhead & engine bay / doghouse.
	_add_box(st, Vector3(0.0, 1.24, 0.92), Vector3(1.66, 1.12, 0.72), red)
	_add_box(st, Vector3(0.0, 1.62, 0.42), Vector3(1.44, 0.36, 1.75), white)
	# Cabin roof cap above windshield (high enough to clear pilot eye line).
	_add_taper_box(
		st,
		Vector3(0.0, 1.86, -0.45),
		Vector3(0.0, 1.80, -1.26),
		Vector2(1.44, 0.14),
		Vector2(1.26, 0.10),
		white
	)
	# Doghouse turbine fairing + air intake + exhaust pipe.
	_add_taper_box(
		st,
		Vector3(0.0, 1.94, 0.05),
		Vector3(0.0, 1.88, 1.48),
		Vector2(0.86, 0.36),
		Vector2(0.56, 0.28),
		white
	)
	_add_box(st, Vector3(0.0, 1.96, -0.42), Vector3(0.62, 0.22, 0.24), slate)
	_add_box(st, Vector3(0.0, 1.90, 1.62), Vector3(0.28, 0.22, 0.36), slate)
	# Main rotor mast housing.
	_add_box(st, Vector3(0.0, 2.26, 0.0), Vector3(0.24, 0.48, 0.24), slate)

	# Lower side doors with white diagonal stripe (leaving open upper window frame).
	for side_sign in [-1.0, 1.0]:
		var sx: float = side_sign * 0.82
		_add_box(st, Vector3(sx, 0.88, -0.45), Vector3(0.08, 0.44, 1.85), red)
		_add_box(st, Vector3(sx + side_sign * 0.01, 1.06, -0.45), Vector3(0.07, 0.10, 1.78), white)
		# Slim front A-pillar & mid B-pillar mullions.
		_add_beam(
			st,
			Vector3(side_sign * 0.68, 0.98, -1.72),
			Vector3(side_sign * 0.62, 1.80, -1.26),
			0.045,
			slate
		)
		_add_beam(
			st,
			Vector3(side_sign * 0.80, 0.95, 0.20),
			Vector3(side_sign * 0.72, 1.82, 0.20),
			0.055,
			slate
		)
	# Center windshield vertical mullion (kept slender for clear view).
	_add_beam(st, Vector3(0.0, 0.98, -1.80), Vector3(0.0, 1.80, -1.26), 0.035, slate)

	# Cockpit interior: floor left/rear (leaving right chin bubble open), glare shield, seats.
	_add_box(st, Vector3(-0.34, 0.58, -1.15), Vector3(0.68, 0.06, 1.15), interior)
	_add_box(st, Vector3(0.34, 0.58, -0.82), Vector3(0.68, 0.06, 0.62), interior)
	# Console pedestal & top glare-shield hood well forward of instruments face.
	_add_box(st, Vector3(0.28, 1.06, -1.68), Vector3(0.56, 0.26, 0.22), slate)
	_add_box(st, Vector3(0.28, 1.32, -1.70), Vector3(0.58, 0.04, 0.28), slate)
	# Pilot (right) and passenger (left) seats + cyclic/collective sticks.
	for sx_seat in [-0.36, 0.36]:
		_add_box(st, Vector3(sx_seat, 0.80, -0.95), Vector3(0.42, 0.12, 0.42), seat_col)
		_add_box(st, Vector3(sx_seat, 1.14, -0.76), Vector3(0.40, 0.58, 0.10), seat_col)
	_add_beam(st, Vector3(0.36, 0.62, -1.22), Vector3(0.36, 1.02, -1.14), 0.035, slate)
	_add_beam(st, Vector3(0.12, 0.66, -0.92), Vector3(0.12, 0.86, -1.18), 0.03, slate)

	# Tailboom (red sides/belly + white top spine).
	_add_taper_box(
		st,
		Vector3(0.0, 1.28, 1.28),
		Vector3(0.0, 1.36, 6.75),
		Vector2(0.84, 0.72),
		Vector2(0.22, 0.26),
		red
	)
	_add_taper_box(
		st,
		Vector3(0.0, 1.62, 1.35),
		Vector3(0.0, 1.50, 6.75),
		Vector2(0.56, 0.14),
		Vector2(0.16, 0.08),
		white
	)

	# Horizontal stabilizer with endplates.
	_add_box(st, Vector3(0.0, 1.34, 5.25), Vector3(2.15, 0.06, 0.46), red)
	_add_box(st, Vector3(-1.08, 1.38, 5.25), Vector3(0.06, 0.24, 0.46), white)
	_add_box(st, Vector3(1.08, 1.38, 5.25), Vector3(0.06, 0.24, 0.46), white)

	# Swept vertical tail fin + ventral fin + white upper tip + 5-point stars on both sides.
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
	# Star motifs on left (-X) and right (+X) tail fin surfaces.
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

	# Landing skids (touching y = 0.0).
	for side_x in [-0.98, 0.98]:
		_add_box(st, Vector3(side_x, 0.045, -0.35), Vector3(0.09, 0.09, 3.85), slate)
		_add_beam(
			st,
			Vector3(side_x, 0.045, -2.22),
			Vector3(side_x, 0.28, -2.58),
			0.075,
			slate
		)
	# Skid cross-tubes.
	for cz in [-1.18, 0.85]:
		for side_sign2 in [-1.0, 1.0]:
			_add_beam(
				st,
				Vector3(side_sign2 * 0.98, 0.06, cz),
				Vector3(side_sign2 * 0.62, 0.52, cz),
				0.07,
				slate
			)
		_add_box(st, Vector3(0.0, 0.50, cz), Vector3(1.26, 0.07, 0.08), slate)

	# Tailboom skid guard.
	_add_beam(st, Vector3(0.0, 1.24, 5.45), Vector3(0.0, 0.82, 5.95), 0.04, slate)

	# Starboard side rescue hoist boom & winch drum.
	_add_beam(st, Vector3(0.74, 1.56, -0.35), Vector3(1.18, 1.58, -0.35), 0.06, slate)
	_add_beam(st, Vector3(0.74, 1.28, -0.35), Vector3(1.12, 1.54, -0.35), 0.04, slate)
	_add_box(st, Vector3(1.16, 1.52, -0.35), Vector3(0.14, 0.16, 0.18), white)

	st.generate_normals()
	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.vertex_color_is_srgb = true
	mat.roughness = 0.52
	mat.metallic = 0.12
	var mesh := st.commit()
	mesh.surface_set_material(0, mat)
	return mesh


static func build_canopy_mesh(brand: BrandCatalog) -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_smooth_group(-1)
	var glass := brand.canopy_tint

	# Front windshield pane (front-facing outward so interior view is 100% unobstructed).
	var bl := Vector3(-0.68, 0.98, -1.68)
	var br := Vector3(0.68, 0.98, -1.68)
	var tr := Vector3(0.62, 1.66, -1.20)
	var tl := Vector3(-0.62, 1.66, -1.20)
	_add_quad_outward(st, bl, br, tr, tl, glass, Vector3(0.0, 0.45, -1.0))

	# Upper side door glazing.
	for sx in [-1.0, 1.0]:
		var p0 := Vector3(sx * 0.72, 1.08, -1.16)
		var p1 := Vector3(sx * 0.78, 1.08, 0.22)
		var p2 := Vector3(sx * 0.72, 1.66, 0.22)
		var p3 := Vector3(sx * 0.64, 1.66, -1.16)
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
	mat.roughness = 0.45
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
