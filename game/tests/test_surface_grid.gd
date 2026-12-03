extends GutTest
## Pinning tests for brief M3-10: SurfaceGrid reads the manifest's surfaces block and its
## class PNG, checked, and places the rectangle through WorldConfig.
##
## Pinned decisions (m3-design §4 "Game" and §9; brief M3-06's PNG): the shared surfaces
## fixture (tests/shared/surfaces_fixture/generated/, its vectors in
## tests/shared/surfaces_vectors.json, computed by design two independent ways) is read as
## the pipeline writes it: a PNG of 8-bit greyscale, filter 0 on every row, written by the
## pipeline's own stdlib writer, which Godot decodes natively (Image.load_png_from_buffer
## gives FORMAT_L8); 200 columns by 150 rows at 0.2 m, rows north to south, values 0 none,
## 1 rock, 2 water, 3 path, 4 road, 5 glacier; its decoded bytes' SHA-256 is the block's
## pixels_sha256.
## The rectangle's north-west corner is WorldConfig.to_local(e_min, n_max) (x0 12.0,
## z0 -1.0 here, never an origin subtracted in this reader); only the owner's axes are
## accepted. class_at(x, z) gives the class of the texel holding the local point: column
## floor((x - x0) / cell_m), row floor((z - z0) / cell_m); the rectangle is half-open (its
## west and north edges in, its east and south edges out) and a point outside it gives -1.
## Every problem is refused with one push_error naming the manifest and a null result,
## never a plausible grid (Hard Rule 2); the refusals the owner fixes by re-running the
## pipeline name `python -m mattini surfaces`.
##
## Since brief M3-R1-fix-1 (M3 review R1, P-03): the texture's bytes are compared with the class
## bytes, row by row (a texture made after a flip drew every class mirrored with these tests
## green).
##
## Does NOT prove: that the terrain shader samples the texture on the right texel (no GPU;
## the owner's PC does: test_m3_09_photo_shader.gd pins the shader's expressions as text only);
## that the real village's PNG reads the same way (the main scene's headless run does, as for
## the terrain).

const SCRATCH_DIR := "user://test_surface_grid"
const SURFACES_COMMAND := "python -m mattini surfaces"
const FIXTURE_DIR := "tests/shared/surfaces_fixture/generated"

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
	return _parse(_repo_file("tests/shared/surfaces_vectors.json"))


func _fixture_png() -> PackedByteArray:
	return FileAccess.get_file_as_bytes(_repo_file(FIXTURE_DIR.path_join("surfaces/fixture.png")))


func _read_fixture() -> SurfaceGrid:
	return SurfaceGrid.from_manifest(_manifest_path(), WorldConfig.from_manifest(_manifest_path()))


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


func test_godot_decodes_the_pipeline_s_png_natively() -> void:
	var block: Dictionary = _parse(_manifest_path())["surfaces"]
	var image := Image.new()
	assert_eq(image.load_png_from_buffer(_fixture_png()), OK, "Godot decodes the stdlib PNG")
	assert_eq(image.get_format(), Image.FORMAT_L8, "8-bit greyscale decodes to L8")
	assert_eq(image.get_size(), Vector2i(200, 150))
	var pixels := image.get_data()
	assert_eq(_sha256(pixels), block["pixels_sha256"], "the decoded bytes are the pipeline's")
	assert_eq(_sha256(pixels), _vectors()["pixels_sha256"]["0.2"], "and design's")


func test_the_fixture_grid_is_read_as_designed() -> void:
	var grid := _read_fixture()
	assert_not_null(grid, "the fixture's surfaces are read")
	if grid == null:
		return
	assert_eq(grid.area, "fixture")
	assert_eq(grid.dataset, "swisstlm3d")
	assert_eq(grid.edition, "2026-02")
	assert_eq(grid.attribution, "© swisstopo")
	assert_eq([grid.columns, grid.rows, grid.cell_m], [200, 150, 0.2])
	assert_eq([grid.x0, grid.z0], [12.0, -1.0], "the north-west corner, through WorldConfig")
	assert_almost_eq(grid.width_m, 40.0, 1e-9)
	assert_almost_eq(grid.depth_m, 30.0, 1e-9)
	assert_almost_eq(grid.rect(), Vector4(12.0, -1.0, 40.0, 30.0), Vector4.ONE * 1e-6)
	assert_not_null(grid.texture, "an ImageTexture of the classes")
	if grid.texture != null:
		assert_eq(grid.texture.get_size(), Vector2(200, 150))
		assert_eq(grid.texture.get_format(), Image.FORMAT_L8)


