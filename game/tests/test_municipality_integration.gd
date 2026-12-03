extends GutTest
## End-to-end GUT test loading a synthetic dual-tier mini-municipality manifest through main.tscn
## with zero push_errors: dual-tier TerrainTiered (0.5 m valley + 2.0 m outer), tiled photo/
## surfaces/shadows shaders on Terrain + Trees, Surroundings with cut_tiles & Sentinel-2
## attribution, alpine == null, village-centre camera start, and deterministic startup lines.

const MAIN_SCENE := preload("res://main.tscn")
const MAIN_SCRIPT := preload("res://scripts/main.gd")
const SENTINEL_CREDIT := "Contains modified Copernicus Sentinel data [2023]"

var _tmp_dir := ""
var _manifest_path := ""
var _scene: Node = null


func before_all() -> void:
	_tmp_dir = "user://test_municipality_%d_%d" % [OS.get_process_id(), Time.get_ticks_usec()]
	_make_dir_recursive(_tmp_dir)
	_manifest_path = _build_synthetic_municipality(_tmp_dir)
	_scene = MAIN_SCENE.instantiate()
	_scene.manifest_path = _manifest_path
	add_child(_scene)


func after_all() -> void:
	if _scene != null:
		_scene.free()
		_scene = null
	if not _tmp_dir.is_empty():
		_remove_recursive(_tmp_dir)
		_tmp_dir = ""


func test_mini_municipality_loads_and_wires_scene_cleanly() -> void:
	var scene := _scene
	assert_not_null(scene, "main scene instantiated")
	assert_false(scene.get_node("UI/ErrorPanel").visible, "error panel must remain hidden")
	assert_null(
		scene._alpine, "alpine grid must stay null when manifest.alpine is null + cut_tiles"
	)
	assert_null(scene.get_node_or_null("Alpine"), "no Alpine node should be added")
	assert_not_null(scene._terrain, "terrain node must be built")
	assert_eq(scene._terrain.name, TerrainLoader.TIERED_NAME, "uses TerrainTiered root")

	var outer_node := scene._terrain.get_node_or_null(TerrainLoader.TERRAIN_NAME) as Terrain3D
	var valley_node := (
		scene._terrain.get_node_or_null(TerrainLoader.VALLEY_TERRAIN_NAME) as Terrain3D
	)
	assert_not_null(outer_node, "outer Terrain node present")
	assert_not_null(valley_node, "valley TerrainValley node present")
	assert_almost_eq(outer_node.vertex_spacing, 2.0, 0.001, "outer spacing is 2 m")
	assert_almost_eq(valley_node.vertex_spacing, 0.5, 0.001, "valley spacing is 0.5 m")

	for tier_node: Terrain3D in [outer_node, valley_node]:
		var params_v: Variant = tier_node.material.get("_shader_parameters")
		var params: Dictionary = params_v if typeof(params_v) == TYPE_DICTIONARY else {}
		assert_eq(params.get("tiled_enabled"), true, "%s tiled_enabled" % tier_node.name)
		assert_not_null(params.get("tiled_photo_valley"))
		assert_not_null(params.get("tiled_photo_outer"))
		assert_not_null(params.get("tiled_photo_index"))
		assert_not_null(params.get("tiled_surface_valley"))
		assert_not_null(params.get("tiled_shadow_valley"))

	var bridges_node := scene.get_node_or_null(BridgeLoader.NODE_NAME) as Node3D
	assert_not_null(bridges_node, "Bridges node created")
	assert_gt(bridges_node.get_child_count(), 0, "Bridges has mesh chunks")
	var bridge_mesh := bridges_node.get_child(0) as MeshInstance3D
	assert_not_null(bridge_mesh, "first bridge child is MeshInstance3D")
	var bridge_mat := bridge_mesh.material_override as ShaderMaterial
	assert_eq(bridge_mat.get_shader_parameter("tiled_enabled"), true, "bridge shader tiled_enabled")
	assert_not_null(bridge_mat.get_shader_parameter("tiled_photo_valley"))
	assert_not_null(bridge_mat.get_shader_parameter("tiled_photo_index"))

	var infra_node := scene.get_node_or_null(InfrastructureLoader.NODE_NAME) as Node3D
	assert_not_null(infra_node, "Infrastructure node created")
	assert_gt(infra_node.get_child_count(), 0, "Infrastructure has mesh chunks")
	var labels_node := scene.get_node_or_null("UI/LandmarkLabels") as LandmarkLabels
	assert_not_null(labels_node, "LandmarkLabels mounted inside UI")
	if labels_node != null:
		assert_false(labels_node.visible, "LandmarkLabels hidden by default")
		assert_eq(labels_node.landmarks.size(), 1, "LandmarkLabels receives manifest landmarks")
		labels_node.toggle()
		assert_true(labels_node.visible, "LandmarkLabels toggles visible")
		labels_node.toggle()
		assert_false(labels_node.visible, "LandmarkLabels toggles hidden again")

	# Ground priority: valley (125 m) -> outer (220 m) -> surroundings (350 m)
	assert_almost_eq(scene._ground_height(500.0, -500.0), 125.0, 0.05, "valley tile height")
	assert_almost_eq(scene._ground_height(1500.0, -500.0), 220.0, 0.05, "outer tile height")
	assert_almost_eq(scene._ground_height(-500.0, -500.0), 350.0, 0.05, "surroundings fallback")

	# Start camera sits above finite ground near Zermatt village centre (x=1000, z=-500 -> valley seam)
	var cam := scene.get_node("Camera") as FreeFlyCamera
	assert_true(is_finite(cam.global_position.y), "camera starts at finite elevation")
	assert_almost_eq(cam.global_position.x, 1000.0, 1.0, "camera x near village centre")
	assert_almost_eq(cam.global_position.z, -500.0, 1.0, "camera z near village centre")

	# Pause credits carry Sentinel-2 attribution; Placeholders omit FAR_COLOUR_NOTE when zero.
	var credits_text: String = scene.get_node("UI/PauseMenu/Credits").text
	assert_true(SENTINEL_CREDIT in credits_text, "Sentinel-2 attribution shown in credits")
	assert_false("Far colour:" in credits_text, "FAR_COLOUR_NOTE omitted when filled_fraction == 0")


