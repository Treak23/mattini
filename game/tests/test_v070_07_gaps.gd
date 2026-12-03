extends GutTest
## Gap tests for brief v0.7.0-07 (Lesson 51): closes V070-07-F1..F3, F1, F2, C-01, and prover
## vacuous gates M9..M17b without editing any of the 10 pinned test files or out-of-scope
## test_v060_12_gaps.gd:
## - Alpine heights (swissaltiregio) and colour (swissimage) credits without surroundings/photo
##   and with distinct editions/attributions (M9, M16c).
## - Overlapping finite _terrain > _alpine > _far priority in _ground_height and FreeFlyCamera
##   grounding, plus FreeFlyCamera floor wiring in _show_alpine when terrain and surroundings are
##   refused (M10, M11, M12).
## - _load_world() resets of _alpine and _alpine_note on a refused reload (M13 / V070-07-F3).
## - ErrorPanel refusal message text from AlpineGrid and exact runtime ALPINE_FIX command order
##   (M14, M15b, M15c).
## - _alpine_note share rounding, colour_source.edition wiring, and empty-note blank-line guard in
##   _credits_text (M16a, M16b).
## - Alpine node built once, visible, and moved before UI regardless of which other block was
##   refused (M17b, M17g).

const CompleteWorld := preload("res://tests/complete_world.gd")
const SCRATCH_DIR := "user://test_v070_07_gaps"
const DEPRECATION := "instance_reset_physics_interpolation() is deprecated"
const RUN := "uv run --project pipeline python -m mattini "
const STREAMS_NOTE := "Streams: drawn 2 m wide, an assumed width: swissTLM3D gives none."
const ALPINE_HEIGHTS_LINE := (
	"swissaltiregio 2026-06, © swisstopo" + " (synthetic test heights, not swissALTIRegio data)"
)
const ALPINE_COLOUR_LINE := (
	"swissimage 2023, © swisstopo" + " (synthetic test colours, not SWISSIMAGE data)"
)
const ALPINE_COLOUR_SIZE := Vector2i(150, 100)
const SURROUNDINGS_FIXTURE_HEIGHTS := (
	"tests/shared/surroundings_fixture/" + "generated/surroundings/fixture.f32"
)
const ALPINE_FIXTURE_HEIGHTS := "tests/shared/alpine_fixture/generated/alpine/fixture.f32"
const HEIGHT_TOLERANCE_M := 0.05
const BELOW_M := 50.0
const OTHER_BLOCKS := {
	"terrain": "TerrainGrid",
	"buildings": "BuildingChunks",
	"bridges": "BridgeChunks",
	"infrastructure": "InfrastructureChunks",
	"photo": "PhotoGrid",
	"surfaces": "SurfaceGrid",
	"roofs": "BuildingRoofs",
	"shadows": "CaptureShadowGrid",
	"surroundings": "SurroundingsGrid",
	"sky": "SkySite",
}


class LineCatcher:
	extends Logger

	var _lines := PackedStringArray()
	var _mutex := Mutex.new()

	func _log_message(message: String, error: bool) -> void:
		if error:
			return
		_mutex.lock()
		for line in message.strip_edges(false, true).split("\n"):
			_lines.append(line)
		_mutex.unlock()

	func lines() -> PackedStringArray:
		_mutex.lock()
		var copy := _lines.duplicate()
		_mutex.unlock()
		return copy


var _cases := 0


func after_all() -> void:
	CompleteWorld.remove_tree(SCRATCH_DIR)


func _open(change := Callable()) -> Dictionary:
	_cases += 1
	var dir := SCRATCH_DIR.path_join("case_%d" % _cases)
	var wrapped := Callable()
	if change.is_valid():
		wrapped = func(manifest: Dictionary) -> void: change.call(manifest, dir)
	var path := CompleteWorld.write(dir, wrapped)
	var catcher := LineCatcher.new()
	OS.add_logger(catcher)
	var main: Node3D = load("res://main.tscn").instantiate()
	main.manifest_path = path
	add_child_autofree(main)
	OS.remove_logger(catcher)
	for error in get_errors():
		if error.contains_text(DEPRECATION):
			error.handled = true
	main.set_process(false)
	var panel: Control = main.get_node("UI/ErrorPanel")
	return {
		"main": main,
		"camera": main.get_node("Camera"),
		"path": path,
		"lines": catcher.lines(),
		"credits": main.get_node("UI/PauseMenu/Credits").text,
		"message": main.get_node("UI/ErrorPanel/Message").text if panel.visible else "",
	}


