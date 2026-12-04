extends GutTest
## End-to-end M4 integration tests on AirZermattMain (scenes/main.tscn).

const TEST_CTRL_CFG := "user://test_m4_ctrl_remap.cfg"


func before_each() -> void:
	ControllerSettings.reset_to_defaults(TEST_CTRL_CFG)


func after_each() -> void:
	ControllerSettings.reset_to_defaults(TEST_CTRL_CFG)
	if FileAccess.file_exists(TEST_CTRL_CFG):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(TEST_CTRL_CFG))


func test_m4_end_to_end_hq_shift_ai_pad_rescue_crash_ledger_and_controller() -> void:
	var main_scene := ResourceLoader.load("res://scenes/main.tscn") as PackedScene
	var main := main_scene.instantiate() as AirZermattMain
	add_child_autofree(main)
	await get_tree().process_frame

	main.heli.read_player_input = false
	main.heli.freeze = true
	main.pause_menu.controller_settings_path = TEST_CTRL_CFG

	# 1. Boot compatibility & entry points (FREE_FLIGHT ready, PauseMenu + Kneeboard M4 wired).
	assert_not_null(main.economy)
	assert_not_null(main.fleet_manager)
	assert_not_null(main.staff_roster)
	assert_not_null(main.shift_director)
	assert_not_null(main.ai_fleet)
	assert_not_null(main.hq_overlay)
	assert_eq(main.shift_director.phase, ShiftDirector.Phase.FREE_FLIGHT)
	assert_false(main.hq_overlay.is_open())

	var kb_m4 := main.kneeboard.get_m4_extension()
	assert_not_null(kb_m4)
	var controls_lbl := main.kneeboard.find_child("ControlsHelpLabel", true, false) as Label
	assert_not_null(controls_lbl)
	assert_true("Auto-Hover" in controls_lbl.text)
	assert_true("Esc/Start Pause" in controls_lbl.text)

	# PauseMenu -> "HQ Operations / Fleet & Shift..." opens Morning HQ Prep.
	main.pause_menu.set_paused(true)
	var hq_pause_btn := main.pause_menu.get_hq_operations_button()
	assert_not_null(hq_pause_btn)
	assert_eq(hq_pause_btn.text, "HQ Operations / Fleet & Shift...")
	hq_pause_btn.pressed.emit()
	assert_false(main.pause_menu.is_paused)
	assert_true(main.hq_overlay.is_open())
	assert_eq(main.hq_overlay.get_current_view(), "morning_prep")

	# 2. Morning HQ Prep: select lama, purchase & switch to h125, hire crew, assign AI route.
	var lama_sel := main.hq_overlay.find_child("FleetSelect_lama", true, false) as Button
	lama_sel.pressed.emit()
	assert_eq(main.heli.spec.id, "lama")

	main.economy.record_contract_revenue(45000, "construction", 10.0)
	main.open_morning_hq_prep()
	var buy_h125 := main.hq_overlay.find_child("FleetBuy_h125", true, false) as Button
	buy_h125.pressed.emit()
	assert_true(main.fleet_manager.is_owned("h125"))

	var sel_h125 := main.hq_overlay.find_child("FleetSelect_h125", true, false) as Button
	sel_h125.pressed.emit()
	assert_eq(main.heli.spec.id, "h125")
	assert_eq(main.fleet_manager.active_aircraft_id, "h125")

	var hire_pilot := main.hq_overlay.find_child("HireButton_pilot", true, false) as Button
	var hire_mech := main.hq_overlay.find_child("HireButton_mechanic", true, false) as Button
	hire_pilot.pressed.emit()
	hire_mech.pressed.emit()
	assert_eq(main.staff_roster.get_staff_by_role("pilot").size(), 1)
	assert_eq(main.staff_roster.get_staff_by_role("mechanic").size(), 1)

	var ai_lama_btn := main.hq_overlay.find_child("AiRouteButton_lama", true, false) as Button
	ai_lama_btn.pressed.emit()
	var rig_hook_btn := main.hq_overlay.find_child("RigButton_belly_hook", true, false) as Button
	rig_hook_btn.pressed.emit()

	# 3. Start LIVE_SHIFT -> AI fleet splines active.
	var start_btn := main.hq_overlay.find_child("StartShiftButton", true, false) as Button
	start_btn.pressed.emit()
	assert_false(main.hq_overlay.is_open())
	assert_eq(main.shift_director.phase, ShiftDirector.Phase.LIVE_SHIFT)
	assert_true(main.shift_director.has_active_contract())

	var active_ai := main.ai_fleet.get_active_sortie_ids()
	assert_eq(active_ai.size(), 1)
	var ai_info := main.ai_fleet.get_sortie_info(active_ai[0])
	assert_eq(ai_info["aircraft_id"], "lama")
	var ai_node := ai_info["node"] as Node3D
	var ai_pos_before := ai_node.position
	main.ai_fleet.step_simulation(0.8)
	assert_ne(ai_node.position, ai_pos_before)

	# 4. Complete active contract -> payout & reputation increase.
	var bal_before_job := main.economy.balance_chf
	var jobs := main.winch_controller.mission_spawner.jobs
	assert_eq(jobs.status, ProvingJobs.JobStatus.ACTIVE)
	jobs.call("_complete_job", "M4 integration contract complete")
	assert_gt(main.economy.balance_chf, bal_before_job)
	assert_eq(int(main.shift_director.get_shift_ledger()["contracts_completed"]), 1)

	# 5. Live landed pad refuel & rig swap via KneeboardM4Extension.
	var pad_pos := main.shift_director._heliport_pos
	main.heli.global_position = pad_pos + Vector3(0.0, 0.2, 0.0)
	main.heli.linear_velocity = Vector3.ZERO
	main.heli.agl_m = 0.1
	main.heli.fuel_kg = 120.0
	main._process(0.016)
	assert_true(main.shift_director.pad_service_available)
	assert_true(kb_m4.is_pad_service_visible())

	var bal_before_fuel := main.economy.balance_chf
	var refuel_btn := kb_m4.find_child("PadRefuelButton", true, false) as Button
	refuel_btn.pressed.emit()
	assert_almost_eq(main.heli.fuel_kg, main.heli.spec.fuel_capacity_kg, 0.5)
	assert_lt(main.economy.balance_chf, bal_before_fuel)

	var rig_hoist_btn := kb_m4.find_child("PadRigButton_side_hoist", true, false) as Button
	rig_hoist_btn.pressed.emit()
	assert_eq(main.shift_director.active_rig_id, "side_hoist")
	assert_eq(main.winch_controller.active_rig, main.winch_controller.hoist_rig)

	# 6. Rescue Pager: Divert self + AI Scramble.
	var irq := main.rescue_interrupt_controller.trigger_interrupt({}, 60.0, 40.0)
	assert_false(irq.is_empty())
	assert_true(kb_m4.is_rescue_pager_visible())
	assert_not_null(main.rescue_interrupt_controller.get_active_beacon())

	var divert_btn := kb_m4.find_child("RescueDivertButton", true, false) as Button
	divert_btn.pressed.emit()
	assert_false(kb_m4.is_rescue_pager_visible())
	assert_true(bool(main.shift_director.get_active_contract().get("is_emergency_divert", false)))
	jobs.call("_complete_job", "M4 emergency rescue complete")

	# Put pilot/aircraft into rescue_standby and trigger second pager -> AI Scramble.
	main.m4_bridge._on_hq_ai_route_assigned("lama", "rescue_standby")
	main.rescue_interrupt_controller.trigger_interrupt({}, 60.0, 40.0)
	var bal_before_ai_rescue := main.economy.balance_chf
	var ai_btn := kb_m4.find_child("RescueDispatchAiButton", true, false) as Button
	ai_btn.pressed.emit()
	assert_gt(main.economy.balance_chf, bal_before_ai_rescue)
	assert_false(kb_m4.is_rescue_pager_visible())
	var has_rescue_sortie := false
	for sid in main.ai_fleet.get_active_sortie_ids():
		if String(main.ai_fleet.get_sortie_info(sid).get("route_kind", "")) == "rescue":
			has_rescue_sortie = true
	assert_true(has_rescue_sortie, "AI rescue scramble must spawn 3D rescue sortie")

	# 7. LIVE_SHIFT crash grounding vs Evening Ledger & Workshop tick-down.
	main.heli.trigger_crash("M4 h125 crash grounding test")
	assert_false(main.fleet_manager.is_airworthy("h125"))
	assert_gt(int(main.fleet_manager.get_aircraft("h125")["grounded_days_remaining"]), 0)
	assert_eq(main.fleet_manager.active_aircraft_id, "lama", "Must recover to airworthy lama")

	# Crash last remaining airworthy ship (lama) -> triggers Evening Ledger automatically.
	main.heli.trigger_crash("M4 lama final crash test")
	assert_false(main.fleet_manager.is_airworthy("lama"))
	assert_eq(main.shift_director.phase, ShiftDirector.Phase.EVENING_LEDGER)
	assert_true(main.hq_overlay.is_open())
	assert_eq(main.hq_overlay.get_current_view(), "evening_ledger")

	var h125_ship_d1 := main.fleet_manager.get_aircraft("h125")
	var h125_days_day1 := int(h125_ship_d1["grounded_days_remaining"])
	assert_gt(h125_days_day1, 0)
	var adv_btn := main.hq_overlay.find_child("AdvanceDayButton", true, false) as Button
	adv_btn.pressed.emit()
	assert_eq(main.hq_overlay.get_current_view(), "morning_prep")
	assert_eq(main.economy.day_index, 2)

	# Tick remaining repair days until h125 returns to service.
	var guard := 0
	while not main.fleet_manager.is_airworthy("h125") and guard < 6:
		main.economy.settle_evening_ledger(main.fleet_manager, main.staff_roster)
		guard += 1
	assert_true(main.fleet_manager.is_airworthy("h125"))
	assert_eq(int(main.fleet_manager.get_aircraft("h125")["grounded_days_remaining"]), 0)

	# 8. FREE_FLIGHT zero-penalty crash & reset.
	var free_btn := main.hq_overlay.find_child("FreeFlightButton", true, false) as Button
	free_btn.pressed.emit()
	assert_false(main.hq_overlay.is_open())
	assert_eq(main.shift_director.phase, ShiftDirector.Phase.FREE_FLIGHT)
	var bal_free := main.economy.balance_chf
	main.heli.reset_to_pad()
	main.heli.trigger_crash("Free flight zero-penalty crash")
	assert_eq(main.economy.balance_chf, bal_free)
	assert_true(main.fleet_manager.is_airworthy("h125"))
	main.heli.reset_to_pad()
	assert_false(main.heli.is_crashed)

	# 9. ControllerSettingsPanel still works cleanly inside PauseMenu.
	main.pause_menu.set_paused(true)
	var ctrl_btn := main.pause_menu.find_child("ControllerSettingsButton", true, false) as Button
	assert_not_null(ctrl_btn)
	ctrl_btn.pressed.emit()
	assert_true(main.pause_menu.is_controller_settings_open())
	var back_btn := main.pause_menu.find_child("ControllerBackButton", true, false) as Button
	back_btn.pressed.emit()
	assert_false(main.pause_menu.is_controller_settings_open())
	main.pause_menu.set_paused(false)
	await get_tree().process_frame
	await get_tree().process_frame
