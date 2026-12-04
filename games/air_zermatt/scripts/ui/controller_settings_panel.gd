class_name ControllerSettingsPanel
extends VBoxContainer
## Interactive Controller Button & Axis Remapping panel embedded in PauseMenu.

signal back_requested
signal mappings_changed

var settings_path: String = ""

var _remap_status_label: Label
var _remap_list_vbox: VBoxContainer
var _scroll: ScrollContainer
var _back_button: Button
var _reset_button: Button
var _first_map_button: Button
var _binding_labels: Dictionary = {}
var _map_buttons: Dictionary = {}
var _clear_buttons: Dictionary = {}
var _listening_action: String = ""
var _held_buttons_on_listen_start: Dictionary = {}
var _axis_baselines: Dictionary = {}


func _init() -> void:
	name = "ControllerSettingsContent"
	add_theme_constant_override("separation", 8)
	_build_ui()


func open_panel() -> void:
	cancel_listening()
	visible = true
	refresh_bindings_ui()
	if _scroll != null:
		_scroll.scroll_vertical = 0
	if _first_map_button != null and _first_map_button.is_inside_tree():
		_first_map_button.grab_focus()
	elif _back_button != null and _back_button.is_inside_tree():
		_back_button.grab_focus()


func close_panel() -> void:
	cancel_listening()
	visible = false
	refresh_bindings_ui()


func start_listening_for_action(action_name: String) -> void:
	_listening_action = action_name
	_held_buttons_on_listen_start.clear()
	_axis_baselines.clear()
	for dev in Input.get_connected_joypads():
		if SteamControllerMapper.is_ignored_device(dev):
			continue
		for b in range(32):
			if Input.is_joy_button_pressed(dev, b):
				_held_buttons_on_listen_start["%d:%d" % [dev, b]] = true
		for ax in range(10):
			_axis_baselines["%d:%d" % [dev, ax]] = Input.get_joy_axis(dev, ax as JoyAxis)
	var action_lbl := ControllerSettings.get_action_label(action_name)
	if _remap_status_label != null:
		_remap_status_label.text = (
			"LISTENING for '%s'... Press any controller button, trigger, or stick "
			+ "(Esc / Right-Click to cancel)"
		) % action_lbl
		_remap_status_label.add_theme_color_override("font_color", Color(0.98, 0.84, 0.30))
	refresh_bindings_ui()


func cancel_listening(status_msg: String = "") -> void:
	if _listening_action.is_empty() and status_msg.is_empty():
		return
	_listening_action = ""
	_held_buttons_on_listen_start.clear()
	_axis_baselines.clear()
	if _remap_status_label != null:
		_remap_status_label.text = (
			status_msg
			if not status_msg.is_empty()
			else "Move with Stick/D-Pad and press A (or click 'Map') on any action, "
			+ "then press the controller button, trigger, or stick direction you want "
			+ "(B / Esc to go back)."
		)
		_remap_status_label.add_theme_color_override("font_color", Color(0.78, 0.88, 0.96))
	refresh_bindings_ui()


func get_listening_action() -> String:
	return _listening_action


func handle_input_event(event: InputEvent) -> bool:
	if _listening_action.is_empty():
		return false
	var consumed := false
	if event is InputEventKey:
		var kev := event as InputEventKey
		if kev.pressed and not kev.is_echo():
			if kev.physical_keycode == KEY_ESCAPE or kev.keycode == KEY_ESCAPE:
				cancel_listening("Mapping cancelled.")
			consumed = true
	elif event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.pressed and mb.button_index == MOUSE_BUTTON_RIGHT:
			cancel_listening("Mapping cancelled.")
			consumed = true
	elif event is InputEventJoypadButton:
		consumed = _handle_listen_joypad_button(event as InputEventJoypadButton)
	elif event is InputEventJoypadMotion:
		consumed = _handle_listen_joypad_motion(event as InputEventJoypadMotion)
	return consumed


func refresh_bindings_ui() -> void:
	for action_name in _binding_labels.keys():
		var act := str(action_name)
		var bind_lbl := _binding_labels[act] as Label
		if bind_lbl != null:
			var text_val := ControllerSettings.format_action_binding(act)
			bind_lbl.text = text_val
			var lbl_color := (
				Color(0.55, 0.60, 0.68)
				if text_val == "[Unbound]"
				else Color(0.68, 0.92, 0.84)
			)
			bind_lbl.add_theme_color_override("font_color", lbl_color)
		var map_btn := _map_buttons.get(act, null) as Button
		if map_btn != null:
			var is_listening := _listening_action == act
			map_btn.text = "[Press Input...]" if is_listening else "Map"
			map_btn.modulate = Color(1.0, 0.88, 0.35) if is_listening else Color.WHITE


