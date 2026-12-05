extends GutTest
## Cross-slice M6 integration suite verifying end-to-end wiring across:
## CareerTutorialDirector, 24h real-time pagers, modal input locks, PeakBounceLight,
## toned-down nav lights, VIP Thrill vs Medevac, Side Hoist docking & Diorama camera,
## GTN 750Xi heading/DTO/zoom, POH V_y climb/lowering, Täsch 900 m snowline,
## frozen rivers/lakes, ski pistes, and corrected 4-class Zermatt aerialways.

const MAIN_SCENE := preload("res://scenes/main.tscn")
const REAL_MANIFEST_PATH := "res://assets/generated/manifest.json"
const TEMP_SAVE_PATH := "user://test_m6_cross_slice_career.json"


const TEST_CONTROLLER_CFG_PATH := "user://test_m6_live_input_ctrl.cfg"
const TEST_ACTIONS_TO_RELEASE := [
	"collective_up",
	"collective_down",
	"cyclic_forward",
	"cyclic_back",
	"cyclic_left",
	"cyclic_right",
	"yaw_left",
	"yaw_right",
	"hover_toggle",
]


func _release_test_inputs() -> void:
	for action_name in TEST_ACTIONS_TO_RELEASE:
		if InputMap.has_action(action_name) and Input.is_action_pressed(action_name):
			Input.action_release(action_name)


func before_each() -> void:
	_release_test_inputs()
	if FileAccess.file_exists(TEMP_SAVE_PATH):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(TEMP_SAVE_PATH))


func after_each() -> void:
	_release_test_inputs()
	ControllerSettings.reset_to_defaults(TEST_CONTROLLER_CFG_PATH)
	if FileAccess.file_exists(TEST_CONTROLLER_CFG_PATH):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(TEST_CONTROLLER_CFG_PATH))
	if FileAccess.file_exists(TEMP_SAVE_PATH):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(TEMP_SAVE_PATH))


