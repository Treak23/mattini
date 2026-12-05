class_name SteamControllerMapper
extends Node
## Wireless Steam Controller (28de:1304) SDL mapping, autoload & Linux lizard-mode detector.

signal lizard_mode_hint_changed(needs_hint: bool, hint_text: String)

const STEAM_CONTROLLER_GUID_PRIMARY := "030095bade2800000413000011010000"
const STEAM_CONTROLLER_GUID_ALT := "03000000de2800000413000011010000"
const STEAM_DECK_LAYOUT := (
	"a:b3,b:b4,x:b5,y:b6,leftshoulder:b7,rightshoulder:b8,"
	+ "back:b11,start:b12,guide:b13,leftstick:b14,rightstick:b15,"
	+ "dpup:b16,dpdown:b17,dpleft:b18,dpright:b19,misc1:b2,"
	+ "paddle1:b21,paddle2:b20,paddle3:b23,paddle4:b22,"
	+ "leftx:a0,lefty:a1,rightx:a2,righty:a3,"
	+ "righttrigger:a8,lefttrigger:a9,platform:Linux,"
)
const HID_STEAM_LIZARD_MODE_PATH := "/sys/module/hid_steam/parameters/lizard_mode"
const LIZARD_MODE_HINT_TEXT := (
	"Steam Controller in Linux Desktop Mode: Hold Menu (≡) for 2 s until it buzzes "
	+ "to switch to Gamepad Mode!"
)

static var _installed: bool = false
static var _mapped_guids: Dictionary = {}
static var _instance: SteamControllerMapper = null
static var _has_received_joypad_input: bool = false
static var _last_lizard_hint_active: bool = false
static var _lizard_mode_path_override: String = ""
static var _test_lizard_mode_value: Variant = null
static var _test_steam_connected: Variant = null
static var _last_active_device_id: int = -1
static var _observed_axis_extremes: Dictionary = {}


func _init() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS


func _enter_tree() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	_instance = self
	install()
	_refresh_lizard_mode_status()


func _exit_tree() -> void:
	if _instance == self:
		_instance = null


func _input(event: InputEvent) -> void:
	process_input_event(event)


static func get_instance() -> SteamControllerMapper:
	return _instance


static func has_received_joypad_input() -> bool:
	return _has_received_joypad_input


static func process_input_event(event: InputEvent) -> void:
	if event is InputEventJoypadButton:
		var jb := event as InputEventJoypadButton
		if not is_ignored_device(jb.device):
			if jb.pressed:
				_last_active_device_id = jb.device
			_mark_joypad_input_received()
	elif event is InputEventJoypadMotion:
		var jm := event as InputEventJoypadMotion
		if not is_ignored_device(jm.device):
			_record_observed_axis(jm.device, int(jm.axis), jm.axis_value)
			if absf(jm.axis_value) > 0.2:
				_last_active_device_id = jm.device
				_mark_joypad_input_received()


static func _record_observed_axis(device_id: int, axis_idx: int, value: float) -> void:
	var key := "%d:%d" % [device_id, axis_idx]
	if not _observed_axis_extremes.has(key):
		_observed_axis_extremes[key] = {"min": value, "max": value}
	else:
		var rec: Dictionary = _observed_axis_extremes[key]
		rec["min"] = minf(float(rec.get("min", value)), value)
		rec["max"] = maxf(float(rec.get("max", value)), value)


static func has_observed_axis_rest(device_id: int, axis_idx: int, rest_value: float) -> bool:
	var key := "%d:%d" % [device_id, axis_idx]
	if not _observed_axis_extremes.has(key):
		return false
	var rec: Dictionary = _observed_axis_extremes[key]
	if rest_value < 0.0:
		return float(rec.get("min", 0.0)) <= -0.25
	if rest_value > 0.0:
		return float(rec.get("max", 0.0)) >= 0.25
	return true


static func read_hid_steam_lizard_mode(path: String = "") -> String:
	if _test_lizard_mode_value != null:
		return str(_test_lizard_mode_value).strip_edges()
	var check_path := path
	if check_path.is_empty():
		check_path = (
			_lizard_mode_path_override
			if not _lizard_mode_path_override.is_empty()
			else HID_STEAM_LIZARD_MODE_PATH
		)
	if OS.get_name() != "Linux" and _lizard_mode_path_override.is_empty() and path.is_empty():
		return ""
	if not FileAccess.file_exists(check_path):
		return ""
	var f := FileAccess.open(check_path, FileAccess.READ)
	if f == null:
		return ""
	# Sysfs parameters report st_size=4096 while returning 2 bytes ("Y\n");
	# reading via get_line() avoids Godot's get_as_text() r != len error.
	return f.get_line().strip_edges()


