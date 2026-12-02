extends GutTest
## Pinning tests for brief M1-04: TerrainLoader builds the Terrain3D terrain from a
## TerrainGrid, and every height lands on its own vertex.
##
## Pinned decisions (docs/SPEC.md §8; brain.md H11): Terrain3D's vertex spacing is the
## grid's spacing and its regions are 1024 m wide (region size 1024 / spacing vertices);
## import_images snaps an image to the corner of its region, so the loader places the grid
## itself, and these tests read the fixture's heights back at their local positions (the
## seam test: pipeline output in, Terrain3D heights out). Vertices of the loaded regions
## outside the grid are holes, and nothing is drawn outside the regions (world background
## none): no invented ground (Hard Rule 2). free_editor_textures is off, so creating the
## node from code prints no ERROR lines; collision is off (M1 has no physics, and Terrain3D's
## collision over areas that are all holes makes Godot print ERROR lines, brain.md H11).
##
## The terrain is built once, in before_all: at 0.5 m two regions hold 8.4 million
## vertices. Does NOT prove: that anything renders or looks right (no GPU).

var _camera: Camera3D
var _terrain: Terrain3D
var _grid: TerrainGrid


func _repo_file(rel: String) -> String:
	return ProjectSettings.globalize_path("res://").path_join("..").path_join(rel)


func _vectors() -> Dictionary:
	var text := FileAccess.get_file_as_string(_repo_file("tests/shared/terrain_vectors.json"))
	var parsed: Variant = JSON.parse_string(text)
	assert_typeof(parsed, TYPE_DICTIONARY, "the shared terrain vectors parse")
	return parsed


func before_all() -> void:
	var manifest := _repo_file("tests/shared/terrain_fixture/generated/manifest.json")
	_grid = TerrainGrid.from_manifest(manifest, WorldConfig.from_manifest(manifest))
	# Terrain3D looks for the viewport's camera and prints an ERROR when there is none.
	_camera = Camera3D.new()
	add_child(_camera)
	if _grid != null:
		_terrain = TerrainLoader.create(_grid, self)


func after_all() -> void:
	if _terrain != null:
		_terrain.free()
	_camera.free()


func _at(xz: Array) -> Vector3:
	return Vector3(float(xz[0]), 0.0, float(xz[1]))


func test_the_terrain_is_built_under_the_given_parent() -> void:
	assert_not_null(_grid, "the fixture grid is read")
	assert_not_null(_terrain, "TerrainLoader.create returns the terrain")
	if _terrain == null:
		return
	assert_eq(_terrain.get_parent(), self, "the terrain is a child of the given parent")
	assert_true(_terrain.is_inside_tree())


func test_terrain3d_settings_follow_the_grid() -> void:
	if _terrain == null:
		fail_test("no terrain was built")
		return
	var expected: Dictionary = _vectors()["terrain3d"]
	assert_eq(_terrain.vertex_spacing, float(expected["vertex_spacing"]))
	assert_eq(_terrain.region_size, int(expected["region_size"]), "regions are 1024 m wide")
	var locations: Array = []
	for location: Vector2i in _terrain.data.get_region_locations():
		locations.append(location)
	locations.sort()
	var expected_locations: Array = []
	for pair: Array in expected["region_locations"]:
		expected_locations.append(Vector2i(int(pair[0]), int(pair[1])))
	assert_eq(locations, expected_locations, "one region per 1024 m square the grid touches")
	assert_eq(_terrain.collision_mode, 0, "no collision in M1: the free-fly camera needs none")
	assert_false(_terrain.free_editor_textures, "free_editor_textures is off (brain.md H11)")
	assert_eq(_terrain.material.world_background, 0, "world background none: no invented ground")


