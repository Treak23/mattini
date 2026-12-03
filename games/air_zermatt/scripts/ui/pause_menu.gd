class_name PauseMenu
extends CanvasLayer
## Always-active pause overlay (Esc / Joypad Start) with gamepad focus and joypad diagnostics.

signal resume_requested
signal reset_requested
signal world_switch_requested
signal sas_toggle_requested
signal audio_muted_changed(muted: bool)
signal quit_requested

const BRAND_EMBLEM_PATH := "res://assets/ui/brand_emblem.png"

var is_paused: bool = false
var is_muted: bool = false
var sas_enabled: bool = true
var world_name: String = "stylized_zermatt"

var _backdrop: ColorRect
var _panel: PanelContainer
var _title_label: Label
var _joypad_label: Label
var _bindings_label: Label
var _resume_button: Button
var _reset_button: Button
var _switch_world_button: Button
var _sas_toggle_button: Button
var _mute_audio_button: Button
var _quit_button: Button


func _init() -> void:
	layer = 20
	process_mode = Node.PROCESS_MODE_ALWAYS


func _ready() -> void:
	layer = 20
	process_mode = Node.PROCESS_MODE_ALWAYS
	_build_ui()
	_backdrop.visible = false
	_backdrop.mouse_filter = Control.MOUSE_FILTER_IGNORE
	if not Input.joy_connection_changed.is_connected(_on_joy_connection_changed):
		Input.joy_connection_changed.connect(_on_joy_connection_changed)
	refresh_joypad_status()
	_refresh_button_labels()
	if _can_manage_cursor():
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED


func _exit_tree() -> void:
	if Input.joy_connection_changed.is_connected(_on_joy_connection_changed):
		Input.joy_connection_changed.disconnect(_on_joy_connection_changed)
	if is_paused and get_tree() != null:
		get_tree().paused = false


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("pause") and not event.is_echo():
		set_paused(not is_paused)
		var vp := get_viewport()
		if vp != null:
			vp.set_input_as_handled()


func is_open() -> bool:
	return is_paused


func set_paused(paused: bool) -> void:
	is_paused = paused
	if get_tree() != null:
		get_tree().paused = paused
	if _backdrop != null:
		_backdrop.visible = paused
		_backdrop.mouse_filter = (
			Control.MOUSE_FILTER_STOP if paused else Control.MOUSE_FILTER_IGNORE
		)
	if paused:
		refresh_joypad_status()
		_refresh_button_labels()
		if _resume_button != null and _resume_button.is_inside_tree():
			_resume_button.grab_focus()
		if _can_manage_cursor():
			Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	else:
		if _can_manage_cursor():
			Input.mouse_mode = Input.MOUSE_MODE_CAPTURED


func set_sas_enabled(enabled: bool) -> void:
	sas_enabled = enabled
	_refresh_button_labels()


func set_world_name(active_world: String) -> void:
	world_name = active_world
	_refresh_button_labels()


func set_audio_muted(muted: bool) -> void:
	is_muted = muted
	_apply_master_mute(muted)
	_refresh_button_labels()


func refresh_joypad_status() -> void:
	if _joypad_label == null:
		return
	var ids := Input.get_connected_joypads()
	if ids.is_empty():
		_joypad_label.text = "Controllers: None detected (Keyboard + Mouse active)"
		return
	var names := PackedStringArray()
	for id in ids:
		var jname := Input.get_joy_name(id)
		if jname.is_empty():
			jname = "Gamepad"
		names.append("[%d] %s" % [id, jname])
	_joypad_label.text = "Controllers (%d): %s" % [ids.size(), ", ".join(names)]


func _on_joy_connection_changed(_device: int, _connected: bool) -> void:
	refresh_joypad_status()


func _on_resume_pressed() -> void:
	set_paused(false)
	resume_requested.emit()


func _on_reset_pressed() -> void:
	set_paused(false)
	reset_requested.emit()


func _on_switch_world_pressed() -> void:
	set_paused(false)
	world_switch_requested.emit()


func _on_sas_toggle_pressed() -> void:
	sas_enabled = not sas_enabled
	_refresh_button_labels()
	sas_toggle_requested.emit()


func _on_mute_audio_pressed() -> void:
	is_muted = not is_muted
	_apply_master_mute(is_muted)
	_refresh_button_labels()
	audio_muted_changed.emit(is_muted)


func _on_quit_pressed() -> void:
	quit_requested.emit()
	if _can_manage_cursor() and get_tree() != null:
		get_tree().quit()


func _apply_master_mute(muted: bool) -> void:
	if AudioServer.get_bus_count() > 0:
		AudioServer.set_bus_mute(0, muted)


func _refresh_button_labels() -> void:
	if _sas_toggle_button != null:
		_sas_toggle_button.text = (
			"SAS Flight Mode: ASSISTED (ON)" if sas_enabled else "SAS Flight Mode: PRO (OFF)"
		)
	if _mute_audio_button != null:
		_mute_audio_button.text = "Audio: MUTED" if is_muted else "Audio: ON"
	if _switch_world_button != null:
		if world_name == "stylized_zermatt":
			_switch_world_button.text = "Switch World (to Proving Ground)"
		else:
			_switch_world_button.text = "Switch World (to Stylized Zermatt)"


