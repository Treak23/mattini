extends GutTest
## Full end-to-end M5 integration test on AirZermattMain (scenes/main.tscn).

const TEST_CAREER_PATH := "user://test_m5_full_career.json"
const TEST_CTRL_PATH := "user://test_m5_full_ctrl.cfg"


func before_each() -> void:
	_cleanup_test_files()
	ControllerSettings.reset_to_defaults(TEST_CTRL_PATH)


func after_each() -> void:
	_cleanup_test_files()
	ControllerSettings.reset_to_defaults(TEST_CTRL_PATH)


func _cleanup_test_files() -> void:
	for p in [TEST_CAREER_PATH, TEST_CTRL_PATH]:
		if FileAccess.file_exists(p):
			DirAccess.remove_absolute(ProjectSettings.globalize_path(p))


func test_m5_headless_bypass_preserves_free_flight_boot() -> void:
	var main_scene := ResourceLoader.load("res://scenes/main.tscn") as PackedScene
	var main := main_scene.instantiate() as AirZermattMain
	main.career_save_path = TEST_CAREER_PATH
	add_child_autofree(main)
	await get_tree().process_frame

	assert_not_null(main.title_overlay)
	assert_false(main.title_overlay.is_open(), "TitleStartOverlay must auto-bypass in headless/GUT")
	assert_false(main.camera_rig.is_stage_override_active())
	assert_eq(main.shift_director.phase, ShiftDirector.Phase.FREE_FLIGHT)
	assert_not_null(main.heliport_ops_stage)
	assert_not_null(main.vhf_radio)
	assert_not_null(main.radio_audio_synth)
	assert_not_null(main.season_controller)
	assert_not_null(main.rotor_wash_vfx)
	assert_not_null(main.site_approach_beacon)


