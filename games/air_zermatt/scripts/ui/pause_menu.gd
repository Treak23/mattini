class_name PauseMenu
extends CanvasLayer
## Always-active pause overlay (Esc / Joypad Start) with Audio Sliders, Day/Night,
## Camera/HUD, Graphics Quality, and live Steam Controller diagnostic strip (v0.4.0).

signal resume_requested
signal reset_requested
signal world_switch_requested
signal sas_toggle_requested
signal audio_muted_changed(muted: bool)
signal music_enabled_changed(enabled: bool)
signal music_volume_changed(linear: float)
signal sfx_enabled_changed(enabled: bool)
signal sfx_volume_changed(linear: float)
signal quit_requested

signal time_passing_changed(enabled: bool)
signal time_scale_changed(scale_value: float)
signal time_of_day_selected(hours: float)
signal external_fov_changed(fov_deg: float)
signal follow_cam_altimeter_changed(enabled: bool)
signal graphics_quality_changed(quality_name: String)
signal controller_mappings_changed
signal hq_operations_requested
signal photo_mode_changed(active: bool)
signal main_menu_requested
signal season_selected(season_id: String)
signal title_settings_closed

const BRAND_EMBLEM_PATH := "res://assets/ui/brand_emblem.png"
const BACKDROP_DEFAULT_COLOR := Color(0.03, 0.05, 0.08, 0.72)
const SEASONS := [
	{"id": "summer", "name": "SeasonSummerButton", "label": "Summer"},
	{"id": "autumn", "name": "SeasonAutumnButton", "label": "Autumn"},
	{"id": "winter", "name": "SeasonWinterButton", "label": "Winter"},
]
const TIME_PRESETS := [
	{"name": "TimePresetDawnButton", "label": "Dawn 06:15", "hours": 6.25},
	{"name": "TimePresetMorningButton", "label": "Morning 09:30", "hours": 9.5},
	{"name": "TimePresetNoonButton", "label": "Noon 13:00", "hours": 13.0},
	{"name": "TimePresetAlpenglowButton", "label": "Alpenglow 19:45", "hours": 19.75},
	{"name": "TimePresetNightButton", "label": "Night 23:00", "hours": 23.0},
]
const TIME_SCALES := [
	{"name": "Speed1xButton", "label": "1x", "scale": 1.0},
	{"name": "Speed60xButton", "label": "60x", "scale": 60.0},
	{"name": "Speed240xButton", "label": "240x", "scale": 240.0},
]
const GRAPHICS_QUALITIES := [
	{"name": "QualityUltraButton", "label": "Ultra RTX"},
	{"name": "QualityHighButton", "label": "High"},
	{"name": "QualityPerfButton", "label": "Performance"},
]

var is_paused: bool = false
var is_photo_mode: bool = false
var season_id: String = "summer"
var is_muted: bool = false
var music_enabled: bool = true
var music_volume: float = 0.70
var sfx_enabled: bool = true
var sfx_volume: float = 0.85
var sas_enabled: bool = true
var world_name: String = "stylized_zermatt"

var time_passing_enabled: bool = true
var time_scale_value: float = 60.0
var external_fov_deg: float = 72.0
var follow_cam_altimeter_enabled: bool = true
var graphics_quality: String = "High"

var day_night_controller: Node = null
var world_loader: Node = null
var controller_settings_path: String = ""

var _backdrop: ColorRect
var _panel: PanelContainer
var _title_label: Label
var _joypad_label: Label
var _controller_live_label: Label
var _bindings_label: Label
var _main_content: VBoxContainer
var _scroll: ScrollContainer
var _controller_panel: ControllerSettingsPanel

var _back_to_title_button: Button
var _resume_button: Button
var _reset_button: Button
var _switch_world_button: Button
var _sas_toggle_button: Button
var _music_toggle_button: Button
var _music_volume_label: Label
var _music_volume_slider: HSlider
var _sfx_toggle_button: Button
var _sfx_volume_label: Label
var _sfx_volume_slider: HSlider
var _quit_button: Button
var _hq_operations_button: Button
var _photo_mode_button: Button
var _main_menu_button: Button
var _controller_settings_button: Button

var _day_night_section_label: Label
var _time_ctrl_row: HBoxContainer
var _presets_row: HBoxContainer
var _season_section_label: Label
var _season_row: HBoxContainer
var _opened_from_title_settings: bool = false

var _time_passing_button: Button
var _speed_buttons: Dictionary = {}
var _preset_buttons: Array[Button] = []
var _season_buttons: Dictionary = {}
var _fov_value_label: Label
var _fov_slider: HSlider
var _follow_altimeter_button: Button
var _quality_buttons: Dictionary = {}


