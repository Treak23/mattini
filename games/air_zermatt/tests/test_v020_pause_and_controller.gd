extends GutTest
## v0.2.0 tests for InputMap separation, PauseMenu without input lock, CameraRig, and Kneeboard.


func test_v020_project_settings_and_input_map() -> void:
	assert_eq(str(ProjectSettings.get_setting("application/config/version")), "0.4.0")
	assert_eq(
		int(ProjectSettings.get_setting("rendering/lights_and_shadows/directional_shadow/size")),
		8192
	)

	var look_specs := {
		"cam_look_left": [2, -1.0],
		"cam_look_right": [2, 1.0],
		"cam_look_up": [3, -1.0],
		"cam_look_down": [3, 1.0],
	}
	for action in look_specs.keys():
		assert_true(InputMap.has_action(action), "Missing %s" % action)
		assert_almost_eq(InputMap.action_get_deadzone(action), 0.18, 0.02)
		var spec: Array = look_specs[action]
		var found_motion := false
		for ev in InputMap.action_get_events(action):
			if ev is InputEventJoypadMotion:
				assert_eq(ev.device, -1, "%s must listen to all devices" % action)
				if ev.axis == int(spec[0]) and is_equal_approx(ev.axis_value, float(spec[1])):
					found_motion = true
		assert_true(found_motion, "Expected right-stick motion event on %s" % action)

	var hook_joy := _joy_buttons_for("hook_action")
	var jettison_joy := _joy_buttons_for("jettison_action")
	assert_has(hook_joy, JOY_BUTTON_A)
	assert_has(jettison_joy, JOY_BUTTON_X)
	for btn in hook_joy:
		assert_false(jettison_joy.has(btn), "hook_action and jettison_action share joy button")

	assert_has(_joy_buttons_for("reset_heli"), JOY_BUTTON_DPAD_RIGHT)
	assert_has(_joy_buttons_for("pause"), JOY_BUTTON_START)
	assert_has(_joy_buttons_for("cam_cycle"), JOY_BUTTON_BACK)
	assert_has(_joy_buttons_for("kneeboard_hold"), JOY_BUTTON_Y)
	assert_has(_joy_buttons_for("yaw_left"), JOY_BUTTON_LEFT_SHOULDER)
	assert_has(_joy_buttons_for("yaw_right"), JOY_BUTTON_RIGHT_SHOULDER)
	assert_has(_joy_buttons_for("cam_recenter"), JOY_BUTTON_RIGHT_STICK)
	assert_gt(InputMap.action_get_events("world_switch").size(), 0)


func test_pause_menu_toggles_cleanly_without_locking_input() -> void:
	var menu := PauseMenu.new()
	add_child_autofree(menu)
	await get_tree().process_frame

	assert_eq(menu.layer, 20)
	assert_eq(menu.process_mode, Node.PROCESS_MODE_ALWAYS)
	assert_false(menu.is_paused)
	assert_false(get_tree().paused)

	var required_buttons := [
		"ResumeButton",
		"ResetButton",
		"SwitchWorldButton",
		"SasToggleButton",
		"MusicToggleButton",
		"MusicVolumeSlider",
		"SfxToggleButton",
		"SfxVolumeSlider",
		"QuitButton",
	]
	for btn_name in required_buttons:
		assert_not_null(menu.find_child(btn_name, true, false), "Missing %s" % btn_name)
	assert_not_null(menu.find_child("JoypadStatusLabel", true, false))
	assert_not_null(menu.find_child("BindingsLabel", true, false))

	var pause_ev := InputEventAction.new()
	pause_ev.action = "pause"
	pause_ev.pressed = true
	menu.get_viewport().push_input(pause_ev)
	await get_tree().process_frame

	assert_true(menu.is_paused)
	assert_true(get_tree().paused)
	var backdrop := menu.get_node("PauseBackdrop") as Control
	assert_true(backdrop.visible)
	var resume_btn := menu.find_child("ResumeButton", true, false) as Button
	assert_true(resume_btn.has_focus(), "ResumeButton must grab focus when opened")

	# Pressing pause again while paused must unpause cleanly without freezing input.
	var unpause_ev := InputEventAction.new()
	unpause_ev.action = "pause"
	unpause_ev.pressed = true
	menu.get_viewport().push_input(unpause_ev)
	await get_tree().process_frame

	assert_false(menu.is_paused)
	assert_false(get_tree().paused)
	assert_false(backdrop.visible)


func test_pause_menu_buttons_emit_signals_and_restore_flight() -> void:
	var menu := PauseMenu.new()
	add_child_autofree(menu)
	await get_tree().process_frame

	watch_signals(menu)

	menu.set_paused(true)
	assert_true(get_tree().paused)
	var resume_btn := menu.find_child("ResumeButton", true, false) as Button
	resume_btn.pressed.emit()
	assert_signal_emitted(menu, "resume_requested")
	assert_false(get_tree().paused)

	menu.set_paused(true)
	var reset_btn := menu.find_child("ResetButton", true, false) as Button
	reset_btn.pressed.emit()
	assert_signal_emitted(menu, "reset_requested")
	assert_false(get_tree().paused)

	menu.set_paused(true)
	var switch_btn := menu.find_child("SwitchWorldButton", true, false) as Button
	switch_btn.pressed.emit()
	assert_signal_emitted(menu, "world_switch_requested")
	assert_false(get_tree().paused)

	var sas_btn := menu.find_child("SasToggleButton", true, false) as Button
	sas_btn.pressed.emit()
	assert_signal_emitted(menu, "sas_toggle_requested")

	var music_btn := menu.find_child("MusicToggleButton", true, false) as Button
	music_btn.pressed.emit()
	assert_signal_emitted_with_parameters(menu, "music_enabled_changed", [false])
	music_btn.pressed.emit()
	assert_signal_emitted_with_parameters(menu, "music_enabled_changed", [true])

	var music_slider := menu.find_child("MusicVolumeSlider", true, false) as HSlider
	music_slider.value = 45.0
	assert_signal_emitted_with_parameters(menu, "music_volume_changed", [0.45])

	var sfx_btn := menu.find_child("SfxToggleButton", true, false) as Button
	sfx_btn.pressed.emit()
	assert_signal_emitted_with_parameters(menu, "sfx_enabled_changed", [false])
	assert_signal_emitted_with_parameters(menu, "audio_muted_changed", [true])
	sfx_btn.pressed.emit()
	assert_signal_emitted_with_parameters(menu, "sfx_enabled_changed", [true])
	assert_signal_emitted_with_parameters(menu, "audio_muted_changed", [false])

	var sfx_slider := menu.find_child("SfxVolumeSlider", true, false) as HSlider
	sfx_slider.value = 60.0
	assert_signal_emitted_with_parameters(menu, "sfx_volume_changed", [0.60])
	menu.set_audio_muted(false)

	var quit_btn := menu.find_child("QuitButton", true, false) as Button
	quit_btn.pressed.emit()
	assert_signal_emitted(menu, "quit_requested")


