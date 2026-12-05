extends GutTest
## Headless M6 tests for CareerTutorialDirector, real-time 24h rescue pagers,
## modal input lock orchestration, and VIP Thrill vs Medevac stability scoring.

const TEST_M6_CAREER_PATH := "user://test_m6_career_tutorial.json"


func before_each() -> void:
	_cleanup_career_file()


func after_each() -> void:
	_cleanup_career_file()


func _cleanup_career_file() -> void:
	if FileAccess.file_exists(TEST_M6_CAREER_PATH):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(TEST_M6_CAREER_PATH))


func test_career_tutorial_director_hq_tour_flight_coaching_and_certifications() -> void:
	var tutorial := CareerTutorialDirector.new()
	add_child_autofree(tutorial)
	var board := ShiftContractBoard.new()
	board.generate_daily_manifest(1)

	var callouts: Array[String] = []
	var spotlights: Array[Dictionary] = []
	var explainers: Array[Dictionary] = []
	tutorial.coaching_callout.connect(
		func(text: String, _dur: float, _meta: Dictionary) -> void: callouts.append(text)
	)
	tutorial.hq_spotlight_changed.connect(func(step: Dictionary) -> void: spotlights.append(step))
	tutorial.equipment_explainer_triggered.connect(
		func(card: Dictionary) -> void: explainers.append(card)
	)

	# 1. Day-1 Welcome HQ Tour steps cleanly across Apron -> Contracts -> Start Shift.
	var step0 := tutorial.maybe_start_welcome_hq_tour(1)
	assert_eq(String(step0.get("step_id", "")), "apron_rig")
	assert_eq(callouts.size(), 1)
	tutorial.on_hq_tab_visited("contracts")
	assert_eq(String(tutorial.get_current_hq_tour_step().get("step_id", "")), "contract_board")
	tutorial.on_hq_contract_picked()
	assert_eq(String(tutorial.get_current_hq_tour_step().get("step_id", "")), "launch_shift")
	tutorial.complete_welcome_hq_tour()
	assert_true(tutorial.is_guide_completed(CareerTutorialDirector.GUIDE_WELCOME_HQ))
	assert_true(tutorial.maybe_start_welcome_hq_tour(1).is_empty())

	# 2. Guided first mission progresses across all 5 VHF coaching stages.
	assert_true(tutorial.start_guided_first_mission())
	var jobs := ProvingJobs.new()
	add_child_autofree(jobs)
	jobs.start_job(ProvingJobs.JobType.HUT_SUPPLY)
	assert_eq(tutorial.step_flight_coaching({"agl_m": 2.5}, jobs), 1)
	assert_eq(
		tutorial.step_flight_coaching({
			"agl_m": 12.0,
			"heli_vel": Vector3(12.0, 0.0, 0.0),
			"has_active_target": true,
		}, jobs),
		2
	)
	jobs.stage = "DELIVER_CARGO"
	assert_eq(tutorial.step_flight_coaching({"agl_m": 40.0, "target_distance_m": 200.0}, jobs), 3)
	jobs.stage = "RETURN_TO_BASE"
	assert_eq(tutorial.step_flight_coaching({"agl_m": 20.0}, jobs), 4)
	assert_true(tutorial.is_guide_completed(CareerTutorialDirector.GUIDE_FIRST_MISSION))

	# 3. Equipment explainers cover all 9 hardware/fleet/crew entries and pin risk-free contracts.
	var all_ids := [
		"belly_longline",
		"side_hoist",
		"bambi_bucket",
		"ski_basket",
		"avalanche_mortar",
		"h125",
		"h130",
		"bell429",
		"standby_ai_pilot",
	]
	for equip_id in all_ids:
		var card := tutorial.trigger_equipment_explainer(equip_id, board)
		assert_eq(String(card.get("equip_id", "")), equip_id)
		assert_false(String(card.get("title", "")).is_empty())
		assert_false(String(card.get("controls_hint", "")).is_empty())
		assert_true(card.has("weight_kg"))
		assert_false(String(card.get("technique", "")).is_empty())
		assert_true(tutorial.is_guide_completed("equip_%s" % equip_id))

		var top_contract := board.get_contracts()[0]
		assert_true(bool(top_contract.get("is_certification", false)))
		assert_true(bool(top_contract.get("risk_free", false)))
		assert_eq(String(top_contract.get("contract_id", "")), "cert_%s" % equip_id)

	# Duplicate trigger without force is suppressed; reset_guides clears all progress.
	assert_true(tutorial.trigger_equipment_explainer("side_hoist", board).is_empty())
	var saved_dict := tutorial.to_dict()
	tutorial.reset_guides()
	assert_true(tutorial.completed_guides.is_empty())
	tutorial.from_dict(saved_dict)
	assert_true(tutorial.is_guide_completed("equip_side_hoist"))
	assert_true(tutorial.is_guide_completed(CareerTutorialDirector.GUIDE_WELCOME_HQ))


