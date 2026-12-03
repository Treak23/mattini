extends GutTest
## Pinning tests for brief M3-14: a refused or missing photo, surfaces, trees or roofs block
## opens the error panel naming what cannot be shown and how to fix it, and everything else
## is still shown; in an exported build every fix is the release folder.
##
## Pinned decisions (docs/SPEC.md §10, M3's game; Hard Rule 2; m3-design.md §10): each
## refusal is logged once, by its reader, and shown in UI/ErrorPanel: the first line names
## what cannot be shown ("the aerial photo", "the surfaces (roads, paths, water and rock)",
## "the trees", "the roof colours", after M2's "the terrain" and "the buildings"; two joined
## by "and", more as "A, B and C"); then the refusal; then the commands, in this order:
##   the photo: download photo, photo;
##   the surfaces: download tlm, surfaces;
##   the trees: download surface, download tlm, trees;
##   the roof colours: download photo, roofs.
## The rest is still shown: without the photo the terrain keeps M2's clay look and the trees
## their placeholder colour (no photo bound); without the surfaces the photo look stays,
## without its classes; without the trees there is no "Trees" node; without the roof colours
## the buildings keep M2's roofs. Without the buildings the roofs are not read, so the panel
## names the buildings only. A refused manifest shows nothing and names all six. In an
## exported build (OS.has_feature("template")) a player has no pipeline, so every fix line
## reads "To fix <it or what>, keep mattini.pck and the data packs mattini-*.pck beside the
## executable: download the release folder again and keep its files together." and no command
## is named; main.gd's static error_text(refusals, manifest path, exported) builds the
## panel's text, so both forms are read here headless (called at run time: a main.gd without
## it fails this test by name, not by a parse error).
##
## Since brief v0.4.0-08 (M4-10's replacement of M3-14's file, cut to the sky; only the refused
## manifest's test and this paragraph change): a refused manifest names all seven, M3's six and
## then "the sun's and the moon's course".
##
## Since brief v0.5.0-05 (M4-10 decisions 4 and 10, cut to the capture mask; the refused
## manifest's test, three new tests, two constants and this paragraph change): after the roof
## colours the main scene reads CaptureShadowGrid through the same catcher as the others, whether
## or not the terrain or the photo was read (one cause, one entry), and hands it to
## TerrainLoader.create as its fifth argument. Its name on the panel's first line, after the roof
## colours and before the sun's and the moon's course (its entry before the sky's when both are
## refused): "the photo's softened shadows"; its commands: download surface, shadows.
## With the mask, the terrain's photo shader holds CaptureShadowGrid's texture (64 x 96 cells in
## the complete world) and its rectangle, SHADOWS_RECT, computed by hand from complete_world.gd's
## SHADOWS_BOX, not the photo's. Without it the photo stays, unlifted (TerrainLoader's one texel
## of 0), and so does everything else. A refused manifest names all eight.
##
## Since brief v0.6.0-09 (M4-10 decisions 4 and 10, re-scoped by design §3; the refused
## manifest's test, five new tests (the fifth the release session's ruling of 2026-11-02), one
## constant and this paragraph change): after the capture
## mask the main scene reads SurroundingsGrid through the same catcher as the others, whatever
## else was read or refused (one cause, one entry), and builds it with SurroundingsLoader
## ("Surroundings"). Its name on the panel's first line, after the photo's softened shadows and
## before the sun's and the moon's course (its entry between theirs when all three are refused):
## "the far terrain"; its commands, in this order: download regio, download farphoto,
## surroundings, farcolour (every command that builds the block, as its reader names them). Without
## it there is no "Surroundings" and no swissaltiregio credit, and everything else is shown. A
## refused manifest names all nine.
##
## Does NOT prove: that anything renders or looks right (no GPU); that an exported build
## reaches the panel (tools/export.sh step 6 starts one with its packs, not without them); the
## lift's look (render_lift.gd checks where it lands, under Compatibility).

