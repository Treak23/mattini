extends GutTest
## Pinning tests for brief v0.7.0-06: AlpineGrid, SurroundingsLoader.create_alpine,
## SurroundingsLoader.create(grid, parent, alpine) cutting alpine.lv95_box, and the
## surroundings.gdshader / surroundings_skirt.gdshader materials.

const ALPINE_FIXTURE := "tests/shared/alpine_fixture/generated/manifest.json"
const SURROUNDINGS_FIXTURE := "tests/shared/surroundings_fixture/generated/manifest.json"
const SHADER_PATH := "res://shaders/surroundings.gdshader"
const SKIRT_SHADER_PATH := "res://shaders/surroundings_skirt.gdshader"
const SCRATCH := "user://test_v070_06_alpine"

var _built: Array[Node] = []


func _repo_file(rel: String) -> String:
	return ProjectSettings.globalize_path("res://").path_join("..").path_join(rel)


func after_each() -> void:
	for node in _built:
		if node != null and is_instance_valid(node):
			node.free()
	_built.clear()
	_rm_rf(SCRATCH)


func _rm_rf(path: String) -> void:
	if not DirAccess.dir_exists_absolute(path):
		return
	var dir := DirAccess.open(path)
	if dir == null:
		return
	dir.list_dir_begin()
	var name := dir.get_next()
	while not name.is_empty():
		var child := path.path_join(name)
		if dir.current_is_dir():
			_rm_rf(child)
		else:
			DirAccess.remove_absolute(child)
		name = dir.get_next()
	dir.list_dir_end()
	DirAccess.remove_absolute(path)


func _copy_fixture() -> String:
	var src_dir := _repo_file("tests/shared/alpine_fixture/generated")
	var dst_dir := SCRATCH.path_join("generated")
	DirAccess.make_dir_recursive_absolute(dst_dir.path_join("alpine"))
	DirAccess.make_dir_recursive_absolute(dst_dir.path_join("photo"))
	for rel in [
		"manifest.json",
		"alpine/fixture.json",
		"alpine/fixture.f32",
		"alpine/fixture_shadows.png",
		"photo/fixture_alpine.jpg",
	]:
		var f_in := FileAccess.get_file_as_bytes(src_dir.path_join(rel))
		var f_out := FileAccess.open(dst_dir.path_join(rel), FileAccess.WRITE)
		f_out.store_buffer(f_in)
		f_out.close()
	return dst_dir.path_join("manifest.json")


func _synthetic_surroundings(box: Dictionary, spacing: float) -> SurroundingsGrid:
	var grid := SurroundingsGrid.new()
	grid.area = "syn"
	grid.spacing_m = spacing
	grid.columns = roundi((box["e_max"] - box["e_min"]) / spacing) + 1
	grid.rows = roundi((box["n_max"] - box["n_min"]) / spacing) + 1
	var origin_e := 2616500.13
	var origin_n := 1095500.44
	grid.x_min = box["e_min"] - origin_e
	grid.z_min = -(box["n_max"] - origin_n)
	grid.cut_box = {"e_min": 2616000.0, "e_max": 2617000.0, "n_min": 1095000.0, "n_max": 1096000.0}
	grid.heights = PackedFloat32Array()
	grid.heights.resize(grid.columns * grid.rows)
	grid.heights.fill(200.0)
	var img := Image.create_empty(4, 4, false, Image.FORMAT_RGB8)
	grid.colour_texture = ImageTexture.create_from_image(img)
	return grid


func test_alpine_grid_reads_fixture_heights_colour_and_shadows() -> void:
	var path := _repo_file(ALPINE_FIXTURE)
	var world := WorldConfig.from_manifest(path)
	var alpine := AlpineGrid.from_manifest(path, world)
	assert_not_null(alpine, "AlpineGrid reads alpine_fixture manifest")
	if alpine == null:
		return
	assert_eq(alpine.area, "fixture")
	assert_eq(alpine.spacing_m, 100.0)
	assert_eq(alpine.columns, 31)
	assert_eq(alpine.rows, 21)
	assert_almost_eq(alpine.filled_fraction, 0.5, 1e-6)
	assert_almost_eq(alpine.x_min, 2615000.0 - 2616500.13, 1e-4)
	assert_almost_eq(alpine.z_min, -(1096000.0 - 1095500.44), 1e-4)
	assert_eq(alpine.colour_texture.get_width(), 150)
	assert_eq(alpine.colour_texture.get_height(), 100)
	assert_eq(alpine.shadows_texture.get_width(), 30)
	assert_eq(alpine.shadows_texture.get_height(), 30)
	var expected_srect := Vector4(2615000.0 - 2616500.13, -(1097000.0 - 1095500.44), 3000.0, 3000.0)
	assert_almost_eq(alpine.shadows_rect().x, expected_srect.x, 1e-4)
	assert_almost_eq(alpine.shadows_rect().y, expected_srect.y, 1e-4)
	assert_almost_eq(alpine.shadows_rect().z, expected_srect.z, 1e-4)
	assert_almost_eq(alpine.shadows_rect().w, expected_srect.w, 1e-4)
	assert_true(is_nan(alpine.height_at(-0.13, 0.44)), "inside cut_box is NaN")
	assert_false(is_nan(alpine.height_at(-1000.13, 500.44)), "outside cut_box is finite")


