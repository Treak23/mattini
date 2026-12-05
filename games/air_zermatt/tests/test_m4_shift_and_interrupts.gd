extends GutTest
## Headless tests for Phase 1 M4: ShiftContractBoard, RescueInterruptController, and ShiftDirector.


func _sample_zermatt_landmarks() -> Array[Dictionary]:
	return [
		{
			"name": "Zermatt Base Heliport",
			"kind": "heliport",
			"elevation_m": 1620,
			"local": Vector3(1371.0, 1620.0, -1574.0),
		},
		{
			"name": "Schoenbielhutte",
			"kind": "hut",
			"elevation_m": 2694,
			"local": Vector3(-2800.0, 2694.0, -400.0),
		},
		{
			"name": "Hoernlihutte",
			"kind": "hut",
			"elevation_m": 3260,
			"local": Vector3(-1100.0, 3260.0, 1800.0),
		},
		{
			"name": "Monte Rosa Hut",
			"kind": "hut",
			"elevation_m": 2883,
			"local": Vector3(2600.0, 2883.0, 2400.0),
		},
		{
			"name": "Klein Matterhorn Station",
			"kind": "station",
			"elevation_m": 3883,
			"local": Vector3(-600.0, 3883.0, 3400.0),
		},
		{
			"name": "Gornergrat Station",
			"kind": "station",
			"elevation_m": 3089,
			"local": Vector3(2900.0, 3089.0, -500.0),
		},
		{
			"name": "Theodulpass",
			"kind": "pass",
			"elevation_m": 3301,
			"local": Vector3(-400.0, 3301.0, 4100.0),
		},
		{
			"name": "Weissthor Pass",
			"kind": "pass",
			"elevation_m": 3578,
			"local": Vector3(3500.0, 3578.0, 1100.0),
		},
		{
			"name": "Riffelhorn",
			"kind": "peak",
			"elevation_m": 2928,
			"local": Vector3(1800.0, 2928.0, 600.0),
		},
		{
			"name": "Breithorn",
			"kind": "peak",
			"elevation_m": 4164,
			"local": Vector3(1100.0, 4164.0, 3900.0),
		},
	]


func test_contract_board_proving_ground_fallback_and_schema() -> void:
	var board := ShiftContractBoard.new()
	var manifest := board.generate_daily_manifest(1)
	assert_gte(manifest.size(), 4)

	var seen_types := {}
	var required_keys := [
		"contract_id",
		"job_type",
		"title",
		"site_name",
		"target_pos",
		"target_alt_m",
		"required_rig",
		"payload_kg",
		"base_payout_chf",
		"reputation_pillar",
		"briefing_text",
	]
	for contract in manifest:
		for key in required_keys:
			assert_true(contract.has(key), "Missing contract key: %s" % key)
		seen_types[int(contract["job_type"])] = true
		assert_gt(int(contract["base_payout_chf"]), 0)
		assert_gt(float(contract["payload_kg"]), 0.0)
		assert_false(String(contract["briefing_text"]).is_empty())
		assert_true(
			String(contract["required_rig"]) in [
				"vip",
				"belly_hook",
				"belly_longline",
				"side_hoist",
			]
		)

	assert_true(seen_types.has(ProvingJobs.JobType.VIP_SIGHTSEEING))
	assert_true(seen_types.has(ProvingJobs.JobType.HUT_SUPPLY))
	assert_true(seen_types.has(ProvingJobs.JobType.CONSTRUCTION_LONGLINE))
	assert_true(seen_types.has(ProvingJobs.JobType.SIDE_HOIST_RESCUE))