const CompleteWorld := preload("res://tests/complete_world.gd")
const MunicipalityWorld := preload("res://tests/test_municipality_integration.gd")
const MAIN_SCRIPT := "res://scripts/main.gd"
const SCRATCH_DIR := "user://test_main_scene_refusals"
const DEPRECATION := "instance_reset_physics_interpolation() is deprecated"
const CLAY_SHADER := "res://shaders/terrain_clay.gdshader"
const PHOTO_SHADER := "res://shaders/terrain_photo.gdshader"
## The complete world's capture mask, local x0, z0, width, depth: SHADOWS_BOX's north-west corner
## (E 2'601'019, N 1'200'004.5) through its world config (x = E - 2'600'000, z = 1'200'000 - N),
## 32 m by 48 m; and the photo's (PHOTO_BOX), which it must not be.
const SHADOWS_RECT := Vector4(1019.0, -4.5, 32.0, 48.0)
const PHOTO_RECT := Vector4(1017.0, 11.5, 16.0, 8.0)
const RUN := "uv run --project pipeline python -m mattini "
const FAR_COMMANDS := ["download regio", "download farphoto", "surroundings", "farcolour"]
const IN_ORDER := "To fix it, run these in the mattini folder, in this order:"
const EXPORTED := (
	"keep mattini.pck and the data packs mattini-*.pck beside the executable:"
	+ " download the release folder again and keep its files together."
)

var _cases := 0


func after_all() -> void:
	CompleteWorld.remove_tree(SCRATCH_DIR)


func _write(change: Callable) -> String:
	_cases += 1
	return CompleteWorld.write(SCRATCH_DIR.path_join("case_%d" % _cases), change)


func _main_with(manifest_path: String) -> Node3D:
	var main: Node3D = load("res://main.tscn").instantiate()
	main.manifest_path = manifest_path
	add_child_autofree(main)
	for error in get_errors():
		if error.contains_text(DEPRECATION):
			error.handled = true
	return main


func _message(main: Node3D) -> String:
	assert_true(main.get_node("UI/ErrorPanel").visible, "the error panel is open")
	return main.get_node("UI/ErrorPanel/Message").text


## The panel's lines for one refusal: its first line, then its fix, the commands in order.
func _assert_one_refusal(message: String, what: String, commands: Array) -> void:
	assert_true(
		message.begins_with("mattini cannot show %s.\n" % what), "the first line: %s" % what
	)
	var fix := "\n".join(commands.map(func(c: String) -> String: return "    " + RUN + c))
	assert_true(message.ends_with("\n%s\n%s" % [IN_ORDER, fix]), "the commands: %s" % [commands])


## main.gd's static error_text, called at run time.
func _error_text(refusals: Array, path: String, exported: bool) -> String:
	var script: GDScript = load(MAIN_SCRIPT)
	for method: Dictionary in script.get_script_method_list():
		if method["name"] == "error_text":
			return script.call("error_text", refusals, path, exported)
	fail_test("main.gd has no static error_text(refusals, manifest path, exported)")
	return ""


func _shader_path(terrain: Terrain3D) -> String:
	var shader: Shader = terrain.material.shader_override
	return "" if shader == null else shader.resource_path


func _params(terrain: Terrain3D) -> Dictionary:
	var params: Variant = terrain.material.get("_shader_parameters")
	return params if typeof(params) == TYPE_DICTIONARY else {}


func _bridge_photos(bridges: Node) -> Array:
	var photos := []
	for child in bridges.get_children():
		var instance := child as MeshInstance3D
		if instance == null:
			continue
		var material: Material = instance.material_override
		if material == null and instance.mesh != null and instance.mesh.get_surface_count() > 0:
			material = instance.get_active_material(0)
		if material is ShaderMaterial:
			photos.append(material.get_shader_parameter("photo"))
	return photos


