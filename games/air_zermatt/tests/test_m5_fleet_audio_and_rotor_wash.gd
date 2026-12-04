extends GutTest
## M5 Slice 4 tests: Fleet-aware HeliAudioSynth, RotorWashVfx, SiteApproachBeacon,
## and FlightHudOverlay NavTargetLabel.


func test_heli_audio_synth_fleet_profiles_spectral_signatures_and_auto_sync() -> void:
	var lama_spec := ResourceLoader.load("res://data/helicopters/lama.tres") as HeliSpec
	var h125_spec := ResourceLoader.load("res://data/helicopters/h125.tres") as HeliSpec
	var h130_spec := ResourceLoader.load("res://data/helicopters/h130.tres") as HeliSpec
	var bell_spec := ResourceLoader.load("res://data/helicopters/bell429.tres") as HeliSpec
	assert_not_null(lama_spec)
	assert_not_null(h125_spec)
	assert_not_null(h130_spec)
	assert_not_null(bell_spec)

	# 1) Lama (~1950 Hz turbine whistle + 358 RPM 3-blade slap) vs H125 baseline.
	var synth_h125 := HeliAudioSynth.new()
	add_child_autofree(synth_h125)
	assert_eq(synth_h125.get_aircraft_profile_id(), "h125")
	assert_eq(synth_h125.get_blade_count(), 3)
	assert_almost_eq(synth_h125.get_rotor_rpm(), 386.0, 0.01)

	var synth_lama := HeliAudioSynth.new()
	add_child_autofree(synth_lama)
	synth_lama.set_aircraft_profile_from_spec(lama_spec)
	assert_eq(synth_lama.get_aircraft_profile_id(), "lama")
	assert_eq(synth_lama.get_blade_count(), 3)
	assert_almost_eq(synth_lama.get_rotor_rpm(), 358.0, 0.01)

	var h125_samples := _capture_synth_samples(synth_h125, 0.50, 1.0, 0.0, 40.0, 55.0, 0.0, 1.0, 4410)
	var lama_samples := _capture_synth_samples(synth_lama, 0.50, 1.0, 0.0, 40.0, 55.0, 0.0, 1.0, 4410)
	var h125_whistle := _goertzel_mag(h125_samples, 1950.0, 44100.0)
	var lama_whistle := _goertzel_mag(lama_samples, 1950.0, 44100.0)
	assert_gt(
		lama_whistle,
		h125_whistle * 5.0 + 0.005,
		"Lama profile must exhibit strong ~1950 Hz turbine whistle harmonic",
	)

	# 2) H130 Fenestron (~310 Hz) replaces low 69.5 Hz open tail-rotor bark.
	var synth_h125_yaw := HeliAudioSynth.new()
	add_child_autofree(synth_h125_yaw)
	synth_h125_yaw.set_aircraft_profile_from_spec(h125_spec)

	var synth_h130_yaw := HeliAudioSynth.new()
	add_child_autofree(synth_h130_yaw)
	synth_h130_yaw.set_aircraft_profile_from_spec(h130_spec)
	assert_eq(synth_h130_yaw.get_aircraft_profile_id(), "h130")

	var h125_yaw_buf := _capture_synth_samples(
		synth_h125_yaw, 0.45, 1.0, 0.0, 20.0, 50.0, 1.0, 1.0, 4410
	)
	var h130_yaw_buf := _capture_synth_samples(
		synth_h130_yaw, 0.45, 1.0, 0.0, 20.0, 50.0, 1.0, 1.0, 4410
	)
	var h125_69 := _goertzel_mag(h125_yaw_buf, 69.5, 44100.0)
	var h130_69 := _goertzel_mag(h130_yaw_buf, 69.5, 44100.0)
	var h125_310 := _goertzel_mag(h125_yaw_buf, 310.0, 44100.0)
	var h130_310 := _goertzel_mag(h130_yaw_buf, 310.0, 44100.0)
	assert_gt(h125_69, h130_69 * 2.5, "H130 Fenestron must suppress open 69.5 Hz tail bark")
	assert_gt(h130_310, h125_310 * 3.0 + 0.005, "H130 Fenestron must emphasize ~310 Hz tone")

	# 3) "bell429" 4-blade 395 RPM -> 26.3 Hz blade-pass fundamental + twin-turbine chorus.
	var synth_bell := HeliAudioSynth.new()
	add_child_autofree(synth_bell)
	synth_bell.set_aircraft_profile_from_spec(bell_spec)
	assert_eq(synth_bell.get_aircraft_profile_id(), "bell429")
	assert_eq(synth_bell.get_blade_count(), 4)
	assert_almost_eq(synth_bell.get_rotor_rpm(), 395.0, 0.01)

	var bell_buf := _capture_synth_samples(synth_bell, 0.55, 1.0, 0.0, 30.0, 60.0, 0.0, 1.0, 8820)
	var bell_26_3 := _goertzel_mag(bell_buf, 26.33, 44100.0)
	var h125_long := _capture_synth_samples(synth_h125, 0.55, 1.0, 0.0, 30.0, 60.0, 0.0, 1.0, 8820)
	var h125_26_3 := _goertzel_mag(h125_long, 26.33, 44100.0)
	assert_gt(
		bell_26_3,
		h125_26_3 * 2.0 + 0.002,
		"4-blade 395 RPM profile must peak at 26.3 Hz blade-pass fundamental",
	)

	# Verify auto-sync from target_heli.spec in _process.
	var scene := ResourceLoader.load("res://scenes/helicopters/h125.tscn") as PackedScene
	var heli := scene.instantiate() as HeliBody
	heli.read_player_input = false
	heli.freeze = true
	add_child_autofree(heli)

	var synth_auto := HeliAudioSynth.new()
	synth_auto.target_heli = heli
	add_child_autofree(synth_auto)
	heli.spec = lama_spec
	synth_auto._process(0.016)
	assert_eq(synth_auto.get_aircraft_profile_id(), "lama")
	assert_almost_eq(synth_auto.get_rotor_rpm(), 358.0, 0.01)

	heli.spec = bell_spec
	synth_auto._process(0.016)
	assert_eq(synth_auto.get_aircraft_profile_id(), "bell429")
	assert_eq(synth_auto.get_blade_count(), 4)