func test_create_alpine_builds_alpine_node_with_shader_materials() -> void:
	var path := _repo_file(ALPINE_FIXTURE)
	var world := WorldConfig.from_manifest(path)
	var alpine := AlpineGrid.from_manifest(path, world)
	var root := SurroundingsLoader.create_alpine(alpine, self)
	_built.append(root)
	assert_eq(root.name, "Alpine")
	var chunk := root.get_node_or_null("Chunk_0_0") as MeshInstance3D
	assert_not_null(chunk, "builds Chunk_0_0")
	var mat := chunk.mesh.surface_get_material(0) as ShaderMaterial
	assert_not_null(mat, "alpine chunk uses ShaderMaterial")
	assert_eq(mat.shader.resource_path, SHADER_PATH)
	assert_eq(mat.get_shader_parameter("capture_shadow"), alpine.shadows_texture)
	assert_eq(mat.get_shader_parameter("capture_shadow_rect"), alpine.shadows_rect())
	assert_eq(mat.get_shader_parameter("shadow_lift"), 3.0)
	assert_not_null(mat.get_shader_parameter("rock_albedo"), "rock_albedo is set")
	var skirt := root.get_node_or_null("Skirt") as MeshInstance3D
	assert_not_null(skirt, "builds Skirt")
	assert_eq(skirt.cast_shadow, GeometryInstance3D.SHADOW_CASTING_SETTING_OFF)
	var smat := skirt.mesh.surface_get_material(0) as ShaderMaterial
	assert_not_null(smat, "alpine skirt uses ShaderMaterial")
	assert_eq(smat.shader.resource_path, SKIRT_SHADER_PATH)


func test_outer_surroundings_cuts_alpine_box_and_keeps_2arg_compat() -> void:
	var path := _repo_file(ALPINE_FIXTURE)
	var world := WorldConfig.from_manifest(path)
	var alpine := AlpineGrid.from_manifest(path, world)
	var outer := _synthetic_surroundings(
		{"e_min": 2614000.0, "e_max": 2619000.0, "n_min": 1093000.0, "n_max": 1097000.0}, 500.0
	)
	var plain := SurroundingsLoader.create(outer, self)
	_built.append(plain)
	var plain_chunk := plain.get_node("Chunk_0_0") as MeshInstance3D
	assert_true(
		plain_chunk.mesh.surface_get_material(0) is StandardMaterial3D,
		"2-arg create keeps StandardMaterial3D"
	)
	var with_alp := SurroundingsLoader.create(outer, self, alpine)
	_built.append(with_alp)
	var alp_chunk := with_alp.get_node("Chunk_0_0") as MeshInstance3D
	var mat := alp_chunk.mesh.surface_get_material(0) as ShaderMaterial
	assert_not_null(mat, "3-arg create shades outer surroundings with ShaderMaterial")
	assert_eq(mat.shader.resource_path, SHADER_PATH)
	assert_eq(mat.get_shader_parameter("capture_shadow"), alpine.shadows_texture)
	# Outer mesh must have NO triangle covering the centre of alpine.lv95_box
	var mid_x := alpine.x_min + 1500.0
	var mid_z := alpine.z_min + 1000.0
	var mesh_verts := alp_chunk.mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX] as PackedVector3Array
	for v: Vector3 in mesh_verts:
		var strictly_inside := (
			v.x > alpine.x_min + 1.0
			and v.x < alpine.x_min + 3000.0 - 1.0
			and v.z > alpine.z_min + 1.0
			and v.z < alpine.z_min + 2000.0 - 1.0
		)
		assert_false(strictly_inside, "vertex (%s, %s) inside alpine.lv95_box was cut" % [v.x, v.z])
	assert_false(is_nan(outer.height_at(mid_x, mid_z)), "caller grid heights remain intact")


func test_alpine_grid_refuses_null_stale_and_damaged_files() -> void:
	var mpath := _copy_fixture()
	var world := WorldConfig.from_manifest(mpath)
	var base := JSON.parse_string(FileAccess.get_file_as_string(mpath)) as Dictionary
	var null_case := base.duplicate(true)
	null_case["alpine"] = null
	var null_path := SCRATCH.path_join("generated/null_manifest.json")
	var f := FileAccess.open(null_path, FileAccess.WRITE)
	f.store_string(JSON.stringify(null_case))
	f.close()
	assert_null(AlpineGrid.from_manifest(null_path, world))
	assert_push_error("AlpineGrid: " + null_path)

	var f32 := SCRATCH.path_join("generated/alpine/fixture.f32")
	var bytes := FileAccess.get_file_as_bytes(f32)
	bytes[0] = bytes[0] ^ 0xFF
	var wf := FileAccess.open(f32, FileAccess.WRITE)
	wf.store_buffer(bytes)
	wf.close()
	assert_null(AlpineGrid.from_manifest(mpath, world))
	assert_push_error("AlpineGrid: " + mpath)


func test_surroundings_shaders_match_pinned_rules() -> void:
	var src := FileAccess.get_file_as_string(SHADER_PATH)
	for token in [
		"specular_schlick_ggx",
		"uniform sampler2D capture_shadow",
		"uniform vec4 capture_shadow_rect",
		"uniform float shadow_lift = 3.0;",
		"uniform sampler2D rock_albedo",
		"radians(35.0)",
		"radians(55.0)",
		"0.95",
	]:
		assert_true(token in src, "surroundings.gdshader holds %s" % token)
	var skirt_src := FileAccess.get_file_as_string(SKIRT_SHADER_PATH)
	for token in [
		"cull_disabled",
		"specular_schlick_ggx",
		"uniform sampler2D capture_shadow",
		"uniform float shadow_lift = 3.0;",
		"0.95",
	]:
		assert_true(token in skirt_src, "surroundings_skirt.gdshader holds %s" % token)
