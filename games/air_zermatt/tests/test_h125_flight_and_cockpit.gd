extends GutTest
## Component 2 tests: Silky non-whipping flight, H125 exterior/interior,
## 3-screen glass avionics, and physical 3D SwitchPanel3D.


func _spawn_h125(sas_on: bool = true) -> HeliBody:
	var scene := ResourceLoader.load("res://scenes/helicopters/h125.tscn") as PackedScene
	var heli := scene.instantiate() as HeliBody
	heli.read_player_input = false
	heli.sas_enabled = sas_on
	heli.position = Vector3(0.0, 2200.0, 0.0)
	add_child_autofree(heli)
	return heli


func test_input_smoothing_exponential_tau_045() -> void:
	var alpha := Aerodynamics.compute_input_smoothing_alpha(0.045, 0.045)
	assert_almost_eq(alpha, 1.0 - exp(-1.0), 0.0001)

	var heli := _spawn_h125(true)
	await get_tree().physics_frame
	heli.set_control_inputs(Vector2(0.0, 1.0), 0.0, 0.58)
	for _i in range(3):
		await get_tree().physics_frame
	var mid_val := float(heli.get_telemetry()["cyclic_input"].y)
	assert_gt(mid_val, 0.35, "Smoothed cyclic should rise cleanly within 3 frames")
	assert_lt(mid_val, 0.85, "Smoothed cyclic must not snap as a step input")

	for _i in range(25):
		await get_tree().physics_frame
	assert_gt(float(heli.get_telemetry()["cyclic_input"].y), 0.95)


func test_smooth_sideslip_weathervane_no_bang_bang() -> void:
	var spec := ResourceLoader.load("res://data/helicopters/h125.tres") as HeliSpec
	var v_cruise := -55.56
	var beta_small := Aerodynamics.compute_sideslip_beta(Vector3(0.25, 0.0, v_cruise))
	assert_almost_eq(beta_small, atan2(0.25, 55.56), 0.0001)

	var wv_025 := absf(Aerodynamics.compute_weathervane_torque_y(Vector3(0.25, 0.0, v_cruise), spec))
	var wv_250 := absf(Aerodynamics.compute_weathervane_torque_y(Vector3(2.50, 0.0, v_cruise), spec))
	var wv_100 := absf(Aerodynamics.compute_weathervane_torque_y(Vector3(10.0, 0.0, v_cruise), spec))
	assert_lt(wv_025, 250.0, "0.25 m/s sideslip must NOT saturate weathervane torque")
	assert_gt(wv_250, wv_025 * 5.0)
	assert_gt(wv_100, wv_250 * 2.5)


func test_200kmh_lateral_perturbation_decays_without_whipping() -> void:
	assert_almost_eq(HeliBody.SAS_KD_YAW, 26000.0, 0.1)
	assert_almost_eq(HeliBody.SAS_KP_ROLL, 54000.0, 0.1)
	assert_almost_eq(HeliBody.SAS_KD_ROLL, 31500.0, 0.1)
	assert_almost_eq(HeliBody.SAS_KP_PITCH, 42000.0, 0.1)
	assert_almost_eq(HeliBody.SAS_KD_PITCH, 27500.0, 0.1)

	var heli := _spawn_h125(true)
	await get_tree().physics_frame
	heli.set_throttle_command(0.0)
	heli.cyclic_input = Vector2.ZERO
	heli.yaw_input = 0.0
	heli.linear_velocity = Vector3(5.0, 0.0, -55.56)
	heli.angular_velocity = Vector3(0.0, 0.85, 0.0)

	var prev_yaw_rate := absf(heli.angular_velocity.y)
	var overshoot_neg := 0.0
	for i in range(60):
		await get_tree().physics_frame
		var yr := heli.angular_velocity.y
		if yr < 0.0:
			overshoot_neg = minf(overshoot_neg, yr)
		if i < 20:
			assert_lte(absf(yr), prev_yaw_rate + 0.04, "Yaw rate must decay smoothly")
			prev_yaw_rate = absf(yr)

	assert_gt(overshoot_neg, -0.15, "Critically damped SAS yaw must not whip back violently")
	assert_lt(absf(heli.angular_velocity.y), 0.08, "Yaw rate must settle within 1.0 s")


