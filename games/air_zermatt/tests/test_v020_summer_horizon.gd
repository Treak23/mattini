extends GutTest
## GUT tests for v0.2.0 Stylized Summer Zermatt Map, 3D Roads/Rivers, Flat Shader & Horizon.

var _tmp_dir := ""
var _loader: StylizedWorldLoader = null


func before_each() -> void:
	_tmp_dir = "/tmp/az_v020_test_%d" % Time.get_ticks_usec()
	DirAccess.make_dir_recursive_absolute(_tmp_dir)


func after_each() -> void:
	if _loader != null and is_instance_valid(_loader):
		_loader.free()
		_loader = null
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


func _write_mesh_bin(rel_path: String, verts: Array, tris: Array) -> Dictionary:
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


func _build_v020_fixture_manifest() -> String:
	var t_near := _write_mesh_bin(
		"terrain/r_near.bin",
		[
			[1300.0, 1620.0, -1600.0, 76, 156, 58, 0],
			[1400.0, 1620.0, -1600.0, 46, 166, 188, 2],
			[1400.0, 1620.0, -1500.0, 76, 156, 58, 0],
			[1300.0, 1620.0, -1500.0, 226, 240, 252, 1],
		],
		[[0, 2, 1], [0, 3, 2]],
	)
	t_near["region"] = "r_near"

	var rr_near := _write_mesh_bin(
		"roads_rivers/r_near.bin",
		[
			[1320.0, 1620.16, -1580.0, 84, 88, 96, 3],
			[1330.0, 1620.16, -1580.0, 84, 88, 96, 3],
			[1330.0, 1620.16, -1570.0, 84, 88, 96, 3],
			[1350.0, 1620.14, -1560.0, 46, 168, 190, 2],
			[1360.0, 1620.14, -1560.0, 46, 168, 190, 2],
			[1360.0, 1620.14, -1550.0, 46, 168, 190, 2],
		],
		[[0, 2, 1], [3, 5, 4]],
	)
	rr_near["region"] = "r_near"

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
			"valley_spacing_m": 10.0,
			"outer_spacing_m": 20.0,
			"chunks": [t_near],
		},
		"roads_rivers": {
			"format": "mesh-rgba-f32-u32-le",
			"chunks": [rr_near],
		},
		"surroundings": null,
		"buildings": {"format": "mesh-rgba-f32-u32-le", "chunks": []},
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
	}
	var m_path := _tmp_dir.path_join("manifest.json")
	var f := FileAccess.open(m_path, FileAccess.WRITE)
	f.store_string(JSON.stringify(manifest, "\t"))
	f.close()
	return m_path


func test_roads_rivers_loading_and_flat_varying_shaders() -> void:
	var m_path := _build_v020_fixture_manifest()
	var m := StylizedWorldManifest.from_manifest(m_path, true)
	assert_not_null(m)
	assert_eq(m.roads_rivers_chunks.size(), 1)

	_loader = StylizedWorldLoader.new()
	add_child_autofree(_loader)
	assert_true(_loader.load_world(m_path, true))

	var rr_node := _loader.get_node_or_null("RoadsRivers")
	assert_not_null(rr_node)
	var rr_inst := rr_node.get_node_or_null("r_near") as MeshInstance3D
	assert_not_null(rr_inst)
	assert_eq(rr_inst.cast_shadow, GeometryInstance3D.SHADOW_CASTING_SETTING_OFF)

	# Terrain shader must use `varying flat` so material IDs never interpolate
	var terrain_inst := _loader.get_node("Terrain/r_near") as MeshInstance3D
	var smat := terrain_inst.material_override as ShaderMaterial
	assert_not_null(smat)
	assert_true(smat.shader.code.contains("varying flat vec3 v_col;"))
	assert_true(smat.shader.code.contains("varying flat float v_mat_kind;"))

	# Unrolled terrain triangles must have uniform UV.x (v_mat_kind) per triangle
	var arrays := terrain_inst.mesh.surface_get_arrays(0)
	var uvs: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV]
	assert_eq(uvs.size(), 6)
	for tri_idx in 2:
		var base := tri_idx * 3
		assert_eq(uvs[base].x, uvs[base + 1].x)
		assert_eq(uvs[base].x, uvs[base + 2].x)

	# Stylized flat shader resource also uses `varying flat`
	var flat_shader := ResourceLoader.load("res://shaders/stylized_flat.gdshader") as Shader
	assert_not_null(flat_shader)
	assert_true(flat_shader.code.contains("varying flat vec3 v_col;"))