func _can_manage_cursor() -> bool:
	if DisplayServer.get_name() == "headless":
		return false
	var tree := get_tree()
	if tree != null and tree.root != null:
		if tree.root.get_node_or_null("GutRunner") != null:
			return false
	for arg in OS.get_cmdline_args():
		if "gut" in arg.to_lower():
			return false
	return true


func _build_ui() -> void:
	_backdrop = ColorRect.new()
	_backdrop.name = "PauseBackdrop"
	_backdrop.color = Color(0.03, 0.05, 0.08, 0.72)
	_backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_backdrop.process_mode = Node.PROCESS_MODE_ALWAYS
	add_child(_backdrop)

	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_backdrop.add_child(center)

	_panel = PanelContainer.new()
	_panel.name = "PausePanel"
	_panel.custom_minimum_size = Vector2(560, 0)
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.08, 0.10, 0.14, 0.96)
	style.border_color = Color(0.8392, 0.1216, 0.1529)
	style.set_border_width_all(3)
	style.set_corner_radius_all(10)
	style.set_content_margin_all(22)
	_panel.add_theme_stylebox_override("panel", style)
	center.add_child(_panel)

	var vbox := VBoxContainer.new()
	vbox.add_theme_constant_override("separation", 10)
	_panel.add_child(vbox)

	var header_row := HBoxContainer.new()
	header_row.add_theme_constant_override("separation", 10)
	vbox.add_child(header_row)

	if ResourceLoader.exists(BRAND_EMBLEM_PATH):
		var emblem_tex := ResourceLoader.load(BRAND_EMBLEM_PATH) as Texture2D
		if emblem_tex != null:
			var emblem := TextureRect.new()
			emblem.name = "BrandEmblemTexture"
			emblem.texture = emblem_tex
			emblem.custom_minimum_size = Vector2(36, 36)
			emblem.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			emblem.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			header_row.add_child(emblem)

	_title_label = Label.new()
	_title_label.name = "PauseTitleLabel"
	_title_label.text = "AIR ZERMATT  —  FLIGHT PAUSED"
	_title_label.add_theme_font_size_override("font_size", 20)
	_title_label.add_theme_color_override("font_color", Color(0.96, 0.96, 0.98))
	header_row.add_child(_title_label)

	_joypad_label = Label.new()
	_joypad_label.name = "JoypadStatusLabel"
	_joypad_label.add_theme_font_size_override("font_size", 13)
	_joypad_label.add_theme_color_override("font_color", Color(0.72, 0.88, 0.78))
	_joypad_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	vbox.add_child(_joypad_label)

	_resume_button = _make_button("ResumeButton", "Resume Flight")
	_resume_button.pressed.connect(_on_resume_pressed)
	vbox.add_child(_resume_button)

	_reset_button = _make_button("ResetButton", "Reset to Helipad")
	_reset_button.pressed.connect(_on_reset_pressed)
	vbox.add_child(_reset_button)

	_switch_world_button = _make_button("SwitchWorldButton", "Switch World")
	_switch_world_button.pressed.connect(_on_switch_world_pressed)
	vbox.add_child(_switch_world_button)

	_sas_toggle_button = _make_button("SasToggleButton", "SAS Flight Mode: ASSISTED (ON)")
	_sas_toggle_button.pressed.connect(_on_sas_toggle_pressed)
	vbox.add_child(_sas_toggle_button)

	_mute_audio_button = _make_button("MuteAudioButton", "Audio: ON")
	_mute_audio_button.pressed.connect(_on_mute_audio_pressed)
	vbox.add_child(_mute_audio_button)

	_quit_button = _make_button("QuitButton", "Quit to Desktop")
	_quit_button.pressed.connect(_on_quit_pressed)
	vbox.add_child(_quit_button)

	_resume_button.focus_neighbor_top = _quit_button.get_path()
	_quit_button.focus_neighbor_bottom = _resume_button.get_path()

	_bindings_label = Label.new()
	_bindings_label.name = "BindingsLabel"
	_bindings_label.add_theme_font_size_override("font_size", 12)
	_bindings_label.add_theme_color_override("font_color", Color(0.74, 0.79, 0.86))
	_bindings_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_bindings_label.text = (
		"KEYBOARD & MOUSE:\n"
		+ "W/S/A/D Cyclic | Shift/Ctrl Climb/Descend (Release = Auto-Hover) | Q/E Yaw\n"
		+ "Mouse / Trackpad Orbit | Wheel Winch | Space Hook | X (1s) Jettison\n"
		+ "1-4 Dispatch | C Cam | Z SAS | R Reset | Tab/M Kneeboard | F2 World | Esc Pause\n\n"
		+ "CONTROLLER / STEAM CONTROLLER:\n"
		+ "L-Stick Cyclic | RT/LT Climb/Descend (Release = Auto-Hover) | RB/LB Yaw\n"
		+ "R-Stick / Trackpad Orbit (R3 Recenter) | D-Up/Dn Winch | A Hook | X (1s) Jettison\n"
		+ "Y Cam | D-Left SAS | D-Right Reset | Back Kneeboard | Start Pause"
	)
	vbox.add_child(_bindings_label)


func _make_button(btn_name: String, label_text: String) -> Button:
	var btn := Button.new()
	btn.name = btn_name
	btn.text = label_text
	btn.focus_mode = Control.FOCUS_ALL
	btn.custom_minimum_size = Vector2(0, 34)
	return btn