func test_shift_0800_realtime_1x_pagers_rescue_gating_and_24h_night_scrambles() -> void:
	var director := ShiftDirector.new()
	add_child_autofree(director)
	director.enter_morning_prep(1)
	assert_almost_eq(director.shift_clock_hours, 8.0, 0.001)
	assert_almost_eq(ShiftDirector.SHIFT_START_HOURS, 8.0, 0.001)
	assert_almost_eq(ShiftDirector.SHIFT_END_HOURS, 18.5, 0.001)

	var rc := director.get_rescue_controller()
	assert_almost_eq(RescueInterruptController.DEFAULT_INITIAL_GRACE_S, 120.0, 0.001)
	assert_almost_eq(RescueInterruptController.DEFAULT_COOLDOWN_MIN_S, 180.0, 0.001)
	assert_almost_eq(RescueInterruptController.DEFAULT_COOLDOWN_MAX_S, 300.0, 0.001)
	assert_almost_eq(RescueInterruptController.DEFAULT_RESPONSE_WINDOW_S, 90.0, 0.001)
	assert_almost_eq(rc.get_cooldown_remaining_s(), 120.0, 0.001)

	# 1. With belly_hook and NO standby rescue AI -> rescue_capable is false, no pagers fire.
	var ok_no_rescue := director.start_live_shift({
		"aircraft_id": "lama",
		"rig_id": "belly_hook",
		"side_hoist_owned": false,
		"standby_rescue_crew": false,
		"time_scale": 60.0,
		"airworthy_ship_count": 1,
	})
	assert_true(ok_no_rescue)
	assert_false(director._is_rescue_capable())
	director.step_shift(90.0, {})
	assert_false(rc.has_active_interrupt())
	assert_almost_eq(rc.get_cooldown_remaining_s(), 120.0, 0.001)

	# 2. Equip side_hoist -> rescue_capable becomes true; cooldown uses unscaled 1x real dt!
	var ok_rescue := director.start_live_shift({
		"aircraft_id": "h125",
		"rig_id": "side_hoist",
		"side_hoist_owned": true,
		"time_scale": 60.0,
		"airworthy_ship_count": 1,
	})
	assert_true(ok_rescue)
	assert_true(director._is_rescue_capable())
	director.step_shift(30.0, {})
	assert_false(rc.has_active_interrupt(), "30 real s must NOT bypass 120 s real-time grace")
	assert_almost_eq(rc.get_cooldown_remaining_s(), 90.0, 0.01)

	director.step_shift(91.0, {})
	assert_true(rc.has_active_interrupt(), "121 real s must trigger the first rescue pager")
	var irq := rc.get_active_interrupt()
	assert_almost_eq(float(irq.get("remaining_s", 0.0)), 90.0, 0.01)

	# 3. 24h Night/Dawn Scramble sets clock, searchlight, and 1.5x Night Hazard Bonus CHF.
	var normal_contract := rc.build_night_scramble_contract(25.0, 1.0)
	var night_res := director.start_night_emergency_scramble(21.75, {"airworthy_ship_count": 1})
	assert_true(bool(night_res.get("ok", false)))
	assert_almost_eq(director.shift_clock_hours, 21.75, 0.001)
	assert_true(director.is_night_scramble)
	assert_true(bool(night_res.get("searchlight_enabled", false)))
	var scramble_contract: Dictionary = night_res.get("contract", {})
	assert_true(bool(scramble_contract.get("is_night_scramble", false)))
	assert_almost_eq(float(scramble_contract.get("night_hazard_bonus_mult", 1.0)), 1.5, 0.01)
	assert_gt(
		int(scramble_contract.get("base_payout_chf", 0)),
		int(normal_contract.get("base_payout_chf", 0))
	)

	# Stepping a night scramble past 21:45 must NOT trigger 18:30 shift cutoff.
	director.step_shift(30.0, {})
	assert_eq(director.phase, ShiftDirector.Phase.LIVE_SHIFT)
	assert_gt(director.shift_clock_hours, 21.75)


