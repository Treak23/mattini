extends GutTest
## GUT tests for Air Zermatt v0.4.0 World & Shaders:
## - Classic clay buildings + warm dim full-body night glow (no zermatt_chalet.gdshader)
## - zermatt_terrain.gdshader + per-chunk albedo PNG loading & vertex color fallback
## - mesh-water-f32-u32-le (24-byte river/lake) & glacial mineral alpine_water.gdshader
## - Default High quality, SDFGI disabled in all presets, incremental sky + uniform throttling
## - Pre-built colliders (no Infrastructure colliders, toggle disabled only), 0.38 m dark markers
## - Dark gondolas & Pendelbahns at night vs lit trains

var _tmp_dir := ""
var _loader: StylizedWorldLoader = null


func before_each() -> void:
	_tmp_dir = "/tmp/az_v040_world_test_%d" % Time.get_ticks_usec()
	DirAccess.make_dir_recursive_absolute(_tmp_dir)


func after_each() -> void:
	if _loader != null and is_instance_valid(_loader):
		_loader.free()
		_loader = null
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


func _write_water_bin_24(rel_path: String, verts: Array, tris: Array) -> Dictionary:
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
		buf.encode_float(at + 12, float(v[3]))  # u_bank
		buf.encode_float(at + 16, float(v[4]))  # v_flow_m
		buf[at + 20] = int(v[5])  # r = rapids
		buf[at + 21] = int(v[6])  # g
		buf[at + 22] = int(v[7])  # b
		buf[at + 23] = int(v[8])  # a (2=river, 5=lake)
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


func _build_v040_manifest(with_albedo: bool = true) -> String:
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
	if with_albedo:
		var alb := _write_albedo_png("terrain/r_near_albedo.png", 64, Color(0.32, 0.45, 0.28))
		for k in alb:
			t_near[k] = alb[k]

	var t_far := _write_mesh_bin_16(
		"terrain/r_far.bin",
		[
			[11300.0, 2400.0, -1600.0, 230, 240, 250, 1],
			[11400.0, 2400.0, -1600.0, 230, 240, 250, 1],
			[11400.0, 2400.0, -1500.0, 230, 240, 250, 1],
			[11300.0, 2400.0, -1500.0, 230, 240, 250, 1],
		],
		[[0, 2, 1], [0, 3, 2]],
	)
	t_far["region"] = "r_far"

	var rr_near := _write_water_bin_24(
		"roads_rivers/r_near.bin",
		[
			# River strip (a=2, rapids=180)
			[1350.0, 1620.2, -1560.0, -1.0, 0.0, 180, 68, 74, 2],
			[1360.0, 1620.2, -1560.0, 1.0, 0.0, 180, 68, 74, 2],
			[1360.0, 1619.8, -1540.0, 1.0, 20.0, 180, 68, 74, 2],
			[1350.0, 1619.8, -1540.0, -1.0, 20.0, 180, 68, 74, 2],
			# Lake triangle (a=5, rapids=0, u_bank=0..0.92)
			[1370.0, 1620.1, -1560.0, 0.0, 0.0, 0, 68, 74, 5],
			[1385.0, 1620.1, -1560.0, 0.92, 0.0, 0, 68, 74, 5],
			[1385.0, 1620.1, -1545.0, 0.92, 0.0, 0, 68, 74, 5],
		],
		[[0, 2, 1], [0, 3, 2], [4, 6, 5]],
	)
	rr_near["region"] = "r_near"

	var b_near := _write_mesh_bin_16(
		"buildings/r_near.bin",
		[
			# Wall (kind=0)
			[1350.0, 1620.0, -1550.0, 168, 120, 76, 0],
			[1360.0, 1620.0, -1550.0, 168, 120, 76, 0],
			[1360.0, 1628.0, -1550.0, 168, 120, 76, 0],
			# Roof (kind=3)
			[1350.0, 1628.0, -1550.0, 56, 60, 68, 3],
			[1360.0, 1628.0, -1550.0, 56, 60, 68, 3],
			[1355.0, 1631.0, -1554.0, 56, 60, 68, 3],
		],
		[[0, 1, 2], [3, 4, 5]],
	)
	b_near["region"] = "r_near"

	var br_near := _write_mesh_bin_16(
		"bridges/r_near.bin",
		[
			[1340.0, 1620.0, -1540.0, 92, 96, 104, 3],
			[1345.0, 1620.0, -1540.0, 92, 96, 104, 3],
			[1345.0, 1620.0, -1535.0, 92, 96, 104, 3],
		],
		[[0, 2, 1]],
	)
	br_near["region"] = "r_near"

	var inf_near := _write_mesh_bin_16(
		"infrastructure/r_near.bin",
		[
			[1365.0, 1660.0, -1565.0, 88, 94, 100, 1],
			[1366.0, 1660.0, -1565.0, 88, 94, 100, 1],
			[1366.0, 1665.0, -1565.0, 88, 94, 100, 1],
		],
		[[0, 1, 2]],
	)
	inf_near["region"] = "r_near"

	var trees_meta := _write_trees_bin(
		"stylized_trees.bin",
		[
			[1320.0, 1619.65, -1580.0, 18.06],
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
		"roads_rivers": {
			"format": "mesh-water-f32-u32-le",
			"chunks": [rr_near],
		},
		"surroundings": null,
		"buildings": {"format": "mesh-rgba-f32-u32-le", "chunks": [b_near]},
		"bridges": {"format": "mesh-rgba-f32-u32-le", "chunks": [br_near]},
		"infrastructure": {
			"format": "mesh-rgba-f32-u32-le",
			"chunks": [inf_near],
			"cable_marker_positions": [[1365.5, 1665.0, -1565.0]],
		},
		"trees": trees_meta,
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
					"id": "ggb_main",
					"name": "Gornergratbahn",
					"is_cog": true,
					"points": [
						[1300.0, 1620.0, -1500.0],
						[1600.0, 1750.0, -1700.0],
					],
				},
			],
			"gondola_routes": [
				{
					"id": "matterhorn_express",
					"name": "Matterhorn Express",
					"points": [
						[1250.0, 1640.0, -1450.0],
						[1050.0, 1880.0, -1100.0],
					],
				},
			],
			"pendelbahn_routes": [
				{
					"id": "klein_matterhorn",
					"name": "Klein Matterhorn 3S",
					"points": [
						[800.0, 2900.0, -500.0],
						[500.0, 3400.0, -200.0],
					],
				},
			],
		},
	}
	var m_path := _tmp_dir.path_join("manifest.json")
	var f := FileAccess.open(m_path, FileAccess.WRITE)
	f.store_string(JSON.stringify(manifest, "\t"))
	f.close()
	return m_path