func test_m5_end_to_end_title_stage_winter_radio_vfx_photo_and_career_save() -> void:
	var main_scene := ResourceLoader.load("res://scenes/main.tscn") as PackedScene
	var main := main_scene.instantiate() as AirZermattMain
	main.career_save_path = TEST_CAREER_PATH
	main.force_interactive = true
	add_child_autofree(main)
	await get_tree().process_frame
	main.heli.read_player_input = false
	main.heli.freeze = true
	main.pause_menu.controller_settings_path = TEST_CTRL_PATH

	# 1. Interactive TitleStartOverlay over live HeliportOpsStage "title" vista.
	assert_true(main.title_overlay.is_open())
	assert_true(main.camera_rig.is_stage_override_active())
	var title_cam := main.heliport_ops_stage.get_stage_camera_transform("title")
	assert_true(
		main.camera_rig.camera.global_position.distance_to(
			(title_cam["transform"] as Transform3D).origin
		) < 35.0
	)
	var cont_btn := main.title_overlay.find_child("ContinueCareerButton", true, false) as Button
	assert_true(cont_btn.disabled)

	# Settings button opens PauseMenu; Return to Start Screen returns cleanly.
	var settings_btn := main.title_overlay.find_child("TitleSettingsButton", true, false) as Button
	settings_btn.pressed.emit()
	assert_true(main.pause_menu.is_open())
	var main_menu_btn := main.pause_menu.find_child("MainMenuButton", true, false) as Button
	main_menu_btn.pressed.emit()
	assert_false(main.pause_menu.is_open())
	assert_true(main.title_overlay.is_open())
	assert_true(main.camera_rig.is_stage_override_active())

	# Quick Free Flight switches airframe + season and releases stage camera.
	var bell_btn := main.title_overlay.find_child("QuickAircraft_bell429", true, false) as Button
	var winter_q_btn := main.title_overlay.find_child(
		"QuickSeason_deep_winter", true, false
	) as Button
	bell_btn.pressed.emit()
	winter_q_btn.pressed.emit()
	var quick_btn := main.title_overlay.find_child("QuickFreeFlightButton", true, false) as Button
	quick_btn.pressed.emit()
	assert_false(main.title_overlay.is_open())
	assert_false(main.camera_rig.is_stage_override_active())
	assert_eq(main.heli.spec.id, "bell429")
	assert_eq(main.audio_synth.get_aircraft_profile_id(), "bell429")
	assert_eq(main.season_controller.active_season_id, SeasonController.SEASON_DEEP_WINTER)

	# Return to Start Screen -> New Career opens Morning HQ Prep with "loadout" vista.
	main.pause_menu.set_paused(true)
	main_menu_btn.pressed.emit()
	assert_true(main.title_overlay.is_open())
	var new_btn := main.title_overlay.find_child("NewCareerButton", true, false) as Button
	new_btn.pressed.emit()
	assert_false(main.title_overlay.is_open())
	assert_true(main.hq_overlay.is_open())
	assert_eq(main.hq_overlay.get_current_view(), "morning_prep")
	assert_eq(main.heli.spec.id, "lama")
	assert_true(main.camera_rig.is_stage_override_active())

	# 2. HeliportOpsStage parked fleet (apron vs workshop) + Rush Repair + HQ Tab Camera Glides.
	main.economy.record_contract_revenue(80000, "construction", 10.0)
	main.open_morning_hq_prep()
	var buy_h125 := main.hq_overlay.find_child("FleetBuy_h125", true, false) as Button
	buy_h125.pressed.emit()
	assert_true(main.fleet_manager.is_owned("h125"))

	var sel_h125 := main.hq_overlay.find_child("FleetSelect_h125", true, false) as Button
	sel_h125.pressed.emit()
	assert_eq(main.heli.spec.id, "h125")
	assert_eq(main.audio_synth.get_aircraft_profile_id(), "h125")

	# Ground lama and reopen Morning HQ Prep -> parked lama moves to workshop slot.
	main.economy.apply_flight_damage("lama", {
		"crashed": true,
		"rotor_struck": false,
		"skids_integrity": 20.0,
		"airframe_integrity": 10.0,
		"rotor_integrity": 80.0,
		"wear_hours": 2.0,
	})
	assert_false(main.fleet_manager.is_airworthy("lama"))
	main.open_morning_hq_prep()
	var parked_lama := main.heliport_ops_stage.get_parked_ship_node("lama")
	assert_not_null(parked_lama)
	assert_eq(parked_lama.get_meta("parked_zone"), "workshop")

	# Rush Repair restores airworthiness and moves parked lama back to apron.
	var hangar_tab_btn := main.hq_overlay.find_child("HangarTabButton", true, false) as Button
	hangar_tab_btn.pressed.emit()
	var rush_lama := main.hq_overlay.find_child("RushRepair_lama", true, false) as Button
	assert_true(rush_lama.visible)
	rush_lama.pressed.emit()
	assert_true(main.fleet_manager.is_airworthy("lama"))
	var repaired_lama := main.heliport_ops_stage.get_parked_ship_node("lama")
	assert_not_null(repaired_lama)
	assert_eq(repaired_lama.get_meta("parked_zone"), "apron")

	# Tab glides across loadout -> contracts -> hangar.
	for tab_id in ["loadout", "contracts", "hangar"]:
		main.hq_overlay.set_active_tab(tab_id)
		var expected_cam := main.heliport_ops_stage.get_stage_camera_transform(tab_id)
		var expected_xf := expected_cam["transform"] as Transform3D
		for _i in range(25):
			main.camera_rig._process(0.05)
		assert_lt(
			main.camera_rig.camera.global_position.distance_to(expected_xf.origin),
			2.5,
			"Stage camera must glide to tab %s" % tab_id,
		)

	# 3. SeasonController Deep Winter snowline + winter contracts + ski_basket rig + Start Shift.
	main.hq_overlay.set_active_tab("loadout")
	var winter_btn := main.hq_overlay.find_child("SeasonButton_deep_winter", true, false) as Button
	winter_btn.pressed.emit()
	assert_eq(main.season_controller.active_season_id, SeasonController.SEASON_DEEP_WINTER)
	assert_almost_eq(main.season_controller.snowline_elevation_m, 1520.0, 0.1)
	assert_eq(main.pause_menu.season_id, "winter")

	var contracts := main.shift_contract_board.get_contracts()
	var ski_cid := ""
	var av_cid := ""
	for c in contracts:
		if int(c.get("job_type", 0)) == ProvingJobs.JobType.HELI_SKI_DROP:
			ski_cid = String(c["contract_id"])
		elif int(c.get("job_type", 0)) == ProvingJobs.JobType.AVALANCHE_CONTROL:
			av_cid = String(c["contract_id"])
	assert_ne(ski_cid, "", "Deep Winter manifest must include HELI_SKI_DROP")
	assert_ne(av_cid, "", "Deep Winter manifest must include AVALANCHE_CONTROL")

	main.hq_overlay.set_active_tab("contracts")
	var ski_card_btn := main.hq_overlay.find_child(
		"ContractSelect_%s" % ski_cid, true, false
	) as Button
	assert_not_null(ski_card_btn)
	ski_card_btn.pressed.emit()

	main.hq_overlay.set_active_tab("loadout")
	var ski_rig_btn := main.hq_overlay.find_child("RigButton_ski_basket", true, false) as Button
	ski_rig_btn.pressed.emit()

	var start_shift_btn := main.hq_overlay.find_child("StartShiftButton", true, false) as Button
	start_shift_btn.pressed.emit()
	assert_false(main.hq_overlay.is_open())
	assert_false(main.camera_rig.is_stage_override_active())
	assert_eq(main.shift_director.phase, ShiftDirector.Phase.LIVE_SHIFT)
	assert_almost_eq(main.shift_director.shift_clock_hours, 8.0, 0.05)
	assert_eq(main.shift_director.active_rig_id, "ski_basket")
	assert_eq(main.winch_controller.mission_spawner.jobs.active_job, ProvingJobs.JobType.HELI_SKI_DROP)
	assert_true(main.tutorial_director.is_guide_completed(CareerTutorialDirector.GUIDE_WELCOME_HQ))
	assert_true(main.tutorial_director.is_guide_completed("equip_h125"))
	assert_true(main.tutorial_director.is_guide_completed("equip_ski_basket"))
	assert_almost_eq(
		main.rescue_interrupt_controller.get_cooldown_remaining_s(),
		RescueInterruptController.DEFAULT_INITIAL_GRACE_S,
		0.1
	)
	assert_true(FileAccess.file_exists(TEST_CAREER_PATH), "Shift start must autosave career JSON")

	# 4. VhfRadioComms + RadioAudioSynth + KneeboardTablet tap-toggle + nav pin + caution chimes.
	assert_gt(main.vhf_radio.get_log_entries().size(), 0)
	assert_false(main.kneeboard.is_open())
	main.kneeboard.step_input_state(0.05, true)
	main.kneeboard.step_input_state(0.05, false)
	assert_true(main.kneeboard.is_open(), "Tap must toggle Kneeboard open")
	main.kneeboard.set_active_tab("radio")
	assert_eq(main.vhf_radio.get_unread_count(), 0)
	main.kneeboard.step_input_state(0.05, true)
	main.kneeboard.step_input_state(0.05, false)
	assert_false(main.kneeboard.is_open(), "Second tap must close Kneeboard")

	var pin_target := Vector3(1450.0, 3400.0, -920.0)
	main.vhf_radio.nav_pin_requested.emit(pin_target, "Breithorn Pin")
	main.camera_rig.set_mode(CameraRig.Mode.TAIL_CHASE)
	main._process(0.016)
	assert_true(main.instruments._has_active_target)
	assert_true(main.instruments._active_target_pos.is_equal_approx(pin_target))
	assert_true(main.flight_hud.is_navigation_target_active())
	assert_true("Breithorn Pin" in main.flight_hud.get_nav_target_label().text)

	var pager_before := main.radio_audio_synth.get_play_count("rescue_pager")
	main.rescue_interrupt_controller.trigger_interrupt({}, 60.0, 40.0)
	assert_eq(main.radio_audio_synth.get_play_count("rescue_pager"), pager_before + 1)
	main.decline_rescue_interrupt()

	var hook_before := main.radio_audio_synth.get_play_count("caution_hook_latch")
	main.winch_controller._on_rig_hooked(null, "BellySling")
	assert_eq(main.radio_audio_synth.get_play_count("caution_hook_latch"), hook_before + 1)

	main.audio_synth.reset_warning_state()
	var radar_before := main.radio_audio_synth.get_play_count("caution_radar_alt")
	M5OpsCoordinator.step_cockpit_warnings(
		main, 0.016, {"agl_m": 10.0, "vario_mps": -5.5, "torque_pct": 40.0}
	)
	assert_eq(main.radio_audio_synth.get_play_count("caution_radar_alt"), radar_before + 1)
	var torque_before := main.radio_audio_synth.get_play_count("caution_over_torque")
	M5OpsCoordinator.step_cockpit_warnings(
		main, 0.016, {"agl_m": 120.0, "vario_mps": 0.0, "torque_pct": 105.0}
	)
	assert_eq(main.radio_audio_synth.get_play_count("caution_over_torque"), torque_before + 1)

	# 5. RotorWashVfx snow spindrift + SiteApproachBeacon wind plume + Avalanche Blast Ring.
	main.heli.agl_m = 4.0
	main.heli.collective = 0.65
	main.heli.global_position = main.shift_director._heliport_pos + Vector3(0.0, 4.0, 0.0)
	main._process(0.05)
	main.rotor_wash_vfx.step(0.05)
	assert_true(main.rotor_wash_vfx.is_active())
	assert_true(main.rotor_wash_vfx.is_snow_surface())
	assert_eq(main.rotor_wash_vfx.get_active_color(), RotorWashVfx.SNOW_COLOR)
	assert_true(main.site_approach_beacon.visible)
	assert_gt(main.site_approach_beacon.get_wind_vector().length(), 0.5)

	# Activate Avalanche Control contract and detonate charge -> blast ring + completion autosave.
	main.winch_controller.mission_spawner.jobs.call("_complete_job", "Heli-ski drop complete")
	var av_contract := main.shift_contract_board.get_contract_by_id(av_cid)
	main.shift_director.activate_contract(av_contract)
	assert_eq(
		main.winch_controller.mission_spawner.jobs.active_job,
		ProvingJobs.JobType.AVALANCHE_CONTROL,
	)
	var av_jobs := main.winch_controller.mission_spawner.jobs
	av_jobs.notify_load_hooked()
	av_jobs.stage = "DROP_CHARGE"
	av_jobs.notify_load_unhooked(av_jobs.avalanche_blast_pos)
	assert_not_null(main.winch_controller.mission_spawner.get_last_blast_ring())
	av_jobs.call("_complete_job", "Avalanche control complete")

	# 6. PauseMenu Photo Orbit Mode.
	main.pause_menu.set_paused(true)
	var photo_btn := main.pause_menu.find_child("PhotoModeButton", true, false) as Button
	photo_btn.pressed.emit()
	assert_true(main.pause_menu.is_photo_mode)
	assert_true(main.camera_rig.is_photo_orbit_mode_active())
	main.pause_menu.set_photo_mode(false)
	assert_false(main.camera_rig.is_photo_orbit_mode_active())
	main.pause_menu.set_paused(false)

	# 7. Evening Ledger settlement autosaves -> fresh AirZermattMain Continue Career loads Day 2.
	var bal_before_ledger := main.economy.balance_chf
	main.shift_director.end_shift("test_cutoff")
	assert_eq(main.hq_overlay.get_current_view(), "evening_ledger")
	assert_eq(main.economy.day_index, 2)
	var saved_bal := main.economy.balance_chf
	assert_ne(bal_before_ledger, 0)

	main.queue_free()
	await get_tree().process_frame

	var main2 := main_scene.instantiate() as AirZermattMain
	main2.career_save_path = TEST_CAREER_PATH
	main2.force_interactive = true
	add_child_autofree(main2)
	await get_tree().process_frame

	assert_true(main2.title_overlay.is_open())
	var cont2 := main2.title_overlay.find_child("ContinueCareerButton", true, false) as Button
	assert_false(cont2.disabled, "Saved career must enable ContinueCareerButton")
	var sum2 := main2.title_overlay.find_child("CareerSummaryLabel", true, false) as Label
	assert_true("Day 2" in sum2.text)
	assert_true("2 Aircraft" in sum2.text)

	cont2.pressed.emit()
	assert_false(main2.title_overlay.is_open())
	assert_true(main2.hq_overlay.is_open())
	assert_eq(main2.economy.day_index, 2)
	assert_eq(main2.economy.balance_chf, saved_bal)
	assert_true(main2.fleet_manager.is_owned("h125"))
	assert_eq(main2.heli.spec.id, "h125")
	await get_tree().process_frame
