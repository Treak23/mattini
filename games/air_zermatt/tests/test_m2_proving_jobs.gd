extends GutTest
## Unit tests for DamageTracker grading and all 4 ProvingJobs state machines.


func test_damage_tracker_grades_impacts_and_rotor_strikes() -> void:
	var dmg := DamageTracker.new()
	assert_eq(dmg.get_grade(), "S")
	assert_almost_eq(dmg.get_payout_multiplier(), 1.0, 0.001)

	# Smooth / forgiving skid touchdown (3.5 m/s vertical, ~32 km/h run-on) incurs 0 damage
	var smooth_res := dmg.record_skid_impact(3.5, 32.0 / 3.6)
	assert_eq(smooth_res["severity"], "smooth")
	assert_almost_eq(dmg.skids_integrity, 100.0, 0.01)
	assert_eq(dmg.hard_landings, 0)

	# Firm touchdown (3.8 < impact <= 6.8) wears skids mildly without hard landing penalty
	var firm_res := dmg.record_skid_impact(4.8)
	assert_eq(firm_res["severity"], "firm")
	assert_eq(dmg.hard_landings, 0)
	assert_lt(dmg.skids_integrity, 100.0)

	# Hard landing (6.8 < impact <= 11.5) increments hard_landings and cuts skid integrity
	var hard_res := dmg.record_skid_impact(8.5)
	assert_eq(hard_res["severity"], "hard")
	assert_eq(dmg.hard_landings, 1)
	assert_lt(dmg.skids_integrity, 80.0)
	assert_gt(dmg.wear_hours, 2.0)

	dmg.record_cargo_impact(3.2)
	assert_eq(dmg.cargo_bumps, 1)
	assert_lt(dmg.get_payout_multiplier(), 0.96)

	dmg.record_rotor_strike("tail_rotor", 8.0)
	assert_true(dmg.crashed)
	assert_true(dmg.rotor_struck)
	assert_eq(dmg.get_grade(), "F")
	assert_almost_eq(dmg.get_payout_multiplier(), 0.0, 0.001)
	assert_gt(dmg.repair_cost_chf, 40000)


func test_job_1_vip_sightseeing_completes_with_comfort_scoring() -> void:
	var spawner := MissionSpawner.new()
	add_child_autofree(spawner)
	spawner.configure_proving_ground_defaults()
	spawner.spawn_job(ProvingJobs.JobType.VIP_SIGHTSEEING)

	var jobs := spawner.jobs
	assert_eq(jobs.active_job, ProvingJobs.JobType.VIP_SIGHTSEEING)

	# Visit all 3 scenic viewpoints smoothly
	for vp in jobs.vip_viewpoints:
		for _i in range(18):
			jobs.update_job(0.1, {
				"heli_pos": vp["pos"],
				"heli_vel": Vector3(8.0, 0.0, 0.0),
				"agl_m": 150.0,
				"g_load": 1.05,
				"bank_rate_deg_s": 8.0,
			})

	assert_eq(jobs.stage, "RETURN_TO_BASE")
	jobs.update_job(0.1, {
		"heli_pos": jobs.valley_pad_pos,
		"heli_vel": Vector3(0.2, 0.0, 0.0),
		"agl_m": 0.4,
		"g_load": 1.0,
		"bank_rate_deg_s": 0.0,
	})
	assert_eq(jobs.status, ProvingJobs.JobStatus.COMPLETED)
	assert_gt(jobs.comfort_score, 95.0)


func test_job_2_alpine_hut_supply_sling_completes() -> void:
	var spawner := MissionSpawner.new()
	add_child_autofree(spawner)
	spawner.configure_proving_ground_defaults()
	var cargo := spawner.spawn_job(ProvingJobs.JobType.HUT_SUPPLY)
	assert_not_null(cargo)
	assert_almost_eq(cargo.mass, 350.0, 0.1)

	var jobs := spawner.jobs
	for _i in range(17):
		jobs.update_job(0.1, {
			"probe_pos": spawner.pickup_zone.global_position,
			"probe_vel": Vector3(0.2, 0.0, 0.0),
		})
	assert_true(jobs.load_hooked)
	assert_eq(jobs.stage, "DELIVER_CARGO")

	for _i in range(17):
		jobs.update_job(0.1, {
			"probe_pos": spawner.drop_zone.global_position,
			"probe_vel": Vector3(0.1, 0.0, 0.0),
		})
	assert_eq(jobs.stage, "UNHOOK_AT_DROP")
	jobs.notify_load_unhooked(jobs.hut_pad_pos)
	assert_eq(jobs.status, ProvingJobs.JobStatus.COMPLETED)