func test_systems_state_searchlight_strobes_nvg() -> void:
	var heli := _spawn_h125(true)
	await get_tree().process_frame

	var spot := heli.get_node_or_null("SearchlightSpot") as SpotLight3D
	assert_not_null(spot)
	assert_almost_eq(spot.spot_range, 65.0, 0.1)
	assert_false(heli.searchlight_enabled)
	assert_false(spot.visible)

	heli.toggle_searchlight()
	assert_true(heli.searchlight_enabled)
	assert_true(spot.visible)

	var nav_l := heli.get_node_or_null("NavLightPort") as OmniLight3D
	var nav_r := heli.get_node_or_null("NavLightStarboard") as OmniLight3D
	assert_not_null(nav_l)
	assert_not_null(nav_r)
	assert_gt(nav_l.light_color.r, 0.8)
	assert_gt(nav_r.light_color.g, 0.8)
	assert_not_null(heli.get_node_or_null("StrobeBeaconTop"))
	assert_not_null(heli.get_node_or_null("StrobeBeaconBelly"))

	heli.toggle_strobes()
	assert_false(heli.strobes_enabled)
	assert_false(nav_l.visible)

	heli.toggle_nvg()
	assert_true(heli.nvg_enabled)
	assert_true(bool(heli.get_telemetry()["nvg_enabled"]))


func test_brand_catalog_and_h125_exterior_proportions_and_decals() -> void:
	var brand := BrandCatalog.load_default()
	assert_eq(brand.default_registration, "HB-ZAZ")
	assert_eq(brand.registration_secondary, "HB-ZVS")
	assert_eq(brand.get_h125_registration(), "HB-ZVS")
	assert_eq(brand.get_marking("company_upper"), "AIR ZERMATT")
	assert_eq(brand.get_marking("aircraft_model"), "AIRBUS H125")
	assert_eq(brand.get_marking("engine_brand"), "SAFRAN")
	assert_eq(brand.get_marking("hoist_brand"), "GOODRICH")

	var heli := _spawn_h125(true)
	await get_tree().process_frame

	var fuse := heli.get_node_or_null("FuselageMesh") as MeshInstance3D
	assert_not_null(fuse)
	assert_eq(fuse.mesh.get_surface_count(), 2, "Fuselage + stainless exhaust surface")
	var aabb := fuse.mesh.get_aabb()
	assert_almost_eq(aabb.size.z, 10.93, 0.40)

	var blades := heli.get_node("MainRotorSocket/MainRotorBlades") as MeshInstance3D
	var arrays := blades.mesh.surface_get_arrays(0)
	var verts := arrays[Mesh.ARRAY_VERTEX] as PackedVector3Array
	var max_r := 0.0
	for v in verts:
		max_r = maxf(max_r, Vector2(v.x, v.z).length())
	assert_almost_eq(max_r * 2.0, 10.69, 0.15)
	var fverts := (fuse.mesh.surface_get_arrays(0)[Mesh.ARRAY_VERTEX]) as PackedVector3Array
	var cabin_min_x := 0.0
	var cabin_max_x := 0.0
	for fv in fverts:
		if fv.z >= -1.1 and fv.z <= 0.4 and fv.y >= 0.55 and fv.y <= 0.95:
			cabin_min_x = minf(cabin_min_x, fv.x)
			cabin_max_x = maxf(cabin_max_x, fv.x)
	assert_almost_eq(cabin_max_x - cabin_min_x, 1.65, 0.08)

	assert_not_null(heli.get_node_or_null("SwashplateUpper"))
	assert_not_null(heli.get_node_or_null("CyclicStickPivot"))
	assert_not_null(heli.get_node_or_null("CollectiveLeverPivot"))
	assert_not_null(heli.get_node_or_null("PedalLeftPivot"))
	assert_not_null(heli.get_node_or_null("PedalRightPivot"))
	assert_not_null(heli.get_node_or_null("RotorBrakePivot"))

	var decals := heli.get_node_or_null("ExteriorDecals") as Node3D
	assert_not_null(decals)
	var found_texts: Array[String] = []
	for child in decals.get_children():
		if child is Label3D:
			found_texts.append((child as Label3D).text)
	for expected in ["AIR ZERMATT", "HB-ZVS", "AIRBUS H125", "SAFRAN", "GOODRICH"]:
		assert_has(found_texts, expected, "Missing Label3D decal: %s" % expected)


