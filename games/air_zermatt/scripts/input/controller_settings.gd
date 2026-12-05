class_name ControllerSettings
extends RefCounted
## Persistent controller input remapping manager (buttons, triggers, and sticks)
## that preserves keyboard/mouse bindings and works with any mapped or unmapped gamepad.

const SETTINGS_PATH := "user://controller_settings.cfg"
const SECTION_BINDINGS := "bindings"

const ACTIONS := [
	{"action": "cyclic_forward", "label": "Cyclic Forward (Pitch Down)", "category": "Flight"},
	{"action": "cyclic_back", "label": "Cyclic Back (Pitch Up)", "category": "Flight"},
	{"action": "cyclic_left", "label": "Cyclic Left (Roll Left)", "category": "Flight"},
	{"action": "cyclic_right", "label": "Cyclic Right (Roll Right)", "category": "Flight"},
	{"action": "collective_up", "label": "Collective Up (Climb)", "category": "Flight"},
	{"action": "collective_down", "label": "Collective Down (Descend)", "category": "Flight"},
	{"action": "yaw_left", "label": "Yaw Left (Rotate Left)", "category": "Flight"},
	{"action": "yaw_right", "label": "Yaw Right (Rotate Right)", "category": "Flight"},
	{
		"action": "cam_cycle",
		"label": "Change Camera Perspective",
		"category": "Camera & Menu",
	},
	{"action": "pause", "label": "Open / Close Pause Menu", "category": "Camera & Menu"},
	{
		"action": "kneeboard_hold",
		"label": "Kneeboard / Dispatch (Hold)",
		"category": "Camera & Menu",
	},
	{"action": "cam_look_left", "label": "Camera Look Left", "category": "Camera & Menu"},
	{"action": "cam_look_right", "label": "Camera Look Right", "category": "Camera & Menu"},
	{"action": "cam_look_up", "label": "Camera Look Up", "category": "Camera & Menu"},
	{"action": "cam_look_down", "label": "Camera Look Down", "category": "Camera & Menu"},
	{"action": "cam_recenter", "label": "Camera Recenter", "category": "Camera & Menu"},
	{
		"action": "hook_action",
		"label": "Hook / Unhook / Board",
		"category": "Winch & Systems",
	},
	{
		"action": "jettison_action",
		"label": "Emergency Jettison (Hold)",
		"category": "Winch & Systems",
	},
	{"action": "winch_up", "label": "Winch Reel In", "category": "Winch & Systems"},
	{"action": "winch_down", "label": "Winch Reel Out", "category": "Winch & Systems"},
	{
		"action": "sas_toggle",
		"label": "Toggle SAS (Assisted / Pro)",
		"category": "Winch & Systems",
	},
	{"action": "reset_heli", "label": "Reset to Helipad", "category": "Winch & Systems"},
]

static var _defaults_captured: bool = false
static var _default_joy_events: Dictionary = {}
static var _custom_overrides: Dictionary = {}


static func ensure_ui_joypad_navigation() -> void:
	for action_name in ["ui_tab_prev", "ui_tab_next", "gtn_range_cycle"]:
		if not InputMap.has_action(action_name):
			InputMap.add_action(action_name, 0.2)

	var ui_buttons := {
		"ui_accept": JOY_BUTTON_A,
		"ui_cancel": JOY_BUTTON_B,
		"ui_up": JOY_BUTTON_DPAD_UP,
		"ui_down": JOY_BUTTON_DPAD_DOWN,
		"ui_left": JOY_BUTTON_DPAD_LEFT,
		"ui_right": JOY_BUTTON_DPAD_RIGHT,
		"ui_tab_prev": JOY_BUTTON_LEFT_SHOULDER,
		"ui_tab_next": JOY_BUTTON_RIGHT_SHOULDER,
		"gtn_range_cycle": JOY_BUTTON_LEFT_STICK,
	}
	for action_name in ui_buttons.keys():
		_ensure_joy_button_event(str(action_name), int(ui_buttons[action_name]))

	var ui_axes := {
		"ui_up": [JOY_AXIS_LEFT_Y, -1.0],
		"ui_down": [JOY_AXIS_LEFT_Y, 1.0],
		"ui_left": [JOY_AXIS_LEFT_X, -1.0],
		"ui_right": [JOY_AXIS_LEFT_X, 1.0],
	}
	for action_name in ui_axes.keys():
		var spec: Array = ui_axes[action_name]
		_ensure_joy_axis_event(str(action_name), int(spec[0]), float(spec[1]))


