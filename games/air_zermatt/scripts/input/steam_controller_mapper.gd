class_name SteamControllerMapper
extends RefCounted
## Wireless Steam Controller (28de:1304) SDL mapping & live diagnostic helper.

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

static var _installed: bool = false
static var _mapped_guids: Dictionary = {}


static func install() -> void:
	register_known_mappings()
	map_connected_joypads()
	if not Input.joy_connection_changed.is_connected(_on_joy_connection_changed):
		Input.joy_connection_changed.connect(_on_joy_connection_changed)
	_installed = true


static func is_installed() -> bool:
	return _installed


static func register_known_mappings() -> void:
	for guid in [STEAM_CONTROLLER_GUID_PRIMARY, STEAM_CONTROLLER_GUID_ALT]:
		_register_guid_mapping(guid, "Wireless Steam Controller")


static func map_connected_joypads() -> void:
	for device_id in Input.get_connected_joypads():
		_maybe_map_device(device_id)


static func is_ignored_device(device_id: int) -> bool:
	return is_ignored_device_name(Input.get_joy_name(device_id))


static func is_ignored_device_name(device_name: String) -> bool:
	var lower := device_name.to_lower()
	return "motion sensors" in lower or "led controller" in lower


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
	var pressed := _collect_pressed_buttons(preferred_id)

	var btn_summary := "none" if pressed.is_empty() else ", ".join(pressed)
	var map_label := "MAPPED" if is_mapped else "UNMAPPED"
	var summary := (
		"[%d] %s (%s | GUID:%s) | LS:(%.2f,%.2f) RS:(%.2f,%.2f) LT:%.2f RT:%.2f | Btn:%s"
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


static func _maybe_map_device(device_id: int) -> void:
	var joy_name := Input.get_joy_name(device_id)
	if is_ignored_device_name(joy_name):
		return
	var guid := Input.get_joy_guid(device_id)
	var info := Input.get_joy_info(device_id)
	if is_steam_controller_match(joy_name, guid, info) and not guid.is_empty():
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


static func _collect_pressed_buttons(device_id: int) -> Array[String]:
	var btn_map := {
		JOY_BUTTON_A: "A",
		JOY_BUTTON_B: "B",
		JOY_BUTTON_X: "X",
		JOY_BUTTON_Y: "Y",
		JOY_BUTTON_BACK: "Back",
		JOY_BUTTON_GUIDE: "Guide",
		JOY_BUTTON_START: "Start",
		JOY_BUTTON_LEFT_STICK: "L3",
		JOY_BUTTON_RIGHT_STICK: "R3",
		JOY_BUTTON_LEFT_SHOULDER: "LB",
		JOY_BUTTON_RIGHT_SHOULDER: "RB",
		JOY_BUTTON_DPAD_UP: "D-Up",
		JOY_BUTTON_DPAD_DOWN: "D-Down",
		JOY_BUTTON_DPAD_LEFT: "D-Left",
		JOY_BUTTON_DPAD_RIGHT: "D-Right",
		JOY_BUTTON_MISC1: "Misc",
		JOY_BUTTON_PADDLE1: "P1",
		JOY_BUTTON_PADDLE2: "P2",
		JOY_BUTTON_PADDLE3: "P3",
		JOY_BUTTON_PADDLE4: "P4",
	}
	var pressed: Array[String] = []
	for btn_idx in btn_map.keys():
		if Input.is_joy_button_pressed(device_id, int(btn_idx)):
			pressed.append(str(btn_map[btn_idx]))
	return pressed