func test_contract_board_landmarks_reputation_scaling_and_determinism() -> void:
	var landmarks := _sample_zermatt_landmarks()
	var board_low := ShiftContractBoard.new()
	var board_low_dup := ShiftContractBoard.new()
	var board_high := ShiftContractBoard.new()

	var low_reps := {"tourism": 5.0, "construction": 5.0, "rescue": 5.0}
	var high_reps := {"tourism": 88.0, "construction": 92.0, "rescue": 85.0}

	var m_low := board_low.generate_daily_manifest(3, landmarks, low_reps, null, 4)
	var m_low_dup := board_low_dup.generate_daily_manifest(3, landmarks, low_reps, null, 4)
	var m_high := board_high.generate_daily_manifest(3, landmarks, high_reps, null, 4)

	assert_eq(m_low.size(), 4)
	assert_eq(m_low[0]["contract_id"], m_low_dup[0]["contract_id"])
	assert_eq(m_low[1]["site_name"], m_low_dup[1]["site_name"])
	assert_eq(m_low[2]["base_payout_chf"], m_low_dup[2]["base_payout_chf"])

	var landmark_names := []
	for lm in landmarks:
		landmark_names.append(String(lm["name"]))

	for i in range(4):
		var c_low: Dictionary = m_low[i]
		var c_high: Dictionary = m_high[i]
		assert_true(
			String(c_low["site_name"]) in landmark_names,
			"Expected real landmark name, got %s" % c_low["site_name"]
		)
		assert_eq(int(c_low["tier"]), 1)
		assert_eq(int(c_high["tier"]), 3)
		assert_gt(int(c_high["base_payout_chf"]), int(c_low["base_payout_chf"]))

	# Verify MissionSpawner integration helper
	var spawner := MissionSpawner.new()
	add_child_autofree(spawner)
	board_high.configure_mission_spawner(spawner, m_high[1])
	assert_eq(spawner.jobs.valley_pad_pos, Vector3(1371.0, 1620.0, -1574.0))
	assert_eq(spawner.jobs.hut_pad_pos, m_high[1]["target_pos"])