static func _ensure_joy_button_event(action_name: String, target_btn: int) -> void:
	if not InputMap.has_action(action_name):
		return
	for ev in InputMap.action_get_events(action_name):
		if (
			ev is InputEventJoypadButton
			and int((ev as InputEventJoypadButton).button_index) == target_btn
		):
			return
	var jb := InputEventJoypadButton.new()
	jb.device = -1
	jb.button_index = target_btn as JoyButton
	InputMap.action_add_event(action_name, jb)


static func _ensure_joy_axis_event(
	action_name: String,
	target_axis: int,
	target_val: float,
) -> void:
	if not InputMap.has_action(action_name):
		return
	for ev in InputMap.action_get_events(action_name):
		if ev is InputEventJoypadMotion:
			var jm := ev as InputEventJoypadMotion
			if (
				int(jm.axis) == target_axis
				and (jm.axis_value >= 0.0) == (target_val >= 0.0)
			):
				return
	var axis_ev := InputEventJoypadMotion.new()
	axis_ev.device = -1
	axis_ev.axis = target_axis as JoyAxis
	axis_ev.axis_value = 1.0 if target_val >= 0.0 else -1.0
	InputMap.action_add_event(action_name, axis_ev)


static func ensure_defaults_captured() -> void:
	ensure_ui_joypad_navigation()
	if _defaults_captured:
		return
	_default_joy_events.clear()
	for spec in ACTIONS:
		var action_name := str(spec["action"])
		var joy_evs: Array[InputEvent] = []
		if InputMap.has_action(action_name):
			for ev in InputMap.action_get_events(action_name):
				if is_joypad_event(ev):
					joy_evs.append(ev.duplicate())
		_default_joy_events[action_name] = joy_evs
	_defaults_captured = true


static func is_joypad_event(ev: InputEvent) -> bool:
	return ev is InputEventJoypadButton or ev is InputEventJoypadMotion


static func get_action_specs() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for spec in ACTIONS:
		out.append(spec)
	return out


static func get_action_label(action_name: String) -> String:
	for spec in ACTIONS:
		if str(spec["action"]) == action_name:
			return str(spec["label"])
	return action_name


static func has_custom_mapping(action_name: String) -> bool:
	return _custom_overrides.has(action_name)


static func get_action_joypad_events(action_name: String) -> Array[InputEvent]:
	var out: Array[InputEvent] = []
	if not InputMap.has_action(action_name):
		return out
	for ev in InputMap.action_get_events(action_name):
		if is_joypad_event(ev):
			out.append(ev)
	return out


static func get_primary_joypad_event(action_name: String) -> InputEvent:
	var evs := get_action_joypad_events(action_name)
	return evs[0] if not evs.is_empty() else null


static func set_action_joypad_event(
	action_name: String,
	event: InputEvent,
	clear_conflicts: bool = true,
	rest_value: float = 0.0,
) -> Array[String]:
	ensure_defaults_captured()
	var cleared_conflicts: Array[String] = []
	if not InputMap.has_action(action_name) or not is_joypad_event(event):
		return cleared_conflicts

	var normalized := _normalize_joypad_event(event)
	if normalized == null:
		return cleared_conflicts

	var clean_rest := 0.0
	if normalized is InputEventJoypadMotion and not is_zero_approx(rest_value):
		clean_rest = -1.0 if rest_value < 0.0 else 1.0

	_replace_joypad_events_in_input_map(action_name, [normalized])
	_custom_overrides[action_name] = _serialize_event(normalized, clean_rest)

	if clear_conflicts:
		for spec in ACTIONS:
			var other_action := str(spec["action"])
			if other_action == action_name or not InputMap.has_action(other_action):
				continue
			var kept: Array[InputEvent] = []
			var removed := false
			for existing in InputMap.action_get_events(other_action):
				if is_joypad_event(existing) and events_match(existing, normalized):
					removed = true
				elif is_joypad_event(existing):
					kept.append(existing)
			if removed:
				_replace_joypad_events_in_input_map(other_action, kept)
				if kept.is_empty():
					_custom_overrides[other_action] = {"type": "none"}
				else:
					_custom_overrides[other_action] = _serialize_event(kept[0])
				cleared_conflicts.append(other_action)

	return cleared_conflicts


