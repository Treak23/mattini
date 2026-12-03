extends SceneTree
## Render verification for InfrastructureChunks, InfrastructureLoader, infrastructure.gdshader,
## and LandmarkLabels (1.1.0).
##
## Renders four side-by-side infrastructure prisms representing the four material kinds:
##   0: concrete/mineral (matte day)
##   1: steel (metallic day)
##   2: amber beacon (dark by day, bright emission at night_factor = 1.0)
##   3: green heliport beacon (dark by day, bright emission at night_factor = 1.0)
## Verifies daytime albedo rendering, daytime -> nighttime beacon emission switch, node hiding,
## and LandmarkLabels overlay rendering when toggled on.

const CompleteWorld := preload("res://tests/complete_world.gd")
const Common := preload("res://tests/render/render_common.gd")

const WORLD_DIR := "user://render_infrastructure"
const INFRA_FILE := "infrastructure/2601-1199.bin"


func _initialize() -> void:
	_run.call_deferred()


func _append_prism(
	vertices: Array, indices: Array, origin: Vector3, size: Vector3, rgba: Array
) -> void:
	var base := vertices.size()
	var corners := [
		origin,
		origin + Vector3(size.x, 0, 0),
		origin + Vector3(size.x, 0, size.z),
		origin + Vector3(0, 0, size.z),
		origin + Vector3(0, size.y, 0),
		origin + Vector3(size.x, size.y, 0),
		origin + Vector3(size.x, size.y, size.z),
		origin + Vector3(0, size.y, size.z),
	]
	for corner: Vector3 in corners:
		vertices.append({"pos": corner, "rgba": rgba})
	var tris := [
		[0, 1, 2],
		[0, 2, 3],
		[4, 7, 6],
		[4, 6, 5],
		[0, 4, 5],
		[0, 5, 1],
		[3, 2, 6],
		[3, 6, 7],
		[0, 3, 7],
		[0, 7, 4],
		[1, 5, 6],
		[1, 6, 2],
	]
	for t: Array in tris:
		indices.append([base + t[0], base + t[1], base + t[2]])


func _encode_chunk(vertices: Array, indices: Array) -> PackedByteArray:
	var data := PackedByteArray()
	data.resize(16 * vertices.size() + 12 * indices.size())
	var at := 0
	for v: Dictionary in vertices:
		var p: Vector3 = v["pos"]
		for axis in 3:
			data.encode_float(at, p[axis])
			at += 4
		var rgba: Array = v["rgba"]
		for ch in 4:
			data[at + ch] = rgba[ch]
		at += 4
	for tri: Array in indices:
		for idx: int in tri:
			data.encode_u32(at, idx)
			at += 4
	return data


func _write_world() -> String:
	if DirAccess.dir_exists_absolute(WORLD_DIR):
		CompleteWorld.remove_tree(WORLD_DIR)
	var vertices := []
	var indices := []
	_append_prism(
		vertices, indices, Vector3(-6.0, 0.0, -1.0), Vector3(2.0, 2.0, 2.0), [210, 195, 180, 0]
	)
	_append_prism(
		vertices, indices, Vector3(-2.5, 0.0, -1.0), Vector3(2.0, 2.0, 2.0), [170, 185, 200, 1]
	)
	_append_prism(
		vertices, indices, Vector3(0.5, 0.0, -1.0), Vector3(2.0, 2.0, 2.0), [255, 175, 45, 2]
	)
	_append_prism(
		vertices, indices, Vector3(4.0, 0.0, -1.0), Vector3(2.0, 2.0, 2.0), [40, 255, 90, 3]
	)
	var chunk := _encode_chunk(vertices, indices)

	return CompleteWorld.write(
		WORLD_DIR,
		func(m: Dictionary) -> void:
			DirAccess.make_dir_recursive_absolute(WORLD_DIR.path_join("infrastructure"))
			var f := FileAccess.open(WORLD_DIR.path_join(INFRA_FILE), FileAccess.WRITE)
			f.store_buffer(chunk)
			f.close()
			m["infrastructure"] = {
				"area": "fixture",
				"chunks":
				[
					{
						"file": INFRA_FILE,
						"sha256": CompleteWorld.sha256(chunk),
						"tile": CompleteWorld.TILE,
						"triangles": indices.size(),
						"vertices": vertices.size(),
					}
				],
				"counts":
				{
					"barriers": 0,
					"cableways": 0,
					"crosses": 0,
					"dams": 0,
					"galleries": 0,
					"heliports": 1,
					"platforms": 1,
					"power_lines": 0,
					"railways": 0,
					"stations": 1,
				},
				"format": InfrastructureChunks.FORMAT,
				"landmarks":
				[
					{
						"elevation_m": 1609,
						"kind": "station",
						"local": [-5.0, 2.2, -0.6],
						"name": "Zermatt",
					},
					{
						"elevation_m": 1612,
						"kind": "heliport",
						"local": [5.0, 2.2, -0.6],
						"name": "Air Zermatt",
					},
				],
				"lv95_box": m["terrain"]["lv95_box"].duplicate(),
				"source":
				{
					"attribution": "© swisstopo",
					"collection": "ch.swisstopo.swisstlm3d",
					"dataset": "swisstlm3d",
					"edition": "2026-02",
					"file": "swisstlm3d_2026-02_2056_5728.gdb.zip",
					"sha256": "0".repeat(64),
				},
				"world_sha256": m["world_sha256"],
			},
	)


func _sample_box(img: Image, cam: Camera3D, pos: Vector3) -> Color:
	var px := cam.unproject_position(pos)
	var x := clampi(roundi(px.x), 0, img.get_width() - 1)
	var y := clampi(roundi(px.y), 0, img.get_height() - 1)
	return img.get_pixel(x, y)