func _open_m(change: Callable) -> Dictionary:
	return _open(func(manifest: Dictionary, _dir: String) -> void: change.call(manifest))


func _placeholders(credits: String) -> PackedStringArray:
	var heading := "\nPlaceholders\n"
	var start := credits.find(heading)
	var end := credits.find("\n\nSky\n", start)
	assert_true(start >= 0 and end > start, "the credits hold a Placeholders section before Sky")
	if start < 0 or end <= start:
		return PackedStringArray()
	var text := credits.substr(start + heading.length(), end - start - heading.length())
	return PackedStringArray(text.split("\n"))


func _build_notes() -> Array:
	return [
		BuildingLoader.WALLS_NOTE,
		BridgeLoader.BRIDGES_NOTE,
		InfrastructureLoader.INFRASTRUCTURE_NOTE,
		STREAMS_NOTE,
	]


func _far_note(share: String, edition: String) -> String:
	return (
		(
			"Far colour: %s of its pixels are a placeholder, not SWISSIMAGE data: where swisstopo"
			+ " has no %s image they are filled with the mean colour of the %s pixels at the same"
			+ " 100 m of altitude."
		)
		% [share, edition, edition]
	)


func _alpine_note(share: String, edition: String) -> String:
	return (
		(
			"Alpine colour: %s of its pixels are a placeholder, not SWISSIMAGE data: where swisstopo"
			+ " has no %s image they are filled with the mean colour of the %s pixels at the same"
			+ " 100 m of altitude."
		)
		% [share, edition, edition]
	)


func _startup_line() -> String:
	var version: String = ProjectSettings.get_setting("application/config/version")
	return (
		"mattini %s: alpine fixture loaded, 31 x 21 vertices at 100 m, colour 150 x 100 at 20 m"
		% version
	)


func _alpine_nodes(main: Node) -> Array[Node]:
	var found: Array[Node] = []
	for child in main.get_children():
		for part in child.get_children():
			var instance := part as MeshInstance3D
			if instance == null:
				continue
			var material := instance.get_active_material(0)
			var tex: Texture2D = null
			if material is ShaderMaterial:
				tex = (material as ShaderMaterial).get_shader_parameter("albedo_texture")
			elif material is StandardMaterial3D:
				tex = (material as StandardMaterial3D).albedo_texture
			if tex != null and tex.get_size() == Vector2(ALPINE_COLOUR_SIZE):
				found.append(child)
				break
	return found


func _finite_alpine_and_far_under_area(manifest: Dictionary, dir: String) -> void:
	var alpine_block: Dictionary = manifest["alpine"]
	var a_bytes := FileAccess.get_file_as_bytes(CompleteWorld.repo_file(ALPINE_FIXTURE_HEIGHTS))
	var a_heights := a_bytes.to_float32_array()
	var a_filled := 0
	for i in a_heights.size():
		if is_nan(a_heights[i]):
			a_heights[i] = 1400.0 + 0.5 * a_filled
			a_filled += 1
	assert_gt(a_filled, 0, "alpine fixture has NaNs inside ALPINE_CUT")
	var a_data := a_heights.to_byte_array()
	var a_file := FileAccess.open(dir.path_join(alpine_block["file"]), FileAccess.WRITE)
	a_file.store_buffer(a_data)
	a_file.close()
	alpine_block["sha256"] = CompleteWorld.sha256(a_data)
	alpine_block["cut_box"] = manifest["world"]["areas"]["fixture"].duplicate()

	var far_block: Dictionary = manifest["surroundings"]
	var f_bytes := FileAccess.get_file_as_bytes(
		CompleteWorld.repo_file(SURROUNDINGS_FIXTURE_HEIGHTS)
	)
	var f_heights := f_bytes.to_float32_array()
	var f_filled := 0
	for i in f_heights.size():
		if is_nan(f_heights[i]):
			f_heights[i] = 1800.0 + 10.0 * f_filled
			f_filled += 1
	assert_eq(f_filled, 6, "surroundings fixture has six NaNs inside SURROUNDINGS_CUT")
	var f_data := f_heights.to_byte_array()
	var f_file := FileAccess.open(dir.path_join(far_block["file"]), FileAccess.WRITE)
	f_file.store_buffer(f_data)
	f_file.close()
	far_block["sha256"] = CompleteWorld.sha256(f_data)
	far_block["cut_box"] = manifest["world"]["areas"]["fixture"].duplicate()


