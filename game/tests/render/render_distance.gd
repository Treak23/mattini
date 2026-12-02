extends SceneTree
## The gate's render check of TerrainLoader's 10-LOD clipmap reach (mesh_size = 64), grid_rect
## border clamping on negative coordinates, and > 3 km directional shadows across both
## terrain_clay.gdshader and terrain_photo.gdshader (brief v0.7.0-04; SPEC §8, §12). Run by
## tools/gate.sh under xvfb-run, Compatibility renderer (Mesa's llvmpipe), never in GUT.
##
## Builds a synthetic 2.04 x 3.06 km flat TerrainGrid at 0.5 m spacing placed at negative local
## coordinates (x_min = -1020, z_min = -2040, y = 400 m) plus a PhotoGrid with a distinct inset
## rectangle (-420, -1440, 840, 1860). Renders both clay (photo = null) and photo-shaded terrains
## under SkyRig at 2 km, 6 km, and 27.5 km (> 25 km, beyond mesh_size = 48's 24.576 km reach),
## verifying whole-grid coverage, non-background coverage along all four [g_min, g_max] border
## strips within 1 * scale at 6 km (scale = 64 m) and 27.5 km (scale = 256 m), and near-zero
## spill outside the clamped rectangle, plus directional shadows from ~4.8 km (> 3 km).
##
## Proves Compatibility render reach, border-strip draw, and ~4.8 km shadow activity on synthetic
## flat data; does NOT prove visual look, 30 km shadow edge, Forward+, real Zermatt relief, or
## unconditional vs 2.0 * scale clamping on flat terrain (pinned in shader unit tests).

const Common := preload("res://tests/render/render_common.gd")

const SPACING_M := 0.5
const COLUMNS := 4081
const ROWS := 6121
const X_MIN := -1020.0
const Z_MIN := -2040.0
const X_MAX := X_MIN + (COLUMNS - 1) * SPACING_M
const Z_MAX := Z_MIN + (ROWS - 1) * SPACING_M
const H_LOCAL := 400.0
const CENTRE := Vector3(0.0, H_LOCAL, -510.0)
const THRESHOLD := 0.04
const MIN_PIXELS_2KM := 1000
const MIN_PIXELS_6KM := 300
const MIN_PIXELS_FAR := 200
const MIN_STRIP_6KM := 200
const MIN_STRIP_FAR := 200
const MAX_OUTSIDE_FAR := 10
const OUTSIDE_MARGIN_M := 60.0
const MIN_SHADOW_PIXELS := 1000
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
	grid.x_min = X_MIN
	grid.z_min = Z_MIN
	grid.height_offset_m = 1600.0
	grid.heights = PackedFloat32Array()
	grid.heights.resize(COLUMNS * ROWS)
	grid.heights.fill(H_LOCAL)
	return grid


func _build_photo() -> PhotoGrid:
	var photo := PhotoGrid.new()
	photo.area = "synthetic"
	photo.x0 = -420.0
	photo.z0 = -1440.0
	photo.width_m = 840.0
	photo.depth_m = 1860.0
	var img := Image.create_empty(16, 16, false, Image.FORMAT_RGB8)
	img.fill(Color(0.65, 0.72, 0.55))
	photo.texture = ImageTexture.create_from_image(img)
	return photo


func _diff_pixels(a: Image, b: Image, min_delta: float) -> int:
	var count := 0
	var w := a.get_width()
	var h := a.get_height()
	for y in range(0, h, 2):
		for x in range(0, w, 2):
			if _pixel_delta(a, b, x, y) >= min_delta:
				count += 1
	return count


func _pixel_delta(a: Image, b: Image, x: int, y: int) -> float:
	var ca := a.get_pixel(x, y)
	var cb := b.get_pixel(x, y)
	return maxf(absf(ca.r - cb.r), maxf(absf(ca.g - cb.g), absf(ca.b - cb.b)))