func test_classic_clay_buildings_and_warm_dim_night_glow() -> void:
	assert_false(FileAccess.file_exists("res://shaders/zermatt_chalet.gdshader"))

	var m_path := _build_v040_manifest(true)
	_loader = StylizedWorldLoader.new()
	add_child_autofree(_loader)
	assert_true(_loader.load_world(m_path, true))

	var bldg := _loader.get_node_or_null("Buildings/r_near") as MeshInstance3D
	assert_not_null(bldg)
	var bmat := bldg.material_override as ShaderMaterial
	assert_not_null(bmat)
	assert_eq(bmat, _loader.get_building_material())
	assert_true(bmat.shader.code.contains("ROUGHNESS = 0.88"))
	assert_true(bmat.shader.code.contains("UV.x < 0.5 && abs(world_n.y) < 0.55"))
	assert_true(bmat.shader.code.contains("vec3(1.0, 0.66, 0.32)"))
	assert_true(bmat.shader.code.contains("mix(0.075, 0.145, b_hash)"))
	assert_true(bmat.shader.code.contains("EMISSION = vec3(0.0)"))

	var arrays := bldg.mesh.surface_get_arrays(0)
	var uvs: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV]
	assert_eq(uvs.size(), 6)
	# Wall face (kind=0) -> UV.x = 0.0; Roof face (kind=3) -> UV.x = 3.0
	assert_almost_eq(uvs[0].x, 0.0, 0.01)
	assert_almost_eq(uvs[3].x, 3.0, 0.01)


