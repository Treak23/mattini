extends GutTest
## Gap tests for brief v0.7.0-06 (Lesson 51): Tier-1 AlpineGrid vectors, non-planar height_at vs
## create_alpine triangles, world/axes/fit/cut/colour/shadows/path/release-hint guards, wrong-type
## refusals, SurroundingsLoader multi-chunk (>160) & 3-arg outer cut/skirt, and shader rules.

const SCRATCH := "user://test_v070_06_gaps"
const ALPINE_FIXTURE := "tests/shared/alpine_fixture/generated/manifest.json"
const ALPINE_VECTORS := "tests/shared/alpine_vectors.json"
const SKIRT_SHADER_PATH := "res://shaders/surroundings_skirt.gdshader"
const RELEASE_HINT := "; it ships in the release's packs: download the release folder again"
const EMPTY_SHA256 := "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
const OFF_CUT := {"e_min": 2615000.0, "e_max": 2617000.0, "n_min": 1097000.0, "n_max": 1099000.0}
const PROBE_UV := [
	Vector2(0.2, 0.3),
	Vector2(0.55, 0.1),
	Vector2(0.1, 0.8),
	Vector2(0.9, 0.8),
	Vector2(0.6, 0.7),
	Vector2(0.3, 0.95),
	Vector2(0.5, 0.5),
	Vector2(0.25, 0.75),
	Vector2(0.0, 0.0),
	Vector2(1.0, 0.0),
	Vector2(0.0, 1.0),
	Vector2(1.0, 1.0),
	Vector2(0.5, 0.0),
	Vector2(0.0, 0.5),
	Vector2(1.0, 0.5),
	Vector2(0.5, 1.0),
]
## 15 x 18 L8 grayscale JPEG (reused from test_v060_08_gaps.gd).
const GRAY_JPEG_B64 := (
	"/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAMCAgICAgMCAgIDAwMDBAYEBAQEBAgGBgUGCQgKCgkICQkKDA8M"
	+ "CgsOCwkJDRENDg8QEBEQCgwSExIQEw8QEBD/wAALCAASAA8BAREA/8QAHwAAAQUBAQEBAQEAAAAAAAAAAAEC"
	+ "AwQFBgcICQoL/8QAtRAAAgEDAwIEAwUFBAQAAAF9AQIDAAQRBRIhMUEGE1FhByJxFDKBkaEII0KxwRVS0fAk"
	+ "M2JyggkKFhcYGRolJicoKSo0NTY3ODk6Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1dnd4eXqDhIWGh4iJ"
	+ "ipKTlJWWl5iZmqKjpKWmp6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uHi4+Tl5ufo6erx8vP09fb3"
	+ "+Pn6/9oACAEBAAA/APBPh/4R/wBX+69O1fSfgTwj+6X91/D6Vy/w/wDCP+r/AHXp2r6T8CeEf3S/uv4fSvNP"
	+ "h+ifu/kXt2r6T8CInlL8i/d9K//Z"
)

var _cases := 0
var _built: Array[Node] = []


func _repo(rel: String) -> String:
	return ProjectSettings.globalize_path("res://").path_join("..").path_join(rel)


func _parse(path: String) -> Dictionary:
	var j := JSON.new()
	assert_eq(j.parse(FileAccess.get_file_as_string(path)), OK, path)
	return j.data if typeof(j.data) == TYPE_DICTIONARY else {}


func _sha256(data: PackedByteArray) -> String:
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	if not data.is_empty():
		ctx.update(data)
	return ctx.finish().hex_encode()


func _parent() -> Node3D:
	var p := Node3D.new()
	_built.append(p)
	return p


func after_each() -> void:
	ReleaseBuild.set_exported_for_tests(null)
	for node in _built:
		if node != null and is_instance_valid(node):
			node.free()
	_built.clear()


func after_all() -> void:
	_rm_rf(SCRATCH)


func _rm_rf(dir: String) -> void:
	if not DirAccess.dir_exists_absolute(dir):
		return
	for sub in DirAccess.get_directories_at(dir):
		_rm_rf(dir.path_join(sub))
	for f: String in DirAccess.get_files_at(dir):
		DirAccess.remove_absolute(dir.path_join(f))
	DirAccess.remove_absolute(dir)


func _fix_bytes(rel: String) -> PackedByteArray:
	return FileAccess.get_file_as_bytes(_repo("tests/shared/alpine_fixture/generated/" + rel))


func _write_case(
	change: Callable,
	f32: Variant = PackedByteArray(),
	jpg: Variant = PackedByteArray(),
	png: Variant = PackedByteArray(),
	raw := false
) -> String:
	_cases += 1
	var dir := SCRATCH.path_join("case_%d" % _cases)
	DirAccess.make_dir_recursive_absolute(dir.path_join("alpine"))
	DirAccess.make_dir_recursive_absolute(dir.path_join("photo"))
	var manifest := _parse(_repo(ALPINE_FIXTURE))
	change.call(manifest)
	var out := FileAccess.open(dir.path_join("manifest.json"), FileAccess.WRITE)
	out.store_string(JSON.stringify(manifest, "  ", true, true))
	out.close()
	var pairs := [
		["alpine/fixture.f32", f32],
		["photo/fixture_alpine.jpg", jpg],
		["alpine/fixture_shadows.png", png],
	]
	for pair in pairs:
		if pair[1] == null:
			continue
		var bytes: PackedByteArray = (
			pair[1] if raw or not pair[1].is_empty() else _fix_bytes(pair[0])
		)
		var file := FileAccess.open(dir.path_join(pair[0]), FileAccess.WRITE)
		file.store_buffer(bytes)
		file.close()
	return dir.path_join("manifest.json")


func _problem(
	change: Callable,
	f32: Variant = PackedByteArray(),
	jpg: Variant = PackedByteArray(),
	png: Variant = PackedByteArray()
) -> String:
	var path := _write_case(change, f32, jpg, png)
	return AlpineGrid.new()._read(path, WorldConfig.from_manifest(path))


func _set_in(path: Array, value: Variant, erase := false) -> Callable:
	return func(m: Dictionary) -> void:
		var node: Dictionary = m["alpine"]
		for k in path.slice(0, path.size() - 1):
			node = node[k]
		if erase:
			node.erase(path[path.size() - 1])
		else:
			node[path[path.size() - 1]] = value