static func clear_action_joypad_events(action_name: String) -> void:
	ensure_defaults_captured()
	if not InputMap.has_action(action_name):
		return
	_replace_joypad_events_in_input_map(action_name, [])
	_custom_overrides[action_name] = {"type": "none"}


static func _restore_defaults_in_memory() -> void:
	ensure_defaults_captured()
	_custom_overrides.clear()
	for spec in ACTIONS:
		var action_name := str(spec["action"])
		if not InputMap.has_action(action_name):
			continue
		var def_list: Array = _default_joy_events.get(action_name, [])
		var restored: Array[InputEvent] = []
		for ev in def_list:
			if ev is InputEvent:
				restored.append((ev as InputEvent).duplicate())
		_replace_joypad_events_in_input_map(action_name, restored)


static func reset_to_defaults(settings_path: String = "") -> void:
	_restore_defaults_in_memory()

	var path := SETTINGS_PATH if settings_path.is_empty() else settings_path
	if settings_path.is_empty() and _is_running_under_gut():
		return
	if FileAccess.file_exists(path):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(path))


static func save_to_file(settings_path: String = "") -> Error:
	ensure_defaults_captured()
	if settings_path.is_empty() and _is_running_under_gut():
		return OK
	var path := SETTINGS_PATH if settings_path.is_empty() else settings_path
	var cfg := ConfigFile.new()
	for action_name in _custom_overrides.keys():
		cfg.set_value(SECTION_BINDINGS, str(action_name), _custom_overrides[action_name])
	return cfg.save(path)


static func load_from_file(settings_path: String = "") -> bool:
	ensure_defaults_captured()
	var path := SETTINGS_PATH if settings_path.is_empty() else settings_path
	if not FileAccess.file_exists(path):
		return false
	var cfg := ConfigFile.new()
	if cfg.load(path) != OK:
		return false
	_restore_defaults_in_memory()
	if not cfg.has_section(SECTION_BINDINGS):
		return true

	for key in cfg.get_section_keys(SECTION_BINDINGS):
		var action_name := str(key)
		if not InputMap.has_action(action_name):
			continue
		var entry: Variant = cfg.get_value(SECTION_BINDINGS, action_name)
		if not (entry is Dictionary):
			continue
		var dict := entry as Dictionary
		var kind := str(dict.get("type", ""))
		if kind == "none":
			_replace_joypad_events_in_input_map(action_name, [])
			_custom_overrides[action_name] = {"type": "none"}
		else:
			var ev := _deserialize_event(dict)
			if ev != null:
				var rest_val := float(dict.get("rest_value", 0.0))
				_replace_joypad_events_in_input_map(action_name, [ev])
				_custom_overrides[action_name] = _serialize_event(ev, rest_val)
	return true


static func apply_saved_mappings(settings_path: String = "") -> void:
	ensure_defaults_captured()
	if settings_path.is_empty() and _is_running_under_gut():
		return
	load_from_file(settings_path)


static func events_match(a: InputEvent, b: InputEvent) -> bool:
	if a is InputEventJoypadButton and b is InputEventJoypadButton:
		return (a as InputEventJoypadButton).button_index == (b as InputEventJoypadButton).button_index
	if a is InputEventJoypadMotion and b is InputEventJoypadMotion:
		var ma := a as InputEventJoypadMotion
		var mb := b as InputEventJoypadMotion
		return ma.axis == mb.axis and (ma.axis_value >= 0.0) == (mb.axis_value >= 0.0)
	return false