func _has_albedo_vertex_colours(buildings: Node) -> bool:
	for child in buildings.get_children():
		var instance := child as MeshInstance3D
		for s in instance.mesh.get_surface_count():
			var material := instance.get_active_material(s) as StandardMaterial3D
			if material != null and material.vertex_color_use_as_albedo:
				return true
	return false


func test_without_the_photo_the_clay_look_and_concrete_bridges_stay() -> void:
	var path := _write(func(m: Dictionary) -> void: m["photo"] = null)
	var main := _main_with(path)
	_assert_one_refusal(_message(main), "the aerial photo", ["download photo", "photo"])
	assert_push_error("PhotoGrid: " + path, "PhotoGrid logs its refusal")
	assert_push_error_count(1, "once, and nothing else is refused")
	var terrain: Terrain3D = main.get_node_or_null("Terrain")
	assert_not_null(terrain, "the terrain stays")
	if terrain != null:
		assert_eq(_shader_path(terrain), CLAY_SHADER, "in M2's clay look")
	var bridges: Node3D = main.get_node_or_null("Bridges")
	assert_not_null(bridges, "the bridges stay")
	if bridges != null:
		var photos := _bridge_photos(bridges)
		assert_gt(photos.size(), 0, "a ShaderMaterial draws them")
		for photo: Variant in photos:
			assert_null(photo, "no photo bound: neutral concrete fallback")
	var buildings: Node3D = main.get_node_or_null("Buildings")
	assert_not_null(buildings, "the buildings stay")
	if buildings != null:
		assert_true(_has_albedo_vertex_colours(buildings), "with their roof colours")


func test_without_the_surfaces_the_photo_look_stays() -> void:
	var damaged := func(m: Dictionary) -> void: m["surfaces"]["sha256"] = "0".repeat(64)
	var path := _write(damaged)
	var main := _main_with(path)
	var what := "the surfaces (roads, paths, water and rock)"
	_assert_one_refusal(_message(main), what, ["download tlm", "surfaces"])
	assert_push_error("SurfaceGrid: " + path, "SurfaceGrid logs its refusal")
	assert_push_error_count(1, "once, and nothing else is refused")
	var terrain: Terrain3D = main.get_node_or_null("Terrain")
	assert_not_null(terrain, "the terrain stays")
	if terrain != null:
		assert_eq(_shader_path(terrain), PHOTO_SHADER, "in the photo look")
		assert_true(_params(terrain).get("photo") is Texture2D, "with the photo")
		assert_null(_params(terrain).get("surfaces"), "without the classes")
	assert_not_null(main.get_node_or_null("Bridges"), "the bridges stay")
	assert_not_null(main.get_node_or_null("Buildings"), "the buildings stay")


func test_without_the_bridges_the_rest_stays() -> void:
	var path := _write(func(m: Dictionary) -> void: m["bridges"] = null)
	var main := _main_with(path)
	var commands := ["download tlm", "bridges"]
	_assert_one_refusal(_message(main), "the bridges", commands)
	assert_push_error("BridgeChunks: " + path, "BridgeChunks logs its refusal")
	assert_push_error_count(1, "once, and nothing else is refused")
	assert_null(main.get_node_or_null("Bridges"), "no bridges")
	var terrain: Terrain3D = main.get_node_or_null("Terrain")
	assert_not_null(terrain, "the terrain stays")
	if terrain != null:
		assert_eq(_shader_path(terrain), PHOTO_SHADER, "in the photo look")
	assert_not_null(main.get_node_or_null("Buildings"), "the buildings stay")


func test_without_the_infrastructure_the_rest_stays() -> void:
	var path := _write(func(m: Dictionary) -> void: m["infrastructure"] = null)
	var main := _main_with(path)
	var commands := ["download tlm", "infrastructure"]
	_assert_one_refusal(_message(main), "the infrastructure", commands)
	assert_push_error("InfrastructureChunks: " + path, "InfrastructureChunks logs its refusal")
	assert_push_error_count(1, "once, and nothing else is refused")
	assert_null(main.get_node_or_null("Infrastructure"), "no infrastructure")
	assert_not_null(main.get_node_or_null("Terrain"), "the terrain stays")
	assert_not_null(main.get_node_or_null("Buildings"), "the buildings stay")
	assert_not_null(main.get_node_or_null("Bridges"), "the bridges stay")


