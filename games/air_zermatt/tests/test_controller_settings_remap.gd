extends GutTest
## Tests for ControllerSettings persistence, conflict clearing, and PauseMenu remapping.

const TEST_CFG_PATH := "user://test_controller_settings_remap.cfg"


func before_each() -> void:
	ControllerSettings.reset_to_defaults(TEST_CFG_PATH)


func after_each() -> void:
	ControllerSettings.reset_to_defaults(TEST_CFG_PATH)
	if FileAccess.file_exists(TEST_CFG_PATH):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(TEST_CFG_PATH))


func test_default_controller_bindings_and_formatting() -> void:
	ControllerSettings.ensure_defaults_captured()
	assert_eq(
		_btn_idx("cam_cycle"),
		JOY_BUTTON_BACK,
	)
	assert_eq(
		_btn_idx("pause"),
		JOY_BUTTON_START,
	)
	assert_eq(
		_btn_idx("yaw_left"),
		JOY_BUTTON_LEFT_SHOULDER,
	)
	assert_eq(
		_btn_idx("yaw_right"),
		JOY_BUTTON_RIGHT_SHOULDER,
	)
	assert_eq(
		_axis_idx("collective_down"),
		JOY_AXIS_TRIGGER_LEFT,
	)
	assert_eq(
		_axis_idx("collective_up"),
		JOY_AXIS_TRIGGER_RIGHT,
	)
	assert_eq(
		_btn_idx("cam_recenter"),
		JOY_BUTTON_RIGHT_STICK,
	)
	assert_true("Select" in ControllerSettings.format_action_binding("cam_cycle"))
	assert_true("Start" in ControllerSettings.format_action_binding("pause"))
	assert_true("L1" in ControllerSettings.format_action_binding("yaw_left"))
	assert_true("R1" in ControllerSettings.format_action_binding("yaw_right"))


func test_remap_preserves_keyboard_clears_conflicts_and_persists() -> void:
	# Rebind cam_cycle to JOY_BUTTON_A (which was on hook_action) -> hook_action becomes unbound.
	var jb := InputEventJoypadButton.new()
	jb.button_index = JOY_BUTTON_A
	jb.pressed = true
	var cleared := ControllerSettings.set_action_joypad_event("cam_cycle", jb, true)
	assert_has(cleared, "hook_action")
	assert_eq(ControllerSettings.format_action_binding("hook_action"), "[Unbound]")

	# Keyboard C must still be bound on cam_cycle!
	var has_key_c := false
	for ev in InputMap.action_get_events("cam_cycle"):
		if ev is InputEventKey and (ev as InputEventKey).physical_keycode == KEY_C:
			has_key_c = true
	assert_true(has_key_c, "Keyboard binding C must survive joypad remapping")

	# Rebind collective_up to a custom raw axis (Axis 8 +).
	var jm := InputEventJoypadMotion.new()
	jm.axis = 8 as JoyAxis
	jm.axis_value = 0.85
	ControllerSettings.set_action_joypad_event("collective_up", jm, true)
	assert_true(ControllerSettings.has_custom_mapping("collective_up"))

	# Save, reset in memory, then reload from file and verify persisted state.
	assert_eq(ControllerSettings.save_to_file(TEST_CFG_PATH), OK)
	ControllerSettings.reset_to_defaults("")
	assert_eq(_btn_idx("cam_cycle"), JOY_BUTTON_BACK)

	assert_true(ControllerSettings.load_from_file(TEST_CFG_PATH))
	assert_eq(_btn_idx("cam_cycle"), JOY_BUTTON_A)
	assert_eq(
		ControllerSettings.format_action_binding("hook_action"),
		"[Unbound]",
		"Cleared conflict must persist as unbound across reload",
	)
	var reloaded_col := ControllerSettings.get_primary_joypad_event("collective_up")
	assert_true(reloaded_col is InputEventJoypadMotion)
	assert_eq((reloaded_col as InputEventJoypadMotion).axis, 8 as JoyAxis)
	assert_almost_eq((reloaded_col as InputEventJoypadMotion).axis_value, 1.0, 0.01)