func _init() -> void:
	layer = 20
	process_mode = Node.PROCESS_MODE_ALWAYS


func _ready() -> void:
	layer = 20
	process_mode = Node.PROCESS_MODE_ALWAYS
	ControllerSettings.ensure_ui_joypad_navigation()
	HeliAudioSynth.ensure_audio_buses()
	_build_ui()
	_backdrop.visible = false
	_backdrop.mouse_filter = Control.MOUSE_FILTER_IGNORE
	if not Input.joy_connection_changed.is_connected(_on_joy_connection_changed):
		Input.joy_connection_changed.connect(_on_joy_connection_changed)
	_refresh_joypad_status()
	_refresh_button_labels()
	if _can_manage_cursor():
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED


func _process(_delta: float) -> void:
	if is_paused:
		_refresh_joypad_status()


func _exit_tree() -> void:
	if Input.joy_connection_changed.is_connected(_on_joy_connection_changed):
		Input.joy_connection_changed.disconnect(_on_joy_connection_changed)
	if is_paused and get_tree() != null:
		get_tree().paused = false


func _input(event: InputEvent) -> void:
	if not is_paused or _controller_panel == null:
		return
	if _controller_panel.handle_input_event(event):
		var vp := get_viewport()
		if vp != null:
			vp.set_input_as_handled()


func _unhandled_input(event: InputEvent) -> void:
	if (
		is_paused
		and _controller_panel != null
		and not _controller_panel.get_listening_action().is_empty()
	):
		return
	if (
		is_paused
		and is_photo_mode
		and (
			(event.is_action_pressed("pause") and not event.is_echo())
			or (event.is_action_pressed("ui_cancel") and not event.is_echo())
		)
	):
		set_photo_mode(false)
		var vp_photo := get_viewport()
		if vp_photo != null:
			vp_photo.set_input_as_handled()
		return
	if (
		is_paused
		and _controller_panel != null
		and _controller_panel.visible
		and event.is_action_pressed("ui_cancel")
		and not event.is_action_pressed("pause")
		and not event.is_echo()
	):
		_close_controller_settings()
		var vp_cancel := get_viewport()
		if vp_cancel != null:
			vp_cancel.set_input_as_handled()
		return
	if (
		is_paused
		and (_controller_panel == null or not _controller_panel.visible)
		and event.is_action_pressed("ui_cancel")
		and not event.is_action_pressed("pause")
		and not event.is_echo()
	):
		_on_resume_pressed()
		var vp_resume := get_viewport()
		if vp_resume != null:
			vp_resume.set_input_as_handled()
		return
	if event.is_action_pressed("pause") and not event.is_echo():
		set_paused(not is_paused)
		var vp := get_viewport()
		if vp != null:
			vp.set_input_as_handled()


func is_open() -> bool:
	return is_paused


func set_paused(paused: bool) -> void:
	_set_paused_internal(paused, false)


func open_from_title_settings() -> void:
	_set_paused_internal(true, true)


func _set_paused_internal(paused: bool, from_title_settings: bool) -> void:
	if _controller_panel != null:
		_controller_panel.cancel_listening()
		_controller_panel.settings_path = controller_settings_path
	var was_photo := is_photo_mode
	var was_from_title := _opened_from_title_settings
	is_photo_mode = false
	is_paused = paused
	_opened_from_title_settings = paused and from_title_settings
	if get_tree() != null:
		get_tree().paused = paused
	if _panel != null:
		_panel.visible = true
	if _backdrop != null:
		_backdrop.color = BACKDROP_DEFAULT_COLOR
		_backdrop.visible = paused
		_backdrop.mouse_filter = (
			Control.MOUSE_FILTER_STOP if paused else Control.MOUSE_FILTER_IGNORE
		)
	_show_controller_settings(false)
	if was_photo:
		photo_mode_changed.emit(false)
	if paused:
		_apply_title_settings_visibility(_opened_from_title_settings)
		_refresh_joypad_status()
		_refresh_button_labels()
		_refresh_controller_bindings_ui()
		var focus_btn := (
			_back_to_title_button if _opened_from_title_settings else _resume_button
		)
		if focus_btn != null and focus_btn.is_inside_tree():
			focus_btn.grab_focus()
		if _can_manage_cursor():
			Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	else:
		_apply_title_settings_visibility(false)
		if was_from_title:
			_restore_title_overlay_focus()
			title_settings_closed.emit()
		elif _can_manage_cursor():
			Input.mouse_mode = Input.MOUSE_MODE_CAPTURED