func _strip_pixels(
	on_img: Image, off_img: Image, camera: Camera3D, x0: float, x1: float, z0: float, z1: float
) -> int:
	var w := on_img.get_width()
	var h := on_img.get_height()
	var min_px := Vector2(w, h)
	var max_px := Vector2.ZERO
	for cx in [x0, x1]:
		for cz in [z0, z1]:
			var pt := camera.unproject_position(Vector3(cx, H_LOCAL, cz))
			min_px.x = minf(min_px.x, pt.x)
			min_px.y = minf(min_px.y, pt.y)
			max_px.x = maxf(max_px.x, pt.x)
			max_px.y = maxf(max_px.y, pt.y)
	var x_start := maxi(0, floori(min_px.x) - 8)
	var x_end := mini(w - 1, ceili(max_px.x) + 8)
	var y_start := maxi(0, floori(min_px.y) - 8)
	var y_end := mini(h - 1, ceili(max_px.y) + 8)
	var count := 0
	for py in range(y_start, y_end + 1):
		for px in range(x_start, x_end + 1):
			var at := Vector2(px + 0.5, py + 0.5)
			var origin := camera.project_ray_origin(at)
			var direction := camera.project_ray_normal(at)
			if direction.y >= -0.01:
				continue
			var p := origin + direction * ((H_LOCAL - origin.y) / direction.y)
			if p.x >= x0 and p.x <= x1 and p.z >= z0 and p.z <= z1:
				if _pixel_delta(on_img, off_img, px, py) >= THRESHOLD:
					count += 1
	return count


func _outside_pixels(on_img: Image, off_img: Image, camera: Camera3D) -> int:
	var w := on_img.get_width()
	var h := on_img.get_height()
	var count := 0
	for py in range(0, h, 2):
		for px in range(0, w, 2):
			if _pixel_delta(on_img, off_img, px, py) < THRESHOLD:
				continue
			var at := Vector2(px + 0.5, py + 0.5)
			var origin := camera.project_ray_origin(at)
			var direction := camera.project_ray_normal(at)
			if direction.y >= -0.01:
				continue
			var p := origin + direction * ((H_LOCAL - origin.y) / direction.y)
			if (
				p.x < X_MIN - OUTSIDE_MARGIN_M
				or p.x > X_MAX + OUTSIDE_MARGIN_M
				or p.z < Z_MIN - OUTSIDE_MARGIN_M
				or p.z > Z_MAX + OUTSIDE_MARGIN_M
			):
				count += 1
	return count


func _capture_pair(camera: Camera3D, terrain: Terrain3D, eye: Vector3, fov: float) -> Array[Image]:
	camera.fov = fov
	camera.position = eye
	camera.look_at(CENTRE, Vector3.UP)
	terrain.visible = true
	var on_img := await Common.capture(self)
	terrain.visible = false
	var off_img := await Common.capture(self)
	terrain.visible = true
	return [on_img, off_img]


func _measure_strips(
	on_img: Image, off_img: Image, camera: Camera3D, depth_m: float, corner_pad_m: float
) -> Dictionary:
	return {
		"west":
		_strip_pixels(
			on_img,
			off_img,
			camera,
			X_MIN + 2.0,
			X_MIN + depth_m,
			Z_MIN + corner_pad_m,
			Z_MAX - corner_pad_m
		),
		"east":
		_strip_pixels(
			on_img,
			off_img,
			camera,
			X_MAX - depth_m,
			X_MAX - 2.0,
			Z_MIN + corner_pad_m,
			Z_MAX - corner_pad_m
		),
		"north":
		_strip_pixels(
			on_img,
			off_img,
			camera,
			X_MIN + corner_pad_m,
			X_MAX - corner_pad_m,
			Z_MIN + 2.0,
			Z_MIN + depth_m
		),
		"south":
		_strip_pixels(
			on_img,
			off_img,
			camera,
			X_MIN + corner_pad_m,
			X_MAX - corner_pad_m,
			Z_MAX - depth_m,
			Z_MAX - 2.0
		),
	}


