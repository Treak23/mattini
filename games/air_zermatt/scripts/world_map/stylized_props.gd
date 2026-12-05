class_name StylizedProps
extends RefCounted
## Low-poly flat-shaded props and helipads for `StylizedWorldLoader` (M3).
##
## Builds the shared low-poly conifer (larch/spruce) `ArrayMesh`, orange aviation
## cable marker sphere `ArrayMesh`, level `Heliport Zermatt` HQ tarmac/hangar/windsock,
## and alpine `hut` landing pads using clockwise front-face winding.


const HELIPORT_HQ_GLB_PATH := "res://assets/models/world/heliport_zermatt_hq.glb"


## Builds a flat-shaded slender 5-whorl Alpine spruce/larch `ArrayMesh` (1.0 m tall unit)
## tinted at runtime via `INSTANCE_COLOR` (white foliage vertices so instance tint drives colour).
static func build_tree_mesh() -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_smooth_group(-1)
	var trunk_col := Color(0.34, 0.22, 0.13, 1.0)
	var foliage_col := Color(1.0, 1.0, 1.0, 1.0)
	var sides := 6
	# Normalized 1.0 m tall slender Alpine spruce/larch with 5 branch whorls
	_add_prism_frustum(st, 0.0, 0.24, 0.042, 0.026, sides, trunk_col)
	var whorls := [
		[0.18, 0.42, 0.225, 0.00, 0.94],
		[0.32, 0.56, 0.190, 0.35, 0.98],
		[0.46, 0.70, 0.155, 0.70, 1.01],
		[0.60, 0.85, 0.118, 0.20, 1.04],
		[0.75, 1.00, 0.080, 0.55, 1.08],
	]
	for whorl in whorls:
		var y0 := float(whorl[0])
		var y1 := float(whorl[1])
		var radius := float(whorl[2])
		var angle_off := float(whorl[3])
		var shade := float(whorl[4])
		_add_cone_rotated(st, y0, y1, radius, sides, foliage_col * shade, angle_off)
	st.generate_normals()
	return st.commit()


## Builds a slender Swiss ski piste difficulty marker pole (`1.9 m` tall, tinted by INSTANCE_COLOR).
static func build_piste_pole_mesh(height_m: float = 1.9) -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_smooth_group(-1)
	var sides := 6
	var col_pole := Color(1.0, 1.0, 1.0, 1.0)
	var col_base := Color(0.30, 0.32, 0.36, 1.0)
	_add_prism_frustum(st, 0.0, 0.12, 0.06, 0.048, sides, col_base)
	_add_prism_frustum(st, 0.12, height_m - 0.08, 0.045, 0.035, sides, col_pole)
	_add_cone(st, height_m - 0.08, height_m, 0.036, sides, col_pole)
	st.generate_normals()
	return st.commit()


## Builds a flat-shaded low-poly orange aviation cable warning sphere (`radius_m`).
static func build_marker_sphere_mesh(radius_m: float = 0.75) -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_smooth_group(-1)
	var col := Color(1.0, 0.34, 0.04, 1.0)
	var rings := 4
	var segs := 8
	for i in rings:
		var theta0 := PI * float(i) / float(rings)
		var theta1 := PI * float(i + 1) / float(rings)
		var y0 := cos(theta0) * radius_m
		var y1 := cos(theta1) * radius_m
		var r0 := sin(theta0) * radius_m
		var r1 := sin(theta1) * radius_m
		for j in segs:
			var phi0 := TAU * float(j) / float(segs)
			var phi1 := TAU * float(j + 1) / float(segs)
			var p00 := Vector3(r0 * cos(phi0), y0, r0 * sin(phi0))
			var p10 := Vector3(r0 * cos(phi1), y0, r0 * sin(phi1))
			var p01 := Vector3(r1 * cos(phi0), y1, r1 * sin(phi0))
			var p11 := Vector3(r1 * cos(phi1), y1, r1 * sin(phi1))
			if i > 0:
				_tri_cw(st, p00, p10, p11, col)
			if i < rings - 1:
				_tri_cw(st, p00, p11, p01, col)
	st.generate_normals()
	return st.commit()