func _refused(change: Callable, needle: String) -> void:
	var problem := _problem(change)
	assert_false(problem.is_empty(), needle)
	assert_string_contains(problem, needle, true)


func _from_manifest_once(path: String, world: WorldConfig, needle: String) -> void:
	assert_null(AlpineGrid.from_manifest(path, world), needle)
	var pushed := 0
	var others := []
	for err in get_errors():
		if err.handled:
			continue
		if err.is_push_error() and err.contains_text(path) and err.contains_text(needle):
			pushed += 1
		else:
			others.append("%s %s" % [err.code, err.rationale])
		err.handled = true
	assert_eq(pushed, 1, needle)
	assert_eq(others, [], needle)


func _l8_png(w: int, h: int, fill_byte: int = 0) -> Dictionary:
	var px := PackedByteArray()
	px.resize(w * h)
	px.fill(fill_byte)
	return {
		"png": Image.create_from_data(w, h, false, Image.FORMAT_L8, px).save_png_to_buffer(),
		"pix": _sha256(px)
	}


func _synth(
	cols: int,
	rows: int,
	s: float,
	e0: float,
	n1: float,
	cut: Dictionary,
	h: PackedFloat32Array,
	extra := Callable(),
	jpg_override := PackedByteArray()
) -> String:
	var f32 := h.to_byte_array()
	var img := Image.create(cols - 1, rows - 1, false, Image.FORMAT_RGB8)
	img.fill(Color8(100, 120, 140))
	var jpg := img.save_jpg_to_buffer(0.92) if jpg_override.is_empty() else jpg_override
	var sh := _l8_png(cols - 1, rows - 1, 0)
	var box := {
		"e_min": e0, "e_max": e0 + (cols - 1) * s, "n_min": n1 - (rows - 1) * s, "n_max": n1
	}
	var cb := func(m: Dictionary) -> void:
		var b: Dictionary = m["alpine"]
		b["columns"] = float(cols)
		b["rows"] = float(rows)
		b["spacing_m"] = s
		b["lv95_box"] = box
		b["cut_box"] = cut
		b["sha256"] = _sha256(f32)
		b["colour_cell_m"] = s
		b["colour_columns"] = float(cols - 1)
		b["colour_rows"] = float(rows - 1)
		b["colour_sha256"] = _sha256(jpg)
		b["colour_pixels_sha256"] = _sha256(img.get_data())
		b["shadows_box"] = box.duplicate()
		b["shadows_cell_m"] = s
		b["shadows_columns"] = float(cols - 1)
		b["shadows_rows"] = float(rows - 1)
		b["shadows_sha256"] = _sha256(sh["png"])
		b["shadows_pixels_sha256"] = sh["pix"]
		if extra.is_valid():
			extra.call(m)
	return _write_case(cb, f32, jpg, sh["png"], true)


func _np_vertex(c: int, r: int) -> float:
	if c >= 2 and c <= 4 and r >= 2 and r <= 4:
		return NAN
	return 600.0 + 11.0 * c + 7.0 * r + 4.5 * ((3 * c * c + 2 * r * r + 3 * c * r) % 7)


func _chunks(root: Node) -> Array[MeshInstance3D]:
	var out: Array[MeshInstance3D] = []
	for ch in root.get_children():
		if ch is MeshInstance3D and String(ch.name).begins_with("Chunk_"):
			out.append(ch)
	return out


func _arrays(node: Node, child: String) -> Array:
	return ((node.get_node(child) as MeshInstance3D).mesh as ArrayMesh).surface_get_arrays(0)


func _idx_n(node: Node, child: String) -> int:
	return (_arrays(node, child)[Mesh.ARRAY_INDEX] as PackedInt32Array).size()


func _mesh_height(root: Node, x: float, z: float) -> float:
	var best := -INF
	var height := NAN
	for chunk in _chunks(root):
		var arr := (chunk.mesh as ArrayMesh).surface_get_arrays(0)
		var pts: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
		var idx: PackedInt32Array = arr[Mesh.ARRAY_INDEX]
		for t in idx.size() / 3:
			var a := pts[idx[3 * t]]
			var b := pts[idx[3 * t + 1]]
			var c := pts[idx[3 * t + 2]]
			var sp := (b.z - c.z) * (a.x - c.x) + (c.x - b.x) * (a.z - c.z)
			var wa := ((b.z - c.z) * (x - c.x) + (c.x - b.x) * (z - c.z)) / sp
			var wb := ((c.z - a.z) * (x - c.x) + (a.x - c.x) * (z - c.z)) / sp
			var wc := 1.0 - wa - wb
			var worst := minf(wa, minf(wb, wc))
			if worst > best:
				best = worst
				height = wa * a.y + wb * b.y + wc * c.y
	return height if best >= -1e-3 else NAN


func _in_n(c: int, r: int, cols: int, rows: int, h: PackedFloat32Array, cut: Callable) -> bool:
	var in_cut: bool = cut.is_valid() and cut.call(c, r)
	return (
		c >= 0 and r >= 0 and c < cols and r < rows and not in_cut and not is_nan(h[r * cols + c])
	)


func _exp_normal(
	cols: int, rows: int, s: float, h: PackedFloat32Array, col: int, row: int, cut := Callable()
) -> Vector3:
	var hc := h[row * cols + col]
	var sl := [0.0, 0.0]
	for ax in 2:
		var sx := 1 - ax
		var bk := _in_n(col - sx, row - ax, cols, rows, h, cut)
		var fw := _in_n(col + sx, row + ax, cols, rows, h, cut)
		var run := s * (int(bk) + int(fw))
		if run > 0.0:
			var ha := h[(row + ax) * cols + col + sx] if fw else hc
			var hb := h[(row - ax) * cols + col - sx] if bk else hc
			sl[ax] = (ha - hb) / run
	return Vector3(-sl[0], 1.0, -sl[1]).normalized()