func test_rescue_interrupt_beacon_and_all_resolutions() -> void:
	var ctrl := RescueInterruptController.new()
	add_child_autofree(ctrl)
	ctrl.auto_step_timers = false
	ctrl.configure(42, _sample_zermatt_landmarks(), Vector3(1371.0, 1620.0, -1574.0))

	var triggered_log: Array[Dictionary] = []
	var resolved_log: Array[Dictionary] = []
	ctrl.pager_triggered.connect(func(interrupt: Dictionary) -> void:
		triggered_log.append(interrupt)
	)
	ctrl.pager_resolved.connect(func(resolution: String, result: Dictionary) -> void:
		resolved_log.append({"resolution": resolution, "result": result})
	)

	# 1. Seeded update triggers interrupt + spawns strobe & procedural flat smoke puffs
	var triggered := {}
	for _i in range(25):
		var out := ctrl.update_shift_time(30.0, true, 55.0)
		if not out.is_empty():
			triggered = out
			break
	assert_false(triggered.is_empty(), "Expected seeded shift timer to trigger interrupt")
	assert_true(ctrl.has_active_interrupt())
	assert_eq(triggered_log.size(), 1)

	var beacon := ctrl.get_active_beacon()
	assert_not_null(beacon)
	assert_eq(beacon.position, triggered["target_pos"])
	var strobe := beacon.get_node_or_null("EmergencyStrobe") as MeshInstance3D
	var strobe_light := beacon.get_node_or_null("EmergencyStrobeLight") as OmniLight3D
	var plume := beacon.get_node_or_null("EmergencySmokePlume") as Node3D
	assert_not_null(strobe)
	assert_not_null(strobe_light)
	assert_not_null(plume)
	assert_eq(plume.get_child_count(), RescueInterruptController.SMOKE_PUFF_COUNT)

	var puff0 := plume.get_child(0) as MeshInstance3D
	var y_before := puff0.position.y
	ctrl.step_beacon_animation(0.6)
	assert_ne(puff0.position.y, y_before)

	# 2. Dispatch AI with no standby crew must fail WITHOUT consuming interrupt
	var fail_ai := ctrl.dispatch_ai_crew(false)
	assert_false(bool(fail_ai["ok"]))
	assert_true(ctrl.has_active_interrupt())
	assert_not_null(ctrl.get_active_beacon())

	# 3. Accept divert resolves with urgency bonus + rescue contract & frees beacon
	var divert_res := ctrl.accept_divert()
	assert_true(bool(divert_res["ok"]))
	assert_eq(divert_res["resolution"], "diverted")
	assert_gt(int(divert_res["urgency_bonus_chf"]), 0)
	assert_gt(float(divert_res["reputation_delta"]), 0.0)
	assert_eq(divert_res["contract"]["required_rig"], "side_hoist")
	assert_false(ctrl.has_active_interrupt())
	assert_null(ctrl.get_active_beacon())
	await get_tree().process_frame
	assert_false(is_instance_valid(beacon))

	# 4. Dispatch AI crew when standby crew IS available
	ctrl.trigger_interrupt({}, 60.0, 40.0)
	var beacon2 := ctrl.get_active_beacon()
	assert_not_null(beacon2)
	var ok_ai := ctrl.dispatch_ai_crew(true, "Standby Twin Crew")
	assert_true(bool(ok_ai["ok"]))
	assert_eq(ok_ai["resolution"], "ai_dispatched")
	assert_eq(ok_ai["crew_label"], "Standby Twin Crew")
	assert_gt(int(ok_ai["payout_chf"]), 0)
	assert_gt(float(ok_ai["reputation_delta"]), 0.0)
	assert_false(ctrl.has_active_interrupt())
	await get_tree().process_frame
	assert_false(is_instance_valid(beacon2))

	# 5. Decline interrupt -> -8.0 rescue rep penalty
	ctrl.max_interrupts_per_shift = 5
	ctrl.trigger_interrupt({}, 60.0, 40.0)
	var decline_res := ctrl.decline_interrupt()
	assert_true(bool(decline_res["ok"]))
	assert_eq(decline_res["resolution"], "declined")
	assert_almost_eq(float(decline_res["reputation_delta"]), -8.0, 0.01)
	assert_false(ctrl.has_active_interrupt())

	# 6. Response timer expiry -> auto-expires with penalty & frees beacon
	ctrl.trigger_interrupt({}, 20.0, 40.0)
	var beacon4 := ctrl.get_active_beacon()
	assert_not_null(beacon4)
	ctrl.step_timers(10.0)
	assert_true(ctrl.has_active_interrupt())
	ctrl.step_timers(12.0)
	assert_false(ctrl.has_active_interrupt())
	assert_null(ctrl.get_active_beacon())
	assert_eq(resolved_log.back()["resolution"], "expired")
	assert_lt(float(resolved_log.back()["result"]["reputation_delta"]), 0.0)
	await get_tree().process_frame
	assert_false(is_instance_valid(beacon4))