## Spawns the level `Heliport Zermatt` HQ pad + hangar + animated windsock at [param pos].
## Uses `HELIPORT_HQ_GLB_PATH` when present, falling back to procedural geometry.
## Returns `{ "root": Node3D, "windsock": Node3D }`.
static func spawn_heliport_hq(
	parent: Node, pos: Vector3, mat: Material
) -> Dictionary:
	var hq := Node3D.new()
	hq.name = "HeliportZermattHQ"
	hq.position = pos
	parent.add_child(hq)

	# Level concrete apron & foundation plinth extending down 8 m into slope
	var pad_body := StaticBody3D.new()
	pad_body.name = "ApronBody"
	hq.add_child(pad_body)

	var pad_col := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(28.0, 8.0, 28.0)
	pad_col.shape = box
	pad_col.position = Vector3(0.0, -3.95, 0.0)
	pad_body.add_child(pad_col)

	var used_glb := false
	if ResourceLoader.exists(HELIPORT_HQ_GLB_PATH):
		var packed := ResourceLoader.load(HELIPORT_HQ_GLB_PATH) as PackedScene
		if packed != null:
			var glb_inst := packed.instantiate()
			if glb_inst != null:
				glb_inst.name = "HeliportHQModel"
				hq.add_child(glb_inst)
				used_glb = true

	if not used_glb:
		var pad_mesh_inst := MeshInstance3D.new()
		pad_mesh_inst.name = "ApronMesh"
		pad_mesh_inst.mesh = _build_heliport_pad_mesh(28.0, 28.0, 8.0)
		pad_mesh_inst.material_override = mat
		pad_body.add_child(pad_mesh_inst)

		# Air Zermatt Hangar beside the apron
		var hangar_body := StaticBody3D.new()
		hangar_body.name = "HangarBody"
		hangar_body.position = Vector3(20.0, 0.0, -10.0)
		hq.add_child(hangar_body)

		var hangar_mesh := MeshInstance3D.new()
		hangar_mesh.name = "HangarMesh"
		hangar_mesh.mesh = _build_hangar_mesh(16.0, 7.0, 14.0)
		hangar_mesh.material_override = mat
		hangar_body.add_child(hangar_mesh)

		var hangar_col := CollisionShape3D.new()
		var h_box := BoxShape3D.new()
		h_box.size = Vector3(16.0, 7.0, 14.0)
		hangar_col.shape = h_box
		hangar_col.position = Vector3(0.0, 3.5, 0.0)
		hangar_body.add_child(hangar_col)

	# Windsock mast & animated cone
	var sock_root := Node3D.new()
	sock_root.name = "WindsockMast"
	sock_root.position = Vector3(-12.5, 0.05, -12.5)
	hq.add_child(sock_root)

	var mast_mesh := MeshInstance3D.new()
	mast_mesh.mesh = _build_mast_mesh(5.5)
	mast_mesh.material_override = mat
	sock_root.add_child(mast_mesh)

	var sock_pivot := Node3D.new()
	sock_pivot.name = "WindsockPivot"
	sock_pivot.position = Vector3(0.0, 5.3, 0.0)
	sock_root.add_child(sock_pivot)

	var sock_mesh := MeshInstance3D.new()
	sock_mesh.mesh = _build_windsock_cone_mesh()
	sock_mesh.material_override = mat
	sock_pivot.add_child(sock_mesh)

	return {"root": hq, "windsock": sock_pivot}


## Spawns a subtle alpine marker stake and level landing collision box at a `hut` landmark.
static func spawn_hut_pad(
	parent: Node, pad_name: String, pos: Vector3, mat: Material
) -> Node3D:
	var body := StaticBody3D.new()
	body.name = pad_name
	body.position = pos
	parent.add_child(body)

	var mesh_inst := MeshInstance3D.new()
	mesh_inst.name = "HutMarkerMesh"
	mesh_inst.mesh = _build_hut_marker_mesh()
	mesh_inst.position = Vector3(4.2, 0.0, -4.2)
	mesh_inst.material_override = mat
	body.add_child(mesh_inst)

	var col := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(8.0, 2.0, 8.0)
	col.shape = box
	col.position = Vector3(0.0, -1.0, 0.0)
	body.add_child(col)
	return body


