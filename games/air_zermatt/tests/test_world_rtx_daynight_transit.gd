extends GutTest
## GUT tests for Air Zermatt v0.3.0: Walliser chalets, HeightMapShape3D colliders,
## DayNightController + Ultra RTX, alpine_water.gdshader, and TransitAnimator.

var _tmp_dir := ""
var _loader: StylizedWorldLoader = null


func before_each() -> void:
	_tmp_dir = "/tmp/az_v030_rtx_test_%d" % Time.get_ticks_usec()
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


func _write_chalet_bin_24(rel_path: String, verts: Array, tris: Array) -> Dictionary:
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
		buf.encode_float(at + 12, float(v[3]))  # u_m
		buf.encode_float(at + 16, float(v[4]))  # h_rel_m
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


func _write_col_grid(
	rel_path: String, side: int, spacing_m: float, center: Vector3, heights: PackedFloat32Array
) -> Dictionary:
	var full := _tmp_dir.path_join(rel_path)
	DirAccess.make_dir_recursive_absolute(full.get_base_dir())
	var buf := heights.to_byte_array()
	var f := FileAccess.open(full, FileAccess.WRITE)
	f.store_buffer(buf)
	f.close()
	return {
		"col_file": rel_path,
		"col_sha256": FileAccess.get_sha256(full),
		"col_side": side,
		"col_spacing_m": spacing_m,
		"col_center_local": [center.x, center.y, center.z],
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


func _build_v030_fixture_manifest(
	use_chalet_24: bool = true,
	with_col_grid: bool = true,
) -> String:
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
	if with_col_grid:
		var side := 11
		var heights := PackedFloat32Array()
		heights.resize(side * side)
		for r in side:
			for c in side:
				heights[r * side + c] = 20.0 + float(c) * 1.5 + float(r) * 0.5
		var col_meta := _write_col_grid(
			"terrain/r_near_col.f32",
			side,
			10.0,
			Vector3(1350.0, 1600.0, -1550.0),
			heights,
		)
		for k in col_meta:
			t_near[k] = col_meta[k]

	var rr_near := _write_mesh_bin_16(
		"roads_rivers/r_near.bin",
		[
			[1320.0, 1620.16, -1580.0, 148, 144, 136, 3],
			[1330.0, 1620.16, -1580.0, 148, 144, 136, 3],
			[1330.0, 1620.16, -1570.0, 148, 144, 136, 3],
			[1350.0, 1620.14, -1560.0, 42, 140, 160, 2],
			[1360.0, 1620.14, -1560.0, 42, 140, 160, 2],
			[1360.0, 1620.14, -1550.0, 42, 140, 160, 2],
		],
		[[0, 2, 1], [3, 5, 4]],
	)
	rr_near["region"] = "r_near"

	var b_near: Dictionary
	var b_fmt: String
	if use_chalet_24:
		b_fmt = "mesh-chalet-f32-u32-le"
		b_near = _write_chalet_bin_24(
			"buildings/r_near.bin",
			[
				# Chalet wall (archetype=0, u_m=0..10, h_rel_m=0..9)
				[1350.0, 1620.0, -1550.0, 0.0, 0.0, 168, 120, 76, 0],
				[1360.0, 1620.0, -1550.0, 10.0, 0.0, 168, 120, 76, 0],
				[1360.0, 1629.0, -1550.0, 10.0, 9.0, 168, 120, 76, 0],
				# Grand Hotel wall (archetype=1)
				[1370.0, 1620.0, -1550.0, 0.0, 0.0, 210, 200, 180, 1],
				[1382.0, 1620.0, -1550.0, 12.0, 0.0, 210, 200, 180, 1],
				[1382.0, 1634.0, -1550.0, 12.0, 14.0, 210, 200, 180, 1],
				# Quartzite gable roof (h_rel_m=-1.0, archetype=10)
				[1350.0, 1629.0, -1550.0, 0.0, -1.0, 64, 68, 74, 10],
				[1360.0, 1629.0, -1550.0, 10.0, -1.0, 64, 68, 74, 10],
				[1355.0, 1632.0, -1554.0, 5.0, -1.0, 64, 68, 74, 10],
			],
			[[0, 1, 2], [3, 4, 5], [6, 7, 8]],
		)
	else:
		b_fmt = "mesh-f32-u32-le"
		b_near = _write_mesh_bin_16(
			"buildings/r_near.bin",
			[
				[1350.0, 1620.0, -1550.0, 168, 120, 76, 0],
				[1360.0, 1620.0, -1550.0, 168, 120, 76, 0],
				[1355.0, 1628.0, -1555.0, 56, 60, 68, 3],
			],
			[[0, 1, 2]],
		)
	b_near["region"] = "r_near"

	var trees_meta := _write_trees_bin(
		"stylized_trees.bin",
		[
			[1320.0, 1619.65, -1580.0, 18.06],
			[1330.0, 1619.65, -1590.0, 22.38],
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
			"chunks": [t_near],
		},
		"roads_rivers": {
			"format": "mesh-rgba-f32-u32-le",
			"chunks": [rr_near],
		},
		"surroundings": null,
		"buildings": {"format": b_fmt, "chunks": [b_near]},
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
				"name": "Heliport Zermatt",
			},
		],
		"transit": {
			"rail_routes": [
				{
					"id": "ggb_main",
					"name": "Gornergratbahn",
					"is_cog": true,
					"length_m": 600.0,
					"points": [
						[1300.0, 1620.0, -1500.0],
						[1600.0, 1750.0, -1700.0],
						[1900.0, 1900.0, -1900.0],
					],
				},
				{
					"id": "mgb_valley",
					"name": "Matterhorn Gotthard Bahn",
					"is_cog": false,
					"length_m": 500.0,
					"points": [
						[1200.0, 1605.0, -1200.0],
						[1340.0, 1618.0, -1680.0],
					],
				},
			],
			"gondola_routes": [
				{
					"id": "matterhorn_express",
					"name": "Matterhorn Express",
					"length_m": 450.0,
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
					"length_m": 520.0,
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


func test_chalet_24byte_and_16byte_parsing_and_shader_uniforms() -> void:
	var m_path := _build_v030_fixture_manifest(false, false)
	var m := StylizedWorldManifest.from_manifest(m_path, true)
	assert_not_null(m)
	assert_eq(m.buildings_format, StylizedWorldManifest.MESH_LEGACY_FORMAT)

	_loader = StylizedWorldLoader.new()
	add_child_autofree(_loader)
	assert_true(_loader.load_world(m_path, true))

	var bldg_inst := _loader.get_node_or_null("Buildings/r_near") as MeshInstance3D
	assert_not_null(bldg_inst)
	var smat := bldg_inst.material_override as ShaderMaterial
	assert_not_null(smat)
	assert_not_null(smat.shader)
	assert_true(smat.shader.code.contains("uniform float night_factor"))
	assert_false(smat.shader.code.contains("global uniform"))
	assert_true(smat.shader.code.contains("cross(dFdx(VERTEX), dFdy(VERTEX))"))
	assert_true(smat.shader.code.contains("ROUGHNESS = 0.88"))

	var arrays := bldg_inst.mesh.surface_get_arrays(0)
	var uvs: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV]
	assert_eq(uvs.size(), 3)
	assert_almost_eq(uvs[0].x, 0.0, 0.01)

	# Also verify backwards-compatible 24-byte `mesh-chalet-f32-u32-le` parses cleanly
	var chalet_path := _build_v030_fixture_manifest(true, false)
	var m24 := StylizedWorldManifest.from_manifest(chalet_path, true)
	assert_not_null(m24)
	assert_eq(m24.buildings_format, StylizedWorldManifest.CHALET_MESH_FORMAT)
	assert_true(_loader.load_world(chalet_path, true))
	var bldg24 := _loader.get_node_or_null("Buildings/r_near") as MeshInstance3D
	assert_not_null(bldg24)
	var arrays24 := bldg24.mesh.surface_get_arrays(0)
	var uvs24: PackedVector2Array = arrays24[Mesh.ARRAY_TEX_UV]
	assert_eq(uvs24.size(), 9)
	assert_almost_eq(uvs24[0].x, 0.0, 0.01)
	assert_almost_eq(uvs24[6].x, 10.0, 0.01)


func test_heightmap_shape3d_collider_loading_and_jolt_raycast() -> void:
	var m_path := _build_v030_fixture_manifest(true, true)
	_loader = StylizedWorldLoader.new()
	add_child_autofree(_loader)
	assert_true(_loader.load_world(m_path, true))
	await get_tree().physics_frame
	await get_tree().physics_frame

	assert_eq(_loader.get_active_heightmap_collider_count(), 1)
	var col_body := _loader.get_node_or_null("Terrain/Terrain_r_near_col") as StaticBody3D
	assert_not_null(col_body)
	var col_shape := col_body.get_child(0) as CollisionShape3D
	assert_true(col_shape.shape is HeightMapShape3D)
	assert_eq(col_shape.scale, Vector3(10.0, 1.0, 10.0))

	# Center cell (c=5, r=5): 1600 + 20 + 5*1.5 + 5*0.5 = 1630.0
	var sampled_center := _loader.sample_height_at(1350.0, -1550.0)
	assert_almost_eq(sampled_center, 1630.0, 0.25)

	# Without col_file, Terrain cleanly falls back to ConcavePolygonShape3D
	var fallback_path := _build_v030_fixture_manifest(true, false)
	assert_true(_loader.load_world(fallback_path, true))
	assert_eq(_loader.get_active_heightmap_collider_count(), 0)
	assert_gt(_loader.get_active_collider_count(), 0)


func test_day_night_controller_presets_stars_rtx_and_night_materials() -> void:
	var m_path := _build_v030_fixture_manifest(true, false)
	_loader = StylizedWorldLoader.new()
	add_child_autofree(_loader)
	assert_true(_loader.load_world(m_path, true))

	var dnc := _loader.setup_rtx_day_night()
	assert_not_null(dnc)
	assert_almost_eq(dnc.time_of_day_hours, 9.5, 0.01)
	assert_true(dnc.time_passing)
	assert_almost_eq(dnc.time_scale, 60.0, 0.01)
	assert_eq(dnc.get_graphics_quality(), DayNightController.QUALITY_HIGH)

	# Default High Environment assertions (SDFGI disabled in all presets)
	var env := dnc.environment
	assert_not_null(env)
	assert_eq(env.tonemap_mode, Environment.TONE_MAPPER_AGX)
	assert_false(env.sdfgi_enabled)
	assert_true(env.ssao_enabled)
	assert_false(env.ssil_enabled)
	assert_true(env.ssr_enabled)
	assert_false(env.volumetric_fog_enabled)
	assert_true(env.glow_enabled)

	# Physical sky + starfield texture + incremental sky mode
	assert_not_null(dnc.sky_material)
	assert_not_null(dnc.star_texture)
	assert_eq(env.sky.process_mode, Sky.PROCESS_MODE_INCREMENTAL)
	assert_true(dnc.sky_material.shader.code.contains("shader_type sky;"))

	# Presets & night_factor material updates
	assert_true(_loader.set_time_preset("noon"))
	assert_almost_eq(dnc.night_factor, 0.0, 0.001)
	assert_gt(dnc.sun_elevation_deg, 45.0)
	assert_true(dnc.sun_light.visible)

	assert_true(_loader.set_time_preset("alpenglow"))
	assert_gt(dnc.sun_elevation_deg, -2.0)
	assert_lt(dnc.sun_elevation_deg, 6.0)
	assert_gt(dnc.night_factor, 0.1)

	assert_true(_loader.set_time_preset("night"))
	assert_lt(dnc.sun_elevation_deg, -12.0)
	assert_almost_eq(dnc.night_factor, 1.0, 0.001)
	assert_false(dnc.sun_light.visible)
	assert_true(dnc.moon_light.visible)

	var bldg_nf: Variant = _loader.get_building_material().get_shader_parameter("night_factor")
	var water_nf: Variant = _loader.get_water_material().get_shader_parameter("night_factor")
	var train_nf: Variant = (
		_loader.transit_animator.get_train_material().get_shader_parameter("night_factor")
	)
	var cable_nf: Variant = (
		_loader.transit_animator.get_cable_cabin_material().get_shader_parameter("night_factor")
	)
	assert_almost_eq(float(bldg_nf), 1.0, 0.001)
	assert_almost_eq(float(water_nf), 1.0, 0.001)
	assert_almost_eq(float(train_nf), 1.0, 0.001)
	assert_almost_eq(float(cable_nf), 0.0, 0.001)

	# Quality switcher (SDFGI disabled in all presets)
	_loader.set_graphics_quality("High")
	assert_eq(_loader.get_graphics_quality(), "High")
	assert_false(env.sdfgi_enabled)
	assert_true(env.ssao_enabled)
	assert_false(env.volumetric_fog_enabled)

	_loader.set_graphics_quality("Performance")
	assert_eq(_loader.get_graphics_quality(), "Performance")
	assert_false(env.sdfgi_enabled)
	assert_false(env.ssao_enabled)
	assert_false(env.glow_enabled)

	_loader.set_graphics_quality("Ultra RTX")
	assert_false(env.sdfgi_enabled)
	assert_true(env.ssil_enabled)
	assert_true(env.volumetric_fog_enabled)

	# Time passing + key controls
	_loader.set_time_of_day_hours(10.0)
	_loader.set_time_scale(60.0)
	_loader.set_time_passing(true)
	dnc._process(1.0)
	assert_gt(dnc.time_of_day_hours, 10.01)

	var ev_later := InputEventKey.new()
	ev_later.keycode = KEY_PERIOD
	ev_later.pressed = true
	var before_h := dnc.time_of_day_hours
	dnc._unhandled_input(ev_later)
	assert_almost_eq(dnc.time_of_day_hours, before_h + 0.5, 0.01)


func test_transit_animator_and_alpine_water() -> void:
	var m_path := _build_v030_fixture_manifest(true, false)
	_loader = StylizedWorldLoader.new()
	add_child_autofree(_loader)
	assert_true(_loader.load_world(m_path, true))

	var anim := _loader.transit_animator
	assert_not_null(anim)
	var counts := anim.get_route_counts()
	assert_eq(counts["rail"], 2)
	assert_eq(counts["gondola"], 1)
	assert_eq(counts["pendelbahn"], 1)

	var train_mmi := anim.get_train_multimesh()
	var gond_mmi := anim.get_gondola_multimesh()
	var pendel_mmi := anim.get_pendelbahn_multimesh()
	assert_not_null(train_mmi)
	assert_not_null(gond_mmi)
	assert_not_null(pendel_mmi)
	assert_eq(train_mmi.multimesh.instance_count, anim.get_train_count() * 3)
	assert_gte(gond_mmi.multimesh.instance_count, 4)
	assert_eq(pendel_mmi.multimesh.instance_count, 2)

	var t0 := TransitAnimator.get_buffered_position(train_mmi, 0)
	var g0 := TransitAnimator.get_buffered_position(gond_mmi, 0)
	var p0 := TransitAnimator.get_buffered_position(pendel_mmi, 0)
	var p1 := TransitAnimator.get_buffered_position(pendel_mmi, 1)
	assert_gt(p0.distance_to(p1), 50.0)

	anim.advance(2.5)
	assert_gt(TransitAnimator.get_buffered_position(train_mmi, 0).distance_to(t0), 1.0)
	assert_gt(TransitAnimator.get_buffered_position(gond_mmi, 0).distance_to(g0), 1.0)
	assert_gt(TransitAnimator.get_buffered_position(pendel_mmi, 0).distance_to(p0), 1.0)

	# RoadsRivers uses alpine_water.gdshader on water surface (surface 1)
	var rr_inst := _loader.get_node("RoadsRivers/r_near") as MeshInstance3D
	assert_eq(rr_inst.cast_shadow, GeometryInstance3D.SHADOW_CASTING_SETTING_OFF)
	assert_eq(rr_inst.mesh.get_surface_count(), 2)
	var water_mat := rr_inst.mesh.surface_get_material(1) as ShaderMaterial
	assert_not_null(water_mat)
	assert_true(water_mat.shader.code.contains("fresnel"))
	assert_true(water_mat.shader.code.contains("night_factor"))
