extends SceneTree
## Compatibility render check for far terrain shaders and SurroundingsLoader (brief v0.7.0-06,
## V070-06-S3 / F-01): proves under Mesa llvmpipe (gl_compatibility, xvfb-run) that
## surroundings.gdshader and surroundings_skirt.gdshader compile, outer Surroundings cuts the
## alpine ring without drawing inside it, capture_shadow lift lands on Alpine, Outer, and both
## Skirts at the right coordinates and 3.0 magnitude, and non-snow steep rock triplanar renders.
## Never uses the phrases forbidden by test_v050_12_render_words.py.

const Common := preload("res://tests/render/render_common.gd")

const LEVEL := 500.0
const STEP := 4
const LIFT := 3.0
const LEVEL_TOL := 0.05
const MIN_LUM := 8.0
const MIN_CORR := 0.95
const GREY := 0.2
const SNOW := 0.85

# Synthetic outer (15x15 @ 200 m -> [-1400..1400]^2) & alpine (17x17 @ 50 m -> [-400..400]^2)
# with inner alpine hole [-100..100]^2 and shifted asymmetric shadows_box [-600..500] x [0..600].
const OUTER_MIN := -1400.0
const OUTER_SPAN := 2800.0
const ALP_MIN := -400.0
const ALP_MAX := 400.0
const CUT_HALF := 100.0
const SH_X0 := -600.0
const SH_Z0 := 0.0
const SH_W := 1100.0
const SH_D := 600.0
const SH_COLS := 11
const SH_ROWS := 6


func _initialize() -> void:
	await process_frame
	var ok := await _check()
	quit(0 if ok else 1)


func _solid_rgb(c: Color) -> ImageTexture:
	var img := Image.create_empty(4, 4, false, Image.FORMAT_RGB8)
	img.fill(c)
	return ImageTexture.create_from_image(img)


func _black_l8() -> ImageTexture:
	return ImageTexture.create_from_image(Image.create_empty(4, 4, false, Image.FORMAT_L8))


func _make_mask_image() -> Image:
	var px := PackedByteArray()
	px.resize(SH_COLS * SH_ROWS)
	# Asymmetric 11x6 L8 pattern: columns 0..7 are 255 in rows 0..3 (so z in [0..400], x in
	# [-600..200] covers both Outer and Alpine Skirt & surface cleanly), partial band at col 8,
	# and 0 at cols 9..10 and rows 4..5 (asymmetric under N-S mirror, E-W mirror, and transpose).
	for r in SH_ROWS:
		for c in SH_COLS:
			var val := 0
			if r < 4 and c < 8:
				val = 255 if (r != 0 or c < 6) else 128
			elif r < 3 and c == 8:
				val = 96
			px[r * SH_COLS + c] = val
	return Image.create_from_data(SH_COLS, SH_ROWS, false, Image.FORMAT_L8, px)


func _make_alpine(mask_img: Image, height := LEVEL) -> AlpineGrid:
	var a := AlpineGrid.new()
	a.area = "render_alp"
	a.columns = 17
	a.rows = 17
	a.spacing_m = 50.0
	a.x_min = ALP_MIN
	a.z_min = ALP_MIN
	a.heights = PackedFloat32Array()
	a.heights.resize(17 * 17)
	for r in 17:
		for c in 17:
			var hole := c >= 7 and c <= 9 and r >= 7 and r <= 9
			a.heights[r * 17 + c] = NAN if hole else height
	a.colour_texture = _solid_rgb(Color(GREY, GREY, GREY))
	a.shadows_texture = ImageTexture.create_from_image(mask_img)
	a.shadows_x0 = SH_X0
	a.shadows_z0 = SH_Z0
	a.shadows_width_m = SH_W
	a.shadows_depth_m = SH_D
	return a