func test_without_the_roof_colours_the_buildings_keep_m2_s_roofs() -> void:
	var path := _write(func(m: Dictionary) -> void: m["roofs"] = null)
	var main := _main_with(path)
	_assert_one_refusal(_message(main), "the roof colours", ["download photo", "roofs"])
	assert_push_error("BuildingRoofs: " + path, "BuildingRoofs logs its refusal")
	assert_push_error_count(1, "once, and nothing else is refused")
	var buildings: Node3D = main.get_node_or_null("Buildings")
	assert_not_null(buildings, "the buildings stay")
	if buildings != null:
		assert_false(_has_albedo_vertex_colours(buildings), "in M2's roofs, uncoloured")
	assert_not_null(main.get_node_or_null("Terrain"), "the terrain stays")
	assert_not_null(main.get_node_or_null("Bridges"), "the bridges stay")


func test_without_the_buildings_their_roofs_are_not_read() -> void:
	var path := _write(func(m: Dictionary) -> void: m["buildings"] = null)
	var main := _main_with(path)
	var message := _message(main)
	assert_true(message.begins_with("mattini cannot show the buildings.\n"), "the buildings only")
	assert_false(message.contains("roof colours"), "the roofs need the buildings: not refused")
	assert_push_error("BuildingChunks: " + path, "BuildingChunks logs its refusal")
	assert_push_error_count(1, "and BuildingRoofs logs nothing")
	assert_null(main.get_node_or_null("Buildings"), "no buildings")
	assert_not_null(main.get_node_or_null("Bridges"), "the bridges stay")


func test_the_mask_reaches_the_terrain() -> void:
	var path := _write(Callable())
	var main := _main_with(path)
	assert_false(main.get_node("UI/ErrorPanel").visible, "the complete world opens no panel")
	var terrain: Terrain3D = main.get_node_or_null("Terrain")
	assert_not_null(terrain, "the terrain")
	if terrain == null:
		return
	assert_eq(_shader_path(terrain), PHOTO_SHADER, "in the photo look")
	var params := _params(terrain)
	var mask: Variant = params.get("capture_shadow")
	assert_true(mask is Texture2D, "the terrain holds the capture mask")
	var world := WorldConfig.from_manifest(path)
	var grid := CaptureShadowGrid.from_manifest(path, world)
	assert_not_null(grid, "the complete world's mask is read")
	if mask is Texture2D and grid != null:
		assert_eq(mask.get_size(), Vector2(64, 96), "the mask's 64 x 96 cells")
		var image: Image = mask.get_image()
		image.clear_mipmaps()
		assert_eq(
			image.get_data(), grid.texture.get_image().get_data().slice(0, 64 * 96), "its texels"
		)
	assert_eq(params.get("capture_shadow_rect"), SHADOWS_RECT, "its own rectangle")
	assert_ne(params.get("capture_shadow_rect"), PHOTO_RECT, "not the photo's")
	assert_eq(params.get("photo_rect"), PHOTO_RECT, "and the photo's stays the photo's")