func _handle_listen_joypad_button(jb: InputEventJoypadButton) -> bool:
	if SteamControllerMapper.is_ignored_device(jb.device):
		return false
	var bkey := "%d:%d" % [jb.device, jb.button_index]
	if not jb.pressed:
		_held_buttons_on_listen_start.erase(bkey)
		return true
	if _held_buttons_on_listen_start.has(bkey):
		return true
	_finish_listening_with_event(jb)
	return true


func _handle_listen_joypad_motion(jm: InputEventJoypadMotion) -> bool:
	if SteamControllerMapper.is_ignored_device(jm.device):
		return false
	var akey := "%d:%d" % [jm.device, jm.axis]
	var baseline := float(_axis_baselines.get(akey, 0.0))
	var is_std_trigger := (
		jm.axis == JOY_AXIS_TRIGGER_LEFT or jm.axis == JOY_AXIS_TRIGGER_RIGHT
	)
	var valid_trigger := not is_std_trigger or jm.axis_value >= 0.50
	if valid_trigger and absf(jm.axis_value) >= 0.50 and absf(jm.axis_value - baseline) >= 0.45:
		var rest_val := 0.0
		if baseline <= -0.80 and jm.axis_value >= 0.50:
			rest_val = -1.0
		elif baseline >= 0.80 and jm.axis_value <= -0.50:
			rest_val = 1.0
		_finish_listening_with_event(jm, rest_val)
	# Consume all active-controller motion while listening so drift/partial deflection
	# never triggers ui_left/right/up/down and moves focus away from the Map row.
	return true


func _finish_listening_with_event(ev: InputEvent, rest_value: float = 0.0) -> void:
	var target_action := _listening_action
	if target_action.is_empty():
		return
	var cleared := ControllerSettings.set_action_joypad_event(
		target_action, ev, true, rest_value
	)
	ControllerSettings.save_to_file(settings_path)
	var action_lbl := ControllerSettings.get_action_label(target_action)
	var bind_txt := ControllerSettings.format_action_binding(target_action)
	var msg := "Mapped '%s' -> %s" % [action_lbl, bind_txt]
	if not cleared.is_empty():
		var cleared_names: Array[String] = []
		for ca in cleared:
			cleared_names.append(ControllerSettings.get_action_label(ca))
		msg += " (cleared from: %s)" % ", ".join(cleared_names)
	_listening_action = ""
	_held_buttons_on_listen_start.clear()
	_axis_baselines.clear()
	if _remap_status_label != null:
		_remap_status_label.text = msg
		_remap_status_label.add_theme_color_override("font_color", Color(0.52, 0.94, 0.64))
	refresh_bindings_ui()
	mappings_changed.emit()


func _on_clear_action_binding(action_name: String) -> void:
	cancel_listening()
	ControllerSettings.clear_action_joypad_events(action_name)
	ControllerSettings.save_to_file(settings_path)
	if _remap_status_label != null:
		_remap_status_label.text = "Cleared controller binding for '%s'." % (
			ControllerSettings.get_action_label(action_name)
		)
		_remap_status_label.add_theme_color_override("font_color", Color(0.92, 0.78, 0.56))
	refresh_bindings_ui()
	mappings_changed.emit()


func _on_reset_defaults_pressed() -> void:
	cancel_listening()
	ControllerSettings.reset_to_defaults(settings_path)
	if _remap_status_label != null:
		_remap_status_label.text = "Controller bindings reset to defaults."
		_remap_status_label.add_theme_color_override("font_color", Color(0.72, 0.92, 0.78))
	refresh_bindings_ui()
	mappings_changed.emit()