func test_terrain_albedo_png_loading_and_vertex_fallback() -> void:
	var m_path := _build_v040_manifest(true)
	var m := StylizedWorldManifest.from_manifest(m_path, true)
	assert_not_null(m)
	assert_eq(String(m.terrain_chunks[0]["albedo_file"]), "terrain/r_near_albedo.png")
	assert_eq(int(m.terrain_chunks[0]["albedo_width"]), 64)

	_loader = StylizedWorldLoader.new()
	add_child_autofree(_loader)
	assert_true(_loader.load_world(m_path, true))

	var near_inst := _loader.get_node_or_null("Terrain/r_near") as MeshInstance3D
	var far_inst := _loader.get_node_or_null("Terrain/r_far") as MeshInstance3D
	assert_not_null(near_inst)
	assert_not_null(far_inst)

	var near_mat := near_inst.material_override as ShaderMaterial
	var far_mat := far_inst.material_override as ShaderMaterial
	assert_not_null(near_mat)
	assert_not_null(far_mat)
	assert_true(bool(near_mat.get_shader_parameter("has_albedo_tex")))
	assert_false(bool(far_mat.get_shader_parameter("has_albedo_tex")))

	var tex := near_mat.get_shader_parameter("albedo_tex") as ImageTexture
	assert_not_null(tex)
	assert_eq(tex.get_width(), 64)
	assert_eq(
		near_mat.get_shader_parameter("albedo_rect"),
		Vector4(1000.0, -2000.0, 5000.0, 5000.0),
	)
	assert_true(near_mat.shader.code.contains("mix(smooth_n, face_n, 0.60)"))
	assert_true(near_mat.shader.code.contains("cross(dFdx(VERTEX), dFdy(VERTEX))"))
	assert_true(near_mat.shader.code.contains("OUTPUT_IS_SRGB"))

	# Corrupt albedo PNG byte -> manifest hash check rejects it
	var full_png := _tmp_dir.path_join("terrain/r_near_albedo.png")
	var bytes := FileAccess.get_file_as_bytes(full_png)
	bytes[bytes.size() - 1] = (bytes[bytes.size() - 1] + 1) % 256
	var fw := FileAccess.open(full_png, FileAccess.WRITE)
	fw.store_buffer(bytes)
	fw.close()
	var bad := StylizedWorldManifest.load_result(m_path, true)
	assert_null(bad["manifest"])
	assert_string_contains(String(bad["error"]), "SHA-256")


func test_glacial_water_24byte_format_and_shader() -> void:
	var m_path := _build_v040_manifest(false)
	var m := StylizedWorldManifest.from_manifest(m_path, true)
	assert_not_null(m)
	assert_eq(m.roads_rivers_format, StylizedWorldManifest.WATER_MESH_FORMAT)

	_loader = StylizedWorldLoader.new()
	add_child_autofree(_loader)
	assert_true(_loader.load_world(m_path, true))

	var rr := _loader.get_node_or_null("RoadsRivers/r_near") as MeshInstance3D
	assert_not_null(rr)
	assert_eq(rr.mesh.get_surface_count(), 1)
	assert_eq(rr.mesh.surface_get_name(0), "water")

	var arrays := rr.mesh.surface_get_arrays(0)
	var uvs: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV]
	var cols: PackedColorArray = arrays[Mesh.ARRAY_COLOR]
	assert_eq(uvs.size(), 7)
	# River vertex: u_bank=-1.0, v_flow_m=0.0, rapids=180/255, a=2/255
	assert_almost_eq(uvs[0].x, -1.0, 0.01)
	assert_almost_eq(uvs[1].y, 20.0, 0.01)
	assert_almost_eq(cols[0].r * 255.0, 180.0, 1.0)
	assert_almost_eq(cols[0].a * 255.0, 2.0, 0.5)
	# Lake vertex: u_bank=0.92, rapids=0, a=5/255
	assert_almost_eq(uvs[5].x, 0.92, 0.01)
	assert_almost_eq(cols[4].a * 255.0, 5.0, 0.5)

	var wmat := rr.mesh.surface_get_material(0) as ShaderMaterial
	assert_not_null(wmat)
	assert_true(wmat.shader.code.contains("depth_draw_always"))
	assert_true(wmat.shader.code.contains("cull_disabled"))
	assert_true(wmat.shader.code.contains("vec3(0.038, 0.078, 0.092)"))
	assert_true(wmat.shader.code.contains("vec3(0.095, 0.155, 0.168)"))
	assert_true(wmat.shader.code.contains("smoothstep(1.0, 0.68, abs(u_bank))"))
	assert_true(wmat.shader.code.contains("smoothstep(0.25, 0.70, v_rapids)"))