func test_the_texture_holds_the_class_bytes_row_by_row() -> void:
	# The shader reads the texture; class_at and the reader's tests read the decoded bytes. Two
	# copies of the classes that nothing compared: a texture made from the image after a flip
	# (M3 review R1, P-03, GM-surf-texture-flip) draws every class mirrored on the terrain
	# while class_at, the PNG's hash and the size and format checks all stay right.
	var block: Dictionary = _parse(_manifest_path())["surfaces"]
	var grid := _read_fixture()
	assert_not_null(grid, "the fixture's surfaces are read")
	if grid == null or grid.texture == null:
		return
	var image := grid.texture.get_image()
	assert_eq(image.get_format(), Image.FORMAT_L8, "the texture holds L8 bytes")
	var bytes := image.get_data()
	assert_eq(bytes.size(), grid.columns * grid.rows, "one byte per texel")
	assert_eq(_sha256(bytes), block["pixels_sha256"], "the texture's bytes are the decoded bytes")
	var first_wrong := -1
	for r in grid.rows:
		for c in grid.columns:
			var at := grid.class_at(
				grid.x0 + (c + 0.5) * grid.cell_m, grid.z0 + (r + 0.5) * grid.cell_m
			)
			if bytes[r * grid.columns + c] != at and first_wrong < 0:
				first_wrong = r
	assert_eq(
		first_wrong, -1, "every texel's byte is class_at's class at its centre (first wrong row)"
	)


func test_every_named_point_has_its_class() -> void:
	var grid := _read_fixture()
	var world := WorldConfig.from_manifest(_manifest_path())
	assert_not_null(grid, "the fixture's surfaces are read")
	if grid == null:
		return
	var points: Array = _vectors()["points"]
	assert_gt(points.size(), 40, "the vectors name points of every class and case")
	var seen := {}
	for p: Dictionary in points:
		var local: Array = p["local"]
		assert_eq(grid.class_at(local[0], local[1]), int(p["class"]), p["name"])
		seen[int(p["class"])] = true
		# The seam: the vectors' local point is the world config's (Hard Rule 4).
		var lv95: Array = p["lv95"]
		var placed := world.to_local(lv95[0], lv95[1], world.height_offset)
		var placed_xz := Vector2(placed.x, placed.z)
		assert_almost_eq(placed_xz, Vector2(local[0], local[1]), Vector2.ONE * 1e-4, p["name"])
	assert_eq(seen.size(), 5, "points of all five classes")


func test_the_rectangle_is_half_open_and_outside_is_minus_one() -> void:
	var grid := _read_fixture()
	assert_not_null(grid, "the fixture's surfaces are read")
	if grid == null:
		return
	for p: Dictionary in _vectors()["inside_edges"]:
		var local: Array = p["local"]
		assert_eq(grid.class_at(local[0], local[1]), int(p["class"]), p["name"])
	for p: Dictionary in _vectors()["outside"]:
		var local: Array = p["local"]
		assert_eq(grid.class_at(local[0], local[1]), -1, p["name"])


## Writes a copy of the fixture's generated folder whose manifest is changed by
## [param change] (a Callable taking the manifest Dictionary) and whose PNG is
## [param png] (null leaves it out; an empty array keeps the fixture's); returns its path.
func _write_case(change: Callable, png: Variant = PackedByteArray()) -> String:
	_cases += 1
	var dir := SCRATCH_DIR.path_join("case_%d" % _cases)
	DirAccess.make_dir_recursive_absolute(dir.path_join("surfaces"))
	var manifest := _parse(_manifest_path())
	change.call(manifest)
	var out := FileAccess.open(dir.path_join("manifest.json"), FileAccess.WRITE)
	out.store_string(JSON.stringify(manifest, "  ", true, true))
	out.close()
	if png != null:
		var bytes: PackedByteArray = png if not png.is_empty() else _fixture_png()
		var file := FileAccess.open(dir.path_join("surfaces/fixture.png"), FileAccess.WRITE)
		file.store_buffer(bytes)
		file.close()
	return dir.path_join("manifest.json")


func _assert_refused(path: String, why: String, needle := "") -> void:
	var world := WorldConfig.from_manifest(path)
	assert_not_null(world, "%s: the case's world block itself is valid" % why)
	var grid := SurfaceGrid.from_manifest(path, world)
	assert_null(grid, "%s is refused" % why)
	var found := false
	for error in get_errors():
		if (
			not found
			and not error.handled
			and error.is_push_error()
			and error.contains_text(path)
			and (needle == "" or error.contains_text(needle))
		):
			error.handled = true
			found = true
	assert_true(found, "%s: one push_error names %s %s" % [why, path, needle])