func test_cross_slice_title_hq_tutorial_focus_and_24h_scramble_flow() -> void:
	var main := MAIN_SCENE.instantiate() as AirZermattMain
	main.career_save_path = TEMP_SAVE_PATH
	main.verify_manifest_hashes = false
	main.force_interactive = true
	add_child_autofree(main)
	await get_tree().process_frame

	# Title screen parks HeliBody, locks WinchController, blocks Kneeboard, opens settings cleanly.
	assert_true(main.title_overlay.is_open(), "Title screen opens when force_interactive=true")
	assert_true(main.heli.pad_parked, "HeliBody must be pad_parked on Title screen")
	assert_true(main.winch_controller.input_locked, "WinchController must be locked on Title")
	assert_true(main.kneeboard.is_modal_blocked(), "Kneeboard must be modal-blocked on Title")

	main.title_overlay.settings_requested.emit()
	assert_true(main.pause_menu.is_open(), "Title Settings opens PauseMenu")
	assert_true(main.pause_menu._opened_from_title_settings, "PauseMenu must isolate Title Settings")
	main.pause_menu.set_paused(false)
	assert_false(main.pause_menu.is_open())

	# Start New Career -> HQ opens with Day-1 welcome tour spotlight and pad stays parked.
	main.title_overlay.new_career_requested.emit()
	await get_tree().process_frame
	assert_false(main.title_overlay.is_open())
	assert_true(main.hq_overlay.is_open())
	assert_true(main.heli.pad_parked, "HeliBody remains pad_parked while HQ overlay is open")

	var tutorial := main.tutorial_director
	assert_not_null(tutorial, "CareerTutorialDirector must be wired into AirZermattMain")
	assert_false(tutorial.is_guide_completed("welcome_hq_tour"))
	assert_false(tutorial.get_current_hq_tour_step().is_empty())

	# Hangar purchase preserves focus and unlocks side_hoist explainer + cert contract.
	main.hq_overlay.set_active_tab("hangar")
	var upg_btn := main.hq_overlay.find_child("UpgradeButton_workshop", true, false) as Button
	assert_not_null(upg_btn)
	upg_btn.grab_focus()
	main.economy.balance_chf += 100000
	main.hq_overlay.upgrade_requested.emit("workshop")
	assert_true(
		(main.hq_overlay.find_child("UpgradeButton_workshop", true, false) as Button).has_focus(),
		"Hangar upgrade must preserve focus on UpgradeButton_workshop",
	)
	assert_false(
		(main.hq_overlay.find_child("StartShiftButton", true, false) as Button).has_focus(),
		"Hangar upgrade must not yank focus to StartShiftButton",
	)

	var card := tutorial.trigger_equipment_explainer(
		"belly_longline",
		main.shift_contract_board,
		[],
		main.heli.global_position,
		main.get_active_season_id(),
		true,
	)
	assert_eq(str(card.get("equip_id", "")), "belly_longline")
	var contracts := main.shift_contract_board.get_contracts()
	assert_gt(contracts.size(), 0)
	assert_true(
		bool(contracts[0].get("is_certification", false)),
		"Equipment explainer must pin risk-free Certification contract at index 0",
	)

	# 08:00 shift start unparks HeliBody and resets displaced aircraft cleanly.
	main.heli.global_position += Vector3(0.0, 25.0, 0.0)
	var started := main.start_live_shift_from_config({
		"aircraft_id": "lama",
		"rig_id": "belly_hook",
		"fuel_fraction": 0.65,
	})
	assert_true(started)
	assert_false(main.heli.pad_parked, "Starting shift must unpark HeliBody")
	assert_false(main.winch_controller.input_locked, "Starting shift unlocks WinchController")
	assert_almost_eq(main.shift_director.shift_clock_hours, 8.0, 0.01)

	# Real-time 1x pager gating: without side_hoist/rescue AI, pager stays gated at 120.0 s.
	var rescue_ctrl := main.shift_director.get_rescue_controller()
	assert_false(rescue_ctrl.has_active_interrupt())
	main.shift_director.step_shift(10.0, main.heli.get_telemetry())
	assert_almost_eq(rescue_ctrl._cooldown_remaining_s, 120.0, 0.5)
	main.shift_director.step_shift(200.0, main.heli.get_telemetry())
	assert_false(rescue_ctrl.has_active_interrupt(), "Pager must stay gated without rescue cap")

	# Night 24h emergency scramble gated until rescue-capable, then ticks 1x & arms 1.5x bonus.
	var gated_scramble := M5OpsCoordinator.start_night_emergency_scramble(main.m4_bridge, main, 21.75)
	assert_false(bool(gated_scramble.get("ok", true)))
	main.fleet_manager.purchase_aircraft("h125", main.economy.balance_chf)
	main.fleet_manager.set_assigned_rig("h125", ShiftContractBoard.RIG_SIDE_HOIST)
	main.m4_bridge.ai_routes["h125"] = "rescue_standby"
	main.shift_director.side_hoist_owned = true
	main.shift_director.step_shift(10.0, main.heli.get_telemetry())
	assert_almost_eq(rescue_ctrl._cooldown_remaining_s, 110.0, 0.5)
	var scramble := M5OpsCoordinator.start_night_emergency_scramble(main.m4_bridge, main, 21.75)
	assert_true(bool(scramble.get("ok", false)))
	assert_true(main.heli.searchlight_enabled, "Night scramble must arm helicopter searchlight")
	assert_almost_eq(float(scramble.get("night_hazard_bonus_mult", 1.0)), 1.5, 0.01)