func test_without_the_mask_the_photo_stays_unlifted() -> void:
	var path := _write(func(m: Dictionary) -> void: m["shadows"]["sha256"] = "0".repeat(64))
	var main := _main_with(path)
	var message := _message(main)
	var what := "the photo's softened shadows"
	_assert_one_refusal(message, what, ["download surface", "shadows"])
	assert_string_contains(message, "\nCaptureShadowGrid: " + path, "the refusal itself")
	assert_push_error("CaptureShadowGrid: " + path, "CaptureShadowGrid logs its refusal")
	assert_push_error_count(1, "once, and nothing else is refused")
	var terrain: Terrain3D = main.get_node_or_null("Terrain")
	assert_not_null(terrain, "the terrain stays")
	if terrain != null:
		assert_eq(_shader_path(terrain), PHOTO_SHADER, "in the photo look")
		var params := _params(terrain)
		assert_true(params.get("photo") is Texture2D, "with the photo")
		var mask: Variant = params.get("capture_shadow")
		assert_true(mask is Texture2D, "a mask is still set (every sampler is)")
		if mask is Texture2D:
			assert_eq(mask.get_size(), Vector2(1, 1), "one texel of 0: nothing lifted")
	assert_not_null(main.get_node_or_null("Bridges"), "the bridges stay")
	assert_not_null(main.get_node_or_null("Buildings"), "the buildings stay")


func test_without_the_photo_the_mask_is_still_read_after_the_roof_colours() -> void:
	var path := _write(
		func(m: Dictionary) -> void:
			m["photo"] = null
			m["roofs"] = null
			m["shadows"]["sha256"] = "0".repeat(64)
	)
	var main := _main_with(path)
	var first := (
		"mattini cannot show the aerial photo, the roof colours and the photo's softened"
		+ " shadows.\n"
	)
	var message := _message(main)
	assert_true(message.begins_with(first), "one entry each, the mask's after the roofs'")
	var mask_fix := IN_ORDER.replace("fix it,", "fix the photo's softened shadows,")
	assert_true(
		message.ends_with("\n%s\n    %sdownload surface\n    %sshadows" % [mask_fix, RUN, RUN]),
		"the mask's commands, last"
	)
	assert_push_error("PhotoGrid: " + path, "PhotoGrid logs its refusal")
	assert_push_error("BuildingRoofs: " + path, "BuildingRoofs logs its refusal")
	assert_push_error("CaptureShadowGrid: " + path, "the mask is read without the photo")
	assert_push_error_count(3, "each once")
	var terrain: Terrain3D = main.get_node_or_null("Terrain")
	assert_not_null(terrain, "the terrain stays")
	if terrain != null:
		assert_eq(_shader_path(terrain), CLAY_SHADER, "in M2's clay look, which reads no mask")


func test_without_the_terrain_the_mask_is_still_read() -> void:
	# The mask is read whatever else was refused: a refused terrain hides no broken mask.
	var path := _write(
		func(m: Dictionary) -> void:
			m["terrain"] = null
			m["photo"] = null
			m["roofs"] = null
			m["shadows"]["sha256"] = "0".repeat(64)
	)
	var main := _main_with(path)
	var first := (
		"mattini cannot show the terrain, the aerial photo, the roof colours and the photo's"
		+ " softened shadows.\n"
	)
	var message := _message(main)
	assert_true(message.begins_with(first), "one entry each, the mask's last")
	var mask_fix := IN_ORDER.replace("fix it,", "fix the photo's softened shadows,")
	assert_true(
		message.ends_with("\n%s\n    %sdownload surface\n    %sshadows" % [mask_fix, RUN, RUN]),
		"the mask's commands, last"
	)
	assert_push_error("TerrainGrid: " + path, "TerrainGrid logs its refusal")
	assert_push_error("PhotoGrid: " + path, "PhotoGrid logs its refusal")
	assert_push_error("BuildingRoofs: " + path, "BuildingRoofs logs its refusal")
	assert_push_error("CaptureShadowGrid: " + path, "the mask is read without the terrain")
	assert_push_error_count(4, "each once")
	assert_null(main.get_node_or_null("Terrain"), "no terrain")
	assert_not_null(main.get_node_or_null("Buildings"), "the buildings stay")