func _set_key(key: String, value: Variant) -> Callable:
	return func(m: Dictionary) -> void: m["surfaces"][key] = value


## A PNG Godot encodes from [param pixels] in [param image_format], and a change that
## records its SHA-256 in the block, as a pipeline would.
func _png_case(pixels: PackedByteArray, image_format: Image.Format) -> String:
	var image := Image.create_from_data(200, 150, false, image_format, pixels)
	var png := image.save_png_to_buffer()
	var sha := _sha256(png)
	return _write_case(func(m: Dictionary) -> void: m["surfaces"]["sha256"] = sha, png)


func test_no_surfaces_built_names_the_command() -> void:
	var path := _write_case(func(m: Dictionary) -> void: m["surfaces"] = null)
	_assert_refused(path, "no surfaces block", SURFACES_COMMAND)


func test_surfaces_built_for_another_world_are_refused() -> void:
	var path := _write_case(_set_key("world_sha256", "0".repeat(64)))
	_assert_refused(path, "another world's surfaces", SURFACES_COMMAND)


func test_a_rotated_world_is_refused() -> void:
	var rotate := func(m: Dictionary) -> void:
		m["world"]["axes"] = {"x": "+n", "y": "+h", "z": "+e"}
	_assert_refused(_write_case(rotate), "a world without the owner's axes", "axes")


func test_another_format_is_refused() -> void:
	_assert_refused(_write_case(_set_key("format", "png-rgb8")), "another format", "format")


func test_a_block_with_another_key_set_is_refused() -> void:
	var path := _write_case(_set_key("spacing_m", 0.2))
	_assert_refused(path, "a block with a key too many", "spacing_m")


func test_columns_that_do_not_fit_the_box_are_refused() -> void:
	var path := _write_case(_set_key("columns", 199.0))
	_assert_refused(path, "199 columns of 0.2 m in a 40 m box", "columns")


func test_a_file_outside_the_manifest_s_folder_is_refused() -> void:
	var path := _write_case(_set_key("file", "../surfaces/fixture.png"))
	_assert_refused(path, "a path leaving the folder", "file")


func test_a_missing_png_is_refused() -> void:
	var path := _write_case(func(_m: Dictionary) -> void: pass, null)
	_assert_refused(path, "a missing PNG", "fixture.png")


func test_a_damaged_png_is_refused() -> void:
	var png := _fixture_png()
	var middle := png.size() >> 1
	png[middle] = png[middle] ^ 1
	var path := _write_case(func(_m: Dictionary) -> void: pass, png)
	_assert_refused(path, "a damaged PNG (same size)", "fixture.png")


func test_a_png_of_other_classes_is_refused() -> void:
	# A valid PNG whose own SHA-256 the block records, one class changed: only the check
	# of the decoded bytes against pixels_sha256 can refuse it.
	var image := Image.new()
	image.load_png_from_buffer(_fixture_png())
	var pixels := image.get_data()
	pixels[15000] = (pixels[15000] + 1) % 5  # row 75, column 0
	_assert_refused(_png_case(pixels, Image.FORMAT_L8), "other classes", "pixels_sha256")


func test_a_png_that_is_not_greyscale_is_refused() -> void:
	var image := Image.new()
	image.load_png_from_buffer(_fixture_png())
	image.convert(Image.FORMAT_RGB8)
	_assert_refused(_png_case(image.get_data(), Image.FORMAT_RGB8), "an RGB PNG", "L8")


func _l8_png_info(cols: int, rows: int, fill_byte: int, overrides := {}) -> Dictionary:
	var pixels := PackedByteArray()
	pixels.resize(cols * rows)
	pixels.fill(fill_byte)
	for pos: Vector2i in overrides:
		pixels[pos.y * cols + pos.x] = overrides[pos]
	var img := Image.create_from_data(cols, rows, false, Image.FORMAT_L8, pixels)
	var png := img.save_png_to_buffer()
	return {"png": png, "sha256": _sha256(png), "pixels_sha256": _sha256(pixels)}