static func is_steam_controller_connected() -> bool:
	if _test_steam_connected != null:
		return bool(_test_steam_connected)
	for device_id in Input.get_connected_joypads():
		if is_ignored_device(device_id):
			continue
		var jname := Input.get_joy_name(device_id)
		var guid := Input.get_joy_guid(device_id)
		var info := Input.get_joy_info(device_id)
		if is_steam_controller_match(jname, guid, info):
			return true
	return false


static func needs_lizard_mode_switch_hint() -> bool:
	if _has_received_joypad_input:
		return false
	if read_hid_steam_lizard_mode().to_upper() != "Y":
		return false
	return is_steam_controller_connected()


static func get_lizard_mode_hint_text() -> String:
	return LIZARD_MODE_HINT_TEXT if needs_lizard_mode_switch_hint() else ""


static func set_test_lizard_overrides(
	lizard_val: Variant,
	steam_connected: Variant,
	received_input: bool = false,
	path_override: String = "",
) -> void:
	_test_lizard_mode_value = lizard_val
	_test_steam_connected = steam_connected
	_has_received_joypad_input = received_input
	_lizard_mode_path_override = path_override
	_last_lizard_hint_active = false
	_refresh_lizard_mode_status()


static func clear_test_lizard_overrides() -> void:
	_test_lizard_mode_value = null
	_test_steam_connected = null
	_has_received_joypad_input = false
	_lizard_mode_path_override = ""
	_last_active_device_id = -1
	_observed_axis_extremes.clear()
	_last_lizard_hint_active = needs_lizard_mode_switch_hint()


static func _mark_joypad_input_received() -> void:
	if not _has_received_joypad_input:
		_has_received_joypad_input = true
		_refresh_lizard_mode_status()


static func _refresh_lizard_mode_status() -> void:
	var active := needs_lizard_mode_switch_hint()
	if active != _last_lizard_hint_active:
		_last_lizard_hint_active = active
		if _instance != null and is_instance_valid(_instance):
			_instance.lizard_mode_hint_changed.emit(active, get_lizard_mode_hint_text())


static func install() -> void:
	register_known_mappings()
	map_connected_joypads()
	if not Input.joy_connection_changed.is_connected(_on_joy_connection_changed):
		Input.joy_connection_changed.connect(_on_joy_connection_changed)
	ControllerSettings.ensure_ui_joypad_navigation()
	ControllerSettings.apply_saved_mappings()
	_installed = true


static func is_installed() -> bool:
	return _installed


static func should_apply_fallback_joy_mapping(device_already_known: bool) -> bool:
	return not device_already_known


static func register_known_mappings() -> void:
	for guid in [STEAM_CONTROLLER_GUID_PRIMARY, STEAM_CONTROLLER_GUID_ALT]:
		_mapped_guids[guid] = true


static func map_connected_joypads() -> void:
	for device_id in Input.get_connected_joypads():
		_maybe_map_device(device_id)


static func is_ignored_device(device_id: int) -> bool:
	return is_ignored_device_name(Input.get_joy_name(device_id))


static func is_ignored_device_name(device_name: String) -> bool:
	var lower := device_name.to_lower()
	return (
		"motion sensors" in lower
		or "led controller" in lower
		or "keyboard" in lower
		or "gaming speaker" in lower
		or "speaker" in lower
	)


static func is_steam_controller_match(
	device_name: String,
	guid: String,
	joy_info: Dictionary = {},
) -> bool:
	if is_ignored_device_name(device_name):
		return false
	var lower_name := device_name.to_lower()
	var lower_guid := guid.to_lower()
	if "steam controller" in lower_name or "28de" in lower_name:
		return true
	if "28de" in lower_guid or "de28" in lower_guid:
		return true
	var vendor_val: Variant = joy_info.get("vendor_id", "")
	var vendor_str := str(vendor_val).to_lower()
	return vendor_str == "28de" or vendor_str == "0x28de" or vendor_str == "10462"


static func get_registered_guids() -> Array[String]:
	var out: Array[String] = []
	for key in _mapped_guids.keys():
		out.append(str(key))
	return out


