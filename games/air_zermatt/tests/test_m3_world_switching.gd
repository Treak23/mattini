extends GutTest
## Integration tests for M1-M3 seamless dual-world booting, F2/Kneeboard switching,
## and M2 winch/job mechanics in both Stylized Zermatt Valley and Proving Ground.


func test_main_boots_stylized_zermatt_and_switches_via_f2_and_kneeboard() -> void:
	var main_scene := ResourceLoader.load("res://scenes/main.tscn") as PackedScene
	var main := main_scene.instantiate() as AirZermattMain
	add_child_autofree(main)
	await get_tree().process_frame

	assert_true(main.has_stylized_manifest)
	assert_eq(main.active_world_name, AirZermattMain.WORLD_STYLIZED)
	assert_not_null(main.stylized_world)
	assert_eq(main.stylized_world.get_parent(), main)
	assert_almost_eq(main.heli.global_position.x, 1371.77, 0.25)
	assert_almost_eq(main.heli.global_position.y, 1620.67, 0.25)
	assert_almost_eq(main.heli.global_position.z, -1574.69, 0.25)

	# Switch to Proving Ground via F2 (`world_switch` action)
	var f2_ev := InputEventAction.new()
	f2_ev.action = "world_switch"
	f2_ev.pressed = true
	main._unhandled_input(f2_ev)
	await get_tree().process_frame

	assert_eq(main.active_world_name, AirZermattMain.WORLD_PROVING_GROUND)
	assert_eq(main.proving_ground.get_parent(), main)
	assert_null(main.stylized_world.get_parent())
	assert_almost_eq(main.heli.global_position.x, 0.0, 0.2)
	assert_almost_eq(main.heli.global_position.y, 1620.12, 0.2)
	assert_almost_eq(main.heli.global_position.z, 0.0, 0.2)

	# Switch back to Stylized Zermatt Valley via Kneeboard button
	var switch_btn := main.kneeboard.get_world_switch_button()
	assert_not_null(switch_btn)
	assert_false(switch_btn.disabled)
	switch_btn.pressed.emit()
	await get_tree().process_frame

	assert_eq(main.active_world_name, AirZermattMain.WORLD_STYLIZED)
	assert_eq(main.stylized_world.get_parent(), main)
	assert_null(main.proving_ground.get_parent())
	assert_almost_eq(main.heli.global_position.x, 1371.77, 0.25)


func test_main_falls_back_to_proving_ground_when_manifest_missing() -> void:
	var main := AirZermattMain.new()
	main.manifest_path = "res://assets/generated/__missing_manifest__.json"
	add_child_autofree(main)
	await get_tree().process_frame

	assert_false(main.has_stylized_manifest)
	assert_eq(main.active_world_name, AirZermattMain.WORLD_PROVING_GROUND)
	assert_null(main.stylized_world)
	assert_not_null(main.proving_ground)
	assert_almost_eq(main.heli.global_position.x, 0.0, 0.2)
	assert_almost_eq(main.heli.global_position.y, 1620.12, 0.2)

	var switch_btn := main.kneeboard.get_world_switch_button()
	assert_not_null(switch_btn)
	assert_true(switch_btn.disabled)


func test_all_four_jobs_work_in_both_stylized_zermatt_and_proving_ground() -> void:
	var main_scene := ResourceLoader.load("res://scenes/main.tscn") as PackedScene
	var main := main_scene.instantiate() as AirZermattMain
	add_child_autofree(main)
	await get_tree().process_frame

	for world_id in [AirZermattMain.WORLD_STYLIZED, AirZermattMain.WORLD_PROVING_GROUND]:
		assert_true(main.switch_to_world(world_id))
		await get_tree().physics_frame
		main.heli.read_player_input = false

		# Job 1: VIP Tour
		main.winch_controller.dispatch_job(1)
		await get_tree().physics_frame
		assert_eq(main.winch_controller.mission_spawner.jobs.active_job, 1)
		assert_null(main.winch_controller.mission_spawner.get_active_cargo())

		# Job 2: Hut Supply (350 kg)
		main.winch_controller.dispatch_job(2)
		await get_tree().physics_frame
		var supply := main.winch_controller.mission_spawner.get_active_cargo()
		assert_not_null(supply)
		assert_almost_eq(supply.mass, 350.0, 0.1)

		# Job 3: 25 m Construction Longline (800 kg)
		main.winch_controller.dispatch_job(3)
		await get_tree().physics_frame
		var tower := main.winch_controller.mission_spawner.get_active_cargo()
		assert_not_null(tower)
		assert_almost_eq(tower.mass, 800.0, 0.1)
		assert_almost_eq(main.winch_controller.active_rig.get_cable_length_m(), 25.0, 0.2)

		# Job 4: Side-Hoist Rescue (180 kg)
		main.winch_controller.dispatch_job(4)
		await get_tree().physics_frame
		assert_eq(main.winch_controller.active_rig, main.winch_controller.hoist_rig)
		assert_true(main.winch_controller.hoist_rig.has_load())
		assert_almost_eq(main.winch_controller.hoist_rig.active_load.mass, 180.0, 0.1)
