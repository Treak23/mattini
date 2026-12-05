extends GutTest
## M6 World, Winter, Peak-Bounce Lighting, Ski Pistes, and 4-Class Aerialways tests.

var _tmp_dir := ""


func before_each() -> void:
	_tmp_dir = "/tmp/az_m6_world_winter_%d" % Time.get_ticks_usec()
	DirAccess.make_dir_recursive_absolute(_tmp_dir)


func after_each() -> void:
	await get_tree().process_frame
	_remove_dir_recursive(_tmp_dir)


func _remove_dir_recursive(path: String) -> void:
	if path.is_empty() or not DirAccess.dir_exists_absolute(path):
		return
	var d := DirAccess.open(path)
	if d == null:
		return
	d.list_dir_begin()
	var entry_name := d.get_next()
	while not entry_name.is_empty():
		if entry_name != "." and entry_name != "..":
			var full := path.path_join(entry_name)
			if d.current_is_dir():
				_remove_dir_recursive(full)
			else:
				DirAccess.remove_absolute(full)
		entry_name = d.get_next()
	d.list_dir_end()
	DirAccess.remove_absolute(path)


func _write_mesh_bin_16(rel_path: String, verts: Array, tris: Array) -> Dictionary:
	var full := _tmp_dir.path_join(rel_path)
	DirAccess.make_dir_recursive_absolute(full.get_base_dir())
	var buf := PackedByteArray()
	buf.resize(verts.size() * 16 + tris.size() * 12)
	var bmin := Vector3(INF, INF, INF)
	var bmax := Vector3(-INF, -INF, -INF)
	for i in verts.size():
		var v: Array = verts[i]
		var p := Vector3(float(v[0]), float(v[1]), float(v[2]))
		bmin = bmin.min(p)
		bmax = bmax.max(p)
		var at := i * 16
		buf.encode_float(at + 0, p.x)
		buf.encode_float(at + 4, p.y)
		buf.encode_float(at + 8, p.z)
		buf[at + 12] = int(v[3])
		buf[at + 13] = int(v[4])
		buf[at + 14] = int(v[5])
		buf[at + 15] = int(v[6])
	var t_off := verts.size() * 16
	for t in tris.size():
		var tri: Array = tris[t]
		var at := t_off + t * 12
		buf.encode_u32(at + 0, int(tri[0]))
		buf.encode_u32(at + 4, int(tri[1]))
		buf.encode_u32(at + 8, int(tri[2]))
	var f := FileAccess.open(full, FileAccess.WRITE)
	f.store_buffer(buf)
	f.close()
	return {
		"bounds_local": {
			"max": [bmax.x, bmax.y, bmax.z],
			"min": [bmin.x, bmin.y, bmin.z],
		},
		"file": rel_path,
		"sha256": FileAccess.get_sha256(full),
		"triangles": tris.size(),
		"vertices": verts.size(),
	}


func _write_mesh_bin_24(rel_path: String, verts: Array, tris: Array) -> Dictionary:
	var full := _tmp_dir.path_join(rel_path)
	DirAccess.make_dir_recursive_absolute(full.get_base_dir())
	var buf := PackedByteArray()
	buf.resize(verts.size() * 24 + tris.size() * 12)
	var bmin := Vector3(INF, INF, INF)
	var bmax := Vector3(-INF, -INF, -INF)
	for i in verts.size():
		var v: Array = verts[i]
		var p := Vector3(float(v[0]), float(v[1]), float(v[2]))
		bmin = bmin.min(p)
		bmax = bmax.max(p)
		var at := i * 24
		buf.encode_float(at + 0, p.x)
		buf.encode_float(at + 4, p.y)
		buf.encode_float(at + 8, p.z)
		buf.encode_float(at + 12, float(v[3]))
		buf.encode_float(at + 16, float(v[4]))
		buf[at + 20] = int(v[5])
		buf[at + 21] = int(v[6])
		buf[at + 22] = int(v[7])
		buf[at + 23] = int(v[8])
	var t_off := verts.size() * 24
	for t in tris.size():
		var tri: Array = tris[t]
		var at := t_off + t * 12
		buf.encode_u32(at + 0, int(tri[0]))
		buf.encode_u32(at + 4, int(tri[1]))
		buf.encode_u32(at + 8, int(tri[2]))
	var f := FileAccess.open(full, FileAccess.WRITE)
	f.store_buffer(buf)
	f.close()
	return {
		"bounds_local": {
			"max": [bmax.x, bmax.y, bmax.z],
			"min": [bmin.x, bmin.y, bmin.z],
		},
		"file": rel_path,
		"sha256": FileAccess.get_sha256(full),
		"triangles": tris.size(),
		"vertices": verts.size(),
	}


