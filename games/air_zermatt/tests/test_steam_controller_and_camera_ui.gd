extends GutTest
## v0.3.0 tests for Wireless Steam Controller (28de:1304), Per-Camera HUD,
## CameraRig v0.3.0 FOV/distance/Alt-interact, and expanded PauseMenu.


class _MockWorldControlNode:
	extends Node
	var calls: Array = []

	func set_time_passing(enabled: bool) -> void:
		calls.append(["set_time_passing", enabled])

	func set_time_scale(scale_value: float) -> void:
		calls.append(["set_time_scale", scale_value])

	func set_time_of_day_hours(hours: float) -> void:
		calls.append(["set_time_of_day_hours", hours])

	func set_graphics_quality(quality_name: String) -> void:
		calls.append(["set_graphics_quality", quality_name])


class _MockCockpitSwitchBody:
	extends StaticBody3D
	var toggled_count: int = 0

	func toggle_by_raycast() -> void:
		toggled_count += 1


func test_steam_controller_mapper_layout_install_and_filtering() -> void:
	var expected_layout := (
		"a:b3,b:b4,x:b5,y:b6,leftshoulder:b7,rightshoulder:b8,"
		+ "back:b11,start:b12,guide:b13,leftstick:b14,rightstick:b15,"
		+ "dpup:b16,dpdown:b17,dpleft:b18,dpright:b19,misc1:b2,"
		+ "paddle1:b21,paddle2:b20,paddle3:b23,paddle4:b22,"
		+ "leftx:a0,lefty:a1,rightx:a2,righty:a3,"
		+ "righttrigger:a8,lefttrigger:a9,platform:Linux,"
	)
	assert_eq(SteamControllerMapper.STEAM_DECK_LAYOUT, expected_layout)

	SteamControllerMapper.install()
	assert_true(SteamControllerMapper.is_installed())
	var guids := SteamControllerMapper.get_registered_guids()
	assert_has(guids, "030095bade2800000413000011010000")
	assert_has(guids, "03000000de2800000413000011010000")

	assert_true(
		SteamControllerMapper.is_ignored_device_name("Wireless Steam Controller Motion Sensors")
	)
	assert_true(
		SteamControllerMapper.is_ignored_device_name("Steam Controller LED Controller")
	)
	assert_false(SteamControllerMapper.is_ignored_device_name("Wireless Steam Controller"))

	assert_true(
		SteamControllerMapper.is_steam_controller_match(
			"Wireless Steam Controller", "030095bade2800000413000011010000"
		)
	)
	assert_true(
		SteamControllerMapper.is_steam_controller_match(
			"Valve Hidraw", "03000000de2800000413000011010000"
		)
	)
	assert_true(
		SteamControllerMapper.is_steam_controller_match(
			"Controller", "00000000", {"vendor_id": "28de"}
		)
	)
	assert_false(
		SteamControllerMapper.is_steam_controller_match(
			"Wireless Steam Controller Motion Sensors", "030095bade2800000413000011010000"
		)
	)

	assert_false(SteamControllerMapper.should_apply_fallback_joy_mapping(true))
	assert_true(SteamControllerMapper.should_apply_fallback_joy_mapping(false))
	for id in Input.get_connected_joypads():
		if not SteamControllerMapper.is_ignored_device(id):
			assert_true(
				Input.is_joy_known(id),
				"Connected controller must stay recognized without SDL3 double-mapping",
			)

	var diag := SteamControllerMapper.get_active_diagnostic_summary()
	for key in [
		"connected_count",
		"device_id",
		"device_name",
		"guid",
		"mapped",
		"is_steam_controller",
		"ignored_devices",
		"left_stick",
		"right_stick",
		"left_trigger",
		"right_trigger",
		"pressed_buttons",
		"summary_text",
	]:
		assert_true(diag.has(key), "Missing diagnostic key: %s" % key)