func _put(camera: FreeFlyCamera, x: float, y: float, z: float) -> float:
	camera.set_view(Vector3(x, y, z), 0.0, 0.0)
	return camera.position.y


func _refusing(block: String) -> Callable:
	return func(manifest: Dictionary) -> void:
		if block in ["buildings", "bridges", "photo", "surfaces", "roofs", "surroundings"]:
			manifest[block] = null
		else:
			manifest[block]["world_sha256"] = "0".repeat(64)


func test_alpine_credits_both_heights_and_colour_without_surroundings_or_photo() -> void:
	var refused := 0
	var only_alpine := _open_m(
		func(m: Dictionary) -> void:
			m["surroundings"] = null
			m["photo"] = null
	)
	assert_push_error("SurroundingsGrid: " + only_alpine["path"])
	assert_push_error("PhotoGrid: " + only_alpine["path"])
	refused += 2
	assert_push_error_count(refused, "surroundings and photo refused")
	var credits: String = only_alpine["credits"]
	assert_string_contains(credits, "\n" + ALPINE_HEIGHTS_LINE + "\n", "alpine heights credited")
	assert_string_contains(credits, "\n" + ALPINE_COLOUR_LINE + "\n", "alpine colour credited")
	assert_false(credits.contains("swissimage_far"), "dataset key never shown")

	var distinct_isolated := _open_m(
		func(m: Dictionary) -> void:
			m["surroundings"] = null
			m["photo"] = null
			m["alpine"]["source"]["edition"] = "2025-01"
			m["alpine"]["source"]["attribution"] = "© swisstopo (alpine heights test)"
			m["alpine"]["colour_source"]["edition"] = "2021"
			m["alpine"]["colour_source"]["attribution"] = "© swisstopo (alpine colour test)"
	)
	assert_push_error("SurroundingsGrid: " + distinct_isolated["path"])
	assert_push_error("PhotoGrid: " + distinct_isolated["path"])
	refused += 2
	assert_push_error_count(refused, "isolated distinct alpine editions")
	var d_credits: String = distinct_isolated["credits"]
	assert_string_contains(
		d_credits,
		"\nswissaltiregio 2025-01, © swisstopo (alpine heights test)\n",
		"distinct alpine heights credit"
	)
	assert_string_contains(
		d_credits,
		"\nswissimage 2021, © swisstopo (alpine colour test)\n",
		"distinct alpine colour credit"
	)

	var distinct_with_all := _open_m(
		func(m: Dictionary) -> void:
			m["alpine"]["source"]["edition"] = "2025-02"
			m["alpine"]["source"]["attribution"] = "© swisstopo (alpine alongside far)"
			m["alpine"]["colour_source"]["edition"] = "2019"
			m["alpine"]["colour_source"]["attribution"] = "© swisstopo (alpine colour alongside)"
	)
	assert_push_error_count(refused, "no refusals with distinct alpine alongside all blocks")
	var all_credits: String = distinct_with_all["credits"]
	assert_string_contains(
		all_credits, "\nswissaltiregio 2025-02, © swisstopo (alpine alongside far)\n"
	)
	assert_string_contains(
		all_credits, "\nswissimage 2019, © swisstopo (alpine colour alongside)\n"
	)

	var matching_photo := _open_m(
		func(m: Dictionary) -> void:
			m["surroundings"] = null
			m["alpine"]["colour_source"]["attribution"] = "© swisstopo"
	)
	assert_push_error("SurroundingsGrid: " + matching_photo["path"])
	refused += 1
	assert_push_error_count(refused, "surroundings refused, alpine shares photo credit")
	var mp_credits: String = matching_photo["credits"]
	assert_eq(mp_credits.count("\nswissimage 2023, © swisstopo\n"), 1, "deduped with photo")
	assert_false(mp_credits.contains(ALPINE_COLOUR_LINE), "no synthetic alpine colour line")

	var none := _open_m(
		func(m: Dictionary) -> void:
			m["surroundings"] = null
			m["photo"] = null
			m["roofs"] = null
			m["alpine"] = null
	)
	assert_push_error("PhotoGrid: " + none["path"])
	assert_push_error("BuildingRoofs: " + none["path"])
	assert_push_error("SurroundingsGrid: " + none["path"])
	assert_push_error("AlpineGrid: " + none["path"])
	refused += 4
	assert_push_error_count(refused, "all four absent")
	var n_credits: String = none["credits"]
	assert_false(n_credits.contains("swissaltiregio"), "no regio without surroundings or alpine")
	assert_false(
		n_credits.contains("swissimage"), "no swissimage without photo, roofs, far, or alpine"
	)