func test_cross_slice_avionics_heading_nav_map_vip_medevac_and_hoist_cam() -> void:
	var main := MAIN_SCENE.instantiate() as AirZermattMain
	main.career_save_path = TEMP_SAVE_PATH
	main.verify_manifest_hashes = false
	add_child_autofree(main)
	await get_tree().process_frame

	# Nav lights toned down + white tail stinger bulb present.
	var stbd_light := main.heli.get_node_or_null("NavLightStarboard") as OmniLight3D
	assert_not_null(stbd_light)
	assert_lte(stbd_light.omni_range, 1.51)
	assert_lte(stbd_light.light_energy, 0.19)
	assert_not_null(main.heli.get_node_or_null("NavBulbTail"))

	# True heading & GTN 750Xi strict DTO + Kneeboard Nav Map pin wiring.
	main.heli.global_transform = Transform3D(Basis.IDENTITY, main.heli.global_position)
	var tel := main.heli.get_telemetry()
	assert_almost_eq(float(tel.get("heading_deg", -1.0)), 0.0, 0.5)
	var gtn := main.instruments.get_gtn_canvas()
	assert_not_null(gtn)
	main.instruments.clear_active_target()
	main.instruments.update_telemetry(tel)
	assert_false(gtn.has_active_target, "DTO ► must remain hidden without active target")

	var pin_pos := Vector3(1372.0, 1620.0, -3200.0)
	main.kneeboard.map_pin_requested.emit(pin_pos, "TestPin")
	main._sync_instruments_target()
	main.instruments.update_telemetry(tel)
	assert_true(gtn.has_active_target, "Kneeboard Nav Map pin must activate GTN DTO ►")
	assert_true(main.flight_hud.is_navigation_target_active())

	# Side hoist docking & Diorama camera clearance.
	main.heli.set_pad_parked(false)
	main.winch_controller.set_input_locked(false)
	main.winch_controller.dispatch_job(ProvingJobs.JobType.SIDE_HOIST_RESCUE)
	var rig := main.winch_controller.active_rig
	assert_not_null(rig)
	assert_true(rig.is_hoist_docked, "Side hoist dispatch on pad must start stowed & docked")
	assert_lte(rig.get_cable_length_m(), WinchRig.HOIST_DOCK_MAX_LEN_M)

	main.camera_rig.set_mode(CameraRig.Mode.DIORAMA)
	main.camera_rig._process(0.05)
	var cam_pos := main.camera_rig.camera.global_position
	var ground_y := (
		main.stylized_world.sample_height_at_pos(cam_pos)
		if main.active_world_name == AirZermattMain.WORLD_STYLIZED and main.stylized_world != null
		else ProvingGroundBuilder.sample_height_at(cam_pos.x, cam_pos.z)
	)
	assert_gte(cam_pos.y, ground_y + 1.5)

	# VIP Thrill vs Hospital Medevac HUD metric sync.
	main.winch_controller.dispatch_job(ProvingJobs.JobType.VIP_SIGHTSEEING)
	main.winch_controller.mission_spawner.jobs.update_job(1.0, {
		"heli_pos": main.heli.global_position + Vector3(0.0, 40.0, -50.0),
		"heli_vel": Vector3(22.0, 0.0, 0.0),
		"agl_m": 40.0,
		"g_load": 1.35,
		"bank_angle_deg": 30.0,
		"bank_rate_deg_s": 25.0,
	})
	main._process(0.016)
	var metric_lbl := main.flight_hud.get_passenger_metric_label()
	assert_not_null(metric_lbl)
	assert_true(metric_lbl.text.begins_with("VIP THRILL:"))

	# Fleet climb hierarchy & rig/payload mass accounting.
	var lama_spec := load("res://data/helicopters/lama.tres") as HeliSpec
	var h125_spec := load("res://data/helicopters/h125.tres") as HeliSpec
	var h130_spec := load("res://data/helicopters/h130.tres") as HeliSpec
	var b429_spec := load("res://data/helicopters/bell429.tres") as HeliSpec
	assert_gt(b429_spec.sea_level_max_roc_mps, h125_spec.sea_level_max_roc_mps)
	assert_gt(h125_spec.sea_level_max_roc_mps, h130_spec.sea_level_max_roc_mps)
	assert_gt(h130_spec.sea_level_max_roc_mps, lama_spec.sea_level_max_roc_mps)
	main.heli.set_rig_mass_kg(95.0)
	main.heli.set_cabin_payload_mass_kg(160.0)
	assert_gt(main.heli.mass, h125_spec.mass_empty_kg + 250.0)