func test_far_colour_note_formats_only_for_nonzero_filled_fraction() -> void:
	assert_eq(MAIN_SCRIPT._colour_note(MAIN_SCRIPT.FAR_COLOUR_NOTE, 0.0, "2023"), "")
	var note := MAIN_SCRIPT._colour_note(MAIN_SCRIPT.FAR_COLOUR_NOTE, 0.0001, "2023")
	assert_true(note.begins_with("Far colour: less than 1 %"), "nonzero tiny fraction renders note")


func test_sentinel_credit_is_deduplicated_between_photo_and_surroundings() -> void:
	var sub_dir := _tmp_dir.path_join("s2_dedup")
	_make_dir_recursive(sub_dir)
	var m_path := _build_synthetic_municipality(sub_dir)
	var manifest := JSON.parse_string(FileAccess.get_file_as_string(m_path)) as Dictionary
	manifest["photo"]["source"]["sentinel2_l2a"] = {
		"attribution": SENTINEL_CREDIT,
		"collection": "sentinel-2-l2a",
		"edition": "2023-09",
	}
	manifest["photo"]["tiles"][1]["source"] = "sentinel2_l2a"
	_write_bytes(m_path, (JSON.stringify(manifest, "  ", true) + "\n").to_utf8_buffer())

	var scene := MAIN_SCENE.instantiate()
	scene.manifest_path = m_path
	add_child_autofree(scene)

	assert_false(scene.get_node("UI/ErrorPanel").visible, "no errors on complete manifest")
	var credits_text: String = scene.get_node("UI/PauseMenu/Credits").text
	assert_eq(
		credits_text.count(SENTINEL_CREDIT),
		1,
		"Sentinel-2 credit appears once when both PhotoGrid and SurroundingsGrid carry it"
	)


static func _sha256(bytes: PackedByteArray) -> String:
	var ctx := HashingContext.new()
	ctx.start(HashingContext.HASH_SHA256)
	ctx.update(bytes)
	return ctx.finish().hex_encode()


static func _write_bytes(path: String, bytes: PackedByteArray) -> String:
	_make_dir_recursive(path.get_base_dir())
	var f := FileAccess.open(path, FileAccess.WRITE)
	assert(f != null, "failed to open %s" % path)
	f.store_buffer(bytes)
	f.close()
	return _sha256(bytes)


