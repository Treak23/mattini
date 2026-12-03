extends GutTest
## Headless GUT tests for Milestone 3: StylizedWorldManifest & StylizedWorldLoader.

var _tmp_dir := ""
var _loader: StylizedWorldLoader = null


func before_each() -> void:
	_tmp_dir = "/tmp/az_m3_test_%d" % Time.get_ticks_usec()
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
	var name := d.get_next()
	while not name.is_empty():
		if name != "." and name != "..":
			var full := path.path_join(name)
			if d.current_is_dir():
				_remove_dir_recursive(full)
			else:
				DirAccess.remove_absolute(full)
		name = d.get_next()
	d.list_dir_end()
	DirAccess.remove_absolute(path)


func _write_mesh_bin(
	rel_path: String,
	verts: Array,
	tris: Array,
) -> Dictionary:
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


func _build_fixture_manifest() -> String:
	# Near chunk around Heliport Zermatt (1371.77, 1620.55, -1574.69)
	var t_near := _write_mesh_bin(
		"terrain/r_near.bin",
		[
			[1300.0, 1620.0, -1600.0, 90, 150, 70, 0],
			[1400.0, 1620.0, -1600.0, 90, 150, 70, 0],
			[1400.0, 1620.0, -1500.0, 90, 150, 70, 0],
			[1300.0, 1620.0, -1500.0, 90, 150, 70, 0],
		],
		[[0, 2, 1], [0, 3, 2]],
	)
	t_near["region"] = "r_near"

	# Far chunk 10 km away (outside 3.5 km streaming collider radius)
	var t_far := _write_mesh_bin(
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

	var sur := _write_mesh_bin(
		"stylized_surroundings.bin",
		[
			[-5000.0, 2000.0, 5000.0, 130, 135, 142, 0],
			[-4800.0, 2000.0, 5000.0, 130, 135, 142, 0],
			[-4800.0, 2000.0, 5200.0, 130, 135, 142, 0],
		],
		[[0, 1, 2]],
	)
	sur["format"] = "mesh-rgba-f32-u32-le"
	sur["spacing_m"] = 200.0

	var b_near := _write_mesh_bin(
		"buildings/r_near.bin",
		[
			[1350.0, 1620.0, -1550.0, 168, 120, 76, 0],
			[1360.0, 1620.0, -1550.0, 168, 120, 76, 0],
			[1355.0, 1628.0, -1555.0, 56, 60, 68, 3],
		],
		[[0, 1, 2]],
	)
	b_near["region"] = "r_near"
	b_near["buildings"] = 1

	var br_near := _write_mesh_bin(
		"bridges/r_near.bin",
		[
			[1340.0, 1620.0, -1540.0, 92, 96, 104, 3],
			[1345.0, 1620.0, -1540.0, 92, 96, 104, 3],
			[1345.0, 1620.0, -1535.0, 92, 96, 104, 3],
		],
		[[0, 2, 1]],
	)
	br_near["region"] = "r_near"
	br_near["bridges"] = 1

	var inf_near := _write_mesh_bin(
		"infrastructure/r_near.bin",
		[
			[1365.0, 1640.0, -1565.0, 88, 94, 100, 1],
			[1366.0, 1640.0, -1565.0, 88, 94, 100, 1],
			[1366.0, 1645.0, -1565.0, 88, 94, 100, 1],
		],
		[[0, 1, 2]],
	)
	inf_near["region"] = "r_near"

	var trees_meta := _write_trees_bin(
		"stylized_trees.bin",
		[
			[1320.0, 1619.65, -1580.0, 18.25],
			[1330.0, 1619.65, -1590.0, 22.65],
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
			"chunks": [t_near, t_far],
		},
		"surroundings": sur,
		"buildings": {"format": "mesh-rgba-f32-u32-le", "chunks": [b_near]},
		"bridges": {"format": "mesh-rgba-f32-u32-le", "chunks": [br_near]},
		"infrastructure": {
			"format": "mesh-rgba-f32-u32-le",
			"chunks": [inf_near],
			"cable_marker_positions": [[1365.5, 1650.0, -1565.0]],
		},
		"trees": trees_meta,
		"landmarks": [
			{
				"elevation_m": 1620,
				"kind": "heliport",
				"local": [1371.77, 1620.55, -1574.69],
				"name": "Heliport Zermatt",
			},
			{
				"elevation_m": 3260,
				"kind": "hut",
				"local": [11350.0, 2400.0, -1550.0],
				"name": "Hörnlihütte",
			},
		],
	}
	var m_path := _tmp_dir.path_join("manifest.json")
	var f := FileAccess.open(m_path, FileAccess.WRITE)
	f.store_string(JSON.stringify(manifest, "\t"))
	f.close()
	return m_path


func test_manifest_validates_world_64bit_precision_and_hashes() -> void:
	var m_path := _build_fixture_manifest()
	var m := StylizedWorldManifest.from_manifest(m_path, true)
	assert_not_null(m)
	assert_eq(m.profile, "stylized_lowpoly")
	assert_eq(m.terrain_chunks.size(), 2)
	assert_eq(m.landmarks.size(), 2)

	# 64-bit subtraction precision check (brain.md H5: 2623825.13 - 2623000 = 825.13)
	var loc := m.world.to_local(2623825.13, 1096000.0 - 412.27, 1620.55)
	assert_almost_eq(loc.x, 825.13, 0.01)
	assert_almost_eq(loc.y, 1620.55, 0.01)
	assert_almost_eq(loc.z, 412.27, 0.01)

	var lv95 := m.world.to_lv95(loc)
	assert_almost_eq(lv95[0], 2623825.13, 0.01)


func test_manifest_rejects_bad_sha256_and_mirrored_axes() -> void:
	var m_path := _build_fixture_manifest()
	# Corrupt a chunk bin byte -> SHA-256 check fails
	var f := FileAccess.open(_tmp_dir.path_join("terrain/r_near.bin"), FileAccess.READ_WRITE)
	f.seek(0)
	f.store_8(255)
	f.close()
	var bad_hash := StylizedWorldManifest.load_result(m_path, true)
	assert_null(bad_hash["manifest"])
	assert_string_contains(String(bad_hash["error"]), "SHA-256")

	# Mirrored world axes -> rejected
	var m2 := _build_fixture_manifest()
	var raw_txt := FileAccess.get_file_as_string(m2)
	raw_txt = raw_txt.replace("\"+e\"", "\"-e\"")
	var mf := FileAccess.open(m2, FileAccess.WRITE)
	mf.store_string(raw_txt)
	mf.close()
	var bad_axes := StylizedWorldManifest.load_result(m2, false)
	assert_null(bad_axes["manifest"])
	assert_string_contains(String(bad_axes["error"]), "mirror")


func test_loader_builds_meshes_streams_colliders_and_spawns_props() -> void:
	var m_path := _build_fixture_manifest()
	_loader = StylizedWorldLoader.new()
	add_child_autofree(_loader)
	var ok := _loader.load_world(m_path, true)
	assert_true(ok)

	# Verify flat shader uses cross(dFdx(VERTEX), dFdy(VERTEX)) oriented to NORMAL
	var terrain_node := _loader.get_node_or_null("Terrain")
	assert_not_null(terrain_node)
	var chunk_inst := terrain_node.get_node_or_null("r_near") as MeshInstance3D
	assert_not_null(chunk_inst)
	var smat := chunk_inst.material_override as ShaderMaterial
	assert_not_null(smat)
	assert_true(smat.shader.code.contains("cross(dFdx(VERTEX), dFdy(VERTEX))"))
	assert_true(smat.shader.code.contains("OUTPUT_IS_SRGB"))

	# Verify 3.5 km Jolt ConcavePolygonShape3D streaming (Infrastructure colliders skipped in v0.4.0)
	# Near terrain + near buildings + near bridges = 3 active; r_far is 10 km away!
	assert_eq(_loader.get_total_collidable_chunk_count(), 4)
	assert_eq(_loader.get_active_collider_count(), 3)

	# Move focus to r_far (11350, 2400, -1550) -> r_far becomes active (1), near 3 disable!
	_loader.update_streaming(Vector3(11350.0, 2400.0, -1550.0))
	assert_eq(_loader.get_active_collider_count(), 1)

	# Verify MultiMeshInstance3D trees & buffer population (H25)
	var trees_node := _loader.get_node_or_null("Trees")
	assert_not_null(trees_node)
	assert_gt(trees_node.get_child_count(), 0)
	var mmi := trees_node.get_child(0) as MultiMeshInstance3D
	assert_not_null(mmi)
	assert_eq(mmi.multimesh.instance_count, 2)
	assert_eq(mmi.multimesh.buffer.size(), 32)

	# Verify cable markers
	var markers := _loader.get_node_or_null("CableMarkers") as MultiMeshInstance3D
	assert_not_null(markers)
	assert_eq(markers.multimesh.instance_count, 1)

	# Verify Heliport Zermatt HQ + Hut pad
	var pads := _loader.get_node_or_null("Helipads")
	assert_not_null(pads)
	var hq := pads.get_node_or_null("HeliportZermattHQ") as Node3D
	assert_not_null(hq)
	assert_almost_eq(hq.position.x, 1371.77, 0.05)
	assert_almost_eq(hq.position.y, 1620.55, 0.05)
	assert_almost_eq(hq.position.z, -1574.69, 0.05)
	assert_not_null(hq.get_node_or_null("ApronBody"))
	assert_not_null(hq.get_node_or_null("HangarBody"))
	assert_not_null(hq.get_node_or_null("WindsockMast/WindsockPivot"))
	assert_eq(_loader.hut_pads.size(), 1)
	assert_not_null(pads.get_node_or_null("HutPad_00"))


func test_real_generated_zermatt_manifest_loads_when_present() -> void:
	var real_path := "/home/reto/mattini/games/air_zermatt/assets/generated/manifest.json"
	if not FileAccess.file_exists(real_path):
		pass_test("real generated manifest not present in this checkout")
		return
	var m := StylizedWorldManifest.from_manifest(real_path, true)
	assert_not_null(m)
	assert_eq(m.terrain_chunks.size(), 30)
	assert_eq(m.landmarks.size(), 232)
	assert_gt(m.cable_marker_positions.size(), 100)
	assert_gt(int(m.trees.get("count", 0)), 10000)

	_loader = StylizedWorldLoader.new()
	add_child_autofree(_loader)
	assert_true(_loader.load_world(real_path, false))
	assert_gt(_loader.get_active_collider_count(), 0)
	assert_lt(_loader.get_active_collider_count(), _loader.get_total_collidable_chunk_count())
	assert_eq(_loader.hut_pads.size(), 22)