func _check_shader_variant(
	label: String, grid: TerrainGrid, photo: PhotoGrid, camera: Camera3D, reasons: PackedStringArray
) -> Dictionary:
	var terrain := TerrainLoader.create(grid, root, photo)
	var pair_2km := await _capture_pair(
		camera, terrain, Vector3(0.0, H_LOCAL + 700.0, CENTRE.z + 2000.0), 40.0
	)
	var px_2km := _diff_pixels(pair_2km[0], pair_2km[1], THRESHOLD)

	var pair_6km := await _capture_pair(
		camera, terrain, Vector3(0.0, H_LOCAL + 2800.0, CENTRE.z + 6000.0), 30.0
	)
	var px_6km := _diff_pixels(pair_6km[0], pair_6km[1], THRESHOLD)
	var strips_6km := _measure_strips(pair_6km[0], pair_6km[1], camera, 48.0, 200.0)

	var pair_far := await _capture_pair(
		camera, terrain, Vector3(0.0, H_LOCAL + 10000.0, CENTRE.z + 27500.0), 14.0
	)
	var px_far := _diff_pixels(pair_far[0], pair_far[1], THRESHOLD)
	var strips_far := _measure_strips(pair_far[0], pair_far[1], camera, 200.0, 300.0)
	var outside_far := _outside_pixels(pair_far[0], pair_far[1], camera)

	if px_2km < MIN_PIXELS_2KM:
		reasons.append("%s 2 km %d below %d" % [label, px_2km, MIN_PIXELS_2KM])
	if px_6km < MIN_PIXELS_6KM:
		reasons.append("%s 6 km %d below %d" % [label, px_6km, MIN_PIXELS_6KM])
	if px_far < MIN_PIXELS_FAR:
		reasons.append("%s 27.5 km %d below %d" % [label, px_far, MIN_PIXELS_FAR])
	for edge: String in strips_6km:
		if strips_6km[edge] < MIN_STRIP_6KM:
			reasons.append(
				"%s 6 km %s strip %d below %d" % [label, edge, strips_6km[edge], MIN_STRIP_6KM]
			)
	for edge: String in strips_far:
		if strips_far[edge] < MIN_STRIP_FAR:
			reasons.append(
				"%s 27.5 km %s strip %d below %d" % [label, edge, strips_far[edge], MIN_STRIP_FAR]
			)
	if outside_far > MAX_OUTSIDE_FAR:
		reasons.append(
			"%s 27.5 km outside spill %d above %d" % [label, outside_far, MAX_OUTSIDE_FAR]
		)

	return {
		"terrain": terrain,
		"px_2km": px_2km,
		"px_6km": px_6km,
		"px_far": px_far,
		"strips_6km": strips_6km,
		"strips_far": strips_far,
		"outside_far": outside_far,
	}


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

	var camera := Camera3D.new()
	camera.fov = 40.0
	camera.near = 1.0
	camera.far = 50000.0
	root.add_child(camera)
	camera.make_current()

	var grid := _build_grid()
	var photo := _build_photo()
	var reasons := PackedStringArray()

	var clay_res := await _check_shader_variant("clay", grid, null, camera, reasons)
	var clay_terrain: Terrain3D = clay_res["terrain"]
	clay_terrain.free()
	await process_frame

	var photo_res := await _check_shader_variant("photo", grid, photo, camera, reasons)
	var photo_terrain: Terrain3D = photo_res["terrain"]

	var caster := MeshInstance3D.new()
	var box := BoxMesh.new()
	box.size = Vector3(240.0, 400.0, 240.0)
	caster.mesh = box
	caster.position = Vector3(CENTRE.x, H_LOCAL + 200.0, CENTRE.z)
	caster.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY
	root.add_child(caster)

	camera.fov = 20.0
	camera.position = Vector3(CENTRE.x + 1500.0, H_LOCAL + 2200.0, CENTRE.z + 4000.0)
	camera.look_at(CENTRE, Vector3.UP)
	caster.visible = true
	var lit_shadow := await Common.capture(self)
	caster.visible = false
	var no_shadow := await Common.capture(self)
	caster.visible = true
	var shadow_px := _diff_pixels(lit_shadow, no_shadow, SHADOW_DIFF)
	if shadow_px < MIN_SHADOW_PIXELS:
		reasons.append("shadow_4.8km %d below %d" % [shadow_px, MIN_SHADOW_PIXELS])

	caster.free()
	photo_terrain.free()
	await process_frame

	var tiered_res := await _check_dual_tier_12km(camera, reasons)
	var ridge_res := await _check_stepped_ridge_seam(camera, reasons)

	camera.free()
	sun.free()
	moon.free()
	world_env.free()

	var summary := (
		"clay(2km=%d,6km=%d,27.5km=%d,strips6=%s,strips27.5=%s,out=%d) "
		% [
			clay_res["px_2km"],
			clay_res["px_6km"],
			clay_res["px_far"],
			clay_res["strips_6km"],
			clay_res["strips_far"],
			clay_res["outside_far"],
		]
	)
	summary += (
		"photo(2km=%d,6km=%d,27.5km=%d,strips6=%s,strips27.5=%s,out=%d) "
		% [
			photo_res["px_2km"],
			photo_res["px_6km"],
			photo_res["px_far"],
			photo_res["strips_6km"],
			photo_res["strips_far"],
			photo_res["outside_far"],
		]
	)
	summary += (
		"shadow_4.8km=%d px tiered_12km(total=%d,outer=%d,valley=%d) ridge_seam(leaks=%d)"
		% [
			shadow_px,
			tiered_res["total"],
			tiered_res["outer"],
			tiered_res["valley"],
			ridge_res["leaks"],
		]
	)
	if reasons.is_empty():
		print("RENDER distance: PASS " + summary)
		return true
	print("RENDER distance: FAIL %s; %s" % ["; ".join(reasons), summary])
	return false


