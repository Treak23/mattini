extends GutTest
## M5 Slice 3 tests: SeasonController, dynamic winter snowline shaders,
## Heli-Ski Summit Drop (Job 5), Avalanche-Control Charge Drop (Job 6),
## WinchController 1..6 dispatch, and seasonal ShiftContractBoard manifests.

var _tmp_dir := ""


func before_each() -> void:
	_tmp_dir = "/tmp/az_m5_winter_test_%d" % Time.get_ticks_usec()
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


func _write_albedo_png(rel_path: String, width: int, col: Color) -> Dictionary:
	var full := _tmp_dir.path_join(rel_path)
	DirAccess.make_dir_recursive_absolute(full.get_base_dir())
	var img := Image.create(width, width, false, Image.FORMAT_RGB8)
	img.fill(col)
	assert_eq(img.save_png(full), OK)
	return {
		"albedo_file": rel_path,
		"albedo_sha256": FileAccess.get_sha256(full),
		"albedo_width": width,
		"albedo_rect_local": [1000.0, -2000.0, 5000.0, 5000.0],
	}


func _write_trees_bin(rel_path: String, records: Array) -> Dictionary:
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
		"format": "stylized-trees-f32x4-le",
		"sha256": FileAccess.get_sha256(full),
	}


func _build_winter_world_manifest() -> String:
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
	var alb := _write_albedo_png("terrain/r_near_albedo.png", 32, Color(0.32, 0.45, 0.28))
	for k in alb:
		t_near[k] = alb[k]

	var t_far := _write_mesh_bin_16(
		"terrain/r_far.bin",
		[
			[2300.0, 2400.0, -1600.0, 130, 135, 140, 0],
			[2400.0, 2400.0, -1600.0, 130, 135, 140, 0],
			[2400.0, 2400.0, -1500.0, 130, 135, 140, 0],
			[2300.0, 2400.0, -1500.0, 130, 135, 140, 0],
		],
		[[0, 2, 1], [0, 3, 2]],
	)
	t_far["region"] = "r_far"

	var b_near := _write_mesh_bin_16(
		"buildings/r_near.bin",
		[
			[1350.0, 1628.0, -1550.0, 56, 60, 68, 3],
			[1360.0, 1628.0, -1550.0, 56, 60, 68, 3],
			[1355.0, 1631.0, -1554.0, 56, 60, 68, 3],
		],
		[[0, 1, 2]],
	)
	b_near["region"] = "r_near"

	var trees_meta := _write_trees_bin(
		"stylized_trees.bin",
		[
			[1320.0, 1619.65, -1580.0, 18.06],
			[1335.0, 2260.0, -1590.0, 16.22],
		],
	)

	var manifest := {
		"schema": 1,
		"profile": "stylized_lowpoly",
		"attribution": "© swisstopo",
		"world_sha256": "a".repeat(64),
		"world": {
			"schema": 1,
			"crs": {"horizontal": "EPSG:2056", "vertical": "EPSG:5728"},
			"origin_lv95": {"e": 2623000.0, "n": 1096000.0},
			"height_offset_m": 0.0,
			"axes": {"x": "+e", "y": "+h", "z": "-n"},
		},
		"terrain": {
			"format": "mesh-rgba-f32-u32-le",
			"chunks": [t_near, t_far],
		},
		"roads_rivers": {"format": "mesh-rgba-f32-u32-le", "chunks": []},
		"surroundings": null,
		"buildings": {"format": "mesh-rgba-f32-u32-le", "chunks": [b_near]},
		"bridges": {"format": "mesh-rgba-f32-u32-le", "chunks": []},
		"infrastructure": {
			"format": "mesh-rgba-f32-u32-le",
			"chunks": [],
			"cable_marker_positions": [],
		},
		"trees": trees_meta,
		"landmarks": [
			{
				"elevation_m": 1620,
				"kind": "heliport",
				"local": [1371.77, 1620.55, -1574.69],
				"name": "Heliport Valley Base",
			},
		],
	}
	var m_path := _tmp_dir.path_join("manifest.json")
	var f := FileAccess.open(m_path, FileAccess.WRITE)
	f.store_string(JSON.stringify(manifest, "\t"))
	f.close()
	return m_path


