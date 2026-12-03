extends GutTest
## Cross-component v0.3.0 integration tests for AirZermattMain.


func test_main_v030_stylized_boot_and_pause_day_night_quality_wiring() -> void:
	var main := AirZermattMain.new()
	add_child_autofree(main)
	await get_tree().process_frame

	assert_true(SteamControllerMapper.is_installed())
	assert_eq(main.active_world_name, AirZermattMain.WORLD_STYLIZED)
	assert_not_null(main.stylized_world)
	assert_not_null(main.stylized_world.day_night_controller)
	assert_not_null(main.stylized_world.transit_animator)
	assert_not_null(main.flight_hud)
	assert_false(main.flight_hud.visible, "HUD hidden in DIORAMA on boot")

	var dnc := main.stylized_world.day_night_controller
	assert_eq(main.pause_menu.day_night_controller, dnc)
	assert_eq(main.pause_menu.world_loader, main.stylized_world)

	# PauseMenu Day/Night controls -> DayNightController -> CockpitInstruments clock.
	main.pause_menu.set_paused(true)
	var night_btn := main.pause_menu.find_child(
		"TimePresetNightButton", true, false
	) as Button
	night_btn.pressed.emit()
	assert_almost_eq(dnc.time_of_day_hours, 23.0, 0.01)
	assert_gt(dnc.night_factor, 0.9)
	assert_almost_eq(main.instruments._local_time_hours, 23.0, 0.05)

	var tp_btn := main.pause_menu.find_child("TimePassingButton", true, false) as Button
	tp_btn.pressed.emit()
	assert_false(dnc.time_passing)

	var s240_btn := main.pause_menu.find_child("Speed240xButton", true, false) as Button
	s240_btn.pressed.emit()
	assert_almost_eq(dnc.time_scale, 240.0, 0.01)

	# PauseMenu Graphics Quality -> StylizedWorldLoader & DayNightController.
	var high_btn := main.pause_menu.find_child("QualityHighButton", true, false) as Button
	high_btn.pressed.emit()
	assert_eq(main.stylized_world.get_graphics_quality(), DayNightController.QUALITY_HIGH)
	assert_eq(dnc.get_graphics_quality(), DayNightController.QUALITY_HIGH)

	var ultra_btn := main.pause_menu.find_child("QualityUltraButton", true, false) as Button
	ultra_btn.pressed.emit()
	assert_eq(main.stylized_world.get_graphics_quality(), DayNightController.QUALITY_ULTRA_RTX)
	main.pause_menu.set_paused(false)


func test_main_cockpit_switch_raycast_and_per_camera_hud_agl() -> void:
	var main := AirZermattMain.new()
	add_child_autofree(main)
	await get_tree().process_frame

	# GTN 750Xi landmarks populated from StylizedWorldLoader.
	assert_gt(main.instruments._landmarks.size(), 0)

	# Dispatching a job updates active target on CockpitInstruments.
	main.winch_controller.dispatch_job(2)
	main._process(0.016)
	assert_true(main.instruments._has_active_target)

	# Camera mode strict HUD visibility & high-altitude AGL terrain query.
	main.camera_rig.set_mode(CameraRig.Mode.TAIL_CHASE)
	assert_true(main.flight_hud.visible)
	assert_true(main.flight_hud.terrain_height_query.is_valid())
	main.heli.freeze = true
	main.heli.global_position = Vector3(
		main.stylized_world.heliport_position.x,
		main.stylized_world.heliport_position.y + 450.0,
		main.stylized_world.heliport_position.z,
	)
	await get_tree().physics_frame
	await get_tree().physics_frame
	main.flight_hud._process(0.016)
	var radar_txt := main.flight_hud.get_radar_label().text
	assert_gt(main.heli.agl_m, 290.0, "Heli agl_m should exceed ray range: %s" % radar_txt)
	assert_true(
		"450" in radar_txt or "449" in radar_txt or "451" in radar_txt,
		"Got radar: %s" % radar_txt,
	)

	# Cockpit mode hides 2D HUD and allows Alt+Click 3D switch toggle without CabinCollider block.
	main.camera_rig.set_mode(CameraRig.Mode.COCKPIT)
	assert_false(main.flight_hud.visible)
	main.camera_rig._process(0.016)
	await get_tree().physics_frame

	var sw_node := main.instruments.find_child("Switch_searchlight", true, false) as Node3D
	assert_not_null(sw_node)
	var vp_size := main.camera_rig.camera.get_viewport().get_visible_rect().size
	if vp_size.x >= 10.0:
		var sp := main.camera_rig.camera.unproject_position(sw_node.global_position)
		assert_true(main.camera_rig.try_cockpit_interact_at(sp))
	else:
		assert_true(main.instruments.toggle_switch_by_name("searchlight"))
	assert_true(main.heli.searchlight_enabled)
	assert_true(main.instruments.get_switch_state("searchlight"))

	# Hoist switch + Jettison 3D switch wiring.
	assert_true(main.instruments.toggle_switch_by_name("hoist"))
	assert_false(main.heli.hoist_enabled)
	assert_true(main.instruments.toggle_switch_by_name("nvg"))
	assert_true(main.heli.nvg_enabled)
	assert_true(main.instruments.toggle_switch_by_name("jettison"))