func test_cross_slice_winter_taesch_frozen_water_pistes_and_real_manifest() -> void:
	# SeasonController Täsch 900 m snowline & terrain/water shader requirements.
	var sc := SeasonController.new()
	add_child_autofree(sc)
	sc.set_season(SeasonController.SEASON_DEEP_WINTER)
	assert_almost_eq(sc.snowline_elevation_m, 900.0, 0.1)
	assert_true(sc.is_snow_surface_at(Vector3(3000.0, 1424.0, -5800.0)), "Täsch must be snowy")

	var terrain_shader := ResourceLoader.load(
		"res://shaders/zermatt_terrain.gdshader"
	) as Shader
	assert_false(
		"!(v_mat_kind >= 1.5 && v_mat_kind < 2.5)" in terrain_shader.code,
		"Green riverbank winter exclusion must be removed",
	)
	var water_shader := ResourceLoader.load("res://shaders/alpine_water.gdshader") as Shader
	assert_true("snowline_elevation_m" in water_shader.code)
	assert_true("winter_amount" in water_shader.code)

	# DayNightController PeakBounceLight + Sky warmup + time pause.
	var dnc := DayNightController.new()
	add_child_autofree(dnc)
	dnc.set_time_of_day_hours(8.0)
	assert_not_null(dnc.peak_bounce_light)
	assert_gt(dnc.peak_bounce_light.light_energy, 0.25)
	dnc.set_time_paused(true)
	assert_false(dnc.time_passing)

	if not FileAccess.file_exists(REAL_MANIFEST_PATH):
		return

	var loader := StylizedWorldLoader.new()
	add_child_autofree(loader)
	assert_true(loader.load_world(REAL_MANIFEST_PATH, false))
	var dnc_world := loader.setup_rtx_day_night()
	sc.apply_to_world(loader, null)
	assert_almost_eq(
		float(loader.get_water_material().get_shader_parameter("snowline_elevation_m")),
		900.0,
		0.1,
	)
	assert_almost_eq(
		float(loader.get_water_material().get_shader_parameter("winter_amount")),
		1.0,
		0.01,
	)
	assert_not_null(dnc_world.peak_bounce_light)

	# Verify updated real manifest attribution, ski pistes, and corrected 4-class aerialways.
	var raw_json := FileAccess.get_file_as_string(REAL_MANIFEST_PATH)
	var parsed: Variant = JSON.parse_string(raw_json)
	assert_true(parsed is Dictionary)
	var m: Dictionary = parsed
	var attr := str(m.get("attribution", ""))
	assert_true("© swisstopo" in attr)
	assert_true("© OpenStreetMap contributors" in attr)

	var pistes: Dictionary = m.get("pistes", {})
	assert_gt((pistes.get("chunks", []) as Array).size(), 0)
	assert_gt((pistes.get("map_polylines", []) as Array).size(), 0)
	assert_gt(int((m.get("piste_markers", {}) as Dictionary).get("count", 0)), 0)

	var transit: Dictionary = m.get("transit", {})
	assert_eq((transit.get("rail_routes", []) as Array).size(), 6)
	assert_eq((transit.get("pendelbahn_routes", []) as Array).size(), 7)
	assert_eq((transit.get("tricable_3s_routes", []) as Array).size(), 2)
	assert_eq((transit.get("gondola_routes", []) as Array).size(), 7)
	assert_eq((transit.get("chairlift_routes", []) as Array).size(), 9)
	for group_key in ["pendelbahn_routes", "tricable_3s_routes", "gondola_routes", "chairlift_routes"]:
		for r: Dictionary in (transit.get(group_key, []) as Array):
			assert_false("Zmutt" in str(r.get("name", "")), "Zermatt-Zmutt utility lift excluded")