func test_pause_menu_controller_settings_ui_listen_capture_cancel_and_reset() -> void:
	var menu := PauseMenu.new()
	menu.controller_settings_path = TEST_CFG_PATH
	add_child_autofree(menu)
	await get_tree().process_frame
	watch_signals(menu)

	menu.set_paused(true)
	await get_tree().process_frame
	assert_false(menu.is_controller_settings_open())

	var open_btn := menu.find_child("ControllerSettingsButton", true, false) as Button
	assert_not_null(open_btn)
	open_btn.pressed.emit()
	assert_true(menu.is_controller_settings_open())
	var panel := menu.get_controller_panel()
	assert_not_null(panel)

	# 1. Start listening on cam_cycle, then cancel with Esc (must NOT unpause).
	var map_cam := menu.find_child("MapBtn_cam_cycle", true, false) as Button
	assert_not_null(map_cam)
	map_cam.pressed.emit()
	assert_eq(panel.get_listening_action(), "cam_cycle")

	var esc_ev := InputEventKey.new()
	esc_ev.physical_keycode = KEY_ESCAPE
	esc_ev.pressed = true
	menu._input(esc_ev)
	assert_eq(panel.get_listening_action(), "")
	assert_true(menu.is_paused, "Esc while listening must cancel capture, not unpause")

	# 2. Listening on pause and pressing JOY_BUTTON_B binds pause without closing menu!
	var map_pause := menu.find_child("MapBtn_pause", true, false) as Button
	map_pause.pressed.emit()
	assert_eq(panel.get_listening_action(), "pause")
	var btn_b := InputEventJoypadButton.new()
	btn_b.device = 0
	btn_b.button_index = JOY_BUTTON_B
	btn_b.pressed = true
	menu._input(btn_b)
	assert_eq(panel.get_listening_action(), "")
	assert_true(menu.is_paused, "Capturing a button for pause must keep menu open")
	assert_signal_emitted(menu, "controller_mappings_changed")
	assert_eq(_btn_idx("pause"), JOY_BUTTON_B)

	# 3. Listening on collective_up with Axis 8 motion captures Axis 8 +.
	var map_col_up := menu.find_child("MapBtn_collective_up", true, false) as Button
	map_col_up.pressed.emit()
	# Sub-threshold motion must be ignored.
	var weak_motion := InputEventJoypadMotion.new()
	weak_motion.device = 0
	weak_motion.axis = 8 as JoyAxis
	weak_motion.axis_value = 0.20
	menu._input(weak_motion)
	assert_eq(panel.get_listening_action(), "collective_up")
	# Full motion captures.
	var strong_motion := InputEventJoypadMotion.new()
	strong_motion.device = 0
	strong_motion.axis = 8 as JoyAxis
	strong_motion.axis_value = 0.92
	menu._input(strong_motion)
	assert_eq(panel.get_listening_action(), "")
	var col_lbl := menu.find_child("BindingLabel_collective_up", true, false) as Label
	assert_true("Axis 8 +" in col_lbl.text)

	# 4. Listening on collective_down with digital trigger (Btn 18) works with Input.get_axis.
	var map_col_dn := menu.find_child("MapBtn_collective_down", true, false) as Button
	map_col_dn.pressed.emit()
	var digi_l2 := InputEventJoypadButton.new()
	digi_l2.device = 0
	digi_l2.button_index = 18 as JoyButton
	digi_l2.pressed = true
	menu._input(digi_l2)
	assert_eq(_btn_idx("collective_down"), 18 as JoyButton)
	Input.action_press("collective_down")
	assert_almost_eq(Input.get_axis("collective_down", "collective_up"), -1.0, 0.01)
	Input.action_release("collective_down")

	# 5. Clear button unbinds sas_toggle.
	var clr_sas := menu.find_child("ClearBtn_sas_toggle", true, false) as Button
	clr_sas.pressed.emit()
	assert_eq(ControllerSettings.format_action_binding("sas_toggle"), "[Unbound]")

	# 6. Reset to Defaults restores everything and closes back cleanly.
	var reset_btn := menu.find_child("ResetControllerDefaultsButton", true, false) as Button
	reset_btn.pressed.emit()
	assert_eq(_btn_idx("pause"), JOY_BUTTON_START)
	assert_eq(_btn_idx("sas_toggle"), JOY_BUTTON_DPAD_LEFT)

	var back_btn := menu.find_child("ControllerBackButton", true, false) as Button
	back_btn.pressed.emit()
	assert_false(menu.is_controller_settings_open())

	# 7. Opening controller settings and sending ui_cancel (not pause) returns to main pause view.
	open_btn.pressed.emit()
	assert_true(menu.is_controller_settings_open())
	var cancel_ev := InputEventAction.new()
	cancel_ev.action = "ui_cancel"
	cancel_ev.pressed = true
	menu._unhandled_input(cancel_ev)
	assert_false(menu.is_controller_settings_open())
	assert_true(menu.is_paused)
	menu.set_paused(false)


