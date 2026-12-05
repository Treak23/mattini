extends GutTest
## M6 tests: Pad-parked lock, WinchController input lock, toned-down nav lights + tail bulb,
## true heading, side-hoist top docking, 360 camera interpolation/clearance, and POH climb/lowering.


func _spawn_h125(alt_m: float = 1850.0) -> HeliBody:
	var scene := ResourceLoader.load("res://scenes/helicopters/h125.tscn") as PackedScene
	var heli := scene.instantiate() as HeliBody
	heli.read_player_input = false
	heli.sas_enabled = true
	heli.position = Vector3(0.0, alt_m, 0.0)
	add_child_autofree(heli)
	heli.set_throttle_command(0.0)
	return heli


func test_pad_parked_locks_inputs_pins_transform_and_keeps_rotor_spin() -> void:
	var pad_xf := Transform3D(Basis.IDENTITY, Vector3(12.0, 1620.1, -8.0))
	var heli := _spawn_h125(1620.1)
	heli.set_spawn_pad(pad_xf)
	heli.set_pad_parked(true)
	await get_tree().physics_frame

	var main_sock := heli.get_node("MainRotorSocket") as Node3D
	var rot_before := main_sock.rotation.y

	heli.cyclic_input = Vector2(0.8, 0.9)
	heli.yaw_input = 0.6
	heli.set_throttle_command(1.0)
	for _i in range(15):
		await get_tree().physics_frame

	assert_true(heli.pad_parked)
	assert_true(heli.global_position.is_equal_approx(pad_xf.origin))
	assert_lt(heli.linear_velocity.length(), 0.01)
	assert_lt(heli.angular_velocity.length(), 0.01)
	assert_almost_eq(heli.collective, 0.0, 0.001)
	assert_almost_eq(heli.throttle_cmd, 0.0, 0.001)
	assert_ne(main_sock.rotation.y, rot_before, "Idle rotor spin must continue while parked")

	heli.set_pad_parked(false)
	assert_false(heli.pad_parked)
	assert_false(heli.freeze)
	heli.set_throttle_command(1.0)
	for _i in range(45):
		await get_tree().physics_frame
	assert_gt(heli.global_position.y, pad_xf.origin.y + 0.5, "Unparked heli must fly cleanly")


func test_winch_controller_input_locked_blocks_hotkeys_and_polling() -> void:
	var heli := _spawn_h125(1850.0)
	heli.freeze = true
	var cam := CameraRig.new()
	cam.target_heli = heli
	add_child_autofree(cam)

	var wc := WinchController.new()
	add_child_autofree(wc)
	wc.setup(heli, cam, null, WindField.new())

	wc.set_input_locked(true)
	assert_true(wc.input_locked)

	var key_2 := InputEventKey.new()
	key_2.keycode = KEY_2
	key_2.pressed = true
	wc._unhandled_input(key_2)
	assert_eq(wc.mission_spawner.jobs.status, ProvingJobs.JobStatus.IDLE)

	var wheel_ev := InputEventMouseButton.new()
	wheel_ev.button_index = MOUSE_BUTTON_WHEEL_DOWN
	wheel_ev.pressed = true
	wc._unhandled_input(wheel_ev)
	wc._physics_process(0.016)
	assert_almost_eq(wc.sling_rig.pendulum.reel_rate_mps, 0.0, 0.001)

	wc.set_input_locked(false)
	wc._unhandled_input(key_2)
	assert_eq(wc.mission_spawner.jobs.status, ProvingJobs.JobStatus.ACTIVE)


