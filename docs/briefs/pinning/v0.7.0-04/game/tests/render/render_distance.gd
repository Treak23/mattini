extends SceneTree
## The gate's render check of TerrainLoader's 10-LOD clipmap reach and grid_rect border clamping
## plus directional shadows (brief v0.7.0-04; SPEC §8, §12). Run by tools/gate.sh under xvfb-run,
## Compatibility renderer (Mesa's llvmpipe), never in GUT.
##
## Builds a synthetic 2 x 3 km flat TerrainGrid at 0.5 m spacing with TerrainLoader.create and
## renders it under SkyRig from 2 km, 6 km and 25 km horizontal distance to verify pixels differ
## from the hidden-terrain background (not clipped out or vanished into GROUND_COLOUR), plus a
## shadow-casting box to verify directional shadows darken the ground when sun.shadow_enabled is
## true vs false.
##
## Proves reach and shadow activity in Compatibility on synthetic flat data, not visual look,
## Forward+, or the owner's GPU.

const Common := preload("res://tests/render/render_common.gd")

const SPACING_M := 0.5
const COLUMNS := 4001
const ROWS := 6001
const CENTRE := Vector3(1000.0, 0.0, 1500.0)
const THRESHOLD := 0.04
const MIN_PIXELS_2KM := 1000
const MIN_PIXELS_6KM := 300
const MIN_PIXELS_25KM := 25
const MIN_SHADOW_PIXELS := 100
const SHADOW_DIFF := 0.05


func _initialize() -> void:
	# The root enters the tree only after _initialize returns; Terrain3D needs the tree.
	await process_frame
	var ok := await _check()
	quit(0 if ok else 1)


func _build_grid() -> TerrainGrid:
	var grid := TerrainGrid.new()
	grid.area = "synthetic"
	grid.spacing_m = SPACING_M
	grid.columns = COLUMNS
	grid.rows = ROWS
	grid.x_min = 0.0
	grid.z_min = 0.0
	grid.height_offset_m = 1600.0
	grid.heights = PackedFloat32Array()
	grid.heights.resize(COLUMNS * ROWS)
	grid.heights.fill(0.0)
	return grid


func _diff_pixels(a: Image, b: Image, min_delta: float) -> int:
	var count := 0
	var w := a.get_width()
	var h := a.get_height()
	for y in range(0, h, 2):
		for x in range(0, w, 2):
			var ca := a.get_pixel(x, y)
			var cb := b.get_pixel(x, y)
			var d := maxf(absf(ca.r - cb.r), maxf(absf(ca.g - cb.g), absf(ca.b - cb.b)))
			if d >= min_delta:
				count += 1
	return count


func _measure_distance(camera: Camera3D, terrain: Terrain3D, eye: Vector3) -> int:
	camera.position = eye
	camera.look_at(CENTRE, Vector3.UP)
	terrain.visible = true
	var on_img := await Common.capture(self)
	terrain.visible = false
	var off_img := await Common.capture(self)
	terrain.visible = true
	return _diff_pixels(on_img, off_img, THRESHOLD)


func _check() -> bool:
	var world_env := WorldEnvironment.new()
	var env := Environment.new()
	world_env.environment = env
	root.add_child(world_env)

	var sun := DirectionalLight3D.new()
	var moon := DirectionalLight3D.new()
	root.add_child(sun)
	root.add_child(moon)

	var frame := Basis(Vector3.RIGHT, Vector3.FORWARD, Vector3.UP)
	var rig := SkyRig.create(sun, moon, env, frame, 46.0207)
	rig.apply(Vector3(0.2, 0.65, 0.7), Vector3(0.0, -1.0, 0.0), 0.0, 0.0)

	var grid := _build_grid()
	var terrain := TerrainLoader.create(grid, root)

	var caster := MeshInstance3D.new()
	var box := BoxMesh.new()
	box.size = Vector3(160.0, 220.0, 160.0)
	caster.mesh = box
	caster.position = Vector3(CENTRE.x, 110.0, CENTRE.z)
	root.add_child(caster)

	var camera := Camera3D.new()
	camera.fov = 40.0
	camera.near = 1.0
	camera.far = 50000.0
	root.add_child(camera)
	camera.make_current()

	var px_2km := await _measure_distance(
		camera, terrain, Vector3(CENTRE.x, 700.0, CENTRE.z + 2000.0)
	)
	var px_6km := await _measure_distance(
		camera, terrain, Vector3(CENTRE.x, 2100.0, CENTRE.z + 6000.0)
	)
	var px_25km := await _measure_distance(
		camera, terrain, Vector3(CENTRE.x, 8500.0, CENTRE.z + 25000.0)
	)

	camera.position = Vector3(CENTRE.x + 250.0, 220.0, CENTRE.z + 600.0)
	camera.look_at(CENTRE, Vector3.UP)
	sun.shadow_enabled = true
	var lit_shadow := await Common.capture(self)
	sun.shadow_enabled = false
	var no_shadow := await Common.capture(self)
	var shadow_px := _diff_pixels(lit_shadow, no_shadow, SHADOW_DIFF)

	terrain.free()
	var reasons := PackedStringArray()
	if px_2km < MIN_PIXELS_2KM:
		reasons.append("2 km %d below %d" % [px_2km, MIN_PIXELS_2KM])
	if px_6km < MIN_PIXELS_6KM:
		reasons.append("6 km %d below %d" % [px_6km, MIN_PIXELS_6KM])
	if px_25km < MIN_PIXELS_25KM:
		reasons.append("25 km %d below %d" % [px_25km, MIN_PIXELS_25KM])
	if shadow_px < MIN_SHADOW_PIXELS:
		reasons.append("shadow %d below %d" % [shadow_px, MIN_SHADOW_PIXELS])

	var summary := (
		"2 km %d px, 6 km %d px, 25 km %d px, shadow %d px" % [px_2km, px_6km, px_25km, shadow_px]
	)
	if reasons.is_empty():
		print("RENDER distance: PASS " + summary)
		return true
	print("RENDER distance: FAIL %s; %s" % ["; ".join(reasons), summary])
	return false
