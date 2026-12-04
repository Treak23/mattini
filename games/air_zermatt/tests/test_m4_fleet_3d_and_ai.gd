extends GutTest
## Headless GUT tests for M4 Fleet 3D Meshes, Airframe Switcher & Spline AI Fleet.


static func _steep_alpine_terrain(x: float, z: float) -> float:
	var base := 1620.0 + maxf(-z - 120.0, 0.0) * 0.25 + absf(x) * 0.15
	# Steep intermediate ridge wall between valley (z=0) and northern peaks (z=-1200).
	var ridge_dx := (x - 80.0) / 360.0
	var ridge_dz := (z + 620.0) / 220.0
	var ridge := 1250.0 * exp(-(ridge_dx * ridge_dx + ridge_dz * ridge_dz))
	var peak_dx := (x + 320.0) / 320.0
	var peak_dz := (z + 1250.0) / 320.0
	var peak := 1680.0 * exp(-(peak_dx * peak_dx + peak_dz * peak_dz))
	return base + ridge + peak


func _measure_mesh_x_span(
	mesh: ArrayMesh, z_min: float, z_max: float, y_min: float = 0.68, y_max: float = 1.05
) -> float:
	var verts := (mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX]) as PackedVector3Array
	var min_x := INF
	var max_x := -INF
	for v in verts:
		if v.z >= z_min and v.z <= z_max and v.y >= y_min and v.y <= y_max:
			min_x = minf(min_x, v.x)
			max_x = maxf(max_x, v.x)
	if min_x == INF:
		return 0.0
	return max_x - min_x


func _count_blade_tip_quadrants(mesh: ArrayMesh, min_r: float) -> int:
	var verts := (mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX]) as PackedVector3Array
	var quad_hits := [false, false, false, false]
	for v in verts:
		var r := Vector2(v.x, v.z).length()
		if r < min_r:
			continue
		var ang := fposmod(atan2(v.z, v.x), TAU)
		var q := clampi(int(ang / (TAU * 0.25)), 0, 3)
		quad_hits[q] = true
	var count := 0
	for hit in quad_hits:
		if hit:
			count += 1
	return count


func test_fleet_mesh_builder_all_four_airframes_and_sockets() -> void:
	var brand := BrandCatalog.load_default()
	var required_sockets := [
		"MainRotorSocket",
		"TailRotorSocket",
		"BellyHookSocket",
		"SideHoistSocket",
		"CockpitCameraSocket",
		"CockpitInstrumentsSocket",
		"BellyMirrorSocket",
		"SkidContactPoints",
	]

	var widths := {}
	var lengths := {}
	for aid in ["lama", "h125", "h130", "bell429"]:
		var node := FleetMeshBuilder.create_standalone_aircraft_node(aid, brand)
		add_child_autofree(node)
		await get_tree().process_frame

		for sock in required_sockets:
			assert_not_null(node.get_node_or_null(sock), "%s missing socket %s" % [aid, sock])

		var skids := node.get_node("SkidContactPoints") as Node3D
		assert_eq(skids.get_child_count(), 4, "%s should have 4 skid contact points" % aid)

		var fuse := node.get_node_or_null("FuselageMesh") as MeshInstance3D
		assert_not_null(fuse, "%s missing FuselageMesh" % aid)
		var fmat := fuse.mesh.surface_get_material(0) as StandardMaterial3D
		assert_not_null(fmat)
		assert_true(fmat.vertex_color_use_as_albedo)
		assert_true(fmat.vertex_color_is_srgb)

		var canopy := node.get_node_or_null("CanopyMesh") as MeshInstance3D
		assert_not_null(canopy, "%s missing CanopyMesh" % aid)
		var cmat := canopy.mesh.surface_get_material(0) as StandardMaterial3D
		assert_not_null(cmat)
		assert_eq(cmat.transparency, BaseMaterial3D.TRANSPARENCY_ALPHA)

		assert_not_null(node.get_node_or_null("MainRotorSocket/MainRotorBlades"))
		assert_not_null(node.get_node_or_null("MainRotorSocket/MainRotorBlurDisc"))
		assert_not_null(node.get_node_or_null("TailRotorSocket/TailRotorBlades"))
		assert_not_null(node.get_node_or_null("TailRotorSocket/TailRotorBlurDisc"))
		assert_not_null(node.get_node_or_null("CyclicStickPivot"))
		assert_not_null(node.get_node_or_null("CollectiveLeverPivot"))
		assert_not_null(node.get_node_or_null("PedalLeftPivot"))
		assert_not_null(node.get_node_or_null("PedalRightPivot"))

		widths[aid] = _measure_mesh_x_span(fuse.mesh as ArrayMesh, -1.1, 0.4)
		lengths[aid] = fuse.mesh.get_aabb().size.z

	# H130 has wider panoramic sightseeing cabin than H125 and Lama.
	assert_gt(float(widths["h130"]), float(widths["h125"]) + 0.25)
	assert_gt(float(widths["h130"]), float(widths["lama"]) + 0.35)
	# Bell 429 is longer than H125 and Lama.
	assert_gt(float(lengths["bell429"]), float(lengths["h125"]) + 0.6)
	assert_gt(float(lengths["bell429"]), float(lengths["lama"]) + 1.0)