func test_ground_height_and_camera_floor_prefer_near_then_alpine_then_far_when_overlapping(
) -> void:
	var opened := _open(_finite_alpine_and_far_under_area)
	var main: Node3D = opened["main"]
	var camera: FreeFlyCamera = opened["camera"]
	assert_eq(opened["message"], "", "overlapping finite world loads cleanly")
	var terrain: Terrain3D = main.get("_terrain")
	var alpine: AlpineGrid = main.get("_alpine")
	var far: SurroundingsGrid = main.get("_far")
	assert_not_null(terrain, "terrain loaded")
	assert_not_null(alpine, "alpine loaded")
	assert_not_null(far, "far loaded")
	if terrain == null or alpine == null or far == null:
		return

	# Inside near terrain box: all 3 grids are finite and well separated; near must win.
	var near_x := 1025.0
	var near_z := 16.0
	var h_near: float = terrain.data.get_height(Vector3(near_x, 0.0, near_z))
	var h_alp_near: float = alpine.height_at(near_x, near_z)
	var h_far_near: float = far.height_at(near_x, near_z)
	assert_true(is_finite(h_near) and is_finite(h_alp_near) and is_finite(h_far_near))
	assert_gt(h_alp_near - h_near, 500.0, "alpine finite and well above near terrain")
	assert_gt(h_far_near - h_near, 900.0, "far finite and well above near terrain")
	assert_almost_eq(
		main._ground_height(near_x, near_z), h_near, 0.001, "near beats finite alpine and far"
	)
	var under_near := _put(camera, near_x, h_near - BELOW_M, near_z)
	assert_almost_eq(
		under_near, h_near + camera.clearance_m, HEIGHT_TOLERANCE_M, "camera rests on near floor"
	)

	# Outside near box, inside ALPINE_BOX with finite _far: _alpine must beat finite _far.
	for pt: Vector2 in [Vector2(1055.0, 16.0), Vector2(0.0, 0.0)]:
		assert_true(
			is_nan(terrain.data.get_height(Vector3(pt.x, 0.0, pt.y))),
			"%s is outside near terrain" % pt
		)
		var h_alp: float = alpine.height_at(pt.x, pt.y)
		var h_far: float = far.height_at(pt.x, pt.y)
		assert_true(is_finite(h_alp) and is_finite(h_far), "%s has both alpine and far finite" % pt)
		assert_gt(absf(h_far - h_alp), 100.0, "%s alpine and far heights differ" % pt)
		assert_almost_eq(
			main._ground_height(pt.x, pt.y), h_alp, 0.001, "%s alpine beats finite far" % pt
		)
		var lifted := _put(camera, pt.x, h_alp - BELOW_M, pt.y)
		assert_almost_eq(
			lifted,
			h_alp + camera.clearance_m,
			HEIGHT_TOLERANCE_M,
			"%s camera lifts to alpine floor" % pt
		)
		camera.set_view(Vector3(pt.x, h_alp + 10.0, pt.y), 0.0, 0.0)
		camera.fly(2.0, Vector3(0.0, -1.0, 0.0), false)
		assert_almost_eq(
			camera.position.y,
			h_alp + camera.clearance_m,
			HEIGHT_TOLERANCE_M,
			"%s camera stops at alpine floor" % pt
		)

	# Outside ALPINE_BOX, inside SURROUNDINGS_BOX: falls back to _far.
	assert_true(is_nan(alpine.height_at(-5000.0, 100.0)))
	var h_out: float = far.height_at(-5000.0, 100.0)
	assert_true(is_finite(h_out))
	assert_almost_eq(main._ground_height(-5000.0, 100.0), h_out, 0.001, "outside alpine uses far")