func _write_f32x4_bin(rel_path: String, fmt: String, records: Array) -> Dictionary:
	var full := _tmp_dir.path_join(rel_path)
	DirAccess.make_dir_recursive_absolute(full.get_base_dir())
	var buf := PackedByteArray()
	buf.resize(records.size() * 16)
	for i in records.size():
		var r: Array = records[i]
		var at := i * 16
		buf.encode_float(at + 0, float(r[0]))
		buf.encode_float(at + 4, float(r[1]))
		buf.encode_float(at + 8, float(r[2]))
		buf.encode_float(at + 12, float(r[3]))
	var f := FileAccess.open(full, FileAccess.WRITE)
	f.store_buffer(buf)
	f.close()
	return {
		"count": records.size(),
		"file": rel_path,
		"format": fmt,
		"sha256": FileAccess.get_sha256(full),
	}


func _build_m6_manifest() -> String:
	var t_near := _write_mesh_bin_16(
		"terrain/r_near.bin",
		[
			[1300.0, 1620.0, -1600.0, 84, 118, 64, 0],
			[1400.0, 1620.0, -1600.0, 84, 118, 64, 0],
			[1400.0, 1620.0, -1500.0, 84, 118, 64, 0],
			[1300.0, 1620.0, -1500.0, 84, 118, 64, 0],
		],
		[[0, 2, 1], [0, 3, 2]],
	)
	t_near["region"] = "r_near"

	var rr_near := _write_mesh_bin_24(
		"roads_rivers/r_near.bin",
		[
			[1320.0, 1620.2, -1580.0, -1.0, 0.0, 40, 20, 10, 2],
			[1330.0, 1620.2, -1580.0, 1.0, 0.0, 40, 20, 10, 2],
			[1330.0, 1620.2, -1520.0, 1.0, 60.0, 40, 20, 10, 2],
			[1320.0, 1620.2, -1520.0, -1.0, 60.0, 40, 20, 10, 2],
		],
		[[0, 2, 1], [0, 3, 2]],
	)
	rr_near["region"] = "r_near"

	var b_near := _write_mesh_bin_16(
		"buildings/r_near.bin",
		[
			[1350.0, 1620.0, -1550.0, 168, 120, 76, 0],
			[1360.0, 1620.0, -1550.0, 168, 120, 76, 0],
			[1360.0, 1628.0, -1550.0, 168, 120, 76, 0],
		],
		[[0, 1, 2]],
	)
	b_near["region"] = "r_near"

	var piste_near := _write_mesh_bin_24(
		"pistes/r_near.bin",
		[
			[1340.0, 2200.0, -1560.0, -1.0, 0.0, 225, 52, 48, 1],
			[1362.0, 2200.0, -1560.0, 1.0, 0.0, 225, 52, 48, 1],
			[1362.0, 2140.0, -1440.0, 1.0, 134.0, 225, 52, 48, 1],
			[1340.0, 2140.0, -1440.0, -1.0, 134.0, 225, 52, 48, 1],
		],
		[[0, 2, 1], [0, 3, 2]],
	)
	piste_near["region"] = "r_near"

	var trees_meta := _write_f32x4_bin(
		"stylized_trees.bin",
		"stylized-trees-f32x4-le",
		[[1320.0, 1619.65, -1580.0, 18.06]],
	)
	var markers_meta := _write_f32x4_bin(
		"piste_markers.bin",
		"stylized-piste-markers-f32x4-le",
		[
			[1340.0, 2200.0, -1560.0, 0.0],
			[1362.0, 2180.0, -1510.0, 1.0],
			[1340.0, 2160.0, -1470.0, 2.0],
			[1362.0, 2140.0, -1440.0, 3.0],
		],
	)

	var manifest := {
		"schema": 1,
		"profile": "stylized_lowpoly",
		"attribution": "© swisstopo · © OpenStreetMap contributors",
		"world_sha256": "b".repeat(64),
		"world": {
			"schema": 1,
			"crs": {"horizontal": "EPSG:2056", "vertical": "EPSG:5728"},
			"origin_lv95": {"e": 2623000.0, "n": 1096000.0},
			"height_offset_m": 0.0,
			"axes": {"x": "+e", "y": "+h", "z": "-n"},
		},
		"terrain": {"format": "mesh-rgba-f32-u32-le", "chunks": [t_near]},
		"roads_rivers": {"format": "mesh-water-f32-u32-le", "chunks": [rr_near]},
		"surroundings": null,
		"buildings": {"format": "mesh-rgba-f32-u32-le", "chunks": [b_near]},
		"bridges": {"format": "mesh-rgba-f32-u32-le", "chunks": []},
		"infrastructure": {
			"format": "mesh-rgba-f32-u32-le",
			"chunks": [],
			"cable_marker_positions": [],
		},
		"trees": trees_meta,
		"pistes": {
			"format": "mesh-piste-f32-u32-le",
			"chunks": [piste_near],
			"map_polylines": [
				{
					"name": "Theodul Glacier",
					"difficulty": 1,
					"points": [[1351.0, 2200.0, -1560.0], [1351.0, 2140.0, -1440.0]],
				},
			],
		},
		"piste_markers": markers_meta,
		"landmarks": [
			{
				"elevation_m": 1620,
				"kind": "heliport",
				"local": [1371.77, 1620.55, -1574.69],
				"name": "Heliport Zermatt",
			},
		],
		"transit": {
			"rail_routes": [
				{
					"id": "mgb_1",
					"name": "MGB",
					"is_cog": false,
					"points": [[1300.0, 1610.0, -1600.0], [1500.0, 1612.0, -1400.0]],
				},
			],
			"pendelbahn_routes": [
				{
					"id": "pb_1",
					"name": "Furi-Trockener Steg",
					"points": [[0.0, 1873.0, 1500.0], [-1085.0, 2930.0, 4850.0]],
				},
			],
			"tricable_3s_routes": [
				{
					"id": "3s_1",
					"name": "3S Zermatt Trockener Steg-Klein Matterhorn",
					"points": [[-1085.0, 2930.0, 4850.0], [-440.0, 3828.0, 8450.0]],
				},
			],
			"gondola_routes": [
				{
					"id": "gond_1",
					"name": "Matterhorn-Express",
					"points": [[553.0, 1638.0, 44.0], [-263.0, 1873.0, 1498.0]],
				},
			],
			"chairlift_routes": [
				{
					"id": "chair_1",
					"name": "Furggsattel",
					"points": [[-1900.0, 2850.0, 5200.0], [-2401.0, 3369.0, 7173.0]],
				},
			],
		},
	}
	var m_path := _tmp_dir.path_join("manifest.json")
	var f := FileAccess.open(m_path, FileAccess.WRITE)
	f.store_string(JSON.stringify(manifest, "\t"))
	f.close()
	return m_path