func test_heli_audio_synth_cockpit_warnings_cooldown_hysteresis() -> void:
	var synth := HeliAudioSynth.new()
	add_child_autofree(synth)

	# Normal flight -> no warning.
	assert_eq(synth.step_cockpit_warnings(0.016, 45.0, -1.0, 72.0), "")

	# Low AGL + high sink triggers radar_sink once, then respects cooldown.
	assert_eq(synth.step_cockpit_warnings(0.016, 12.0, -5.2, 40.0), "radar_sink")
	assert_eq(synth.step_cockpit_warnings(0.20, 10.0, -5.5, 40.0), "")
	assert_eq(synth.step_cockpit_warnings(0.50, 10.0, -5.5, 40.0), "")

	# Hysteresis band (-3.0 m/s) does not trigger, and after cooldown expires re-triggers on -4.5.
	assert_eq(synth.step_cockpit_warnings(2.2, 10.0, -3.0, 40.0), "")
	assert_eq(synth.step_cockpit_warnings(0.016, 10.0, -4.5, 40.0), "radar_sink")

	# Over-torque warning + cooldown hysteresis.
	synth.reset_warning_state()
	assert_eq(synth.step_cockpit_warnings(0.016, 80.0, 0.5, 103.5), "over_torque")
	assert_eq(synth.step_cockpit_warnings(0.25, 80.0, 0.5, 104.0), "")
	assert_eq(synth.step_cockpit_warnings(2.40, 80.0, 0.5, 96.0), "")
	assert_eq(synth.step_cockpit_warnings(0.016, 80.0, 0.5, 101.0), "over_torque")