func test_velocity_lock_idempotency_steam_fallback_and_tutorial_prompt() -> void:
	# 1. Tutorial step 0 teaches Shift / Right Trigger (not W).
	var step0_text := str(CareerTutorialDirector.FLIGHT_COACHING_STEPS[0].get("text", ""))
	assert_true("Shift / Right Trigger" in step0_text)
	assert_false("W / Right Trigger" in step0_text)

	# 2. SteamControllerMapper ignores keyboards and gaming speakers.
	assert_true(SteamControllerMapper.is_ignored_device_name("Logitech USB Keyboard"))
	assert_true(SteamControllerMapper.is_ignored_device_name("Razer Gaming Speaker"))
	assert_true(SteamControllerMapper.is_ignored_device_name("USB Audio Speaker"))
	assert_false(SteamControllerMapper.is_ignored_device_name("Wireless Steam Controller"))

	# 3. ETL constants tuned without altering HeliSpec sea_level_max_thrust_n.
	assert_almost_eq(Aerodynamics.ETL_START_KMH, 16.0, 0.01)
	assert_almost_eq(Aerodynamics.ETL_MAX_BOOST, 0.20, 0.001)

	# 4. HeliBody.set_pad_parked(false) is idempotent and does not wipe velocity.
	var heli_scene := ResourceLoader.load("res://scenes/helicopters/h125.tscn") as PackedScene
	var heli := heli_scene.instantiate() as HeliBody
	heli.read_player_input = false
	add_child_autofree(heli)
	await get_tree().physics_frame

	heli.set_pad_parked(true)
	assert_true(heli.pad_parked)
	assert_true(heli.freeze)
	heli.set_pad_parked(false)
	assert_false(heli.pad_parked)
	assert_false(heli.freeze)

	heli.linear_velocity = Vector3(12.0, 4.5, -18.0)
	heli.angular_velocity = Vector3(0.1, 0.3, -0.05)
	heli.set_pad_parked(false)
	assert_almost_eq(heli.linear_velocity.y, 4.5, 0.001, "Repeated unpark must not wipe vy")
	assert_almost_eq(heli.linear_velocity.z, -18.0, 0.001, "Repeated unpark must not wipe vz")
	assert_almost_eq(heli.angular_velocity.y, 0.3, 0.001, "Repeated unpark must not wipe angvel")

	# 5. Axis 5/4 custom overrides still allow standard trigger fallback; button overrides disable it.
	ControllerSettings.reset_to_defaults(TEST_CONTROLLER_CFG_PATH)
	var rt_ev := InputEventJoypadMotion.new()
	rt_ev.axis = JOY_AXIS_TRIGGER_RIGHT
	rt_ev.axis_value = 1.0
	var lt_ev := InputEventJoypadMotion.new()
	lt_ev.axis = JOY_AXIS_TRIGGER_LEFT
	lt_ev.axis_value = 1.0
	ControllerSettings.set_action_joypad_event("collective_up", rt_ev, false)
	ControllerSettings.set_action_joypad_event("collective_down", lt_ev, false)
	assert_true(
		SteamControllerMapper.is_action_unmapped_or_axis(
			"collective_up", JOY_AXIS_TRIGGER_RIGHT
		)
	)
	assert_true(
		SteamControllerMapper.is_action_unmapped_or_axis(
			"collective_down", JOY_AXIS_TRIGGER_LEFT
		)
	)

	var btn_ev := InputEventJoypadButton.new()
	btn_ev.button_index = JOY_BUTTON_A
	btn_ev.pressed = true
	ControllerSettings.set_action_joypad_event("collective_up", btn_ev, false)
	assert_false(
		SteamControllerMapper.is_action_unmapped_or_axis(
			"collective_up", JOY_AXIS_TRIGGER_RIGHT
		)
	)