func test_heights_read_back_on_their_own_vertices() -> void:
	if _terrain == null:
		fail_test("no terrain was built")
		return
	var data := _vectors()
	var tol: float = data["tolerance_m"]
	for v: Dictionary in data["vertices"]:
		var got: float = _terrain.data.get_height(_at(v["local_xz"]))
		assert_almost_eq(got, float(v["y"]), tol, v["name"])
		assert_false(
			_terrain.data.get_control_hole(_at(v["local_xz"])), "%s: not a hole" % v["name"]
		)


func test_vertices_of_the_regions_outside_the_grid_are_holes() -> void:
	if _terrain == null:
		fail_test("no terrain was built")
		return
	for h: Dictionary in _vectors()["holes"]:
		assert_true(_terrain.data.get_control_hole(_at(h["local_xz"])), "%s: a hole" % h["name"])
		assert_true(
			is_nan(_terrain.data.get_height(_at(h["local_xz"]))), "%s: no height" % h["name"]
		)


func test_nothing_outside_the_regions() -> void:
	if _terrain == null:
		fail_test("no terrain was built")
		return
	for o: Dictionary in _vectors()["outside_regions"]:
		assert_false(_terrain.data.has_regionp(_at(o["local_xz"])), "%s: no region" % o["name"])
		assert_true(
			is_nan(_terrain.data.get_height(_at(o["local_xz"]))), "%s: no height" % o["name"]
		)


func _make_tile(
	id: String, spacing: float, cols: int, row_count: int, x0: float, z0: float, fill_fn: Callable
) -> TerrainGrid.TerrainTile:
	var t := TerrainGrid.TerrainTile.new()
	t.tile = id
	t.spacing_m = spacing
	t.columns = cols
	t.rows = row_count
	t.x_min = x0
	t.z_min = z0
	t.heights = PackedFloat32Array()
	t.heights.resize(cols * row_count)
	var has_nan := false
	for r in row_count:
		for c in cols:
			var h: float = fill_fn.call(x0 + c * spacing, z0 + r * spacing)
			t.heights[r * cols + c] = h
			if not is_finite(h):
				has_nan = true
	t.has_holes = has_nan
	return t


func _tiled_grid(spacing: float, tile_list: Array[TerrainGrid.TerrainTile]) -> TerrainGrid:
	var g := TerrainGrid.new()
	g.area = "synthetic"
	g.spacing_m = spacing
	g.height_offset_m = 0.0
	g.attribution = "© swisstopo"
	g.tiles = tile_list
	var min_x := INF
	var min_z := INF
	var max_x := -INF
	var max_z := -INF
	var any_holes := false
	for t in tile_list:
		min_x = minf(min_x, t.x_min)
		min_z = minf(min_z, t.z_min)
		max_x = maxf(max_x, t.x_min + (t.columns - 1) * spacing)
		max_z = maxf(max_z, t.z_min + (t.rows - 1) * spacing)
		if t.has_holes:
			any_holes = true
	g.x_min = min_x
	g.z_min = min_z
	g.columns = roundi((max_x - min_x) / spacing) + 1
	g.rows = roundi((max_z - min_z) / spacing) + 1
	g.has_holes = any_holes
	g._build_tile_index()
	return g


