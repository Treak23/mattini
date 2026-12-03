extends GutTest
## v0.2.0 verification tests: Inertia, Auto-Hover, PD Cyclic, Side-Hoist, Tail Blur & Audio.


func _spawn_hover_heli(sas_on: bool, alt_m: float = 1850.0) -> HeliBody:
	var scene := ResourceLoader.load("res://scenes/helicopters/h125.tscn") as PackedScene
	var heli := scene.instantiate() as HeliBody
	heli.read_player_input = false
	heli.sas_enabled = sas_on
	heli.position = Vector3(0.0, alt_m, 0.0)
	add_child_autofree(heli)
	heli.set_throttle_command(0.0)
	return heli


func test_heli_body_explicit_inertia_and_tail_rotor_blur_disc() -> void:
	var heli := _spawn_hover_heli(true)
	await get_tree().process_frame

	assert_eq(heli.inertia, Vector3(3800.0, 5400.0, 4200.0))

	var tail_sock := heli.get_node_or_null("TailRotorSocket") as Node3D
	assert_not_null(tail_sock)
	var blur_disc := tail_sock.get_node_or_null("TailRotorBlurDisc") as MeshInstance3D
	assert_not_null(blur_disc, "TailRotorBlurDisc must exist under TailRotorSocket")
	assert_not_null(blur_disc.mesh)

	var tail_blades := tail_sock.get_node_or_null("TailRotorBlades") as MeshInstance3D
	assert_not_null(tail_blades)
	var tmat := tail_blades.mesh.surface_get_material(0) as StandardMaterial3D
	assert_eq(tmat.transparency, BaseMaterial3D.TRANSPARENCY_ALPHA)

	await get_tree().physics_frame
	var rot_before := tail_sock.rotation.x
	await get_tree().physics_frame
	var delta_rot := absf(wrapf(tail_sock.rotation.x - rot_before, -PI, PI))
	assert_gt(delta_rot, 0.25, "Tail rotor should spin at non-aliasing 22.7 rad/s")


func test_auto_hover_collective_neutral_climb_descend_and_pad_settle() -> void:
	var heli := _spawn_hover_heli(true, 1850.0)
	await get_tree().physics_frame

	# Neutral throttle (0.0) settles to auto-hover (~0.0 m/s vertical speed).
	heli.set_throttle_command(0.0)
	for _i in range(180):
		await get_tree().physics_frame
	assert_lt(absf(heli.linear_velocity.y), 0.4, "Auto-hover must hold |vy| < 0.4 m/s")

	# Full climb (+1.0) climbs briskly (> 5 m/s).
	heli.set_throttle_command(1.0)
	for _i in range(180):
		await get_tree().physics_frame
	assert_gt(heli.linear_velocity.y, 5.0, "Full collective up must climb > 5 m/s")

	# Full descent (-1.0) descends briskly (< -4 m/s).
	heli.set_throttle_command(-1.0)
	for _i in range(180):
		await get_tree().physics_frame
	assert_lt(heli.linear_velocity.y, -4.0, "Full collective down must descend < -4 m/s")

	# On-pad idle settles collective cleanly toward 0.08.
	var pad := StaticBody3D.new()
	var col := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(80.0, 2.0, 80.0)
	col.shape = box
	col.position = Vector3(0.0, 1619.0, 0.0)
	pad.add_child(col)
	add_child_autofree(pad)

	heli.global_transform = Transform3D(Basis.IDENTITY, Vector3(0.0, 1620.1, 0.0))
	heli.linear_velocity = Vector3.ZERO
	heli.angular_velocity = Vector3.ZERO
	heli.set_throttle_command(0.0)
	for _i in range(60):
		await get_tree().physics_frame
	assert_lt(heli.collective, 0.12, "Grounded heli at neutral throttle must settle collective")


func test_sas_on_pd_attitude_cruise_speed_and_anti_flip() -> void:
	var heli := _spawn_hover_heli(true, 1850.0)
	await get_tree().physics_frame

	# Settle briefly in auto-hover, then hold full forward cyclic for 15 s (900 frames).
	heli.set_throttle_command(0.0)
	for _i in range(30):
		await get_tree().physics_frame

	heli.cyclic_input = Vector2(0.0, 1.0)
	var max_pitch_deg := 0.0
	var min_up_y := 1.0
	for _i in range(900):
		await get_tree().physics_frame
		var fwd := -heli.global_basis.z
		var pitch_deg := absf(rad_to_deg(asin(clampf(fwd.y, -1.0, 1.0))))
		max_pitch_deg = maxf(max_pitch_deg, pitch_deg)
		min_up_y = minf(min_up_y, heli.global_basis.y.y)

	assert_gt(heli.airspeed_kmh, 225.0, "Full W for 15 s must exceed 225 km/h")
	assert_lt(heli.airspeed_kmh, heli.spec.vne_kmh, "Cruise must remain below Vne 287 km/h")
	assert_lt(max_pitch_deg, 38.0, "SAS ON PD pitch must never exceed 38 deg")
	assert_gt(min_up_y, 0.75, "SAS ON must never invert")

	# Releasing cyclic crisply self-levels.
	heli.cyclic_input = Vector2.ZERO
	for _i in range(90):
		await get_tree().physics_frame
	assert_gt(heli.global_basis.y.y, 0.98, "Releasing cyclic must self-level")