func _make_outer(height := LEVEL) -> SurroundingsGrid:
	var g := SurroundingsGrid.new()
	g.area = "render_outer"
	g.columns = 15
	g.rows = 15
	g.spacing_m = 200.0
	g.x_min = OUTER_MIN
	g.z_min = OUTER_MIN
	g.heights = PackedFloat32Array()
	g.heights.resize(15 * 15)
	g.heights.fill(height)
	g.cut_box = {"e_min": 0.0, "e_max": 1.0, "n_min": 0.0, "n_max": 1.0}
	g.colour_texture = _solid_rgb(Color(GREY, GREY, GREY))
	return g


func _set_shadow_tex(root_node: Node3D, tex: Texture2D) -> void:
	for child in root_node.get_children():
		if child is MeshInstance3D and child.mesh != null:
			var mat := child.mesh.surface_get_material(0) as ShaderMaterial
			if mat != null:
				mat.set_shader_parameter("capture_shadow", tex)


func _set_chunks_visible(root_node: Node3D, vis: bool) -> void:
	for child in root_node.get_children():
		if child is MeshInstance3D and String(child.name).begins_with("Chunk_"):
			child.visible = vis


func _set_rock_albedo_tex(root_node: Node3D, tex: Texture2D) -> void:
	for child in root_node.get_children():
		if child is MeshInstance3D and child.mesh != null:
			var mat := child.mesh.surface_get_material(0) as ShaderMaterial
			if mat != null:
				mat.set_shader_parameter("albedo_texture", tex)


func _sample_mask(mask: Image, x: float, z: float, kind: String) -> float:
	if x < SH_X0 or x > SH_X0 + SH_W or z < SH_Z0 or z > SH_Z0 + SH_D:
		return 0.0
	var u := (x - SH_X0) / SH_W
	var v := (z - SH_Z0) / SH_D
	if kind == "ns":
		v = 1.0 - v
	elif kind == "ew":
		u = 1.0 - u
	elif kind == "tr":
		var tmp := u
		u = v
		v = tmp
	var tx := clampf(u * SH_COLS - 0.5, 0.0, float(SH_COLS - 1))
	var ty := clampf(v * SH_ROWS - 0.5, 0.0, float(SH_ROWS - 1))
	var x0 := int(floor(tx))
	var y0 := int(floor(ty))
	var x1 := mini(x0 + 1, SH_COLS - 1)
	var y1 := mini(y0 + 1, SH_ROWS - 1)
	var fx := tx - x0
	var fy := ty - y0
	var p00 := mask.get_pixel(x0, y0).r
	var p10 := mask.get_pixel(x1, y0).r
	var p01 := mask.get_pixel(x0, y1).r
	var p11 := mask.get_pixel(x1, y1).r
	return lerpf(lerpf(p00, p10, fx), lerpf(p01, p11, fx), fy)


func _texel_is_uniform(mask: Image, x: float, z: float, want_one: bool) -> bool:
	var inside := x >= SH_X0 and x <= SH_X0 + SH_W and z >= SH_Z0 and z <= SH_Z0 + SH_D
	if not inside:
		if not want_one:
			var d := minf(
				minf(absf(x - SH_X0), absf(x - (SH_X0 + SH_W))),
				minf(absf(z - SH_Z0), absf(z - (SH_Z0 + SH_D)))
			)
			return d > 110.0
		return false
	var c := int(floor(((x - SH_X0) / SH_W) * SH_COLS))
	var r := int(floor(((z - SH_Z0) / SH_D) * SH_ROWS))
	var target := 255 if want_one else 0
	for dr in range(-1, 2):
		for dc in range(-1, 2):
			var cc := c + dc
			var rr := r + dr
			if cc < 0 or cc >= SH_COLS or rr < 0 or rr >= SH_ROWS:
				if want_one:
					return false
			elif roundi(mask.get_pixel(cc, rr).r * 255.0) != target:
				return false
	return true


func _median(vals: PackedFloat64Array) -> float:
	if vals.is_empty():
		return NAN
	var arr: Array[float] = []
	for v in vals:
		arr.append(v)
	arr.sort()
	return arr[arr.size() / 2]


