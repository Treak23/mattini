extends GutTest
## Pinning tests for brief M4-07, re-pinned by brief v0.6.0-08 (design §3; this header changes
## and one test is added by the release session's ruling of 2026-11-02, every other test is
## M4-07's): SurroundingsGrid reads the manifest's surroundings block and its heights file,
## checked, and places the grid through WorldConfig.
##
## Pinned decisions (design §1 and §3; brief v0.6.0-04's files): the block holds the description
## the surroundings step writes, verbatim, with the keys area, columns, cut_box, file, format
## ("f32-le"), lv95_box, rows, sha256, source {attribution, collection, dataset
## ("swissaltiregio"), edition, entry_sha256}, spacing_m and world_sha256, and the colour's nine
## keys (colour_*, filled_fraction: test_v060_08_surroundings_colour.gd), no other. Its file holds
## columns x rows little-endian float32 local heights, rows north to south, columns west to
## east, NaN at the vertices strictly inside cut_box. The reader checks that layout (design §3):
## a heights file whose NaN are not exactly those vertices (a NaN outside, or a finite height
## inside) is refused naming NaN and cut_box, even when its SHA-256 is the block's (the session's
## ruling). Row r, column c is the vertex at LV95
## (e_min + c·s, n_max − r·s); x_min and z_min are WorldConfig.to_local of the box's
## north-west corner, never an origin subtracted in this reader; only the owner's axes are
## accepted. The shared fixture (tests/shared/surroundings_fixture/generated/, its vectors in
## tests/shared/surroundings_vectors.json, design's, computed two independent ways) is read
## as the pipeline writes it: 6 columns x 7 rows at 3000 m, 6 NaN.
## Every problem is refused with one push_error "SurroundingsGrid: <manifest path>: <problem>"
## and a null result, never a plausible grid (Hard Rule 2). Each value read from the manifest
## is compared through ManifestValue (brain.md H26: a value of another type is refused, not a
## runtime error that lets the block through). The refusals the owner fixes by re-running the
## pipeline name `python -m mattini surroundings` (outside an exported build: the file messages
## end with ReleaseBuild.file_hint, test_v060_08_surroundings_colour.gd). These cases copy only
## the heights file: every refusal here comes before the colour file is looked at.
##
## Does NOT prove: that the mesh is built from these heights in the right place
## (test_m4_07_surroundings_loader.gd); that the real village's file reads the same way (the
## main scene's run, brief v0.6.0-09); that anything is drawn right (no GPU; the owner's PC).

const SCRATCH_DIR := "user://test_m4_07_surroundings_grid"
const COMMAND := "python -m mattini surroundings"
const FIXTURE_DIR := "tests/shared/surroundings_fixture/generated"
const F32 := "surroundings/fixture.f32"

var _cases := 0


func _repo_file(rel: String) -> String:
	return ProjectSettings.globalize_path("res://").path_join("..").path_join(rel)


func _manifest_path() -> String:
	return _repo_file(FIXTURE_DIR.path_join("manifest.json"))


func _parse(path: String) -> Dictionary:
	var json := JSON.new()
	assert_eq(json.parse(FileAccess.get_file_as_string(path)), OK, "%s parses" % path)
	return json.data if typeof(json.data) == TYPE_DICTIONARY else {}


func _vectors() -> Dictionary:
	return _parse(_repo_file("tests/shared/surroundings_vectors.json"))


func _fixture_f32() -> PackedByteArray:
	return FileAccess.get_file_as_bytes(_repo_file(FIXTURE_DIR.path_join(F32)))


func _read_fixture() -> SurroundingsGrid:
	var path := _manifest_path()
	return SurroundingsGrid.from_manifest(path, WorldConfig.from_manifest(path))


func after_all() -> void:
	_remove_tree(SCRATCH_DIR)


func _remove_tree(dir: String) -> void:
	for sub in DirAccess.get_directories_at(dir):
		_remove_tree(dir.path_join(sub))
	for file in DirAccess.get_files_at(dir):
		DirAccess.remove_absolute(dir.path_join(file))
	DirAccess.remove_absolute(dir)


func _sha256(data: PackedByteArray) -> String:
	var context := HashingContext.new()
	context.start(HashingContext.HASH_SHA256)
	context.update(data)
	return context.finish().hex_encode()