func test_sparse_tiled_grid_skips_empty_regions_and_pads_nan_holes() -> void:
	# Tile 1 at (0, 0)..(1000, 1000) touches regions (0, 0).
	# Tile 2 at (3072, 3072)..(4072, 4072) touches regions (3, 3) and (4, 4)? No: 3072..4072 -> (3, 3).
	# Tile 3 at (5120, 0)..(6120, 1000) is all NaN -> its regions must be skipped!
	var t1 := _make_tile(
		"t1",
		2.0,
		501,
		501,
		0.0,
		0.0,
		func(x: float, z: float) -> float:
			if x >= 100.0 and x <= 120.0 and z >= 100.0 and z <= 120.0:
				return NAN
			return 42.0
	)
	var t2 := _make_tile(
		"t2", 2.0, 501, 501, 3072.0, 3072.0, func(_x: float, _z: float) -> float: return 88.0
	)
	var t3 := _make_tile(
		"t3", 2.0, 501, 501, 5120.0, 0.0, func(_x: float, _z: float) -> float: return NAN
	)
	var grid := _tiled_grid(2.0, [t1, t2, t3])
	var terrain := TerrainLoader.create(grid, self)
	assert_not_null(terrain)
	var locs := terrain.data.get_region_locations()
	locs.sort()
	assert_eq(locs, [Vector2i(0, 0), Vector2i(3, 3)], "empty and all-NaN regions are skipped")
	assert_almost_eq(terrain.data.get_height(Vector3(10.0, 0.0, 10.0)), 42.0, 0.01)
	assert_almost_eq(terrain.data.get_height(Vector3(3100.0, 0.0, 3100.0)), 88.0, 0.01)
	assert_true(terrain.data.get_control_hole(Vector3(110.0, 0.0, 110.0)), "NaN vertex is a hole")
	assert_true(
		is_nan(terrain.data.get_height(Vector3(110.0, 0.0, 110.0))), "NaN vertex has NaN height"
	)
	terrain.free()


func test_dual_tier_create_tiered_punches_interior_valley_and_prefers_valley_height_at() -> void:
	var outer_tiles: Array[TerrainGrid.TerrainTile] = [
		_make_tile(
			"o0", 2.0, 501, 501, -1000.0, 0.0, func(_x: float, _z: float) -> float: return 100.0
		),
		_make_tile(
			"o1", 2.0, 501, 501, 0.0, 0.0, func(_x: float, _z: float) -> float: return 100.0
		),
	]
	var valley_tiles: Array[TerrainGrid.TerrainTile] = [
		_make_tile(
			"v1", 0.5, 2001, 2001, 0.0, 0.0, func(_x: float, _z: float) -> float: return 250.0
		),
	]
	var outer := _tiled_grid(2.0, outer_tiles)
	outer.valley_grid = _tiled_grid(0.5, valley_tiles)

	var tiered := TerrainLoader.create_tiered(outer, self)
	assert_not_null(tiered)
	var outer_node := tiered.get_node_or_null(TerrainLoader.TERRAIN_NAME) as Terrain3D
	var valley_node := tiered.get_node_or_null(TerrainLoader.VALLEY_TERRAIN_NAME) as Terrain3D
	assert_not_null(outer_node, "outer Terrain node exists")
	assert_not_null(valley_node, "TerrainValley node exists")
	assert_eq(outer_node.vertex_spacing, 2.0)
	assert_eq(outer_node.region_size, 512)
	assert_eq(valley_node.vertex_spacing, 0.5)
	assert_eq(valley_node.region_size, 2048)

	# Deep interior (> 128 m inside valley) vertex in outer is punched as hole.
	assert_true(outer_node.data.get_control_hole(Vector3(200.0, 0.0, 200.0)))
	assert_true(outer_node.data.get_control_hole(Vector3(130.0, 0.0, 200.0)))
	# Boundary vertex at x = 0.0 stays solid at exact elevation so no seam crack opens.
	assert_false(outer_node.data.get_control_hole(Vector3(0.0, 0.0, 200.0)))
	assert_almost_eq(outer_node.data.get_height(Vector3(0.0, 0.0, 200.0)), 100.0, 0.01)
	# 128 m overlap collar vertices (0 < dist <= 128 m) stay solid and drop by 2.0 m.
	assert_false(outer_node.data.get_control_hole(Vector3(2.0, 0.0, 200.0)))
	assert_almost_eq(outer_node.data.get_height(Vector3(2.0, 0.0, 200.0)), 98.0, 0.01)
	assert_false(outer_node.data.get_control_hole(Vector3(128.0, 0.0, 200.0)))
	assert_almost_eq(outer_node.data.get_height(Vector3(128.0, 0.0, 200.0)), 98.0, 0.01)
	assert_almost_eq(outer_node.data.get_height(Vector3(-500.0, 0.0, 200.0)), 100.0, 0.01)

	# TerrainLoader.height_at prefers valley 0.5 m inside [0, 1000], cleanly falls back outside.
	assert_almost_eq(TerrainLoader.height_at(tiered, 200.0, 200.0), 250.0, 0.01)
	assert_almost_eq(TerrainLoader.height_at(tiered, 0.0, 200.0), 250.0, 0.01)
	assert_almost_eq(
		TerrainLoader.height_at(tiered, -0.2, 200.0),
		100.0,
		0.01,
		"just outside valley falls back cleanly to 2.0 m outer without dipping toward 0.0"
	)
	assert_almost_eq(TerrainLoader.height_at(tiered, -500.0, 200.0), 100.0, 0.01)
	assert_true(is_nan(TerrainLoader.height_at(tiered, -1050.0, 200.0)))
	tiered.free()