func test_nav_lights_toned_down_and_tail_bulb_across_fleet() -> void:
	var heli := _spawn_h125(1850.0)
	await get_tree().process_frame

	for aircraft_id in ["h125", "lama", "h130", "bell429"]:
		if aircraft_id != "h125":
			assert_true(HeliAirframeSwitcher.switch_heli_airframe(heli, aircraft_id))
			await get_tree().process_frame

		var nav_l := heli.get_node_or_null("NavLightPort") as OmniLight3D
		var nav_r := heli.get_node_or_null("NavLightStarboard") as OmniLight3D
		assert_not_null(nav_l, "Missing NavLightPort on %s" % aircraft_id)
		assert_not_null(nav_r, "Missing NavLightStarboard on %s" % aircraft_id)
		assert_almost_eq(nav_l.omni_range, 1.5, 0.01)
		assert_almost_eq(nav_r.omni_range, 1.5, 0.01)
		assert_almost_eq(nav_l.omni_attenuation, 1.8, 0.01)
		assert_almost_eq(nav_r.omni_attenuation, 1.8, 0.01)

		heli.night_factor = 0.0
		assert_almost_eq(nav_l.light_energy, 0.03, 0.005)
		assert_almost_eq(nav_r.light_energy, 0.03, 0.005)

		heli.night_factor = 1.0
		assert_almost_eq(nav_l.light_energy, 0.18, 0.005)
		assert_almost_eq(nav_r.light_energy, 0.18, 0.005)

		for bulb_name in ["NavBulbPort", "NavBulbStarboard", "NavBulbTail"]:
			var bulb := heli.get_node_or_null(bulb_name) as MeshInstance3D
			assert_not_null(bulb, "Missing %s on %s" % [bulb_name, aircraft_id])
			var sph := bulb.mesh as SphereMesh
			assert_not_null(sph)
			assert_almost_eq(sph.radius, 0.026, 0.001)


func test_true_heading_cardinal_directions() -> void:
	var heli := _spawn_h125(1850.0)
	heli.freeze = true
	await get_tree().physics_frame

	heli.global_basis = Basis.IDENTITY
	var h_north := float(heli.get_telemetry()["heading_deg"])
	assert_lt(minf(h_north, 360.0 - h_north), 0.1, "North (-Z) must be 0 deg")

	heli.global_basis = Basis(Vector3.UP, -PI * 0.5)
	assert_almost_eq(float(heli.get_telemetry()["heading_deg"]), 90.0, 0.1, "East (+X) must be 90")

	heli.global_basis = Basis(Vector3.UP, PI)
	assert_almost_eq(float(heli.get_telemetry()["heading_deg"]), 180.0, 0.1, "South (+Z) must be 180")

	heli.global_basis = Basis(Vector3.UP, PI * 0.5)
	assert_almost_eq(float(heli.get_telemetry()["heading_deg"]), 270.0, 0.1, "West (-X) must be 270")


func test_side_hoist_top_docking_zero_anchor_conflict_and_stowed_dispatch() -> void:
	var heli := _spawn_h125(1850.0)
	var cam := CameraRig.new()
	cam.target_heli = heli
	add_child_autofree(cam)

	var wc := WinchController.new()
	add_child_autofree(wc)
	wc.setup(heli, cam, null, WindField.new())
	await get_tree().physics_frame

	wc.dispatch_job(ProvingJobs.JobType.SIDE_HOIST_RESCUE)
	var rig := wc.hoist_rig
	var cargo := wc.mission_spawner.get_active_cargo()
	assert_not_null(cargo)
	assert_almost_eq(rig.get_cable_length_m(), 0.20, 0.01)
	assert_true(rig.is_hoist_docked, "Pad dispatch must start stowed & docked")
	assert_true(cargo.freeze)

	for _i in range(25):
		await get_tree().physics_frame
		await get_tree().process_frame

	var side_sock := heli.get_node("SideHoistSocket") as Node3D
	var hook_local_under_sock := side_sock.to_local(cargo.get_hook_global_position())
	assert_lt(
		hook_local_under_sock.distance_to(Vector3(0.0, -0.14, 0.0)),
		0.05,
		"Docked HookSocket must lock -0.14 m under SideHoistSocket"
	)
	assert_lt(cam._winch_blend, 0.05, "Docked hoist must keep diorama winch blend at 0")

	# Reel out past 0.35 m -> undocks cleanly and swings without 1.82 m stretch impulse.
	Input.action_press("winch_down")
	for _i in range(60):
		await get_tree().physics_frame
	Input.action_release("winch_down")
	assert_false(rig.is_hoist_docked)
	assert_false(cargo.freeze)
	assert_gt(rig.get_cable_length_m(), 2.0)

	var max_roll_deg := 0.0
	for _i in range(60):
		await get_tree().physics_frame
		var roll_deg := absf(rad_to_deg(float(heli.get_telemetry()["roll_rad"])))
		max_roll_deg = maxf(max_roll_deg, roll_deg)
	assert_lt(max_roll_deg, 4.0, "Side hoist bank must remain < 4 deg")

	# Reel back up <= 0.35 m -> smoothly re-docks.
	Input.action_press("winch_up")
	for _i in range(90):
		await get_tree().physics_frame
		if rig.is_hoist_docked:
			break
	Input.action_release("winch_up")
	assert_true(rig.is_hoist_docked, "Reeling <= 0.35 m must re-dock hoist load")
	assert_true(cargo.freeze)


