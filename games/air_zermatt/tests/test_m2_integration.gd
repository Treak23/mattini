extends GutTest
## Integration tests for M2 WinchController wired onto M1 main scene, HeliBody, CameraRig & UI.


func test_main_wires_winch_controller_and_kneeboard_dispatchers() -> void:
	var main_scene := ResourceLoader.load("res://scenes/main.tscn") as PackedScene
	var main := main_scene.instantiate() as AirZermattMain
	add_child_autofree(main)
	await get_tree().process_frame

	assert_not_null(main.winch_controller)
	assert_not_null(main.winch_controller.sling_rig)
	assert_not_null(main.winch_controller.hoist_rig)
	assert_not_null(main.winch_controller.mission_spawner)

	# Kneeboard has 4 clickable job dispatcher buttons
	var buttons := main.kneeboard.get_dispatch_buttons()
	assert_eq(buttons.size(), 4)

	# Dispatch Job 3 (25 m Construction Longline)
	main.winch_controller.dispatch_job(3)
	await get_tree().physics_frame
	assert_eq(main.winch_controller.active_rig, main.winch_controller.sling_rig)
	assert_almost_eq(main.winch_controller.active_rig.get_cable_length_m(), 25.0, 0.2)
	var tower := main.winch_controller.mission_spawner.get_active_cargo()
	assert_not_null(tower)
	assert_almost_eq(tower.mass, 800.0, 0.1)

	# Hook tower onto belly sling at taut 25 m length and step Jolt physics
	var pad_pos := main.heli.spawn_transform.origin
	main.heli.read_player_input = false
	main.heli.global_position = pad_pos + Vector3(0.0, 32.0, 0.0)
	main.heli.set_control_inputs(Vector2.ZERO, 0.0, 0.65)
	tower.global_position = pad_pos + Vector3(0.0, 4.8, 0.0)
	main.winch_controller.active_rig.hook_load(tower, 25.0)

	for _i in range(20):
		await get_tree().physics_frame
	assert_gt(main.heli.cable_tension_n, 1000.0)
	assert_almost_eq(main.heli.cable_length_m, 25.0, 0.2)

	# Dispatch Job 4 (Side Hoist Rescue) attaches medic/stretcher on side hoist
	main.winch_controller.dispatch_job(4)
	await get_tree().physics_frame
	assert_eq(main.winch_controller.active_rig, main.winch_controller.hoist_rig)
	assert_true(main.winch_controller.hoist_rig.has_load())
	assert_almost_eq(main.winch_controller.hoist_rig.active_load.mass, 180.0, 0.1)