func test_large_span_over_10x10km_has_zero_max_pixels_errors() -> void:
	# Spans 12 x 12 km outer ([-6000, +6000]) and 11 x 11 km valley ([-5500, +5500],
	# >22k x 22k equivalent at 0.5 m = >484M pixels > Image::MAX_PIXELS = 268,435,456).
	var outer_tiles: Array[TerrainGrid.TerrainTile] = [
		_make_tile(
			"ow", 2.0, 501, 501, -6000.0, -6000.0, func(_x: float, _z: float) -> float: return 310.0
		),
		_make_tile(
			"oe", 2.0, 501, 501, 5000.0, 5000.0, func(_x: float, _z: float) -> float: return 320.0
		),
	]
	var valley_tiles: Array[TerrainGrid.TerrainTile] = [
		_make_tile(
			"vw",
			0.5,
			2001,
			2001,
			-5500.0,
			-5500.0,
			func(_x: float, _z: float) -> float: return 410.0
		),
		_make_tile(
			"ve", 0.5, 2001, 2001, 4500.0, 4500.0, func(_x: float, _z: float) -> float: return 420.0
		),
	]
	var outer := _tiled_grid(2.0, outer_tiles)
	outer.valley_grid = _tiled_grid(0.5, valley_tiles)
	var before_errors := get_errors().size()
	var tiered := TerrainLoader.create_tiered(outer, self)
	assert_eq(
		get_errors().size(), before_errors, "no MAX_PIXELS or engine errors on >10x10 km span"
	)
	var valley_node := tiered.get_node(TerrainLoader.VALLEY_TERRAIN_NAME) as Terrain3D
	assert_lt(valley_node.data.get_region_count(), 16, "empty interior regions skipped")
	assert_almost_eq(TerrainLoader.height_at(tiered, -5000.0, -5000.0), 410.0, 0.01)
	assert_almost_eq(TerrainLoader.height_at(tiered, 5000.0, 5000.0), 420.0, 0.01)
	assert_almost_eq(TerrainLoader.height_at(tiered, -5800.0, -5800.0), 310.0, 0.01)
	assert_almost_eq(TerrainLoader.height_at(tiered, 5800.0, 5800.0), 320.0, 0.01)
	assert_true(is_nan(TerrainLoader.height_at(tiered, 0.0, 0.0)), "unoccupied gap stays NaN")
	tiered.free()


