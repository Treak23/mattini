extends GutTest

const ControllerSettingsScript = preload("res://scripts/input/controller_settings.gd")
const AlpineMovingMapScript = preload("res://scripts/ui/alpine_moving_map_control.gd")
const CockpitInstrumentsScript = preload("res://scripts/ui/cockpit_instruments.gd")
const KneeboardTabletScript = preload("res://scripts/ui/kneeboard_tablet.gd")
const FlightHudOverlayScript = preload("res://scripts/ui/flight_hud_overlay.gd")
const HqShiftOverlayScript = preload("res://scripts/ui/hq_shift_overlay.gd")
const TitleStartOverlayScript = preload("res://scripts/ui/title_start_overlay.gd")
const PauseMenuScript = preload("res://scripts/ui/pause_menu.gd")
const VhfRadioCommsScript = preload("res://scripts/ui/vhf_radio_comms.gd")


func _make_morning_state(with_h125 := false, rescue_cap := true) -> Dictionary:
	return {
		"day_index": 3,
		"balance_chf": 42000,
		"selected_aircraft_id": "lama",
		"selected_rig_id": "side_hoist" if rescue_cap else "belly_hook",
		"rescue_capable": rescue_cap,
		"fleet": {
			"lama": {"owned": true, "airworthy": true},
			"h125": {"owned": with_h125, "airworthy": with_h125, "purchasable": not with_h125},
		},
		"contracts": [
			{
				"contract_id": "c_hernli",
				"title": "Hornli Hut Resupply",
				"site_name": "Hornlihutte",
				"target_alt_m": 3260.0,
				"required_rig": "belly_hook",
				"payload_kg": 180.0,
				"base_payout_chf": 3200,
			},
		],
	}


func test_controller_settings_registers_nav_tabs_stick_and_l3() -> void:
	ControllerSettingsScript.ensure_ui_joypad_navigation()
	for action in ["ui_up", "ui_down", "ui_left", "ui_right",
			"ui_tab_prev", "ui_tab_next", "gtn_range_cycle"]:
		assert_true(InputMap.has_action(action), "Missing InputMap action: %s" % action)
	var up_events := InputMap.action_get_events("ui_up")
	var has_dpad := up_events.any(func(ev: InputEvent) -> bool:
		return ev is InputEventJoypadButton \
			and (ev as InputEventJoypadButton).button_index == JOY_BUTTON_DPAD_UP)
	var has_stick := up_events.any(func(ev: InputEvent) -> bool:
		return ev is InputEventJoypadMotion \
			and (ev as InputEventJoypadMotion).axis == JOY_AXIS_LEFT_Y)
	assert_true(has_dpad, "ui_up must bind D-Pad Up")
	assert_true(has_stick, "ui_up must bind Left Stick Y")
	var l3_events := InputMap.action_get_events("gtn_range_cycle")
	assert_true(l3_events.any(func(ev: InputEvent) -> bool:
		return ev is InputEventJoypadButton \
			and (ev as InputEventJoypadButton).button_index == JOY_BUTTON_LEFT_STICK),
		"gtn_range_cycle must bind Left Stick click (L3)")


func test_scroll_containers_enable_follow_focus_across_menus() -> void:
	var title := TitleStartOverlayScript.new() as TitleStartOverlay
	var pause := PauseMenuScript.new() as PauseMenu
	var hq := HqShiftOverlayScript.new() as HqShiftOverlay
	var kb := KneeboardTabletScript.new() as KneeboardTablet
	for n in [title, pause, hq, kb]:
		add_child_autofree(n)
	await get_tree().process_frame
	for pair in [
		[title, "TitleScrollContainer"],
		[pause, "PauseScrollContainer"],
		[hq, "HqScrollContainer"],
		[kb, "KneeboardScrollContainer"],
	]:
		var sc := (pair[0] as Node).find_child(str(pair[1]), true, false) as ScrollContainer
		assert_not_null(sc, "%s missing" % str(pair[1]))
		assert_true(sc.follow_focus, "%s must have follow_focus = true" % str(pair[1]))