func test_the_mask_s_entry_comes_before_the_sky_s() -> void:
	var path := _write(
		func(m: Dictionary) -> void:
			m["shadows"]["sha256"] = "0".repeat(64)
			m["sky"]["world_sha256"] = "0".repeat(64)
	)
	var main := _main_with(path)
	var message := _message(main)
	var first := (
		"mattini cannot show the photo's softened shadows and the sun's and the moon's"
		+ " course.\n"
	)
	assert_true(message.begins_with(first), "the mask named before the sky")
	var mask_fix := message.find("To fix the photo's softened shadows,")
	var sky_fix := message.find("To fix the sun's and the moon's course,")
	assert_true(mask_fix >= 0 and sky_fix > mask_fix, "the mask's entry, then the sky's")
	assert_push_error("CaptureShadowGrid: " + path, "CaptureShadowGrid logs its refusal")
	assert_push_error("SkySite: " + path, "SkySite logs its refusal")
	assert_push_error_count(2, "each once")


func test_without_the_far_terrain_everything_else_stays() -> void:
	var path := _write(func(m: Dictionary) -> void: m["surroundings"] = null)
	var main := _main_with(path)
	var message := _message(main)
	_assert_one_refusal(message, "the far terrain", FAR_COMMANDS)
	assert_string_contains(message, "\nSurroundingsGrid: " + path, "the refusal itself")
	assert_push_error("SurroundingsGrid: " + path, "SurroundingsGrid logs its refusal")
	assert_push_error_count(1, "once, and nothing else is refused")
	assert_null(main.get_node_or_null("Surroundings"), "no far terrain")
	for node in ["Terrain", "Bridges", "Buildings", "Alpine"]:
		assert_not_null(main.get_node_or_null(node), "%s stays" % node)
	var credits: String = main.get_node("UI/PauseMenu/Credits").text
	assert_string_contains(credits, "\nswissalti3d 2024, © swisstopo\n", "the terrain's still")


func test_a_damaged_far_colour_is_the_far_terrain_s_entry() -> void:
	var path := _write(
		func(m: Dictionary) -> void: m["surroundings"]["colour_sha256"] = "0".repeat(64)
	)
	var main := _main_with(path)
	var message := _message(main)
	_assert_one_refusal(message, "the far terrain", FAR_COMMANDS)
	assert_string_contains(message, "python -m mattini farcolour", "the reader names its step")
	assert_push_error("SurroundingsGrid: " + path, "SurroundingsGrid logs its refusal")
	assert_push_error_count(1, "once, and nothing else is refused")
	assert_null(main.get_node_or_null("Surroundings"), "no far terrain")
	assert_not_null(main.get_node_or_null("Terrain"), "the terrain stays")


func test_without_the_terrain_the_far_terrain_is_still_read() -> void:
	# The far terrain is read whatever else was refused: a refused terrain hides no broken far one.
	var path := _write(
		func(m: Dictionary) -> void:
			m["terrain"] = null
			m["photo"] = null
			m["roofs"] = null
			m["shadows"]["sha256"] = "0".repeat(64)
			m["surroundings"]["sha256"] = "0".repeat(64)
	)
	var main := _main_with(path)
	var first := (
		"mattini cannot show the terrain, the aerial photo, the roof colours, the photo's softened"
		+ " shadows and the far terrain.\n"
	)
	var message := _message(main)
	assert_true(message.begins_with(first), "one entry each, the far terrain's last")
	var far_fix := IN_ORDER.replace("fix it,", "fix the far terrain,")
	var commands := "\n".join(FAR_COMMANDS.map(func(c: String) -> String: return "    " + RUN + c))
	assert_true(message.ends_with("\n%s\n%s" % [far_fix, commands]), "its commands, last")
	assert_push_error("TerrainGrid: " + path, "TerrainGrid logs its refusal")
	assert_push_error("PhotoGrid: " + path, "PhotoGrid logs its refusal")
	assert_push_error("BuildingRoofs: " + path, "BuildingRoofs logs its refusal")
	assert_push_error("CaptureShadowGrid: " + path, "CaptureShadowGrid logs its refusal")
	assert_push_error("SurroundingsGrid: " + path, "the far terrain is read without the terrain")
	assert_push_error_count(5, "each once")
	assert_null(main.get_node_or_null("Terrain"), "no terrain")
	assert_null(main.get_node_or_null("Surroundings"), "no far terrain")
	assert_not_null(main.get_node_or_null("Buildings"), "the buildings stay")