func test_camera_rig_uses_select_for_cycle_and_remappable_recenter() -> void:
	var scene := ResourceLoader.load("res://scenes/helicopters/h125.tscn") as PackedScene
	var heli := scene.instantiate() as HeliBody
	heli.read_player_input = false
	heli.freeze = true
	add_child_autofree(heli)

	var rig := CameraRig.new()
	rig.target_heli = heli
	add_child_autofree(rig)
	await get_tree().process_frame

	assert_eq(rig.current_mode, CameraRig.Mode.DIORAMA)
	var select_ev := InputEventJoypadButton.new()
	select_ev.button_index = JOY_BUTTON_BACK
	select_ev.pressed = true
	rig._unhandled_input(select_ev)
	assert_eq(rig.current_mode, CameraRig.Mode.TAIL_CHASE)

	# Remap cam_recenter to JOY_BUTTON_B and verify CameraRig honors it.
	var jb := InputEventJoypadButton.new()
	jb.button_index = JOY_BUTTON_B
	jb.pressed = true
	ControllerSettings.set_action_joypad_event("cam_recenter", jb, true)

	rig.set_diorama_orbit(1.8, 0.25)
	rig._unhandled_input(jb)
	assert_almost_eq(rig._orbit_yaw, 0.45, 0.001)
	assert_almost_eq(rig._orbit_pitch, 0.0, 0.001)


func test_scroll_follow_focus_motion_consume_bipolar_trigger_and_dynamic_help() -> void:
	var menu := PauseMenu.new()
	menu.controller_settings_path = TEST_CFG_PATH
	add_child_autofree(menu)
	await get_tree().process_frame
	menu.set_paused(true)
	await get_tree().process_frame

	var open_btn := menu.find_child("ControllerSettingsButton", true, false) as Button
	open_btn.pressed.emit()
	await get_tree().process_frame

	var panel := menu.get_controller_panel()
	var scroll := menu.find_child("ControllerRemapScroll", true, false) as ScrollContainer
	assert_true(scroll.follow_focus, "ScrollContainer must follow focus for gamepad navigation")

	var first_map := menu.find_child("MapBtn_cyclic_forward", true, false) as Button
	assert_true(first_map.has_focus(), "First action Map button must grab focus on open")

	var last_map := menu.find_child("MapBtn_reset_heli", true, false) as Button
	last_map.grab_focus()
	await get_tree().process_frame
	await get_tree().process_frame
	assert_gt(scroll.scroll_vertical, 0, "Focusing bottom row must scroll ScrollContainer down")

	# Partial/drifting motion while listening must be consumed so it cannot move GUI focus.
	first_map.grab_focus()
	first_map.pressed.emit()
	panel.set_listen_axis_baseline(0, 0, 0.12)
	var drift_motion := InputEventJoypadMotion.new()
	drift_motion.device = 0
	drift_motion.axis = JOY_AXIS_LEFT_X
	drift_motion.axis_value = 0.52
	assert_true(
		panel.handle_input_event(drift_motion),
		"Active joypad motion below delta threshold must still be consumed while listening",
	)
	assert_eq(panel.get_listening_action(), "cyclic_forward")
	panel.cancel_listening()

	# Full-range -1.0 -> +1.0 trigger capture, persistence, and zero-deadzone strength curve.
	var map_col_up := menu.find_child("MapBtn_collective_up", true, false) as Button
	map_col_up.pressed.emit()
	panel.set_listen_axis_baseline(0, 5, -1.0)
	var half_pull := InputEventJoypadMotion.new()
	half_pull.device = 0
	half_pull.axis = JOY_AXIS_TRIGGER_RIGHT
	half_pull.axis_value = 0.65
	assert_true(panel.handle_input_event(half_pull))
	assert_almost_eq(ControllerSettings.get_action_rest_value("collective_up"), -1.0, 0.01)
	assert_true("[Trigger]" in ControllerSettings.format_action_binding("collective_up"))

	# Half-pull (raw = 0.0) on a -1..+1 trigger yields ~0.47 strength instead of 0.0!
	assert_almost_eq(
		ControllerSettings.compute_full_range_trigger_strength(-1.0, -1.0, 1.0), 0.0, 0.01
	)
	assert_gt(
		ControllerSettings.compute_full_range_trigger_strength(0.0, -1.0, 1.0), 0.40
	)
	assert_almost_eq(
		ControllerSettings.compute_full_range_trigger_strength(1.0, -1.0, 1.0), 1.0, 0.01
	)

	# Unobserved axis rest must NOT report phantom throttle before controller sends events.
	SteamControllerMapper.clear_test_lizard_overrides()
	assert_false(SteamControllerMapper.has_observed_axis_rest(0, 5, -1.0))
	var rest_ev := InputEventJoypadMotion.new()
	rest_ev.device = 0
	rest_ev.axis = JOY_AXIS_TRIGGER_RIGHT
	rest_ev.axis_value = -1.0
	SteamControllerMapper.process_input_event(rest_ev)
	assert_true(SteamControllerMapper.has_observed_axis_rest(0, 5, -1.0))

	# Reloading from file clears stale in-memory overrides and restores rest_value.
	var jb_pause := InputEventJoypadButton.new()
	jb_pause.button_index = JOY_BUTTON_B
	ControllerSettings.set_action_joypad_event("pause", jb_pause, true)
	assert_true(ControllerSettings.load_from_file(TEST_CFG_PATH))
	assert_eq(_btn_idx("pause"), JOY_BUTTON_START)
	assert_almost_eq(ControllerSettings.get_action_rest_value("collective_up"), -1.0, 0.01)

	# Remapping pause/sas/reset updates PauseMenu footer and Kneeboard controls dynamically.
	var jb_x := InputEventJoypadButton.new()
	jb_x.button_index = JOY_BUTTON_PADDLE1
	ControllerSettings.set_action_joypad_event("sas_toggle", jb_x, true)
	assert_true("P1 SAS" in ControllerSettings.format_pause_bindings_footer())
	assert_true("Z/P1 SAS" in ControllerSettings.format_kneeboard_controls_text())

	SteamControllerMapper.clear_test_lizard_overrides()
	menu.set_paused(false)