func test_camera_rig_90km_far_and_gamepad_look() -> void:
	var scene := ResourceLoader.load("res://scenes/helicopters/h125.tscn") as PackedScene
	var heli := scene.instantiate() as HeliBody
	heli.read_player_input = false
	heli.position = Vector3(0.0, 1620.0, 0.0)
	add_child_autofree(heli)

	var rig := CameraRig.new()
	rig.target_heli = heli
	add_child_autofree(rig)
	await get_tree().process_frame

	assert_gte(rig.camera.far, 90000.0)

	var yaw_before := rig._orbit_yaw
	Input.action_press("cam_look_right", 1.0)
	await get_tree().process_frame
	await get_tree().process_frame
	Input.action_release("cam_look_right")
	assert_ne(rig._orbit_yaw, yaw_before, "Right stick action must orbit camera")

	# Mouse motion with RMB mask orbits camera cleanly (and captured mode in GUI).
	var yaw_mouse_before := rig._orbit_yaw
	var mm := InputEventMouseMotion.new()
	mm.relative = Vector2(50.0, 0.0)
	mm.button_mask = MOUSE_BUTTON_MASK_RIGHT
	rig._unhandled_input(mm)
	assert_ne(rig._orbit_yaw, yaw_mouse_before, "Mouse motion with RMB must orbit camera")


func test_kneeboard_focus_on_open_and_controls_text() -> void:
	var kb := KneeboardTablet.new()
	add_child_autofree(kb)
	await get_tree().process_frame

	kb.set_forced_open(true)
	await get_tree().process_frame

	var dispatch_btns := kb.get_dispatch_buttons()
	assert_gt(dispatch_btns.size(), 0)
	assert_true(dispatch_btns[0].has_focus(), "First dispatch button must grab focus on open")

	var controls_lbl := kb.find_child("ControlsHelpLabel", true, false) as Label
	assert_not_null(controls_lbl)
	assert_true("Auto-Hover" in controls_lbl.text)
	assert_true("Esc/Start Pause" in controls_lbl.text)


func test_main_wires_pause_menu_and_alpine_environment() -> void:
	var main_scene := ResourceLoader.load("res://scenes/main.tscn") as PackedScene
	var main := main_scene.instantiate() as AirZermattMain
	add_child_autofree(main)
	await get_tree().process_frame

	assert_not_null(main.pause_menu)
	assert_eq(main.pause_menu.get_parent(), main)
	assert_false(main.pause_menu.is_open())
	assert_false(main.kneeboard.is_open())

	# Toggle pause via viewport pause action without locking input
	var ev_pause := InputEventAction.new()
	ev_pause.action = "pause"
	ev_pause.pressed = true
	main.get_viewport().push_input(ev_pause)
	await get_tree().process_frame
	assert_true(main.pause_menu.is_open())
	assert_true(get_tree().paused)

	var ev_unpause := InputEventAction.new()
	ev_unpause.action = "pause"
	ev_unpause.pressed = true
	main.get_viewport().push_input(ev_unpause)
	await get_tree().process_frame
	assert_false(main.pause_menu.is_open())
	assert_false(get_tree().paused)

	# Mute and SAS signals from PauseMenu reach audio_synth and heli
	var sfx_btn := main.pause_menu.find_child("SfxToggleButton", true, false) as Button
	sfx_btn.pressed.emit()
	assert_true(main.audio_synth.muted)
	sfx_btn.pressed.emit()
	assert_false(main.audio_synth.muted)

	var sas_before := main.heli.sas_enabled
	var sas_btn := main.pause_menu.find_child("SasToggleButton", true, false) as Button
	sas_btn.pressed.emit()
	assert_ne(main.heli.sas_enabled, sas_before)
	sas_btn.pressed.emit()
	assert_eq(main.heli.sas_enabled, sas_before)

	# Stylized world uses AgX RTX alpine environment with physical sky or procedural sky
	if main.stylized_world != null:
		var we := main.stylized_world.find_child("AlpineEnvironment", true, false) as WorldEnvironment
		assert_not_null(we)
		assert_eq(we.environment.tonemap_mode, Environment.TONE_MAPPER_AGX)
		assert_not_null(we.environment.sky)
		assert_not_null(we.environment.sky.sky_material)


func _joy_buttons_for(action_name: String) -> Array[int]:
	var out: Array[int] = []
	for ev in InputMap.action_get_events(action_name):
		if ev is InputEventJoypadButton:
			out.append(ev.button_index)
	return out