static func get_active_diagnostic_summary() -> Dictionary:
	var ids := Input.get_connected_joypads()
	var active_ids: Array[int] = []
	var ignored_names: Array[String] = []
	var preferred_id := -1

	for device_id in ids:
		var jname := Input.get_joy_name(device_id)
		if is_ignored_device_name(jname):
			ignored_names.append(jname if not jname.is_empty() else ("Device %d" % device_id))
			continue
		active_ids.append(device_id)
		var guid := Input.get_joy_guid(device_id)
		var info := Input.get_joy_info(device_id)
		if preferred_id == -1 or is_steam_controller_match(jname, guid, info):
			if is_steam_controller_match(jname, guid, info) or preferred_id == -1:
				preferred_id = device_id

	if _last_active_device_id != -1 and active_ids.has(_last_active_device_id):
		preferred_id = _last_active_device_id

	if preferred_id == -1:
		var none_text := "No active controller detected (Keyboard + Mouse active)"
		if not ignored_names.is_empty():
			none_text += " | Filtered: %s" % ", ".join(ignored_names)
		return {
			"connected_count": 0,
			"device_id": -1,
			"device_name": "None",
			"guid": "",
			"mapped": false,
			"is_steam_controller": false,
			"ignored_devices": ignored_names,
			"left_stick": Vector2.ZERO,
			"right_stick": Vector2.ZERO,
			"left_trigger": 0.0,
			"right_trigger": 0.0,
			"pressed_buttons": [],
			"summary_text": none_text,
		}

	var dev_name := Input.get_joy_name(preferred_id)
	if dev_name.is_empty():
		dev_name = "Gamepad %d" % preferred_id
	var dev_guid := Input.get_joy_guid(preferred_id)
	var dev_info := Input.get_joy_info(preferred_id)
	var is_steam := is_steam_controller_match(dev_name, dev_guid, dev_info)
	var is_mapped := Input.is_joy_known(preferred_id) or _mapped_guids.has(dev_guid)

	var left_stick := Vector2(
		Input.get_joy_axis(preferred_id, JOY_AXIS_LEFT_X),
		Input.get_joy_axis(preferred_id, JOY_AXIS_LEFT_Y),
	)
	var right_stick := Vector2(
		Input.get_joy_axis(preferred_id, JOY_AXIS_RIGHT_X),
		Input.get_joy_axis(preferred_id, JOY_AXIS_RIGHT_Y),
	)
	var left_trig := Input.get_joy_axis(preferred_id, JOY_AXIS_TRIGGER_LEFT)
	var right_trig := Input.get_joy_axis(preferred_id, JOY_AXIS_TRIGGER_RIGHT)
	var extra_axes := _collect_extra_active_axes(preferred_id)
	var pressed := _collect_pressed_buttons(preferred_id)

	var btn_summary := "none" if pressed.is_empty() else ", ".join(pressed)
	var map_label := "MAPPED" if is_mapped else "UNMAPPED"
	var extra_ax_txt := "" if extra_axes.is_empty() else (" | ExtraAxes: " + ", ".join(extra_axes))
	var summary := (
		"[%d] %s (%s | GUID:%s) | LS:(%.2f,%.2f) RS:(%.2f,%.2f) LT:%.2f RT:%.2f%s | Btn:%s"
		% [
			preferred_id,
			dev_name,
			map_label,
			dev_guid if not dev_guid.is_empty() else "n/a",
			left_stick.x,
			left_stick.y,
			right_stick.x,
			right_stick.y,
			left_trig,
			right_trig,
			extra_ax_txt,
			btn_summary,
		]
	)
	return {
		"connected_count": active_ids.size(),
		"device_id": preferred_id,
		"device_name": dev_name,
		"guid": dev_guid,
		"mapped": is_mapped,
		"is_steam_controller": is_steam,
		"ignored_devices": ignored_names,
		"left_stick": left_stick,
		"right_stick": right_stick,
		"left_trigger": left_trig,
		"right_trigger": right_trig,
		"pressed_buttons": pressed,
		"summary_text": summary,
	}


static func _on_joy_connection_changed(device_id: int, connected: bool) -> void:
	if connected:
		_maybe_map_device(device_id)
	_refresh_lizard_mode_status()