func test_rotor_wash_vfx_pool_agls_intensity_and_snow_dust_switch() -> void:
	var vfx := RotorWashVfx.new()
	add_child_autofree(vfx)
	await get_tree().process_frame

	var puffs := vfx.get_puff_meshes()
	assert_gte(puffs.size(), 12)
	assert_lte(puffs.size(), 16)
	var first_mat := puffs[0].material_override as StandardMaterial3D
	assert_not_null(first_mat)
	assert_true(first_mat.vertex_color_use_as_albedo)
	assert_true(first_mat.vertex_color_is_srgb)
	assert_true(puffs[0].mesh is ArrayMesh)

	# Hidden cleanly above 16.0 m AGL or below 0.16 collective.
	vfx.agl_m = 16.5
	vfx.collective = 0.70
	vfx.step(0.05)
	assert_false(vfx.is_active())
	assert_false(vfx.visible)

	vfx.agl_m = 8.0
	vfx.collective = 0.12
	vfx.step(0.05)
	assert_false(vfx.is_active())
	assert_false(vfx.visible)

	# Active at <= 16.0 m AGL and >= 0.16 collective.
	vfx.agl_m = 12.0
	vfx.collective = 0.40
	vfx.ground_y = 1620.0
	vfx.is_snow = false
	vfx.step(0.05)
	assert_true(vfx.is_active())
	assert_true(vfx.visible)
	assert_eq(vfx.get_active_color(), RotorWashVfx.DUST_COLOR)
	var low_r := vfx.get_ring_radius_m()
	var low_spd := vfx.get_outward_drift_speed_mps()
	var low_scale := vfx.get_puff_scale()

	# Higher intensity (closer to ground + higher collective) expands radius, speed, and scale.
	vfx.agl_m = 2.0
	vfx.collective = 0.90
	vfx.step(0.05)
	assert_gt(vfx.get_ring_radius_m(), low_r)
	assert_gt(vfx.get_outward_drift_speed_mps(), low_spd)
	assert_gt(vfx.get_puff_scale(), low_scale)

	# Snow switch via ground_y >= snowline_elevation_m or is_snow == true.
	vfx.ground_y = 3100.0
	vfx.step(0.05)
	assert_eq(vfx.get_active_color(), RotorWashVfx.SNOW_COLOR)

	vfx.ground_y = 1620.0
	vfx.is_snow = true
	vfx.step(0.05)
	assert_eq(vfx.get_active_color(), RotorWashVfx.SNOW_COLOR)

	vfx.is_snow = false
	vfx.step(0.05)
	assert_eq(vfx.get_active_color(), RotorWashVfx.DUST_COLOR)

	# Follows target_heli X/Z directly at ground_y.
	var scene := ResourceLoader.load("res://scenes/helicopters/h125.tscn") as PackedScene
	var heli := scene.instantiate() as HeliBody
	heli.read_player_input = false
	heli.freeze = true
	heli.position = Vector3(120.0, 1626.0, -85.0)
	add_child_autofree(heli)
	heli.agl_m = 6.0
	heli.collective = 0.62
	vfx.target_heli = heli
	vfx.step(0.05)
	assert_true(vfx.is_active())
	assert_almost_eq(vfx.global_position.x, 120.0, 0.01)
	assert_almost_eq(vfx.global_position.y, 1620.0, 0.01)
	assert_almost_eq(vfx.global_position.z, -85.0, 0.01)


func test_site_approach_beacon_strobe_and_wind_drifted_plume() -> void:
	var beacon := SiteApproachBeacon.new()
	add_child_autofree(beacon)
	await get_tree().process_frame

	var light := beacon.get_strobe_light()
	var lens := beacon.get_strobe_lens()
	var puffs := beacon.get_smoke_puffs()
	assert_not_null(light)
	assert_not_null(lens)
	assert_eq(puffs.size(), 8)
	var pmat := puffs[0].material_override as StandardMaterial3D
	assert_true(pmat.vertex_color_use_as_albedo)
	assert_true(pmat.vertex_color_is_srgb)

	# Strobe pulses over time.
	var min_e := 999.0
	var max_e := -1.0
	for _i in 20:
		beacon.step(0.1)
		min_e = minf(min_e, light.light_energy)
		max_e = maxf(max_e, light.light_energy)
	assert_gt(max_e - min_e, 3.0, "Approach strobe light energy must pulse cleanly")

	# Wind drift follows set_wind_vector.
	beacon.set_wind_vector(Vector3(12.0, 0.0, 0.0))
	beacon.step(0.02)
	var avg_east := _mean_puff_pos(puffs)
	assert_gt(avg_east.x, 10.0, "East wind must drift plume strongly toward +X")
	assert_lt(absf(avg_east.z), 2.0)

	beacon.set_wind_vector(Vector3(-9.0, 0.0, -7.0))
	beacon.step(0.02)
	var avg_nw := _mean_puff_pos(puffs)
	assert_lt(avg_nw.x, -8.0, "West component must drift plume toward -X")
	assert_lt(avg_nw.z, -6.0, "North component must drift plume toward -Z")