func _apply_title_settings_visibility(title_mode: bool) -> void:
	if _title_label != null:
		_title_label.text = (
			"AIR ZERMATT  —  SETTINGS" if title_mode else "AIR ZERMATT v0.4.0  —  FLIGHT PAUSED"
		)
	if _back_to_title_button != null:
		_back_to_title_button.visible = title_mode
	for ctrl in [
		_resume_button, _reset_button, _switch_world_button, _hq_operations_button,
		_sas_toggle_button, _photo_mode_button, _main_menu_button,
		_day_night_section_label, _time_ctrl_row, _presets_row, _season_section_label, _season_row,
	]:
		if ctrl != null:
			ctrl.visible = not title_mode
	if _sfx_volume_slider != null:
		var top_target := _back_to_title_button if title_mode else _resume_button
		if top_target != null:
			top_target.focus_neighbor_top = _sfx_volume_slider.get_path()
			_sfx_volume_slider.focus_neighbor_bottom = top_target.get_path()


func _restore_title_overlay_focus() -> void:
	if _can_manage_cursor():
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	var parent := get_parent()
	if parent == null:
		return
	for sibling in parent.get_children():
		if sibling is TitleStartOverlay and (sibling as TitleStartOverlay).is_open():
			(sibling as TitleStartOverlay).focus_settings_button()
			return


func set_photo_mode(active: bool) -> void:
	if active and not is_paused:
		set_paused(true)
	var changed := is_photo_mode != active
	is_photo_mode = active
	if _panel != null:
		_panel.visible = not active
	if _backdrop != null:
		_backdrop.color = Color(0.0, 0.0, 0.0, 0.0) if active else BACKDROP_DEFAULT_COLOR
		_backdrop.mouse_filter = (
			Control.MOUSE_FILTER_IGNORE
			if (active or not is_paused)
			else Control.MOUSE_FILTER_STOP
		)
	if not active and is_paused:
		if _photo_mode_button != null and _photo_mode_button.is_inside_tree():
			_photo_mode_button.grab_focus()
		elif _resume_button != null and _resume_button.is_inside_tree():
			_resume_button.grab_focus()
	if changed:
		photo_mode_changed.emit(active)


func set_season_id(new_season_id: String) -> void:
	season_id = new_season_id.strip_edges().to_lower()
	_refresh_button_labels()


func set_world_nodes(dn_controller: Node, loader: Node) -> void:
	day_night_controller = dn_controller
	world_loader = loader


func set_sas_enabled(enabled: bool) -> void:
	sas_enabled = enabled
	_refresh_button_labels()


func set_world_name(active_world: String) -> void:
	world_name = active_world
	_refresh_button_labels()


func set_audio_muted(muted: bool) -> void:
	is_muted = muted
	sfx_enabled = not muted
	_apply_bus_state(HeliAudioSynth.BUS_SFX, sfx_enabled, sfx_volume)
	_refresh_button_labels()


func set_music_enabled(enabled: bool) -> void:
	music_enabled = enabled
	_apply_bus_state(HeliAudioSynth.BUS_MUSIC, music_enabled, music_volume)
	_refresh_button_labels()


func set_music_volume(linear: float) -> void:
	music_volume = clampf(linear, 0.0, 1.0)
	if _music_volume_slider != null:
		_music_volume_slider.set_value_no_signal(roundf(music_volume * 100.0))
	_apply_bus_state(HeliAudioSynth.BUS_MUSIC, music_enabled, music_volume)
	_refresh_button_labels()


func set_sfx_enabled(enabled: bool) -> void:
	sfx_enabled = enabled
	is_muted = not enabled
	_apply_bus_state(HeliAudioSynth.BUS_SFX, sfx_enabled, sfx_volume)
	_refresh_button_labels()


func set_sfx_volume(linear: float) -> void:
	sfx_volume = clampf(linear, 0.0, 1.0)
	if _sfx_volume_slider != null:
		_sfx_volume_slider.set_value_no_signal(roundf(sfx_volume * 100.0))
	_apply_bus_state(HeliAudioSynth.BUS_SFX, sfx_enabled, sfx_volume)
	_refresh_button_labels()


func sync_audio_settings(
	music_on: bool,
	music_vol: float,
	sfx_on: bool,
	sfx_vol: float,
) -> void:
	music_enabled = music_on
	music_volume = clampf(music_vol, 0.0, 1.0)
	sfx_enabled = sfx_on
	is_muted = not sfx_on
	sfx_volume = clampf(sfx_vol, 0.0, 1.0)
	if _music_volume_slider != null:
		_music_volume_slider.set_value_no_signal(roundf(music_volume * 100.0))
	if _sfx_volume_slider != null:
		_sfx_volume_slider.set_value_no_signal(roundf(sfx_volume * 100.0))
	_apply_bus_state(HeliAudioSynth.BUS_MUSIC, music_enabled, music_volume)
	_apply_bus_state(HeliAudioSynth.BUS_SFX, sfx_enabled, sfx_volume)
	_refresh_button_labels()