func test_stepped_valley_collar_keeps_concave_corner_and_punches_internal_tile_seam() -> void:
	var outer_tiles: Array[TerrainGrid.TerrainTile] = []
	for gz in range(-1, 1):
		for gx in range(-1, 1):
			outer_tiles.append(
				_make_tile(
					"o_%d_%d" % [gx, gz],
					2.0,
					501,
					501,
					float(gx) * 1000.0,
					float(gz) * 1000.0,
					func(_x: float, _z: float) -> float: return 100.0
				)
			)
	var valley_tiles: Array[TerrainGrid.TerrainTile] = [
		_make_tile(
			"v_nw",
			0.5,
			2001,
			2001,
			-1000.0,
			-1000.0,
			func(_x: float, _z: float) -> float: return 250.0
		),
		_make_tile(
			"v_ne", 0.5, 2001, 2001, 0.0, -1000.0, func(_x: float, _z: float) -> float: return 250.0
		),
		_make_tile(
			"v_sw", 0.5, 2001, 2001, -1000.0, 0.0, func(_x: float, _z: float) -> float: return 250.0
		),
	]
	var outer := _tiled_grid(2.0, outer_tiles)
	outer.valley_grid = _tiled_grid(0.5, valley_tiles)

	var tiered := TerrainLoader.create_tiered(outer, self)
	var outer_node := tiered.get_node(TerrainLoader.TERRAIN_NAME) as Terrain3D

	# Internal seam between two valley tiles (> 128 m from perimeter) is punched in outer.
	assert_true(outer_node.data.get_control_hole(Vector3(-500.0, 0.0, 0.0)))
	assert_true(outer_node.data.get_control_hole(Vector3(-500.0, 0.0, -500.0)))
	# Concave stepped corner at (0, 0) stays solid at exact height; diagonal interior within
	# 128 m stays solid and drops by 2.0 m.
	assert_false(outer_node.data.get_control_hole(Vector3(0.0, 0.0, 0.0)))
	assert_almost_eq(outer_node.data.get_height(Vector3(0.0, 0.0, 0.0)), 100.0, 0.01)
	assert_false(outer_node.data.get_control_hole(Vector3(-64.0, 0.0, -64.0)))
	assert_almost_eq(outer_node.data.get_height(Vector3(-64.0, 0.0, -64.0)), 98.0, 0.01)
	assert_almost_eq(TerrainLoader.height_at(tiered, -64.0, -64.0), 250.0, 0.01)
	tiered.free()