func test_fixture_vectors_height_at_shadows_and_mipmaps() -> void:
	var path := _repo(ALPINE_FIXTURE)
	var alpine := AlpineGrid.from_manifest(path, WorldConfig.from_manifest(path))
	assert_not_null(alpine)
	if alpine == null:
		return
	var vectors := _parse(_repo(ALPINE_VECTORS))
	for v: Dictionary in vectors["vertices"]:
		var c := int(v["column"])
		var r := int(v["row"])
		var vx := alpine.x_min + c * alpine.spacing_m
		var vz := alpine.z_min + r * alpine.spacing_m
		assert_almost_eq(vx, float(v["local_x"]), 1e-3, v["name"])
		assert_almost_eq(vz, float(v["local_z"]), 1e-3, v["name"])
		if v["local_y"] == null:
			assert_true(is_nan(alpine.height(c, r)) and is_nan(alpine.height_at(vx, vz)))
		else:
			assert_almost_eq(alpine.height(c, r), float(v["local_y"]), 1e-4)
			assert_almost_eq(alpine.height_at(vx, vz), float(v["local_y"]), 1e-4)
	assert_true(alpine.colour_texture.get_image().has_mipmaps())
	assert_true(alpine.shadows_texture.get_image().has_mipmaps())
	var simg := alpine.shadows_texture.get_image()
	for sc: Dictionary in vectors["shadow_cells"]:
		assert_eq(
			roundi(simg.get_pixel(int(sc["column"]), int(sc["row"])).r * 255.0), int(sc["value"])
		)
	var ones := 0
	for r in alpine.shadows_rows:
		for c in alpine.shadows_columns:
			ones += 1 if roundi(simg.get_pixel(c, r).r * 255.0) == 255 else 0
	assert_eq(ones, int(vectors["shadow_count"]))
	var x1 := alpine.x_min + (alpine.columns - 1) * alpine.spacing_m
	var z1 := alpine.z_min + (alpine.rows - 1) * alpine.spacing_m
	for out: Vector2 in [
		Vector2(alpine.x_min - 1.0, alpine.z_min + 50.0),
		Vector2(x1 + 1.0, alpine.z_min + 50.0),
		Vector2(alpine.x_min + 50.0, alpine.z_min - 1.0),
		Vector2(alpine.x_min + 50.0, z1 + 1.0)
	]:
		assert_true(is_nan(alpine.height_at(out.x, out.y)))
	for sz: Array in [[40, 20, ""], [20, 40, "decodes to 20 x 40"]]:
		var sh := _l8_png(sz[0], sz[1], 128)
		var cb := func(m: Dictionary) -> void:
			m["alpine"]["shadows_box"] = {
				"e_min": 2614000.0, "e_max": 2618000.0, "n_min": 1094000.0, "n_max": 1096000.0
			}
			m["alpine"]["shadows_columns"] = 40.0
			m["alpine"]["shadows_rows"] = 20.0
			m["alpine"]["shadows_sha256"] = _sha256(sh["png"])
			m["alpine"]["shadows_pixels_sha256"] = sh["pix"]
		if sz[2] == "":
			var ap := _write_case(cb, PackedByteArray(), PackedByteArray(), sh["png"])
			var ag := AlpineGrid.from_manifest(ap, WorldConfig.from_manifest(ap))
			assert_not_null(ag)
			if ag != null:
				assert_eq(ag.shadows_texture.get_size(), Vector2(40, 20))
				assert_almost_eq(ag.shadows_rect().z, 4000.0, 1e-4)
				assert_almost_eq(ag.shadows_rect().w, 2000.0, 1e-4)
		else:
			assert_string_contains(
				_problem(cb, PackedByteArray(), PackedByteArray(), sh["png"]), sz[2]
			)


func test_non_planar_height_at_vs_create_alpine_triangles() -> void:
	var h := PackedFloat32Array()
	h.resize(9 * 8)
	for r in 8:
		for c in 9:
			h[r * 9 + c] = _np_vertex(c, r)
	var cut := {"e_min": 2606050.0, "e_max": 2606250.0, "n_min": 1111750.0, "n_max": 1111950.0}
	var path := _synth(
		9,
		8,
		50.0,
		2606000.0,
		1112000.0,
		cut,
		h,
		func(m: Dictionary) -> void: m["world"]["origin_lv95"] = {"e": 2618250.13, "n": 1101750.44}
	)
	var world := WorldConfig.from_manifest(path)
	var alpine := AlpineGrid.from_manifest(path, world)
	assert_not_null(alpine)
	if alpine == null:
		return
	var root := SurroundingsLoader.create_alpine(alpine, _parent())
	_check_alpine_mesh(root, alpine, world, _parse(path)["alpine"], 46)
	var signs := {}
	for r in 7:
		for c in 8:
			if c >= 1 and c <= 4 and r >= 1 and r <= 4:
				continue
			var warp := (
				_np_vertex(c, r)
				+ _np_vertex(c + 1, r + 1)
				- _np_vertex(c + 1, r)
				- _np_vertex(c, r + 1)
			)
			assert_gt(absf(warp), 13.0)
			signs[warp > 0.0] = true
			for uv: Vector2 in PROBE_UV:
				var x := alpine.x_min + (c + uv.x) * alpine.spacing_m
				var z := alpine.z_min + (r + uv.y) * alpine.spacing_m
				assert_almost_eq(alpine.height_at(x, z), _mesh_height(root, x, z), 0.01)
			var hb := _np_vertex(c + 1, r)
			var hc := _np_vertex(c, r + 1)
			for t: float in [0.1, 0.5, 0.9]:
				assert_almost_eq(
					alpine.height_at(
						alpine.x_min + (c + 1.0 - t) * alpine.spacing_m,
						alpine.z_min + (r + t) * alpine.spacing_m
					),
					hb + t * (hc - hb),
					0.01
				)
	assert_eq(signs.size(), 2)
	for r in range(1, 5):
		for c in range(1, 5):
			var cx := alpine.x_min + (c + 0.5) * alpine.spacing_m
			var cz := alpine.z_min + (r + 0.5) * alpine.spacing_m
			assert_true(is_nan(alpine.height_at(cx, cz)) and is_nan(_mesh_height(root, cx, cz)))
	alpine.heights[5 * 9 + 6] = NAN
	var r2 := SurroundingsLoader.create_alpine(alpine, _parent())
	for sq: Vector2i in [Vector2i(5, 4), Vector2i(6, 4), Vector2i(5, 5), Vector2i(6, 5)]:
		var px := alpine.x_min + (sq.x + 0.5) * alpine.spacing_m
		var pz := alpine.z_min + (sq.y + 0.5) * alpine.spacing_m
		assert_true(is_nan(alpine.height_at(px, pz)) and is_nan(_mesh_height(r2, px, pz)))