func test_live_input_playtest_career_shift_and_free_flight_takeoff_and_maneuvers() -> void:
	var main := MAIN_SCENE.instantiate() as AirZermattMain
	main.career_save_path = TEMP_SAVE_PATH
	main.verify_manifest_hashes = false
	main.force_interactive = true
	add_child_autofree(main)
	await get_tree().process_frame

	# Start New Career and launch 08:00 shift in loaded Lama.
	main.title_overlay.new_career_requested.emit()
	await get_tree().process_frame
	assert_true(
		main.start_live_shift_from_config({
			"aircraft_id": "lama",
			"rig_id": "belly_hook",
			"fuel_fraction": 0.65,
		})
	)
	assert_false(main.heli.pad_parked)

	# 1. Collective up (Shift) lifts off and climbs cleanly while _process syncs modal locks.
	Input.action_press("collective_up")
	for _i in range(200):
		await get_tree().physics_frame
	assert_gt(main.heli.agl_m, 12.0, "Career Lama must take off and climb under live input")
	assert_gt(main.heli.vario_mps, 3.0, "Career Lama must hold positive climb rate")

	# 2. Forward cyclic accelerates smoothly through ETL without sinking.
	Input.action_release("collective_up")
	Input.action_press("cyclic_forward")
	for _i in range(180):
		await get_tree().physics_frame
	assert_gt(main.heli.airspeed_kmh, 50.0, "Forward cyclic must accelerate loaded Lama")
	assert_gt(main.heli.agl_m, 10.0, "Loaded Lama must stay airborne through ETL")
	assert_false(main.heli.is_crashed)

	# 3. Right yaw pedal turns aircraft heading.
	var heading_before := float(main.heli.get_telemetry().get("heading_deg", 0.0))
	Input.action_press("yaw_right")
	for _i in range(60):
		await get_tree().physics_frame
	var heading_after := float(main.heli.get_telemetry().get("heading_deg", 0.0))
	var heading_delta := absf(wrapf(heading_after - heading_before, -180.0, 180.0))
	assert_gt(heading_delta, 20.0, "yaw_right must rotate heading noticeably")

	# 4. Releasing collective/cyclic engages auto-hover damping (or hover_toggle if present).
	Input.action_release("yaw_right")
	Input.action_release("cyclic_forward")
	if InputMap.has_action("hover_toggle"):
		Input.action_press("hover_toggle")
		await get_tree().physics_frame
		Input.action_release("hover_toggle")
	for _i in range(75):
		await get_tree().physics_frame
	assert_lt(absf(main.heli.vario_mps), 2.5, "Auto-hover must arrest vertical speed")
	assert_gt(main.heli.agl_m, 8.0, "Auto-hover must hold aircraft clear of ground")
	assert_false(main.heli.is_crashed)

	# 5. Switch to Free Flight H125 and verify live-input takeoff & forward flight.
	main.title_overlay.quick_free_flight_requested.emit(
		"h125", SeasonController.SEASON_SUMMER_AUTUMN
	)
	await get_tree().process_frame
	assert_eq(main.heli.spec.id, "h125")
	assert_false(main.heli.pad_parked)

	Input.action_press("collective_up")
	for _i in range(170):
		await get_tree().physics_frame
	assert_gt(main.heli.agl_m, 12.0, "Free-Flight H125 must climb smoothly")
	assert_gt(main.heli.vario_mps, 5.0)

	Input.action_release("collective_up")
	Input.action_press("cyclic_forward")
	for _i in range(220):
		await get_tree().physics_frame
	assert_gt(main.heli.airspeed_kmh, 65.0, "Free-Flight H125 must accelerate forward")
	assert_false(main.heli.is_crashed)
	_release_test_inputs()
