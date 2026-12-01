extends GutTest
## Pinning tests for brief v0.7.0-10: Alpine outer perimeter downward skirt (R1-B) and
## float64 cut-edge comparison tolerance under fractional origins at >= 16 km (R1-G).

const ALPINE_FIXTURE := "tests/shared/alpine_fixture/generated/manifest.json"

var _built: Array[Node] = []


func after_each() -> void:
	for node in _built:
		if node != null and is_instance_valid(node):
			node.free()
	_built.clear()


func _repo_file(rel: String) -> String:
	return ProjectSettings.globalize_path("res://").path_join("..").path_join(rel)


func test_r1_b_alpine_builds_outer_perimeter_downward_skirt() -> void:
	var path := _repo_file(ALPINE_FIXTURE)
	var world := WorldConfig.from_manifest(path)
	var alpine := AlpineGrid.from_manifest(path, world)
	assert_not_null(alpine)
	if alpine == null:
		return
	var root := SurroundingsLoader.create_alpine(alpine, self)
	_built.append(root)
	var skirt := root.get_node_or_null("Skirt") as MeshInstance3D
	assert_not_null(skirt, "Alpine must build Skirt")
	if skirt == null:
		return
	var sv := (skirt.mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX]) as PackedVector3Array
	var x_w := alpine.x_min
	var x_e := alpine.x_min + (alpine.columns - 1) * alpine.spacing_m
	var z_n := alpine.z_min
	var z_s := alpine.z_min + (alpine.rows - 1) * alpine.spacing_m
	var hits := {"west": 0, "east": 0, "north": 0, "south": 0}
	for i in range(0, sv.size(), 4):
		var a := sv[i]
		var b := sv[i + 1]
		var a_drop := sv[i + 2]
		if not is_equal_approx(a.y - a_drop.y, SurroundingsLoader.SKIRT_DEPTH_M):
			continue
		if absf(a.x - x_w) < 0.05 and absf(b.x - x_w) < 0.05:
			hits["west"] += 1
		if absf(a.x - x_e) < 0.05 and absf(b.x - x_e) < 0.05:
			hits["east"] += 1
		if absf(a.z - z_n) < 0.05 and absf(b.z - z_n) < 0.05:
			hits["north"] += 1
		if absf(a.z - z_s) < 0.05 and absf(b.z - z_s) < 0.05:
			hits["south"] += 1
	for edge: String in hits:
		assert_gt(hits[edge], 0, "Alpine/Skirt must cover %s outer boundary" % edge)


func test_r1_g_fractional_origin_16km_cut_keeps_outer_edge_and_height_at() -> void:
	# ALPINE_FIXTURE uses fractional origin {2616500.13, 1095500.44}. Shifting west to E=2584000
	# (-32500.13 m) with outer at E=2570000 reproduces BOTH >1e-3 m Vector4 boundary error on the
	# west seam (0.00195 m) and >1e-9 height_at ULP excess (9.77e-5) on E=2604000.
	var world := WorldConfig.from_manifest(_repo_file(ALPINE_FIXTURE))
	assert_not_null(world)
	if world == null:
		return

	var alpine := AlpineGrid.new()
	alpine.area = "syn"
	alpine.spacing_m = 10.0
	alpine.columns = 2001
	alpine.rows = 3
	var p0 := world.to_local(2584000.0, 1095020.0, 0.0)
	alpine.x_min = p0.x
	alpine.z_min = p0.z
	alpine.cut_box = {
		"e_min": 2592000.0,
		"e_max": 2594000.0,
		"n_min": 1095005.0,
		"n_max": 1095015.0,
	}
	alpine.lv95_box = {
		"e_min": 2584000.0,
		"e_max": 2604000.0,
		"n_min": 1095000.0,
		"n_max": 1095020.0,
	}
	alpine.heights = PackedFloat32Array()
	alpine.heights.resize(alpine.columns * alpine.rows)
	alpine.heights.fill(500.0)
	var a_img := Image.create_empty(4, 4, false, Image.FORMAT_RGB8)
	alpine.colour_texture = ImageTexture.create_from_image(a_img)

	var outer := SurroundingsGrid.new()
	outer.area = "syn"
	outer.spacing_m = 500.0
	outer.columns = 81
	outer.rows = 5
	var op0 := world.to_local(2570000.0, 1096000.0, 0.0)
	outer.x_min = op0.x
	outer.z_min = op0.z
	outer.cut_box = alpine.cut_box.duplicate()
	outer.heights = PackedFloat32Array()
	outer.heights.resize(outer.columns * outer.rows)
	outer.heights.fill(400.0)
	outer.colour_texture = ImageTexture.create_from_image(a_img)

	var built := SurroundingsLoader.create(outer, self, alpine)
	_built.append(built)
	var edge_west := world.to_local(2584000.0, 1095000.0, 0.0)
	var found_on_west := false
	for child in built.get_children():
		if not (child is MeshInstance3D) or child.name == "Skirt":
			continue
		var verts := (
			(child as MeshInstance3D).mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX]
			as PackedVector3Array
		)
		for v: Vector3 in verts:
			assert_false(
				(
					v.x > alpine.x_min + 0.1
					and v.x < alpine.x_min + 20000.0 - 0.1
					and v.z > alpine.z_min + 0.1
					and v.z < alpine.z_min + 20.0 - 0.1
				),
				"interior vertex inside alpine.lv95_box must be cut"
			)
			if absf(v.x - edge_west.x) < 0.05 and absf(v.z - edge_west.z) < 0.05:
				found_on_west = true
	assert_true(
		found_on_west, "outer seam vertex on E=2584000 must NOT be dropped under fractional origin"
	)
	var edge_east := world.to_local(2604000.0, 1095010.0, 0.0)
	assert_false(
		is_nan(alpine.height_at(edge_east.x, edge_east.z)),
		"height_at on fractional-origin boundary vertex stays finite"
	)