func test_world_sha256_world_config_and_all_23_rotations_refused() -> void:
	var path := _write_case(func(_m: Dictionary) -> void: pass)
	var world := WorldConfig.from_manifest(path)
	assert_string_contains(AlpineGrid.new()._read(path, null), "WorldConfig")
	assert_string_contains(
		AlpineGrid.new()._read(SCRATCH.path_join("missing.json"), world), "cannot read"
	)
	DirAccess.make_dir_recursive_absolute(SCRATCH)
	for pair in [
		["empty.json", "", "empty"], ["bad.json", "{ bad", "JSON"], ["arr.json", "[]", "object"]
	]:
		var p := SCRATCH.path_join(pair[0])
		var f := FileAccess.open(p, FileAccess.WRITE)
		f.store_string(pair[1])
		f.close()
		assert_string_contains(AlpineGrid.new()._read(p, world), pair[2])
	for bad_val: Variant in ["built", 5.0, [], true]:
		_refused(func(m: Dictionary) -> void: m["alpine"] = bad_val, "object")
	for c: Callable in [
		func(m: Dictionary) -> void: m.erase("world"),
		func(m: Dictionary) -> void: m["world"].erase("origin_lv95")
	]:
		assert_string_contains(AlpineGrid.new()._read(_write_case(c), world), "no world block")
	_refused(_set_in(["world_sha256"], "0".repeat(64)), "another")
	_refused(_set_in(["world_sha256"], null, true), "another world")
	for sp in [
		[func(m: Dictionary) -> void: m["world"]["origin_lv95"]["e"] += 1.0, "origin"],
		[func(m: Dictionary) -> void: m["world"]["origin_lv95"]["n"] += 1.0, "origin"],
		[func(m: Dictionary) -> void: m["world"]["height_offset_m"] += 1.0, "height offset"],
	]:
		var msg := AlpineGrid.new()._read(path, WorldConfig.from_manifest(_write_case(sp[0])))
		assert_string_contains(msg, sp[1], true)
		assert_string_contains(msg, "not read from this manifest", true)
	var names := ["e", "n", "h"]
	var rots := 0
	for a in 3:
		for b in 3:
			for c in 3:
				if a == b or a == c or b == c:
					continue
				for signs in 8:
					var s := [
						1 if signs & 1 == 0 else -1,
						1 if signs & 2 == 0 else -1,
						1 if signs & 4 == 0 else -1
					]
					if (1 if (b - a) * (c - a) * (c - b) > 0 else -1) * s[0] * s[1] * s[2] != 1:
						continue
					var axes := {}
					for ax in 3:
						axes["xyz"[ax]] = ("+" if s[ax] == 1 else "-") + names[[a, b, c][ax]]
					if axes != {"x": "+e", "y": "+h", "z": "-n"}:
						rots += 1
						_refused(func(m: Dictionary) -> void: m["world"]["axes"] = axes, "axes")
	assert_eq(rots, 23)


func test_wrong_type_guards_across_manifest_and_alpine_block() -> void:
	for bad: Variant in [5.0, true, [], {}, null]:
		var tp := _write_case(func(m: Dictionary) -> void: m["world_sha256"] = bad)
		_from_manifest_once(tp, WorldConfig.from_manifest(tp), "another world config")
		var bp := _write_case(_set_in(["world_sha256"], bad))
		_from_manifest_once(bp, WorldConfig.from_manifest(bp), "another world")
	var gw := WorldConfig.from_manifest(_write_case(func(_m: Dictionary) -> void: pass))
	for fld: Array in [["origin_lv95", "e"], ["origin_lv95", "n"], ["height_offset_m"]]:
		for bad: Variant in ["x", true, [], {}]:
			var wp := _write_case(
				func(m: Dictionary) -> void:
					var n: Dictionary = m["world"]
					for k in fld.slice(0, fld.size() - 1):
						n = n[k]
					n[fld[fld.size() - 1]] = bad
			)
			_from_manifest_once(wp, gw, "not read")
	var w := [5.0, true, [], {}, null]
	var specs := [
		[["area"], w + [""], "alpine.area"],
		[["format"], w + ["f32-be"], "alpine.format"],
		[["colour_format"], w + ["png"], "alpine.colour_format"],
		[["shadows_format"], w + ["jpeg"], "shadows_format"],
		[["source", "dataset"], w + ["swissalti3d"], "source.dataset"],
		[["colour_source", "dataset"], w + ["swissimage"], "colour_source.dataset"],
		[["sun", "note"], w, "alpine.sun.note"],
		[["filled_fraction"], ["0.5", true, [], {}, null, -0.1, 1.1, INF, -INF], "from 0 to 1"],
	]
	for k in ["columns", "rows"]:
		specs.append([[k], ["31", true, [], {}, null, 1.0, 2.5], "alpine.%s" % k])
	for k in ["colour_columns", "colour_rows", "shadows_columns", "shadows_rows"]:
		specs.append([[k], ["10", true, [], {}, null, 0.0, 1.5], "alpine.%s" % k])
	for k in ["spacing_m", "colour_cell_m", "shadows_cell_m"]:
		specs.append([[k], ["10", true, [], {}, null, 0.0, -5.0, INF, -INF], "positive finite"])
	for k in ["source", "colour_source", "sun", "lv95_box", "cut_box", "shadows_box"]:
		specs.append([[k], [5.0, "x", [], true, null], "alpine.%s" % k])
	for k in ["azimuth_grid_deg", "elevation_deg"]:
		specs.append([["sun", k], ["22", true, [], {}, null, INF, -INF], "alpine.sun.%s" % k])
	for sp in specs:
		for bad: Variant in sp[1]:
			_refused(_set_in(sp[0], bad), sp[2])
			for err in get_errors():
				if not err.handled and err.contains_text("Exponent too high"):
					err.handled = true