func test_project_v030_input_actions_arrows_and_aa() -> void:
	assert_eq(str(ProjectSettings.get_setting("application/config/version")), "0.4.0")
	assert_eq(int(ProjectSettings.get_setting("application/run/max_fps")), 0)
	assert_true(bool(ProjectSettings.get_setting("physics/common/physics_interpolation")))
	assert_eq(
		int(ProjectSettings.get_setting("rendering/anti_aliasing/quality/msaa_3d")), 2
	)
	assert_false(bool(ProjectSettings.get_setting("rendering/anti_aliasing/quality/use_taa")))
	assert_true(bool(ProjectSettings.get_setting("rendering/environment/ssao/half_size")))
	assert_true(bool(ProjectSettings.get_setting("rendering/environment/ssil/half_size")))

	var arrow_checks := {
		"cyclic_forward": KEY_UP,
		"cyclic_back": KEY_DOWN,
		"cyclic_left": KEY_LEFT,
		"cyclic_right": KEY_RIGHT,
	}
	for action in arrow_checks.keys():
		assert_true(
			_action_has_key(action, int(arrow_checks[action])),
			"%s must include arrow key" % action,
		)

	var new_actions := {
		"time_earlier": KEY_COMMA,
		"time_later": KEY_PERIOD,
		"time_speed": KEY_T,
		"heli_lights": KEY_L,
		"cockpit_interact": KEY_ALT,
	}
	for action in new_actions.keys():
		assert_true(InputMap.has_action(action), "Missing action %s" % action)
		assert_true(
			_action_has_key(action, int(new_actions[action])),
			"%s missing expected key" % action,
		)


func test_camera_rig_v030_fovs_distances_and_cockpit_alt_interact() -> void:
	var scene := ResourceLoader.load("res://scenes/helicopters/h125.tscn") as PackedScene
	var heli := scene.instantiate() as HeliBody
	heli.read_player_input = false
	heli.freeze = true
	heli.position = Vector3(0.0, 1620.0, 0.0)
	add_child_autofree(heli)

	var rig := CameraRig.new()
	rig.target_heli = heli
	add_child_autofree(rig)
	watch_signals(rig)
	await get_tree().process_frame

	assert_eq(rig.current_mode, CameraRig.Mode.DIORAMA)
	assert_almost_eq(rig.camera.fov, 72.0, 0.05)

	# Let Diorama settle and verify ~18.5 m follow distance and 22 deg pitch.
	rig.set_diorama_orbit(0.0, 0.0)
	for _i in 60:
		rig._process(0.05)
	var anchor := heli.global_position + Vector3(0.0, 1.2, 0.0)
	var offset := rig.camera.global_position - anchor
	assert_almost_eq(offset.length(), 18.5, 0.35)
	var pitch_deg := rad_to_deg(asin(clampf(offset.normalized().y, -1.0, 1.0)))
	assert_almost_eq(pitch_deg, 22.0, 0.5)

	# Switch to TAIL_CHASE -> emits camera_mode_changed, FOV 78 -> 86 at 250 km/h, 9.2 m trail.
	rig.set_mode(CameraRig.Mode.TAIL_CHASE)
	assert_signal_emitted_with_parameters(
		rig, "camera_mode_changed", [CameraRig.Mode.TAIL_CHASE]
	)
	assert_almost_eq(rig.camera.fov, 78.0, 0.05)
	for _i in 60:
		rig._process(0.05)
	var tail_horiz := Vector2(
		rig.camera.global_position.x - heli.global_position.x,
		rig.camera.global_position.z - heli.global_position.z,
	).length()
	assert_almost_eq(tail_horiz, 9.2, 0.3)

	assert_almost_eq(rig.compute_tail_chase_fov(0.0), 78.0, 0.01)
	assert_almost_eq(rig.compute_tail_chase_fov(250.0), 86.0, 0.01)
	heli.linear_velocity = Vector3(0.0, 0.0, -250.0 / 3.6)
	for _i in 60:
		rig._process(0.05)
	assert_almost_eq(rig.camera.fov, 86.0, 0.2)
	heli.linear_velocity = Vector3.ZERO

	# Switch to COCKPIT -> 74.0 deg.
	rig.set_mode(CameraRig.Mode.COCKPIT)
	assert_signal_emitted_with_parameters(
		rig, "camera_mode_changed", [CameraRig.Mode.COCKPIT]
	)
	assert_almost_eq(rig.camera.fov, 74.0, 0.05)

	# External FOV clamps 55..95 and does not override COCKPIT.
	rig.set_external_fov(120.0)
	assert_almost_eq(rig.get_external_fov(), 95.0, 0.01)
	assert_almost_eq(rig.camera.fov, 74.0, 0.05)
	rig.set_external_fov(30.0)
	assert_almost_eq(rig.get_external_fov(), 55.0, 0.01)
	rig.set_mode(CameraRig.Mode.DIORAMA)
	assert_almost_eq(rig.camera.fov, 55.0, 0.05)
	rig.set_external_fov(84.0)
	assert_almost_eq(rig.camera.fov, 84.0, 0.05)

	# Cockpit Alt+Click raycast & mouse-look suppression while cockpit_interact held.
	rig.set_mode(CameraRig.Mode.COCKPIT)
	rig._process(0.016)
	var switch_body := _MockCockpitSwitchBody.new()
	var col_shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(0.6, 0.6, 0.6)
	col_shape.shape = box
	switch_body.add_child(col_shape)
	add_child_autofree(switch_body)
	switch_body.global_position = (
		rig.camera.global_position - rig.camera.global_basis.z * 1.0
	)
	await get_tree().physics_frame

	Input.action_press("cockpit_interact")
	assert_true(rig.is_cockpit_interact_active())
	var yaw_before := rig._cockpit_look_yaw
	var mm := InputEventMouseMotion.new()
	mm.relative = Vector2(80.0, 20.0)
	mm.button_mask = MOUSE_BUTTON_MASK_RIGHT
	rig._unhandled_input(mm)
	assert_almost_eq(
		rig._cockpit_look_yaw,
		yaw_before,
		0.0001,
		"Mouse look must not fight Alt+click in cockpit",
	)

	var vp_center := rig.get_viewport().get_visible_rect().size * 0.5
	var mb := InputEventMouseButton.new()
	mb.button_index = MOUSE_BUTTON_LEFT
	mb.pressed = true
	mb.position = vp_center
	rig._unhandled_input(mb)
	Input.action_release("cockpit_interact")

	assert_eq(switch_body.toggled_count, 1)
	assert_signal_emitted(rig, "cockpit_interact_hit")