func test_summer_tree_tints_all_green() -> void:
	for tint in [0.06, 0.14, 0.22, 0.30, 0.38, 0.44, 0.65, 0.90]:
		var col := StylizedWorldLoader._tree_color_from_tint(tint, 120.0, -340.0)
		assert_gt(col.g, col.r + 0.08, "Tree tint %s must be green, not yellow/red" % tint)
		assert_gt(col.g, col.b + 0.08, "Tree tint %s must be green, not blue" % tint)

	var m_path := _build_v020_fixture_manifest()
	_loader = StylizedWorldLoader.new()
	add_child_autofree(_loader)
	assert_true(_loader.load_world(m_path, true))
	var trees_node := _loader.get_node_or_null("Trees")
	assert_not_null(trees_node)
	var mmi := trees_node.get_child(0) as MultiMeshInstance3D
	var buf := mmi.multimesh.buffer
	for i in mmi.multimesh.instance_count:
		var b := i * 16
		var cr := buf[b + 12]
		var cg := buf[b + 13]
		var cb := buf[b + 14]
		assert_gt(cg, cr + 0.08)
		assert_gt(cg, cb + 0.08)


func test_create_alpine_environment_agx_and_bright_horizon() -> void:
	var env := StylizedWorldLoader.create_alpine_environment()
	assert_not_null(env)
	assert_eq(env.tonemap_mode, Environment.TONE_MAPPER_AGX)
	assert_almost_eq(env.fog_aerial_perspective, 0.58, 0.001)
	assert_almost_eq(env.fog_density, 0.000018, 0.000001)
	assert_true(env.ssao_enabled)

	var sky_mat := env.sky.sky_material as ProceduralSkyMaterial
	assert_not_null(sky_mat)
	assert_almost_eq(sky_mat.ground_horizon_color.r, 0.66, 0.01)
	assert_almost_eq(sky_mat.ground_horizon_color.g, 0.80, 0.01)
	assert_almost_eq(sky_mat.ground_horizon_color.b, 0.93, 0.01)
	assert_almost_eq(sky_mat.ground_bottom_color.r, 0.56, 0.01)
	assert_almost_eq(sky_mat.ground_bottom_color.g, 0.71, 0.01)
	assert_almost_eq(sky_mat.ground_bottom_color.b, 0.86, 0.01)
	assert_almost_eq(sky_mat.ground_curve, 0.08, 0.001)

	var pg := ProvingGroundBuilder.new()
	add_child_autofree(pg)
	var we := pg.get_node_or_null("AlpineEnvironment") as WorldEnvironment
	assert_not_null(we)
	assert_eq(we.environment.tonemap_mode, Environment.TONE_MAPPER_AGX)


func test_real_v020_zermatt_manifest_when_present() -> void:
	var real_path := "res://assets/generated/manifest.json"
	if not FileAccess.file_exists(real_path):
		real_path = "/home/reto/mattini/games/air_zermatt/assets/generated/manifest.json"
	if not FileAccess.file_exists(real_path):
		pass_test("real generated manifest not present")
		return
	var m := StylizedWorldManifest.from_manifest(real_path, false)
	assert_not_null(m)
	assert_gt(m.roads_rivers_chunks.size(), 0)

	var raw_trees := StylizedWorldManifest.read_trees_bin(m.base_dir, m.trees)
	var count := raw_trees.size() / 4
	assert_gt(count, 10000)
	for i in count:
		var y := raw_trees[i * 4 + 1]
		var sat := raw_trees[i * 4 + 3]
		var tint := sat - floorf(sat)
		assert_lte(y, 2280.0)
		assert_lt(tint, 0.5)
