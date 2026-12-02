extends GutTest
## Pinning tests for batch v0.7.0-02: 30 km directional shadows, gentler haze, and 15 km trees.

const EPS := 1e-5
const TREE_FIXTURE := "tests/shared/trees_fixture/generated/manifest.json"


func _turned_frame() -> Basis:
	var turn := Basis(Vector3(1.0, 2.0, 3.0).normalized(), 0.7)
	return Basis(turn * Vector3(1, 0, 0), turn * Vector3(0, 0, -1), turn * Vector3(0, 1, 0))


func _assert_shadow_settings(light: DirectionalLight3D, label: String) -> void:
	assert_almost_eq(
		light.directional_shadow_max_distance, 30000.0, 0.001, "%s max distance" % label
	)
	assert_eq(
		light.directional_shadow_mode,
		DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS,
		"%s 4-split" % label
	)
	assert_almost_eq(light.directional_shadow_split_1, 0.015, EPS, "%s split_1" % label)
	assert_almost_eq(light.directional_shadow_split_2, 0.06, EPS, "%s split_2" % label)
	assert_almost_eq(light.directional_shadow_split_3, 0.25, EPS, "%s split_3" % label)
	assert_true(light.directional_shadow_blend_splits, "%s blend_splits" % label)
	assert_almost_eq(light.directional_shadow_pancake_size, 20.0, EPS, "%s pancake_size" % label)
	assert_almost_eq(light.shadow_normal_bias, 0.75, EPS, "%s normal_bias" % label)
	assert_almost_eq(light.shadow_bias, 0.04, EPS, "%s bias" % label)


func test_project_settings_directional_shadow_atlas() -> void:
	assert_eq(
		ProjectSettings.get_setting("rendering/lights_and_shadows/directional_shadow/size"),
		8192,
		"8192 directional shadow atlas"
	)
	assert_eq(
		ProjectSettings.get_setting("rendering/lights_and_shadows/directional_shadow/16_bits"),
		false,
		"32-bit directional shadow depth"
	)


func test_main_scene_lights_default_to_30km_four_split_shadows() -> void:
	var packed: PackedScene = load("res://main.tscn")
	var state := packed.get_state()
	var lights := {}
	for idx in state.get_node_count():
		var name := String(state.get_node_name(idx))
		if name in ["Sun", "Moon"]:
			var props := {}
			for p in state.get_node_property_count(idx):
				props[String(state.get_node_property_name(idx, p))] = state.get_node_property_value(
					idx, p
				)
			lights[name] = props
	for name in ["Sun", "Moon"]:
		assert_true(lights.has(name), "main.tscn has %s" % name)
		var props: Dictionary = lights[name]
		assert_almost_eq(
			float(props.get("directional_shadow_max_distance", 0.0)),
			30000.0,
			0.001,
			"main.tscn %s max distance" % name
		)
		assert_eq(
			int(props.get("directional_shadow_mode", -1)),
			DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS,
			"main.tscn %s mode" % name
		)
		assert_almost_eq(
			float(props.get("directional_shadow_split_1", 0.0)),
			0.015,
			EPS,
			"main.tscn %s split_1" % name
		)
		assert_almost_eq(
			float(props.get("directional_shadow_split_2", 0.0)),
			0.06,
			EPS,
			"main.tscn %s split_2" % name
		)
		assert_almost_eq(
			float(props.get("directional_shadow_split_3", 0.0)),
			0.25,
			EPS,
			"main.tscn %s split_3" % name
		)
		assert_eq(
			props.get("directional_shadow_blend_splits", false),
			true,
			"main.tscn %s blend_splits" % name
		)
		assert_almost_eq(
			float(props.get("directional_shadow_pancake_size", -1.0)),
			20.0,
			EPS,
			"main.tscn %s pancake_size" % name
		)
		assert_almost_eq(
			float(props.get("shadow_normal_bias", -1.0)),
			0.75,
			EPS,
			"main.tscn %s normal_bias" % name
		)
		assert_almost_eq(
			float(props.get("shadow_bias", -1.0)), 0.04, EPS, "main.tscn %s bias" % name
		)


func test_sky_rig_configures_shadows_and_haze_density() -> void:
	var constants: Dictionary = load("res://scripts/sky/sky_rig.gd").get_script_constant_map()
	assert_almost_eq(float(constants.get("SHADOW_MAX_DISTANCE_M", 0.0)), 30000.0, 0.001)
	assert_almost_eq(float(constants.get("SHADOW_SPLIT_1", 0.0)), 0.015, EPS)
	assert_almost_eq(float(constants.get("SHADOW_SPLIT_2", 0.0)), 0.06, EPS)
	assert_almost_eq(float(constants.get("SHADOW_SPLIT_3", 0.0)), 0.25, EPS)
	assert_almost_eq(float(constants.get("SHADOW_NORMAL_BIAS", 0.0)), 0.75, EPS)
	assert_almost_eq(float(constants.get("SHADOW_BIAS", 0.0)), 0.04, EPS)
	assert_almost_eq(float(constants.get("SHADOW_PANCAKE_SIZE", 0.0)), 20.0, EPS)
	assert_almost_eq(float(constants.get("HAZE_DENSITY", 0.0)), 1.8e-5, 1e-9)

	var sun := DirectionalLight3D.new()
	var moon := DirectionalLight3D.new()
	for light: DirectionalLight3D in [sun, moon]:
		light.directional_shadow_max_distance = 100.0
		light.directional_shadow_mode = DirectionalLight3D.SHADOW_ORTHOGONAL
		light.directional_shadow_split_1 = 0.5
		light.directional_shadow_split_2 = 0.7
		light.directional_shadow_split_3 = 0.9
		light.directional_shadow_blend_splits = false
		light.directional_shadow_pancake_size = 0.0
		light.shadow_normal_bias = 2.0
		light.shadow_bias = 0.1
	var env := Environment.new()
	var frame := _turned_frame()
	var rig := SkyRig.create(sun, moon, env, frame, 46.02)
	_assert_shadow_settings(sun, "SkyRig sun")
	_assert_shadow_settings(moon, "SkyRig moon")
	assert_almost_eq(env.fog_density, 1.8e-5, 1e-9)
	# Sunrise/sunset calibration stays untouched.
	rig.apply(frame.y, frame.z, 0.5, 0.0)
	assert_eq(rig.sky_material.get_shader_parameter("twilight_colour"), Vector3(1.0, 0.55, 0.30))
	sun.free()
	moon.free()


func test_tree_loader_visibility_range_end_is_15km() -> void:
	var constants: Dictionary = load("res://scripts/trees/tree_loader.gd").get_script_constant_map()
	assert_almost_eq(float(constants.get("VISIBILITY_END_M", 0.0)), 15000.0, 0.001)
	var manifest := ProjectSettings.globalize_path("res://").path_join("..").path_join(TREE_FIXTURE)
	var chunks := TreeChunks.from_manifest(manifest, WorldConfig.from_manifest(manifest))
	var parent := Node3D.new()
	var trees := TreeLoader.create(chunks, parent)
	assert_gt(trees.get_child_count(), 0)
	for child in trees.get_children():
		var mmi := child as MultiMeshInstance3D
		assert_almost_eq(mmi.visibility_range_end, 15000.0, 0.001, "%s visibility" % mmi.name)
	parent.free()