func _make_tile(
	id: String, spacing: float, cols: int, row_count: int, x0: float, z0: float, h: float
) -> TerrainGrid.TerrainTile:
	var t := TerrainGrid.TerrainTile.new()
	t.tile = id
	t.spacing_m = spacing
	t.columns = cols
	t.rows = row_count
	t.x_min = x0
	t.z_min = z0
	t.heights = PackedFloat32Array()
	t.heights.resize(cols * row_count)
	t.heights.fill(h)
	return t


func _make_tiled_grid(spacing: float, tile_list: Array[TerrainGrid.TerrainTile]) -> TerrainGrid:
	var g := TerrainGrid.new()
	g.area = "synthetic_12km"
	g.spacing_m = spacing
	g.height_offset_m = 1600.0
	g.attribution = "© swisstopo"
	g.tiles = tile_list
	var min_x := INF
	var min_z := INF
	var max_x := -INF
	var max_z := -INF
	for t in tile_list:
		min_x = minf(min_x, t.x_min)
		min_z = minf(min_z, t.z_min)
		max_x = maxf(max_x, t.x_min + (t.columns - 1) * spacing)
		max_z = maxf(max_z, t.z_min + (t.rows - 1) * spacing)
	g.x_min = min_x
	g.z_min = min_z
	g.columns = roundi((max_x - min_x) / spacing) + 1
	g.rows = roundi((max_z - min_z) / spacing) + 1
	g._build_tile_index()
	return g


func _check_dual_tier_12km(camera: Camera3D, reasons: PackedStringArray) -> Dictionary:
	# 12 x 12 km outer (2.0 m) + >10 x 10 km valley span (0.5 m, >22k x 22k px equivalent).
	var outer_tiles: Array[TerrainGrid.TerrainTile] = [
		_make_tile("ow_nw", 2.0, 501, 501, -6000.0, -6000.0, H_LOCAL),
		_make_tile("ow_se", 2.0, 501, 501, 5000.0, 5000.0, H_LOCAL),
		_make_tile("ow_c", 2.0, 501, 501, -1000.0, 0.0, H_LOCAL),
		_make_tile("ow_e", 2.0, 501, 501, 0.0, 0.0, H_LOCAL),
	]
	var valley_tiles: Array[TerrainGrid.TerrainTile] = [
		_make_tile("vw_nw", 0.5, 2001, 2001, -5500.0, -5500.0, H_LOCAL),
		_make_tile("vw_se", 0.5, 2001, 2001, 4500.0, 4500.0, H_LOCAL),
		_make_tile("vw_c", 0.5, 2001, 2001, 0.0, 0.0, H_LOCAL),
	]
	var outer := _make_tiled_grid(2.0, outer_tiles)
	outer.valley_grid = _make_tiled_grid(0.5, valley_tiles)

	var tiered := TerrainLoader.create_tiered(outer, root)
	var outer_node := tiered.get_node(TerrainLoader.TERRAIN_NAME) as Terrain3D
	var valley_node := tiered.get_node(TerrainLoader.VALLEY_TERRAIN_NAME) as Terrain3D

	camera.fov = 50.0
	camera.position = Vector3(0.0, H_LOCAL + 4000.0, 14000.0)
	camera.look_at(Vector3(0.0, H_LOCAL, 0.0), Vector3.UP)

	tiered.visible = true
	var both_img := await Common.capture(self)
	tiered.visible = false
	var none_img := await Common.capture(self)
	tiered.visible = true

	valley_node.visible = false
	var outer_img := await Common.capture(self)
	valley_node.visible = true
	outer_node.visible = false
	var valley_img := await Common.capture(self)
	outer_node.visible = true

	var total_px := _diff_pixels(both_img, none_img, THRESHOLD)
	var outer_px := _diff_pixels(outer_img, none_img, THRESHOLD)
	var valley_px := _diff_pixels(valley_img, none_img, THRESHOLD)
	if total_px < MIN_PIXELS_2KM:
		reasons.append("tiered_12km total %d below %d" % [total_px, MIN_PIXELS_2KM])
	if outer_px < MIN_PIXELS_FAR:
		reasons.append("tiered_12km outer %d below %d" % [outer_px, MIN_PIXELS_FAR])
	if valley_px < MIN_PIXELS_FAR:
		reasons.append("tiered_12km valley %d below %d" % [valley_px, MIN_PIXELS_FAR])

	tiered.free()
	return {"total": total_px, "outer": outer_px, "valley": valley_px}