func test_component_2_peak_bounce_sky_and_time_pause() -> void:
	var dnc := DayNightController.new()
	add_child_autofree(dnc)
	await get_tree().process_frame

	var env := dnc.environment
	assert_not_null(env)
	assert_almost_eq(env.ambient_light_sky_contribution, 0.86, 0.001)
	assert_almost_eq(env.ambient_light_color.r, 0.22, 0.01)
	assert_almost_eq(env.ambient_light_color.g, 0.28, 0.01)
	assert_almost_eq(env.ambient_light_color.b, 0.38, 0.01)
	assert_almost_eq(env.ambient_light_energy, 1.05, 0.001)
	assert_eq(env.sky.process_mode, Sky.PROCESS_MODE_INCREMENTAL)
	assert_almost_eq(float(dnc.sky_material.get_shader_parameter("exposure")), 1.0, 0.001)
	assert_gt(env.fog_height, 1800.0)
	assert_gt(env.fog_height_density, 0.0)

	var sky_shader := ResourceLoader.load(DayNightController.SKY_SHADER_PATH) as Shader
	assert_not_null(sky_shader)
	assert_true(sky_shader.code.contains("uniform float exposure : hint_range(0, 128) = 1.0;"))
	assert_true(sky_shader.code.contains("0.18"))
	assert_true(sky_shader.code.contains("alpine_cirrus_and_lenticular"))

	assert_not_null(dnc.peak_bounce_light)
	assert_false(dnc.peak_bounce_light.shadow_enabled)

	dnc.set_time_of_day_hours(8.0)
	dnc.set_winter_amount(0.0)
	var summer_0800 := dnc.peak_bounce_light.light_energy
	assert_gt(summer_0800, 0.5)

	dnc.set_winter_amount(1.0)
	var winter_0800 := dnc.peak_bounce_light.light_energy
	assert_almost_eq(winter_0800, summer_0800 * 1.38, 0.01)

	dnc.set_preset("alpenglow")
	assert_gt(dnc.peak_bounce_light.light_color.r, dnc.peak_bounce_light.light_color.b)

	dnc.set_preset("night")
	assert_almost_eq(dnc.peak_bounce_light.light_energy, 0.0, 0.001)
	assert_false(dnc.peak_bounce_light.visible)

	dnc.set_time_of_day_hours(8.0)
	dnc.set_time_paused(true)
	dnc.set_time_paused(true)
	assert_false(dnc.time_passing)
	var h_before := dnc.time_of_day_hours
	dnc._process(1.0)
	assert_almost_eq(dnc.time_of_day_hours, h_before, 0.0001)
	dnc.set_time_paused(false)
	dnc.set_time_paused(false)
	assert_true(dnc.time_passing)