func set_time_passing(enabled: bool) -> void:
	time_passing_enabled = enabled
	_refresh_button_labels()


func set_time_scale(scale_value: float) -> void:
	time_scale_value = scale_value
	_refresh_button_labels()


func _set_external_fov(fov_deg: float) -> void:
	external_fov_deg = clampf(fov_deg, 55.0, 95.0)
	if _fov_slider != null:
		_fov_slider.set_value_no_signal(external_fov_deg)
	_refresh_button_labels()


func _set_follow_cam_altimeter_enabled(enabled: bool) -> void:
	follow_cam_altimeter_enabled = enabled
	_refresh_button_labels()


func set_graphics_quality(quality_name: String) -> void:
	graphics_quality = quality_name
	_refresh_button_labels()


func _refresh_joypad_status() -> void:
	if _joypad_label == null:
		return
	var diag := SteamControllerMapper.get_active_diagnostic_summary()
	var count := int(diag.get("connected_count", 0))
	if count <= 0:
		_joypad_label.text = "Controllers: None detected (Keyboard + Mouse active)"
	else:
		var dev_name := str(diag.get("device_name", "Gamepad"))
		var guid := str(diag.get("guid", ""))
		var mapped_txt := "Mapped" if bool(diag.get("mapped", false)) else "Unmapped"
		var steam_tag := " [Steam Controller]" if bool(diag.get("is_steam_controller", false)) else ""
		_joypad_label.text = (
			"Controller (%d): [%d] %s%s | %s | GUID: %s"
			% [count, int(diag.get("device_id", 0)), dev_name, steam_tag, mapped_txt, guid]
		)
	if _controller_live_label != null:
		var summary_txt := str(diag.get("summary_text", ""))
		if SteamControllerMapper.needs_lizard_mode_switch_hint():
			summary_txt += "\n" + SteamControllerMapper.get_lizard_mode_hint_text()
		_controller_live_label.text = summary_txt


func _on_joy_connection_changed(_device: int, _connected: bool) -> void:
	_refresh_joypad_status()


func _on_resume_pressed() -> void:
	set_paused(false)
	resume_requested.emit()


func _on_reset_pressed() -> void:
	set_paused(false)
	reset_requested.emit()


func _on_switch_world_pressed() -> void:
	set_paused(false)
	world_switch_requested.emit()


func _on_hq_operations_pressed() -> void:
	set_paused(false)
	hq_operations_requested.emit()


func _on_photo_mode_pressed() -> void:
	set_photo_mode(true)


func _on_main_menu_pressed() -> void:
	set_paused(false)
	main_menu_requested.emit()


func _on_season_pressed(sid: String) -> void:
	season_id = sid
	_refresh_button_labels()
	season_selected.emit(sid)


func _on_sas_toggle_pressed() -> void:
	sas_enabled = not sas_enabled
	_refresh_button_labels()
	sas_toggle_requested.emit()


func _on_music_toggle_pressed() -> void:
	music_enabled = not music_enabled
	_apply_bus_state(HeliAudioSynth.BUS_MUSIC, music_enabled, music_volume)
	_refresh_button_labels()
	music_enabled_changed.emit(music_enabled)


func _on_music_volume_slider_changed(new_value: float) -> void:
	music_volume = clampf(new_value / 100.0, 0.0, 1.0)
	_apply_bus_state(HeliAudioSynth.BUS_MUSIC, music_enabled, music_volume)
	_refresh_button_labels()
	music_volume_changed.emit(music_volume)


func _on_sfx_toggle_pressed() -> void:
	sfx_enabled = not sfx_enabled
	is_muted = not sfx_enabled
	_apply_bus_state(HeliAudioSynth.BUS_SFX, sfx_enabled, sfx_volume)
	_refresh_button_labels()
	sfx_enabled_changed.emit(sfx_enabled)
	audio_muted_changed.emit(is_muted)


func _on_sfx_volume_slider_changed(new_value: float) -> void:
	sfx_volume = clampf(new_value / 100.0, 0.0, 1.0)
	_apply_bus_state(HeliAudioSynth.BUS_SFX, sfx_enabled, sfx_volume)
	_refresh_button_labels()
	sfx_volume_changed.emit(sfx_volume)


func _on_quit_pressed() -> void:
	quit_requested.emit()
	if _can_manage_cursor() and get_tree() != null:
		get_tree().quit()


func _on_time_passing_pressed() -> void:
	time_passing_enabled = not time_passing_enabled
	_refresh_button_labels()
	if day_night_controller != null and day_night_controller.has_method("set_time_passing"):
		day_night_controller.call("set_time_passing", time_passing_enabled)
	time_passing_changed.emit(time_passing_enabled)


