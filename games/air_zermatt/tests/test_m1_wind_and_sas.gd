extends GutTest


func _spawn_test_pad_and_heli(sas_on: bool) -> Dictionary:
	var pad := StaticBody3D.new()
	var col := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(120.0, 2.0, 120.0)
	col.shape = box
	col.position = Vector3(0.0, 1619.0, 0.0)
	pad.add_child(col)
	add_child_autofree(pad)

	var scene := ResourceLoader.load("res://scenes/helicopters/h125.tscn") as PackedScene
	var heli := scene.instantiate() as HeliBody
	heli.read_player_input = false
	heli.sas_enabled = sas_on
	heli.position = Vector3(0.0, 1620.1, 0.0)
	add_child_autofree(heli)
	return {"pad": pad, "heli": heli}


func test_wind_field_deterministic_and_slope_deflection() -> void:
	var wf := WindField.new()
	wf.set_terrain_sampler(func(x: float, _z: float) -> float: return 1600.0 + x * 0.5)
	var w1 := wf.sample_wind(Vector3(100.0, 1700.0, -200.0), 1.5)
	var w2 := wf.sample_wind(Vector3(100.0, 1700.0, -200.0), 1.5)
	assert_eq(w1, w2)
	# Positive x wind blowing up positive x slope near ridge -> positive updraft.
	assert_gt(w1.y, 0.5)

	wf.set_terrain_sampler(func(x: float, _z: float) -> float: return 1600.0 - x * 0.5)
	var lee := wf.sample_wind(Vector3(100.0, 1620.0, -200.0), 1.5)
	assert_lt(lee.y, -0.5)


func test_heli_takeoff_cyclic_directions_and_reset() -> void:
	var setup := _spawn_test_pad_and_heli(true)
	var heli: HeliBody = setup["heli"]
	await get_tree().physics_frame

	# Hover lift off.
	heli.set_control_inputs(Vector2.ZERO, 0.0, 0.88)
	for _i in 50:
		await get_tree().physics_frame
	assert_gt(heli.global_position.y, 1622.0)

	# Forward cyclic (+Y input -> forward -Z movement, nose down pitch).
	var z_before := heli.global_position.z
	heli.set_control_inputs(Vector2(0.0, 0.85), 0.0, 0.68)
	for _i in 60:
		await get_tree().physics_frame
	assert_lt(heli.global_position.z, z_before - 0.8)

	# Right cyclic (+X input -> rightward +X movement).
	var x_before := heli.global_position.x
	heli.set_control_inputs(Vector2(0.85, 0.0), 0.0, 0.72)
	for _i in 45:
		await get_tree().physics_frame
	assert_gt(heli.global_position.x, x_before + 0.5)

	# Reset returns to pad with zero velocity.
	heli.reset_to_pad()
	assert_almost_eq(heli.global_position.y, 1620.1, 0.05)
	assert_almost_eq(heli.linear_velocity.length(), 0.0, 0.01)


func test_yaw_left_turns_nose_toward_west() -> void:
	var setup := _spawn_test_pad_and_heli(true)
	var heli: HeliBody = setup["heli"]
	heli.global_position = Vector3(0.0, 1750.0, 0.0)
	await get_tree().physics_frame
	heli.set_control_inputs(Vector2.ZERO, -1.0, 0.58)
	for _i in 30:
		await get_tree().physics_frame
	var fwd := -heli.global_basis.z
	assert_lt(fwd.x, -0.1, "Left yaw pedal must turn nose toward -X")


func test_sas_damps_angular_velocity_faster_than_pro_mode() -> void:
	var setup_sas := _spawn_test_pad_and_heli(true)
	var heli_sas: HeliBody = setup_sas["heli"]
	heli_sas.global_position = Vector3(-40.0, 1750.0, 0.0)
	heli_sas.set_control_inputs(Vector2.ZERO, 0.0, 0.58)
	heli_sas.angular_velocity = Vector3(0.0, 0.0, 1.5)

	var setup_pro := _spawn_test_pad_and_heli(false)
	var heli_pro: HeliBody = setup_pro["heli"]
	heli_pro.global_position = Vector3(40.0, 1750.0, 0.0)
	heli_pro.set_control_inputs(Vector2.ZERO, 0.0, 0.58)
	heli_pro.angular_velocity = Vector3(0.0, 0.0, 1.5)

	for _i in 20:
		await get_tree().physics_frame

	assert_lt(absf(heli_sas.angular_velocity.z), absf(heli_pro.angular_velocity.z))


func test_external_cable_hook_and_mount_positions() -> void:
	var setup := _spawn_test_pad_and_heli(true)
	var heli: HeliBody = setup["heli"]
	await get_tree().physics_frame

	var belly_pos := heli.get_mount_global_position("belly")
	var side_pos := heli.get_mount_global_position("side")
	assert_true(belly_pos.is_finite())
	assert_true(side_pos.is_finite())
	assert_gt(side_pos.x - belly_pos.x, 0.8)

	heli.apply_external_cable_force(Vector3(0.0, -2500.0, 0.0), belly_pos)
	heli.set_cable_readout(22.5, 2500.0)
	var tel := heli.get_telemetry()
	assert_almost_eq(float(tel["cable_length_m"]), 22.5, 0.01)