func test_season_controller_presets_auto_career_and_snow_queries() -> void:
	var sc := SeasonController.new()
	add_child_autofree(sc)

	var emitted: Array[Dictionary] = []
	sc.season_changed.connect(
		func(season_id: String, snowline_m: float, winter_amt: float) -> void:
			emitted.append({
				"season_id": season_id,
				"snowline_m": snowline_m,
				"winter_amt": winter_amt,
			})
	)

	assert_eq(sc.active_season_id, "summer_autumn")
	assert_almost_eq(sc.snowline_elevation_m, 2950.0, 0.01)
	assert_almost_eq(sc.winter_amount, 0.0, 0.001)
	assert_almost_eq(sc.wind_gust_mult, 1.0, 0.001)
	assert_false(sc.is_snow_surface_at(Vector3(0.0, 1620.0, 0.0)))
	assert_false(sc.is_snow_surface_at(Vector3(0.0, 2800.0, 0.0)))
	assert_true(sc.is_snow_surface_at(Vector3(0.0, 3300.0, 0.0)))

	sc.set_season("early_winter")
	assert_eq(sc.active_season_id, "early_winter")
	assert_almost_eq(sc.snowline_elevation_m, 1850.0, 0.01)
	assert_almost_eq(sc.winter_amount, 0.55, 0.001)
	assert_almost_eq(sc.wind_gust_mult, 1.15, 0.001)
	assert_false(sc.is_snow_surface_at(Vector3(0.0, 1620.0, 0.0)))
	assert_true(sc.is_snow_surface_at(Vector3(0.0, 2400.0, 0.0)))

	sc.set_season("deep_winter")
	assert_eq(sc.active_season_id, "deep_winter")
	assert_almost_eq(sc.snowline_elevation_m, 900.0, 0.01)
	assert_almost_eq(sc.winter_amount, 1.0, 0.001)
	assert_almost_eq(sc.wind_gust_mult, 1.30, 0.001)
	assert_true(sc.is_snow_surface_at(Vector3(0.0, 1620.0, 0.0)))

	assert_eq(SeasonController.resolve_season_for_career_day(1), "summer_autumn")
	assert_eq(SeasonController.resolve_season_for_career_day(2), "summer_autumn")
	assert_eq(SeasonController.resolve_season_for_career_day(3), "early_winter")
	assert_eq(SeasonController.resolve_season_for_career_day(4), "early_winter")
	assert_eq(SeasonController.resolve_season_for_career_day(5), "deep_winter")
	assert_eq(SeasonController.resolve_season_for_career_day(9), "deep_winter")

	sc.set_season("auto_career", 1)
	assert_eq(sc.active_season_id, "summer_autumn")
	sc.set_career_day(4)
	assert_eq(sc.active_season_id, "early_winter")
	sc.set_career_day(6)
	assert_eq(sc.active_season_id, "deep_winter")
	assert_eq(emitted.size(), 5)


