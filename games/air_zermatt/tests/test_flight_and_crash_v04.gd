extends GutTest
## v0.4.0 tests: Agile lateral flight, rapid collective-dump descent,
## forgiving skid landings, intro spool, and fireball crash/explosion recovery.


func _spawn_test_heli(alt_m: float = 2000.0, sas_on: bool = true) -> HeliBody:
	var scene := ResourceLoader.load("res://scenes/helicopters/h125.tscn") as PackedScene
	var heli := scene.instantiate() as HeliBody
	heli.read_player_input = false
	heli.sas_enabled = sas_on
	heli.position = Vector3(0.0, alt_m, 0.0)
	add_child_autofree(heli)
	heli.set_throttle_command(0.0)
	return heli


func _spawn_ground_pad(y_surface: float = 1620.0) -> StaticBody3D:
	var pad := StaticBody3D.new()
	var col := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(240.0, 2.0, 240.0)
	col.shape = box
	col.position = Vector3(0.0, y_surface - 1.0, 0.0)
	pad.add_child(col)
	add_child_autofree(pad)
	return pad


func test_h125_spec_and_agile_lateral_strafe_without_turn_coord_drag() -> void:
	var spec := ResourceLoader.load("res://data/helicopters/h125.tres") as HeliSpec
	assert_almost_eq(spec.drag_area_side_m2, 2.0, 0.01)
	assert_almost_eq(spec.drag_area_vert_m2, 5.2, 0.01)
	assert_almost_eq(spec.roll_authority, 15500.0, 0.1)
	assert_almost_eq(HeliBody.INPUT_SMOOTH_TAU_S, 0.045, 0.0001)

	var heli := _spawn_test_heli(2100.0, true)
	await get_tree().physics_frame

	# Full right cyclic from hover should bank cleanly > 34 deg and strafe briskly +X.
	heli.set_throttle_command(0.0)
	heli.cyclic_input = Vector2(1.0, 0.0)
	var max_roll_deg := 0.0
	for _i in range(90):
		await get_tree().physics_frame
		var roll_deg := absf(rad_to_deg(float(heli.get_telemetry()["roll_rad"])))
		max_roll_deg = maxf(max_roll_deg, roll_deg)

	assert_gt(max_roll_deg, 34.0, "Opened 46 deg SAS roll target must bank aggressively")
	assert_gt(heli.linear_velocity.x, 12.0, "Lateral strafe must accelerate briskly")
	assert_gt(heli.global_position.x, 8.0)

	# Low-speed lateral assist fades cleanly above 90 km/h (25 m/s).
	var f_low := Aerodynamics.compute_lateral_cyclic_assist_force(
		1.0, 4.0, 1500.0, 0.55, 1.0, Basis.IDENTITY
	)
	var f_high := Aerodynamics.compute_lateral_cyclic_assist_force(
		1.0, 26.0, 1500.0, 0.55, 1.0, Basis.IDENTITY
	)
	assert_gt(f_low.x, 4000.0)
	assert_almost_eq(f_high.length(), 0.0, 0.001)


func test_power_restricted_climb_vs_rapid_collective_dump_descent_and_flare() -> void:
	var heli := _spawn_test_heli(2400.0, true)
	await get_tree().physics_frame

	# Flat-rated POH climb at 2,400 m climbs briskly near ~12.6 m/s for H125.
	heli.set_throttle_command(1.0)
	for _i in range(210):
		await get_tree().physics_frame
	assert_gt(heli.linear_velocity.y, 10.5)
	assert_lt(heli.linear_velocity.y, 14.5, "Climb VSI should follow H125 POH flat-rated curve")

	# Full collective-dump descent (-1.0) drops collective rapidly and settles near -16.2 m/s.
	heli.set_throttle_command(-1.0)
	for _i in range(25):
		await get_tree().physics_frame
	assert_lt(heli.collective, 0.25, "Collective dump must drop blade pitch rapidly")

	var min_vy := 0.0
	for _i in range(180):
		await get_tree().physics_frame
		min_vy = minf(min_vy, heli.linear_velocity.y)
	assert_lt(min_vy, -14.0, "Full collective down must reach ~-16.2 m/s descent")
	assert_gt(min_vy, -18.0, "Two-stage lowering must stay governed near -16.2 m/s")

	# Releasing collective back to 0.0 flares smoothly back toward hover.
	heli.set_throttle_command(0.0)
	for _i in range(210):
		await get_tree().physics_frame
	assert_gt(heli.linear_velocity.y, -1.5, "Releasing collective must flare back to hover")
	assert_lt(absf(heli.linear_velocity.y), 1.5)