func test_heliport_ops_stage_floodlights_markers_snow_and_title_cam() -> void:
	var stage := HeliportOpsStage.new()
	add_child_autofree(stage)
	var heliport_pos := Vector3(1371.77, 1620.55, -1574.69)
	stage.configure_stage(heliport_pos)
	await get_tree().process_frame

	var floods := stage.get_floodlights()
	assert_eq(floods.size(), 4)
	for spot in floods:
		assert_false(spot.shadow_enabled)
		assert_gt(spot.light_energy, 1.5)
	stage.set_night_factor(1.0)
	assert_gt(floods[0].light_energy, 5.0)

	var fato_markers := stage.find_child("FatoPerimeterMarkers", true, false)
	assert_not_null(fato_markers)

	assert_false(stage.is_snow_dressing_visible())
	stage.set_season_snowline(900.0, 1.0)
	assert_true(stage.is_snow_dressing_visible())
	stage.set_season_snowline(1850.0, 0.55)
	assert_false(stage.is_snow_dressing_visible())

	var title_cam := stage.get_stage_camera_transform("title")
	assert_almost_eq(float(title_cam["fov"]), 54.0, 0.01)
	var cam_xf := title_cam["transform"] as Transform3D
	var cam_fwd := -cam_xf.basis.z
	var to_matterhorn := (
		Vector3(-5951.13, 4477.56, 4327.06) - heliport_pos
	).normalized()
	assert_gt(Vector2(cam_fwd.x, cam_fwd.z).normalized().dot(
		Vector2(to_matterhorn.x, to_matterhorn.z).normalized()
	), 0.90)


