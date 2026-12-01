extends GutTest
## Gap tests for brief v0.7.0-10: close prover vacuous gates on the Godot side.
##
## Keeps pinned `game/tests/test_v070_10_alpine_outer_skirt.gd` byte-identical to
## `docs/briefs/pinning/v0.7.0-10/game/tests/test_v070_10_alpine_outer_skirt.gd` per Lesson 51.
## Closes:
## - `M9` (`R1-G`): 10 m alpine grid with an interior 500 m outer row preserves all four cut seams.
## - `M19b` (`R1-G`): `_alpine_bounds` retains 64-bit float bounds beyond `0.02 m` float32 noise.
## - `M19f` (`R1-G`): `SurroundingsGrid.height_at` handles >= 16 km fractional-origin boundaries.

const ALPINE_FIXTURE := "tests/shared/alpine_fixture/generated/manifest.json"

var _built: Array[Node] = []


func after_each() -> void:
	for node in _built:
		if node != null and is_instance_valid(node):
			node.free()
	_built.clear()


func _repo_file(rel: String) -> String:
	return ProjectSettings.globalize_path("res://").path_join("..").path_join(rel)


func _solid_texture() -> ImageTexture:
	return ImageTexture.create_from_image(Image.create_empty(4, 4, false, Image.FORMAT_RGB8))


func _make_alpine(
	cols: int, rows: int, spacing_m: float, x_min: float, z_min: float, tex: ImageTexture
) -> AlpineGrid:
	var alpine := AlpineGrid.new()
	alpine.area = "syn"
	alpine.spacing_m = spacing_m
	alpine.columns = cols
	alpine.rows = rows
	alpine.x_min = x_min
	alpine.z_min = z_min
	alpine.heights = PackedFloat32Array()
	alpine.heights.resize(cols * rows)
	alpine.heights.fill(500.0)
	alpine.colour_texture = tex
	return alpine


func _make_outer(
	cols: int, rows: int, spacing_m: float, x_min: float, z_min: float, tex: ImageTexture
) -> SurroundingsGrid:
	var outer := SurroundingsGrid.new()
	outer.area = "syn"
	outer.spacing_m = spacing_m
	outer.columns = cols
	outer.rows = rows
	outer.x_min = x_min
	outer.z_min = z_min
	outer.heights = PackedFloat32Array()
	outer.heights.resize(cols * rows)
	outer.heights.fill(400.0)
	outer.colour_texture = tex
	return outer


func _has_vertex_near(root: Node3D, target_x: float, target_z: float, tol_m: float) -> bool:
	for child in root.get_children():
		if not (child is MeshInstance3D) or child.name == "Skirt":
			continue
		var verts := (
			(child as MeshInstance3D).mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX]
			as PackedVector3Array
		)
		for v: Vector3 in verts:
			if absf(v.x - target_x) < tol_m and absf(v.z - target_z) < tol_m:
				return true
	return false


func test_r1_g_10m_alpine_with_interior_outer_row_keeps_all_four_seams() -> void:
	var world := WorldConfig.from_manifest(_repo_file(ALPINE_FIXTURE))
	assert_not_null(world)
	if world == null:
		return

	var tex := _solid_texture()
	var ap0 := world.to_local(2584000.0, 1095500.0, 0.0)
	var alpine := _make_alpine(2001, 101, 10.0, ap0.x, ap0.z, tex)
	var op0 := world.to_local(2570000.0, 1096000.0, 0.0)
	var outer := _make_outer(81, 5, 500.0, op0.x, op0.z, tex)

	var built := SurroundingsLoader.create(outer, self, alpine)
	_built.append(built)

	var seams := {
		"west": world.to_local(2584000.0, 1095000.0, 0.0),
		"east": world.to_local(2604000.0, 1095000.0, 0.0),
		"north": world.to_local(2594000.0, 1095500.0, 0.0),
		"south": world.to_local(2594000.0, 1094500.0, 0.0),
	}
	for edge: String in seams:
		var pt: Vector3 = seams[edge]
		assert_true(
			_has_vertex_near(built, pt.x, pt.z, 0.05),
			"outer %s seam vertex on interior row/col must NOT be cut" % edge
		)
	var interior := world.to_local(2594000.0, 1095000.0, 0.0)
	assert_false(
		_has_vertex_near(built, interior.x, interior.z, 0.05),
		"interior outer vertex strictly inside alpine box must be cut"
	)