func test_distinct_airframe_features_and_brand_isolation() -> void:
	var custom_brand := BrandCatalog.new()
	custom_brand.company_name = "Alpine Test Ops"
	custom_brand.default_registration = "HB-TST"
	custom_brand.registration_secondary = "HB-TS2"
	custom_brand.primary_red = Color(0.12, 0.45, 0.85, 1.0)
	custom_brand.secondary_white = Color(0.96, 0.96, 0.94, 1.0)
	custom_brand.slate_dark = Color(0.15, 0.17, 0.20, 1.0)
	custom_brand.aircraft_names = {
		"lama": "Test Classic",
		"h125": "Test Utility",
		"h130": "Test Tourer",
		"bell429": "Test Twin",
	}
	custom_brand.aircraft_registrations = {
		"lama": "HB-T01",
		"h125": "HB-T02",
		"h130": "HB-T03",
		"bell429": "HB-T04",
	}
	custom_brand.livery_markings = {
		"company_upper": "ALPINE TEST OPS",
		"aircraft_model": "TEST UTILITY",
		"engine_brand": "TURBO TEST",
		"hoist_brand": "WINCH TEST",
	}

	var lama := FleetMeshBuilder.create_standalone_aircraft_node("lama", custom_brand)
	add_child_autofree(lama)
	var h130 := FleetMeshBuilder.create_standalone_aircraft_node("h130", custom_brand)
	add_child_autofree(h130)
	var b429 := FleetMeshBuilder.create_standalone_aircraft_node("bell429", custom_brand)
	add_child_autofree(b429)
	await get_tree().process_frame

	# Lama: high-clearance belly hook and custom decals from BrandCatalog.
	var lama_belly := lama.get_node("BellyHookSocket") as Node3D
	assert_gt(lama_belly.position.y, 0.45)
	var lama_decals := lama.get_node("ExteriorDecals") as Node3D
	var decal_texts: Array[String] = []
	for c in lama_decals.get_children():
		if c is Label3D:
			decal_texts.append((c as Label3D).text)
	assert_has(decal_texts, "ALPINE TEST OPS")
	assert_has(decal_texts, "HB-T01")
	assert_has(decal_texts, "TEST CLASSIC")

	# H130: Fenestron ducted tail centered at x = 0 and left-hand pilot seat.
	var h130_tail := h130.get_node("TailRotorSocket") as Node3D
	assert_almost_eq(h130_tail.position.x, 0.0, 0.001)
	var h130_cam := h130.get_node("CockpitCameraSocket") as Node3D
	assert_lt(h130_cam.position.x, -0.25)

	# Bell 429: 4-blade main rotor (tips in all 4 quadrants) + retractable side hoist boom.
	var b429_blades := b429.get_node("MainRotorSocket/MainRotorBlades") as MeshInstance3D
	assert_eq(_count_blade_tip_quadrants(b429_blades.mesh as ArrayMesh, 4.8), 4)
	assert_not_null(b429.get_node_or_null("SideHoistBoom"))
	var b429_fuse := b429.get_node("FuselageMesh") as MeshInstance3D
	assert_eq(b429_fuse.mesh.get_surface_count(), 2)

	# Verify zero hardcoded trademarked strings in M4 production scripts.
	var forbidden := [
		"Air Zermatt", "HB-ZAZ", "HB-ZVS", "HB-ZRM", "HB-ZSU", "HB-XSA",
		"SA 315B Lama", "Airbus H125", "Airbus H130", "Bell 429",
	]
	var scripts := [
		"res://scripts/flight/fleet_mesh_builder.gd",
		"res://scripts/flight/heli_airframe_switcher.gd",
		"res://scripts/business/ai_fleet_spline.gd",
	]
	for spath in scripts:
		var src := FileAccess.get_file_as_string(spath)
		for term in forbidden:
			assert_false(
				src.contains(term),
				"Brand isolation violation: %s contains '%s'" % [spath, term]
			)