func test_the_fixture_grid_is_read_as_designed() -> void:
	var grid := _read_fixture()
	assert_not_null(grid, "the fixture's surroundings are read")
	if grid == null:
		return
	assert_eq(grid.area, "fixture")
	assert_eq([grid.columns, grid.rows, grid.spacing_m], [6, 7, 3000.0])
	assert_eq(grid.dataset, "swissaltiregio")
	assert_eq(grid.edition, "2026-06")
	assert_eq(grid.attribution, "© swisstopo (synthetic test heights, not swissALTIRegio data)")
	# E 2613000 − 2618250 and −(N 1110000 − 1101750), through WorldConfig.
	assert_eq([grid.x_min, grid.z_min], [-5250.0, -8250.0], "the north-west corner, local")
	assert_eq(grid.heights.size(), 42, "one height per vertex")
	assert_eq(
		grid.heights.to_byte_array(), _fixture_f32(), "the heights are the file's, byte for byte"
	)
	var nan := 0
	for value in grid.heights:
		if is_nan(value):
			nan += 1
	assert_eq(nan, 6, "the cut's six vertices are NaN")
	assert_eq(
		grid.cut_box,
		{"e_max": 2625000.0, "e_min": 2616000.0, "n_max": 1107000.0, "n_min": 1095000.0},
		"the area box the pipeline cut"
	)


func test_every_named_vertex_has_its_height() -> void:
	var grid := _read_fixture()
	assert_not_null(grid, "the fixture's surroundings are read")
	if grid == null:
		return
	var vertices: Array = _vectors()["vertices"]
	assert_eq(vertices.size(), 14, "the vectors name 14 vertices")
	for v: Dictionary in vertices:
		var name := "row %d, column %d" % [v["row"], v["column"]]
		var found := grid.height(int(v["column"]), int(v["row"]))
		if v["local_y"] == null:
			assert_true(is_nan(found), "%s is in the cut: NaN, found %s" % [name, found])
		else:
			assert_eq(found, float(v["local_y"]), name)


## Writes a copy of the fixture's generated folder whose manifest is changed by
## [param change] (a Callable taking the manifest Dictionary) and whose heights file is
## [param f32] (null leaves it out; an empty array keeps the fixture's); returns its path.
func _write_case(change: Callable, f32: Variant = PackedByteArray()) -> String:
	_cases += 1
	var dir := SCRATCH_DIR.path_join("case_%d" % _cases)
	DirAccess.make_dir_recursive_absolute(dir.path_join("surroundings"))
	var manifest := _parse(_manifest_path())
	change.call(manifest)
	var out := FileAccess.open(dir.path_join("manifest.json"), FileAccess.WRITE)
	out.store_string(JSON.stringify(manifest, "  ", true, true))
	out.close()
	if f32 != null:
		var bytes: PackedByteArray = f32 if not f32.is_empty() else _fixture_f32()
		var file := FileAccess.open(dir.path_join(F32), FileAccess.WRITE)
		file.store_buffer(bytes)
		file.close()
	return dir.path_join("manifest.json")


## The case at [param path] is refused: null, and exactly one push_error naming the path (and
## [param needle], when given), which is marked handled.
func _assert_refused(path: String, why: String, needle := "", world: WorldConfig = null) -> void:
	if world == null:
		world = WorldConfig.from_manifest(path)
	assert_not_null(world, "%s: the case's world block itself is valid" % why)
	var grid := SurroundingsGrid.from_manifest(path, world)
	assert_null(grid, "%s is refused" % why)
	var naming := 0
	var found := false
	for error in get_errors():
		if error.handled or not error.is_push_error() or not error.contains_text(path):
			continue
		naming += 1
		error.handled = true
		if error.contains_text("SurroundingsGrid: %s: " % path):
			found = found or needle == "" or error.contains_text(needle)
	assert_eq(naming, 1, "%s: one push_error names %s" % [why, path])
	assert_true(found, "%s: it reads 'SurroundingsGrid: %s: …%s…'" % [why, path, needle])


func _set_key(key: String, value: Variant) -> Callable:
	return func(m: Dictionary) -> void: m["surroundings"][key] = value


func test_no_surroundings_built_names_the_command() -> void:
	var path := _write_case(func(m: Dictionary) -> void: m["surroundings"] = null)
	_assert_refused(path, "no surroundings block", COMMAND)