func test_r1_g_alpine_bounds_keep_float64_precision_beyond_0_02m_tolerance() -> void:
	var tex := _solid_texture()

	# West/north: float32(-599999.97) = -600000.0 shifts Vector4 bounds by -0.03 m (> 0.02 m).
	var alp_wn := _make_alpine(3, 3, 500.0, -599999.97, -599999.97, tex)
	var out_wn := _make_outer(5, 5, 500.0, -600499.97, -600499.97, tex)
	var built_wn := SurroundingsLoader.create(out_wn, self, alp_wn)
	_built.append(built_wn)
	assert_true(
		_has_vertex_near(built_wn, -600000.0, -599500.0, 1.0),
		"west seam vertex must NOT be cut by Vector4 x_min narrowing"
	)
	assert_true(
		_has_vertex_near(built_wn, -599500.0, -600000.0, 1.0),
		"north seam vertex must NOT be cut by Vector4 z_min narrowing"
	)
	assert_false(
		_has_vertex_near(built_wn, -599500.0, -599500.0, 1.0),
		"interior vertex in west/north test must be cut"
	)

	# East/south: float32(599999.97) = 600000.0 shifts Vector4 width/depth by +0.03 m (> 0.02 m).
	var alp_es := _make_alpine(3, 3, 299999.985, 0.0, 0.0, tex)
	var out_es := _make_outer(4, 4, 300000.0, -0.03, -0.03, tex)
	var built_es := SurroundingsLoader.create(out_es, self, alp_es)
	_built.append(built_es)
	assert_true(
		_has_vertex_near(built_es, 600000.0, 299999.97, 1.0),
		"east seam vertex must NOT be cut by Vector4 width narrowing"
	)
	assert_true(
		_has_vertex_near(built_es, 299999.97, 600000.0, 1.0),
		"south seam vertex must NOT be cut by Vector4 depth narrowing"
	)
	assert_false(
		_has_vertex_near(built_es, 299999.97, 299999.97, 1.0),
		"interior vertex in east/south test must be cut"
	)


func test_r1_g_surroundings_grid_height_at_fractional_origin_16km_boundaries() -> void:
	var world := WorldConfig.from_manifest(_repo_file(ALPINE_FIXTURE))
	assert_not_null(world)
	if world == null:
		return
	var tex := _solid_texture()

	var op_e := world.to_local(2584000.0, 1095020.0, 0.0)
	var grid_e := _make_outer(401, 3, 50.0, op_e.x, op_e.z, tex)
	var edge_east := world.to_local(2604000.0, 1095010.0, 0.0)
	var h_east := grid_e.height_at(edge_east.x, edge_east.z)
	assert_false(is_nan(h_east), "SurroundingsGrid.height_at on east >=16km boundary stays finite")
	assert_almost_eq(h_east, 400.0, 0.01)
	assert_true(is_nan(grid_e.height_at(edge_east.x + 1.0, edge_east.z)))

	var op_s := world.to_local(2616000.0, 1115500.0, 0.0)
	var grid_s := _make_outer(3, 401, 50.0, op_s.x, op_s.z, tex)
	var edge_south := world.to_local(2616050.0, 1095500.0, 0.0)
	var h_south := grid_s.height_at(edge_south.x, edge_south.z)
	assert_false(
		is_nan(h_south), "SurroundingsGrid.height_at on south >=16km boundary stays finite"
	)
	assert_almost_eq(h_south, 400.0, 0.01)
	assert_true(is_nan(grid_s.height_at(edge_south.x, edge_south.z + 1.0)))

	# Cut-adjacent seam vertex: column 400 at E=2604000 lies adjacent to NaN cut columns 401..402.
	var grid_cut := _make_outer(403, 3, 50.0, op_e.x, op_e.z, tex)
	for r in 3:
		grid_cut.heights[r * 403 + 401] = NAN
		grid_cut.heights[r * 403 + 402] = NAN
	var h_cut := grid_cut.height_at(edge_east.x, edge_east.z)
	assert_false(is_nan(h_cut), "SurroundingsGrid.height_at on >=16km cut seam stays finite")
	assert_almost_eq(h_cut, 400.0, 0.01)
