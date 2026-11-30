extends GutTest
## Pinning tests for brief v0.7.0-04: TerrainLoader uses 10 clipmap LODs of size 64 for 32.7 km
## reach and passes grid_rect to both clay and photo shaders so border vertices within 2 * scale
## clamp cleanly to the grid rectangle instead of dropping out at distance.

const CLAY_SHADER_PATH := "res://shaders/terrain_clay.gdshader"
const PHOTO_SHADER_PATH := "res://shaders/terrain_photo.gdshader"

var _camera: Camera3D
var _clay_grid: TerrainGrid
var _clay_terrain: Terrain3D
var _photo_grid_data: TerrainGrid
var _photo_terrain: Terrain3D


func before_all() -> void:
	_camera = Camera3D.new()
	add_child(_camera)
	_clay_grid = _flat_grid(0.5, 5, 7)
	_clay_terrain = TerrainLoader.create(_clay_grid, self)
	_photo_grid_data = _flat_grid(1.0, 9, 11)
	var photo := _photo_grid(_photo_grid_data.x_min, _photo_grid_data.z_min, 8.0, 10.0)
	_photo_terrain = TerrainLoader.create(_photo_grid_data, self, photo)


func after_all() -> void:
	if _clay_terrain != null:
		_clay_terrain.free()
	if _photo_terrain != null:
		_photo_terrain.free()
	if _camera != null:
		_camera.free()


func _flat_grid(spacing_m := 0.5, cols := 5, rows := 7) -> TerrainGrid:
	var grid := TerrainGrid.new()
	grid.area = "test"
	grid.spacing_m = spacing_m
	grid.columns = cols
	grid.rows = rows
	grid.x_min = 12.0
	grid.z_min = -8.0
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


func test_clay_terrain_uses_10_lods_of_size_64_and_sets_grid_rect() -> void:
	assert_eq(_clay_terrain.mesh_lods, 10)
	assert_eq(_clay_terrain.mesh_size, 64)
	var expected := Vector4(_clay_grid.x_min, _clay_grid.z_min, 4 * 0.5, 6 * 0.5)
	assert_eq(_params(_clay_terrain).get("grid_rect"), expected)


func test_photo_terrain_sets_same_lods_size_and_grid_rect() -> void:
	assert_eq(_photo_terrain.mesh_lods, 10)
	assert_eq(_photo_terrain.mesh_size, 64)
	var expected := Vector4(_photo_grid_data.x_min, _photo_grid_data.z_min, 8.0, 10.0)
	assert_eq(_params(_photo_terrain).get("grid_rect"), expected)


func test_both_terrain_shaders_declare_grid_rect_and_clamp_border() -> void:
	for path in [CLAY_SHADER_PATH, PHOTO_SHADER_PATH]:
		var src := FileAccess.get_file_as_string(path)
		assert_true("uniform vec4 grid_rect" in src, "%s declares grid_rect" % path)
		assert_true("grid_rect.z > 0.0" in src, "%s guards grid_rect width" % path)
		assert_true("2.0 * scale" in src, "%s clamps within 2.0 * scale" % path)