func test_alpine_block_keys_fit_bounds_digests_and_limits() -> void:
	for sp in [
		[[], "filled_fraction", "alpine must hold exactly"],
		[["source"], "entry_sha256", "alpine.source must hold exactly"],
		[["colour_source"], "edition", "alpine.colour_source must hold exactly"],
		[["sun"], "note", "alpine.sun must hold exactly"],
		[["lv95_box"], "n_min", "alpine.lv95_box must hold exactly"],
		[["cut_box"], "e_max", "alpine.cut_box must hold exactly"],
		[["shadows_box"], "n_max", "alpine.shadows_box must hold exactly"],
	]:
		var p: Array = sp[0]
		var k: String = sp[1]
		var ren := func(m: Dictionary) -> void:
			var n: Dictionary = m["alpine"]
			for q in p:
				n = n[q]
			n[k + "_x"] = n[k]
			n.erase(k)
		_refused(ren, sp[2])
		_refused(_set_in(p + [k], null, true), sp[2])
	for box in ["lv95_box", "cut_box", "shadows_box"]:
		for side in ["e_min", "e_max", "n_min", "n_max"]:
			for bad: Variant in ["x", true, null, INF, -INF]:
				_refused(_set_in([box, side], bad), "finite number")
				for err in get_errors():
					if not err.handled and err.contains_text("Exponent too high"):
						err.handled = true
		for pair in [["e_min", "e_max"], ["n_min", "n_max"]]:
			for d: float in [0.0, 10.0]:
				var a: String = pair[0]
				var b: String = pair[1]
				_refused(
					func(m: Dictionary) -> void: m["alpine"][box][a] = m["alpine"][box][b] + d,
					"min < max"
				)
	for sp in [
		["e_min", 2614999.0], ["e_max", 2618001.0], ["n_min", 1093999.0], ["n_max", 1096001.0]
	]:
		_refused(_set_in(["cut_box", sp[0]], sp[1]), "does not lie inside")
	for sp in [
		[["columns"], 30.0, "alpine.columns"],
		[["columns"], 32.0, "alpine.columns"],
		[["rows"], 20.0, "alpine.rows"],
		[["rows"], 22.0, "alpine.rows"],
		[["colour_cell_m"], 20.0001, "colour_columns"],
		[["shadows_cell_m"], 100.0001, "shadows_columns"],
	]:
		_refused(_set_in(sp[0], sp[1]), sp[2])
	assert_eq(_problem(_set_in(["colour_cell_m"], 20.0 + 0.000005)), "")
	assert_eq(_problem(_set_in(["colour_cell_m"], 20.0 - 0.000005)), "")
	var lim_h := PackedFloat32Array([100.0, 100.0, 100.0, 100.0])
	var lim_cut := {"e_min": 2615000.0, "e_max": 2615001.0, "n_min": 1094000.0, "n_max": 1094001.0}
	for pfx in ["colour", "shadows"]:
		for lim: Array in [[16384, false], [16385, true]]:
			var sp := float(lim[0])
			var lp := _synth(
				2,
				2,
				sp,
				2615000.0,
				1094000.0 + sp,
				lim_cut,
				lim_h,
				func(m: Dictionary) -> void:
					m["alpine"][pfx + "_cell_m"] = 1.0
					m["alpine"][pfx + "_columns"] = sp
					m["alpine"][pfx + "_rows"] = sp
			)
			var msg := AlpineGrid.new()._read(lp, WorldConfig.from_manifest(lp))
			assert_string_contains(msg, "%s_columns" % pfx if lim[1] else "decodes to", true)
			if lim[1]:
				assert_string_contains(msg, "above 16384")
			else:
				assert_false(msg.contains("above 16384"), msg)
	var a := "a".repeat(63)
	var bad_d := [
		a, a + "aa", "g".repeat(64), "+" + a, "-" + a, a + " ", "0x" + "a".repeat(62), a + "a\n"
	]
	for k in [
		"sha256", "colour_sha256", "colour_pixels_sha256", "shadows_sha256", "shadows_pixels_sha256"
	]:
		for bad: Variant in bad_d + ["", 5.0, null]:
			_refused(_set_in([k], bad), "64 hex digits")
	for bad: Variant in bad_d:
		_refused(_set_in(["source", "entry_sha256"], bad), "64 hex digits")
	for bad: Variant in ["", 5.0, null]:
		_refused(_set_in(["source", "entry_sha256"], bad), "must be text")
	for f in [0.0, 1.0]:
		assert_eq(_problem(_set_in(["filled_fraction"], f)), "")
	var up_cb := func(m: Dictionary) -> void:
		for k in ["sha256", "colour_sha256", "shadows_sha256", "shadows_pixels_sha256"]:
			m["alpine"][k] = m["alpine"][k].to_upper()
	assert_eq(_problem(up_cb), "")


func _cut_case(cut: Dictionary, nan_at: Variant = null) -> String:
	var h := PackedFloat32Array()
	h.resize(6 * 7)
	for r in 7:
		for c in 6:
			var e := 2614000.0 + c * 1000.0
			var n := 1101000.0 - r * 1000.0
			var hole: bool = (
				Vector2i(c, r) in nan_at
				if nan_at != null
				else (
					e > cut["e_min"] and e < cut["e_max"] and n > cut["n_min"] and n < cut["n_max"]
				)
			)
			h[r * 6 + c] = NAN if hole else 1000.0 + r * 6 + c
	return _synth(6, 7, 1000.0, 2614000.0, 1101000.0, cut, h)


func test_cut_nan_layout_is_verified_and_not_mirrored() -> void:
	for at: Vector2i in [Vector2i(10, 5), Vector2i(20, 5), Vector2i(15, 10), Vector2i(15, 0)]:
		var h := _fix_bytes("alpine/fixture.f32").to_float32_array()
		assert_false(is_nan(h[at.y * 31 + at.x]))
		h[at.y * 31 + at.x] = NAN
		var holed := h.to_byte_array()
		var p := _problem(_set_in(["sha256"], _sha256(holed)), holed)
		assert_string_contains(p, "NaN", true)
		assert_string_contains(p, "row %d, column %d" % [at.y, at.x])
	var h_in := _fix_bytes("alpine/fixture.f32").to_float32_array()
	h_in[5 * 31 + 15] = 400.0
	var filled := h_in.to_byte_array()
	var pin := _problem(_set_in(["sha256"], _sha256(filled)), filled)
	assert_string_contains(pin, "finite", true)
	assert_string_contains(pin, "row 5, column 15")
	var ok_p := _cut_case(OFF_CUT)
	assert_eq(AlpineGrid.new()._read(ok_p, WorldConfig.from_manifest(ok_p)), "")
	for mir in [
		[Vector2i(3, 2), Vector2i(4, 2), Vector2i(3, 3), Vector2i(4, 3)],
		[Vector2i(1, 3), Vector2i(2, 3), Vector2i(1, 4), Vector2i(2, 4)],
		[Vector2i(3, 3), Vector2i(4, 3), Vector2i(3, 4), Vector2i(4, 4)]
	]:
		var mp := _cut_case(OFF_CUT, mir)
		assert_string_contains(AlpineGrid.new()._read(mp, WorldConfig.from_manifest(mp)), "cut_box")