func test_diorama_camera_terrain_clearance_and_interpolated_probe() -> void:
	var ground := StaticBody3D.new()
	var col := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(200.0, 2.0, 200.0)
	col.shape = box
	col.position = Vector3(0.0, 1619.0, 0.0)
	ground.add_child(col)
	add_child_autofree(ground)

	var heli := _spawn_h125(1621.2)
	heli.freeze = true
	var cam := CameraRig.new()
	cam.target_heli = heli
	add_child_autofree(cam)
	await get_tree().physics_frame
	await get_tree().process_frame

	cam.set_diorama_orbit(0.45, -0.35)
	for _i in range(30):
		await get_tree().process_frame
	assert_gte(
		cam.camera.global_position.y,
		1620.0 + CameraRig.DIORAMA_GROUND_CLEARANCE_M - 0.05,
		"Diorama camera must maintain +2.2 m terrain clearance"
	)

	var rig := WinchRig.new()
	rig.rig_type = WinchRig.RigType.SIDE_HOIST
	rig.heli_body = heli
	add_child_autofree(rig)
	var cargo := CargoLoad.create(LoadMeshBuilder.LoadType.RESCUE_MEDIC_STRETCHER)
	cargo.position = Vector3(1.18, 1616.0, -0.35)
	add_child_autofree(cargo)
	rig.hook_load(cargo, 5.0)
	await get_tree().physics_frame
	var probe := rig.get_probe_world_position_interpolated()
	assert_true(probe.is_finite())
	assert_lt(probe.distance_to(cargo.global_position), 0.25)