func test_dynamic_winter_snowline_shaders_and_world_materials() -> void:
	var terrain_shader := ResourceLoader.load("res://shaders/zermatt_terrain.gdshader") as Shader
	assert_not_null(terrain_shader)
	assert_true(terrain_shader.code.contains("uniform float snowline_elevation_m = 2950.0;"))
	assert_true(
		terrain_shader.code.contains("uniform float winter_amount : hint_range(0.0, 1.0) = 0.0;")
	)
	assert_true(terrain_shader.code.contains("vec3(0.93, 0.96, 1.0)"))
	assert_true(terrain_shader.code.contains("smoothstep(0.36, 0.56, slope)"))
	assert_true(terrain_shader.code.contains("snow_roughness"))

	var loader := StylizedWorldLoader.new()
	add_child_autofree(loader)
	var m_path := _build_winter_world_manifest()
	assert_true(loader.load_world(m_path, true))

	var pg := ProvingGroundBuilder.new()
	add_child_autofree(pg)

	# Verify summer defaults remain unchanged on load
	var terrain_far := loader.get_node_or_null("Terrain/r_far") as MeshInstance3D
	var terrain_near := loader.get_node_or_null("Terrain/r_near") as MeshInstance3D
	assert_not_null(terrain_far)
	assert_not_null(terrain_near)
	var t_mat := terrain_far.material_override as ShaderMaterial
	var chunk_mat := terrain_near.material_override as ShaderMaterial
	var b_mat := loader.get_building_material()
	var trees_mmi := loader.get_node_or_null("Trees/Trees_0_-1") as MultiMeshInstance3D
	assert_not_null(trees_mmi)
	var tree_mat := trees_mmi.material_override as ShaderMaterial
	assert_not_null(t_mat)
	assert_not_null(chunk_mat)
	assert_not_null(b_mat)
	assert_not_null(tree_mat)
	assert_true(b_mat.shader.code.contains("world_n.y > 0.45"))
	assert_true(tree_mat.shader.code.contains("snowline_elevation_m"))
	assert_almost_eq(float(t_mat.get_shader_parameter("snowline_elevation_m")), 2950.0, 0.01)
	assert_almost_eq(float(t_mat.get_shader_parameter("winter_amount")), 0.0, 0.001)

	var sc := SeasonController.new()
	add_child_autofree(sc)
	sc.set_season("deep_winter")
	sc.apply_to_world(loader, pg)

	assert_almost_eq(float(t_mat.get_shader_parameter("snowline_elevation_m")), 900.0, 0.01)
	assert_almost_eq(float(t_mat.get_shader_parameter("winter_amount")), 1.0, 0.001)
	assert_almost_eq(float(chunk_mat.get_shader_parameter("snowline_elevation_m")), 900.0, 0.01)
	assert_almost_eq(float(chunk_mat.get_shader_parameter("winter_amount")), 1.0, 0.001)
	assert_almost_eq(float(b_mat.get_shader_parameter("snowline_elevation_m")), 900.0, 0.01)
	assert_almost_eq(float(b_mat.get_shader_parameter("winter_amount")), 1.0, 0.001)
	assert_almost_eq(float(tree_mat.get_shader_parameter("snowline_elevation_m")), 900.0, 0.01)
	assert_almost_eq(float(tree_mat.get_shader_parameter("winter_amount")), 1.0, 0.001)

	var pg_tmat := pg.get_terrain_material()
	var pg_tree_mat := pg.get_tree_material()
	assert_not_null(pg_tmat)
	assert_not_null(pg_tree_mat)
	assert_almost_eq(float(pg_tmat.get_shader_parameter("snowline_elevation_m")), 900.0, 0.01)
	assert_almost_eq(float(pg_tmat.get_shader_parameter("winter_amount")), 1.0, 0.001)
	assert_almost_eq(float(pg_tree_mat.get_shader_parameter("winter_amount")), 1.0, 0.001)


func test_job_5_heli_ski_drop_state_machine_comfort_and_completion() -> void:
	var spawner := MissionSpawner.new()
	add_child_autofree(spawner)
	spawner.configure_proving_ground_defaults()

	var cargo := spawner.spawn_job(ProvingJobs.JobType.HELI_SKI_DROP)
	assert_null(cargo)

	var jobs := spawner.jobs
	assert_eq(jobs.active_job, ProvingJobs.JobType.HELI_SKI_DROP)
	assert_eq(jobs.active_rig_required, "none")
	assert_gte(jobs.heli_ski_drop_pos.y, 2800.0)
	assert_eq(jobs.stage, "TRANSIT_TO_SUMMIT")

	var radio_log: Array[String] = []
	jobs.radio_message.connect(func(msg: String) -> void: radio_log.append(msg))

	# HELI_SKI_DROP has zero G-load comfort decay (Component 4)
	jobs.update_job(0.5, {
		"heli_pos": jobs.valley_pad_pos + Vector3(0.0, 200.0, 0.0),
		"heli_vel": Vector3(18.0, 0.0, 0.0),
		"agl_m": 200.0,
		"g_load": 2.2,
		"bank_rate_deg_s": 70.0,
	})
	assert_almost_eq(jobs.comfort_score, 100.0, 0.001)

	# Too high AGL (> 2.2 m) at drop zone does NOT disembark skiers
	for _i in range(15):
		jobs.update_job(0.2, {
			"heli_pos": jobs.heli_ski_drop_pos + Vector3(5.0, 4.0, 0.0),
			"heli_vel": Vector3(0.4, 0.0, 0.0),
			"agl_m": 4.0,
			"g_load": 1.0,
			"bank_rate_deg_s": 0.0,
		})
	assert_eq(jobs.stage, "DISEMBARK_SKIERS")
	assert_eq(jobs.status, ProvingJobs.JobStatus.ACTIVE)
	assert_almost_eq(jobs.ski_drop_dwell_s, 0.0, 0.001)

	# Too fast (> 1.6 m/s) at low AGL does NOT disembark skiers
	jobs.update_job(0.5, {
		"heli_pos": jobs.heli_ski_drop_pos + Vector3(5.0, 1.5, 0.0),
		"heli_vel": Vector3(2.8, 0.0, 0.0),
		"agl_m": 1.5,
		"g_load": 1.0,
		"bank_rate_deg_s": 0.0,
	})
	assert_eq(jobs.status, ProvingJobs.JobStatus.ACTIVE)

	# Steady low hover within 24 m for 2.0 s completes Heli-Ski Summit Drop
	for _i in range(11):
		jobs.update_job(0.2, {
			"heli_pos": jobs.heli_ski_drop_pos + Vector3(8.0, 1.6, -6.0),
			"heli_vel": Vector3(0.6, 0.0, 0.3),
			"agl_m": 1.6,
			"g_load": 1.0,
			"bank_rate_deg_s": 0.0,
		})
	assert_eq(jobs.status, ProvingJobs.JobStatus.COMPLETED)
	assert_eq(jobs.stage, "COMPLETED")
	assert_false(radio_log.is_empty())