func test_hq_tabs_preserve_focus_ui_cancel_tutorial_explainer_and_scramble() -> void:
	var hq := HqShiftOverlayScript.new() as HqShiftOverlay
	add_child_autofree(hq)
	await get_tree().process_frame
	var guides_count := [0]
	var scramble_count := [0]
	hq.replay_guides_requested.connect(func() -> void: guides_count[0] += 1)
	hq.night_scramble_requested.connect(func() -> void: scramble_count[0] += 1)
	hq.show_morning_prep(_make_morning_state(false, true))
	var scram_card := hq.find_child("NightScrambleCard", true, false) as Control
	var scram_btn := hq.find_child("NightScrambleButton", true, false) as Button
	var replay_btn := hq.find_child("HqReplayGuidesButton", true, false) as Button
	assert_true(scram_card.visible, "NightScrambleCard visible when rescue_capable")
	scram_btn.pressed.emit()
	replay_btn.pressed.emit()
	assert_eq(scramble_count[0], 1)
	assert_eq(guides_count[0], 1)

	hq.set_active_tab("hangar")
	var buy_h125 := hq.find_child("FleetBuy_h125", true, false) as Button
	buy_h125.grab_focus()
	assert_eq(get_viewport().gui_get_focus_owner(), buy_h125)
	hq.refresh_morning_prep_preserving_focus(_make_morning_state(true, true))
	var after_owner := get_viewport().gui_get_focus_owner()
	assert_not_null(after_owner)
	assert_ne(after_owner.name, "StartShiftButton", "Must not yank focus to StartShiftButton")

	hq.show_tutorial_spotlight({"title": "TIP", "body": "Hover check", "target_tab": "loadout"})
	assert_eq(hq.get_active_tab(), "loadout")
	assert_true((hq.find_child("TutorialSpotlightBanner", true, false) as Control).visible)
	hq.hide_tutorial_spotlight()
	assert_false((hq.find_child("TutorialSpotlightBanner", true, false) as Control).visible)

	hq.show_equipment_explainer({
		"title": "EMS Side Hoist", "controls_hint": "U/J hoist",
		"weight_kg": 95.0, "technique": "IGE/OGE hover",
	})
	assert_true(hq.is_equipment_explainer_open())
	var cancel_ev := InputEventAction.new()
	cancel_ev.action = "ui_cancel"
	cancel_ev.pressed = true
	hq._input(cancel_ev)
	assert_false(hq.is_equipment_explainer_open(), "ui_cancel closes explainer first")
	var next_tab := InputEventAction.new()
	next_tab.action = "ui_tab_next"
	next_tab.pressed = true
	hq._input(next_tab)
	assert_eq(hq.get_active_tab(), "contracts")
	hq._input(cancel_ev)
	assert_eq(hq.get_active_tab(), "loadout", "ui_cancel returns to first tab")
	hq._input(cancel_ev)
	assert_false(hq.is_open(), "second ui_cancel closes HQ")


func test_pause_menu_title_settings_mode_hides_inflight_and_closes_cleanly() -> void:
	var pause := PauseMenuScript.new() as PauseMenu
	add_child_autofree(pause)
	await get_tree().process_frame
	var closed := [0]
	pause.title_settings_closed.connect(func() -> void: closed[0] += 1)
	pause.open_from_title_settings()
	assert_true(pause.is_open())
	for hidden_name in ["ResumeButton", "ResetButton", "MainMenuButton"]:
		var btn := pause.find_child(hidden_name, true, false) as Control
		assert_false(btn.visible, "%s hidden in title settings mode" % hidden_name)
	var back_btn := pause.find_child("BackToTitleButton", true, false) as Button
	assert_true(back_btn.visible)
	back_btn.pressed.emit()
	assert_false(pause.is_open())
	assert_eq(closed[0], 1)


func test_vhf_radio_comms_preserves_focus_on_log_rebuild() -> void:
	var comms := VhfRadioCommsScript.new() as VhfRadioComms
	var holder := VBoxContainer.new()
	add_child_autofree(comms)
	add_child_autofree(holder)
	holder.add_child(comms.create_log_panel())
	await get_tree().process_frame
	comms.transmit("Air Zermatt Dispatch: Lift to Hornlihutte.", 4.5, {
		"channel": "130.65", "target_pos": Vector3(500.0, 2000.0, -800.0),
		"target_name": "Hornlihutte",
	})
	var clear_btn := holder.find_child("ClearRadioLogButton", true, false) as Button
	assert_not_null(clear_btn)
	clear_btn.grab_focus()
	assert_eq(get_viewport().gui_get_focus_owner(), clear_btn)
	comms.transmit("Second callout.", 4.5, {"channel": "130.65"})
	var owner_after := get_viewport().gui_get_focus_owner()
	assert_not_null(owner_after)
	assert_eq(owner_after.name, "ClearRadioLogButton")
	await get_tree().process_frame


