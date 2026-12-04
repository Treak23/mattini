extends GutTest
## Headless GUT tests for M5 Slice 1:
## TitleStartOverlay, HeliportOpsStage, HqShiftOverlay v2, and CameraRig stage/photo orbit.


func _make_custom_brand() -> BrandCatalog:
	var custom := BrandCatalog.new()
	custom.company_name = "Matterhorn Heli AG"
	custom.home_base_name = "Visp Alpine Pad"
	custom.attribution_text = "© swisstopo"
	custom.aircraft_names = {
		"lama": "Classic Utility L1",
		"h125": "Alpine Workhorse W2",
		"h130": "Panoramic Cruiser P3",
		"bell429": "Twin Flagship F4",
	}
	custom.aircraft_registrations = {
		"lama": "HB-X01",
		"h125": "HB-X02",
		"h130": "HB-X03",
		"bell429": "HB-X04",
	}
	return custom


func _make_sample_contracts() -> Array[Dictionary]:
	return [
		{
			"contract_id": "c_clear_vip",
			"title": "VIP Panorama Flight",
			"site_name": "Gornergrat Ridge",
			"target_alt_m": 2200.0,
			"required_rig": "vip",
			"payload_kg": 180.0,
			"base_payout_chf": 2200,
		},
		{
			"contract_id": "c_ige_hut",
			"title": "High Hut Resupply",
			"site_name": "Monte Rosa Hut",
			"target_alt_m": 3800.0,
			"required_rig": "belly_hook",
			"payload_kg": 420.0,
			"base_payout_chf": 3900,
		},
		{
			"contract_id": "c_heavy_mtow",
			"title": "Summit Steel Lift",
			"site_name": "Matterhorn Shoulder",
			"target_alt_m": 4478.0,
			"required_rig": "belly_longline",
			"payload_kg": 1150.0,
			"base_payout_chf": 6400,
		},
	]


func test_title_start_overlay_headless_autoskip_branding_and_signals() -> void:
	var custom_brand := _make_custom_brand()
	var title := TitleStartOverlay.new()
	title.brand = custom_brand
	add_child_autofree(title)
	await get_tree().process_frame

	assert_eq(title.layer, 18)
	assert_eq(title.process_mode, Node.PROCESS_MODE_ALWAYS)

	# Auto-skips in headless/GUT when force_interactive == false.
	title.start_title_screen(true, {"day_index": 2, "balance_chf": 12000, "aircraft_count": 2})
	assert_false(title.is_open(), "TitleStartOverlay must auto-skip in headless/GUT")

	# Interactive start screen with no save disables ContinueCareerButton.
	title.start_title_screen(false, {}, true)
	assert_true(title.is_open())
	var card := title.find_child("TitleStartCard", true, false) as Control
	assert_not_null(card)
	assert_lt(card.offset_right - card.offset_left, 560.0)

	var company_lbl := title.find_child("TitleCompanyLabel", true, false) as Label
	var base_lbl := title.find_child("TitleBaseLabel", true, false) as Label
	assert_true("MATTERHORN HELI AG" in company_lbl.text)
	assert_true("Visp Alpine Pad" in base_lbl.text)

	var cont_btn := title.find_child("ContinueCareerButton", true, false) as Button
	var new_btn := title.find_child("NewCareerButton", true, false) as Button
	var quick_btn := title.find_child("QuickFreeFlightButton", true, false) as Button
	var settings_btn := title.find_child("TitleSettingsButton", true, false) as Button
	var quit_btn := title.find_child("TitleQuitButton", true, false) as Button
	assert_true(cont_btn.disabled, "ContinueCareerButton must be disabled when has_save == false")
	assert_false(new_btn.disabled)

	# Career save summary formatting & Continue enabled when has_save == true.
	title.start_title_screen(
		true, {"day_index": 4, "balance_chf": 31200, "aircraft_count": 3}, true
	)
	assert_false(cont_btn.disabled)
	var summary_lbl := title.find_child("CareerSummaryLabel", true, false) as Label
	assert_eq(summary_lbl.text, "Day 4 · CHF 31200 · 3 Aircraft")

	watch_signals(title)
	cont_btn.pressed.emit()
	assert_signal_emitted(title, "continue_career_requested")
	new_btn.pressed.emit()
	assert_signal_emitted(title, "new_career_requested")
	settings_btn.pressed.emit()
	assert_signal_emitted(title, "settings_requested")
	quit_btn.pressed.emit()
	assert_signal_emitted(title, "quit_requested")

	var bell_btn := title.find_child("QuickAircraft_bell429", true, false) as Button
	assert_true("Twin Flagship F4" in bell_btn.text)
	bell_btn.pressed.emit()
	var winter_btn := title.find_child("QuickSeason_deep_winter", true, false) as Button
	winter_btn.pressed.emit()
	quick_btn.pressed.emit()
	assert_signal_emitted_with_parameters(
		title, "quick_free_flight_requested", ["bell429", "deep_winter"]
	)