func test_heli_airframe_switcher_live_swaps_across_all_four_ships() -> void:
	var scene := ResourceLoader.load("res://scenes/helicopters/h125.tscn") as PackedScene
	var heli := scene.instantiate() as HeliBody
	heli.read_player_input = false
	heli.position = Vector3(0.0, 1750.0, 0.0)
	add_child_autofree(heli)

	var inst := CockpitInstruments.new()
	inst.setup_on_helicopter(heli)
	await get_tree().process_frame

	var brand := BrandCatalog.load_default()
	assert_false(
		HeliAirframeSwitcher.switch_heli_airframe(heli, "nonexistent_ship", brand, 0.5),
		"Invalid airframe ID should return false"
	)
	assert_eq(heli.spec.id, "h125")

	for target_id in ["lama", "h125", "h130", "bell429"]:
		var ok := HeliAirframeSwitcher.switch_heli_airframe(heli, target_id, brand, 0.75)
		await get_tree().process_frame
		assert_true(ok, "Switch to %s must succeed" % target_id)
		assert_eq(heli.spec.id, target_id)
		assert_almost_eq(heli.fuel_kg, heli.spec.fuel_capacity_kg * 0.75, 0.1)
		assert_almost_eq(heli.mass, heli.spec.get_default_payload_mass_kg(0.75), 0.1)

		var cam_sock := heli.get_node("CockpitCameraSocket") as Node3D
		assert_almost_eq(
			cam_sock.position.distance_to(heli.spec.cockpit_seat_offset), 0.0, 0.001
		)
		assert_not_null(heli.get_node_or_null("FuselageMesh"))
		assert_not_null(heli.get_node_or_null("MainRotorSocket/MainRotorBlades"))
		assert_not_null(heli.get_node_or_null("TailRotorSocket/TailRotorBlades"))
		assert_not_null(heli.get_node_or_null("SkidContactPoints"))

		# CockpitInstruments and BellyMirror survive every airframe swap.
		assert_true(is_instance_valid(inst))
		assert_not_null(inst.get_node_or_null("GlareShieldScreen"))
		assert_not_null(inst.find_child("SwitchPanel3D", true, false))
		assert_not_null(heli.get_node("BellyMirrorSocket").get_node_or_null("BellyMirrorViewport"))

		# Live controls & rotors work cleanly on swapped airframe.
		heli.set_control_inputs(Vector2(0.4, 0.7), -0.5, 0.6)
		for _i in 6:
			await get_tree().physics_frame
		inst.update_telemetry(heli.get_telemetry())
		var cyc := heli.get_node("CyclicStickPivot") as Node3D
		assert_lt(cyc.rotation.x, -0.05)