func test_with_terrain_and_surroundings_refused_alpine_still_sets_camera_floor() -> void:
	var refused := 0
	var opened := _open_m(
		func(m: Dictionary) -> void:
			m["terrain"] = null
			m["surroundings"] = null
	)
	assert_push_error("TerrainGrid: " + opened["path"])
	assert_push_error("SurroundingsGrid: " + opened["path"])
	refused += 2
	assert_push_error_count(refused, "terrain and surroundings refused")
	var main: Node3D = opened["main"]
	var camera: FreeFlyCamera = opened["camera"]
	assert_null(main.get("_terrain"), "no near terrain")
	assert_null(main.get("_far"), "no far terrain")
	var alpine: AlpineGrid = main.get("_alpine")
	assert_not_null(alpine, "alpine grid stays")
	assert_true(camera.height_at.is_valid(), "_show_alpine wires camera.height_at")
	if alpine == null:
		return

	for pt: Vector2 in [Vector2(0.0, 0.0), Vector2(2000.0, 1000.0)]:
		var h_alp: float = alpine.height_at(pt.x, pt.y)
		assert_true(is_finite(h_alp), "%s has finite alpine ground" % pt)
		var lifted := _put(camera, pt.x, h_alp - BELOW_M, pt.y)
		assert_almost_eq(
			lifted,
			h_alp + camera.clearance_m,
			HEIGHT_TOLERANCE_M,
			"%s lifted onto alpine floor" % pt
		)
		camera.set_view(Vector3(pt.x, h_alp + 10.0, pt.y), 0.0, 0.0)
		camera.fly(2.0, Vector3(0.0, -1.0, 0.0), false)
		assert_almost_eq(
			camera.position.y,
			h_alp + camera.clearance_m,
			HEIGHT_TOLERANCE_M,
			"%s stopped at alpine floor" % pt
		)

	for free_pt: Vector2 in [Vector2(1025.0, 16.0), Vector2(-5000.0, 100.0)]:
		assert_true(is_nan(main._ground_height(free_pt.x, free_pt.y)))
		assert_almost_eq(_put(camera, free_pt.x, -200.0, free_pt.y), -200.0, 0.001)

	var none := _open_m(
		func(m: Dictionary) -> void:
			m["terrain"] = null
			m["surroundings"] = null
			m["alpine"] = null
	)
	assert_push_error("TerrainGrid: " + none["path"])
	assert_push_error("SurroundingsGrid: " + none["path"])
	assert_push_error("AlpineGrid: " + none["path"])
	refused += 3
	assert_push_error_count(refused, "all three terrain layers refused")
	var none_cam: FreeFlyCamera = none["camera"]
	assert_almost_eq(_put(none_cam, 0.0, -200.0, 0.0), -200.0, 0.001, "free fly without any grid")


func test_a_refused_load_empties_alpine_and_its_colour_note() -> void:
	var opened := _open()
	var main: Node3D = opened["main"]
	assert_not_null(main.get("_alpine"), "before reload: _alpine is set")
	assert_false(String(main.get("_alpine_note")).is_empty(), "before reload: _alpine_note is set")

	var broken := SCRATCH_DIR.path_join("broken_reload.json")
	var file := FileAccess.open(broken, FileAccess.WRITE)
	file.store_string("{ not json")
	file.close()
	main.manifest_path = broken
	var credited: PackedStringArray = main._load_world()

	assert_push_error("not valid JSON", "WorldConfig logs the refused reload")
	assert_push_error_count(1, "once only")
	assert_true(credited.is_empty(), "nothing credited on refused reload")
	assert_null(main.get("_alpine"), "_alpine is reset to null on refused reload")
	assert_eq(main.get("_alpine_note"), "", "_alpine_note is reset to empty on refused reload")