func test_poh_fleet_climb_vy_weight_and_two_stage_lowering() -> void:
	var lama := ResourceLoader.load("res://data/helicopters/lama.tres") as HeliSpec
	var h125 := ResourceLoader.load("res://data/helicopters/h125.tres") as HeliSpec
	var h130 := ResourceLoader.load("res://data/helicopters/h130.tres") as HeliSpec
	var bell := ResourceLoader.load("res://data/helicopters/bell429.tres") as HeliSpec

	assert_almost_eq(lama.sea_level_max_roc_mps, 10.2, 0.01)
	assert_almost_eq(h125.sea_level_max_roc_mps, 12.6, 0.01)
	assert_almost_eq(h130.sea_level_max_roc_mps, 11.4, 0.01)
	assert_almost_eq(bell.sea_level_max_roc_mps, 14.0, 0.01)
	assert_almost_eq(h125.drag_area_vert_m2, 5.2, 0.01)

	for alt_m in [0.0, 1620.0, 3500.0]:
		var r_lama := Aerodynamics.compute_target_vsi(
			1.0, lama, alt_m, 0.0, lama.get_default_payload_mass_kg(0.65)
		)
		var r_h130 := Aerodynamics.compute_target_vsi(
			1.0, h130, alt_m, 0.0, h130.get_default_payload_mass_kg(0.65)
		)
		var r_h125 := Aerodynamics.compute_target_vsi(
			1.0, h125, alt_m, 0.0, h125.get_default_payload_mass_kg(0.65)
		)
		var r_bell := Aerodynamics.compute_target_vsi(
			1.0, bell, alt_m, 0.0, bell.get_default_payload_mass_kg(0.65)
		)
		assert_gt(r_bell, r_h125, "Bell 429 must outclimb H125 at %.0f m" % alt_m)
		assert_gt(r_h125, r_h130, "H125 must outclimb H130 at %.0f m" % alt_m)
		assert_gt(r_h130, r_lama, "H130 must outclimb Lama at %.0f m" % alt_m)

	# Vy translational lift bonus at ~28 m/s (> 1.5 m/s).
	var h125_hover := Aerodynamics.compute_target_vsi(
		1.0, h125, 1620.0, 0.0, h125.get_default_payload_mass_kg(0.65)
	)
	var h125_vy := Aerodynamics.compute_target_vsi(
		1.0, h125, 1620.0, 28.0, h125.get_default_payload_mass_kg(0.65)
	)
	assert_gt(h125_vy - h125_hover, 1.5, "Vy airspeed must reward climb rate > 1.5 m/s")

	# Two-stage progressive lowering curve.
	assert_almost_eq(Aerodynamics.compute_target_vsi(-0.25, h125), -3.25, 0.05)
	assert_almost_eq(Aerodynamics.compute_target_vsi(-0.50, h125), -6.5, 0.05)
	assert_almost_eq(Aerodynamics.compute_target_vsi(-1.0, lama), -15.0, 0.05)
	assert_almost_eq(Aerodynamics.compute_target_vsi(-1.0, h125), -16.2, 0.05)
	assert_almost_eq(Aerodynamics.compute_target_vsi(-1.0, h130), -15.5, 0.05)
	assert_almost_eq(Aerodynamics.compute_target_vsi(-1.0, bell), -17.0, 0.05)

	# Torque calibration: normal full-collective climb stays < 96%.
	assert_lt(Aerodynamics.compute_torque_pct(1.0, 2500.0, 1900.0, h125), 96.0)

	# Cabin payload + rig mass hooks update HeliBody.mass and reduce climb rate.
	var heli := _spawn_h125(1620.0)
	await get_tree().physics_frame
	var base_mass := heli.mass
	heli.set_cabin_payload_mass_kg(240.0)
	heli.set_rig_mass_kg(65.0)
	assert_almost_eq(heli.mass, base_mass + 305.0, 1.0)
	var heavy_roc := Aerodynamics.compute_target_vsi(1.0, heli.spec, 1620.0, 0.0, heli.mass)
	assert_lt(heavy_roc, h125_hover, "Extra payload/rig mass must reduce climb rate")

	# Live physics check of 50% precision lowering (~-6.5 m/s) and full descent (< -11.5 m/s).
	heli.set_cabin_payload_mass_kg(0.0)
	heli.set_rig_mass_kg(0.0)
	heli.set_throttle_command(-0.50)
	for _i in range(150):
		await get_tree().physics_frame
	assert_almost_eq(heli.linear_velocity.y, -6.5, 0.8)

	heli.set_throttle_command(-1.0)
	for _i in range(150):
		await get_tree().physics_frame
	assert_lt(heli.linear_velocity.y, -11.5, "Full collective-down must descend < -11.5 m/s")


func test_live_physics_forward_climb_at_valley_and_altitude() -> void:
	for alt_m in [1620.0, 3000.0]:
		var heli := _spawn_h125(alt_m)
		await get_tree().physics_frame
		heli.set_throttle_command(1.0)
		heli.cyclic_input = Vector2(0.0, 1.0)
		for _i in range(180):
			await get_tree().physics_frame
		assert_gt(
			heli.linear_velocity.y,
			8.5,
			"Forward+climb VSI must exceed 8.5 m/s at %.0f m" % alt_m,
		)
		assert_gt(
			heli.airspeed_kmh,
			60.0,
			"Forward+climb airspeed must exceed 60 km/h at %.0f m" % alt_m,
		)
		assert_lt(
			heli.torque_pct,
			96.0,
			"Normal forward+climb torque must stay < 96%% at %.0f m" % alt_m,
		)