func test_heliport_ops_stage_props_parked_fleet_and_cameras() -> void:
	var custom_brand := _make_custom_brand()
	var stage := HeliportOpsStage.new()
	add_child_autofree(stage)

	var heliport_pos := Vector3(120.0, 1620.0, -80.0)
	stage.configure_stage(heliport_pos, custom_brand)
	await get_tree().process_frame

	assert_eq(stage.position, heliport_pos)
	var bowser := stage.find_child("FuelBowser", true, false) as Node3D
	var cargo := stage.find_child("RigProp_CargoNet", true, false) as Node3D
	var ski := stage.find_child("RigProp_SkiBasket", true, false) as Node3D
	var rescue := stage.find_child("RigProp_RescueCrate", true, false) as Node3D
	var work_stand := stage.find_child("WorkStand", true, false) as Node3D
	var cones := stage.find_child("MaintenanceCones", true, false) as Node3D
	assert_not_null(bowser)
	assert_not_null(cargo)
	assert_not_null(ski)
	assert_not_null(rescue)
	assert_not_null(work_stand)
	assert_not_null(cones)

	# None of the perimeter props may block the central "H" pad (|x| <= 10 and |z| <= 10).
	for prop in [bowser, cargo, ski, rescue]:
		assert_true(
			absf(prop.position.x) > 10.0 or absf(prop.position.z) > 10.0,
			"Prop %s must not block main H pad center" % prop.name,
		)

	# Verify sRGB flat-shaded material on stage mesh.
	var bowser_mesh := bowser.find_child("FuelBowserMesh", true, false) as MeshInstance3D
	assert_not_null(bowser_mesh)
	var mat := bowser_mesh.mesh.surface_get_material(0) as StandardMaterial3D
	assert_not_null(mat)
	assert_true(mat.vertex_color_use_as_albedo)
	assert_true(mat.vertex_color_is_srgb)

	# Update parked fleet:
	# h125 active, lama airworthy parked, bell429 grounded in workshop, h130 unowned.
	stage.update_parked_fleet(
		{
			"lama": {"owned": true, "airworthy": true, "grounded_days_remaining": 0},
			"h125": {"owned": true, "airworthy": true, "grounded_days_remaining": 0},
			"h130": {"owned": false, "airworthy": false, "grounded_days_remaining": 0},
			"bell429": {"owned": true, "airworthy": false, "grounded_days_remaining": 2},
		},
		"h125"
	)
	await get_tree().process_frame

	assert_null(stage.get_parked_ship_node("h125"), "Active ship must not be parked")
	assert_null(stage.get_parked_ship_node("h130"), "Unowned ship must not be parked")
	var parked_lama := stage.get_parked_ship_node("lama")
	var parked_bell := stage.get_parked_ship_node("bell429")
	assert_not_null(parked_lama)
	assert_not_null(parked_bell)
	assert_eq(str(parked_lama.get_meta("parked_zone", "")), "apron")
	assert_eq(str(parked_bell.get_meta("parked_zone", "")), "workshop")
	assert_true(cones.visible, "Maintenance cones must show when grounded ship is in workshop")

	# Verify all 4 stage camera views.
	var expected_fovs := {"title": 54.0, "loadout": 58.0, "contracts": 62.0, "hangar": 60.0}
	for view_id in expected_fovs.keys():
		var cam_data := stage.get_stage_camera_transform(view_id)
		assert_true(cam_data.has("transform"))
		assert_true(cam_data.has("fov"))
		assert_almost_eq(float(cam_data["fov"]), float(expected_fovs[view_id]), 0.01)
		var xf := cam_data["transform"] as Transform3D
		assert_true(xf.origin.is_finite())
		assert_gt(xf.origin.distance_to(heliport_pos), 4.0)