func test_intro_spool_holds_pad_while_spinning_rotors() -> void:
	_spawn_ground_pad(1620.0)
	var heli := _spawn_test_heli(1620.1, true)
	heli.set_spawn_pad(Transform3D(Basis.IDENTITY, Vector3(0.0, 1620.1, 0.0)))
	await get_tree().physics_frame

	heli.set_intro_spool(true, 0.18)
	var main_disc := heli.get_node("MainRotorSocket/MainRotorBlurDisc") as Node3D
	assert_false(main_disc.visible)

	heli.set_intro_spool(true, 0.72)
	for _i in range(20):
		await get_tree().physics_frame
	assert_true(main_disc.visible)
	assert_almost_eq(heli.collective, 0.0, 0.01)
	assert_almost_eq(heli.global_position.y, 1620.1, 0.12)

	heli.set_intro_spool(false, 1.0)
	assert_almost_eq(heli.rotor_rpm_pct, 1.0, 0.001)


func test_forgiving_skid_thresholds_and_winch_controller_debounce() -> void:
	var dmg := DamageTracker.new()
	watch_signals(dmg)

	# 3.8 m/s vertical and 32 km/h (8.89 m/s * 0.38 = 3.38) run-on are completely smooth.
	var r1 := dmg.record_skid_impact(3.8, 32.0 / 3.6)
	assert_eq(r1["severity"], "smooth")
	assert_almost_eq(float(r1["damage_pct"]), 0.0, 0.001)
	assert_signal_not_emitted(dmg, "damage_event")

	# Firm: 3.8 < impact <= 6.8
	var r2 := dmg.record_skid_impact(5.5, 0.0)
	assert_eq(r2["severity"], "firm")
	assert_eq(dmg.hard_landings, 0)
	assert_false(dmg.crashed)

	# Hard: 6.8 < impact <= 11.5
	var r3 := dmg.record_skid_impact(9.5, 0.0)
	assert_eq(r3["severity"], "hard")
	assert_eq(dmg.hard_landings, 1)
	assert_false(dmg.crashed)

	# Severe / Crash: > 12.5
	var r4 := dmg.record_skid_impact(12.8, 0.0)
	assert_eq(r4["severity"], "crash")
	assert_true(dmg.crashed)

	# WinchController touchdown at <= 0.16 m AGL with 1.2 s debounce and > 3.8 m/s threshold.
	_spawn_ground_pad(1620.0)
	var heli := _spawn_test_heli(1620.5, true)
	heli.freeze = true
	var rig := CameraRig.new()
	rig.target_heli = heli
	add_child_autofree(rig)
	var wc := WinchController.new()
	add_child_autofree(wc)
	wc.setup(heli, rig, null, WindField.new())
	wc.dispatch_job(1)

	# Gentle touchdown at 3.2 m/s is ignored.
	wc._prev_agl_m = 0.25
	wc._prev_heli_vel = Vector3(0.0, -3.2, 0.0)
	heli.agl_m = 0.12
	wc._physics_process(0.016)
	assert_almost_eq(wc.mission_spawner.jobs.damage_tracker.skids_integrity, 100.0, 0.01)

	# Hard touchdown at 5.2 m/s triggers once and arms 1.2 s debounce.
	wc._prev_agl_m = 0.25
	wc._prev_heli_vel = Vector3(0.0, -5.2, 0.0)
	heli.agl_m = 0.12
	wc._physics_process(0.016)
	var integrity_after_first := wc.mission_spawner.jobs.damage_tracker.skids_integrity
	assert_lt(integrity_after_first, 100.0)

	# Immediate bounce within 1.2 s debounce is ignored.
	wc._prev_agl_m = 0.25
	wc._prev_heli_vel = Vector3(0.0, -6.0, 0.0)
	heli.agl_m = 0.12
	wc._physics_process(0.1)
	assert_almost_eq(
		wc.mission_spawner.jobs.damage_tracker.skids_integrity,
		integrity_after_first,
		0.001,
	)

	# After 1.2 s debounce elapses, another impact is recorded.
	wc._physics_process(1.25)
	wc._prev_agl_m = 0.25
	wc._prev_heli_vel = Vector3(0.0, -5.2, 0.0)
	heli.agl_m = 0.12
	wc._physics_process(0.016)
	assert_lt(
		wc.mission_spawner.jobs.damage_tracker.skids_integrity,
		integrity_after_first,
	)