func test_default_high_zero_sdfgi_incremental_sky_prebuilt_colliders_and_dark_gondolas() -> void:
	var m_path := _build_v040_manifest(false)
	_loader = StylizedWorldLoader.new()
	add_child_autofree(_loader)
	assert_true(_loader.load_world(m_path, true))

	# CableMarkers: radius 0.38 (AABB size ~0.76) and emission_strength 0.0
	var markers := _loader.get_node_or_null("CableMarkers") as MultiMeshInstance3D
	assert_not_null(markers)
	var maabb := markers.multimesh.mesh.get_aabb()
	assert_almost_eq(maabb.size.x, 0.76, 0.05)
	var mmat := markers.material_override as ShaderMaterial
	assert_not_null(mmat)
	assert_almost_eq(float(mmat.get_shader_parameter("emission_strength")), 0.0, 0.001)

	# Prebuilt colliders: Terrain (2: r_near + r_far), Buildings (1), Bridges (1) -> total 4
	# Infrastructure colliders skipped!
	assert_eq(_loader.get_total_collidable_chunk_count(), 4)
	assert_eq(_loader.get_active_collider_count(), 3)
	var far_col := _loader.get_node_or_null("Terrain/Terrain_r_far_col") as StaticBody3D
	assert_not_null(far_col, "Far terrain collider should be pre-built at load_world()")
	var far_shape := far_col.get_child(0) as CollisionShape3D
	assert_true(far_shape.disabled)
	assert_null(_loader.get_node_or_null("Infrastructure/Infrastructure_r_near_col"))

	# Streaming only toggles disabled on existing prebuilt CollisionShape3D
	_loader.update_streaming(Vector3(11350.0, 2400.0, -1550.0))
	assert_eq(_loader.get_active_collider_count(), 1)
	assert_false(far_shape.disabled)
	assert_eq(_loader.get_node_or_null("Terrain/Terrain_r_far_col"), far_col)

	# Default High quality + SDFGI off in all presets + Incremental sky + throttle
	var dnc := _loader.setup_rtx_day_night()
	assert_eq(dnc.get_graphics_quality(), DayNightController.QUALITY_HIGH)
	assert_false(dnc.environment.sdfgi_enabled)
	assert_eq(dnc.environment.sky.process_mode, Sky.PROCESS_MODE_INCREMENTAL)
	for q in ["Ultra RTX", "High", "Performance"]:
		_loader.set_graphics_quality(q)
		assert_false(dnc.environment.sdfgi_enabled, "SDFGI must be disabled in %s" % q)

	# Throttle sky_material uniform updates unless sun elevation delta >= 0.03 deg
	dnc.set_time_of_day_hours(10.0)
	var dir_a: Vector3 = dnc.sky_material.get_shader_parameter("sun_direction")
	dnc.set_time_scale(1.0)
	dnc.set_time_passing(true)
	dnc._process(1.0)  # +0.00417 deg (< 0.03 deg) -> throttled
	var dir_b: Vector3 = dnc.sky_material.get_shader_parameter("sun_direction")
	assert_eq(dir_a, dir_b)
	dnc.set_time_scale(60.0)
	dnc._process(2.0)  # >= 0.03 deg -> updated
	var dir_c: Vector3 = dnc.sky_material.get_shader_parameter("sun_direction")
	assert_ne(dir_a, dir_c)

	# Dark gondolas & Pendelbahns at night vs lit trains
	dnc.set_preset("night")
	var anim := _loader.transit_animator
	assert_ne(anim.get_train_material(), anim.get_cable_cabin_material())
	assert_eq(anim.get_train_multimesh().material_override, anim.get_train_material())
	assert_eq(anim.get_gondola_multimesh().material_override, anim.get_cable_cabin_material())
	assert_eq(anim.get_pendelbahn_multimesh().material_override, anim.get_cable_cabin_material())
	assert_almost_eq(
		float(anim.get_train_material().get_shader_parameter("night_factor")), 1.0, 0.001
	)
	assert_almost_eq(
		float(anim.get_cable_cabin_material().get_shader_parameter("night_factor")), 0.0, 0.001
	)
	anim.set_night_factor(0.8)
	assert_almost_eq(
		float(anim.get_train_material().get_shader_parameter("night_factor")), 0.8, 0.001
	)
	assert_almost_eq(
		float(anim.get_cable_cabin_material().get_shader_parameter("night_factor")), 0.0, 0.001
	)