func test_hq_shift_overlay_v2_docked_tabs_contracts_season_and_rush_repair() -> void:
	var overlay := HqShiftOverlay.new()
	overlay.brand = _make_custom_brand()
	add_child_autofree(overlay)
	await get_tree().process_frame
	watch_signals(overlay)

	var contracts := _make_sample_contracts()
	overlay.show_morning_prep({
		"day_index": 5,
		"balance_chf": 19500,
		"selected_aircraft_id": "lama",
		"selected_rig_id": "belly_hook",
		"fuel_fraction": 0.80,
		"season_id": "early_winter",
		"contracts": contracts,
		"fleet": {
			"lama": {"owned": true, "airworthy": true, "grounded_days_remaining": 0},
			"h125": {"owned": true, "airworthy": true, "grounded_days_remaining": 0},
			"h130": {"owned": false, "purchasable": true, "purchase_cost_chf": 26000},
			"bell429": {"owned": true, "airworthy": false, "grounded_days_remaining": 2},
		},
	})

	# Docked ~500 px deck + transparent backdrop.
	var backdrop := overlay.find_child("HqOverlayBackdrop", true, false) as ColorRect
	var panel := overlay.find_child("HqOverlayPanel", true, false) as PanelContainer
	assert_almost_eq(backdrop.color.a, 0.0, 0.001)
	assert_almost_eq(panel.custom_minimum_size.x, 500.0, 1.0)

	# 3-tab switching via buttons & L1/R1 (yaw_left/yaw_right).
	assert_eq(overlay.get_active_tab(), "loadout")
	var contracts_tab_btn := overlay.find_child("ContractsTabButton", true, false) as Button
	var hangar_tab_btn := overlay.find_child("HangarTabButton", true, false) as Button
	contracts_tab_btn.pressed.emit()
	assert_eq(overlay.get_active_tab(), "contracts")
	assert_signal_emitted_with_parameters(overlay, "stage_tab_changed", ["contracts"])

	var yaw_r := InputEventAction.new()
	yaw_r.action = "yaw_right"
	yaw_r.pressed = true
	overlay._unhandled_input(yaw_r)
	assert_eq(overlay.get_active_tab(), "hangar")

	var yaw_l := InputEventAction.new()
	yaw_l.action = "yaw_left"
	yaw_l.pressed = true
	overlay._unhandled_input(yaw_l)
	assert_eq(overlay.get_active_tab(), "contracts")

	hangar_tab_btn.pressed.emit()
	assert_eq(overlay.get_active_tab(), "hangar")

	# Ski basket rig & season selection.
	var ski_btn := overlay.find_child("RigButton_ski_basket", true, false) as Button
	assert_not_null(ski_btn)
	ski_btn.pressed.emit()
	assert_signal_emitted_with_parameters(overlay, "rig_selected", ["ski_basket"])

	var deep_w_btn := overlay.find_child("SeasonButton_deep_winter", true, false) as Button
	deep_w_btn.pressed.emit()
	assert_signal_emitted_with_parameters(overlay, "season_selected", ["deep_winter"])

	# HoverCeilingBar updates.
	var bar := overlay.find_child("HoverCeilingBar", true, false) as ProgressBar
	assert_not_null(bar)
	assert_gt(bar.value, 0.0)

	# Contract cards & live feasibility badges.
	var vip_badge := overlay.find_child("ContractBadge_c_clear_vip", true, false) as Label
	var mtow_badge := overlay.find_child("ContractBadge_c_heavy_mtow", true, false) as Label
	assert_eq(vip_badge.text, "[CLEAR]")
	assert_eq(mtow_badge.text, "[OVER MTOW]")

	# Verify [IGE ONLY] badge triggers when target altitude sits between OGE & IGE ceilings.
	var lama_spec := FleetMeshBuilder.load_spec_for_id("lama")
	var eval := overlay.compute_hover_evaluation(lama_spec, 0.80, "belly_hook", 420.0, 3800.0)
	var mid_alt := 0.5 * (float(eval["oge_ceiling_m"]) + float(eval["ige_ceiling_m"]))
	overlay.set_available_contracts([
		{
			"contract_id": "c_ige_exact",
			"title": "Exact IGE Lift",
			"site_name": "High Col",
			"target_alt_m": mid_alt,
			"required_rig": "belly_hook",
			"payload_kg": 420.0,
			"base_payout_chf": 3500,
		},
	])
	var ige_badge := overlay.find_child("ContractBadge_c_ige_exact", true, false) as Label
	assert_eq(ige_badge.text, "[IGE ONLY]")

	var sel_ige_btn := overlay.find_child("ContractSelect_c_ige_exact", true, false) as Button
	sel_ige_btn.pressed.emit()
	assert_signal_emitted_with_parameters(overlay, "contract_selected", ["c_ige_exact"])

	var cfg := overlay.get_current_config()
	assert_eq(cfg["selected_contract_id"], "c_ige_exact")
	assert_eq(cfg["season_id"], "deep_winter")
	assert_eq(cfg["rig_id"], "ski_basket")

	# Rush repair button on grounded ship.
	var rush_bell := overlay.find_child("RushRepair_bell429", true, false) as Button
	assert_not_null(rush_bell)
	assert_true(rush_bell.visible)
	rush_bell.pressed.emit()
	assert_signal_emitted_with_parameters(overlay, "rush_repair_requested", ["bell429"])