static func get_action_rest_value(action_name: String) -> float:
	if not _custom_overrides.has(action_name):
		return 0.0
	var entry: Variant = _custom_overrides[action_name]
	if entry is Dictionary:
		return float((entry as Dictionary).get("rest_value", 0.0))
	return 0.0


static func compute_full_range_trigger_strength(
	raw: float,
	rest_val: float,
	target_sign: float,
) -> float:
	if is_zero_approx(rest_val) or is_equal_approx(target_sign, rest_val):
		return clampf(raw * target_sign, 0.0, 1.0)
	var norm := clampf((raw - rest_val) / (target_sign - rest_val), 0.0, 1.0)
	if norm < 0.06:
		return 0.0
	return (norm - 0.06) / 0.94


static func get_action_analog_strength(action_name: String) -> float:
	var best := Input.get_action_strength(action_name)
	var rest_val := get_action_rest_value(action_name)
	if is_zero_approx(rest_val):
		return best
	var ev := get_primary_joypad_event(action_name)
	if not (ev is InputEventJoypadMotion):
		return best
	var jm := ev as InputEventJoypadMotion
	var ax := int(jm.axis)
	var target_sign := 1.0 if jm.axis_value >= 0.0 else -1.0
	for dev in Input.get_connected_joypads():
		if SteamControllerMapper.is_ignored_device(dev):
			continue
		if not SteamControllerMapper.has_observed_axis_rest(dev, ax, rest_val):
			continue
		var raw := Input.get_joy_axis(dev, ax as JoyAxis)
		var strength := compute_full_range_trigger_strength(raw, rest_val, target_sign)
		best = maxf(best, strength)
	return best


static func get_axis_value(negative_action: String, positive_action: String) -> float:
	var pos := get_action_analog_strength(positive_action)
	var neg := get_action_analog_strength(negative_action)
	return clampf(pos - neg, -1.0, 1.0)


static func format_action_binding(action_name: String) -> String:
	var ev := get_primary_joypad_event(action_name)
	if ev == null:
		return "[Unbound]"
	var txt := format_joypad_event(ev)
	if ev is InputEventJoypadMotion and not is_zero_approx(get_action_rest_value(action_name)):
		txt += " [Trigger]"
	return txt


static func format_action_short(action_name: String) -> String:
	var ev := get_primary_joypad_event(action_name)
	if ev == null:
		return "-"
	return format_joypad_event_short(ev)


static func format_joypad_event(ev: InputEvent) -> String:
	if ev is InputEventJoypadButton:
		var idx := int((ev as InputEventJoypadButton).button_index)
		return "%s (Btn %d)" % [_friendly_button_name(idx), idx]
	if ev is InputEventJoypadMotion:
		var jm := ev as InputEventJoypadMotion
		var ax := int(jm.axis)
		var pos := jm.axis_value >= 0.0
		var sign_txt := "+" if pos else "-"
		return "%s (Axis %d %s)" % [_friendly_axis_name(ax, pos), ax, sign_txt]
	return "Unknown"


static func format_joypad_event_short(ev: InputEvent) -> String:
	if ev is InputEventJoypadButton:
		var idx := int((ev as InputEventJoypadButton).button_index)
		return _short_button_name(idx)
	if ev is InputEventJoypadMotion:
		var jm := ev as InputEventJoypadMotion
		var ax := int(jm.axis)
		var pos := jm.axis_value >= 0.0
		return _short_axis_name(ax, pos)
	return "?"


