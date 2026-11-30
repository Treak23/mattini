extends GutTest
## Pinning tests for brief v0.7.0-07: main.gd wires AlpineGrid, SurroundingsLoader.create_alpine,
## SurroundingsLoader.create(far, self, alpine), _ground_height priority
## (TerrainLoader -> AlpineGrid -> SurroundingsGrid), the alpine startup line, ALPINE_WHAT /
## ALPINE_FIX refusals, credits, and _alpine_note when filled_fraction > 0.

const CompleteWorld := preload("res://tests/complete_world.gd")
const SCRATCH_DIR := "user://test_v070_07_alpine_in_scene"
const DEPRECATION := "instance_reset_physics_interpolation() is deprecated"
const SHADER_PATH := "res://shaders/surroundings.gdshader"
const RUN := "uv run --project pipeline python -m mattini "
const ALPINE_COMMANDS := ["download regio", "download farphoto", "alpine"]

var _cases := 0


func after_all() -> void:
	CompleteWorld.remove_tree(SCRATCH_DIR)


func _write(change := Callable()) -> String:
	_cases += 1
	return CompleteWorld.write(SCRATCH_DIR.path_join("case_%d" % _cases), change)


func _main_with(manifest_path: String) -> Node3D:
	var main: Node3D = load("res://main.tscn").instantiate()
	main.manifest_path = manifest_path
	add_child_autofree(main)
	for error in get_errors():
		if error.contains_text(DEPRECATION):
			error.handled = true
	main.set_process(false)
	return main


func test_main_builds_alpine_ring_and_shades_surroundings_with_it() -> void:
	var main := _main_with(_write())
	assert_false(main.get_node("UI/ErrorPanel").visible, "no error panel on complete world")
	var alpine_node := main.get_node_or_null("Alpine") as Node3D
	assert_not_null(alpine_node, "Alpine node is built")
	if alpine_node == null:
		return
	assert_eq(alpine_node.global_transform, Transform3D.IDENTITY)
	var chunk := alpine_node.get_node_or_null("Chunk_0_0") as MeshInstance3D
	assert_not_null(chunk, "Alpine builds Chunk_0_0")
	var mat := chunk.get_active_material(0) as ShaderMaterial
	assert_not_null(mat, "Alpine uses ShaderMaterial")
	assert_eq(mat.shader.resource_path, SHADER_PATH)

	var far := main.get_node_or_null("Surroundings") as Node3D
	assert_not_null(far, "Surroundings node is built")
	var far_chunk := far.get_node_or_null("Chunk_0_0") as MeshInstance3D
	var far_mat := far_chunk.get_active_material(0) as ShaderMaterial
	assert_not_null(far_mat, "Surroundings uses ShaderMaterial when alpine is loaded")
	assert_eq(far_mat.shader.resource_path, SHADER_PATH)


func test_ground_height_prefers_near_then_alpine_then_surroundings() -> void:
	var path := _write()
	var main := _main_with(path)
	# Inside near terrain box (1025, 16) -> finite Terrain3D height
	var h_near: float = main._ground_height(1025.0, 16.0)
	assert_between(h_near, 590.0, 620.0, "near terrain height")
	# Inside ALPINE_BOX (2599500..2602500 -> x -500..2500; N 1198500..1200500 -> z -500..1500),
	# outside ALPINE_CUT (2600500..2601500 -> x 500..1500; N 1199500..1200500 -> z -500..500):
	var h_alp: float = main._ground_height(0.0, 0.0)
	assert_false(is_nan(h_alp), "inside alpine outside cut is finite")
	assert_true(is_nan(main._far.height_at(0.0, 0.0)), "far is NaN inside SURROUNDINGS_CUT")
	# Outside SURROUNDINGS_CUT / ALPINE_BOX (-5000, 100) -> far surroundings height
	var h_far: float = main._ground_height(-5000.0, 100.0)
	assert_eq(h_far, main._far.height_at(-5000.0, 100.0), "outside alpine falls back to far")


func test_refused_alpine_opens_panel_and_keeps_surroundings_with_standard_material() -> void:
	var path := _write(func(m: Dictionary) -> void: m["alpine"] = null)
	var main := _main_with(path)
	assert_push_error("AlpineGrid: " + path, "AlpineGrid logs its refusal")
	assert_push_error_count(1, "once only")
	assert_null(main.get_node_or_null("Alpine"), "no Alpine node when refused")
	var far := main.get_node_or_null("Surroundings") as Node3D
	assert_not_null(far, "Surroundings stays when alpine is refused")
	var far_chunk := far.get_node_or_null("Chunk_0_0") as MeshInstance3D
	assert_true(
		far_chunk.get_active_material(0) is StandardMaterial3D,
		"Surroundings falls back to StandardMaterial3D without alpine"
	)
	assert_true(main.get_node("UI/ErrorPanel").visible, "error panel opens")
	var msg: String = main.get_node("UI/ErrorPanel/Message").text
	assert_true(msg.begins_with("mattini cannot show the alpine terrain.\n"), msg)
	for cmd in ALPINE_COMMANDS:
		assert_string_contains(msg, "    " + RUN + cmd)


func test_alpine_entry_orders_after_surroundings_and_before_sky() -> void:
	var path := _write(
		func(m: Dictionary) -> void:
			m["surroundings"]["sha256"] = "0".repeat(64)
			m["alpine"]["sha256"] = "0".repeat(64)
			m["sky"]["world_sha256"] = "0".repeat(64)
	)
	var main := _main_with(path)
	assert_push_error("SurroundingsGrid: " + path)
	assert_push_error("AlpineGrid: " + path)
	assert_push_error("SkySite: " + path)
	assert_push_error_count(3)
	var msg: String = main.get_node("UI/ErrorPanel/Message").text
	assert_true(
		(
			msg
			. begins_with(
				"mattini cannot show the far terrain, the alpine terrain and the sun's and the moon's course.\n"
			)
		),
		msg
	)
	var far_at := msg.find("To fix the far terrain,")
	var alp_at := msg.find("To fix the alpine terrain,")
	var sky_at := msg.find("To fix the sun's and the moon's course,")
	assert_true(far_at >= 0 and alp_at > far_at and sky_at > alp_at, "far -> alpine -> sky")


func test_alpine_note_appears_only_when_filled_fraction_positive() -> void:
	var none_path := _write(func(m: Dictionary) -> void: m["alpine"]["filled_fraction"] = 0.0)
	var none_credits: String = _main_with(none_path).get_node("UI/PauseMenu/Credits").text
	assert_false(none_credits.contains("Alpine colour:"), "no note when filled_fraction == 0")
	var some_credits: String = _main_with(_write()).get_node("UI/PauseMenu/Credits").text
	assert_string_contains(
		some_credits, "Alpine colour: about 50 % of its pixels are a placeholder"
	)
	assert_string_contains(
		some_credits,
		"\nswissimage 2023, © swisstopo (synthetic test colours, not SWISSIMAGE data)\n"
	)
	var neither := _write(
		func(m: Dictionary) -> void:
			m["surroundings"] = null
			m["alpine"] = null
	)
	var neither_main := _main_with(neither)
	assert_push_error("SurroundingsGrid: " + neither)
	assert_push_error("AlpineGrid: " + neither)
	assert_push_error_count(2)
	var neither_credits: String = neither_main.get_node("UI/PauseMenu/Credits").text
	assert_false(neither_credits.contains("swissaltiregio"), "without both rings, no regio credit")