static func _make_dir_recursive(path: String) -> void:
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(path))


static func _remove_recursive(path: String) -> void:
	var abs_path := ProjectSettings.globalize_path(path)
	var dir := DirAccess.open(abs_path)
	if dir == null:
		return
	dir.list_dir_begin()
	var item := dir.get_next()
	while not item.is_empty():
		var child := abs_path.path_join(item)
		if dir.current_is_dir():
			_remove_recursive(child)
		else:
			DirAccess.remove_absolute(child)
		item = dir.get_next()
	dir.list_dir_end()
	DirAccess.remove_absolute(abs_path)


static func _build_synthetic_municipality(root: String) -> String:
	var origin_e := 2623000.0
	var origin_n := 1096000.0
	var h_offset := 0.0
	var world := {
		"areas":
		{
			"village":
			{"e_max": 2625000.0, "e_min": 2623000.0, "n_max": 1098000.0, "n_min": 1095000.0}
		},
		"axes": {"x": "+e", "y": "+h", "z": "-n"},
		"crs": {"horizontal": "EPSG:2056", "vertical": "EPSG:5728"},
		"height_offset_m": h_offset,
		"origin_lv95": {"e": origin_e, "n": origin_n},
		"schema": 1,
	}
	var world_text := JSON.stringify(world, "  ", true) + "\n"
	var world_sha := _sha256(world_text.to_utf8_buffer())
	var tile_box := {"e_max": 2625000.0, "e_min": 2623000.0, "n_max": 1097000.0, "n_min": 1096000.0}
	var valley_box := {
		"e_max": 2624000.0, "e_min": 2623000.0, "n_max": 1097000.0, "n_min": 1096000.0
	}
	var outer_box := {
		"e_max": 2625000.0, "e_min": 2624000.0, "n_max": 1097000.0, "n_min": 1096000.0
	}

	# Terrain: valley (2623-1096 @ 0.5m, 125m) + outer (2624-1096 @ 2.0m, 220m)
	var v_floats := PackedFloat32Array()
	v_floats.resize(2001 * 2001)
	v_floats.fill(125.0)
	var v_sha := _write_bytes(root.path_join("terrain/2623-1096.f32"), v_floats.to_byte_array())

	var o_floats := PackedFloat32Array()
	o_floats.resize(501 * 501)
	o_floats.fill(220.0)
	var o_sha := _write_bytes(root.path_join("terrain/2624-1096.f32"), o_floats.to_byte_array())

	# Photo: valley 0.5m (2000x2000), outer 1.0m (1000x1000)
	var pv_img := Image.create(2000, 2000, false, Image.FORMAT_RGB8)
	pv_img.fill(Color(0.3, 0.5, 0.2))
	var pv_jpg := pv_img.save_jpg_to_buffer(0.92)
	var pv_sha := _write_bytes(root.path_join("photo/2623-1096.jpg"), pv_jpg)

	var po_img := Image.create(1000, 1000, false, Image.FORMAT_RGB8)
	po_img.fill(Color(0.4, 0.4, 0.4))
	var po_jpg := po_img.save_jpg_to_buffer(0.92)
	var po_sha := _write_bytes(root.path_join("photo/2624-1096.jpg"), po_jpg)

	# Surfaces: classes L8 PNG + flow 2.0m 500x500 RGB8 PNG
	var sv_img := Image.create(2000, 2000, false, Image.FORMAT_L8)
	sv_img.fill(Color(0, 0, 0, 1))
	var sv_png := sv_img.save_png_to_buffer()
	var sv_pix := _sha256(sv_img.get_data())
	var sv_sha := _write_bytes(root.path_join("surfaces/2623-1096_classes.png"), sv_png)

	var so_img := Image.create(1000, 1000, false, Image.FORMAT_L8)
	so_img.fill(Color(0, 0, 0, 1))
	var so_png := so_img.save_png_to_buffer()
	var so_pix := _sha256(so_img.get_data())
	var so_sha := _write_bytes(root.path_join("surfaces/2624-1096_classes.png"), so_png)

	var fl_img := Image.create(500, 500, false, Image.FORMAT_L8)
	fl_img.fill(Color(240.0 / 255.0, 240.0 / 255.0, 240.0 / 255.0, 1.0))
	var fl_png := fl_img.save_png_to_buffer()
	var fl_pix := _sha256(fl_img.get_data())
	var flv_sha := _write_bytes(root.path_join("surfaces/2623-1096_flow.png"), fl_png)
	var flo_sha := _write_bytes(root.path_join("surfaces/2624-1096_flow.png"), fl_png)

	# Shadows: valley 0.5m (2000x2000), outer 2.0m (500x500)
	var shv_img := Image.create(2000, 2000, false, Image.FORMAT_L8)
	shv_img.fill(Color(0, 0, 0, 1))
	var shv_png := shv_img.save_png_to_buffer()
	var shv_pix := _sha256(shv_img.get_data())
	var shv_sha := _write_bytes(root.path_join("shadows/2623-1096.png"), shv_png)

	var sho_img := Image.create(500, 500, false, Image.FORMAT_L8)
	sho_img.fill(Color(0, 0, 0, 1))
	var sho_png := sho_img.save_png_to_buffer()
	var sho_pix := _sha256(sho_img.get_data())
	var sho_sha := _write_bytes(root.path_join("shadows/2624-1096.png"), sho_png)

	# Buildings + roofs (1 tiny tetrahedron inside 2623-1096: local x=400..410, z=-510..-500)
	var b_verts := PackedFloat32Array(
		[
			400.0,
			125.0,
			-500.0,
			410.0,
			125.0,
			-500.0,
			405.0,
			125.0,
			-510.0,
			405.0,
			135.0,
			-505.0,
		]
	)
	var b_idx := PackedInt32Array([0, 1, 3, 1, 2, 3, 2, 0, 3, 0, 2, 1])
	var b_bytes := PackedByteArray()
	b_bytes.append_array(b_verts.to_byte_array())
	b_bytes.append_array(b_idx.to_byte_array())
	var b_sha := _write_bytes(root.path_join("buildings/2623-1096.bin"), b_bytes)

	# Bridges (1 bridge prism inside 2623-1096 at local x=300..310, y=126..127, z=-402..-398)
	var br_verts := PackedFloat32Array(
		[
			300.0,
			126.0,
			-398.0,
			310.0,
			126.0,
			-398.0,
			310.0,
			126.0,
			-402.0,
			300.0,
			126.0,
			-402.0,
			300.0,
			127.0,
			-398.0,
			310.0,
			127.0,
			-398.0,
			310.0,
			127.0,
			-402.0,
			300.0,
			127.0,
			-402.0,
		]
	)
	var br_idx := PackedInt32Array(
		[
			4,
			5,
			6,
			4,
			6,
			7,
			0,
			2,
			1,
			0,
			3,
			2,
			0,
			1,
			5,
			0,
			5,
			4,
			1,
			2,
			6,
			1,
			6,
			5,
			2,
			3,
			7,
			2,
			7,
			6,
			3,
			0,
			4,
			3,
			4,
			7,
		]
	)
	var br_bytes := PackedByteArray()
	br_bytes.append_array(br_verts.to_byte_array())
	br_bytes.append_array(br_idx.to_byte_array())
	var br_sha := _write_bytes(root.path_join("bridges/2623-1096.bin"), br_bytes)

	var infra_bytes := PackedByteArray()
	infra_bytes.resize(16 * 8 + 12 * 12)
	var infra_at := 0
	var infra_corners := [
		Vector3(500, 126, -500),
		Vector3(502, 126, -500),
		Vector3(502, 126, -502),
		Vector3(500, 126, -502),
		Vector3(500, 128, -500),
		Vector3(502, 128, -500),
		Vector3(502, 128, -502),
		Vector3(500, 128, -502),
	]
	for p: Vector3 in infra_corners:
		for axis in 3:
			infra_bytes.encode_float(infra_at, p[axis])
			infra_at += 4
		infra_bytes[infra_at] = 190
		infra_bytes[infra_at + 1] = 190
		infra_bytes[infra_at + 2] = 190
		infra_bytes[infra_at + 3] = 1
		infra_at += 4
	for idx: int in br_idx:
		infra_bytes.encode_u32(infra_at, idx)
		infra_at += 4
	var infra_sha := _write_bytes(root.path_join("infrastructure/2623-1096.bin"), infra_bytes)

	# Surroundings: 2622000..2626000 x 1095000..1098000 (50m -> 81x61), cut_tiles for the 2 tiles.
	var s_cols := 81
	var s_rows := 61
	var s_floats := PackedFloat32Array()
	s_floats.resize(s_cols * s_rows)
	for r in s_rows:
		var n := 1098000.0 - r * 50.0
		for c in s_cols:
			var e := 2622000.0 + c * 50.0
			var in_cut := e > 2623000.0 and e < 2625000.0 and n > 1096000.0 and n < 1097000.0
			s_floats[r * s_cols + c] = NAN if in_cut else 350.0
	var sur_sha := _write_bytes(
		root.path_join("surroundings/municipality.f32"), s_floats.to_byte_array()
	)

	var sc_img := Image.create(400, 300, false, Image.FORMAT_RGB8)
	sc_img.fill(Color(0.5, 0.5, 0.5))
	var sc_jpg := sc_img.save_jpg_to_buffer(0.92)
	var sc_dec := Image.new()
	sc_dec.load_jpg_from_buffer(sc_jpg)
	var sc_pix := _sha256(sc_dec.get_data())
	var sc_sha := _write_bytes(root.path_join("surroundings/municipality_colour.jpg"), sc_jpg)

	var ssh_img := Image.create(400, 300, false, Image.FORMAT_L8)
	ssh_img.fill(Color(0, 0, 0, 1))
	var ssh_png := ssh_img.save_png_to_buffer()
	var ssh_pix := _sha256(ssh_img.get_data())
	var ssh_sha := _write_bytes(root.path_join("surroundings/municipality_shadows.png"), ssh_png)

	var b_source := {
		"attribution": "© swisstopo",
		"collection": "ch.swisstopo.swissbuildings3d_3_0",
		"dataset": "swissbuildings3d",
		"edition": "2020",
		"sheets": [{"sha256": "a".repeat(64), "sheet": "1348-13"}],
	}
	var sun := {"azimuth_grid_deg": 184.67, "elevation_deg": 50.1, "note": "test"}
	var sur_box := {"e_max": 2626000.0, "e_min": 2622000.0, "n_max": 1098000.0, "n_min": 1095000.0}

	var manifest := {
		"alpine": null,
		"buildings":
		{
			"area": "municipality",
			"chunks":
			[
				{
					"buildings": 1,
					"file": "buildings/2623-1096.bin",
					"sha256": b_sha,
					"tile": "2623-1096",
					"triangles": 4,
					"vertices": 4,
				}
			],
			"format": "mesh-f32-u32-le",
			"lv95_box": tile_box,
			"source": b_source,
			"world_sha256": world_sha,
		},
		"photo":
		{
			"area": "municipality",
			"format": "tiled-jpeg",
			"jpeg": {"quality": 92, "subsampling": "4:2:0"},
			"lv95_box": tile_box,
			"source":
			{
				"attribution": "© swisstopo",
				"collection": "ch.swisstopo.swissimage-dop10",
				"dataset": "swissimage",
				"edition": "2023",
				"resolution_m": 0.1,
			},
			"tile_m": 1000.0,
			"tiles":
			[
				{
					"cell_m": 0.5,
					"columns": 2000,
					"file": "photo/2623-1096.jpg",
					"lv95_box": valley_box,
					"rows": 2000,
					"sha256": pv_sha,
					"source": "swissimage",
					"tier": "valley",
					"tile": "2623-1096",
				},
				{
					"cell_m": 1.0,
					"columns": 1000,
					"file": "photo/2624-1096.jpg",
					"lv95_box": outer_box,
					"rows": 1000,
					"sha256": po_sha,
					"source": "swissimage",
					"tier": "outer",
					"tile": "2624-1096",
				},
			],
			"world_sha256": world_sha,
		},
		"roofs":
		{
			"area": "municipality",
			"chunks":
			[
				{
					"buildings":
					[
						{
							"roof": "a1b2c3",
							"roof_pixels": 10,
							"triangles": 4,
							"uuid": "{00000000-0000-0000-0000-000000000001}",
							"vertices": 4,
						}
					],
					"tile": "2623-1096",
				}
			],
			"format": "roofs-v1",
			"lv95_box": tile_box,
			"source":
			{
				"buildings": b_source,
				"photo":
				{
					"attribution": "© swisstopo",
					"dataset": "swissimage",
					"edition": "2023",
				},
			},
			"world_sha256": world_sha,
		},
		"schema": 1,
		"shadows":
		{
			"area": "municipality",
			"format": "tiled-png-l8",
			"lv95_box": tile_box,
			"source":
			{
				"attribution": "© swisstopo",
				"collection": "ch.swisstopo.swisssurface3d-raster",
				"dataset": "swisssurface3d",
				"editions": ["2021", "2022"],
				"entry_sha256": "b".repeat(64),
			},
			"sun": sun,
			"tile_m": 1000.0,
			"tiles":
			[
				{
					"cell_m": 0.5,
					"columns": 2000,
					"file": "shadows/2623-1096.png",
					"lv95_box": valley_box,
					"pixels_sha256": shv_pix,
					"rows": 2000,
					"sha256": shv_sha,
					"tier": "valley",
					"tile": "2623-1096",
				},
				{
					"cell_m": 2.0,
					"columns": 500,
					"file": "shadows/2624-1096.png",
					"lv95_box": outer_box,
					"pixels_sha256": sho_pix,
					"rows": 500,
					"sha256": sho_sha,
					"tier": "outer",
					"tile": "2624-1096",
				},
			],
			"world_sha256": world_sha,
		},
		"sky":
		{
			"area": "village",
			"latitude_deg": 46.0196233,
			"longitude_deg": 7.7485397,
			"true_to_grid_deg": -0.2258,
			"world_sha256": world_sha,
		},
		"surfaces":
		{
			"area": "municipality",
			"classes":
			{
				"0": "none",
				"1": "rock",
				"2": "water",
				"3": "path",
				"4": "road",
				"5": "glacier",
			},
			"flow_cell_m": 2.0,
			"flow_encoding": "downstream-bearing-1.5deg",
			"format": "tiled-png-l8",
			"lv95_box": tile_box,
			"source":
			{
				"attribution": "© swisstopo",
				"collection": "ch.swisstopo.swisstlm3d",
				"dataset": "swisstlm3d",
				"edition": "2026-02",
				"file": "swisstlm3d.zip",
				"sha256": "c".repeat(64),
			},
			"tile_m": 1000.0,
			"tiles":
			[
				{
					"cell_m": 0.5,
					"columns": 2000,
					"file": "surfaces/2623-1096_classes.png",
					"flow":
					{
						"cell_m": 2.0,
						"columns": 500,
						"encoding": "downstream-bearing-1.5deg",
						"file": "surfaces/2623-1096_flow.png",
						"pixels_sha256": fl_pix,
						"rows": 500,
						"sha256": flv_sha,
					},
					"lv95_box": valley_box,
					"pixels_sha256": sv_pix,
					"rows": 2000,
					"sha256": sv_sha,
					"tier": "valley",
					"tile": "2623-1096",
				},
				{
					"cell_m": 1.0,
					"columns": 1000,
					"file": "surfaces/2624-1096_classes.png",
					"flow":
					{
						"cell_m": 2.0,
						"columns": 500,
						"encoding": "downstream-bearing-1.5deg",
						"file": "surfaces/2624-1096_flow.png",
						"pixels_sha256": fl_pix,
						"rows": 500,
						"sha256": flo_sha,
					},
					"lv95_box": outer_box,
					"pixels_sha256": so_pix,
					"rows": 1000,
					"sha256": so_sha,
					"tier": "outer",
					"tile": "2624-1096",
				},
			],
			"world_sha256": world_sha,
		},
		"surroundings":
		{
			"area": "municipality",
			"colour_cell_m": 10.0,
			"colour_columns": 400,
			"colour_file": "surroundings/municipality_colour.jpg",
			"colour_format": "jpeg",
			"colour_pixels_sha256": sc_pix,
			"colour_rows": 300,
			"colour_sha256": sc_sha,
			"colour_source":
			{
				"attribution": "© swisstopo",
				"collection": "ch.swisstopo.swissimage-dop10",
				"dataset": "swissimage_far",
				"edition": "2023",
			},
			"columns": s_cols,
			"cut_box": tile_box,
			"cut_tiles": ["2623-1096", "2624-1096"],
			"file": "surroundings/municipality.f32",
			"filled_fraction": 0.0,
			"format": "f32-le",
			"lv95_box": sur_box,
			"rows": s_rows,
			"sentinel_attribution": SENTINEL_CREDIT,
			"sentinel_source":
			{
				"attribution": SENTINEL_CREDIT,
				"collection": "sentinel-2-l2a",
				"dataset": "sentinel2_l2a",
				"edition": "2023-09",
			},
			"sha256": sur_sha,
			"shadows_box": sur_box,
			"shadows_cell_m": 10.0,
			"shadows_columns": 400,
			"shadows_file": "surroundings/municipality_shadows.png",
			"shadows_format": "png-l8",
			"shadows_pixels_sha256": ssh_pix,
			"shadows_rows": 300,
			"shadows_sha256": ssh_sha,
			"source":
			{
				"attribution": "© swisstopo",
				"collection": "ch.swisstopo.swissaltiregio",
				"dataset": "swissaltiregio",
				"edition": "2026-06",
				"entry_sha256": "d".repeat(64),
			},
			"spacing_m": 50.0,
			"sun": sun,
			"world_sha256": world_sha,
		},
		"terrain":
		{
			"area": "municipality",
			"format": "float32-le",
			"lv95_box": tile_box,
			"source":
			{
				"attribution": "© swisstopo",
				"collection": "ch.swisstopo.swissalti3d",
				"dataset": "swissalti3d",
				"edition": "2024",
				"resolution_m": 0.5,
			},
			"tiers":
			{
				"outer":
				{
					"spacing_m": 2.0,
					"tiles":
					[
						{
							"columns": 501,
							"file": "terrain/2624-1096.f32",
							"lv95_box": outer_box,
							"rows": 501,
							"sha256": o_sha,
							"spacing_m": 2.0,
							"tile": "2624-1096",
						}
					],
				},
				"valley":
				{
					"spacing_m": 0.5,
					"tiles":
					[
						{
							"columns": 2001,
							"file": "terrain/2623-1096.f32",
							"lv95_box": valley_box,
							"rows": 2001,
							"sha256": v_sha,
							"spacing_m": 0.5,
							"tile": "2623-1096",
						}
					],
				},
			},
			"world_sha256": world_sha,
		},
		"bridges":
		{
			"area": "municipality",
			"chunks":
			[
				{
					"bridges": 1,
					"file": "bridges/2623-1096.bin",
					"sha256": br_sha,
					"tile": "2623-1096",
					"triangles": 12,
					"vertices": 8,
				}
			],
			"format": "mesh-f32-u32-le",
			"lv95_box": tile_box,
			"source":
			{
				"attribution": "© swisstopo",
				"collection": "ch.swisstopo.swisstlm3d",
				"dataset": "swisstlm3d",
				"edition": "2026-02",
				"file": "swisstlm3d.zip",
				"sha256": "b".repeat(64),
			},
			"world_sha256": world_sha,
		},
		"infrastructure":
		{
			"area": "municipality",
			"chunks":
			[
				{
					"file": "infrastructure/2623-1096.bin",
					"sha256": infra_sha,
					"tile": "2623-1096",
					"triangles": 12,
					"vertices": 8,
				}
			],
			"counts":
			{
				"barriers": 1,
				"cableways": 0,
				"crosses": 0,
				"dams": 0,
				"galleries": 0,
				"heliports": 0,
				"platforms": 0,
				"power_lines": 0,
				"railways": 2,
				"stations": 1,
			},
			"format": "mesh-rgba-f32-u32-le",
			"landmarks":
			[
				{
					"elevation_m": 1608,
					"kind": "station",
					"local": [500.0, 126.0, -500.0],
					"name": "Zermatt",
				}
			],
			"lv95_box": tile_box,
			"source":
			{
				"attribution": "© swisstopo",
				"collection": "ch.swisstopo.swisstlm3d",
				"dataset": "swisstlm3d",
				"edition": "2026-02",
				"file": "swisstlm3d.zip",
				"sha256": "b".repeat(64),
			},
			"world_sha256": world_sha,
		},
		"world": world,
		"world_sha256": world_sha,
	}
	var m_path := root.path_join("manifest.json")
	_write_bytes(m_path, (JSON.stringify(manifest, "  ", true) + "\n").to_utf8_buffer())
	return m_path