func test_path_traversal_file_refusals_zero_byte_decode_and_release_hints() -> void:
	for key in ["file", "colour_file", "shadows_file"]:
		for bad: Variant in [
			"/a/b", "a\\b", "C:/b", "a:b", "a//b", "./b", "", "a/../b", 5.0, null, ["a"], true
		]:
			_refused(_set_in([key], bad), "plain relative path")
	var bad_rgb := Image.create(149, 100, false, Image.FORMAT_RGB8).save_jpg_to_buffer(0.92)
	var bad_rgb2 := Image.create(150, 99, false, Image.FORMAT_RGB8).save_jpg_to_buffer(0.92)
	var bad_l8: PackedByteArray = _l8_png(29, 30, 0)["png"]
	var rgb_png := Image.create(30, 30, false, Image.FORMAT_RGB8).save_png_to_buffer()
	var good_png := _fix_bytes("alpine/fixture_shadows.png")
	var sh_img := Image.new()
	assert_eq(sh_img.load_png_from_buffer(good_png), OK)
	var sh_pix := sh_img.get_data()
	sh_pix[0] = 123
	var bad_pix := (
		Image.create_from_data(30, 30, false, Image.FORMAT_L8, sh_pix).save_png_to_buffer()
	)
	var k := PackedByteArray()
	var e := PackedByteArray()
	var short_f := _fix_bytes("alpine/fixture.f32").slice(0, 100)
	var flip_f := _fix_bytes("alpine/fixture.f32")
	flip_f[8] ^= 1
	var flip_j := _fix_bytes("photo/fixture_alpine.jpg")
	flip_j[100] ^= 1
	var flip_p := good_png.duplicate()
	flip_p[40] ^= 1
	for sp: Array in [
		["h miss", "", null, k, k, "is missing"],
		["h size", "sha256", short_f, k, k, "100 bytes"],
		["h sha", "", flip_f, k, k, "has SHA-256"],
		["c miss", "", k, null, k, "is missing"],
		["c sha", "", k, flip_j, k, "has SHA-256"],
		["c 0-byte", "colour_sha256", k, e, k, "cannot be decoded"],
		["c 149x100", "colour_sha256", k, bad_rgb, k, "decodes"],
		["c 150x99", "colour_sha256", k, bad_rgb2, k, "decodes"],
		["s miss", "", k, k, null, "is missing"],
		["s sha", "", k, k, flip_p, "has SHA-256"],
		["s 0-byte", "shadows_sha256", k, k, e, "cannot be decoded"],
		["s 29x30", "shadows_sha256", k, k, bad_l8, "decodes"],
		["s RGB8", "shadows_sha256", k, k, rgb_png, "not 30 x 30 L8"],
		["s pix", "shadows_sha256", k, k, bad_pix, "shadows_pixels_sha256"],
	]:
		var sha_key: String = sp[1]
		var cb := func(_m: Dictionary) -> void: pass
		if not sha_key.is_empty():
			var pay: PackedByteArray = (
				sp[2] if sha_key == "sha256" else (sp[3] if sha_key == "colour_sha256" else sp[4])
			)
			cb = _set_in([sha_key], _sha256(pay))
		var path := _write_case(cb, sp[2], sp[3], sp[4])
		if String(sp[0]).contains("0-byte"):
			var rel := (
				"photo/fixture_alpine.jpg"
				if String(sp[0]).begins_with("c ")
				else "alpine/fixture_shadows.png"
			)
			FileAccess.open(path.get_base_dir().path_join(rel), FileAccess.WRITE).close()
		var world := WorldConfig.from_manifest(path)
		ReleaseBuild.set_exported_for_tests(false)
		var dev := AlpineGrid.new()._read(path, world)
		assert_string_contains(dev, sp[5], true)
		assert_true(
			dev.ends_with("; python -m mattini alpine rebuilds it"), "%s: %s" % [sp[0], dev]
		)
		ReleaseBuild.set_exported_for_tests(true)
		var exp := AlpineGrid.new()._read(path, world)
		assert_string_contains(exp, sp[5], true)
		assert_true(exp.ends_with(RELEASE_HINT), "%s: %s" % [sp[0], exp])
		assert_false(exp.contains("python -m mattini"), exp)
	var g_h := PackedFloat32Array()
	g_h.resize(16 * 19)
	g_h.fill(100.0)
	var g_cut := {"e_min": 2615000.0, "e_max": 2615010.0, "n_min": 1094000.0, "n_max": 1094010.0}
	var gp := _synth(
		16,
		19,
		100.0,
		2615000.0,
		1095800.0,
		g_cut,
		g_h,
		Callable(),
		Marshalls.base64_to_raw(GRAY_JPEG_B64)
	)
	assert_string_contains(AlpineGrid.new()._read(gp, WorldConfig.from_manifest(gp)), "RGB8", true)


func _check_uniforms(mat: ShaderMaterial, col_tex: Texture2D, alpine: AlpineGrid) -> void:
	assert_same(mat.get_shader_parameter("albedo_texture"), col_tex)
	assert_same(mat.get_shader_parameter("capture_shadow"), alpine.shadows_texture)
	assert_eq(mat.get_shader_parameter("capture_shadow_rect"), alpine.shadows_rect())
	assert_eq(mat.get_shader_parameter("shadow_lift"), 3.0)


func test_create_alpine_geometry_normals_uvs_winding_and_uniforms() -> void:
	var path := _repo(ALPINE_FIXTURE)
	var fix_world := WorldConfig.from_manifest(path)
	var fix_alp := AlpineGrid.from_manifest(path, fix_world)
	_check_alpine_mesh(
		SurroundingsLoader.create_alpine(fix_alp, _parent()),
		fix_alp,
		fix_world,
		_parse(path)["alpine"],
		120
	)