func test_cockpit_3_screens_switch_panel_raycast_and_controls() -> void:
	var heli := _spawn_h125(true)
	var inst := CockpitInstruments.new()
	inst.setup_on_helicopter(heli)
	inst.set_landmarks([
		{"name": "Zermatt Heliport", "pos": Vector3(1371.0, 1620.0, -1574.0), "kind": "heliport"},
		{"name": "Matterhorn", "pos": Vector3(-3500.0, 4478.0, -4200.0), "kind": "peak"},
	])
	inst.set_active_target(Vector3(-3500.0, 4478.0, -4200.0), "Matterhorn")
	inst.set_local_time_hours(14.5)

	var cam := Camera3D.new()
	cam.fov = 74.0
	heli.get_node("CockpitCameraSocket").add_child(cam)
	cam.current = true
	await get_tree().process_frame

	inst.update_telemetry(heli.get_telemetry())

	assert_not_null(inst.get_node_or_null("GlareShieldScreen"))
	assert_not_null(inst.find_child("G500HScreen", true, false))
	assert_not_null(inst.find_child("VEMDScreen", true, false))
	assert_not_null(inst.find_child("GTN750Screen", true, false))
	assert_not_null(inst.find_child("SwitchPanel3D", true, false))

	for sid in ["sas", "searchlight", "strobes", "hoist", "nvg", "jettison"]:
		assert_not_null(inst.find_child("Switch_%s" % sid, true, false), "Missing switch %s" % sid)

	# Toggle via raycast from cockpit camera aimed at searchlight switch.
	var sw_node := inst.find_child("Switch_searchlight", true, false) as Node3D
	var vp_size := cam.get_viewport().get_visible_rect().size
	if vp_size.x < 10.0:
		# Fallback if headless viewport hasn't sized yet.
		assert_true(inst.toggle_switch_by_name("searchlight"))
	else:
		var sp := cam.unproject_position(sw_node.global_position)
		var hit_id := inst.try_raycast_toggle(cam, sp)
		assert_eq(hit_id, "searchlight")
	assert_true(heli.searchlight_enabled)
	assert_true(inst.get_switch_state("searchlight"))

	# Verify animated lever flips when hotkey toggles searchlight back off.
	heli.toggle_searchlight()
	for _i in range(15):
		await get_tree().process_frame
	assert_lt(inst.get_switch_lever_angle_deg("searchlight"), -10.0)

	# Verify animated cyclic, collective, and pedals move with inputs.
	heli.set_control_inputs(Vector2(0.8, 0.9), -0.8, 0.9)
	for _i in range(25):
		await get_tree().physics_frame
	var cyc_piv := heli.get_node("CyclicStickPivot") as Node3D
	var col_piv := heli.get_node("CollectiveLeverPivot") as Node3D
	var ped_l := heli.get_node("PedalLeftPivot") as Node3D
	assert_lt(cyc_piv.rotation.x, -0.15)
	assert_gt(col_piv.rotation.x, 0.15)
	assert_lt(ped_l.position.z, -1.60)