func test_ai_fleet_spline_terrain_clearance_and_sortie_completion() -> void:
	var fleet := AIFleetSpline.new()
	fleet.auto_process = false
	var heliport := Vector3(0.0, 1620.0, 0.0)
	var landmarks := [
		{"name": "Alpine Hut", "kind": "hut", "pos": Vector3(240.0, 2250.0, -900.0)},
		{"name": "High Peak", "kind": "peak", "pos": Vector3(-320.0, 3300.0, -1250.0)},
	]
	fleet.configure(
		heliport,
		landmarks,
		Callable(self, "_steep_alpine_terrain"),
		BrandCatalog.load_default()
	)
	add_child_autofree(fleet)
	await get_tree().process_frame

	var completed_events: Array[Dictionary] = []
	fleet.ai_sortie_completed.connect(
		func(sid: String, aid: String, payout: int, wear: float) -> void:
			completed_events.append({
				"sortie_id": sid, "aircraft_id": aid, "payout": payout, "wear": wear
			})
	)

	var sid := fleet.spawn_sortie("h130", "tourism", false)
	assert_false(sid.is_empty())

	var info := fleet.get_sortie_info(sid)
	var curve := info["curve"] as Curve3D
	assert_not_null(curve)
	var check := fleet.verify_curve_clearance(curve, 15.0)
	assert_true(bool(check["safe"]), "Spline curve must clear steep ridge by >= 65 m")
	assert_gte(float(check["min_agl_m"]), 65.0)

	var node := info["node"] as Node3D
	assert_not_null(node)
	var main_sock := node.get_node("MainRotorSocket") as Node3D
	var tail_sock := node.get_node("TailRotorSocket") as Node3D
	var init_main_rot := main_sock.rotation.y
	var init_tail_rot := tail_sock.rotation.x

	# Step through takeoff (115 m / 18 m/s ~= 6.4 s) and verify climb + rotor spin.
	for _i in 40:
		fleet.step_simulation(0.2)
	var mid_info := fleet.get_sortie_info(sid)
	assert_eq(int(mid_info["phase"]), AIFleetSpline.Phase.CRUISE_SPLINE)
	assert_gt(node.position.y, heliport.y + 64.0)
	assert_ne(main_sock.rotation.y, init_main_rot)
	assert_ne(tail_sock.rotation.x, init_tail_rot)

	var max_bank_sin := 0.0
	for _i in 1400:
		fleet.step_simulation(0.25)
		max_bank_sin = maxf(max_bank_sin, absf(node.basis.x.y))
		if completed_events.size() >= 1:
			break

	assert_gt(max_bank_sin, 0.02, "AI helicopter should bank smoothly into turns")
	assert_eq(completed_events.size(), 1, "Sortie must complete and emit payout signal")
	assert_eq(completed_events[0]["sortie_id"], sid)
	assert_eq(completed_events[0]["aircraft_id"], "h130")
	assert_gt(int(completed_events[0]["payout"]), 1500)
	assert_gt(float(completed_events[0]["wear"]), 0.2)


func test_ai_fleet_scramble_rescue_hoist_and_payout() -> void:
	var fleet := AIFleetSpline.new()
	fleet.auto_process = false
	var heliport := Vector3(0.0, 1620.0, 0.0)
	fleet.configure(
		heliport,
		[],
		Callable(self, "_steep_alpine_terrain"),
		BrandCatalog.load_default()
	)
	add_child_autofree(fleet)
	await get_tree().process_frame

	var scrambled := []
	var completed := []
	fleet.ai_rescue_scrambled.connect(
		func(sid: String, aid: String, tpos: Vector3) -> void:
			scrambled.append({"id": sid, "aircraft": aid, "target": tpos})
	)
	fleet.ai_sortie_completed.connect(
		func(sid: String, aid: String, payout: int, wear: float) -> void:
			completed.append({"id": sid, "aircraft": aid, "payout": payout, "wear": wear})
	)

	var rescue_site := Vector3(80.0, _steep_alpine_terrain(80.0, -620.0), -620.0)
	var sid := fleet.scramble_ai_rescue("bell429", rescue_site, BrandCatalog.load_default())
	assert_false(sid.is_empty())
	assert_eq(scrambled.size(), 1)
	assert_eq(scrambled[0]["aircraft"], "bell429")

	var info := fleet.get_sortie_info(sid)
	var check := fleet.verify_curve_clearance(info["curve"] as Curve3D, 15.0)
	assert_true(bool(check["safe"]))
	assert_gte(float(check["min_agl_m"]), 65.0)

	var saw_hoist_phase := false
	for _i in 400:
		fleet.step_simulation(0.25)
		var cur := fleet.get_sortie_info(sid)
		if int(cur.get("phase", -1)) == AIFleetSpline.Phase.RESCUE_HOIST:
			saw_hoist_phase = true
		if completed.size() >= 1:
			break

	assert_true(saw_hoist_phase, "Scrambled rescue must enter RESCUE_HOIST phase at site")
	assert_eq(completed.size(), 1, "Scrambled rescue must return and complete sortie")
	assert_eq(completed[0]["aircraft"], "bell429")
	assert_gt(int(completed[0]["payout"]), 4000)