func _write_tiled_surfaces_case(tile_m: float, box: Dictionary, specs: Array) -> String:
	_cases += 1
	var dir := SCRATCH_DIR.path_join("tiled_%d" % _cases)
	DirAccess.make_dir_recursive_absolute(dir.path_join("surfaces"))
	var base := _parse(_manifest_path())
	var world: Dictionary = base["world"]
	world["origin_lv95"] = {"e": float(box["e_min"]), "n": float(box["n_max"])}
	world["areas"] = {"tiled_test": box}
	var world_sha := _sha256(JSON.stringify(world, "  ", true, true).to_utf8_buffer())
	var tile_entries := []
	for spec: Dictionary in specs:
		var rel: String = spec["file"]
		var f := FileAccess.open(dir.path_join(rel), FileAccess.WRITE)
		f.store_buffer(spec["png"])
		f.close()
		var entry := {
			"tile": spec["tile"],
			"tier": spec["tier"],
			"cell_m": spec["cell_m"],
			"columns": spec["columns"],
			"rows": spec["rows"],
			"file": rel,
			"sha256": spec["sha256"],
			"pixels_sha256": spec["pixels_sha256"],
		}
		if spec.has("flow"):
			var fspec: Dictionary = spec["flow"]
			var ff := FileAccess.open(dir.path_join(fspec["file"]), FileAccess.WRITE)
			ff.store_buffer(fspec["png"])
			ff.close()
			entry["flow"] = {
				"cell_m": fspec["cell_m"],
				"columns": fspec["columns"],
				"rows": fspec["rows"],
				"encoding": SurfaceGrid.FLOW_ENCODING,
				"file": fspec["file"],
				"sha256": fspec["sha256"],
				"pixels_sha256": fspec["pixels_sha256"],
			}
		tile_entries.append(entry)
	var manifest := {
		"schema": 1,
		"world": world,
		"world_sha256": world_sha,
		"surfaces":
		{
			"area": "tiled_test",
			"format": SurfaceGrid.TILED_FORMAT,
			"classes": SurfaceGrid.CLASSES,
			"tile_m": tile_m,
			"lv95_box": box,
			"source":
			{
				"attribution": "© swisstopo",
				"collection": "ch.swisstopo.swisstlm3d",
				"dataset": "swisstlm3d",
				"edition": "2026-02",
			},
			"tiles": tile_entries,
			"world_sha256": world_sha,
		},
	}
	var path := dir.path_join("manifest.json")
	var out := FileAccess.open(path, FileAccess.WRITE)
	out.store_string(JSON.stringify(manifest, "  ", true, true))
	out.close()
	return path