func _on_time_scale_pressed(scale_value: float) -> void:
	time_scale_value = scale_value
	_refresh_button_labels()
	if day_night_controller != null and day_night_controller.has_method("set_time_scale"):
		day_night_controller.call("set_time_scale", scale_value)
	time_scale_changed.emit(scale_value)


func _on_time_preset_pressed(hours: float) -> void:
	if day_night_controller != null and day_night_controller.has_method("set_time_of_day_hours"):
		day_night_controller.call("set_time_of_day_hours", hours)
	time_of_day_selected.emit(hours)


func _on_fov_slider_changed(new_value: float) -> void:
	external_fov_deg = clampf(new_value, 55.0, 95.0)
	_refresh_button_labels()
	external_fov_changed.emit(external_fov_deg)


func _on_follow_altimeter_pressed() -> void:
	follow_cam_altimeter_enabled = not follow_cam_altimeter_enabled
	_refresh_button_labels()
	follow_cam_altimeter_changed.emit(follow_cam_altimeter_enabled)


func _on_graphics_quality_pressed(quality_name: String) -> void:
	graphics_quality = quality_name
	_refresh_button_labels()
	if world_loader != null and world_loader.has_method("set_graphics_quality"):
		world_loader.call("set_graphics_quality", quality_name)
	if day_night_controller != null and day_night_controller.has_method("set_graphics_quality"):
		day_night_controller.call("set_graphics_quality", quality_name)
	graphics_quality_changed.emit(quality_name)


func _apply_bus_state(bus_name: StringName, enabled_val: bool, linear_vol: float) -> void:
	HeliAudioSynth.ensure_audio_buses()
	var idx := AudioServer.get_bus_index(bus_name)
	if idx == -1:
		return
	var clamped_vol := clampf(linear_vol, 0.0, 1.0)
	AudioServer.set_bus_mute(idx, not enabled_val or clamped_vol <= 0.0001)
	AudioServer.set_bus_volume_db(idx, linear_to_db(maxf(clamped_vol, 0.0001)))


func _refresh_button_labels() -> void:
	if _sas_toggle_button != null:
		_sas_toggle_button.text = (
			"SAS Flight Mode: ASSISTED (ON)" if sas_enabled else "SAS Flight Mode: PRO (OFF)"
		)
	if _music_toggle_button != null:
		_music_toggle_button.text = "Music: ON" if music_enabled else "Music: OFF"
	if _music_volume_label != null:
		_music_volume_label.text = "Music Volume: %d%%" % roundi(music_volume * 100.0)
	if _sfx_toggle_button != null:
		_sfx_toggle_button.text = "Sound (SFX): ON" if sfx_enabled else "Sound (SFX): OFF"
	if _sfx_volume_label != null:
		_sfx_volume_label.text = "Sound Volume: %d%%" % roundi(sfx_volume * 100.0)
	if _switch_world_button != null:
		_switch_world_button.text = (
			"Switch World (to Proving Ground)"
			if world_name == "stylized_zermatt"
			else "Switch World (to Stylized Zermatt)"
		)
	if _time_passing_button != null:
		_time_passing_button.text = "Time Passing: ON" if time_passing_enabled else "Time Passing: OFF"
	for scale_val in _speed_buttons.keys():
		var btn: Button = _speed_buttons[scale_val]
		var base_lbl := "%dx" % roundi(float(scale_val))
		btn.text = "[%s]" % base_lbl if is_equal_approx(float(scale_val), time_scale_value) else base_lbl
	if _fov_value_label != null:
		_fov_value_label.text = "External FOV: %d°" % roundi(external_fov_deg)
	if _follow_altimeter_button != null:
		_follow_altimeter_button.text = (
			"Follow-Cam Altimeter: ON" if follow_cam_altimeter_enabled else "Follow-Cam Altimeter: OFF"
		)
	for qname in _quality_buttons.keys():
		var qbtn: Button = _quality_buttons[qname]
		qbtn.text = "[%s]" % str(qname) if str(qname) == graphics_quality else str(qname)
	for sdef in SEASONS:
		var sid := str(sdef["id"])
		var slbl := str(sdef["label"])
		var sbtn: Button = _season_buttons.get(sid)
		if sbtn != null:
			sbtn.text = "[%s]" % slbl if sid == season_id else slbl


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
	_backdrop.color = BACKDROP_DEFAULT_COLOR
	_backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_backdrop.process_mode = Node.PROCESS_MODE_ALWAYS
	add_child(_backdrop)
	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_backdrop.add_child(center)
	_panel = PanelContainer.new()
	_panel.name = "PausePanel"
	_panel.custom_minimum_size = Vector2(980, 560)
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.08, 0.10, 0.14, 0.96)
	style.border_color = Color(0.8392, 0.1216, 0.1529)
	style.set_border_width_all(3)
	style.set_corner_radius_all(10)
	style.set_content_margin_all(20)
	_panel.add_theme_stylebox_override("panel", style)
	center.add_child(_panel)
	var root_vbox := VBoxContainer.new()
	root_vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	root_vbox.size_flags_vertical = Control.SIZE_EXPAND_FILL
	root_vbox.add_theme_constant_override("separation", 10)
	_panel.add_child(root_vbox)
	_build_header(root_vbox)
	_build_controller_strip(root_vbox)
	_scroll = ScrollContainer.new()
	_scroll.name = "PauseScrollContainer"
	_scroll.follow_focus = true
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	root_vbox.add_child(_scroll)
	_main_content = VBoxContainer.new()
	_main_content.name = "PauseMainContent"
	_main_content.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_main_content.add_theme_constant_override("separation", 10)
	_scroll.add_child(_main_content)
	var columns := _make_hbox(_main_content, "PauseColumns", 20)
	var left_col := VBoxContainer.new()
	left_col.name = "FlightActionsColumn"
	left_col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	left_col.add_theme_constant_override("separation", 8)
	columns.add_child(left_col)
	var right_col := VBoxContainer.new()
	right_col.name = "SettingsColumn"
	right_col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right_col.add_theme_constant_override("separation", 8)
	columns.add_child(right_col)
	_build_flight_actions(left_col)
	_build_settings_sections(right_col)
	_build_bindings_footer(_main_content)
	_controller_panel = ControllerSettingsPanel.new()
	_controller_panel.settings_path = controller_settings_path
	_controller_panel.visible = false
	_controller_panel.back_requested.connect(_close_controller_settings)
	_controller_panel.mappings_changed.connect(_on_controller_panel_mappings_changed)
	root_vbox.add_child(_controller_panel)