func test_moving_map_gtn750_softkeys_strict_target_zoom_pan_and_pistes() -> void:
	var map := AlpineMovingMapScript.new() as AlpineMovingMapControl
	map.custom_minimum_size = Vector2(360, 320)
	map.size = Vector2(360, 320)
	add_child_autofree(map)
	await get_tree().process_frame
	assert_eq(AlpineMovingMapScript.RANGE_STEPS_M.size(), 6)
	assert_not_null(map._map_clip_control)
	assert_true(map._map_clip_control.clip_contents, "Moving map viewport must clip")
	map.has_active_target = false
	map.landmarks = [{"name": "Matterhorn", "world_pos": Vector3(-1200.0, 4478.0, -400.0)}]
	map.piste_polylines = [[[0.0, 2200.0, 0.0], [300.0, 2050.0, -250.0]]]
	map.winter_active = true
	assert_false(map.has_active_target, "Must NOT auto-snap DTO to nearest landmark")
	var r0 := map.get_range_m()
	assert_true(map.zoom_in())
	assert_lt(map.get_range_m(), r0)
	map.pan_by_screen_delta(Vector2(40.0, -24.0))
	assert_ne(map.pan_offset_m, Vector2.ZERO)
	map.recenter_pan()
	assert_eq(map.pan_offset_m, Vector2.ZERO)
	assert_true(map.toggle_orientation())
	assert_true(map.north_up)

	var inst := CockpitInstrumentsScript.new() as CockpitInstruments
	add_child_autofree(inst)
	await get_tree().process_frame
	var touch_area := inst.find_child("GTN750TouchArea", true, false) as Area3D
	assert_not_null(touch_area, "GTN750TouchArea Area3D must exist")
	var gtn := inst.get_gtn_canvas()
	assert_not_null(gtn)
	var before_idx := gtn.range_index
	inst.gtn_cycle_range()
	assert_eq(gtn.range_index, wrapi(before_idx + 1, 0, 6))
	var quad := inst.find_child("GTN750Screen", true, false) as MeshInstance3D
	assert_not_null(quad)
	var pinned := []
	inst.map_pin_requested.connect(
		func(wp: Vector3, lbl: String) -> void: pinned.append([wp, lbl]))
	gtn.landmarks = [{"name": "Zermatt Base", "pos": Vector3(0.0, 1620.0, 0.0)}]
	gtn.telemetry = {"world_pos": Vector3.ZERO, "heading_deg": 0.0}
	var mrect := gtn.get_map_rect()
	var lm_local := mrect.position + gtn._world_xz_to_map_local(Vector2.ZERO, mrect)
	var tap_res := gtn.handle_tap_at_local_pos(lm_local)
	assert_true(tap_res.begins_with("landmark:"))
	assert_eq(pinned.size(), 1)
	inst.set_active_target(Vector3(100.0, 1800.0, -300.0), "Riffelalp")
	assert_true(gtn.has_active_target or inst._has_active_target)
	inst.clear_active_target()
	assert_false(inst._has_active_target)


func test_kneeboard_and_hud_passenger_metric_modal_block_and_nav_map() -> void:
	var kb := KneeboardTabletScript.new() as KneeboardTablet
	var hud := FlightHudOverlayScript.new() as FlightHudOverlay
	add_child_autofree(kb)
	add_child_autofree(hud)
	await get_tree().process_frame
	kb.set_forced_open(true)
	assert_true(kb.is_open())
	kb.set_modal_blocked(true)
	assert_true(kb.is_modal_blocked())
	assert_false(kb.is_open(), "Modal block must close open kneeboard")
	kb.set_modal_blocked(false)
	kb.set_forced_open(true)
	assert_not_null(kb.get_moving_map())
	var replay_hits := [0]
	var pins := []
	kb.replay_guides_requested.connect(func() -> void: replay_hits[0] += 1)
	kb.map_pin_requested.connect(func(wp: Vector3, lbl: String) -> void: pins.append([wp, lbl]))
	(kb.find_child("ReplayGuidesButton", true, false) as Button).pressed.emit()
	assert_eq(replay_hits[0], 1)
	kb.get_moving_map().map_pin_requested.emit(Vector3(20.0, 1900.0, -40.0), "PinA")
	assert_eq(pins.size(), 1)
	kb.set_passenger_metric("vip_thrill", 87.0)
	hud.set_passenger_metric("vip_thrill", 87.0)
	var hud_lbl := hud.get_passenger_metric_label()
	assert_true(hud_lbl.visible)
	assert_string_contains(hud_lbl.text, "VIP THRILL: 87%")
	hud.set_passenger_metric("patient", 64.0)
	assert_string_contains(hud_lbl.text, "PATIENT: 64%")
	hud.set_passenger_metric("", 0.0)
	assert_false(hud_lbl.visible)