func _run() -> void:
	var failures := PackedStringArray()
	var manifest_path := _write_world()
	var world := WorldConfig.from_manifest(manifest_path)
	var chunks := InfrastructureChunks.from_manifest(manifest_path, world)
	if chunks == null:
		failures.append("InfrastructureChunks failed to load")
		Common.report("infrastructure", failures, "no chunks")
		CompleteWorld.remove_tree(WORLD_DIR)
		quit(1)
		return

	var scene := Node3D.new()
	root.add_child(scene)

	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color.BLACK
	env.ambient_light_source = Environment.AMBIENT_SOURCE_COLOR
	env.ambient_light_color = Color.BLACK
	env.ambient_light_energy = 0.0
	var we := WorldEnvironment.new()
	we.environment = env
	scene.add_child(we)

	var sun := DirectionalLight3D.new()
	sun.light_color = Color.WHITE
	sun.light_energy = 1.0
	sun.shadow_enabled = false
	sun.rotation = Vector3(-PI / 2.0, 0.0, 0.0)
	scene.add_child(sun)

	var cam := Camera3D.new()
	cam.projection = Camera3D.PROJECTION_PERSPECTIVE
	cam.fov = 45.0
	scene.add_child(cam)
	cam.look_at_from_position(Vector3(0.0, 14.0, 6.0), Vector3(0.0, 1.0, 0.0), Vector3.UP)
	cam.current = true

	var infra := InfrastructureLoader.create(chunks, scene)
	var ui := CanvasLayer.new()
	scene.add_child(ui)
	var labels := LandmarkLabels.new()
	labels.landmarks = chunks.landmarks
	ui.add_child(labels)

	# Day render: night_factor = 0.0, labels hidden.
	RenderingServer.global_shader_parameter_set("night_factor", 0.0)
	var day_img := await Common.capture(self)
	Common.save(day_img, "infra_day")

	var day_concrete := _sample_box(day_img, cam, Vector3(-5.0, 2.0, 0.4))
	var day_steel := _sample_box(day_img, cam, Vector3(-1.5, 2.0, 0.4))
	var day_amber := _sample_box(day_img, cam, Vector3(1.5, 2.0, 0.4))
	var day_green := _sample_box(day_img, cam, Vector3(5.0, 2.0, 0.4))

	if Common.lum(day_concrete) < 60.0:
		failures.append("day concrete box too dark (lum=%.1f)" % Common.lum(day_concrete))
	if Common.lum(day_steel) < 40.0:
		failures.append("day steel box too dark (lum=%.1f)" % Common.lum(day_steel))
	if Common.lum(day_amber) > Common.lum(day_concrete):
		failures.append("day amber beacon should not emit brightly")

	# Night render: night_factor = 1.0, sun off, labels toggled on.
	sun.visible = false
	RenderingServer.global_shader_parameter_set("night_factor", 1.0)
	labels.toggle()
	var night_img := await Common.capture(self)
	Common.save(night_img, "infra_night_labels")

	var night_concrete := _sample_box(night_img, cam, Vector3(-5.0, 2.0, 0.4))
	var night_amber := _sample_box(night_img, cam, Vector3(1.5, 2.0, 0.4))
	var night_green := _sample_box(night_img, cam, Vector3(5.0, 2.0, 0.4))

	if Common.lum(night_concrete) > 5.0:
		failures.append(
			"unlit concrete should be black at night (lum=%.1f)" % Common.lum(night_concrete)
		)
	if night_amber.r <= night_amber.b or Common.lum(night_amber) < 100.0:
		failures.append("night amber beacon did not glow amber (%s)" % night_amber)
	if night_green.g <= night_green.r or Common.lum(night_green) < 100.0:
		failures.append("night green beacon did not glow green (%s)" % night_green)
	var label_count := labels.placed_labels.size()
	if label_count != 2:
		failures.append("expected 2 placed landmark labels, got %d" % label_count)

	# Check label pill pixels changed compared to hidden-label day image in label rect.
	var label_changed := 0
	if not labels.placed_labels.is_empty():
		var r: Rect2 = labels.placed_labels[0]["rect"]
		for py in range(int(r.position.y), int(r.end.y), 2):
			for px in range(int(r.position.x), int(r.end.x), 4):
				var c1 := day_img.get_pixel(px, py)
				var c2 := night_img.get_pixel(px, py)
				if absf(c1.r - c2.r) + absf(c1.g - c2.g) + absf(c1.b - c2.b) > 0.05:
					label_changed += 1
	if label_changed < 10:
		failures.append("landmark label overlay did not draw visible pixels (%d)" % label_changed)

	# Hide infrastructure & labels and check dark frame.
	labels.toggle()
	infra.visible = false
	var hidden_img := await Common.capture(self)
	var hidden_amber := _sample_box(hidden_img, cam, Vector3(1.5, 2.0, 0.4))
	if Common.lum(hidden_amber) > 2.0:
		failures.append("hidden infrastructure remained visible (%s)" % hidden_amber)

	RenderingServer.global_shader_parameter_set("night_factor", 0.0)
	var summary := (
		"day_concrete_lum=%.1f night_amber_lum=%.1f night_green_lum=%.1f labels=%d label_px=%d"
		% [
			Common.lum(day_concrete),
			Common.lum(night_amber),
			Common.lum(night_green),
			label_count,
			label_changed,
		]
	)
	var ok := Common.report("infrastructure", failures, summary)
	scene.queue_free()
	await process_frame
	CompleteWorld.remove_tree(WORLD_DIR)
	quit(0 if ok else 1)