func _build_header(parent: VBoxContainer) -> void:
	var header_row := _make_hbox(parent, "", 10)
	if ResourceLoader.exists(BRAND_EMBLEM_PATH):
		var emblem_tex := ResourceLoader.load(BRAND_EMBLEM_PATH) as Texture2D
		if emblem_tex != null:
			var emblem := TextureRect.new()
			emblem.name = "BrandEmblemTexture"
			emblem.texture = emblem_tex
			emblem.custom_minimum_size = Vector2(34, 34)
			emblem.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			emblem.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			header_row.add_child(emblem)
	_title_label = Label.new()
	_title_label.name = "PauseTitleLabel"
	_title_label.text = "AIR ZERMATT v0.4.0  —  FLIGHT PAUSED"
	_title_label.add_theme_font_size_override("font_size", 20)
	_title_label.add_theme_color_override("font_color", Color(0.96, 0.96, 0.98))
	header_row.add_child(_title_label)


func _build_controller_strip(parent: VBoxContainer) -> void:
	var diag_panel := PanelContainer.new()
	diag_panel.name = "ControllerDiagPanel"
	var diag_style := StyleBoxFlat.new()
	diag_style.bg_color = Color(0.05, 0.07, 0.10, 0.90)
	diag_style.border_color = Color(0.28, 0.42, 0.36, 0.70)
	diag_style.set_border_width_all(1)
	diag_style.set_corner_radius_all(6)
	diag_style.set_content_margin_all(8)
	diag_panel.add_theme_stylebox_override("panel", diag_style)
	parent.add_child(diag_panel)
	var diag_vbox := VBoxContainer.new()
	diag_vbox.add_theme_constant_override("separation", 2)
	diag_panel.add_child(diag_vbox)
	_joypad_label = _make_diag_lbl(diag_vbox, "JoypadStatusLabel", 13, Color(0.72, 0.88, 0.78))
	_controller_live_label = _make_diag_lbl(
		diag_vbox, "ControllerLiveLabel", 12, Color(0.68, 0.80, 0.92)
	)


func _make_diag_lbl(parent: Control, lbl_name: String, sz: int, col: Color) -> Label:
	var lbl := Label.new()
	lbl.name = lbl_name
	lbl.add_theme_font_size_override("font_size", sz)
	lbl.add_theme_color_override("font_color", col)
	lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	parent.add_child(lbl)
	return lbl