func test_alpine_refusal_panel_carries_reader_message_and_exact_command_order() -> void:
	var refused := 0
	var expected_order := (
		"\n    %sdownload regio\n    %sdownload farphoto\n    %salpine" % [RUN, RUN, RUN]
	)
	var null_case := _open_m(func(m: Dictionary) -> void: m["alpine"] = null)
	assert_push_error("AlpineGrid: " + null_case["path"])
	refused += 1
	assert_push_error_count(refused)
	var null_msg: String = null_case["message"]
	assert_true(null_msg.begins_with("mattini cannot show the alpine terrain.\n"))
	var null_reader_at := null_msg.find("\nAlpineGrid: " + null_case["path"])
	var null_fix_at := null_msg.find("\nTo fix it, run these in the mattini folder, in this order:")
	assert_gt(null_reader_at, 0, "null alpine panel carries AlpineGrid refusal text")
	assert_gt(null_fix_at, null_reader_at, "reader text precedes fix header")
	assert_true(
		null_msg.ends_with(
			"\nTo fix it, run these in the mattini folder, in this order:" + expected_order
		),
		"exact ALPINE_FIX order on null alpine"
	)

	var damaged := _open_m(
		func(m: Dictionary) -> void: m["alpine"]["colour_sha256"] = "0".repeat(64)
	)
	assert_push_error("AlpineGrid: " + damaged["path"])
	refused += 1
	assert_push_error_count(refused)
	var dmg_msg: String = damaged["message"]
	assert_gt(
		dmg_msg.find("\nAlpineGrid: " + damaged["path"]), 0, "damaged panel carries reader text"
	)
	assert_string_contains(dmg_msg, "python -m mattini alpine")
	assert_true(
		dmg_msg.ends_with(
			"\nTo fix it, run these in the mattini folder, in this order:" + expected_order
		),
		"exact ALPINE_FIX order on damaged alpine"
	)

	var multi := _open_m(
		func(m: Dictionary) -> void:
			m["surroundings"]["sha256"] = "0".repeat(64)
			m["alpine"]["colour_sha256"] = "0".repeat(64)
			m["sky"]["world_sha256"] = "0".repeat(64)
	)
	var m_path: String = multi["path"]
	assert_push_error("SurroundingsGrid: " + m_path)
	assert_push_error("AlpineGrid: " + m_path)
	assert_push_error("SkySite: " + m_path)
	refused += 3
	assert_push_error_count(refused)
	var m_msg: String = multi["message"]
	var far_err := m_msg.find("\nSurroundingsGrid: " + m_path)
	var alp_err := m_msg.find("\nAlpineGrid: " + m_path)
	var sky_err := m_msg.find("\nSkySite: " + m_path)
	assert_true(far_err > 0 and alp_err > far_err and sky_err > alp_err, "reader texts in order")
	var alp_fix := m_msg.find(
		(
			"\nTo fix the alpine terrain, run these in the mattini folder, in this order:"
			+ expected_order
			+ "\n"
		)
	)
	assert_true(alp_fix > alp_err and alp_fix < sky_err, "alpine fix block before sky refusal")


func test_alpine_note_uses_block_share_and_colour_edition_and_omits_blank_line_when_empty() -> void:
	var cases := [
		[0.5, "about 50 %", "2023"],
		[0.32447397563676633, "about 32 %", "2023"],
		[0.3251, "about 33 %", "2023"],
		[0.8, "about 80 %", "2020"],
		[0.0099, "less than 1 %", "2021"],
		[0.01, "about 1 %", "2021"],
		[0.0149, "about 1 %", "2021"],
		[0.0151, "about 2 %", "2021"],
		[1.0, "about 100 %", "2024"],
	]
	for one: Array in cases:
		var fraction: float = one[0]
		var share: String = one[1]
		var edition: String = one[2]
		var opened := _open_m(
			func(m: Dictionary) -> void:
				m["alpine"]["filled_fraction"] = fraction
				m["alpine"]["colour_source"]["edition"] = edition
		)
		var credits: String = opened["credits"]
		var expected := (
			_build_notes() + [_far_note("about 20 %", "2023"), _alpine_note(share, edition)]
		)
		assert_eq(
			_placeholders(credits),
			PackedStringArray(expected),
			"fraction %s edition %s" % [fraction, edition]
		)
		assert_false(
			_placeholders(credits)[-1].contains("2026"),
			"alpine note uses colour edition, never heights edition 2026"
		)
		assert_string_contains(
			credits,
			"\nswissimage %s, © swisstopo (synthetic test colours, not SWISSIMAGE data)\n" % edition
		)

	var zero_alpine := _open_m(func(m: Dictionary) -> void: m["alpine"]["filled_fraction"] = 0.0)
	assert_eq(
		_placeholders(zero_alpine["credits"]),
		PackedStringArray(_build_notes() + [_far_note("about 20 %", "2023")]),
		"zero filled_fraction leaves no alpine note and no blank line before Sky"
	)

	var zero_both := _open_m(
		func(m: Dictionary) -> void:
			m["surroundings"]["filled_fraction"] = 0.0
			m["alpine"]["filled_fraction"] = 0.0
	)
	assert_eq(
		_placeholders(zero_both["credits"]),
		PackedStringArray(_build_notes()),
		"zero on both rings leaves only the three build notes"
	)

	var refused := 0
	var absent := _open_m(func(m: Dictionary) -> void: m["alpine"] = null)
	assert_push_error("AlpineGrid: " + absent["path"])
	refused += 1
	assert_push_error_count(refused)
	assert_eq(
		_placeholders(absent["credits"]),
		PackedStringArray(_build_notes() + [_far_note("about 20 %", "2023")]),
		"null alpine leaves no blank line before Sky"
	)

	var bad_colour := _open_m(
		func(m: Dictionary) -> void: m["alpine"]["colour_sha256"] = "0".repeat(64)
	)
	assert_push_error("AlpineGrid: " + bad_colour["path"])
	refused += 1
	assert_push_error_count(refused)
	assert_eq(
		_placeholders(bad_colour["credits"]),
		PackedStringArray(_build_notes() + [_far_note("about 20 %", "2023")]),
		"damaged alpine colour leaves no blank line before Sky"
	)


