extends GutTest
## Unit tests for InfrastructureChunks, InfrastructureLoader, infrastructure.gdshader, and
## LandmarkLabels (1.1.0).

const CompleteWorld := preload("res://tests/complete_world.gd")
const SCRATCH := "user://test_infrastructure_chunks"
const INFRA_FILE := "infrastructure/2601-1199.bin"

var _cases := 0


func after_each() -> void:
	ReleaseBuild.set_exported_for_tests(null)


func after_all() -> void:
	CompleteWorld.remove_tree(SCRATCH)


func _rgba_prism_chunk(
	origin: Vector3, size: Vector3, rgba: Array, extra_triangles := []
) -> PackedByteArray:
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
	var triangles := [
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
	triangles.append_array(extra_triangles)
	var data := PackedByteArray()
	data.resize(16 * corners.size() + 12 * triangles.size())
	var at := 0
	for corner: Vector3 in corners:
		for axis in 3:
			data.encode_float(at, corner[axis])
			at += 4
		for ch in 4:
			data[at + ch] = rgba[ch]
		at += 4
	for triangle: Array in triangles:
		for index: int in triangle:
			data.encode_u32(at, index)
			at += 4
	return data


func _default_landmarks() -> Array:
	return [
		{
			"elevation_m": 4478,
			"kind": "peak",
			"local": [1020.0, 620.0, 12.0],
			"name": "Matterhorn",
		},
		{
			"elevation_m": 1608,
			"kind": "station",
			"local": [1025.0, 608.0, 16.0],
			"name": "Zermatt",
		},
	]


func _infra_block(chunk_data: PackedByteArray, world_sha256: String, box: Dictionary) -> Dictionary:
	return {
		"area": "fixture",
		"chunks":
		[
			{
				"file": INFRA_FILE,
				"sha256": CompleteWorld.sha256(chunk_data),
				"tile": CompleteWorld.TILE,
				"triangles": 12,
				"vertices": 8,
			}
		],
		"counts":
		{
			"barriers": 0,
			"cableways": 0,
			"crosses": 0,
			"dams": 0,
			"galleries": 0,
			"heliports": 0,
			"platforms": 1,
			"power_lines": 0,
			"railways": 1,
			"stations": 1,
		},
		"format": InfrastructureChunks.FORMAT,
		"landmarks": _default_landmarks(),
		"lv95_box": box.duplicate(),
		"source":
		{
			"attribution": "© swisstopo",
			"collection": "ch.swisstopo.swisstlm3d",
			"dataset": "swisstlm3d",
			"edition": "2026-02",
			"file": "swisstlm3d_2026-02_2056_5728.gdb.zip",
			"sha256": "0".repeat(64),
		},
		"world_sha256": world_sha256,
	}


func _write(
	change := Callable(),
	rgba := [200, 180, 160, 0],
	chunk_override := PackedByteArray(),
	skip_chunk_file := false
) -> String:
	_cases += 1
	var dir := SCRATCH.path_join("case_%d" % _cases)
	var chunk := (
		chunk_override
		if not chunk_override.is_empty()
		else _rgba_prism_chunk(Vector3(1020.0, 608.0, 12.0), Vector3(4.0, 1.0, 2.0), rgba)
	)
	return CompleteWorld.write(
		dir,
		func(m: Dictionary) -> void:
			DirAccess.make_dir_recursive_absolute(dir.path_join("infrastructure"))
			if not skip_chunk_file:
				var f := FileAccess.open(dir.path_join(INFRA_FILE), FileAccess.WRITE)
				f.store_buffer(chunk)
				f.close()
			var box: Dictionary = m["terrain"]["lv95_box"]
			m["infrastructure"] = _infra_block(chunk, m["world_sha256"], box)
			if change.is_valid():
				change.call(m),
	)


func _assert_refused(path: String, world: WorldConfig, needle: String) -> void:
	var result := InfrastructureChunks.from_manifest(path, world)
	assert_null(result, "refused (%s)" % needle)
	var matched := false
	for err in get_errors():
		if not err.handled:
			if err.is_push_error() and err.contains_text(needle):
				matched = true
			err.handled = true
	assert_true(matched, "push_error names %s" % needle)


func test_valid_infrastructure_loads_and_builds_rgba_kind_mesh() -> void:
	var rgba := [210, 140, 60, 2]
	var path := _write(Callable(), rgba)
	var world := WorldConfig.from_manifest(path)
	var chunks := InfrastructureChunks.from_manifest(path, world)
	assert_not_null(chunks)
	assert_eq(chunks.area, "fixture")
	assert_eq(chunks.dataset, "swisstlm3d")
	assert_eq(chunks.edition, "2026-02")
	assert_eq(chunks.attribution, "© swisstopo")
	assert_eq(chunks.chunks.size(), 1)
	assert_eq(chunks.chunks[0]["positions"].size(), 8)
	assert_eq(chunks.chunks[0]["colors"].size(), 8)
	assert_eq(chunks.chunks[0]["kinds"].size(), 8)
	assert_eq(chunks.chunks[0]["indices"].size(), 36)
	assert_eq(chunks.landmarks.size(), 2)
	assert_eq(chunks.landmarks[0]["name"], "Matterhorn")
	assert_eq(chunks.landmarks[0]["elevation_m"], 4478)
	assert_eq(chunks.landmarks[0]["kind"], "peak")
	assert_eq(chunks.landmarks[0]["local"], Vector3(1020.0, 620.0, 12.0))

	var parent := Node3D.new()
	add_child_autofree(parent)
	var node := InfrastructureLoader.create(chunks, parent)
	assert_eq(node.name, InfrastructureLoader.NODE_NAME)
	assert_eq(node.transform, Transform3D.IDENTITY)
	assert_eq(node.get_child_count(), 1)

	var mi := node.get_child(0) as MeshInstance3D
	assert_not_null(mi)
	assert_eq(mi.name, CompleteWorld.TILE)
	var array_mesh := mi.mesh as ArrayMesh
	assert_not_null(array_mesh)
	var arrays := array_mesh.surface_get_arrays(0)
	var verts: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	var norms: PackedVector3Array = arrays[Mesh.ARRAY_NORMAL]
	var cols: PackedColorArray = arrays[Mesh.ARRAY_COLOR]
	var uvs: PackedVector2Array = arrays[Mesh.ARRAY_TEX_UV]
	assert_eq(verts.size(), 36)
	assert_eq(norms.size(), 36)
	assert_eq(cols.size(), 36)
	assert_eq(uvs.size(), 36)

	var expected_col := Color(210.0 / 255.0, 140.0 / 255.0, 60.0 / 255.0, 1.0)
	assert_almost_eq(cols[0].r, expected_col.r, 0.005)
	assert_almost_eq(cols[0].g, expected_col.g, 0.005)
	assert_almost_eq(cols[0].b, expected_col.b, 0.005)
	assert_eq(cols[0].a, 1.0, "COLOR.a stays 1.0")
	assert_eq(uvs[0], Vector2(2.0, 0.0), "material kind in UV.x")

	# First triangle in prism_chunk is [0, 1, 2] -> submitted clockwise as (v0, v2, v1),
	# outward normal (v1 - v0) x (v2 - v0) = (0, -1, 0).
	var pos: PackedVector3Array = chunks.chunks[0]["positions"]
	assert_eq(verts[0], pos[0])
	assert_eq(verts[1], pos[2])
	assert_eq(verts[2], pos[1])
	assert_almost_eq(norms[0], Vector3(0.0, -1.0, 0.0), Vector3.ONE * 1e-4)

	var mat := array_mesh.surface_get_material(0) as ShaderMaterial
	assert_not_null(mat)
	assert_eq(mat.shader.resource_path, InfrastructureLoader.SHADER_PATH)
	assert_true(InfrastructureLoader.INFRASTRUCTURE_NOTE.begins_with("Infrastructure:"))


func test_empty_chunks_list_is_accepted() -> void:
	var path := _write(func(m: Dictionary) -> void: m["infrastructure"]["chunks"] = [])
	var world := WorldConfig.from_manifest(path)
	var chunks := InfrastructureChunks.from_manifest(path, world)
	assert_not_null(chunks)
	assert_eq(chunks.chunks.size(), 0)


func test_shader_declares_night_factor_srgb_and_material_branches() -> void:
	var shader := load(InfrastructureLoader.SHADER_PATH) as Shader
	assert_not_null(shader)
	var code := shader.code
	assert_true(code.contains("global uniform float night_factor;"))
	assert_true(code.contains("!OUTPUT_IS_SRGB"))
	assert_true(code.contains("v_kind = UV.x;"))
	assert_true(code.contains("ROUGHNESS = 0.90;"))
	assert_true(code.contains("METALLIC = 0.65;"))
	assert_true(code.contains("EMISSION = v_col * 3.5 * night_factor;"))
	assert_true(code.contains("EMISSION = v_col * 3.0 * night_factor;"))


func test_refuses_bad_manifest_values_and_sha256() -> void:
	var p_null := _write(func(m: Dictionary) -> void: m["infrastructure"] = null)
	_assert_refused(p_null, WorldConfig.from_manifest(p_null), "python -m mattini infrastructure")

	var p_int := _write(func(m: Dictionary) -> void: m["infrastructure"] = 42)
	_assert_refused(p_int, WorldConfig.from_manifest(p_int), "must be an object")

	var p_world_int := _write(func(m: Dictionary) -> void: m["infrastructure"]["world_sha256"] = 99)
	_assert_refused(p_world_int, WorldConfig.from_manifest(p_world_int), "another world config")

	var p_fmt := _write(func(m: Dictionary) -> void: m["infrastructure"]["format"] = "glb")
	_assert_refused(p_fmt, WorldConfig.from_manifest(p_fmt), "mesh-rgba-f32-u32-le")

	var p_plus := _write(
		func(m: Dictionary) -> void:
			m["infrastructure"]["chunks"][0]["sha256"] = "+" + "a".repeat(63)
	)
	_assert_refused(p_plus, WorldConfig.from_manifest(p_plus), "64 hex digits")

	var p_minus := _write(
		func(m: Dictionary) -> void:
			m["infrastructure"]["chunks"][0]["sha256"] = "-" + "b".repeat(63)
	)
	_assert_refused(p_minus, WorldConfig.from_manifest(p_minus), "64 hex digits")

	var p_trav := _write(
		func(m: Dictionary) -> void: m["infrastructure"]["chunks"][0]["file"] = "../escape.bin"
	)
	_assert_refused(p_trav, WorldConfig.from_manifest(p_trav), "plain relative path")

	var p_kind := _write(
		func(m: Dictionary) -> void: m["infrastructure"]["landmarks"][0]["kind"] = "unknown"
	)
	_assert_refused(p_kind, WorldConfig.from_manifest(p_kind), "kind must be one of")


func test_refuses_missing_wrong_size_nonfinite_and_bad_index() -> void:
	var p_missing := _write(Callable(), [200, 180, 160, 0], PackedByteArray(), true)
	ReleaseBuild.set_exported_for_tests(false)
	_assert_refused(
		p_missing, WorldConfig.from_manifest(p_missing), "python -m mattini infrastructure"
	)
	ReleaseBuild.set_exported_for_tests(true)
	_assert_refused(p_missing, WorldConfig.from_manifest(p_missing), ReleaseBuild.RELEASE_HINT)
	ReleaseBuild.set_exported_for_tests(null)

	var bad_bytes := _rgba_prism_chunk(Vector3.ZERO, Vector3.ONE, [1, 2, 3, 0])
	bad_bytes.resize(bad_bytes.size() - 4)
	var p_size := _write(Callable(), [1, 2, 3, 0], bad_bytes)
	_assert_refused(p_size, WorldConfig.from_manifest(p_size), "bytes, not")

	var p_bad_idx := _write()
	var manifest := CompleteWorld.read_manifest(p_bad_idx)
	var chunk_path := p_bad_idx.get_base_dir().path_join(INFRA_FILE)
	var data := FileAccess.get_file_as_bytes(chunk_path)
	data.encode_u32(16 * 8, 99)
	var f := FileAccess.open(chunk_path, FileAccess.WRITE)
	f.store_buffer(data)
	f.close()
	manifest["infrastructure"]["chunks"][0]["sha256"] = CompleteWorld.sha256(data)
	var mf := FileAccess.open(p_bad_idx, FileAccess.WRITE)
	mf.store_string(JSON.stringify(manifest, "  ", true, true))
	mf.close()
	_assert_refused(p_bad_idx, WorldConfig.from_manifest(p_bad_idx), "out of range")

	var nan_bytes := _rgba_prism_chunk(Vector3.ZERO, Vector3.ONE, [1, 2, 3, 0])
	nan_bytes.encode_float(0, NAN)
	var p_nan := _write(Callable(), [1, 2, 3, 0], nan_bytes)
	_assert_refused(p_nan, WorldConfig.from_manifest(p_nan), "not finite")


func test_landmark_labels_visibility_culling_and_collision_avoidance() -> void:
	var vp := SubViewport.new()
	vp.size = Vector2i(1280, 720)
	add_child_autofree(vp)

	var cam := Camera3D.new()
	cam.projection = Camera3D.PROJECTION_PERSPECTIVE
	cam.fov = 70.0
	cam.far = 90000.0
	vp.add_child(cam)
	cam.look_at_from_position(Vector3.ZERO, Vector3(0.0, 0.0, -1.0), Vector3.UP)
	cam.current = true

	var labels := LandmarkLabels.new()
	labels.camera = cam
	vp.add_child(labels)

	assert_false(labels.visible, "LandmarkLabels starts hidden")
	var sample_lm := {"name": "Matterhorn", "elevation_m": 4478}
	assert_eq(LandmarkLabels.format_label(sample_lm), "Matterhorn · 4478 m")

	labels.landmarks = [
		{
			"name": "Near Peak",
			"kind": "peak",
			"elevation_m": 4478,
			"local": Vector3(-200.0, 0.0, -1000.0),
		},
		{
			"name": "Close Overlap",
			"kind": "peak",
			"elevation_m": 4000,
			"local": Vector3(-202.0, 0.0, -1005.0),
		},
		{
			"name": "Far Pass",
			"kind": "pass",
			"elevation_m": 3300,
			"local": Vector3(-8000.0, 1500.0, -20000.0),
		},
		{
			"name": "Too Far Peak",
			"kind": "peak",
			"elevation_m": 4634,
			"local": Vector3(0.0, 0.0, -26000.0),
		},
		{
			"name": "Near Hut",
			"kind": "hut",
			"elevation_m": 2885,
			"local": Vector3(1200.0, 0.0, -5000.0),
		},
		{
			"name": "Too Far Hut",
			"kind": "hut",
			"elevation_m": 3260,
			"local": Vector3(-1200.0, 0.0, -9000.0),
		},
		{
			"name": "Behind Station",
			"kind": "station",
			"elevation_m": 1608,
			"local": Vector3(0.0, 0.0, 500.0),
		},
	]
	labels.update_labels()
	assert_eq(labels.placed_labels.size(), 0, "hidden labels place nothing")

	labels.toggle()
	assert_true(labels.visible)
	var names := []
	for item: Dictionary in labels.placed_labels:
		names.append(item["name"])
	assert_true("Near Peak" in names, "near peak within 25 km is shown")
	assert_false("Close Overlap" in names, "overlapping lower-priority label is culled")
	assert_true("Far Pass" in names, "pass within 25 km is shown")
	assert_false("Too Far Peak" in names, "peak beyond 25 km is culled")
	assert_true("Near Hut" in names, "hut within 8 km is shown")
	assert_false("Too Far Hut" in names, "hut beyond 8 km is culled")
	assert_false("Behind Station" in names, "behind camera is culled")

	labels.toggle()
	assert_false(labels.visible)
	assert_eq(labels.placed_labels.size(), 0)
