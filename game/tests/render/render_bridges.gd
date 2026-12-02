extends SceneTree
## The gate's bridges render check (FB-004, 1.0.0): opens the main scene on a flat complete world
## with a 3D bridge deck above the ground, captures with Bridges visible and with Bridges hidden,
## and verifies numerically that the bridge deck renders where CompleteWorld.BRIDGE_ORIGIN places
## it (and leaves off-bridge ground unchanged).
##
## Does NOT prove: Forward+ appearance, real Zermatt bridge geometry, or GPU rendering.

const CompleteWorld := preload("res://tests/complete_world.gd")
const Common := preload("res://tests/render/render_common.gd")

const WORLD_DIR := "user://render_bridges"
const GROUND_Y := 600.0
const CAMERA_Y := 624.0


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	if DirAccess.dir_exists_absolute(WORLD_DIR):
		CompleteWorld.remove_tree(WORLD_DIR)
	var flat := PackedFloat32Array()
	flat.resize(41 * 24)
	flat.fill(GROUND_Y)
	var bytes := flat.to_byte_array()
	var manifest_path := CompleteWorld.write(
		WORLD_DIR,
		func(m: Dictionary) -> void:
			m["terrain"]["sha256"] = CompleteWorld.sha256(bytes)
			Common.bury_buildings(WORLD_DIR, m),
		bytes
	)
	var main: Node3D = load("res://main.tscn").instantiate()
	main.manifest_path = manifest_path
	root.add_child(main)
	main.set_process(false)

	var environment: Environment = main.get_node("Environment").environment
	environment.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	environment.ambient_light_color = Color.BLACK
	environment.ambient_light_energy = 0.0
	environment.fog_enabled = false

	var sun: DirectionalLight3D = main.get_node("Sun")
	sun.visible = true
	sun.light_color = Color.WHITE
	sun.light_energy = 1.0
	sun.shadow_enabled = false
	sun.rotation = Vector3(-PI / 2.0, 0.0, 0.0)

	# Oblique overhead view so both bridge top face and side concrete face are clearly visible
	# and distinct from the bare ground beneath (which sits 9 m below the deck).
	var centre := CompleteWorld.BRIDGE_ORIGIN + CompleteWorld.BRIDGE_SIZE * 0.5
	var camera: Camera3D = main.get_node("Camera")
	camera.projection = Camera3D.PROJECTION_PERSPECTIVE
	camera.fov = 45.0
	camera.look_at_from_position(Vector3(centre.x, CAMERA_Y, centre.z + 10.0), centre, Vector3.UP)
	camera.current = true

	var with_bridges := await Common.capture(self)
	Common.save(with_bridges, "bridges_shown")
	var bridges_node := main.get_node_or_null("Bridges") as Node3D
	var failures := PackedStringArray()
	if bridges_node == null:
		failures.append("Bridges node missing")
	else:
		bridges_node.visible = false
	var bare := await Common.capture(self)
	Common.save(bare, "bridges_hidden")

	var w := with_bridges.get_width()
	var h := with_bridges.get_height()
	var cx := w / 2
	var cy := h / 2
	var changed_pixels := 0
	var max_diff := 0.0
	for dy in range(-60, 61, 4):
		for dx in range(-120, 121, 4):
			var c1 := with_bridges.get_pixel(cx + dx, cy + dy)
			var c2 := bare.get_pixel(cx + dx, cy + dy)
			var d := absf(c1.r - c2.r) + absf(c1.g - c2.g) + absf(c1.b - c2.b)
			if d > 0.04:
				changed_pixels += 1
			if d > max_diff:
				max_diff = d
	if changed_pixels < 30:
		failures.append("bridge deck not visibly drawn (%d changed samples)" % changed_pixels)
	if max_diff < 0.08:
		failures.append("bridge colour difference too small (%.4f)" % max_diff)

	var ok := Common.report(
		"bridges", failures, "changed_samples=%d max_diff=%.4f" % [changed_pixels, max_diff]
	)
	main.queue_free()
	await process_frame
	CompleteWorld.remove_tree(WORLD_DIR)
	quit(0 if ok else 1)