func test_shift_director_full_shift_loop_pad_service_and_crash_modes() -> void:
	var director := ShiftDirector.new()
	add_child_autofree(director)
	director.auto_interrupts_enabled = false

	var phases_seen: Array[int] = []
	var clock_updates: Array[float] = []
	var pad_events: Array[Dictionary] = []
	director.phase_changed.connect(func(new_phase: int, _payload: Dictionary) -> void:
		phases_seen.append(new_phase)
	)
	director.shift_clock_updated.connect(func(hours: float) -> void:
		clock_updates.append(hours)
	)
	director.pad_service_changed.connect(func(avail: bool, pad_id: String) -> void:
		pad_events.append({"available": avail, "pad_id": pad_id})
	)

	# 1. FREE_FLIGHT crash preserves zero-penalty instant reset
	director.enter_free_flight()
	assert_eq(director.phase, ShiftDirector.Phase.FREE_FLIGHT)
	var ff_crash := director.on_helicopter_crashed({
		"repair_cost_chf": 45000,
		"insurance_deductible_chf": 8500,
	})
	assert_false(bool(ff_crash["penalty_applied"]))
	assert_true(bool(ff_crash["instant_reset"]))
	assert_eq(int(ff_crash["repair_cost_chf"]), 0)
	assert_eq(director.phase, ShiftDirector.Phase.FREE_FLIGHT)

	# 2. MORNING_PREP -> LIVE_SHIFT at 08:00
	var landmarks := _sample_zermatt_landmarks()
	var heliport_pos := Vector3(1371.0, 1620.0, -1574.0)
	var manifest := director.enter_morning_prep(
		2,
		landmarks,
		{"tourism": 40.0, "construction": 50.0, "rescue": 60.0},
		heliport_pos
	)
	assert_eq(director.phase, ShiftDirector.Phase.MORNING_PREP)
	assert_almost_eq(director.shift_clock_hours, 8.0, 0.001)
	assert_gte(manifest.size(), 4)

	var started := director.start_live_shift({
		"aircraft_id": "h125",
		"rig_id": "vip",
		"fuel_kg": 220.0,
		"fuel_capacity_kg": 426.0,
		"airworthy_ship_count": 2,
		"standby_rescue_crew": true,
		"standby_crew_label": "HB-ZRM Standby",
		"time_scale": 60.0,
	})
	assert_true(started)
	assert_eq(director.phase, ShiftDirector.Phase.LIVE_SHIFT)

	# 3. Back-to-back contracts without menu reloads
	var c1 := director.activate_contract(manifest[0]["contract_id"])
	assert_false(c1.is_empty())
	assert_true(director.has_active_contract())
	director.step_shift(30.0, {"heli_pos": heliport_pos + Vector3(0.0, 300.0, 0.0), "agl_m": 300.0})
	assert_almost_eq(director.shift_clock_hours, 8.5, 0.01)
	assert_false(director.pad_service_available)

	var out1 := director.complete_active_contract({"payout_multiplier": 1.0, "grade": "S"})
	assert_true(bool(out1["ok"]))
	assert_eq(director.phase, ShiftDirector.Phase.LIVE_SHIFT)
	assert_false(director.has_active_contract())

	# 4. Landed pad detection & live open-world refuel + rig swap
	# Fast flyby over pad -> NOT available
	director.step_shift(5.0, {
		"heli_pos": heliport_pos,
		"groundspeed_mps": 6.5,
		"agl_m": 1.0,
	})
	assert_false(director.pad_service_available)
	assert_false(bool(director.service_refuel_on_pad(200.0, 426.0)["ok"]))

	# High AGL over pad -> NOT available
	director.step_shift(5.0, {
		"heli_pos": heliport_pos + Vector3(0.0, 5.0, 0.0),
		"groundspeed_mps": 0.4,
		"agl_m": 5.0,
	})
	assert_false(director.pad_service_available)

	# Outside 28 m radius -> NOT available
	director.step_shift(5.0, {
		"heli_pos": heliport_pos + Vector3(32.0, 0.0, 0.0),
		"groundspeed_mps": 0.2,
		"agl_m": 0.5,
	})
	assert_false(director.pad_service_available)

	# Landed cleanly on staging hut pad -> AVAILABLE
	var hut_pad: Vector3 = landmarks[1]["local"]
	director.step_shift(5.0, {
		"heli_pos": hut_pad + Vector3(4.0, 0.0, 3.0),
		"groundspeed_mps": 0.8,
		"agl_m": 0.6,
	})
	assert_true(director.pad_service_available)
	assert_eq(director.active_pad_id, "Schoenbielhutte")

	var refuel_res := director.service_refuel_on_pad(180.0, 426.0, 2.5)
	assert_true(bool(refuel_res["ok"]))
	assert_almost_eq(float(refuel_res["added_kg"]), 246.0, 0.01)
	assert_eq(int(refuel_res["cost_chf"]), 615)

	var swap_res := director.service_swap_rig_on_pad("belly_hook")
	assert_true(bool(swap_res["ok"]))
	assert_eq(director.active_rig_id, "belly_hook")
	assert_false(bool(director.service_swap_rig_on_pad("unknown_rig")["ok"]))

	# Activate second contract immediately back-to-back
	var c2 := director.activate_contract(manifest[1]["contract_id"])
	assert_eq(c2["required_rig"], "belly_hook")

	# 5. Rescue interrupt flows inside ShiftDirector
	var rc := director.get_rescue_controller()
	rc.max_interrupts_per_shift = 5
	rc.trigger_interrupt({}, 60.0, 60.0)
	var ai_res := director.resolve_interrupt_dispatch_ai()
	assert_true(bool(ai_res["ok"]))
	assert_gt(int(ai_res["payout_chf"]), 0)
	assert_true(director.has_active_contract())

	# Trigger another interrupt and divert player onto it
	rc.trigger_interrupt({}, 60.0, 60.0)
	var div_res := director.resolve_interrupt_divert()
	assert_true(bool(div_res["ok"]))
	assert_true(bool(director.get_active_contract().get("is_emergency_divert", false)))
	assert_eq(director.deferred_contract_id, String(c2["contract_id"]))
	var emergency_out := director.complete_active_contract({"grade": "A"})
	assert_true(bool(emergency_out["ok"]))

	# Trigger third interrupt and decline
	var rep_before_decline := float(director.reputations["rescue"])
	rc.trigger_interrupt({}, 60.0, rep_before_decline)
	var dec_res := director.resolve_interrupt_decline()
	assert_true(bool(dec_res["ok"]))
	assert_almost_eq(
		float(director.reputations["rescue"]),
		rep_before_decline - 8.0,
		0.01
	)

	# 6. Crash in LIVE_SHIFT with spare ship recovers to heliport; second crash ends shift
	director.activate_contract(c2["contract_id"])
	var crash1 := director.on_helicopter_crashed({
		"repair_cost_chf": 32000,
		"insurance_deductible_chf": 8500,
		"grade": "F",
	})
	assert_true(bool(crash1["penalty_applied"]))
	assert_eq(crash1["recovery_action"], "recover_to_heliport")
	assert_eq(int(crash1["remaining_airworthy_ships"]), 1)
	assert_eq(director.phase, ShiftDirector.Phase.LIVE_SHIFT)
	assert_false(director.has_active_contract())

	var crash2 := director.on_helicopter_crashed({
		"repair_cost_chf": 45000,
		"insurance_deductible_chf": 8500,
		"grade": "F",
	})
	assert_eq(crash2["recovery_action"], "end_shift_no_airworthy_ship")
	assert_eq(director.phase, ShiftDirector.Phase.EVENING_LEDGER)

	var ledger: Dictionary = crash2["ledger"]
	assert_eq(int(ledger["contracts_completed"]), 2)
	assert_eq(int(ledger["contracts_failed"]), 1)
	assert_eq(int(ledger["ai_rescues_dispatched"]), 1)
	assert_eq(int(ledger["interrupts_declined"]), 1)
	assert_eq(int(ledger["crashes_count"]), 2)
	assert_eq(int(ledger["fuel_cost_chf"]), 615)
	assert_eq(int(ledger["repair_cost_chf"]), 77000)
	assert_eq(int(ledger["insurance_deductible_chf"]), 17000)
	assert_gt(int(ledger["total_revenue_chf"]), 0)
	assert_false(clock_updates.is_empty())
	assert_false(pad_events.is_empty())
	assert_true(ShiftDirector.Phase.EVENING_LEDGER in phases_seen)


func test_shift_director_auto_cutoff_at_1830() -> void:
	var director := ShiftDirector.new()
	add_child_autofree(director)
	director.auto_interrupts_enabled = false
	director.enter_morning_prep(1)
	director.start_live_shift({"start_hours": 18.25, "time_scale": 60.0, "airworthy_ship_count": 1})
	assert_eq(director.phase, ShiftDirector.Phase.LIVE_SHIFT)

	# Advance 20 sim minutes (20 real seconds at 60x) past 18:30 with no active contract
	director.step_shift(20.0, {})
	assert_almost_eq(director.shift_clock_hours, 18.5, 0.001)
	assert_eq(director.phase, ShiftDirector.Phase.EVENING_LEDGER)