func _make_ridge_tile(
	id: String, spacing: float, cols: int, row_count: int, x0: float, z0: float
) -> TerrainGrid.TerrainTile:
	var t := TerrainGrid.TerrainTile.new()
	t.tile = id
	t.spacing_m = spacing
	t.columns = cols
	t.rows = row_count
	t.x_min = x0
	t.z_min = z0
	t.heights = PackedFloat32Array()
	t.heights.resize(cols * row_count)
	for r in row_count:
		var wz := z0 + float(r) * spacing
		var row_off := r * cols
		for c in cols:
			var wx := x0 + float(c) * spacing
			var ridge := 280.0 * maxf(0.0, 1.0 - absf(wx - wz) / 1600.0)
			t.heights[row_off + c] = H_LOCAL + ridge + 0.04 * (wx + wz)
	return t


func _check_stepped_ridge_seam(camera: Camera3D, reasons: PackedStringArray) -> Dictionary:
	# Stepped L-shaped valley (3 tiles) embedded in 4x4 km outer (13 disjoint tiles) along a
	# diagonal ridge; camera views obliquely across the stepped valley/outer edge at LOD >= 4 m.
	var outer_tiles: Array[TerrainGrid.TerrainTile] = []
	for gz in range(-2, 2):
		for gx in range(-2, 2):
			if (gx == -1 and gz == -1) or (gx == 0 and gz == -1) or (gx == -1 and gz == 0):
				continue
			outer_tiles.append(
				_make_ridge_tile(
					"ro_%d_%d" % [gx, gz], 2.0, 501, 501, float(gx) * 1000.0, float(gz) * 1000.0
				)
			)
	var valley_tiles: Array[TerrainGrid.TerrainTile] = [
		_make_ridge_tile("rv_nw", 0.5, 2001, 2001, -1000.0, -1000.0),
		_make_ridge_tile("rv_ne", 0.5, 2001, 2001, 0.0, -1000.0),
		_make_ridge_tile("rv_sw", 0.5, 2001, 2001, -1000.0, 0.0),
	]
	var outer := _make_tiled_grid(2.0, outer_tiles)
	outer.valley_grid = _make_tiled_grid(0.5, valley_tiles)

	var ridge_img := Image.create_empty(16, 16, false, Image.FORMAT_RGB8)
	ridge_img.fill(Color(0.15, 0.25, 0.65))
	var ridge_photo := PhotoGrid.new()
	ridge_photo.area = "synthetic_ridge"
	ridge_photo.x0 = -2000.0
	ridge_photo.z0 = -2000.0
	ridge_photo.width_m = 4000.0
	ridge_photo.depth_m = 4000.0
	ridge_photo.texture = ImageTexture.create_from_image(ridge_img)

	var tiered := TerrainLoader.create_tiered(outer, root, ridge_photo)
	camera.fov = 18.0
	camera.position = Vector3(1650.0, H_LOCAL + 2050.0, 1250.0)
	camera.look_at(Vector3(0.0, H_LOCAL + 200.0, 0.0), Vector3.UP)

	tiered.visible = true
	var both_img := await Common.capture(self)
	tiered.visible = false
	var none_img := await Common.capture(self)
	tiered.visible = true

	var leaks := 0
	var w := both_img.get_width()
	var h := both_img.get_height()
	for py in h:
		for px in w:
			if _pixel_delta(both_img, none_img, px, py) < THRESHOLD:
				leaks += 1
	if leaks > 0:
		reasons.append("stepped_ridge_seam leaked %d sky pixels" % leaks)

	tiered.free()
	return {"leaks": leaks}
