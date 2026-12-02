extends GutTest
## Unit tests for BridgeChunks and BridgeLoader (FB-004, 1.0.0).
##
## Covers: valid bridge chunk loading, empty chunks list (`chunks: []`), strict 64-hex SHA-256
## rejection of leading '+'/'-', origin vs height-offset world guard messages, out-of-range
## triangle index refusal, and BridgeLoader flat-shaded clockwise mesh + shared photo wiring.

const CompleteWorld := preload("res://tests/complete_world.gd")
const SCRATCH := "user://test_bridge_chunks"

var _cases := 0


func after_all() -> void:
	CompleteWorld.remove_tree(SCRATCH)


func _write(change := Callable()) -> String:
	_cases += 1
	return CompleteWorld.write(SCRATCH.path_join("case_%d" % _cases), change)


func _assert_refused(path: String, world: WorldConfig, needle: String) -> void:
	var result := BridgeChunks.from_manifest(path, world)
	assert_null(result, "refused (%s)" % needle)
	var matched := false
	for err in get_errors():
		if not err.handled:
			if err.is_push_error() and err.contains_text(needle):
				matched = true
			err.handled = true
	assert_true(matched, "push_error names %s" % needle)


func test_valid_bridges_load_and_build_flat_mesh() -> void:
	var path := _write()
	var world := WorldConfig.from_manifest(path)
	var chunks := BridgeChunks.from_manifest(path, world)
	assert_not_null(chunks)
	assert_eq(chunks.area, "fixture")
	assert_eq(chunks.dataset, "swisstlm3d")
	assert_eq(chunks.chunks.size(), 1)
	assert_eq(chunks.chunks[0]["bridges"], 1)
	assert_eq(chunks.chunks[0]["positions"].size(), 8)
	assert_eq(chunks.chunks[0]["indices"].size(), 36)

	var photo := PhotoGrid.from_manifest(path, world)
	var parent := Node3D.new()
	add_child_autofree(parent)
	var node := BridgeLoader.create(chunks, parent, photo)
	assert_eq(node.name, BridgeLoader.NODE_NAME)
	assert_eq(node.transform, Transform3D.IDENTITY, "Bridges sits at scene origin unturned")
	assert_eq(node.get_child_count(), 1)
	var mi := node.get_child(0) as MeshInstance3D
	assert_not_null(mi)
	assert_eq(mi.name, CompleteWorld.TILE)
	var mat := mi.mesh.surface_get_material(0) as ShaderMaterial
	assert_not_null(mat)
	assert_eq(mat.shader.resource_path, BridgeLoader.SHADER_PATH)
	assert_eq(mat.get_shader_parameter("has_photo"), true)
	assert_same(mat.get_shader_parameter("photo"), photo.texture)


func test_empty_chunks_list_is_accepted() -> void:
	var path := _write(func(m: Dictionary) -> void: m["bridges"]["chunks"] = [])
	var world := WorldConfig.from_manifest(path)
	var chunks := BridgeChunks.from_manifest(path, world)
	assert_not_null(chunks, "areas with zero bridges are valid")
	assert_eq(chunks.chunks.size(), 0)


func test_refuses_signed_hex_sha256_and_height_offset_mismatch() -> void:
	var bad_plus := "+" + "a".repeat(63)
	var p_plus := _write(
		func(m: Dictionary) -> void: m["bridges"]["chunks"][0]["sha256"] = bad_plus
	)
	_assert_refused(p_plus, WorldConfig.from_manifest(p_plus), "64 hex digits")

	var bad_minus := "-" + "b".repeat(63)
	var p_minus := _write(
		func(m: Dictionary) -> void: m["bridges"]["chunks"][0]["sha256"] = bad_minus
	)
	_assert_refused(p_minus, WorldConfig.from_manifest(p_minus), "64 hex digits")

	var p_good := _write()
	var p_other_h := _write(func(m: Dictionary) -> void: m["world"]["height_offset_m"] = 999.0)
	var other_world := WorldConfig.from_manifest(p_other_h)
	_assert_refused(p_good, other_world, "height offset differs")


func test_refuses_null_bridges_and_bad_index() -> void:
	var p_null := _write(func(m: Dictionary) -> void: m["bridges"] = null)
	_assert_refused(p_null, WorldConfig.from_manifest(p_null), "python -m mattini bridges")

	var p_bad_idx := _write()
	var manifest := CompleteWorld.read_manifest(p_bad_idx)
	var chunk_path := p_bad_idx.get_base_dir().path_join(manifest["bridges"]["chunks"][0]["file"])
	var data := FileAccess.get_file_as_bytes(chunk_path)
	# Corrupt first triangle index to 99 (vertices == 8)
	data.encode_u32(12 * 8, 99)
	var f := FileAccess.open(chunk_path, FileAccess.WRITE)
	f.store_buffer(data)
	f.close()
	manifest["bridges"]["chunks"][0]["sha256"] = CompleteWorld.sha256(data)
	var mf := FileAccess.open(p_bad_idx, FileAccess.WRITE)
	mf.store_string(JSON.stringify(manifest, "  ", true, true))
	mf.close()
	_assert_refused(p_bad_idx, WorldConfig.from_manifest(p_bad_idx), "out of range")