func test_disjoint_tiles_build_collar_and_zero_outer_tile_region() -> void:
	# Disjoint outer + valley (like real municipality): valley covers [1000, 4000] x [1000, 4000]
	# (3x3 tiles), outer covers only the surrounding ring [0, 5000] x [0, 5000] minus valley.
	# Region (1, 1) = [1024, 2046] x [1024, 2046] has 0 outer tiles yet sits 24 m inside the
	# valley boundary, so it must still get a collar region in outer; region (2, 2) =
	# [2048, 3070] x [2048, 3070] is deep interior (> 128 m) with 0 outer tiles and must be
	# skipped. Also omits outer tile (0, 1) so the west edge of the valley has no adjacent
	# outer tile, verifying both boundary seam fill from valley when outer is hole and that
	# vertices outside both outer and valley stay holes.
	var outer_tiles: Array[TerrainGrid.TerrainTile] = []
	for gz in range(0, 5):
		for gx in range(0, 5):
			if gx >= 1 and gx <= 3 and gz >= 1 and gz <= 3:
				continue
			if gx == 0 and gz == 1:
				# Omit one outer tile to test boundary seam (dist_inside == 0.0) when outer is hole,
				# AND leave outside both outer & valley as holes.
				continue
			outer_tiles.append(
				_make_tile(
					"do_%d_%d" % [gx, gz],
					2.0,
					501,
					501,
					float(gx) * 1000.0,
					float(gz) * 1000.0,
					func(_x: float, _z: float) -> float: return 100.0
				)
			)
	var valley_tiles: Array[TerrainGrid.TerrainTile] = []
	for gz in range(1, 4):
		for gx in range(1, 4):
			valley_tiles.append(
				_make_tile(
					"dv_%d_%d" % [gx, gz],
					0.5,
					2001,
					2001,
					float(gx) * 1000.0,
					float(gz) * 1000.0,
					func(_x: float, _z: float) -> float: return 250.0
				)
			)

	var outer := _tiled_grid(2.0, outer_tiles)
	outer.valley_grid = _tiled_grid(0.5, valley_tiles)

	var tiered := TerrainLoader.create_tiered(outer, self)
	var outer_node := tiered.get_node(TerrainLoader.TERRAIN_NAME) as Terrain3D
	var outer_locs := outer_node.data.get_region_locations()

	# Region (1, 1) has 0 outer tiles but touches the 128 m collar -> must exist!
	assert_true(
		Vector2i(1, 1) in outer_locs,
		"1024 m region (1,1) with 0 outer tiles touching 128 m collar must be created"
	)
	# Region (2, 2) has 0 outer tiles and is > 128 m inside valley -> must be skipped!
	assert_false(
		Vector2i(2, 2) in outer_locs,
		"deep interior 1024 m region (2,2) with 0 outer tiles must be skipped"
	)

	# Region (1, 1): [1024, 1128] collar vertices are solid at valley height - 2.0 m (248.0).
	assert_false(outer_node.data.get_control_hole(Vector3(1024.0, 0.0, 1024.0)))
	assert_almost_eq(outer_node.data.get_height(Vector3(1024.0, 0.0, 1024.0)), 248.0, 0.01)
	assert_false(outer_node.data.get_control_hole(Vector3(1128.0, 0.0, 1128.0)))
	assert_almost_eq(outer_node.data.get_height(Vector3(1128.0, 0.0, 1128.0)), 248.0, 0.01)
	assert_false(outer_node.data.get_control_hole(Vector3(1050.0, 0.0, 1500.0)))
	assert_almost_eq(outer_node.data.get_height(Vector3(1050.0, 0.0, 1500.0)), 248.0, 0.01)
	# > 128 m inside valley in region (1, 1) is punched as hole.
	assert_true(outer_node.data.get_control_hole(Vector3(1130.0, 0.0, 1130.0)))
	assert_true(outer_node.data.get_control_hole(Vector3(1500.0, 0.0, 1500.0)))

	# Boundary seam (dist_inside == 0.0):
	# - Where outer tile is present (e.g. (1500, 1000) shared with do_1_0): keeps outer height 100.0.
	assert_false(outer_node.data.get_control_hole(Vector3(1500.0, 0.0, 1000.0)))
	assert_almost_eq(outer_node.data.get_height(Vector3(1500.0, 0.0, 1000.0)), 100.0, 0.01)
	# - Where outer tile was omitted (e.g. (1000, 1500) because do_0_1 omitted): fills valley
	#   height 250.0 with solid control and NO -2.0 m offset.
	assert_false(outer_node.data.get_control_hole(Vector3(1000.0, 0.0, 1500.0)))
	assert_almost_eq(outer_node.data.get_height(Vector3(1000.0, 0.0, 1500.0)), 250.0, 0.01)
	# - Strictly inside collar adjacent to omitted outer tile (1002, 1500): valley - 2.0 = 248.0.
	assert_false(outer_node.data.get_control_hole(Vector3(1002.0, 0.0, 1500.0)))
	assert_almost_eq(outer_node.data.get_height(Vector3(1002.0, 0.0, 1500.0)), 248.0, 0.01)

	# Vertices outside both outer and valley (inside omitted do_0_1) stay holes.
	assert_true(outer_node.data.get_control_hole(Vector3(500.0, 0.0, 1500.0)))
	assert_true(is_nan(TerrainLoader.height_at(tiered, 500.0, 1500.0)))

	# TerrainLoader.height_at prefers TerrainValley (250.0) over collar (248.0), falls back to
	# outer (100.0) outside valley, and returns NaN outside both.
	assert_almost_eq(TerrainLoader.height_at(tiered, 1024.0, 1024.0), 250.0, 0.01)
	assert_almost_eq(TerrainLoader.height_at(tiered, 1500.0, 1500.0), 250.0, 0.01)
	assert_almost_eq(TerrainLoader.height_at(tiered, 1500.0, 999.8), 100.0, 0.01)
	assert_true(is_nan(TerrainLoader.height_at(tiered, -10.0, -10.0)))
	tiered.free()