func _check_alpine_mesh(
	root: Node3D, alpine: AlpineGrid, world: WorldConfig, block: Dictionary, skirt_segs: int
) -> void:
	assert_eq(root.name, &"Alpine")
	assert_eq(root.transform, Transform3D.IDENTITY)
	for child in root.get_children():
		assert_eq((child as Node3D).transform, Transform3D.IDENTITY)
	var box: Dictionary = block["lv95_box"]
	var s := float(block["spacing_m"])
	var orig := world.to_local(float(box["e_min"]), float(box["n_max"]), world.height_offset)
	var mat_first: ShaderMaterial = null
	var tri_count := 0
	for chunk in _chunks(root):
		assert_eq(chunk.cast_shadow, GeometryInstance3D.SHADOW_CASTING_SETTING_ON)
		var mat := chunk.mesh.surface_get_material(0) as ShaderMaterial
		mat_first = mat if mat_first == null else mat_first
		assert_same(mat, mat_first)
		_check_uniforms(mat, alpine.colour_texture, alpine)
		for u in ["rock_albedo", "rock_normal", "rock_roughness"]:
			assert_not_null(mat.get_shader_parameter(u), u)
		var aabb := chunk.mesh.get_aabb()
		assert_true(aabb.position.is_finite() and aabb.size.is_finite())
		var arr := (chunk.mesh as ArrayMesh).surface_get_arrays(0)
		var verts: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
		var norms: PackedVector3Array = arr[Mesh.ARRAY_NORMAL]
		var uvs: PackedVector2Array = arr[Mesh.ARRAY_TEX_UV]
		var idx: PackedInt32Array = arr[Mesh.ARRAY_INDEX]
		for k in verts.size():
			var v := verts[k]
			assert_true(v.is_finite())
			var col := roundi((v.x - orig.x) / s)
			var row := roundi((v.z - orig.z) / s)
			var wxz := world.to_local(
				float(box["e_min"]) + col * s, float(box["n_max"]) - row * s, world.height_offset
			)
			assert_almost_eq(v.x, wxz.x, 0.001)
			assert_almost_eq(v.z, wxz.z, 0.001)
			assert_eq(v.y, alpine.height(col, row))
			var wn := _exp_normal(alpine.columns, alpine.rows, s, alpine.heights, col, row)
			assert_true(norms[k].distance_to(wn) < 0.001)
			assert_true(
				(
					uvs[k].distance_to(
						Vector2(col / (alpine.columns - 1.0), row / (alpine.rows - 1.0))
					)
					< 1e-6
				)
			)
		for t in range(0, idx.size(), 3):
			tri_count += 1
			var cross := (verts[idx[t + 1]] - verts[idx[t]]).cross(
				verts[idx[t + 2]] - verts[idx[t]]
			)
			assert_lt(cross.y, 0.0)
	assert_gt(tri_count, 0)
	var skirt := root.get_node_or_null("Skirt") as MeshInstance3D
	assert_not_null(skirt)
	var smat := skirt.mesh.surface_get_material(0) as ShaderMaterial
	assert_not_same(smat, mat_first)
	assert_eq(smat.shader.resource_path, SKIRT_SHADER_PATH)
	_check_uniforms(smat, alpine.colour_texture, alpine)
	var sa := _arrays(root, "Skirt")
	var sv: PackedVector3Array = sa[Mesh.ARRAY_VERTEX]
	var sn: PackedVector3Array = sa[Mesh.ARRAY_NORMAL]
	var suv: PackedVector2Array = sa[Mesh.ARRAY_TEX_UV]
	assert_eq(sv.size(), skirt_segs * 4)
	assert_eq((sa[Mesh.ARRAY_INDEX] as PackedInt32Array).size(), skirt_segs * 6)
	for q in skirt_segs:
		for c in 2:
			var top := sv[q * 4 + c]
			assert_almost_eq(top.y - sv[q * 4 + 2 + c].y, SurroundingsLoader.SKIRT_DEPTH_M, 0.001)
			assert_almost_eq(sn[q * 4 + c].y, 0.0, 0.001)
			var exp_uv := Vector2(
				roundi((top.x - alpine.x_min) / s) / (alpine.columns - 1.0),
				roundi((top.z - alpine.z_min) / s) / (alpine.rows - 1.0)
			)
			assert_true(suv[q * 4 + c].distance_to(exp_uv) < 1e-6)


func _hand_alpine(cols: int, rows: int, cut_from: int = -1, cut_to: int = -1) -> AlpineGrid:
	var a := AlpineGrid.new()
	a.area = "multi"
	a.columns = cols
	a.rows = rows
	a.spacing_m = 10.0
	a.x_min = -1600.0
	a.z_min = -1600.0
	a.heights = PackedFloat32Array()
	a.heights.resize(cols * rows)
	for r in rows:
		for c in cols:
			var cut := (
				cut_from >= 0 and c >= cut_from and c <= cut_to and r >= cut_from and r <= cut_to
			)
			a.heights[r * cols + c] = (
				NAN if cut else 200.0 + 3.0 * sin(c / 7.0) + 2.0 * cos(r / 5.0)
			)
	a.colour_texture = ImageTexture.create_from_image(Image.create(4, 4, false, Image.FORMAT_RGB8))
	a.shadows_texture = ImageTexture.create_from_image(Image.create(4, 4, false, Image.FORMAT_L8))
	a.shadows_x0 = -1600.0
	a.shadows_z0 = -1600.0
	a.shadows_width_m = 100.0
	a.shadows_depth_m = 100.0
	return a


func test_create_alpine_splits_multi_chunks_above_160_squares() -> void:
	assert_eq(SurroundingsLoader.ALPINE_CHUNK_SQUARES, 160)
	var a6 := _hand_alpine(322, 163)
	var r6 := SurroundingsLoader.create_alpine(a6, _parent())
	var want := {
		"Chunk_0_0": 160 * 160,
		"Chunk_1_0": 160 * 160,
		"Chunk_2_0": 160,
		"Chunk_0_1": 160 * 2,
		"Chunk_1_1": 160 * 2,
		"Chunk_2_1": 2
	}
	var chunks := _chunks(r6)
	assert_eq(chunks.size(), 6)
	var shared_mat := chunks[0].mesh.surface_get_material(0)
	for ch in chunks:
		assert_same(ch.mesh.surface_get_material(0), shared_mat)
		assert_eq(ch.transform, Transform3D.IDENTITY)
		assert_eq(_idx_n(r6, String(ch.name)), 6 * want[String(ch.name)])
	var seam := Vector3(a6.x_min + 1600.0, a6.height(160, 80), a6.z_min + 800.0)
	var exp_n := _exp_normal(a6.columns, a6.rows, 10.0, a6.heights, 160, 80)
	for cname in ["Chunk_0_0", "Chunk_1_0"]:
		var arr := _arrays(r6, cname)
		var verts: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
		var norms: PackedVector3Array = arr[Mesh.ARRAY_NORMAL]
		var found := 0
		for k in verts.size():
			if absf(verts[k].x - seam.x) < 1e-3 and absf(verts[k].z - seam.z) < 1e-3:
				found += 1
				assert_almost_eq(norms[k].x, exp_n.x, 0.001)
				assert_almost_eq(norms[k].z, exp_n.z, 0.001)
		assert_eq(found, 1)
	var r8 := SurroundingsLoader.create_alpine(_hand_alpine(481, 481, 161, 319), _parent())
	assert_eq(_chunks(r8).size(), 8)
	assert_null(r8.get_node_or_null("Chunk_1_1"))