static func _build_hut_marker_mesh() -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_smooth_group(-1)
	var timber := Color(0.46, 0.29, 0.15, 1.0)
	var red_mark := Color(0.84, 0.12, 0.15, 1.0)
	var white_mark := Color(0.95, 0.96, 0.97, 1.0)
	var sock_orange := Color(0.96, 0.36, 0.06, 1.0)
	_add_prism_frustum(st, -0.3, 2.2, 0.065, 0.045, 6, timber)
	_add_prism_frustum(st, 1.72, 1.88, 0.072, 0.072, 6, red_mark)
	_add_prism_frustum(st, 1.88, 2.04, 0.072, 0.072, 6, white_mark)
	_add_prism_frustum(st, 2.04, 2.20, 0.072, 0.048, 6, red_mark)
	_add_box(st, Vector3(0.26, 2.06, 0.0), Vector3(0.44, 0.15, 0.03), sock_orange)
	st.generate_normals()
	return st.commit()


static func _build_heliport_pad_mesh(w: float, d: float, depth: float) -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_smooth_group(-1)
	var concrete := Color(0.32, 0.34, 0.37, 1.0)
	var plinth := Color(0.45, 0.44, 0.42, 1.0)
	var red_mark := Color(0.84, 0.12, 0.15, 1.0)
	var white_mark := Color(0.95, 0.96, 0.97, 1.0)
	_add_box(st, Vector3(0.0, 0.05 - depth * 0.5, 0.0), Vector3(w, depth, d), plinth)
	_add_quad_up(st, 0.06, w * 0.96, d * 0.96, concrete)
	var ring_s := minf(w, d) * 0.65
	_add_quad_up(st, 0.075, ring_s, ring_s, red_mark)
	_add_quad_up(st, 0.085, ring_s * 0.78, ring_s * 0.78, concrete)
	# Crisp white "H"
	var h_len := ring_s * 0.52
	var bar_w := ring_s * 0.12
	_add_box(st, Vector3(-h_len * 0.32, 0.09, 0.0), Vector3(bar_w, 0.02, h_len), white_mark)
	_add_box(st, Vector3(h_len * 0.32, 0.09, 0.0), Vector3(bar_w, 0.02, h_len), white_mark)
	_add_box(st, Vector3(0.0, 0.09, 0.0), Vector3(h_len * 0.64, 0.02, bar_w), white_mark)
	st.generate_normals()
	return st.commit()


static func _build_hangar_mesh(w: float, h: float, d: float) -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_smooth_group(-1)
	var wall_col := Color(0.92, 0.93, 0.95, 1.0)
	var trim_col := Color(0.84, 0.12, 0.15, 1.0)
	var roof_col := Color(0.22, 0.24, 0.28, 1.0)
	var door_col := Color(0.14, 0.16, 0.19, 1.0)
	_add_box(st, Vector3(0.0, -2.0, 0.0), Vector3(w + 1.0, 4.0, d + 1.0), Color(0.45, 0.45, 0.45))
	_add_box(st, Vector3(0.0, h * 0.42, 0.0), Vector3(w, h * 0.84, d), wall_col)
	_add_box(st, Vector3(0.0, h * 0.82, 0.0), Vector3(w + 0.3, 0.5, d + 0.3), trim_col)
	_add_box(st, Vector3(-w * 0.5 - 0.02, h * 0.35, 0.0), Vector3(0.15, h * 0.65, d * 0.72), door_col)
	# Gable roof slopes
	var hw := w * 0.5 + 0.6
	var hd := d * 0.5 + 0.6
	var eave_y := h * 0.84
	var ridge_y := h * 1.12
	var r0 := Vector3(0.0, ridge_y, -hd)
	var r1 := Vector3(0.0, ridge_y, hd)
	var lw0 := Vector3(-hw, eave_y, -hd)
	var lw1 := Vector3(-hw, eave_y, hd)
	var rw0 := Vector3(hw, eave_y, -hd)
	var rw1 := Vector3(hw, eave_y, hd)
	_tri_cw(st, r0, r1, lw1, roof_col)
	_tri_cw(st, r0, lw1, lw0, roof_col)
	_tri_cw(st, r0, rw0, rw1, roof_col)
	_tri_cw(st, r0, rw1, r1, roof_col)
	_tri_cw(st, r0, lw0, rw0, wall_col)
	_tri_cw(st, r1, rw1, lw1, wall_col)
	st.generate_normals()
	return st.commit()