func test_tiled_mixed_resolution_surface_grid_class_at_and_flow_at() -> void:
	var tile_m := 8.0
	var box := {"e_min": 2623000.0, "e_max": 2623016.0, "n_min": 1095992.0, "n_max": 1096008.0}
	var e0 := roundi(float(box["e_min"]) / tile_m)
	var n0 := roundi(float(box["n_min"]) / tile_m)
	var nw_cls := _l8_png_info(40, 40, 1, {Vector2i(2, 3): 2})  # valley 0.2 m, water at (2, 3)
	var nw_flw := _l8_png_info(4, 4, 0, {Vector2i(1, 2): 61})  # flow 2 m, code 61 = 90 deg (east)
	var ne_cls := _l8_png_info(8, 8, 4, {Vector2i(5, 6): 3})  # outer 1.0 m, road=4, path=3 at (5,6)
	var ne_flw := _l8_png_info(4, 4, 0, {Vector2i(0, 0): 1})  # code 1 = 0 deg (north, -z)
	var sw_cls := _l8_png_info(8, 8, 0)  # outer 1.0 m, no flow object
	var path := _write_tiled_surfaces_case(
		tile_m,
		box,
		[
			{
				"tile": "%d-%d" % [e0, n0 + 1],
				"tier": "valley",
				"cell_m": 0.2,
				"columns": 40,
				"rows": 40,
				"file": "surfaces/nw.png",
				"png": nw_cls["png"],
				"sha256": nw_cls["sha256"],
				"pixels_sha256": nw_cls["pixels_sha256"],
				"flow":
				{
					"cell_m": 2.0,
					"columns": 4,
					"rows": 4,
					"file": "surfaces/nw_flow.png",
					"png": nw_flw["png"],
					"sha256": nw_flw["sha256"],
					"pixels_sha256": nw_flw["pixels_sha256"],
				},
			},
			{
				"tile": "%d-%d" % [e0 + 1, n0 + 1],
				"tier": "outer",
				"cell_m": 1.0,
				"columns": 8,
				"rows": 8,
				"file": "surfaces/ne.png",
				"png": ne_cls["png"],
				"sha256": ne_cls["sha256"],
				"pixels_sha256": ne_cls["pixels_sha256"],
				"flow":
				{
					"cell_m": 2.0,
					"columns": 4,
					"rows": 4,
					"file": "surfaces/ne_flow.png",
					"png": ne_flw["png"],
					"sha256": ne_flw["sha256"],
					"pixels_sha256": ne_flw["pixels_sha256"],
				},
			},
			{
				"tile": "%d-%d" % [e0, n0],
				"tier": "outer",
				"cell_m": 1.0,
				"columns": 8,
				"rows": 8,
				"file": "surfaces/sw.png",
				"png": sw_cls["png"],
				"sha256": sw_cls["sha256"],
				"pixels_sha256": sw_cls["pixels_sha256"],
			},
		]
	)
	var grid := SurfaceGrid.from_manifest(path, WorldConfig.from_manifest(path))
	assert_not_null(grid, "tiled surface grid loads")
	if grid == null:
		return
	assert_true(grid.is_tiled)
	assert_eq(grid.valley_texture.get_layers(), 1)
	assert_eq(grid.outer_texture.get_layers(), 2)
	assert_eq(grid.flow_valley_texture.get_layers(), 1)
	assert_eq(grid.flow_outer_texture.get_layers(), 2)
	# Valley class_at: (2, 3) at 0.2 m is [0.4, 0.6) x [0.6, 0.8)
	assert_eq(grid.class_at(0.5, 0.7), 2, "valley water texel")
	assert_eq(grid.class_at(0.1, 0.1), 1, "valley rock texel")
	# Outer class_at: NE starts at x = 8.0, z = 0.0 -> (5, 6) at 1.0 m is (13.5, 6.5)
	assert_eq(grid.class_at(13.5, 6.5), 3, "outer path texel")
	assert_eq(grid.class_at(8.5, 0.5), 4, "outer road texel")
	# Absent SE tile and outside grid -> -1
	assert_eq(grid.class_at(10.0, 10.0), -1, "absent SE tile returns -1")
	assert_eq(grid.class_at(16.0, 0.0), -1, "east boundary is half-open")
	# Flow checks
	var f_nw := grid.flow_at(3.0, 5.0)  # cell (1, 2) in NW -> bearing 90 deg -> (+1, 0)
	assert_almost_eq(f_nw, Vector2(1.0, 0.0), Vector2(0.02, 0.02), "NW valley flow east")
	var f_ne := grid.flow_at(9.0, 1.0)  # cell (0, 0) in NE -> bearing 0 deg -> (0, -1)
	assert_almost_eq(f_ne, Vector2(0.0, -1.0), Vector2(0.02, 0.02), "NE outer flow north")
	assert_eq(grid.flow_at(2.0, 10.0), Vector2.ZERO, "SW tile without flow returns ZERO")
	assert_eq(grid.flow_at(10.0, 10.0), Vector2.ZERO, "absent SE tile flow returns ZERO")
	var params := grid.shader_params()
	assert_same(params.get("tiled_surface_valley"), grid.valley_texture)
	assert_same(params.get("tiled_flow_outer"), grid.flow_outer_texture)
	assert_same(params.get("tiled_surface_index"), grid.index_texture)


func test_glacier_class_5_is_supported() -> void:
	assert_eq(SurfaceGrid.CLASSES.get("5"), "glacier")
	var tile_m := 8.0
	var box := {"e_min": 2623000.0, "e_max": 2623008.0, "n_min": 1096000.0, "n_max": 1096008.0}
	var e0 := roundi(float(box["e_min"]) / tile_m)
	var n0 := roundi(float(box["n_min"]) / tile_m)
	var cls := _l8_png_info(8, 8, 5, {Vector2i(1, 2): 1})  # glacier=5, rock=1 at (1, 2)
	var path := _write_tiled_surfaces_case(
		tile_m,
		box,
		[
			{
				"tile": "%d-%d" % [e0, n0],
				"tier": "outer",
				"cell_m": 1.0,
				"columns": 8,
				"rows": 8,
				"file": "surfaces/glacier.png",
				"png": cls["png"],
				"sha256": cls["sha256"],
				"pixels_sha256": cls["pixels_sha256"],
			},
		]
	)
	var grid := SurfaceGrid.from_manifest(path, WorldConfig.from_manifest(path))
	assert_not_null(grid, "tiled surface grid with glacier class 5 loads")
	if grid == null:
		return
	assert_eq(grid.class_at(0.5, 0.5), 5, "glacier texel")
	assert_eq(grid.class_at(1.5, 2.5), 1, "rock outcrop texel over glacier")