func test_surroundings_built_for_another_world_are_refused() -> void:
	var path := _write_case(_set_key("world_sha256", "0".repeat(64)))
	_assert_refused(path, "another world's surroundings", COMMAND)


func test_a_world_sha256_of_another_type_is_refused() -> void:
	# brain.md H26: `!=` between a float and a String is a runtime error that let a block of
	# M3's readers through; ManifestValue.differs refuses it.
	var path := _write_case(_set_key("world_sha256", 5.0))
	_assert_refused(path, "a numeric world_sha256", "world_sha256")


func test_a_rotated_world_is_refused() -> void:
	var rotate := func(m: Dictionary) -> void:
		m["world"]["axes"] = {"x": "+n", "y": "+h", "z": "+e"}
	_assert_refused(_write_case(rotate), "a world without the owner's axes", "axes")


func test_a_world_config_of_another_manifest_is_refused() -> void:
	var other := _repo_file("tests/shared/surfaces_fixture/generated/manifest.json")
	var path := _write_case(func(_m: Dictionary) -> void: pass)
	_assert_refused(
		path,
		"another manifest's WorldConfig",
		"not read from this manifest",
		WorldConfig.from_manifest(other)
	)


func test_another_format_is_refused() -> void:
	_assert_refused(_write_case(_set_key("format", "f32-be")), "another format", "format")


func test_a_block_with_another_key_set_is_refused() -> void:
	var path := _write_case(_set_key("cell_m", 3000.0))
	_assert_refused(path, "a block with a key too many", "cell_m")


func test_another_dataset_is_refused() -> void:
	var change := func(m: Dictionary) -> void:
		m["surroundings"]["source"]["dataset"] = "swissalti3d"
	_assert_refused(_write_case(change), "another dataset", "swissaltiregio")


func test_a_spacing_of_another_type_is_refused() -> void:
	_assert_refused(_write_case(_set_key("spacing_m", "3000")), "a text spacing", "spacing_m")


func test_columns_that_do_not_fit_the_box_are_refused() -> void:
	# 5 columns of 3000 m in a 15 km box: a reader that trusts the count reads a sheared grid.
	_assert_refused(_write_case(_set_key("columns", 5.0)), "5 columns in a 15 km box", "columns")


func test_rows_that_do_not_fit_the_box_are_refused() -> void:
	_assert_refused(_write_case(_set_key("rows", 6.0)), "6 rows in an 18 km box", "rows")


func test_a_cut_box_outside_the_box_is_refused() -> void:
	var change := func(m: Dictionary) -> void: m["surroundings"]["cut_box"]["e_max"] = 2631000.0
	_assert_refused(_write_case(change), "a cut reaching past the box", "cut_box")


func test_a_file_outside_the_manifest_s_folder_is_refused() -> void:
	var path := _write_case(_set_key("file", "../surroundings/fixture.f32"))
	_assert_refused(path, "a path leaving the folder", "file")


func test_a_missing_file_is_refused_naming_the_command() -> void:
	var path := _write_case(func(_m: Dictionary) -> void: pass, null)
	_assert_refused(path, "a missing heights file", "fixture.f32")
	# Its message names the step that rebuilds it.
	path = _write_case(func(_m: Dictionary) -> void: pass, null)
	_assert_refused(path, "a missing heights file", COMMAND)


func test_a_file_of_another_size_is_refused() -> void:
	# One float short, its SHA-256 recorded: only the size check can refuse it.
	var short := _fixture_f32().slice(0, 164)
	var path := _write_case(_set_key("sha256", _sha256(short)), short)
	_assert_refused(path, "a heights file of 164 bytes", "164")


func test_a_damaged_file_is_refused() -> void:
	var f32 := _fixture_f32()
	f32[20] = f32[20] ^ 1
	_assert_refused(
		_write_case(func(_m: Dictionary) -> void: pass, f32), "one bit flipped", "SHA-256"
	)