func _build_ui() -> void:
	add_child(_make_section_label("CONTROLLER BUTTON & AXIS MAPPING"))

	_remap_status_label = Label.new()
	_remap_status_label.name = "RemapStatusLabel"
	_remap_status_label.add_theme_font_size_override("font_size", 13)
	_remap_status_label.add_theme_color_override("font_color", Color(0.78, 0.88, 0.96))
	_remap_status_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_remap_status_label.text = (
		"Move with Stick/D-Pad and press A (or click 'Map') on any action, then press "
		+ "the controller button, trigger, or stick direction you want (B / Esc to go back)."
	)
	add_child(_remap_status_label)

	_scroll = ScrollContainer.new()
	_scroll.name = "ControllerRemapScroll"
	_scroll.custom_minimum_size = Vector2(920, 410)
	_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_scroll.follow_focus = true
	add_child(_scroll)

	_remap_list_vbox = VBoxContainer.new()
	_remap_list_vbox.name = "ControllerRemapList"
	_remap_list_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_remap_list_vbox.add_theme_constant_override("separation", 4)
	_scroll.add_child(_remap_list_vbox)

	_binding_labels.clear()
	_map_buttons.clear()
	_clear_buttons.clear()
	_first_map_button = null

	var current_cat := ""
	for spec in ControllerSettings.get_action_specs():
		var action_name := str(spec["action"])
		var label_text := str(spec["label"])
		var cat := str(spec.get("category", ""))
		if cat != current_cat:
			current_cat = cat
			_remap_list_vbox.add_child(_make_section_label(cat.to_upper()))

		var row := HBoxContainer.new()
		row.name = "RemapRow_%s" % action_name
		row.add_theme_constant_override("separation", 8)
		_remap_list_vbox.add_child(row)

		var act_lbl := Label.new()
		act_lbl.name = "ActionLabel_%s" % action_name
		act_lbl.text = label_text
		act_lbl.custom_minimum_size = Vector2(310, 0)
		act_lbl.add_theme_font_size_override("font_size", 13)
		act_lbl.add_theme_color_override("font_color", Color(0.92, 0.94, 0.98))
		row.add_child(act_lbl)

		var bind_lbl := Label.new()
		bind_lbl.name = "BindingLabel_%s" % action_name
		bind_lbl.custom_minimum_size = Vector2(270, 0)
		bind_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		bind_lbl.add_theme_font_size_override("font_size", 13)
		row.add_child(bind_lbl)
		_binding_labels[action_name] = bind_lbl

		var map_btn := _make_button("MapBtn_%s" % action_name, "Map")
		map_btn.custom_minimum_size = Vector2(150, 28)
		map_btn.pressed.connect(func() -> void: start_listening_for_action(action_name))
		row.add_child(map_btn)
		_map_buttons[action_name] = map_btn
		if _first_map_button == null:
			_first_map_button = map_btn

		var clr_btn := _make_button("ClearBtn_%s" % action_name, "Clear")
		clr_btn.custom_minimum_size = Vector2(72, 28)
		clr_btn.pressed.connect(func() -> void: _on_clear_action_binding(action_name))
		row.add_child(clr_btn)
		_clear_buttons[action_name] = clr_btn

	var footer_row := HBoxContainer.new()
	footer_row.name = "ControllerSettingsFooterRow"
	footer_row.add_theme_constant_override("separation", 12)
	add_child(footer_row)

	_reset_button = _make_button("ResetControllerDefaultsButton", "Reset to Defaults")
	_reset_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_reset_button.pressed.connect(_on_reset_defaults_pressed)
	footer_row.add_child(_reset_button)

	_back_button = _make_button("ControllerBackButton", "Back to Pause Menu")
	_back_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_back_button.pressed.connect(func() -> void: back_requested.emit())
	footer_row.add_child(_back_button)

	refresh_bindings_ui()


func _ready() -> void:
	if _first_map_button != null and _back_button != null:
		_first_map_button.focus_neighbor_top = _back_button.get_path()
		var first_clr := _clear_buttons.get("cyclic_forward", null) as Button
		if first_clr != null:
			first_clr.focus_neighbor_top = _back_button.get_path()
		_back_button.focus_neighbor_bottom = _first_map_button.get_path()
		if _reset_button != null:
			_reset_button.focus_neighbor_bottom = _first_map_button.get_path()


func set_listen_axis_baseline(device_id: int, axis: int, val: float) -> void:
	_axis_baselines["%d:%d" % [device_id, axis]] = val


func _make_section_label(text_val: String) -> Label:
	var lbl := Label.new()
	lbl.text = text_val
	lbl.add_theme_font_size_override("font_size", 12)
	lbl.add_theme_color_override("font_color", Color(0.92, 0.42, 0.44))
	return lbl


func _make_button(btn_name: String, label_text: String) -> Button:
	var btn := Button.new()
	btn.name = btn_name
	btn.text = label_text
	btn.focus_mode = Control.FOCUS_ALL
	btn.custom_minimum_size = Vector2(0, 32)
	return btn