func test_vip_thrill_vs_heli_ski_and_hospital_medevac_scoring() -> void:
	var spawner := MissionSpawner.new()
	add_child_autofree(spawner)
	spawner.configure_proving_ground_defaults()
	var jobs := spawner.jobs

	# 1. VIP_SIGHTSEEING: starts at 35%, ignores rough G-loads, rewards skim + peak + carving turns.
	spawner.spawn_job(ProvingJobs.JobType.VIP_SIGHTSEEING)
	assert_almost_eq(jobs.vip_thrill_score, 35.0, 0.01)
	var radio_log: Array[String] = []
	jobs.radio_message.connect(func(msg: String) -> void: radio_log.append(msg))

	# High G-load / bank rate does NOT decay comfort_score or vip_thrill_score.
	jobs.update_job(0.5, {
		"heli_pos": jobs.valley_pad_pos + Vector3(0.0, 220.0, 0.0),
		"heli_vel": Vector3(10.0, 0.0, 0.0),
		"agl_m": 220.0,
		"g_load": 2.4,
		"bank_rate_deg_s": 85.0,
	})
	assert_almost_eq(jobs.comfort_score, 100.0, 0.001)
	assert_almost_eq(jobs.vip_thrill_score, 35.0, 0.001)

	# Ridge skim (45 m AGL, 22 m/s) + < 420 m peak proximity + 32 deg bank carving turns -> >= 85%.
	var bank_rad := deg_to_rad(32.0)
	var carving_basis := Basis(Vector3.FORWARD, 0.0) * Basis(Vector3.FORWARD, bank_rad)
	var peak_pos: Vector3 = jobs.vip_viewpoints[0]["pos"]
	for _i in range(10):
		jobs.update_job(0.5, {
			"heli_pos": peak_pos + Vector3(120.0, 0.0, 0.0),
			"heli_vel": Vector3(22.0, 0.0, 0.0),
			"heli_basis": carving_basis,
			"agl_m": 45.0,
		})
	assert_gte(jobs.vip_thrill_score, 85.0)
	var joined_vip := " | ".join(radio_log)
	assert_true("ridge" in joined_vip.to_lower() or "glacier" in joined_vip.to_lower())
	assert_true("woo-hoo" in joined_vip.to_lower())
	assert_almost_eq(jobs.get_vip_tip_multiplier(), 1.25, 0.03)

	# Visit all 3 viewpoints and land -> tip_multiplier ~1.25x & +1.5 Tourism Rep bonus.
	var completed_summaries: Array[Dictionary] = []
	jobs.job_completed.connect(func(_jt: int, s: Dictionary) -> void: completed_summaries.append(s))
	for vp in jobs.vip_viewpoints:
		for _j in range(18):
			jobs.update_job(0.1, {
				"heli_pos": vp["pos"],
				"heli_vel": Vector3(20.0, 0.0, 0.0),
				"agl_m": 45.0,
				"bank_deg": 30.0,
			})
	jobs.update_job(0.1, {
		"heli_pos": jobs.valley_pad_pos,
		"heli_vel": Vector3(0.2, 0.0, 0.0),
		"agl_m": 0.4,
	})
	assert_eq(jobs.status, ProvingJobs.JobStatus.COMPLETED)
	assert_eq(completed_summaries.size(), 1)
	assert_almost_eq(float(completed_summaries[0]["reputation_bonus"]), 1.5, 0.01)
	assert_gt(int(completed_summaries[0]["payout_chf"]), jobs.base_payout_chf)

	# ShiftDirector preserves 1.25x tip_multiplier and +1.5 Tourism Rep bonus.
	var director := ShiftDirector.new()
	add_child_autofree(director)
	director.auto_interrupts_enabled = false
	director.enter_morning_prep(1, [], {"tourism": 25.0, "construction": 25.0, "rescue": 25.0})
	director.start_live_shift({"airworthy_ship_count": 1})
	director.activate_contract({
		"contract_id": "vip_test",
		"job_type": ProvingJobs.JobType.VIP_SIGHTSEEING,
		"base_payout_chf": 2000,
		"reputation_pillar": ShiftContractBoard.PILLAR_TOURISM,
	})
	var shift_out := director.complete_active_contract({
		"payout_multiplier": 1.0,
		"comfort_multiplier": 1.25,
		"grade": "S",
		"reputation_bonus": 1.5,
	})
	assert_eq(int(shift_out["payout_chf"]), 2500)
	assert_almost_eq(float(director.reputations["tourism"]), 31.5, 0.01)

	# 2. HELI_SKI_DROP: zero G-load comfort decay.
	spawner.spawn_job(ProvingJobs.JobType.HELI_SKI_DROP)
	jobs.update_job(1.0, {
		"heli_pos": jobs.valley_pad_pos + Vector3(0.0, 200.0, 0.0),
		"heli_vel": Vector3(18.0, 0.0, 0.0),
		"agl_m": 200.0,
		"g_load": 2.5,
		"bank_rate_deg_s": 80.0,
	})
	assert_almost_eq(jobs.comfort_score, 100.0, 0.001)

	# 3. SIDE_HOIST_RESCUE: deadband <= 0.60 G / 55 deg/s, penalizes > 1.60 G & > 2.2 m/s touchdown.
	completed_summaries.clear()
	spawner.spawn_job(ProvingJobs.JobType.SIDE_HOIST_RESCUE)
	# TRANSIT_TO_RESCUE does NOT penalize comfort even at 1.9 G.
	jobs.update_job(1.0, {
		"heli_pos": jobs.valley_pad_pos + Vector3(0.0, 200.0, 0.0),
		"heli_vel": Vector3(20.0, 0.0, 0.0),
		"g_load": 1.9,
		"bank_rate_deg_s": 70.0,
	})
	assert_almost_eq(jobs.comfort_score, 100.0, 0.001)

	jobs.stage = "TRANSIT_TO_HOSPITAL"
	jobs.patient_boarded = true
	# Inside 0.40..1.60 G and <= 55 deg/s -> zero decay.
	jobs.update_job(1.0, {
		"heli_pos": jobs.valley_pad_pos + Vector3(0.0, 120.0, 0.0),
		"heli_vel": Vector3(16.0, 0.0, 0.0),
		"agl_m": 120.0,
		"g_load": 1.55,
		"bank_rate_deg_s": 50.0,
	})
	assert_almost_eq(jobs.comfort_score, 100.0, 0.001)

	# > 1.60 G jolt + > 2.2 m/s hospital touchdown penalize stability & grade/payout.
	jobs.update_job(1.0, {
		"heli_pos": jobs.valley_pad_pos + Vector3(0.0, 90.0, 0.0),
		"heli_vel": Vector3(16.0, 0.0, 0.0),
		"agl_m": 90.0,
		"g_load": 2.4,
		"bank_rate_deg_s": 85.0,
	})
	assert_lt(jobs.comfort_score, 85.0)
	var before_td := jobs.comfort_score
	jobs.update_job(0.1, {
		"heli_pos": jobs.valley_pad_pos,
		"heli_vel": Vector3(0.3, 0.0, 0.1),
		"agl_m": 0.5,
		"touchdown_speed_mps": 3.4,
		"g_load": 1.0,
		"bank_rate_deg_s": 0.0,
	})
	assert_eq(jobs.status, ProvingJobs.JobStatus.COMPLETED)
	assert_lt(jobs.comfort_score, before_td)
	assert_ne(String(completed_summaries[0]["grade"]), "S")
	assert_lt(int(completed_summaries[0]["payout_chf"]), jobs.base_payout_chf)