func _luma_std(img: Image) -> Dictionary:
	var vals := PackedFloat64Array()
	for y in range(140, 580, 3):
		for x in range(240, 1040, 3):
			vals.append(Common.lum(img.get_pixel(x, y)))
	var mean := 0.0
	for v in vals:
		mean += v
	mean /= vals.size()
	var var_sum := 0.0
	for v in vals:
		var_sum += (v - mean) * (v - mean)
	return {"mean": mean, "std": sqrt(var_sum / vals.size())}


func _check() -> bool:
	var mask_img := _make_mask_image()
	var alpine := _make_alpine(mask_img)
	var outer := _make_outer()
	var scene := Node3D.new()
	root.add_child(scene)
	var cam := Camera3D.new()
	cam.near = 1.0
	cam.far = 20000.0
	scene.add_child(cam)
	cam.current = true
	var light := DirectionalLight3D.new()
	light.light_specular = 0.0
	scene.add_child(light)
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color.BLACK
	env.ambient_light_source = Environment.AMBIENT_SOURCE_DISABLED
	env.tonemap_mode = Environment.TONE_MAPPER_LINEAR
	var we := WorldEnvironment.new()
	we.environment = env
	scene.add_child(we)

	var alpine_node := SurroundingsLoader.create_alpine(alpine, scene)
	var outer_node := SurroundingsLoader.create(outer, scene, alpine)
	var failures := PackedStringArray()

	# Top-down camera framing Alpine [-400..400] and Outer [-1200..1200] x [-650..650].
	cam.position = Vector3(0.0, LEVEL + 900.0, 0.0)
	cam.rotation = Vector3(-deg_to_rad(89.5), 0.0, 0.0)
	light.rotation = Vector3(-deg_to_rad(90.0), 0.0, 0.0)

	# 1. Outer cut coverage (Alpine hidden).
	alpine_node.visible = false
	var cut_img := await Common.capture(self)
	Common.save(cut_img, "render_surroundings_cut")
	var hole_lit := 0
	var outer_lit := 0
	for py in range(0, cut_img.get_height(), STEP):
		for px in range(0, cut_img.get_width(), STEP):
			var at := Vector2(px + 0.5, py + 0.5)
			var dir := cam.project_ray_normal(at)
			if dir.y >= -0.01:
				continue
			var orig := cam.project_ray_origin(at)
			var p := orig + dir * ((LEVEL - orig.y) / dir.y)
			var lum := Common.lum(cut_img.get_pixel(px, py))
			if lum < MIN_LUM:
				continue
			if absf(p.x) < 380.0 and absf(p.z) < 380.0:
				hole_lit += 1
			elif absf(p.x) > 420.0 or absf(p.z) > 420.0:
				outer_lit += 1
	if hole_lit != 0:
		failures.append("outer drew %d lit pixels inside alpine.lv95_box" % hole_lit)
	if outer_lit < 2000:
		failures.append("outer drew only %d lit pixels outside alpine.lv95_box" % outer_lit)

	# 2. Capture-shadow lift correlation & magnitude across BOTH Alpine and Outer.
	alpine_node.visible = true
	var lifted := await Common.capture(self)
	Common.save(lifted, "render_surroundings_lifted")
	var none := _black_l8()
	_set_shadow_tex(alpine_node, none)
	_set_shadow_tex(outer_node, none)
	var unlifted := await Common.capture(self)
	Common.save(unlifted, "render_surroundings_unlifted")
	_set_shadow_tex(alpine_node, alpine.shadows_texture)
	_set_shadow_tex(outer_node, alpine.shadows_texture)

	var pts := []
	var ratios := PackedFloat64Array()
	var alp_one := PackedFloat64Array()
	var alp_zero := PackedFloat64Array()
	var out_one := PackedFloat64Array()
	var out_zero := PackedFloat64Array()
	for py in range(0, lifted.get_height(), 3):
		for px in range(0, lifted.get_width(), 3):
			var at := Vector2(px + 0.5, py + 0.5)
			var dir := cam.project_ray_normal(at)
			if dir.y >= -0.01:
				continue
			var orig := cam.project_ray_origin(at)
			var p := orig + dir * ((LEVEL - orig.y) / dir.y)
			var in_alp := (
				absf(p.x) < 385.0 and absf(p.z) < 385.0 and (absf(p.x) > 115.0 or absf(p.z) > 115.0)
			)
			var in_out := absf(p.x) > 415.0 or absf(p.z) > 415.0
			if not (in_alp or in_out):
				continue
			var dark := Common.lum(unlifted.get_pixel(px, py))
			if dark < MIN_LUM:
				continue
			var ratio := Common.lum(lifted.get_pixel(px, py)) / dark
			pts.append(Vector2(p.x, p.z))
			ratios.append(ratio)
			if _texel_is_uniform(mask_img, p.x, p.z, true):
				(alp_one if in_alp else out_one).append(ratio)
			elif _texel_is_uniform(mask_img, p.x, p.z, false):
				(alp_zero if in_alp else out_zero).append(ratio)
	var expected := func(kind: String) -> PackedFloat64Array:
		var out := PackedFloat64Array()
		out.resize(pts.size())
		for i in pts.size():
			out[i] = _sample_mask(mask_img, pts[i].x, pts[i].y, kind)
		return out
	var corr := Common.corr(ratios, expected.call(""))
	if corr < MIN_CORR:
		failures.append("lift corr %.4f below %.2f" % [corr, MIN_CORR])
	for alt in ["ns", "ew", "tr"]:
		var c_alt := Common.corr(ratios, expected.call(alt))
		if c_alt >= corr:
			failures.append("lift alt %s corr %.4f >= %.4f" % [alt, c_alt, corr])
	for spec in [
		["alpine shadow=1", alp_one, LIFT],
		["alpine shadow=0", alp_zero, 1.0],
		["outer shadow=1", out_one, LIFT],
		["outer shadow=0", out_zero, 1.0],
	]:
		var med := _median(spec[1])
		if (
			spec[1].size() < 200
			or is_nan(med)
			or absf(med - float(spec[2])) > LEVEL_TOL * float(spec[2])
		):
			failures.append(
				"%s n=%d median=%.3f (want %.2f)" % [spec[0], spec[1].size(), med, spec[2]]
			)

	# 3. Skirt compile, visibility & lift (both Alpine/Skirt and Surroundings/Skirt).
	_set_chunks_visible(alpine_node, false)
	_set_chunks_visible(outer_node, false)
	var skirt_counts := {}
	var skirt_meds := {}
	for cfg: Array in [
		["outer_skirt", outer_node, alpine_node, -200.0, -400.0],
		["alpine_skirt", alpine_node, outer_node, 60.0, -100.0]
	]:
		var show_node: Node3D = cfg[1]
		var hide_node: Node3D = cfg[2]
		hide_node.visible = false
		show_node.visible = true
		var skirt := show_node.get_node("Skirt") as MeshInstance3D
		skirt.visible = true
		cam.position = Vector3(cfg[3], LEVEL - 50.0, 0.0)
		cam.look_at(Vector3(cfg[4], LEVEL - 50.0, 0.0), Vector3.UP)
		light.look_at_from_position(
			cam.position + Vector3(0.0, 30.0, 0.0), Vector3(cfg[4], LEVEL - 50.0, 0.0), Vector3.UP
		)
		var sk_lifted := await Common.capture(self)
		Common.save(sk_lifted, "render_" + cfg[0])
		_set_shadow_tex(show_node, none)
		var sk_unlifted := await Common.capture(self)
		_set_shadow_tex(show_node, alpine.shadows_texture)
		skirt.visible = false
		var sk_hidden := await Common.capture(self)
		skirt.visible = true
		var drawn := 0
		var sk_one := PackedFloat64Array()
		var sk_zero := PackedFloat64Array()
		for py in range(180, 540, 2):
			for px in range(100, 1180, 2):
				var dl := Common.lum(sk_unlifted.get_pixel(px, py))
				var hl := Common.lum(sk_hidden.get_pixel(px, py))
				if dl >= MIN_LUM and hl < 1.0:
					drawn += 1
					var r := Common.lum(sk_lifted.get_pixel(px, py)) / dl
					if px < 520:
						sk_one.append(r)
					elif px > 760:
						sk_zero.append(r)
		skirt_counts[cfg[0]] = drawn
		var sh_med := _median(sk_one)
		var lit_med := _median(sk_zero)
		skirt_meds[cfg[0]] = [sh_med, lit_med]
		if drawn < 2000:
			failures.append("%s drew only %d pixels" % [cfg[0], drawn])
		if (
			sk_one.size() < 200
			or sk_zero.size() < 200
			or is_nan(sh_med)
			or is_nan(lit_med)
			or absf(sh_med - LIFT) > LEVEL_TOL * LIFT
			or absf(lit_med - 1.0) > LEVEL_TOL
		):
			failures.append("%s lift one=%.3f zero=%.3f" % [cfg[0], sh_med, lit_med])
	alpine_node.queue_free()
	outer_node.queue_free()

	# 4. Steep 60-degree non-snow rock_triplanar contrast vs snow (0.85) & flat (0 deg) controls.
	var steep := AlpineGrid.new()
	steep.area = "rock_probe"
	steep.columns = 9
	steep.rows = 9
	steep.spacing_m = 5.0
	steep.x_min = -20.0
	steep.z_min = -20.0
	steep.heights = PackedFloat32Array()
	steep.heights.resize(9 * 9)
	var slope_tan := tan(deg_to_rad(60.0))
	for r in 9:
		for c in 9:
			steep.heights[r * 9 + c] = 500.0 - c * 5.0 * slope_tan
	steep.colour_texture = _solid_rgb(Color(GREY, GREY, GREY))
	steep.shadows_texture = none
	var rock_node := SurroundingsLoader.create_alpine(steep, scene)
	cam.position = (
		Vector3(0.0, 500.0 - 10.0 * slope_tan, 0.0)
		+ Vector3(sin(deg_to_rad(60.0)), cos(deg_to_rad(60.0)), 0.0) * 14.0
	)
	cam.look_at(Vector3(0.0, 500.0 - 10.0 * slope_tan, 0.0), Vector3.UP)
	light.look_at_from_position(
		cam.position, Vector3(0.0, 500.0 - 10.0 * slope_tan, 0.0), Vector3.UP
	)
	var rock_img := await Common.capture(self)
	Common.save(rock_img, "render_surroundings_rock")
	var rock_stats := _luma_std(rock_img)
	_set_rock_albedo_tex(rock_node, _solid_rgb(Color(SNOW, SNOW, SNOW)))
	var snow_img := await Common.capture(self)
	var snow_stats := _luma_std(snow_img)
	steep.heights.fill(500.0)
	rock_node.queue_free()
	var flat_node := SurroundingsLoader.create_alpine(steep, scene)
	_set_rock_albedo_tex(flat_node, _solid_rgb(Color(GREY, GREY, GREY)))
	cam.position = Vector3(0.0, 514.0, 0.0)
	cam.rotation = Vector3(-deg_to_rad(89.5), 0.0, 0.0)
	light.rotation = Vector3(-deg_to_rad(90.0), 0.0, 0.0)
	var flat_img := await Common.capture(self)
	var flat_stats := _luma_std(flat_img)
	if rock_stats["mean"] < MIN_LUM:
		failures.append("steep rock mean %.2f too dark" % rock_stats["mean"])
	if rock_stats["std"] <= snow_stats["std"] + 2.0 or rock_stats["std"] <= flat_stats["std"] + 2.0:
		failures.append(
			(
				"rock_triplanar std=%.2f vs snow=%.2f flat=%.2f"
				% [rock_stats["std"], snow_stats["std"], flat_stats["std"]]
			)
		)
	flat_node.queue_free()

	# 5. Height-mismatched seams (h_inner > h_outer and h_outer > h_inner) at x = ALP_MIN (-400).
	var seam_stats := {}
	for scfg: Array in [
		["inner_high", LEVEL + 60.0, LEVEL, -560.0],
		["outer_high", LEVEL, LEVEL + 60.0, -240.0],
	]:
		var alp_s := _make_alpine(mask_img, float(scfg[1]))
		var out_s := _make_outer(float(scfg[2]))
		var alp_sn := SurroundingsLoader.create_alpine(alp_s, scene)
		var out_sn := SurroundingsLoader.create(out_s, scene, alp_s)
		cam.position = Vector3(float(scfg[3]), LEVEL + 30.0, 0.0)
		cam.look_at(Vector3(ALP_MIN, LEVEL + 30.0, 0.0), Vector3.UP)
		light.look_at_from_position(
			cam.position + Vector3(0.0, 30.0, 0.0), Vector3(ALP_MIN, LEVEL + 30.0, 0.0), Vector3.UP
		)
		var s_lifted := await Common.capture(self)
		Common.save(s_lifted, "render_surroundings_" + scfg[0])
		_set_shadow_tex(alp_sn, none)
		_set_shadow_tex(out_sn, none)
		var s_unlifted := await Common.capture(self)
		var total := 0
		var gap_px := 0
		var s_one := PackedFloat64Array()
		var s_zero := PackedFloat64Array()
		for py in range(180, 540, 2):
			for px in range(100, 1180, 2):
				var at := Vector2(px + 0.5, py + 0.5)
				var dir := cam.project_ray_normal(at)
				if absf(dir.x) < 1e-4:
					continue
				var orig := cam.project_ray_origin(at)
				var t := (ALP_MIN - orig.x) / dir.x
				if t <= 0.0:
					continue
				var p := orig + dir * t
				if p.y < LEVEL + 8.0 or p.y > LEVEL + 52.0 or absf(p.z) >= 260.0:
					continue
				total += 1
				var dl := Common.lum(s_unlifted.get_pixel(px, py))
				if dl < MIN_LUM:
					gap_px += 1
					continue
				var ratio := Common.lum(s_lifted.get_pixel(px, py)) / dl
				if p.z > 20.0:
					s_one.append(ratio)
				elif p.z < -20.0:
					s_zero.append(ratio)
		var sm1 := _median(s_one)
		var sm0 := _median(s_zero)
		seam_stats[scfg[0]] = [gap_px, total, sm1, sm0]
		if total < 400 or gap_px != 0:
			failures.append("%s seam gap=%d/%dpx" % [scfg[0], gap_px, total])
		if (
			s_one.size() < 150
			or s_zero.size() < 150
			or is_nan(sm1)
			or is_nan(sm0)
			or absf(sm1 - LIFT) > LEVEL_TOL * LIFT
			or absf(sm0 - 1.0) > LEVEL_TOL
		):
			failures.append("%s seam lift one=%.3f zero=%.3f" % [scfg[0], sm1, sm0])
		alp_sn.queue_free()
		out_sn.queue_free()

	# 6. Non-rectangular per-1 km-tile cut_tiles mode (municipality without Alpine).
	var tile_grid := SurroundingsGrid.new()
	tile_grid.area = "render_tiles"
	tile_grid.columns = 21
	tile_grid.rows = 21
	tile_grid.spacing_m = 200.0
	tile_grid.lv95_box = {
		"e_min": 2610000.0, "e_max": 2614000.0, "n_min": 1090000.0, "n_max": 1094000.0
	}
	tile_grid.x_min = -2000.0
	tile_grid.z_min = -2000.0
	tile_grid.cut_tiles = PackedStringArray(["2611-1091", "2612-1091", "2611-1092"])
	tile_grid.heights = PackedFloat32Array()
	tile_grid.heights.resize(21 * 21)
	for r in 21:
		for c in 21:
			var e := 2610000.0 + c * 200.0
			var n := 1094000.0 - r * 200.0
			var in_l := (
				(e > 2611000.0 and e < 2613000.0 and n > 1091000.0 and n < 1092000.0)
				or (e > 2611000.0 and e < 2612000.0 and n >= 1092000.0 and n < 1093000.0)
			)
			tile_grid.heights[r * 21 + c] = NAN if in_l else LEVEL
	tile_grid.colour_texture = _solid_rgb(Color(GREY, GREY, GREY))
	tile_grid.shadows_texture = ImageTexture.create_from_image(mask_img)
	tile_grid.shadows_x0 = -2000.0
	tile_grid.shadows_z0 = -2000.0
	tile_grid.shadows_width_m = 4000.0
	tile_grid.shadows_depth_m = 4000.0
	var tile_node := SurroundingsLoader.create(tile_grid, scene)
	cam.position = Vector3(0.0, LEVEL + 2400.0, 0.0)
	cam.rotation = Vector3(-deg_to_rad(89.5), 0.0, 0.0)
	light.rotation = Vector3(-deg_to_rad(90.0), 0.0, 0.0)
	var tile_img := await Common.capture(self)
	Common.save(tile_img, "render_surroundings_cut_tiles")
	var t_hole := 0
	var t_concave := 0
	for py in range(0, tile_img.get_height(), STEP):
		for px in range(0, tile_img.get_width(), STEP):
			var at := Vector2(px + 0.5, py + 0.5)
			var dir := cam.project_ray_normal(at)
			if dir.y >= -0.01:
				continue
			var orig := cam.project_ray_origin(at)
			var p := orig + dir * ((LEVEL - orig.y) / dir.y)
			var lum := Common.lum(tile_img.get_pixel(px, py))
			if lum < MIN_LUM:
				continue
			var in_l_cut := (
				(p.x > -940.0 and p.x < 940.0 and p.z > 60.0 and p.z < 940.0)
				or (p.x > -940.0 and p.x < -60.0 and p.z > -940.0 and p.z <= 60.0)
			)
			if in_l_cut:
				t_hole += 1
			elif p.x > 60.0 and p.x < 940.0 and p.z > -940.0 and p.z < -60.0:
				t_concave += 1
	if t_hole != 0:
		failures.append("cut_tiles drew %d lit pixels inside L-cut" % t_hole)
	if t_concave < 200:
		failures.append("cut_tiles drew only %d lit pixels in concave uncut tile" % t_concave)
	tile_node.queue_free()

	var alp_sk_m: Array = skirt_meds.get("alpine_skirt", [NAN, NAN])
	var out_sk_m: Array = skirt_meds.get("outer_skirt", [NAN, NAN])
	var in_hi: Array = seam_stats.get("inner_high", [-1, 0, NAN, NAN])
	var out_hi: Array = seam_stats.get("outer_high", [-1, 0, NAN, NAN])
	var summary := (
		(
			"cut=%d/%dpx tile_cut=%d/%dpx lift_corr=%.4f alp_med=%.3f/%.3f out_med=%.3f/%.3f "
			+ "skirt_px=%d/%d alp_sk=%.3f/%.3f out_sk=%.3f/%.3f "
			+ "seam_gap=%d/%d,%d/%d rock_std=%.2f(snow=%.2f,flat=%.2f)"
		)
		% [
			hole_lit,
			outer_lit,
			t_hole,
			t_concave,
			corr,
			_median(alp_one),
			_median(alp_zero),
			_median(out_one),
			_median(out_zero),
			int(skirt_counts.get("alpine_skirt", 0)),
			int(skirt_counts.get("outer_skirt", 0)),
			alp_sk_m[0],
			alp_sk_m[1],
			out_sk_m[0],
			out_sk_m[1],
			in_hi[0],
			in_hi[1],
			out_hi[0],
			out_hi[1],
			rock_stats["std"],
			snow_stats["std"],
			flat_stats["std"],
		]
	)
	return Common.report("surroundings", failures, summary)