static func _format_cyclic_short() -> String:
	var fwd := get_primary_joypad_event("cyclic_forward")
	var back := get_primary_joypad_event("cyclic_back")
	var left := get_primary_joypad_event("cyclic_left")
	var right := get_primary_joypad_event("cyclic_right")
	if (
		fwd is InputEventJoypadMotion
		and back is InputEventJoypadMotion
		and left is InputEventJoypadMotion
		and right is InputEventJoypadMotion
		and (fwd as InputEventJoypadMotion).axis == JOY_AXIS_LEFT_Y
		and (back as InputEventJoypadMotion).axis == JOY_AXIS_LEFT_Y
		and (left as InputEventJoypadMotion).axis == JOY_AXIS_LEFT_X
		and (right as InputEventJoypadMotion).axis == JOY_AXIS_LEFT_X
	):
		return "L-Stick"
	return "%s/%s/%s/%s" % [
		format_action_short("cyclic_forward"),
		format_action_short("cyclic_back"),
		format_action_short("cyclic_left"),
		format_action_short("cyclic_right"),
	]


static func _format_cam_look_short() -> String:
	var up := get_primary_joypad_event("cam_look_up")
	var dn := get_primary_joypad_event("cam_look_down")
	var left := get_primary_joypad_event("cam_look_left")
	var right := get_primary_joypad_event("cam_look_right")
	if (
		up is InputEventJoypadMotion
		and dn is InputEventJoypadMotion
		and left is InputEventJoypadMotion
		and right is InputEventJoypadMotion
		and (up as InputEventJoypadMotion).axis == JOY_AXIS_RIGHT_Y
		and (dn as InputEventJoypadMotion).axis == JOY_AXIS_RIGHT_Y
		and (left as InputEventJoypadMotion).axis == JOY_AXIS_RIGHT_X
		and (right as InputEventJoypadMotion).axis == JOY_AXIS_RIGHT_X
	):
		return "R-Stick"
	return "%s/%s/%s/%s" % [
		format_action_short("cam_look_up"),
		format_action_short("cam_look_down"),
		format_action_short("cam_look_left"),
		format_action_short("cam_look_right"),
	]


static func format_pause_bindings_footer() -> String:
	var cyc := _format_cyclic_short()
	var rstick := _format_cam_look_short()
	var col_up := format_action_short("collective_up")
	var col_dn := format_action_short("collective_down")
	var yaw_l := format_action_short("yaw_left")
	var yaw_r := format_action_short("yaw_right")
	var cam := format_action_short("cam_cycle")
	var rec := format_action_short("cam_recenter")
	var hook := format_action_short("hook_action")
	var jet := format_action_short("jettison_action")
	var wu := format_action_short("winch_up")
	var wd := format_action_short("winch_down")
	var sas := format_action_short("sas_toggle")
	var rst := format_action_short("reset_heli")
	var kb := format_action_short("kneeboard_hold")
	var pau := format_action_short("pause")
	return (
		"KEYBOARD & MOUSE: W/S/A/D or Arrows Cyclic | Shift/Ctrl Climb/Descend "
		+ "(Release = Auto-Hover) | Q/E Yaw | Mouse Orbit | Alt+Click Cockpit Switch\n"
		+ "Wheel Winch | Space Hook | X (1s) Jettison | 1-4 Dispatch | C Cam | Z SAS | "
		+ "L Lights | ,/. Time | T Speed | R Reset | Tab/M Kneeboard | F2 World | Esc Pause\n"
		+ "CONTROLLER: %s Cyclic | %s/%s Climb/Descend | %s/%s Yaw | " % [
			cyc, col_up, col_dn, yaw_l, yaw_r
		]
		+ "%s Orbit (%s Recenter) | %s/%s Winch | %s Hook | %s Jettison | " % [
			rstick, rec, wu, wd, hook, jet
		]
		+ "%s Cam | %s SAS | %s Reset | %s Kneeboard | %s Pause" % [cam, sas, rst, kb, pau]
	)


