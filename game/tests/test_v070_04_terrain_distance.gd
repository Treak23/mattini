extends GutTest
## Tests for brief v0.7.0-04: TerrainLoader uses 10 clipmap LODs of size 64 for 32.7 km reach,
## passes distinct grid_rect (even with negative x_min/z_min) and photo_rect uniforms, and both
## clay and photo shaders declare grid_rect and execute the exact 2.0 * scale border clamp.

const CLAY_SHADER_PATH := "res://shaders/terrain_clay.gdshader"
const PHOTO_SHADER_PATH := "res://shaders/terrain_photo.gdshader"
const CLAMP_LINES := [
	"vec2 start_xz = v_vertex.xz;",
	"vec2 end_xz = v_vertex.xz - shift * scale;",
	"if (grid_rect.z > 0.0 && grid_rect.w > 0.0) {",
	"vec2 g_min = grid_rect.xy;",
	"vec2 g_max = grid_rect.xy + grid_rect.zw;",
	"vec2 clamped = clamp(start_xz, g_min, g_max);",
	"if (all(lessThanEqual(abs(start_xz - clamped), vec2(2.0 * scale)))) {",
	"start_xz = clamped;",
	"end_xz = clamp(end_xz, g_min, g_max);",
	"}",
	"}",
	"vec2 start_pos = start_xz * _vertex_density;",
	"vec2 end_pos = end_xz * _vertex_density;",
	"v_vertex.xz = mix(start_xz, end_xz, vertex_lerp);",
]
const INDEX_POS_LINES := [
	"ivec3 v_region = get_index_coord(start_pos, VERTEX_PASS);",
	"ivec3 uv_a = get_index_coord(start_pos, VERTEX_PASS);",
	"ivec3 uv_b = get_index_coord(end_pos, VERTEX_PASS);",
]
const CLAMP_NAMES := (
	"\\b(grid_rect|g_min|g_max|start_xz|end_xz|start_pos|end_pos|clamped)\\b"
	+ "|v_vertex\\.xz\\s*([-+*/]?=)[^=]"
)

var _camera: Camera3D
var _clay_grid: TerrainGrid
var _clay_terrain: Terrain3D
var _photo_grid_data: TerrainGrid
var _photo_terrain: Terrain3D
var _photo: PhotoGrid


func before_all() -> void:
	_camera = Camera3D.new()
	add_child(_camera)
	_clay_grid = _flat_grid(0.5, 5, 7)
	_clay_terrain = TerrainLoader.create(_clay_grid, self)
	_photo_grid_data = _flat_grid(1.0, 9, 11)
	_photo = _photo_grid(_photo_grid_data.x_min + 3.0, _photo_grid_data.z_min - 5.0, 14.0, 18.0)
	_photo_terrain = TerrainLoader.create(_photo_grid_data, self, _photo)


func after_all() -> void:
	if _clay_terrain != null:
		_clay_terrain.free()
	if _photo_terrain != null:
		_photo_terrain.free()
	if _camera != null:
		_camera.free()


func _flat_grid(
	spacing_m := 0.5, cols := 5, rows := 7, x_min := 12.0, z_min := -8.0
) -> TerrainGrid:
	var grid := TerrainGrid.new()
	grid.area = "test"
	grid.spacing_m = spacing_m
	grid.columns = cols
	grid.rows = rows
	grid.x_min = x_min
	grid.z_min = z_min
	grid.height_offset_m = 1600.0
	grid.heights = PackedFloat32Array()
	grid.heights.resize(cols * rows)
	grid.heights.fill(5.0)
	return grid


func _photo_grid(x0: float, z0: float, w: float, d: float) -> PhotoGrid:
	var photo := PhotoGrid.new()
	photo.x0 = x0
	photo.z0 = z0
	photo.width_m = w
	photo.depth_m = d
	var img := Image.create_empty(4, 4, false, Image.FORMAT_RGB8)
	photo.texture = ImageTexture.create_from_image(img)
	return photo


func _params(terrain: Terrain3D) -> Dictionary:
	var params: Variant = terrain.material.get("_shader_parameters")
	return params if typeof(params) == TYPE_DICTIONARY else {}


func _code_lines(path: String) -> PackedStringArray:
	var lines := PackedStringArray()
	for raw in FileAccess.get_file_as_string(path).split("\n"):
		var code := raw.get_slice("//", 0).strip_edges()
		if not code.is_empty():
			lines.append(code)
	return lines


func test_clay_terrain_uses_10_lods_of_size_64_and_sets_grid_rect() -> void:
	assert_eq(_clay_terrain.mesh_lods, 10)
	assert_eq(_clay_terrain.mesh_size, 64)
	assert_almost_eq(TerrainLoader.VISIBILITY_END_M, 32768.0, 0.001)
	var expected := Vector4(_clay_grid.x_min, _clay_grid.z_min, 4 * 0.5, 6 * 0.5)
	assert_eq(_params(_clay_terrain).get("grid_rect"), expected)
	var neg_grid := _flat_grid(2.0, 6, 4, -1020.0, -2040.0)
	var neg_terrain := TerrainLoader.create(neg_grid, self)
	assert_eq(_params(neg_terrain).get("grid_rect"), Vector4(-1020.0, -2040.0, 10.0, 6.0))
	neg_terrain.free()


func test_photo_terrain_sets_same_lods_size_and_grid_rect() -> void:
	assert_eq(_photo_terrain.mesh_lods, 10)
	assert_eq(_photo_terrain.mesh_size, 64)
	var expected_grid := Vector4(_photo_grid_data.x_min, _photo_grid_data.z_min, 8.0, 10.0)
	var actual_grid: Variant = _params(_photo_terrain).get("grid_rect")
	var actual_photo: Variant = _params(_photo_terrain).get("photo_rect")
	assert_eq(actual_grid, expected_grid)
	assert_eq(actual_photo, _photo.rect())
	assert_ne(actual_grid, actual_photo)


func test_both_terrain_shaders_declare_grid_rect_and_clamp_border() -> void:
	var regex := RegEx.create_from_string(CLAMP_NAMES)
	var expected_names := PackedStringArray(["uniform vec4 grid_rect = vec4(0.0);"])
	for line in CLAMP_LINES:
		if line != "}":
			expected_names.append(line)
	expected_names.append_array(INDEX_POS_LINES)
	for path in [CLAY_SHADER_PATH, PHOTO_SHADER_PATH]:
		var shader: Shader = load(path)
		var uniform_type := -1
		for info: Dictionary in shader.get_shader_uniform_list():
			if info.get("name") == "grid_rect":
				uniform_type = int(info.get("type", -1))
		assert_eq(uniform_type, TYPE_VECTOR4, "%s uniform list declares grid_rect vec4" % path)
		var lines := _code_lines(path)
		var start_idx := lines.find(CLAMP_LINES[0])
		assert_gt(start_idx, -1, "%s contains start_xz clamping block" % path)
		if start_idx >= 0:
			var block := PackedStringArray()
			for i in range(start_idx, mini(start_idx + CLAMP_LINES.size(), lines.size())):
				block.append(lines[i])
			assert_eq(
				block,
				PackedStringArray(CLAMP_LINES),
				"%s contiguous comment-stripped clamping block" % path
			)
		var matched := PackedStringArray()
		for line in lines:
			if regex.search(line) != null:
				matched.append(line)
		assert_eq(matched, expected_names, "%s exact comment-stripped clamp references" % path)