func test_job_6_avalanche_control_charge_blast_ring_and_completion() -> void:
	var spawner := MissionSpawner.new()
	add_child_autofree(spawner)
	spawner.configure_proving_ground_defaults()

	var charge := spawner.spawn_job(ProvingJobs.JobType.AVALANCHE_CONTROL)
	assert_not_null(charge)
	assert_almost_eq(charge.mass, 120.0, 0.1)
	assert_string_contains(charge.load_name, "Avalanche")

	var jobs := spawner.jobs
	assert_eq(jobs.active_job, ProvingJobs.JobType.AVALANCHE_CONTROL)
	assert_eq(jobs.stage, "PICKUP_HOOK")

	var detonations: Array[Vector3] = []
	jobs.avalanche_detonated.connect(func(pos: Vector3) -> void: detonations.append(pos))

	# 1. Hook charge canister at pickup pad
	for _i in range(17):
		jobs.update_job(0.1, {
			"probe_pos": spawner.pickup_zone.global_position,
			"probe_vel": Vector3.ZERO,
		})
	assert_true(jobs.load_hooked)
	assert_eq(jobs.stage, "TRANSIT_TO_BLAST_ZONE")

	# 2. Outside 8..40 m clearance (too low at 3 m, too high at 50 m) does NOT enter DROP_CHARGE
	jobs.update_job(0.2, {
		"heli_pos": jobs.avalanche_blast_pos + Vector3(0.0, 3.0, 0.0),
		"heli_vel": Vector3(0.5, 0.0, 0.0),
		"agl_m": 3.0,
	})
	assert_eq(jobs.stage, "TRANSIT_TO_BLAST_ZONE")
	jobs.update_job(0.2, {
		"heli_pos": jobs.avalanche_blast_pos + Vector3(0.0, 50.0, 0.0),
		"heli_vel": Vector3(0.5, 0.0, 0.0),
		"agl_m": 50.0,
	})
	assert_eq(jobs.stage, "TRANSIT_TO_BLAST_ZONE")

	# 3. Fly within 22 m horizontal at 8..40 m height -> DROP_CHARGE
	jobs.update_job(0.2, {
		"heli_pos": jobs.avalanche_blast_pos + Vector3(10.0, 20.0, -8.0),
		"heli_vel": Vector3(1.2, 0.0, 0.0),
		"agl_m": 20.0,
	})
	assert_eq(jobs.stage, "DROP_CHARGE")

	# 4. Detonate charge -> spawns procedural flat-shaded expanding Snow-Plume Blast Ring
	jobs.notify_load_unhooked(jobs.avalanche_blast_pos + Vector3(2.0, 1.0, 0.0))
	assert_true(jobs.charge_detonated)
	assert_eq(jobs.stage, "RETURN_TO_BASE")
	assert_eq(detonations.size(), 1)

	var blast_ring := spawner.get_last_blast_ring()
	assert_not_null(blast_ring)
	assert_eq(blast_ring.name, "SnowPlumeBlastRing")
	var ring_mesh := blast_ring.get_node_or_null("BlastRingMesh") as MeshInstance3D
	var puff0 := blast_ring.get_node_or_null("SnowPuff_0") as MeshInstance3D
	assert_not_null(ring_mesh)
	assert_not_null(puff0)
	var scale_before := ring_mesh.scale.x
	var puff_r_before := Vector2(puff0.position.x, puff0.position.z).length()
	spawner.step_blast_rings(0.8)
	assert_gt(ring_mesh.scale.x, scale_before)
	assert_gt(Vector2(puff0.position.x, puff0.position.z).length(), puff_r_before)

	# 5. Return to valley pad -> COMPLETED
	jobs.update_job(0.1, {
		"heli_pos": jobs.valley_pad_pos,
		"heli_vel": Vector3(0.3, 0.0, 0.1),
		"agl_m": 0.5,
	})
	assert_eq(jobs.status, ProvingJobs.JobStatus.COMPLETED)