func test_flight_hud_overlay_nav_target_and_strict_camera_visibility() -> void:
	var scene := ResourceLoader.load("res://scenes/helicopters/h125.tscn") as PackedScene
	var heli := scene.instantiate() as HeliBody
	heli.read_player_input = false
	heli.freeze = true
	heli.position = Vector3.ZERO
	add_child_autofree(heli)

	var rig := CameraRig.new()
	rig.target_heli = heli
	add_child_autofree(rig)

	var hud := FlightHudOverlay.new()
	add_child_autofree(hud)
	await get_tree().process_frame
	hud.setup(heli, rig)

	# Target 1.8 km at 042 deg relative to North-facing helicopter (Basis.IDENTITY).
	var brg_rad := deg_to_rad(42.0)
	var target_pos := Vector3(sin(brg_rad) * 1800.0, 2800.0, -cos(brg_rad) * 1800.0)
	hud.set_navigation_target(true, target_pos, "Hörnlihütte")
	hud.update_telemetry(heli.get_telemetry())

	# Must remain strictly hidden in DIORAMA and COCKPIT even with nav target set.
	assert_false(hud.visible, "HUD must remain hidden in DIORAMA")
	rig.set_mode(CameraRig.Mode.COCKPIT)
	assert_false(hud.visible, "HUD must remain hidden in COCKPIT")

	rig.set_mode(CameraRig.Mode.TAIL_CHASE)
	assert_true(hud.visible, "HUD must be visible in TAIL_CHASE")
	var nav_lbl := hud.get_nav_target_label()
	assert_not_null(nav_lbl)
	assert_true(nav_lbl.visible)
	assert_eq(nav_lbl.text, "NAV  042° · 1.8 km · Hörnlihütte")

	# Turning helicopter 42 deg clockwise puts target dead ahead (000 deg).
	heli.global_basis = Basis(Vector3.UP, -deg_to_rad(42.0))
	hud.update_telemetry(heli.get_telemetry())
	assert_true(nav_lbl.text.begins_with("NAV  000° · 1.8 km"))

	# Sub-kilometer distance switches to meters.
	heli.global_basis = Basis.IDENTITY
	var close_target := Vector3(0.0, 1700.0, -420.0)
	hud.set_navigation_target(true, close_target, "LZ Base")
	hud.update_telemetry(heli.get_telemetry())
	assert_eq(nav_lbl.text, "NAV  000° · 420 m · LZ Base")

	hud.set_navigation_target(false)
	assert_false(nav_lbl.visible)


func _capture_synth_samples(
	synth: HeliAudioSynth,
	col: float,
	rpm: float,
	vrs: float,
	speed_kmh: float,
	torque: float,
	yaw_in: float,
	g_load: float,
	count: int,
) -> PackedFloat32Array:
	var buf := PackedFloat32Array()
	buf.resize(count)
	for i in range(count):
		buf[i] = synth.synthesize_frame(col, rpm, vrs, speed_kmh, torque, yaw_in, g_load)
	return buf


func _goertzel_mag(samples: PackedFloat32Array, target_hz: float, sample_rate: float) -> float:
	var n := samples.size()
	if n == 0:
		return 0.0
	var omega := TAU * target_hz / sample_rate
	var coeff := 2.0 * cos(omega)
	var q0 := 0.0
	var q1 := 0.0
	var q2 := 0.0
	for i in range(n):
		q0 = coeff * q1 - q2 + samples[i]
		q2 = q1
		q1 = q0
	var power := q1 * q1 + q2 * q2 - q1 * q2 * coeff
	return sqrt(maxf(power, 0.0)) / (float(n) * 0.5)


func _mean_puff_pos(puffs: Array[MeshInstance3D]) -> Vector3:
	var acc := Vector3.ZERO
	for p in puffs:
		acc += p.position
	return acc / float(maxi(puffs.size(), 1))