func test_flight_hud_overlay_strict_per_camera_visibility_and_cues() -> void:
	var scene := ResourceLoader.load("res://scenes/helicopters/h125.tscn") as PackedScene
	var heli := scene.instantiate() as HeliBody
	heli.read_player_input = false
	heli.freeze = true
	add_child_autofree(heli)

	var rig := CameraRig.new()
	rig.target_heli = heli
	add_child_autofree(rig)

	var hud := FlightHudOverlay.new()
	add_child_autofree(hud)
	await get_tree().process_frame
	hud.setup(heli, rig)

	assert_false(hud.visible, "HUD must be hidden in DIORAMA")
	assert_false(hud.get_pill().visible)

	rig.set_mode(CameraRig.Mode.TAIL_CHASE)
	assert_true(hud.visible, "HUD must be visible in TAIL_CHASE")
	assert_true(hud.get_pill().visible)

	rig.set_mode(CameraRig.Mode.COCKPIT)
	assert_false(hud.visible, "HUD must be hidden in COCKPIT")
	assert_false(hud.get_pill().visible)

	rig.set_mode(CameraRig.Mode.TAIL_CHASE)
	hud.set_follow_cam_altimeter_enabled(false)
	assert_false(hud.visible, "HUD must hide when Follow-Cam Altimeter disabled")
	hud.set_follow_cam_altimeter_enabled(true)
	assert_true(hud.visible)

	# Verify telemetry text & AGL color cues (<15m amber, <4m red).
	hud.update_telemetry({
		"asl_m": 2150.4,
		"agl_m": 24.0,
		"airspeed_kmh": 142.3,
		"vario_mps": 3.4,
	})
	assert_true("2150" in hud.get_alt_label().text)
	assert_true("24" in hud.get_radar_label().text)
	assert_true("142" in hud.get_ias_label().text)
	assert_true("+3.4" in hud.get_vsi_label().text)
	assert_eq(FlightHudOverlay.get_radar_cue_color(24.0), FlightHudOverlay.COLOR_NORMAL)
	assert_eq(FlightHudOverlay.get_radar_cue_color(10.0), FlightHudOverlay.COLOR_AMBER)
	assert_eq(FlightHudOverlay.get_radar_cue_color(2.5), FlightHudOverlay.COLOR_RED)

	hud.update_telemetry({"asl_m": 1622.0, "agl_m": 3.2, "airspeed_kmh": 12.0, "vario_mps": -1.2})
	assert_eq(
		hud.get_radar_label().get_theme_color("font_color"),
		FlightHudOverlay.COLOR_RED,
	)