func test_job_3_construction_longline_and_jettison_penalty() -> void:
	var spawner := MissionSpawner.new()
	add_child_autofree(spawner)
	spawner.configure_proving_ground_defaults()
	var tower := spawner.spawn_job(ProvingJobs.JobType.CONSTRUCTION_LONGLINE)
	assert_almost_eq(tower.mass, 800.0, 0.1)
	assert_almost_eq(spawner.jobs.required_cable_length_m, 25.0, 0.1)

	var jobs := spawner.jobs
	for _i in range(17):
		jobs.update_job(0.1, {
			"probe_pos": spawner.pickup_zone.global_position,
			"probe_vel": Vector3.ZERO,
		})
	assert_eq(jobs.stage, "DELIVER_CARGO")

	for _i in range(17):
		jobs.update_job(0.1, {
			"probe_pos": spawner.drop_zone.global_position,
			"probe_vel": Vector3(0.3, 0.0, 0.2),
		})
	assert_eq(jobs.stage, "UNHOOK_AT_DROP")
	jobs.notify_load_unhooked(jobs.construction_collar_pos)
	assert_eq(jobs.status, ProvingJobs.JobStatus.COMPLETED)

	# Verify emergency jettison fails job cleanly
	spawner.spawn_job(ProvingJobs.JobType.CONSTRUCTION_LONGLINE)
	jobs.notify_load_jettisoned()
	assert_eq(jobs.status, ProvingJobs.JobStatus.FAILED)
	assert_true(jobs.damage_tracker.cargo_jettisoned)


func test_job_4_side_hoist_cliff_rescue_completes() -> void:
	var spawner := MissionSpawner.new()
	add_child_autofree(spawner)
	spawner.configure_proving_ground_defaults()
	var medic := spawner.spawn_job(ProvingJobs.JobType.SIDE_HOIST_RESCUE)
	assert_almost_eq(medic.mass, 180.0, 0.1)

	var jobs := spawner.jobs
	assert_eq(jobs.stage, "TRANSIT_TO_RESCUE")

	jobs.update_job(0.1, {
		"heli_pos": jobs.rescue_cliff_pos + Vector3(0.0, 28.0, 0.0),
		"heli_vel": Vector3(4.0, 0.0, 0.0),
	})
	assert_eq(jobs.stage, "LOWER_MEDIC")

	for _i in range(17):
		jobs.update_job(0.1, {
			"heli_pos": jobs.rescue_cliff_pos + Vector3(0.0, 26.0, 0.0),
			"probe_pos": spawner.drop_zone.global_position,
			"probe_vel": Vector3(0.2, 0.0, 0.0),
			"cable_len_m": 25.0,
		})
	assert_eq(jobs.stage, "HOIST_PATIENT")

	for _i in range(10):
		jobs.update_job(0.1, {
			"heli_pos": jobs.rescue_cliff_pos + Vector3(0.0, 26.0, 0.0),
			"probe_pos": jobs.rescue_cliff_pos + Vector3(0.0, 24.5, 0.0),
			"probe_vel": Vector3.ZERO,
			"cable_len_m": 1.2,
		})
	assert_true(jobs.patient_boarded)
	assert_eq(jobs.stage, "TRANSIT_TO_HOSPITAL")

	jobs.update_job(0.1, {
		"heli_pos": jobs.valley_pad_pos,
		"heli_vel": Vector3(0.3, 0.0, 0.1),
		"agl_m": 0.5,
		"g_load": 1.0,
		"bank_rate_deg_s": 0.0,
	})
	assert_eq(jobs.status, ProvingJobs.JobStatus.COMPLETED)


func test_mission_spawner_configures_from_stylized_landmarks() -> void:
	var spawner := MissionSpawner.new()
	add_child_autofree(spawner)
	var heliport := Vector3(1371.77, 1620.55, -1574.69)
	var landmarks := [
		{"name": "Hornlihutte", "kind": "hut", "position": Vector3(-1800.0, 3260.0, 2100.0)},
		{"name": "Theodulpass", "kind": "pass", "position": Vector3(-500.0, 3301.0, 4200.0)},
		{"name": "Matterhorn", "kind": "peak", "position": Vector3(-2600.0, 4478.0, 3200.0)},
	]
	spawner.configure_from_landmarks(landmarks, heliport)
	assert_almost_eq(spawner.jobs.valley_pad_pos.x, 1371.77, 0.01)
	assert_almost_eq(spawner.jobs.hut_pad_pos.y, 3260.0, 0.01)
	assert_almost_eq(spawner.jobs.rescue_cliff_pos.y, 3301.0, 0.01)
	assert_eq(spawner.jobs.vip_viewpoints[0]["name"], "Matterhorn")