func test_modal_locks_pad_reset_passenger_metric_and_tutorial_save_persistence() -> void:
	var main_scene := ResourceLoader.load("res://scenes/main.tscn") as PackedScene
	var main := main_scene.instantiate() as AirZermattMain
	main.career_save_path = TEST_M6_CAREER_PATH
	main.force_interactive = true
	add_child_autofree(main)
	await get_tree().process_frame
	main.heli.read_player_input = false
	main.heli.freeze = true

	assert_not_null(main.tutorial_director)
	assert_true(main.title_overlay.is_open())

	# Title Settings opens PauseMenu cleanly and syncs modal input locks.
	var settings_btn := main.title_overlay.find_child("TitleSettingsButton", true, false) as Button
	settings_btn.pressed.emit()
	assert_true(main.pause_menu.is_open())
	var main_menu_btn := main.pause_menu.find_child("MainMenuButton", true, false) as Button
	main_menu_btn.pressed.emit()
	assert_false(main.pause_menu.is_open())

	# New Career -> Day-1 Welcome HQ Tour fires and equipment explainer saves into career JSON.
	var new_btn := main.title_overlay.find_child("NewCareerButton", true, false) as Button
	new_btn.pressed.emit()
	assert_true(main.hq_overlay.is_open())
	assert_true(main.tutorial_director.hq_tour_active)

	var dnc := main.stylized_world.day_night_controller
	main.sync_modal_input_locks()
	if not dnc.has_method("set_time_paused"):
		assert_false(dnc.time_passing, "DayNightController must pause while HQ modal is open")

	# Displace & crash HeliBody in HQ; starting shift must clear crash focus and reset to pad!
	main.camera_rig.set_crash_focus(true)
	main.heli.is_crashed = true
	main.heli.global_position = main.heli.spawn_transform.origin + Vector3(18.0, 5.0, -12.0)

	var start_shift_btn := main.hq_overlay.find_child("StartShiftButton", true, false) as Button
	start_shift_btn.pressed.emit()
	assert_false(main.hq_overlay.is_open())
	assert_false(main.heli.is_crashed)
	assert_lt(main.heli.global_position.distance_to(main.heli.spawn_transform.origin), 1.0)
	assert_false(main.camera_rig.is_crash_focus_active())
	assert_true(dnc.time_passing, "DayNightController must resume once shift launches")
	assert_true(main.tutorial_director.first_mission_active)

	# Career save JSON persists "tutorial" dictionary across reloads.
	main.tutorial_director.trigger_equipment_explainer(
		"side_hoist", main.shift_contract_board, [], main.shift_director._heliport_pos
	)
	assert_true(main.save_career())
	main.tutorial_director.reset_guides()
	assert_false(main.tutorial_director.is_guide_completed("equip_side_hoist"))
	assert_true(main.load_career())
	assert_true(main.tutorial_director.is_guide_completed("equip_side_hoist"))
	assert_true(main.tutorial_director.is_guide_completed(CareerTutorialDirector.GUIDE_WELCOME_HQ))

	# Free-flight launch from HQ also resets displaced helicopter cleanly.
	main.open_morning_hq_prep()
	main.heli.global_position = main.heli.spawn_transform.origin + Vector3(25.0, 2.0, 15.0)
	var ff_btn := main.hq_overlay.find_child("FreeFlightButton", true, false) as Button
	ff_btn.pressed.emit()
	assert_false(main.hq_overlay.is_open())
	assert_lt(main.heli.global_position.distance_to(main.heli.spawn_transform.origin), 1.0)