func test_crash_explosion_fx_telemetry_rotor_strike_and_reset_to_pad() -> void:
	_spawn_ground_pad(1620.0)
	var heli := _spawn_test_heli(1635.0, true)
	heli.set_spawn_pad(Transform3D(Basis.IDENTITY, Vector3(0.0, 1620.12, 0.0)))
	assert_true(heli.contact_monitor)
	assert_eq(heli.max_contacts_reported, 6)
	watch_signals(heli)
	await get_tree().physics_frame

	var tel0 := heli.get_telemetry()
	assert_true(tel0.has("hull_integrity"))
	assert_true(tel0.has("is_crashed"))
	assert_true(tel0.has("g_load"))
	assert_almost_eq(float(tel0["hull_integrity"]), 100.0, 0.01)
	assert_false(bool(tel0["is_crashed"]))

	# Gentle < 4.2 m/s touchdown causes 0 hull damage; 8.5 m/s impact damages hull without crash.
	heli.agl_m = 0.15
	heli._check_crash_and_hull_damage(3.6)
	assert_almost_eq(heli.hull_integrity, 100.0, 0.01)
	assert_false(heli.is_crashed)

	heli._check_crash_and_hull_damage(8.5)
	assert_lt(heli.hull_integrity, 100.0)
	assert_gt(heli.hull_integrity, 0.0)
	assert_false(heli.is_crashed)
	assert_signal_emitted(heli, "hull_damaged")

	# High-energy impact into ground pad triggers crash, hides rotors, spawns CrashExplosionFx.
	heli.set_control_inputs(Vector2.ZERO, 0.0, 0.02)
	heli.linear_velocity = Vector3(0.0, -18.0, 0.0)
	for _i in range(90):
		await get_tree().physics_frame
		if heli.is_crashed:
			break

	assert_true(heli.is_crashed, "High-speed impact >= 13.5 m/s must crash helicopter")
	assert_signal_emitted(heli, "heli_crashed")
	assert_almost_eq(heli.rotor_rpm_pct, 0.0, 0.001)
	assert_almost_eq(heli.hull_integrity, 0.0, 0.001)

	var main_blades := heli.get_node("MainRotorSocket/MainRotorBlades") as Node3D
	var tail_blades := heli.get_node("TailRotorSocket/TailRotorBlades") as Node3D
	assert_false(main_blades.visible)
	assert_false(tail_blades.visible)

	var fx := heli.get_node_or_null("CrashExplosionFx") as CrashExplosionFx
	assert_not_null(fx, "CrashExplosionFx must be spawned on crash")
	assert_not_null(fx.get_node_or_null("ShockwaveFlashLight"))
	assert_not_null(fx.get_node_or_null("FireballMesh"))
	assert_not_null(fx.get_node_or_null("DebrisChunks"))
	assert_not_null(fx.get_node_or_null("SmokeColumnParticles"))

	# Reset to pad restores intact visuals, clears crash state, and frees CrashExplosionFx.
	heli.reset_to_pad()
	await get_tree().process_frame
	assert_false(heli.is_crashed)
	assert_almost_eq(heli.hull_integrity, 100.0, 0.01)
	assert_almost_eq(heli.rotor_rpm_pct, 1.0, 0.01)
	assert_true(main_blades.visible)
	assert_true(tail_blades.visible)
	assert_null(heli.get_node_or_null("CrashExplosionFx"))

	# Rotor strike when tilted > 68 deg below 1.8 m AGL triggers crash.
	heli.global_position = Vector3(0.0, 1621.0, 0.0)
	heli.global_basis = Basis(Vector3.BACK, deg_to_rad(75.0))
	await get_tree().physics_frame
	await get_tree().physics_frame
	assert_true(heli.is_crashed, "Tilted > 68 deg at < 1.8 m AGL must trigger rotor strike")