func test_without_the_buildings_bridges_and_surfaces_the_far_terrain_is_still_read() -> void:
	# Whatever else was refused: the buildings (so the roofs are not read), the bridges and the
	# surfaces refused hide no broken far terrain.
	var path := _write(
		func(m: Dictionary) -> void:
			m["buildings"] = null
			m["bridges"] = null
			m["surfaces"] = null
			m["surroundings"]["sha256"] = "0".repeat(64)
	)
	var main := _main_with(path)
	var first := (
		"mattini cannot show the buildings, the bridges, the surfaces (roads, paths, water and"
		+ " rock) and the far terrain.\n"
	)
	var message := _message(main)
	assert_true(message.begins_with(first), "one entry each, the far terrain's last")
	assert_false(message.contains("roof colours"), "the roofs need the buildings: not read")
	var far_fix := IN_ORDER.replace("fix it,", "fix the far terrain,")
	var commands := "\n".join(FAR_COMMANDS.map(func(c: String) -> String: return "    " + RUN + c))
	assert_true(message.ends_with("\n%s\n%s" % [far_fix, commands]), "its commands, last")
	assert_push_error("BuildingChunks: " + path, "BuildingChunks logs its refusal")
	assert_push_error("BridgeChunks: " + path, "BridgeChunks logs its refusal")
	assert_push_error("SurfaceGrid: " + path, "SurfaceGrid logs its refusal")
	assert_push_error("SurroundingsGrid: " + path, "the far terrain is read without the buildings")
	assert_push_error_count(4, "each once")
	assert_null(main.get_node_or_null("Surroundings"), "no far terrain")
	assert_null(main.get_node_or_null("Buildings"), "no buildings")
	assert_not_null(main.get_node_or_null("Terrain"), "the terrain stays")


func test_the_far_terrain_s_entry_comes_after_the_mask_s_and_before_the_sky_s() -> void:
	var path := _write(
		func(m: Dictionary) -> void:
			m["shadows"]["sha256"] = "0".repeat(64)
			m["surroundings"]["sha256"] = "0".repeat(64)
			m["sky"]["world_sha256"] = "0".repeat(64)
	)
	var main := _main_with(path)
	var message := _message(main)
	var first := (
		"mattini cannot show the photo's softened shadows, the far terrain and the sun's and the"
		+ " moon's course.\n"
	)
	assert_true(message.begins_with(first), "the far terrain named between the mask and the sky")
	var mask_fix := message.find("To fix the photo's softened shadows,")
	var far_fix := message.find("To fix the far terrain,")
	var sky_fix := message.find("To fix the sun's and the moon's course,")
	assert_true(mask_fix >= 0 and far_fix > mask_fix, "the mask's entry, then the far terrain's")
	assert_true(sky_fix > far_fix, "then the sky's")
	assert_push_error("CaptureShadowGrid: " + path, "CaptureShadowGrid logs its refusal")
	assert_push_error("SurroundingsGrid: " + path, "SurroundingsGrid logs its refusal")
	assert_push_error("SkySite: " + path, "SkySite logs its refusal")
	assert_push_error_count(3, "each once")


func test_a_refused_manifest_names_all_ten() -> void:
	DirAccess.make_dir_recursive_absolute(SCRATCH_DIR)
	var path := SCRATCH_DIR.path_join("not_json.json")
	var file := FileAccess.open(path, FileAccess.WRITE)
	file.store_string("{ not json")
	file.close()
	var main := _main_with(path)
	var first := (
		"mattini cannot show the terrain, the buildings, the bridges, the infrastructure, the"
		+ " aerial photo, the surfaces (roads, paths, water and rock), the roof colours, the"
		+ " photo's softened shadows, the far terrain, the alpine terrain and the sun's and the"
		+ " moon's course.\n"
	)
	assert_true(_message(main).begins_with(first), "nothing is shown: all ten are named")
	assert_push_error("not valid JSON", "WorldConfig logs its refusal")
	assert_push_error_count(1, "once")