static func format_kneeboard_controls_text() -> String:
	var cyc := _format_cyclic_short()
	var rstick := _format_cam_look_short()
	var col_up := format_action_short("collective_up")
	var col_dn := format_action_short("collective_down")
	var yaw_l := format_action_short("yaw_left")
	var yaw_r := format_action_short("yaw_right")
	var cam := format_action_short("cam_cycle")
	var hook := format_action_short("hook_action")
	var wu := format_action_short("winch_up")
	var wd := format_action_short("winch_down")
	var sas := format_action_short("sas_toggle")
	var rst := format_action_short("reset_heli")
	var kb := format_action_short("kneeboard_hold")
	var pau := format_action_short("pause")
	return (
		"CONTROLS: W/S/A/D or %s Cyclic | " % cyc
		+ "Shift/Ctrl or %s/%s Climb/Descend, release = Auto-Hover | Esc/%s Pause\n" % [
			col_up, col_dn, pau
		]
		+ "Q/E or %s/%s Yaw | %s/Mouse Cam | Wheel/%s/%s Winch | " % [
			yaw_l, yaw_r, rstick, wu, wd
		]
		+ "Space/%s Hook | X (1s) Jettison | 1-4 Jobs | C/%s Cam | Z/%s SAS | R/%s Reset | Tab/%s"
		% [hook, cam, sas, rst, kb]
	)


static func _replace_joypad_events_in_input_map(
	action_name: String,
	new_joy_events: Array[InputEvent],
) -> void:
	var non_joy: Array[InputEvent] = []
	for existing in InputMap.action_get_events(action_name):
		if not is_joypad_event(existing):
			non_joy.append(existing)
	InputMap.action_erase_events(action_name)
	for ev in non_joy:
		InputMap.action_add_event(action_name, ev)
	for jev in new_joy_events:
		InputMap.action_add_event(action_name, jev)


static func _normalize_joypad_event(ev: InputEvent) -> InputEvent:
	if ev is InputEventJoypadButton:
		var jb := InputEventJoypadButton.new()
		jb.device = -1
		jb.button_index = (ev as InputEventJoypadButton).button_index
		return jb
	if ev is InputEventJoypadMotion:
		var jm := InputEventJoypadMotion.new()
		jm.device = -1
		jm.axis = (ev as InputEventJoypadMotion).axis
		jm.axis_value = 1.0 if (ev as InputEventJoypadMotion).axis_value >= 0.0 else -1.0
		return jm
	return null


static func _serialize_event(ev: InputEvent, rest_value: float = 0.0) -> Dictionary:
	if ev is InputEventJoypadButton:
		return {
			"type": "button",
			"button_index": int((ev as InputEventJoypadButton).button_index),
		}
	if ev is InputEventJoypadMotion:
		var jm := ev as InputEventJoypadMotion
		var out := {
			"type": "axis",
			"axis": int(jm.axis),
			"axis_value": 1.0 if jm.axis_value >= 0.0 else -1.0,
		}
		if not is_zero_approx(rest_value):
			out["rest_value"] = -1.0 if rest_value < 0.0 else 1.0
		return out
	return {"type": "none"}


static func _deserialize_event(dict: Dictionary) -> InputEvent:
	var kind := str(dict.get("type", ""))
	if kind == "button":
		var jb := InputEventJoypadButton.new()
		jb.device = -1
		jb.button_index = int(dict.get("button_index", 0)) as JoyButton
		return jb
	if kind == "axis":
		var jm := InputEventJoypadMotion.new()
		jm.device = -1
		jm.axis = int(dict.get("axis", 0)) as JoyAxis
		var val := float(dict.get("axis_value", 1.0))
		jm.axis_value = 1.0 if val >= 0.0 else -1.0
		return jm
	return null


static func _friendly_button_name(idx: int) -> String:
	match idx:
		JOY_BUTTON_A:
			return "A / Cross"
		JOY_BUTTON_B:
			return "B / Circle"
		JOY_BUTTON_X:
			return "X / Square"
		JOY_BUTTON_Y:
			return "Y / Triangle"
		JOY_BUTTON_BACK:
			return "Select / Back"
		JOY_BUTTON_GUIDE:
			return "Guide / Home"
		JOY_BUTTON_START:
			return "Start / Pause"
		JOY_BUTTON_LEFT_STICK:
			return "L3 / Left Stick Click"
		JOY_BUTTON_RIGHT_STICK:
			return "R3 / Right Stick Click"
		JOY_BUTTON_LEFT_SHOULDER:
			return "L1 / LB"
		JOY_BUTTON_RIGHT_SHOULDER:
			return "R1 / RB"
		JOY_BUTTON_DPAD_UP:
			return "D-Pad Up"
		JOY_BUTTON_DPAD_DOWN:
			return "D-Pad Down"
		JOY_BUTTON_DPAD_LEFT:
			return "D-Pad Left"
		JOY_BUTTON_DPAD_RIGHT:
			return "D-Pad Right"
		JOY_BUTTON_MISC1:
			return "Misc"
		JOY_BUTTON_PADDLE1:
			return "Paddle 1"
		JOY_BUTTON_PADDLE2:
			return "Paddle 2"
		JOY_BUTTON_PADDLE3:
			return "Paddle 3"
		JOY_BUTTON_PADDLE4:
			return "Paddle 4"
	return "Raw Button"