func _build_flight_actions(parent: VBoxContainer) -> void:
	parent.add_child(_make_section_label("FLIGHT & DISPATCH"))
	_back_to_title_button = _add_btn(
		parent, "BackToTitleButton", "Back to Title Screen", _on_resume_pressed
	)
	_back_to_title_button.visible = false
	_resume_button = _add_btn(parent, "ResumeButton", "Resume Flight", _on_resume_pressed)
	_reset_button = _add_btn(parent, "ResetButton", "Reset to Helipad", _on_reset_pressed)
	_switch_world_button = _add_btn(
		parent, "SwitchWorldButton", "Switch World", _on_switch_world_pressed
	)
	_hq_operations_button = _add_btn(
		parent, "HqOperationsButton", "HQ Operations / Fleet & Shift...", _on_hq_operations_pressed
	)
	_sas_toggle_button = _add_btn(
		parent, "SasToggleButton", "SAS Flight Mode: ASSISTED (ON)", _on_sas_toggle_pressed
	)
	_photo_mode_button = _add_btn(
		parent, "PhotoModeButton", "Photo Orbit Mode (Hide Menu)", _on_photo_mode_pressed
	)
	_main_menu_button = _add_btn(
		parent, "MainMenuButton", "Return to Start Screen", _on_main_menu_pressed
	)
	_quit_button = _add_btn(parent, "QuitButton", "Quit to Desktop", _on_quit_pressed)
	parent.add_child(_make_section_label("AUDIO (MUSIC & SFX)"))
	var mr := _build_audio_row(
		parent, "MusicAudioRow", "MusicToggleButton", "Music: ON", "MusicVolumeLabel",
		"Music Volume: 70%", "MusicVolumeSlider", music_volume,
		_on_music_toggle_pressed, _on_music_volume_slider_changed
	)
	_music_toggle_button = mr["toggle"]
	_music_volume_label = mr["label"]
	_music_volume_slider = mr["slider"]
	var sr := _build_audio_row(
		parent, "SfxAudioRow", "SfxToggleButton", "Sound (SFX): ON", "SfxVolumeLabel",
		"Sound Volume: 85%", "SfxVolumeSlider", sfx_volume,
		_on_sfx_toggle_pressed, _on_sfx_volume_slider_changed
	)
	_sfx_toggle_button = sr["toggle"]
	_sfx_volume_label = sr["label"]
	_sfx_volume_slider = sr["slider"]
	_resume_button.focus_neighbor_top = _sfx_volume_slider.get_path()
	_sfx_volume_slider.focus_neighbor_bottom = _resume_button.get_path()


func _add_btn(parent: Control, btn_name: String, label_text: String, cb: Callable) -> Button:
	var btn := _make_button(btn_name, label_text)
	btn.pressed.connect(cb)
	parent.add_child(btn)
	return btn


func _build_audio_row(
	parent: VBoxContainer, row_name: String, btn_name: String, btn_txt: String,
	lbl_name: String, lbl_txt: String, slider_name: String, init_vol: float,
	toggle_cb: Callable, slider_cb: Callable,
) -> Dictionary:
	var row := _make_hbox(parent, row_name, 8)
	var tbtn := _add_btn(row, btn_name, btn_txt, toggle_cb)
	tbtn.custom_minimum_size = Vector2(145, 32)
	var vlbl := Label.new()
	vlbl.name = lbl_name
	vlbl.text = lbl_txt
	vlbl.custom_minimum_size = Vector2(140, 0)
	vlbl.add_theme_font_size_override("font_size", 13)
	vlbl.add_theme_color_override("font_color", Color(0.90, 0.94, 0.98))
	row.add_child(vlbl)
	var slider := HSlider.new()
	slider.name = slider_name
	slider.max_value = 100.0
	slider.step = 1.0
	slider.value = roundf(init_vol * 100.0)
	slider.focus_mode = Control.FOCUS_ALL
	slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	slider.value_changed.connect(slider_cb)
	row.add_child(slider)
	return {"toggle": tbtn, "label": vlbl, "slider": slider}