func test_in_an_exported_build_every_fix_is_the_release_folder() -> void:
	var path := "res://assets/generated/manifest.json"
	var photo := [
		"the aerial photo",
		PackedStringArray(["PhotoGrid: %s: the JPEG is missing" % path]),
		[RUN + "download photo", RUN + "photo"],
	]
	var bridges := [
		"the bridges",
		PackedStringArray(["BridgeChunks: %s: a chunk is missing" % path]),
		[RUN + "download tlm", RUN + "bridges"],
	]
	var roofs := ["the roof colours", PackedStringArray(), [RUN + "download photo", RUN + "roofs"]]
	var one := _error_text([photo], path, true)
	assert_eq(
		one,
		(
			"\n"
			. join(
				[
					"mattini cannot show the aerial photo.",
					"",
					"PhotoGrid: %s: the JPEG is missing" % path,
					"",
					"To fix it, " + EXPORTED,
				]
			)
		),
		"one refusal, exported: the release folder, no command"
	)
	var three := _error_text([photo, bridges, roofs], path, true)
	assert_true(
		three.begins_with(
			"mattini cannot show the aerial photo, the bridges and the roof colours.\n"
		),
		"three names: A, B and C"
	)
	for what: String in ["the aerial photo", "the bridges", "the roof colours"]:
		assert_string_contains(three, "\nTo fix %s, %s" % [what, EXPORTED], "%s, exported" % what)
	assert_false(three.contains("uv run"), "no pipeline command in an exported build")
	assert_false(three.contains("mattini folder"), "nor the source folder")
	var source := _error_text([photo], path, false)
	assert_true(
		source.ends_with("\n%s\n    %sdownload photo\n    %sphoto" % [IN_ORDER, RUN, RUN]),
		"in a source checkout, the commands"
	)
	assert_false(source.contains("release folder"), "and no release folder")


func test_municipality_sentinel_credit_fallback_and_no_spurious_alpine_refusal() -> void:
	_cases += 1
	var sub_dir := SCRATCH_DIR.path_join("case_%d" % _cases)
	var m_path := MunicipalityWorld._build_synthetic_municipality(sub_dir)
	var manifest := JSON.parse_string(FileAccess.get_file_as_string(m_path)) as Dictionary
	manifest["photo"]["source"]["sentinel2_l2a"] = {
		"attribution": MunicipalityWorld.SENTINEL_CREDIT,
		"collection": "sentinel-2-l2a",
		"edition": "2023-09",
	}
	manifest["photo"]["tiles"][1]["source"] = "sentinel2_l2a"
	manifest["surroundings"] = null
	MunicipalityWorld._write_bytes(
		m_path, (JSON.stringify(manifest, "  ", true) + "\n").to_utf8_buffer()
	)

	var main := _main_with(m_path)
	assert_push_error("SurroundingsGrid: " + m_path, "surroundings refusal logged")
	assert_push_error_count(1, "no spurious AlpineGrid refusal when surroundings fails")
	assert_null(main._far, "far is null when surroundings is refused")
	assert_null(main._alpine, "alpine stays null in municipality mode")
	var err_msg := _message(main)
	assert_false("alpine" in err_msg.to_lower(), "error panel omits spurious alpine refusal")
	var credits_text: String = main.get_node("UI/PauseMenu/Credits").text
	assert_true(
		MunicipalityWorld.SENTINEL_CREDIT in credits_text,
		"Sentinel-2 credit emitted from PhotoGrid even when SurroundingsGrid fails"
	)