static func _build_mast_mesh(height_m: float) -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_smooth_group(-1)
	_add_prism_frustum(st, 0.0, height_m, 0.09, 0.05, 6, Color(0.82, 0.84, 0.86, 1.0))
	st.generate_normals()
	return st.commit()


static func _build_windsock_cone_mesh() -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_smooth_group(-1)
	var orange := Color(0.98, 0.36, 0.06, 1.0)
	var white := Color(0.96, 0.97, 0.98, 1.0)
	var segs := 6
	var bands := [
		[0.0, 0.6, 0.32, 0.26, orange],
		[0.6, 1.2, 0.26, 0.20, white],
		[1.2, 1.8, 0.20, 0.14, orange],
	]
	for band in bands:
		var z0 := float(band[0])
		var z1 := float(band[1])
		var r0 := float(band[2])
		var r1 := float(band[3])
		var col: Color = band[4]
		for j in segs:
			var a0 := TAU * float(j) / float(segs)
			var a1 := TAU * float(j + 1) / float(segs)
			var p00 := Vector3(r0 * cos(a0), r0 * sin(a0), z0)
			var p10 := Vector3(r0 * cos(a1), r0 * sin(a1), z0)
			var p01 := Vector3(r1 * cos(a0), r1 * sin(a0), z1)
			var p11 := Vector3(r1 * cos(a1), r1 * sin(a1), z1)
			_tri_cw(st, p00, p01, p11, col)
			_tri_cw(st, p00, p11, p10, col)
	st.generate_normals()
	return st.commit()


static func _add_quad_up(st: SurfaceTool, y: float, w: float, d: float, col: Color) -> void:
	var hw := w * 0.5
	var hd := d * 0.5
	var nw := Vector3(-hw, y, -hd)
	var ne := Vector3(hw, y, -hd)
	var se := Vector3(hw, y, hd)
	var sw := Vector3(-hw, y, hd)
	_tri_cw(st, nw, ne, se, col)
	_tri_cw(st, nw, se, sw, col)


static func _add_box(st: SurfaceTool, center: Vector3, size: Vector3, col: Color) -> void:
	var hx := size.x * 0.5
	var hy := size.y * 0.5
	var hz := size.z * 0.5
	var c := center
	var p000 := c + Vector3(-hx, -hy, -hz)
	var p100 := c + Vector3(hx, -hy, -hz)
	var p101 := c + Vector3(hx, -hy, hz)
	var p001 := c + Vector3(-hx, -hy, hz)
	var p010 := c + Vector3(-hx, hy, -hz)
	var p110 := c + Vector3(hx, hy, -hz)
	var p111 := c + Vector3(hx, hy, hz)
	var p011 := c + Vector3(-hx, hy, hz)
	_tri_cw(st, p010, p110, p111, col)
	_tri_cw(st, p010, p111, p011, col)
	_tri_cw(st, p000, p101, p100, col)
	_tri_cw(st, p000, p001, p101, col)
	_tri_cw(st, p001, p011, p111, col)
	_tri_cw(st, p001, p111, p101, col)
	_tri_cw(st, p100, p110, p010, col)
	_tri_cw(st, p100, p010, p000, col)
	_tri_cw(st, p101, p111, p110, col)
	_tri_cw(st, p101, p110, p100, col)
	_tri_cw(st, p000, p010, p011, col)
	_tri_cw(st, p000, p011, p001, col)