func test_alpine_is_built_once_visible_and_ordered_before_ui() -> void:
	var main: Node3D = _open()["main"]
	var nodes := _alpine_nodes(main)
	assert_eq(nodes.size(), 1, "one alpine ring: built once")
	var alpine_node := main.get_node_or_null("Alpine") as Node3D
	assert_not_null(alpine_node, "named Alpine")
	if alpine_node == null:
		return
	var ui := main.get_node("UI")
	var far := main.get_node("Surroundings")
	assert_lt(alpine_node.get_index(), ui.get_index(), "Alpine moved before UI")
	assert_lt(far.get_index(), alpine_node.get_index(), "Alpine placed after Surroundings")
	assert_true(alpine_node.visible, "Alpine is visible")
	assert_true(alpine_node.is_visible_in_tree(), "Alpine is visible in tree")
	var parts := 0
	for part in alpine_node.get_children():
		var instance := part as MeshInstance3D
		assert_not_null(instance, "%s is a MeshInstance3D" % part.name)
		if instance != null:
			parts += 1
			assert_true(instance.visible, "%s is visible" % part.name)
			assert_true(instance.is_visible_in_tree(), "%s is visible in tree" % part.name)
	assert_gt(parts, 1, "Chunk and Skirt present")


func test_alpine_is_shown_whichever_other_block_was_refused() -> void:
	var version: String = ProjectSettings.get_setting("application/config/version")
	var refused := 0
	for block: String in OTHER_BLOCKS:
		var opened := _open_m(_refusing(block))
		var path: String = opened["path"]
		assert_push_error(OTHER_BLOCKS[block] + ": " + path, "%s logs its refusal" % block)
		refused += 1
		assert_push_error_count(refused, "%s: once, and nothing else refused" % block)
		var main: Node3D = opened["main"]
		var nodes := _alpine_nodes(main)
		assert_eq(nodes.size(), 1, "%s refused: Alpine built once" % block)
		for node in nodes:
			assert_true((node as Node3D).is_visible_in_tree(), "%s refused: Alpine drawn" % block)
			assert_lt(
				node.get_index(),
				main.get_node("UI").get_index(),
				"%s refused: Alpine before UI" % block
			)
		var startup := PackedStringArray()
		for line: String in opened["lines"]:
			if line.begins_with("mattini %s: " % version):
				startup.append(line)
		assert_eq(
			startup[startup.size() - 1], _startup_line(), "%s refused: alpine line last" % block
		)
		var credits: String = opened["credits"]
		assert_string_contains(
			credits,
			"\n" + ALPINE_HEIGHTS_LINE + "\n",
			"%s refused: alpine heights credited" % block
		)
		assert_string_contains(
			credits, "\n" + ALPINE_COLOUR_LINE + "\n", "%s refused: alpine colour credited" % block
		)
		var notes := _placeholders(credits)
		assert_eq(
			notes[notes.size() - 1],
			_alpine_note("about 50 %", "2023"),
			"%s refused: alpine note last" % block
		)
		var message: String = opened["message"]
		assert_ne(message, "", "%s refused: ErrorPanel open" % block)
		assert_false(message.contains("alpine terrain"), "%s refused: alpine not refused" % block)