func test_controller_only_menu_navigation_activate_map_bind_and_back() -> void:
	ControllerSettings.ensure_ui_joypad_navigation()
	var menu := PauseMenu.new()
	menu.controller_settings_path = TEST_CFG_PATH
	add_child_autofree(menu)
	await get_tree().process_frame

	menu.set_paused(true)
	await get_tree().process_frame

	var ctrl_btn := menu.find_child("ControllerSettingsButton", true, false) as Button
	assert_not_null(ctrl_btn)
	ctrl_btn.grab_focus()
	await get_tree().process_frame

	# 1. Press + release A on ControllerSettingsButton -> opens ControllerSettingsPanel.
	await _push_joy_btn(JOY_BUTTON_A)
	assert_true(menu.is_controller_settings_open(), "A button must open Controller Settings")

	var panel := menu.get_controller_panel()
	var map_yaw := panel.find_child("MapBtn_yaw_left", true, false) as Button
	assert_not_null(map_yaw)
	map_yaw.grab_focus()
	await get_tree().process_frame

	# 2. Press + release A on MapBtn_yaw_left -> enters listening mode.
	await _push_joy_btn(JOY_BUTTON_A)
	assert_eq(panel.get_listening_action(), "yaw_left")

	# 3. Press + release L1 -> binds yaw_left to L1 and exits listening mode.
	await _push_joy_btn(JOY_BUTTON_LEFT_SHOULDER)
	assert_eq(panel.get_listening_action(), "")
	assert_eq(_btn_idx("yaw_left"), JOY_BUTTON_LEFT_SHOULDER)

	# 4. Press + release A on MapBtn_hook_action, then A again -> binds hook_action to A
	# without re-triggering Map on the release!
	var map_hook := panel.find_child("MapBtn_hook_action", true, false) as Button
	assert_not_null(map_hook)
	map_hook.grab_focus()
	await get_tree().process_frame
	await _push_joy_btn(JOY_BUTTON_A)
	assert_eq(panel.get_listening_action(), "hook_action")
	await _push_joy_btn(JOY_BUTTON_A)
	assert_eq(panel.get_listening_action(), "")
	assert_eq(_btn_idx("hook_action"), JOY_BUTTON_A)

	# 5. Press + release B -> closes ControllerSettingsPanel back to PauseMenu.
	await _push_joy_btn(JOY_BUTTON_B)
	assert_false(menu.is_controller_settings_open(), "B button must exit Controller Settings")
	assert_true(menu.is_paused)

	# 6. Press + release B again -> resumes flight (unpauses PauseMenu).
	await _push_joy_btn(JOY_BUTTON_B)
	assert_false(menu.is_paused, "B button on PauseMenu must resume flight")


func _push_joy_btn(btn: JoyButton, device_id: int = 0) -> void:
	var vp := get_viewport()
	var down := InputEventJoypadButton.new()
	down.device = device_id
	down.button_index = btn
	down.pressed = true
	vp.push_input(down)
	await get_tree().process_frame

	var up := InputEventJoypadButton.new()
	up.device = device_id
	up.button_index = btn
	up.pressed = false
	vp.push_input(up)
	await get_tree().process_frame


func _btn_idx(action_name: String) -> int:
	var ev := ControllerSettings.get_primary_joypad_event(action_name) as InputEventJoypadButton
	return int(ev.button_index) if ev != null else -1


func _axis_idx(action_name: String) -> int:
	var ev := ControllerSettings.get_primary_joypad_event(action_name) as InputEventJoypadMotion
	return int(ev.axis) if ev != null else -1