func test_heights_not_nan_exactly_in_the_cut_are_refused() -> void:
	# The SHA-256 recorded each time, so only the NaN layout check can refuse it (design §3).
	var heights := _fixture_f32().to_float32_array()
	assert_true(is_nan(heights[3 * 6 + 2]), "row 3, column 2 lies strictly inside the cut")
	heights[3 * 6 + 2] = 2500.0
	var filled := heights.to_byte_array()
	var path := _write_case(_set_key("sha256", _sha256(filled)), filled)
	_assert_refused(path, "a finite height inside the cut", "NaN")
	heights = _fixture_f32().to_float32_array()
	assert_false(is_nan(heights[0]), "row 0, column 0 lies outside the cut")
	heights[0] = NAN
	var holed := heights.to_byte_array()
	path = _write_case(_set_key("sha256", _sha256(holed)), holed)
	_assert_refused(path, "a NaN outside the cut", "cut_box")
	_check_cut_tiles_mask_and_refusals()
	_check_optional_shadows_and_refusals()


func _write_tile_case(
	cut_tiles: Variant,
	include_cut_box: bool,
	mutator := Callable(),
	heights_override := PackedFloat32Array(),
	extra_files := {}
) -> String:
	_cases += 1
	var dir := SCRATCH_DIR.path_join("case_%d" % _cases)
	DirAccess.make_dir_recursive_absolute(dir.path_join("surroundings"))
	var manifest := _parse(_manifest_path())
	var cols := 17
	var rows := 17
	var spacing := 250.0
	var e_min := 2610000.0
	var n_max := 1094000.0
	var l_tiles := ["2611-1091", "2612-1091", "2611-1092"]
	var heights := heights_override.duplicate()
	if heights.is_empty():
		heights.resize(cols * rows)
		for r in rows:
			for c in cols:
				var e := e_min + c * spacing
				var n := n_max - r * spacing
				var in_l := (
					(e > 2611000.0 and e < 2613000.0 and n > 1091000.0 and n < 1092000.0)
					or (e > 2611000.0 and e < 2612000.0 and n >= 1092000.0 and n < 1093000.0)
				)
				heights[r * cols + c] = NAN if in_l else 1500.0 + c * 2.0 - r
	var f32 := heights.to_byte_array()
	var block: Dictionary = manifest["surroundings"]
	block["columns"] = float(cols)
	block["rows"] = float(rows)
	block["spacing_m"] = spacing
	block["lv95_box"] = {
		"e_min": e_min, "e_max": e_min + 4000.0, "n_min": n_max - 4000.0, "n_max": n_max
	}
	if include_cut_box:
		block["cut_box"] = {
			"e_min": 2611000.0, "e_max": 2613000.0, "n_min": 1091000.0, "n_max": 1093000.0
		}
	else:
		block.erase("cut_box")
	block["cut_tiles"] = cut_tiles if cut_tiles != null else l_tiles
	block["sha256"] = _sha256(f32)
	block["colour_cell_m"] = spacing
	block["colour_columns"] = float(cols - 1)
	block["colour_rows"] = float(rows - 1)
	var img := Image.create(cols - 1, rows - 1, false, Image.FORMAT_RGB8)
	img.fill(Color8(100, 120, 140))
	var jpg := img.save_jpg_to_buffer(0.92)
	block["colour_sha256"] = _sha256(jpg)
	block["colour_pixels_sha256"] = _sha256(img.get_data())
	if mutator.is_valid():
		mutator.call(manifest)
	var out := FileAccess.open(dir.path_join("manifest.json"), FileAccess.WRITE)
	out.store_string(JSON.stringify(manifest, "  ", true, true))
	out.close()
	for pair: Array in [[F32, f32], ["surroundings/fixture_colour.jpg", jpg]]:
		var file := FileAccess.open(dir.path_join(pair[0]), FileAccess.WRITE)
		file.store_buffer(pair[1])
		file.close()
	for rel: String in extra_files:
		var ef := FileAccess.open(dir.path_join(rel), FileAccess.WRITE)
		ef.store_buffer(extra_files[rel])
		ef.close()
	return dir.path_join("manifest.json")