func test_pause_menu_v030_sections_callbacks_and_live_diag() -> void:
	var menu := PauseMenu.new()
	add_child_autofree(menu)
	var mock_world := _MockWorldControlNode.new()
	add_child_autofree(mock_world)
	await get_tree().process_frame

	menu.set_world_nodes(mock_world, mock_world)
	watch_signals(menu)

	assert_not_null(menu.find_child("ControllerDiagPanel", true, false))
	assert_not_null(menu.find_child("ControllerLiveLabel", true, false))

	menu.set_paused(true)
	await get_tree().process_frame
	var live_lbl := menu.find_child("ControllerLiveLabel", true, false) as Label
	assert_false(live_lbl.text.is_empty())

	var tp_btn := menu.find_child("TimePassingButton", true, false) as Button
	tp_btn.pressed.emit()
	assert_signal_emitted_with_parameters(menu, "time_passing_changed", [false])
	assert_has(mock_world.calls, ["set_time_passing", false])

	var s240_btn := menu.find_child("Speed240xButton", true, false) as Button
	s240_btn.pressed.emit()
	assert_signal_emitted_with_parameters(menu, "time_scale_changed", [240.0])
	assert_has(mock_world.calls, ["set_time_scale", 240.0])

	var alpenglow_btn := menu.find_child("TimePresetAlpenglowButton", true, false) as Button
	alpenglow_btn.pressed.emit()
	assert_signal_emitted_with_parameters(menu, "time_of_day_selected", [19.75])
	assert_has(mock_world.calls, ["set_time_of_day_hours", 19.75])

	var fov_slider := menu.find_child("ExternalFovSlider", true, false) as HSlider
	assert_almost_eq(fov_slider.min_value, 55.0, 0.01)
	assert_almost_eq(fov_slider.max_value, 95.0, 0.01)
	fov_slider.value = 86.0
	assert_signal_emitted_with_parameters(menu, "external_fov_changed", [86.0])

	var follow_btn := menu.find_child("FollowCamAltimeterButton", true, false) as Button
	follow_btn.pressed.emit()
	assert_signal_emitted_with_parameters(menu, "follow_cam_altimeter_changed", [false])

	var perf_btn := menu.find_child("QualityPerfButton", true, false) as Button
	perf_btn.pressed.emit()
	assert_signal_emitted_with_parameters(menu, "graphics_quality_changed", ["Performance"])
	assert_has(mock_world.calls, ["set_graphics_quality", "Performance"])

	menu.set_paused(false)


func test_main_installs_steam_mapper_and_wires_hud_and_pause() -> void:
	var main := AirZermattMain.new()
	main.manifest_path = "res://assets/generated/__missing_manifest__.json"
	add_child_autofree(main)
	await get_tree().process_frame

	assert_true(SteamControllerMapper.is_installed())
	assert_not_null(main.flight_hud)
	assert_false(main.flight_hud.visible)

	main.camera_rig.set_mode(CameraRig.Mode.TAIL_CHASE)
	assert_true(main.flight_hud.visible)

	var fov_slider := main.pause_menu.find_child("ExternalFovSlider", true, false) as HSlider
	fov_slider.value = 90.0
	assert_almost_eq(main.camera_rig.get_external_fov(), 90.0, 0.05)

	var follow_btn := main.pause_menu.find_child("FollowCamAltimeterButton", true, false) as Button
	follow_btn.pressed.emit()
	assert_false(main.flight_hud.visible)


func _action_has_key(action_name: String, keycode: int) -> bool:
	for ev in InputMap.action_get_events(action_name):
		if ev is InputEventKey:
			var kev := ev as InputEventKey
			if kev.physical_keycode == keycode or kev.keycode == keycode:
				return true
	return false