func _build_settings_sections(parent: VBoxContainer) -> void:
	_day_night_section_label = _make_section_label("DAY / NIGHT CYCLE")
	parent.add_child(_day_night_section_label)
	_time_ctrl_row = _make_hbox(parent, "")
	_time_passing_button = _add_btn(
		_time_ctrl_row, "TimePassingButton", "Time Passing: ON", _on_time_passing_pressed
	)
	_time_passing_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	for spec in TIME_SCALES:
		var sv := float(spec["scale"])
		var sbtn := _add_btn(
			_time_ctrl_row, str(spec["name"]), str(spec["label"]),
			func() -> void: _on_time_scale_pressed(sv)
		)
		sbtn.custom_minimum_size = Vector2(58, 32)
		_speed_buttons[sv] = sbtn
	_presets_row = _make_hbox(parent, "TimePresetsRow")
	for preset in TIME_PRESETS:
		var hrs := float(preset["hours"])
		var pbtn := _add_btn(
			_presets_row, str(preset["name"]), str(preset["label"]),
			func() -> void: _on_time_preset_pressed(hrs)
		)
		pbtn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		_preset_buttons.append(pbtn)
	parent.add_child(_make_section_label("CAMERA & PER-CAMERA HUD"))
	var fov_row := _make_hbox(parent, "", 10)
	_fov_value_label = Label.new()
	_fov_value_label.name = "ExternalFovValueLabel"
	_fov_value_label.text = "External FOV: 72°"
	_fov_value_label.custom_minimum_size = Vector2(150, 0)
	_fov_value_label.add_theme_font_size_override("font_size", 13)
	_fov_value_label.add_theme_color_override("font_color", Color(0.90, 0.94, 0.98))
	fov_row.add_child(_fov_value_label)
	_fov_slider = HSlider.new()
	_fov_slider.name = "ExternalFovSlider"
	_fov_slider.min_value = 55.0
	_fov_slider.max_value = 95.0
	_fov_slider.step = 1.0
	_fov_slider.value = external_fov_deg
	_fov_slider.focus_mode = Control.FOCUS_ALL
	_fov_slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_fov_slider.value_changed.connect(_on_fov_slider_changed)
	fov_row.add_child(_fov_slider)
	_follow_altimeter_button = _add_btn(
		parent, "FollowCamAltimeterButton", "Follow-Cam Altimeter: ON", _on_follow_altimeter_pressed
	)
	parent.add_child(_make_section_label("GRAPHICS QUALITY"))
	var quality_row := _make_hbox(parent, "GraphicsQualityRow")
	for qspec in GRAPHICS_QUALITIES:
		var qname := str(qspec["label"])
		var qbtn := _add_btn(
			quality_row, str(qspec["name"]), qname,
			func() -> void: _on_graphics_quality_pressed(qname)
		)
		qbtn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		_quality_buttons[qname] = qbtn
	_season_section_label = _make_section_label("SEASON")
	parent.add_child(_season_section_label)
	_season_row = _make_hbox(parent, "SeasonRow")
	for sspec in SEASONS:
		var sid := str(sspec["id"])
		var sbtn := _add_btn(
			_season_row, str(sspec["name"]), str(sspec["label"]),
			func() -> void: _on_season_pressed(sid)
		)
		sbtn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		_season_buttons[sid] = sbtn
	parent.add_child(_make_section_label("CONTROLLER"))
	_controller_settings_button = _add_btn(
		parent, "ControllerSettingsButton", "Controller Settings & Remap...",
		_open_controller_settings
	)


func _make_hbox(parent: Control, row_name: String, sep: int = 6) -> HBoxContainer:
	var row := HBoxContainer.new()
	if not row_name.is_empty():
		row.name = row_name
	row.add_theme_constant_override("separation", sep)
	parent.add_child(row)
	return row


func _build_bindings_footer(parent: VBoxContainer) -> void:
	_bindings_label = Label.new()
	_bindings_label.name = "BindingsLabel"
	_bindings_label.add_theme_font_size_override("font_size", 12)
	_bindings_label.add_theme_color_override("font_color", Color(0.74, 0.79, 0.86))
	_bindings_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_bindings_label.text = ControllerSettings.format_pause_bindings_footer()
	parent.add_child(_bindings_label)


func is_controller_settings_open() -> bool:
	return _controller_panel != null and _controller_panel.visible


func get_controller_panel() -> ControllerSettingsPanel:
	return _controller_panel


func get_hq_operations_button() -> Button:
	return _hq_operations_button


func _open_controller_settings() -> void:
	if _controller_panel == null:
		return
	_controller_panel.settings_path = controller_settings_path
	_show_controller_settings(true)
	_controller_panel.open_panel()


func _close_controller_settings() -> void:
	if _controller_panel != null:
		_controller_panel.close_panel()
	_show_controller_settings(false)
	_refresh_controller_bindings_ui()
	if _controller_settings_button != null and _controller_settings_button.is_inside_tree():
		_controller_settings_button.grab_focus()


func _show_controller_settings(show_ctrl: bool) -> void:
	if _scroll != null:
		_scroll.visible = not show_ctrl
	if _main_content != null:
		_main_content.visible = not show_ctrl
	if _controller_panel != null:
		_controller_panel.visible = show_ctrl


func _refresh_controller_bindings_ui() -> void:
	if _controller_panel != null:
		_controller_panel.refresh_bindings_ui()
	if _bindings_label != null:
		_bindings_label.text = ControllerSettings.format_pause_bindings_footer()


func _on_controller_panel_mappings_changed() -> void:
	_refresh_controller_bindings_ui()
	controller_mappings_changed.emit()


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