static func _add_prism_frustum(
	st: SurfaceTool, y0: float, y1: float, r0: float, r1: float, sides: int, col: Color
) -> void:
	for i in sides:
		var a0 := TAU * float(i) / float(sides)
		var a1 := TAU * float(i + 1) / float(sides)
		var b0 := Vector3(r0 * cos(a0), y0, r0 * sin(a0))
		var b1 := Vector3(r0 * cos(a1), y0, r0 * sin(a1))
		var t0 := Vector3(r1 * cos(a0), y1, r1 * sin(a0))
		var t1 := Vector3(r1 * cos(a1), y1, r1 * sin(a1))
		_tri_cw(st, b0, b1, t1, col)
		_tri_cw(st, b0, t1, t0, col)


static func _add_cone(
	st: SurfaceTool, y0: float, y1: float, radius: float, sides: int, col: Color
) -> void:
	_add_cone_rotated(st, y0, y1, radius, sides, col, 0.0)


static func _add_cone_rotated(
	st: SurfaceTool,
	y0: float,
	y1: float,
	radius: float,
	sides: int,
	col: Color,
	angle_offset: float,
) -> void:
	var apex := Vector3(0.0, y1, 0.0)
	var center_bot := Vector3(0.0, y0, 0.0)
	for i in sides:
		var a0 := angle_offset + TAU * float(i) / float(sides)
		var a1 := angle_offset + TAU * float(i + 1) / float(sides)
		var p0 := Vector3(radius * cos(a0), y0, radius * sin(a0))
		var p1 := Vector3(radius * cos(a1), y0, radius * sin(a1))
		_tri_cw(st, p0, p1, apex, col)
		_tri_cw(st, center_bot, p1, p0, col * 0.75)


static func _tri_cw(
	st: SurfaceTool, a: Vector3, b: Vector3, c: Vector3, col: Color
) -> void:
	st.set_color(col)
	st.add_vertex(a)
	st.set_color(col)
	st.add_vertex(b)
	st.set_color(col)
	st.add_vertex(c)


## Builds an indexed `ArrayMesh` preserving vertex `UV` and `COLOR` (for water & ski pistes).
static func build_uv_indexed_mesh(
	positions: PackedVector3Array,
	chunk_colors: PackedColorArray,
	kinds: PackedByteArray,
	chunk_uvs: PackedVector2Array,
	sub_indices_in: PackedInt32Array,
	mat: Material,
	surface_name: String,
) -> ArrayMesh:
	var has_uvs := chunk_uvs.size() == positions.size()
	var remap := PackedInt32Array()
	remap.resize(positions.size())
	remap.fill(-1)
	var sub_pos := PackedVector3Array()
	var sub_col := PackedColorArray()
	var sub_uv := PackedVector2Array()
	var sub_idx := PackedInt32Array()
	sub_idx.resize(sub_indices_in.size())

	var tri_count := sub_indices_in.size() / 3
	for t in tri_count:
		var tri_out := [0, 0, 0]
		for k in 3:
			var old_v: int = sub_indices_in[3 * t + k]
			var new_v := remap[old_v]
			if new_v < 0:
				new_v = sub_pos.size()
				remap[old_v] = new_v
				sub_pos.append(positions[old_v])
				sub_uv.append(chunk_uvs[old_v] if has_uvs else Vector2.ZERO)
				sub_col.append(chunk_colors[old_v] if has_uvs else Color(
					0.0, chunk_colors[old_v].g, chunk_colors[old_v].b, float(kinds[old_v]) / 255.0
				))
			tri_out[k] = new_v
		sub_idx[3 * t] = tri_out[0]
		sub_idx[3 * t + 1] = tri_out[2]
		sub_idx[3 * t + 2] = tri_out[1]

	var sub_norm := PackedVector3Array()
	sub_norm.resize(sub_pos.size())
	sub_norm.fill(Vector3.ZERO)
	for t in tri_count:
		var ia := sub_idx[3 * t]
		var ib := sub_idx[3 * t + 1]
		var ic := sub_idx[3 * t + 2]
		var n := (sub_pos[ic] - sub_pos[ia]).cross(sub_pos[ib] - sub_pos[ia])
		sub_norm[ia] += n
		sub_norm[ib] += n
		sub_norm[ic] += n
	for v in sub_pos.size():
		var nv := sub_norm[v]
		sub_norm[v] = nv.normalized() if nv.length_squared() > 1e-12 else Vector3.UP

	var mesh := ArrayMesh.new()
	if not sub_pos.is_empty() and not sub_idx.is_empty():
		var arrays := []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = sub_pos
		arrays[Mesh.ARRAY_NORMAL] = sub_norm
		arrays[Mesh.ARRAY_COLOR] = sub_col
		arrays[Mesh.ARRAY_TEX_UV] = sub_uv
		arrays[Mesh.ARRAY_INDEX] = sub_idx
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		mesh.surface_set_name(0, surface_name)
		mesh.surface_set_material(0, mat)
	return mesh