static func _short_button_name(idx: int) -> String:
	match idx:
		JOY_BUTTON_A:
			return "A"
		JOY_BUTTON_B:
			return "B"
		JOY_BUTTON_X:
			return "X"
		JOY_BUTTON_Y:
			return "Y"
		JOY_BUTTON_BACK:
			return "Select"
		JOY_BUTTON_GUIDE:
			return "Guide"
		JOY_BUTTON_START:
			return "Start"
		JOY_BUTTON_LEFT_STICK:
			return "L3"
		JOY_BUTTON_RIGHT_STICK:
			return "R3"
		JOY_BUTTON_LEFT_SHOULDER:
			return "L1/LB"
		JOY_BUTTON_RIGHT_SHOULDER:
			return "R1/RB"
		JOY_BUTTON_DPAD_UP:
			return "D-Up"
		JOY_BUTTON_DPAD_DOWN:
			return "D-Dn"
		JOY_BUTTON_DPAD_LEFT:
			return "D-Left"
		JOY_BUTTON_DPAD_RIGHT:
			return "D-Right"
		JOY_BUTTON_MISC1:
			return "Misc"
		JOY_BUTTON_PADDLE1:
			return "P1"
		JOY_BUTTON_PADDLE2:
			return "P2"
		JOY_BUTTON_PADDLE3:
			return "P3"
		JOY_BUTTON_PADDLE4:
			return "P4"
	return "B%d" % idx


static func _friendly_axis_name(ax: int, positive: bool) -> String:
	match ax:
		JOY_AXIS_LEFT_X:
			return "L-Stick Right" if positive else "L-Stick Left"
		JOY_AXIS_LEFT_Y:
			return "L-Stick Down" if positive else "L-Stick Up"
		JOY_AXIS_RIGHT_X:
			return "R-Stick Right" if positive else "R-Stick Left"
		JOY_AXIS_RIGHT_Y:
			return "R-Stick Down" if positive else "R-Stick Up"
		JOY_AXIS_TRIGGER_LEFT:
			return "L2 / LT" if positive else "L2 / LT (-)"
		JOY_AXIS_TRIGGER_RIGHT:
			return "R2 / RT" if positive else "R2 / RT (-)"
	return "Raw Axis %s" % ("+" if positive else "-")


static func _short_axis_name(ax: int, positive: bool) -> String:
	match ax:
		JOY_AXIS_LEFT_X:
			return "LS-R" if positive else "LS-L"
		JOY_AXIS_LEFT_Y:
			return "LS-D" if positive else "LS-U"
		JOY_AXIS_RIGHT_X:
			return "RS-R" if positive else "RS-L"
		JOY_AXIS_RIGHT_Y:
			return "RS-D" if positive else "RS-U"
		JOY_AXIS_TRIGGER_LEFT:
			return "L2/LT"
		JOY_AXIS_TRIGGER_RIGHT:
			return "R2/RT"
	return "A%d%s" % [ax, "+" if positive else "-"]


static func _is_running_under_gut() -> bool:
	var main_loop := Engine.get_main_loop()
	if main_loop is SceneTree:
		var tree := main_loop as SceneTree
		if tree.root != null and tree.root.get_node_or_null("GutRunner") != null:
			return true
	for arg in OS.get_cmdline_args():
		if "gut" in arg.to_lower():
			return true
	return false