static func _maybe_map_device(device_id: int) -> void:
	var joy_name := Input.get_joy_name(device_id)
	if is_ignored_device_name(joy_name):
		return
	var guid := Input.get_joy_guid(device_id)
	var info := Input.get_joy_info(device_id)
	if is_steam_controller_match(joy_name, guid, info) and not guid.is_empty():
		_mapped_guids[guid] = true
		if should_apply_fallback_joy_mapping(Input.is_joy_known(device_id)):
			var clean_name := joy_name.replace(",", " ").strip_edges()
			if clean_name.is_empty():
				clean_name = "Wireless Steam Controller"
			_register_guid_mapping(guid, clean_name)


static func _register_guid_mapping(guid: String, device_name: String) -> void:
	if guid.is_empty():
		return
	var mapping := "%s,%s,%s" % [guid, device_name, STEAM_DECK_LAYOUT]
	Input.add_joy_mapping(mapping, true)
	_mapped_guids[guid] = true


static func is_action_unmapped_or_axis(action_name: String, expected_axis: JoyAxis) -> bool:
	if not ControllerSettings.has_custom_mapping(action_name):
		return true
	var ev := ControllerSettings.get_primary_joypad_event(action_name)
	return ev is InputEventJoypadMotion and (ev as InputEventJoypadMotion).axis == expected_axis


static func poll_trigger_fallback(allow_std_triggers: bool = true) -> float:
	for device_id in Input.get_connected_joypads():
		var jname := Input.get_joy_name(device_id)
		if is_ignored_device_name(jname):
			continue
		var guid := Input.get_joy_guid(device_id)
		var info := Input.get_joy_info(device_id)
		if not is_steam_controller_match(jname, guid, info):
			continue
		var rt := maxf(Input.get_joy_axis(device_id, 8 as JoyAxis), 0.0)
		var lt := maxf(Input.get_joy_axis(device_id, 9 as JoyAxis), 0.0)
		if rt > 0.08 or lt > 0.08:
			return clampf(rt - lt, -1.0, 1.0)
		if allow_std_triggers:
			rt = maxf(Input.get_joy_axis(device_id, JOY_AXIS_TRIGGER_RIGHT), 0.0)
			lt = maxf(Input.get_joy_axis(device_id, JOY_AXIS_TRIGGER_LEFT), 0.0)
			if rt > 0.08 or lt > 0.08:
				return clampf(rt - lt, -1.0, 1.0)
	return 0.0


static func _collect_extra_active_axes(device_id: int) -> Array[String]:
	var out: Array[String] = []
	for ax in range(6, 10):
		var val := Input.get_joy_axis(device_id, ax as JoyAxis)
		if absf(val) > 0.12:
			out.append("A%d:%.2f" % [ax, val])
	return out


static func _collect_pressed_buttons(device_id: int) -> Array[String]:
	var btn_map := {
		JOY_BUTTON_A: "A(b0)",
		JOY_BUTTON_B: "B(b1)",
		JOY_BUTTON_X: "X(b2)",
		JOY_BUTTON_Y: "Y(b3)",
		JOY_BUTTON_BACK: "Back(b4)",
		JOY_BUTTON_GUIDE: "Guide(b5)",
		JOY_BUTTON_START: "Start(b6)",
		JOY_BUTTON_LEFT_STICK: "L3(b7)",
		JOY_BUTTON_RIGHT_STICK: "R3(b8)",
		JOY_BUTTON_LEFT_SHOULDER: "LB(b9)",
		JOY_BUTTON_RIGHT_SHOULDER: "RB(b10)",
		JOY_BUTTON_DPAD_UP: "D-Up(b11)",
		JOY_BUTTON_DPAD_DOWN: "D-Dn(b12)",
		JOY_BUTTON_DPAD_LEFT: "D-Left(b13)",
		JOY_BUTTON_DPAD_RIGHT: "D-Right(b14)",
		JOY_BUTTON_MISC1: "Misc(b15)",
		JOY_BUTTON_PADDLE1: "P1(b16)",
		JOY_BUTTON_PADDLE2: "P2(b17)",
		JOY_BUTTON_PADDLE3: "P3(b18)",
		JOY_BUTTON_PADDLE4: "P4(b19)",
	}
	var pressed: Array[String] = []
	for btn_idx in range(32):
		if Input.is_joy_button_pressed(device_id, btn_idx):
			if btn_map.has(btn_idx):
				pressed.append(str(btn_map[btn_idx]))
			else:
				pressed.append("Btn %d" % btn_idx)
	return pressed