func test_outer_surroundings_3arg_cuts_seam_normals_skirt_and_edges() -> void:
	var path := _repo(ALPINE_FIXTURE)
	var alpine := AlpineGrid.from_manifest(path, WorldConfig.from_manifest(path))
	var outer := SurroundingsGrid.new()
	outer.area = "outer_syn"
	outer.spacing_m = 500.0
	outer.columns = 11
	outer.rows = 9
	outer.x_min = 2614000.0 - 2616500.13
	outer.z_min = -(1097000.0 - 1095500.44)
	outer.cut_box = {"e_min": 2616000.0, "e_max": 2617000.0, "n_min": 1095000.0, "n_max": 1096000.0}
	outer.heights = PackedFloat32Array()
	outer.heights.resize(99)
	for r in 9:
		for c in 11:
			outer.heights[r * 11 + c] = 500.0 + 30.0 * sin(c * 0.8) + 20.0 * cos(r * 0.7)
	outer.colour_texture = ImageTexture.create_from_image(
		Image.create(4, 4, false, Image.FORMAT_RGB8)
	)
	var orig_h := outer.heights.duplicate()
	var with_alp := SurroundingsLoader.create(outer, _parent(), alpine)
	assert_eq(outer.heights, orig_h)
	var ch := with_alp.get_node("Chunk_0_0") as MeshInstance3D
	var mat := ch.mesh.surface_get_material(0) as ShaderMaterial
	_check_uniforms(mat, outer.colour_texture, alpine)
	for u in ["rock_albedo", "rock_normal", "rock_roughness"]:
		assert_not_null(mat.get_shader_parameter(u), u)
	assert_eq(_idx_n(with_alp, "Chunk_0_0"), 6 * 56)
	var arr := _arrays(with_alp, "Chunk_0_0")
	var verts: PackedVector3Array = arr[Mesh.ARRAY_VERTEX]
	var norms: PackedVector3Array = arr[Mesh.ARRAY_NORMAL]
	var edge_pos := Vector3(outer.x_min + 1000.0, outer.height(2, 3), outer.z_min + 1500.0)
	var in_hole := func(c: int, r: int) -> bool: return c > 2 and c < 8 and r > 2 and r < 6
	var wn := _exp_normal(11, 9, 500.0, outer.heights, 2, 3, in_hole)
	for k in verts.size():
		if absf(verts[k].x - edge_pos.x) < 1e-3 and absf(verts[k].z - edge_pos.z) < 1e-3:
			assert_almost_eq(norms[k].x, wn.x, 0.001)
			assert_almost_eq(norms[k].z, wn.z, 0.001)
	var skirt := with_alp.get_node_or_null("Skirt") as MeshInstance3D
	assert_not_null(skirt)
	assert_eq(skirt.cast_shadow, GeometryInstance3D.SHADOW_CASTING_SETTING_OFF)
	var smat := skirt.mesh.surface_get_material(0) as ShaderMaterial
	assert_not_same(smat, mat)
	assert_eq(smat.shader.resource_path, SKIRT_SHADER_PATH)
	_check_uniforms(smat, outer.colour_texture, alpine)
	assert_eq(_idx_n(with_alp, "Skirt"), 6 * 20)

	for cfg: Array in [
		[500.0, 1000.0, 1000.0, 79, 4],
		[2400.0, 800.0, 1200.0, -1, -1],
	]:
		var syn := _hand_alpine(2, 2)
		syn.spacing_m = cfg[0]
		syn.x_min = outer.x_min + cfg[1]
		syn.z_min = outer.z_min + cfg[2]
		var res := SurroundingsLoader.create(outer, _parent(), syn)
		if cfg[3] >= 0:
			assert_eq(_idx_n(res, "Chunk_0_0"), 6 * int(cfg[3]))
			assert_eq(_idx_n(res, "Skirt"), 6 * int(cfg[4]))
		else:
			for v: Vector3 in _arrays(res, "Chunk_0_0")[Mesh.ARRAY_VERTEX]:
				var ix := v.x > syn.x_min + 1.0 and v.x < syn.x_min + 2399.0
				assert_false(ix and v.z > syn.z_min + 1.0 and v.z < syn.z_min + 2399.0)
			assert_not_null(res.get_node_or_null("Skirt"))
	var w_frac := WorldConfig.from_manifest(path)
	var syn_s := _hand_alpine(41, 3)
	syn_s.spacing_m = 500.0
	syn_s.x_min = w_frac.to_local(2584000.0, 1095500.0, 0.0).x
	syn_s.z_min = w_frac.to_local(2584000.0, 1095500.0, 0.0).z
	var out_s := SurroundingsGrid.new()
	out_s.spacing_m = 500.0
	out_s.columns = 81
	out_s.rows = 5
	out_s.x_min = w_frac.to_local(2570000.0, 1096000.0, 0.0).x
	out_s.z_min = w_frac.to_local(2570000.0, 1096000.0, 0.0).z
	out_s.heights = PackedFloat32Array()
	out_s.heights.resize(405)
	out_s.heights.fill(400.0)
	out_s.colour_texture = outer.colour_texture
	var ew := w_frac.to_local(2584000.0, 1095000.0, 0.0)
	var has_ew := false
	for ch_f in _chunks(SurroundingsLoader.create(out_s, _parent(), syn_s)):
		for v: Vector3 in ch_f.mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX]:
			has_ew = has_ew or (absf(v.x - ew.x) < 0.05 and absf(v.z - ew.z) < 0.05)
	assert_true(has_ew, "west seam vertex on interior row must NOT be cut")