## Builds a `MultiMeshInstance3D` of Swiss ski piste difficulty marker poles (`1.9 m`).
static func build_piste_markers_multimesh(
	raw: PackedFloat32Array, pole_colors: Array, mat: Material
) -> MultiMeshInstance3D:
	var total := raw.size() / 4
	if total <= 0:
		return null
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.mesh = build_piste_pole_mesh(1.9)
	mm.instance_count = total

	var buf := PackedFloat32Array()
	buf.resize(total * 16)
	for i in total:
		var base := i * 4
		var px := raw[base]
		var py := raw[base + 1]
		var pz := raw[base + 2]
		var diff := clampi(int(round(raw[base + 3])), 0, pole_colors.size() - 1)
		var col: Color = pole_colors[diff]
		var yaw := fmod(absf(px * 0.43 + pz * 0.61), TAU)
		TransitAnimator._write_mm_entry(buf, i, Basis(Vector3.UP, yaw), Vector3(px, py, pz), col)
	mm.buffer = buf

	var mmi := MultiMeshInstance3D.new()
	mmi.name = "PisteMarkers"
	mmi.multimesh = mm
	mmi.material_override = mat
	mmi.visibility_range_end = 4500.0
	return mmi


## Builds an unrolled flat-shaded (or smooth-normal terrain) `ArrayMesh`.
static func build_unrolled_mesh(
	positions: PackedVector3Array,
	chunk_colors: PackedColorArray,
	kinds: PackedByteArray,
	indices: PackedInt32Array,
	mat: Material,
	surface_name: String,
	smooth_normals: bool = false,
) -> ArrayMesh:
	var tri_count := indices.size() / 3
	var v_norms := PackedVector3Array()
	if smooth_normals:
		v_norms.resize(positions.size())
		v_norms.fill(Vector3.ZERO)
		for t in tri_count:
			var ia := indices[3 * t]
			var ib := indices[3 * t + 1]
			var ic := indices[3 * t + 2]
			var fn := (positions[ib] - positions[ia]).cross(positions[ic] - positions[ia])
			v_norms[ia] += fn
			v_norms[ib] += fn
			v_norms[ic] += fn
		for v in positions.size():
			var nv := v_norms[v]
			v_norms[v] = nv.normalized() if nv.length_squared() > 1e-12 else Vector3.UP

	var out_count := tri_count * 3
	var vertices := PackedVector3Array()
	var normals := PackedVector3Array()
	var colors := PackedColorArray()
	var uvs := PackedVector2Array()
	vertices.resize(out_count)
	normals.resize(out_count)
	colors.resize(out_count)
	uvs.resize(out_count)

	for t in tri_count:
		var ia := indices[3 * t]
		var ib := indices[3 * t + 1]
		var ic := indices[3 * t + 2]
		var a := positions[ia]
		var b := positions[ib]
		var c := positions[ic]
		var tri_pick := pick_tri_color_and_kind(
			chunk_colors[ia], chunk_colors[ib], chunk_colors[ic],
			kinds[ia], kinds[ib], kinds[ic],
		)
		var tri_col: Color = tri_pick["color"]
		var tri_uv := Vector2(float(tri_pick["kind"]), 0.0)
		var base := 3 * t
		vertices[base] = a
		vertices[base + 1] = c
		vertices[base + 2] = b
		if smooth_normals:
			normals[base] = v_norms[ia]
			normals[base + 1] = v_norms[ic]
			normals[base + 2] = v_norms[ib]
		else:
			var n := (b - a).cross(c - a)
			var normal := n.normalized() if n.length_squared() > 1e-12 else Vector3.UP
			normals[base] = normal
			normals[base + 1] = normal
			normals[base + 2] = normal
		colors[base] = tri_col
		colors[base + 1] = tri_col
		colors[base + 2] = tri_col
		uvs[base] = tri_uv
		uvs[base + 1] = tri_uv
		uvs[base + 2] = tri_uv

	var mesh := ArrayMesh.new()
	if out_count > 0:
		var arrays := []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = vertices
		arrays[Mesh.ARRAY_NORMAL] = normals
		arrays[Mesh.ARRAY_COLOR] = colors
		arrays[Mesh.ARRAY_TEX_UV] = uvs
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		mesh.surface_set_name(0, surface_name)
		mesh.surface_set_material(0, mat)
	return mesh