func test_sas_off_restoring_guard_recovers_past_55_deg() -> void:
	var heli := _spawn_hover_heli(false, 1950.0)
	await get_tree().physics_frame
	heli.global_basis = Basis(Vector3.BACK, deg_to_rad(75.0))
	heli.cyclic_input = Vector2.ZERO
	heli.set_throttle_command(0.0)
	for _i in range(120):
		await get_tree().physics_frame
	assert_gt(heli.global_basis.y.y, 0.75, "SAS OFF restoring protection must prevent stuck inversion")


func test_side_hoist_180kg_rescue_load_bank_under_4_deg() -> void:
	var heli := _spawn_hover_heli(true, 1850.0)
	await get_tree().physics_frame

	var rig := WinchRig.new()
	rig.rig_type = WinchRig.RigType.SIDE_HOIST
	rig.heli_body = heli
	add_child_autofree(rig)

	var medic := CargoLoad.create(LoadMeshBuilder.LoadType.RESCUE_MEDIC_STRETCHER)
	medic.position = heli.get_mount_global_position("side_hoist") + Vector3(0.0, -3.0, 0.0)
	add_child_autofree(medic)
	rig.hook_load(medic, 3.0)

	var max_roll_deg := 0.0
	for _i in range(180):
		rig.step_rig(1.0 / 60.0)
		await get_tree().physics_frame
		var roll_deg := absf(rad_to_deg(atan2(-heli.global_basis.x.y, heli.global_basis.y.y)))
		max_roll_deg = maxf(max_roll_deg, roll_deg)

	assert_lt(max_roll_deg, 4.0, "180 kg side-hoist load must bank < 4 deg")
	assert_lt(absf(heli.linear_velocity.y), 0.8, "Auto-hover must compensate vertical cable load")
	assert_gt(rig.get_mount_local_offset().x, 1.0, "Visual mount stays at SideHoistSocket")


func test_heli_audio_synth_static_free_44k_and_pause_fade() -> void:
	var synth := HeliAudioSynth.new()
	add_child_autofree(synth)
	await get_tree().process_frame

	assert_eq(synth.process_mode, Node.PROCESS_MODE_ALWAYS)
	assert_almost_eq(synth.get_mix_rate(), 44100.0, 0.1)
	assert_almost_eq(synth.get_buffer_length(), 0.18, 0.001)

	# Verify synthesized rotor thump is low-passed (small step delta, no white-noise spikes).
	var prev := synth.synthesize_frame(0.55, 1.0, 0.0, 20.0, 50.0)
	var sum_sq_diff := 0.0
	var count := 400
	for _i in range(count):
		var cur := synth.synthesize_frame(0.55, 1.0, 0.0, 20.0, 50.0)
		assert_true(is_finite(cur))
		assert_lte(absf(cur), 0.85)
		var d := cur - prev
		sum_sq_diff += d * d
		prev = cur
	var rms_diff := sqrt(sum_sq_diff / float(count))
	assert_lt(rms_diff, 0.05, "Low-passed synth must not contain unfiltered white-noise jumps")

	# Verify muted & paused fade-to-silence.
	synth.set_muted(true)
	for _i in range(15):
		synth._process(0.05)
	assert_lt(synth.get_output_gain(), 0.01)

	synth.set_muted(false)
	for _i in range(15):
		synth._process(0.05)
	assert_gt(synth.get_output_gain(), 0.99)

	get_tree().paused = true
	for _i in range(15):
		synth._process(0.05)
	assert_lt(synth.get_output_gain(), 0.01)
	get_tree().paused = false


func test_load_mesh_builder_glb_paths_and_all_loads() -> void:
	var types := [
		LoadMeshBuilder.LoadType.SUPPLY_NET,
		LoadMeshBuilder.LoadType.CONCRETE_BUCKET,
		LoadMeshBuilder.LoadType.STEEL_LIFT_TOWER,
		LoadMeshBuilder.LoadType.RESCUE_MEDIC_STRETCHER,
	]
	for t in types:
		assert_true(LoadMeshBuilder.get_load_glb_path(t).ends_with(".glb"))
		var m := LoadMeshBuilder.build_load_mesh(t)
		assert_not_null(m)
		assert_gt(m.get_surface_count(), 0)