func test_winch_controller_dispatch_1_to_6_and_winter_contracts() -> void:
	var wc := WinchController.new()
	add_child_autofree(wc)

	wc.dispatch_job(5)
	assert_eq(wc.mission_spawner.jobs.active_job, ProvingJobs.JobType.HELI_SKI_DROP)
	assert_eq(wc.mission_spawner.jobs.active_rig_required, "none")
	assert_almost_eq(wc.mission_spawner.jobs.required_cable_length_m, 0.0, 0.01)
	assert_null(wc.mission_spawner.get_active_cargo())

	wc.dispatch_job(6)
	assert_eq(wc.mission_spawner.jobs.active_job, ProvingJobs.JobType.AVALANCHE_CONTROL)
	assert_almost_eq(wc.active_rig.get_cable_length_m(), 14.0, 0.01)
	assert_not_null(wc.mission_spawner.get_active_cargo())

	var key5 := InputEventKey.new()
	key5.keycode = KEY_5
	key5.pressed = true
	wc._unhandled_input(key5)
	assert_eq(wc.mission_spawner.jobs.active_job, ProvingJobs.JobType.HELI_SKI_DROP)

	var key6 := InputEventKey.new()
	key6.keycode = KEY_6
	key6.pressed = true
	wc._unhandled_input(key6)
	assert_eq(wc.mission_spawner.jobs.active_job, ProvingJobs.JobType.AVALANCHE_CONTROL)

	var landmarks := [
		{
			"name": "Valley Base Heliport",
			"kind": "heliport",
			"elevation_m": 1620,
			"local": Vector3(1371.0, 1620.0, -1574.0),
		},
		{
			"name": "Hoernlihutte",
			"kind": "hut",
			"elevation_m": 3260,
			"local": Vector3(-1100.0, 3260.0, 1800.0),
		},
		{
			"name": "Theodulpass",
			"kind": "pass",
			"elevation_m": 3301,
			"local": Vector3(-400.0, 3301.0, 4100.0),
		},
		{
			"name": "Breithorn",
			"kind": "peak",
			"elevation_m": 4164,
			"local": Vector3(1100.0, 4164.0, 3900.0),
		},
	]

	var board := ShiftContractBoard.new()
	var summer_list := board.generate_daily_contracts(1, landmarks, {}, null, 6, 0, "summer_autumn")
	var summer_types := {}
	for c in summer_list:
		summer_types[int(c["job_type"])] = true
	assert_false(summer_types.has(ProvingJobs.JobType.HELI_SKI_DROP))
	assert_false(summer_types.has(ProvingJobs.JobType.AVALANCHE_CONTROL))

	for winter_id in ["early_winter", "deep_winter"]:
		var winter_list := board.generate_daily_contracts(4, landmarks, {}, null, 6, 0, winter_id)
		var winter_types := {}
		var rescue_titles: Array[String] = []
		for c in winter_list:
			var jt := int(c["job_type"])
			winter_types[jt] = true
			if jt == ProvingJobs.JobType.SIDE_HOIST_RESCUE:
				rescue_titles.append(String(c["title"]))
		assert_true(winter_types.has(ProvingJobs.JobType.HELI_SKI_DROP))
		assert_true(winter_types.has(ProvingJobs.JobType.AVALANCHE_CONTROL))
		assert_false(rescue_titles.is_empty())
		assert_true(
			rescue_titles[0].contains("Winter Glacier Rescue")
			or rescue_titles[0].contains("Winter Piste Rescue")
		)