func test_component_8a_8b_8c_8d_world_winter_pistes_and_aerialways() -> void:
	var sc := SeasonController.new()
	add_child_autofree(sc)
	sc.set_season(SeasonController.SEASON_DEEP_WINTER)
	assert_almost_eq(sc.snowline_elevation_m, 900.0, 0.01)
	assert_true(sc.is_snow_surface_at(Vector3(2994.0, 1424.0, -5805.0)))

	var terrain_shader := ResourceLoader.load("res://shaders/zermatt_terrain.gdshader") as Shader
	assert_false(terrain_shader.code.contains("!(v_mat_kind >= 1.5 && v_mat_kind < 2.5)"))
	assert_true(terrain_shader.code.contains("v_mat_kind"))
	assert_true(terrain_shader.code.contains("crev_slot"))
	assert_true(terrain_shader.code.contains("sparkle"))
	assert_true(terrain_shader.code.contains("vec3(0.42, 0.46, 0.52)"))
	assert_true(terrain_shader.code.contains("vec3(0.76, 0.85, 0.96)"))
	assert_true(terrain_shader.code.contains("vec3(0.82, 0.90, 0.98)"))
	assert_true(terrain_shader.code.contains("0.14"))
	assert_true(terrain_shader.code.contains("0.72"))

	var water_shader := ResourceLoader.load("res://shaders/alpine_water.gdshader") as Shader
	assert_true(water_shader.code.contains("uniform float snowline_elevation_m"))
	assert_true(water_shader.code.contains("uniform float winter_amount"))
	assert_true(water_shader.code.contains("vec3(0.92, 0.95, 0.99)"))
	assert_true(water_shader.code.contains("vec3(0.73, 0.85, 0.95)"))

	var m_path := _build_m6_manifest()
	var stage := HeliportOpsStage.new()
	add_child_autofree(stage)
	stage.configure_stage(Vector3(1371.77, 1620.55, -1574.69))

	var loader := StylizedWorldLoader.new()
	add_child_autofree(loader)
	loader.heliport_ops_stage = stage
	assert_true(loader.load_world(m_path, true))
	var dnc := loader.setup_rtx_day_night()

	# Summer: ski pistes & markers hidden
	var piste_root := loader.get_node_or_null("SkiPistes") as Node3D
	var markers_mmi := loader.get_node_or_null("PisteMarkers") as MultiMeshInstance3D
	assert_not_null(piste_root)
	assert_not_null(markers_mmi)
	assert_false(piste_root.visible)
	assert_false(markers_mmi.visible)
	assert_eq(markers_mmi.multimesh.instance_count, 4)
	assert_eq(loader.manifest.piste_map_polylines.size(), 1)

	# Deep Winter: water, prop, piste, DayNightController, and HeliportOpsStage updated
	sc.apply_to_world(loader, null)
	assert_true(piste_root.visible)
	assert_true(markers_mmi.visible)
	assert_true(stage.is_snow_dressing_visible())
	assert_almost_eq(dnc.get_winter_amount(), 1.0, 0.001)
	assert_almost_eq(
		float(loader.get_water_material().get_shader_parameter("snowline_elevation_m")),
		900.0,
		0.01,
	)
	assert_almost_eq(
		float(loader.get_water_material().get_shader_parameter("winter_amount")),
		1.0,
		0.001,
	)
	assert_almost_eq(
		float(loader._prop_material.get_shader_parameter("winter_amount")),
		1.0,
		0.001,
	)
	assert_almost_eq(
		float(loader._piste_material.get_shader_parameter("winter_amount")),
		1.0,
		0.001,
	)

	# 4-Class Zermatt Aerialways
	var anim := loader.transit_animator
	assert_not_null(anim)
	var counts := anim.get_route_counts()
	assert_eq(counts["rail"], 1)
	assert_eq(counts["pendelbahn"], 1)
	assert_eq(counts["tricable_3s"], 1)
	assert_eq(counts["gondola"], 1)
	assert_eq(counts["chairlift"], 1)

	var mmi_3s := anim.get_tricable_3s_multimesh()
	var mmi_chair := anim.get_chairlift_multimesh()
	var mmi_gond := anim.get_gondola_multimesh()
	var mmi_pendel := anim.get_pendelbahn_multimesh()
	assert_not_null(mmi_3s)
	assert_not_null(mmi_chair)
	assert_not_null(mmi_gond)
	assert_not_null(mmi_pendel)
	assert_almost_eq(TransitAnimator.GONDOLA_LATERAL_OFFSET_M, 1.4, 0.001)
	assert_almost_eq(TransitAnimator.CHAIRLIFT_LATERAL_OFFSET_M, 1.4, 0.001)
	assert_almost_eq(TransitAnimator.PENDELBAHN_LATERAL_OFFSET_M, 3.2, 0.001)

	var p3s := TransitAnimator.get_buffered_position(mmi_3s, 0)
	var pch := TransitAnimator.get_buffered_position(mmi_chair, 0)
	anim.advance(2.5)
	assert_gt(TransitAnimator.get_buffered_position(mmi_3s, 0).distance_to(p3s), 1.0)
	assert_gt(TransitAnimator.get_buffered_position(mmi_chair, 0).distance_to(pch), 1.0)

	# 8D Alpine visuals: pure matte clay buildings (no windows), 5-whorl spruce, MSAA + FXAA
	var bldg_mat := loader.get_building_material()
	assert_not_null(bldg_mat)
	var bldg_code := bldg_mat.shader.code
	assert_true(bldg_code.contains("ALBEDO = v_col"))
	assert_true(bldg_code.contains("uniform float winter_amount"))
	assert_true(bldg_code.contains("uniform float snowline_elevation_m"))
	assert_true(bldg_code.contains("uniform float night_factor"))
	assert_true(
		bldg_code.contains("EMISSION = mix(v_col, vec3(1.0, 0.66, 0.32), 0.65) * night_factor")
	)
	assert_almost_eq(float(bldg_mat.get_shader_parameter("winter_amount")), 1.0, 0.001)
	dnc.set_preset("night")
	assert_gt(float(bldg_mat.get_shader_parameter("night_factor")), 0.9)
	assert_false(bldg_code.contains("glass_mask"))
	assert_false(bldg_code.contains("not_mullion"))
	assert_false(bldg_code.contains("mullion"))
	assert_false(bldg_code.contains("timber_plank"))
	assert_false(bldg_code.contains("plinth_band"))
	assert_false(bldg_code.contains("slate_u"))
	assert_false(bldg_code.contains("in_frame"))
	assert_false(bldg_code.contains("bay_has_win"))
	var tree_mesh := StylizedProps.build_tree_mesh()
	assert_gt(tree_mesh.get_faces().size(), 120)
	var cfg := ConfigFile.new()
	assert_eq(cfg.load("res://project.godot"), OK)
	assert_eq(int(cfg.get_value("rendering", "anti_aliasing/quality/msaa_3d", 0)), 2)
	assert_eq(int(cfg.get_value("rendering", "anti_aliasing/quality/screen_space_aa", 0)), 1)


