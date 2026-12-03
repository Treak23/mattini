extends GutTest
## Regression tests for 1.0.0 code/test residue cleanup (docs/ROADMAP.md):
## - G-02: `source_color` declarations on colour samplers across terrain, surroundings, and bridges.
## - 0.6.0 residue: strict 64-hex SHA-256 validation rejecting leading '+'/'-' in ManifestValue
##   and across TerrainGrid, BuildingChunks, PhotoGrid, SurfaceGrid, CaptureShadowGrid.
## - M3 residue: PhotoGrid refuses single-grid photos wider/taller than 16384 texels.
## - 0.3.1 R1-02: DataPacks.packs_dir() exists and returns executable directory.

const CompleteWorld := preload("res://tests/complete_world.gd")
const DATA_PACKS := preload("res://scripts/data_packs.gd")
const SCRATCH := "user://test_v100_shader_pins"

var _cases := 0


func after_all() -> void:
	CompleteWorld.remove_tree(SCRATCH)


func _write(change := Callable()) -> String:
	_cases += 1
	return CompleteWorld.write(SCRATCH.path_join("case_%d" % _cases), change)


func _drain_errors() -> PackedStringArray:
	var msgs := PackedStringArray()
	for err in get_errors():
		if not err.handled:
			msgs.append(err.code if err.rationale.is_empty() else err.rationale)
			err.handled = true
	return msgs


func test_colour_samplers_declare_source_color_hint() -> void:
	var expected := {
		"res://shaders/terrain_photo.gdshader":
		[
			"uniform sampler2D photo :",
			"uniform sampler2D rock_albedo :",
			"uniform sampler2D road_albedo :",
			"uniform sampler2D path_albedo :",
			"uniform sampler2DArray tiled_photo_valley :",
			"uniform sampler2DArray tiled_photo_outer :",
		],
		"res://shaders/surroundings.gdshader":
		[
			"uniform sampler2D albedo_texture :",
			"uniform sampler2D rock_albedo :",
		],
		"res://shaders/bridge_deck.gdshader":
		[
			"uniform sampler2D photo :",
			"uniform sampler2DArray tiled_photo_valley :",
			"uniform sampler2DArray tiled_photo_outer :",
		],
	}
	for path: String in expected:
		var shader: Shader = load(path)
		assert_not_null(shader, "%s loads" % path)
		var lines := shader.code.split("\n")
		for prefix: String in expected[path]:
			var found := ""
			for line in lines:
				if line.strip_edges().begins_with(prefix):
					found = line.strip_edges()
					break
			assert_false(found.is_empty(), "%s declares %s" % [path, prefix])
			assert_true(
				found.contains("source_color"), "%s sampler keeps source_color: %s" % [path, found]
			)


func test_manifest_value_is_sha256_hex_rejects_signs_and_short_strings() -> void:
	assert_true(ManifestValue.is_sha256_hex("0123456789abcdef".repeat(4)))
	assert_true(ManifestValue.is_sha256_hex("ABCDEF0123456789".repeat(4)))
	assert_false(ManifestValue.is_sha256_hex("+" + "a".repeat(63)), "leading + refused")
	assert_false(ManifestValue.is_sha256_hex("-" + "a".repeat(63)), "leading - refused")
	assert_false(ManifestValue.is_sha256_hex("0x" + "a".repeat(62)), "0x prefix refused")
	assert_false(ManifestValue.is_sha256_hex("a".repeat(63)), "63 chars refused")
	assert_false(ManifestValue.is_sha256_hex("a".repeat(65)), "65 chars refused")
	assert_false(ManifestValue.is_sha256_hex("g".repeat(64)), "non-hex refused")
	assert_false(ManifestValue.is_sha256_hex(12345), "non-string refused")


func test_readers_reject_signed_sha256_digests() -> void:
	var signed := "-" + "0".repeat(63)
	var p_t := _write(func(m: Dictionary) -> void: m["terrain"]["sha256"] = signed)
	assert_null(TerrainGrid.from_manifest(p_t, WorldConfig.from_manifest(p_t)))
	assert_true(_drain_errors().size() > 0)

	var p_b := _write(func(m: Dictionary) -> void: m["buildings"]["chunks"][0]["sha256"] = signed)
	assert_null(BuildingChunks.from_manifest(p_b, WorldConfig.from_manifest(p_b)))
	assert_true(_drain_errors().size() > 0)

	var p_p := _write(func(m: Dictionary) -> void: m["photo"]["sha256"] = signed)
	assert_null(PhotoGrid.from_manifest(p_p, WorldConfig.from_manifest(p_p)))
	assert_true(_drain_errors().size() > 0)

	var p_s := _write(func(m: Dictionary) -> void: m["surfaces"]["sha256"] = signed)
	assert_null(SurfaceGrid.from_manifest(p_s, WorldConfig.from_manifest(p_s)))
	assert_true(_drain_errors().size() > 0)

	var p_sh := _write(func(m: Dictionary) -> void: m["shadows"]["sha256"] = signed)
	assert_null(CaptureShadowGrid.from_manifest(p_sh, WorldConfig.from_manifest(p_sh)))
	assert_true(_drain_errors().size() > 0)


func test_photo_grid_refuses_single_image_over_16384_texels() -> void:
	var path := _write(func(m: Dictionary) -> void: m["photo"]["columns"] = 16385)
	var world := WorldConfig.from_manifest(path)
	assert_null(PhotoGrid.from_manifest(path, world))
	var errs := _drain_errors()
	assert_true(errs.size() > 0 and errs[0].contains("16384"), "refuses >16384 texels")


func test_data_packs_packs_dir_matches_executable_dir() -> void:
	assert_eq(DATA_PACKS.packs_dir(), OS.get_executable_path().get_base_dir())


func test_building_walls_shader_and_material_are_pinned() -> void:
	var shader: Shader = load("res://shaders/building_walls.gdshader")
	assert_not_null(shader, "building_walls.gdshader loads")
	if shader != null:
		assert_string_contains(shader.code, "render_mode blend_mix, depth_draw_opaque, cull_back")
		assert_string_contains(shader.code, "uniform vec4 albedo_color : source_color")
		assert_string_contains(shader.code, "uniform float roughness = 0.9;")
		assert_string_contains(shader.code, "global uniform float night_factor;")
	var mat := load("res://materials/building_walls.tres") as ShaderMaterial
	assert_not_null(mat, "building_walls.tres is a ShaderMaterial")
	if mat != null:
		var albedo: Variant = mat.get_shader_parameter("albedo_color")
		assert_true(albedo is Color and (albedo as Color).a == 1.0, "opaque albedo_color")
		assert_almost_eq(float(mat.get_shader_parameter("roughness")), 0.9, 1e-6, "roughness 0.9")
	var global_nf: Variant = ProjectSettings.get_setting("shader_globals/night_factor")
	assert_true(global_nf is Dictionary, "night_factor declared under [shader_globals]")
	if global_nf is Dictionary:
		assert_eq((global_nf as Dictionary).get("type"), "float", "night_factor type float")