## Builds a two-surface `RoadsRivers` mesh (roads + indexed UV water).
static func build_roads_rivers_mesh(
	positions: PackedVector3Array,
	chunk_colors: PackedColorArray,
	kinds: PackedByteArray,
	chunk_uvs: PackedVector2Array,
	indices: PackedInt32Array,
	road_mat: Material,
	water_mat: Material,
) -> ArrayMesh:
	var road_indices := PackedInt32Array()
	var water_indices := PackedInt32Array()
	var tri_count := indices.size() / 3
	for t in tri_count:
		var ia := indices[3 * t]
		var ib := indices[3 * t + 1]
		var ic := indices[3 * t + 2]
		var pick := pick_tri_color_and_kind(
			chunk_colors[ia], chunk_colors[ib], chunk_colors[ic],
			kinds[ia], kinds[ib], kinds[ic],
		)
		var tri_kind := int(pick["kind"])
		if tri_kind == 2 or tri_kind == 5:
			water_indices.append_array([ia, ib, ic])
		else:
			road_indices.append_array([ia, ib, ic])

	var mesh := ArrayMesh.new()
	var surf_idx := 0
	if not road_indices.is_empty():
		var road_mesh := build_unrolled_mesh(
			positions, chunk_colors, kinds, road_indices, road_mat, "roads"
		)
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, road_mesh.surface_get_arrays(0))
		mesh.surface_set_name(surf_idx, "roads")
		mesh.surface_set_material(surf_idx, road_mat)
		surf_idx += 1
	if not water_indices.is_empty():
		var water_mesh := build_uv_indexed_mesh(
			positions, chunk_colors, kinds, chunk_uvs, water_indices, water_mat, "water"
		)
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, water_mesh.surface_get_arrays(0))
		mesh.surface_set_name(surf_idx, "water")
		mesh.surface_set_material(surf_idx, water_mat)
	return mesh


static func pick_tri_color_and_kind(
	ca: Color, cb: Color, cc: Color, ka: int, kb: int, kc: int
) -> Dictionary:
	var tri_kind := ka
	var tri_col := ca
	if ka == kb and kb == kc:
		tri_col = (ca + cb + cc) / 3.0
	elif ka == kb:
		tri_col = (ca + cb) * 0.5
	elif ka == kc:
		tri_col = (ca + cc) * 0.5
	elif kb == kc:
		tri_kind = kb
		tri_col = (cb + cc) * 0.5
	return {"color": tri_col, "kind": tri_kind}