func test_real_manifest_pistes_and_4class_aerialways_when_present() -> void:
	var real_path := "res://assets/generated/manifest.json"
	if not FileAccess.file_exists(real_path):
		pass_test("Generated manifest not present in isolated worktree")
		return
	var m := StylizedWorldManifest.from_manifest(real_path, true)
	assert_not_null(m)
	assert_string_contains(m.attribution, "© swisstopo")
	assert_string_contains(m.attribution, "© OpenStreetMap contributors")
	assert_gt(m.piste_chunks.size(), 0)
	assert_gt(m.piste_map_polylines.size(), 0)
	assert_gt(int(m.piste_markers.get("count", 0)), 0)

	var anim := TransitAnimator.new()
	add_child_autofree(anim)
	anim.load_from_manifest_dict(m.transit)
	var counts := anim.get_route_counts()
	assert_eq(counts["rail"], 6)
	assert_eq(counts["pendelbahn"], 7)
	assert_eq(counts["tricable_3s"], 2)
	assert_eq(counts["gondola"], 7)
	assert_eq(counts["chairlift"], 9)


func test_hut_marker_has_no_concrete_slab_and_surroundings_binds_albedo() -> void:
	var sur_mesh := _write_mesh_bin_16(
		"stylized_surroundings.bin",
		[
			[-2000.0, 2400.0, -2000.0, 90, 110, 70, 0],
			[2000.0, 2400.0, -2000.0, 90, 110, 70, 0],
			[2000.0, 2400.0, 2000.0, 90, 110, 70, 0],
			[-2000.0, 2400.0, 2000.0, 90, 110, 70, 0],
		],
		[[0, 2, 1], [0, 3, 2]],
	)
	sur_mesh["format"] = "mesh-rgba-f32-u32-le"
	var sur_img := Image.create(16, 16, false, Image.FORMAT_RGB8)
	sur_img.fill(Color(0.28, 0.42, 0.24))
	var jpg_path := _tmp_dir.path_join("stylized_surroundings_albedo.jpg")
	assert_eq(sur_img.save_jpg(jpg_path, 0.9), OK)
	sur_mesh["albedo_file"] = "stylized_surroundings_albedo.jpg"
	sur_mesh["albedo_rect_local"] = [-2000.0, -2000.0, 4000.0, 4000.0]

	var m_path := _build_m6_manifest()
	var parsed: Variant = JSON.parse_string(FileAccess.get_file_as_string(m_path))
	assert_typeof(parsed, TYPE_DICTIONARY)
	var manifest: Dictionary = parsed
	manifest["surroundings"] = sur_mesh
	(manifest["landmarks"] as Array).append({
		"elevation_m": 2885,
		"kind": "hut",
		"local": [1400.0, 2885.0, -1500.0],
		"name": "Hörnlihütte",
	})
	var f := FileAccess.open(m_path, FileAccess.WRITE)
	f.store_string(JSON.stringify(manifest, "\t"))
	f.close()

	var loader := StylizedWorldLoader.new()
	add_child_autofree(loader)
	assert_true(loader.load_world(m_path, true))

	# Hut pad keeps StaticBody3D + 8x2x8 box but swaps 12x12 slab for a 2.2 m stake
	assert_eq(loader.hut_pads.size(), 1)
	var pads := loader.get_node_or_null("Helipads")
	assert_not_null(pads)
	var hut_pad := pads.get_node_or_null("HutPad_00") as StaticBody3D
	assert_not_null(hut_pad)
	var col_shape: CollisionShape3D = null
	var marker_mesh: MeshInstance3D = null
	for child in hut_pad.get_children():
		if child is CollisionShape3D:
			col_shape = child as CollisionShape3D
		elif child is MeshInstance3D:
			marker_mesh = child as MeshInstance3D
	assert_not_null(col_shape)
	var box := col_shape.shape as BoxShape3D
	assert_not_null(box)
	assert_almost_eq(box.size.x, 8.0, 0.01)
	assert_almost_eq(box.size.y, 2.0, 0.01)
	assert_almost_eq(box.size.z, 8.0, 0.01)
	assert_almost_eq(col_shape.position.y, -1.0, 0.01)
	assert_not_null(marker_mesh)
	assert_true(marker_mesh.position.is_equal_approx(Vector3(4.2, 0.0, -4.2)))
	var aabb := marker_mesh.mesh.get_aabb()
	assert_lt(aabb.size.x, 1.5)
	assert_lt(aabb.size.z, 1.5)
	assert_lt(aabb.size.y, 3.0)

	# Surroundings binds satellite JPEG albedo ShaderMaterial and receives winter_amount updates
	var sur_inst := loader.get_node_or_null("Surroundings") as MeshInstance3D
	assert_not_null(sur_inst)
	var sur_mat := sur_inst.material_override as ShaderMaterial
	assert_not_null(sur_mat)
	assert_true(bool(sur_mat.get_shader_parameter("has_albedo_tex")))
	assert_not_null(sur_mat.get_shader_parameter("albedo_tex"))
	assert_true(
		(sur_mat.get_shader_parameter("albedo_rect") as Vector4).is_equal_approx(
			Vector4(-2000.0, -2000.0, 4000.0, 4000.0)
		)
	)
	var sc := SeasonController.new()
	add_child_autofree(sc)
	sc.set_season(SeasonController.SEASON_DEEP_WINTER)
	sc.apply_to_world(loader, null)
	assert_almost_eq(float(sur_mat.get_shader_parameter("winter_amount")), 1.0, 0.001)