func _check_cut_tiles_mask_and_refusals() -> void:
	for include_box: bool in [false, true]:
		var p := _write_tile_case(null, include_box)
		var g := SurroundingsGrid.from_manifest(p, WorldConfig.from_manifest(p))
		assert_not_null(g, "L-shaped cut_tiles read (include_cut_box=%s)" % include_box)
		if g == null:
			continue
		assert_true(g.has_cut_tiles(), "has_cut_tiles is true")
		assert_eq(g.cut_tiles.size(), 3, "3 cut tiles stored")
		# Shared interior edge (E=2612000, N=1091500 -> col 8, row 10) must be NaN.
		assert_true(is_nan(g.height(8, 10)), "shared interior cut_tiles edge is NaN")
		# Concave corner (E=2612000, N=1092000 -> col 8, row 8) touches uncut 2612-1092 -> finite.
		assert_false(is_nan(g.height(8, 8)), "concave corner touching uncut tile stays finite")
		# Uncut tile 2612-1092 interior (E=2612500, N=1092500 -> col 10, row 6) stays finite.
		assert_false(is_nan(g.height(10, 6)), "uncut tile inside bounding cut_box stays finite")
		var w := WorldConfig.from_manifest(p)
		var in_cut := w.to_local(2611500.0, 1091500.0, 0.0)
		assert_true(is_nan(g.height_at(in_cut.x, in_cut.z)), "height_at inside cut_tiles is NaN")
		var in_concave := w.to_local(2612500.0, 1092500.0, 0.0)
		assert_false(
			is_nan(g.height_at(in_concave.x, in_concave.z)),
			"height_at inside uncut concave tile is finite"
		)
	_assert_refused(_write_tile_case("bad", false), "non-array cut_tiles", "cut_tiles")
	_assert_refused(_write_tile_case(["2611_1091"], false), "bad tile id", "cut_tiles")
	_assert_refused(
		_write_tile_case(["2611-1091", "2611-1091"], false), "duplicate tile", "cut_tiles"
	)
	_assert_refused(_write_tile_case(["2609-1091"], false), "out-of-box tile", "cut_tiles")
	# Finite vertex on shared interior edge (col 8, row 10) -> refused naming NaN and cut_tiles.
	var p_ok := _write_tile_case(null, false)
	var g_ok := SurroundingsGrid.from_manifest(p_ok, WorldConfig.from_manifest(p_ok))
	var h_bad := g_ok.heights.duplicate()
	h_bad[10 * 17 + 8] = 1500.0
	_assert_refused(
		_write_tile_case(null, false, Callable(), h_bad),
		"finite on shared interior edge",
		"cut_tiles"
	)
	var h_extra := g_ok.heights.duplicate()
	h_extra[6 * 17 + 10] = NAN
	_assert_refused(
		_write_tile_case(null, false, Callable(), h_extra), "NaN in uncut concave tile", "cut_tiles"
	)


func _check_optional_shadows_and_refusals() -> void:
	var sh_img := Image.create_empty(8, 8, false, Image.FORMAT_L8)
	sh_img.fill(Color(0.5, 0.5, 0.5, 1.0))
	var sh_png := sh_img.save_png_to_buffer()
	var add_sh := func(m: Dictionary) -> void:
		var b: Dictionary = m["surroundings"]
		b["shadows_box"] = b["lv95_box"].duplicate()
		b["shadows_cell_m"] = 500.0
		b["shadows_columns"] = 8.0
		b["shadows_rows"] = 8.0
		b["shadows_file"] = "surroundings/sh.png"
		b["shadows_format"] = "png-l8"
		b["shadows_sha256"] = _sha256(sh_png)
		b["shadows_pixels_sha256"] = _sha256(sh_img.get_data())
	var p := _write_tile_case(
		null, false, add_sh, PackedFloat32Array(), {"surroundings/sh.png": sh_png}
	)
	var g := SurroundingsGrid.from_manifest(p, WorldConfig.from_manifest(p))
	assert_not_null(g, "surroundings with optional shadows_texture reads")
	if g != null:
		assert_not_null(g.shadows_texture, "shadows_texture decoded")
		assert_eq(g.shadows_rect(), Vector4(g.x_min, g.z_min, 4000.0, 4000.0), "shadows_rect")
	var partial := func(m: Dictionary) -> void:
		add_sh.call(m)
		m["surroundings"].erase("shadows_sha256")
	_assert_refused(
		_write_tile_case(
			null, false, partial, PackedFloat32Array(), {"surroundings/sh.png": sh_png}
		),
		"partial shadow keys",
		"shadows"
	)
	var bad_pix := func(m: Dictionary) -> void:
		add_sh.call(m)
		m["surroundings"]["shadows_pixels_sha256"] = "0".repeat(64)
	_assert_refused(
		_write_tile_case(
			null, false, bad_pix, PackedFloat32Array(), {"surroundings/sh.png": sh_png}
		),
		"wrong shadows_pixels_sha256",
		"shadows_pixels_sha256"
	)