func test_camera_rig_stage_override_and_paused_photo_orbit() -> void:
	var scene := ResourceLoader.load("res://scenes/helicopters/h125.tscn") as PackedScene
	var heli := scene.instantiate() as HeliBody
	heli.read_player_input = false
	heli.freeze = true
	heli.position = Vector3(0.0, 1620.0, 0.0)
	add_child_autofree(heli)

	var rig := CameraRig.new()
	rig.target_heli = heli
	add_child_autofree(rig)
	await get_tree().process_frame

	# 1. Stage override: snaps on first activation from identity/far, glides between views.
	rig.camera.global_transform = Transform3D.IDENTITY
	var xf1 := Transform3D(Basis.IDENTITY, Vector3(-18.0, 1627.5, 22.0))
	var xf2 := Transform3D(
		Basis.looking_at(Vector3(0.0, -0.3, -1.0).normalized(), Vector3.UP),
		Vector3(16.0, 1646.0, 34.0)
	)
	rig.set_stage_override(true, xf1, 54.0, 4.5)
	assert_true(rig.is_stage_override_active())
	assert_almost_eq(rig.camera.global_position.distance_to(xf1.origin), 0.0, 0.05)
	assert_almost_eq(rig.camera.fov, 54.0, 0.05)

	rig.set_stage_override(true, xf2, 62.0, 4.5)
	rig._process(0.05)
	assert_gt(rig.camera.global_position.distance_to(xf1.origin), 0.5)
	assert_gt(rig.camera.global_position.distance_to(xf2.origin), 1.0)
	for _i in 60:
		rig._process(0.05)
	assert_almost_eq(rig.camera.global_position.distance_to(xf2.origin), 0.0, 0.35)
	assert_almost_eq(rig.camera.fov, 62.0, 0.25)

	rig.set_stage_override(false)
	assert_false(rig.is_stage_override_active())

	# 2. Photo orbit mode while tree is paused: PROCESS_MODE_ALWAYS, 360 orbit + 35..95 FOV.
	get_tree().paused = true
	rig.set_photo_orbit_mode(true)
	assert_true(rig.is_photo_orbit_mode_active())
	assert_eq(rig.process_mode, Node.PROCESS_MODE_ALWAYS)

	var yaw_before := rig._orbit_yaw
	var mm := InputEventMouseMotion.new()
	mm.relative = Vector2(220.0, 40.0)
	mm.button_mask = MOUSE_BUTTON_MASK_LEFT
	rig._unhandled_input(mm)
	assert_ne(rig._orbit_yaw, yaw_before)

	# Mouse wheel zooms FOV within 35..95 deg.
	for _i in 20:
		var wheel_up := InputEventMouseButton.new()
		wheel_up.button_index = MOUSE_BUTTON_WHEEL_UP
		wheel_up.pressed = true
		rig._unhandled_input(wheel_up)
	rig._process(0.05)
	assert_almost_eq(rig.camera.fov, 35.0, 0.2)

	for _i in 30:
		var wheel_down := InputEventMouseButton.new()
		wheel_down.button_index = MOUSE_BUTTON_WHEEL_DOWN
		wheel_down.pressed = true
		rig._unhandled_input(wheel_down)
	rig._process(0.05)
	assert_almost_eq(rig.camera.fov, 95.0, 0.2)

	rig.set_photo_orbit_mode(false)
	assert_false(rig.is_photo_orbit_mode_active())
	assert_eq(rig.process_mode, Node.PROCESS_MODE_INHERIT)
	get_tree().paused = false
