class_name KneeboardTablet
extends CanvasLayer
## Holdable diegetic kneeboard tablet + job dispatcher + 1-line radio subtitle (SPEC §8).

signal job_dispatch_requested(job_id: int)
signal world_switch_requested
signal map_pin_requested(world_pos: Vector3, label: String)
signal replay_guides_requested

const TAP_TOGGLE_MAX_S := 0.32
const TAB_ORDER: Array[String] = ["dispatch", "radio", "nav"]
const BRAND_EMBLEM_PATH := "res://assets/ui/brand_emblem.png"
const CREW_AVATAR_PATHS := {
	"dispatch": "res://assets/ui/crew_avatars/dispatch.png",
	"medic": "res://assets/ui/crew_avatars/medic.png",
	"marshaller": "res://assets/ui/crew_avatars/marshaller.png",
}
const TAB_DEFS := [
	{"id": "dispatch", "label": "Dispatch & Shift"},
	{"id": "radio", "label": "VHF Radio Log"},
	{"id": "nav", "label": "Nav & Controls"},
]

var target_heli: HeliBody
var brand: BrandCatalog
var world_label_text: String = "Alpine Proving Ground"
var landmarks: Array[Dictionary] = []
var m4_extension: KneeboardM4Extension = null

var _tablet_panel: PanelContainer
var _header_label: Label
var _flight_label: Label
var _passenger_metric_label: Label
var _job_label: Label
var _nav_label: Label
var _controls_label: Label
var _subtitle_label: Label
var _avatar_rect: TextureRect
var _crew_avatars: Dictionary = {}
var _subtitle_timer: float = 0.0
var _forced_open: bool = false
var _modal_blocked: bool = false
var _toggled_open: bool = false
var _prev_raw_pressed: bool = false
var _press_elapsed_s: float = 0.0
var _press_started_closed: bool = false
var _hold_peek_active: bool = false
var _job_state: Dictionary = {}
var _dispatch_buttons: Array[Button] = []
var _world_switch_button: Button = null
var _tab_buttons: Dictionary = {}
var _active_tab: String = "dispatch"
var _scroll: ScrollContainer = null
var _dispatch_section: VBoxContainer
var _radio_section: VBoxContainer
var _nav_section: VBoxContainer
var _nav_map: AlpineMovingMapControl = null
var _replay_guides_button: Button = null
var _radio_placeholder_label: Label
var _radio_log_widget: VBoxContainer = null
var _radio_comms: VhfRadioComms = null
var _passenger_mode: String = ""
var _passenger_pct: float = 0.0
var _nav_target_active: bool = false
var _nav_target_pos: Vector3 = Vector3.ZERO
var _nav_target_label: String = ""


func _ready() -> void:
	layer = 5
	if brand == null:
		brand = BrandCatalog.load_default()
	_load_optional_ui_textures()
	_build_ui()
	_tablet_panel.visible = false
	_subtitle_label.visible = false
	if _avatar_rect != null:
		_avatar_rect.visible = false


func _process(delta: float) -> void:
	var paused := get_tree() != null and get_tree().paused
	var raw_pressed := (
		Input.is_action_pressed("kneeboard_hold")
		and not paused
		and not _modal_blocked
	)
	var open_state := step_input_state(delta, raw_pressed)
	if open_state:
		_refresh_tablet()
	if _subtitle_timer > 0.0:
		_subtitle_timer -= delta
		if _subtitle_timer <= 0.0:
			_subtitle_label.visible = false
			if _avatar_rect != null:
				_avatar_rect.visible = false


func _input(event: InputEvent) -> void:
	if _modal_blocked:
		return
	var paused := get_tree() != null and get_tree().paused
	if not paused and is_open() and not event.is_echo():
		var tab_dir := 0
		if InputMap.has_action("ui_tab_prev") and event.is_action_pressed("ui_tab_prev"):
			tab_dir = -1
		elif InputMap.has_action("ui_tab_next") and event.is_action_pressed("ui_tab_next"):
			tab_dir = 1
		if tab_dir != 0:
			var cur_idx := maxi(TAB_ORDER.find(_active_tab), 0)
			var next_tab := TAB_ORDER[wrapi(cur_idx + tab_dir, 0, TAB_ORDER.size())]
			set_active_tab(next_tab)
			var vp_tab := get_viewport()
			if vp_tab != null:
				vp_tab.set_input_as_handled()
			return
	if _handle_ui_cancel_event(event):
		var vp := get_viewport()
		if vp != null:
			vp.set_input_as_handled()


func _unhandled_input(event: InputEvent) -> void:
	if _handle_ui_cancel_event(event):
		var vp := get_viewport()
		if vp != null:
			vp.set_input_as_handled()


func step_input_state(delta: float, raw_pressed: bool) -> bool:
	if _modal_blocked:
		close_tablet()
		return false
	if raw_pressed and not _prev_raw_pressed:
		if _toggled_open:
			_toggled_open = false
			_hold_peek_active = false
			_press_started_closed = false
			_press_elapsed_s = 0.0
		else:
			_press_started_closed = true
			_press_elapsed_s = 0.0
			_hold_peek_active = true
	elif raw_pressed and _prev_raw_pressed:
		if _press_started_closed:
			_press_elapsed_s += maxf(delta, 0.0)
			_hold_peek_active = true
	elif not raw_pressed and _prev_raw_pressed:
		if _press_started_closed:
			if _press_elapsed_s <= TAP_TOGGLE_MAX_S:
				_toggled_open = true
			else:
				_toggled_open = false
			_hold_peek_active = false
		_press_started_closed = false
		_press_elapsed_s = 0.0
	else:
		_hold_peek_active = false
		_press_started_closed = false

	_prev_raw_pressed = raw_pressed
	var should_open := _toggled_open or _hold_peek_active or _forced_open
	_set_tablet_visible(should_open)
	return should_open


func is_toggled_open() -> bool:
	return _toggled_open


func close_tablet() -> void:
	_toggled_open = false
	_hold_peek_active = false
	_press_started_closed = false
	_press_elapsed_s = 0.0
	_forced_open = false
	_set_tablet_visible(false)


func set_modal_blocked(blocked: bool) -> void:
	if _modal_blocked == blocked:
		return
	_modal_blocked = blocked
	if blocked:
		_prev_raw_pressed = false
		close_tablet()


func is_modal_blocked() -> bool:
	return _modal_blocked


func set_passenger_metric(mode: String, pct: float) -> void:
	_passenger_mode = mode.strip_edges().to_lower()
	_passenger_pct = clampf(pct, 0.0, 100.0)
	_refresh_passenger_metric_label()


func set_navigation_target(
	active: bool,
	target_pos: Vector3 = Vector3.ZERO,
	site_name: String = "",
) -> void:
	_nav_target_active = active
	_nav_target_pos = target_pos
	_nav_target_label = site_name
	if _nav_map != null:
		_nav_map.has_active_target = active
		_nav_map.active_target_pos = target_pos
		_nav_map.active_target_name = site_name
		_nav_map._redraw_all()


func get_moving_map() -> AlpineMovingMapControl:
	return _nav_map


func set_active_tab(tab_id: String) -> void:
	if tab_id not in TAB_ORDER:
		return
	_active_tab = tab_id
	if _dispatch_section != null:
		_dispatch_section.visible = tab_id == "dispatch"
	if _radio_section != null:
		_radio_section.visible = tab_id == "radio"
	if _nav_section != null:
		_nav_section.visible = tab_id == "nav"
	if tab_id == "radio" and _radio_comms != null:
		_radio_comms.mark_all_read()
	_refresh_tab_buttons()
	if is_open():
		_focus_active_tab_control()


func get_active_tab() -> String:
	return _active_tab


func attach_radio_comms(comms: VhfRadioComms) -> void:
	if _radio_comms != null and is_instance_valid(_radio_comms):
		if _radio_comms.unread_count_changed.is_connected(_on_radio_unread_changed):
			_radio_comms.unread_count_changed.disconnect(_on_radio_unread_changed)
	_radio_comms = comms
	if _radio_log_widget != null and is_instance_valid(_radio_log_widget):
		if _radio_log_widget.get_parent() != null:
			_radio_log_widget.get_parent().remove_child(_radio_log_widget)
		_radio_log_widget.queue_free()
		_radio_log_widget = null

	if _radio_comms != null:
		if not _radio_comms.unread_count_changed.is_connected(_on_radio_unread_changed):
			_radio_comms.unread_count_changed.connect(_on_radio_unread_changed)
		if _radio_section != null:
			if _radio_placeholder_label != null:
				_radio_placeholder_label.visible = false
			_radio_log_widget = _radio_comms.create_log_panel()
			_radio_section.add_child(_radio_log_widget)
		if _active_tab == "radio":
			_radio_comms.mark_all_read()
	elif _radio_placeholder_label != null:
		_radio_placeholder_label.visible = true

	_refresh_tab_buttons()


func show_radio_callout(text: String, duration_s: float = 4.5) -> void:
	if _subtitle_label == null:
		return
	_subtitle_label.text = text
	var show := not text.is_empty()
	_subtitle_label.visible = show
	_subtitle_timer = duration_s
	if _avatar_rect != null:
		var tex := _pick_crew_avatar(text) if show else null
		_avatar_rect.texture = tex
		_avatar_rect.visible = show and tex != null


func is_open() -> bool:
	return _tablet_panel != null and _tablet_panel.visible


func set_forced_open(open_state: bool) -> void:
	if _modal_blocked and open_state:
		return
	_forced_open = open_state
	_set_tablet_visible(_toggled_open or _hold_peek_active or _forced_open)


func _set_tablet_visible(open_state: bool) -> void:
	if _tablet_panel == null:
		return
	if _modal_blocked:
		open_state = false
	var was_open := _tablet_panel.visible
	_tablet_panel.visible = open_state
	if open_state and not was_open:
		if _controls_label != null:
			_controls_label.text = ControllerSettings.format_kneeboard_controls_text()
		_refresh_tablet()
		if _active_tab == "radio" and _radio_comms != null:
			_radio_comms.mark_all_read()
		_focus_active_tab_control()
		if _can_manage_cursor():
			Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	elif not open_state and was_open:
		if _can_manage_cursor() and (get_tree() == null or not get_tree().paused):
			Input.mouse_mode = Input.MOUSE_MODE_CAPTURED


func _focus_active_tab_control() -> void:
	if _active_tab == "dispatch" and not _dispatch_buttons.is_empty():
		var first_disp := _dispatch_buttons[0]
		if first_disp != null and first_disp.is_inside_tree() and not first_disp.disabled:
			first_disp.grab_focus()
			return
	var section: Control = (
		_dispatch_section if _active_tab == "dispatch"
		else (_radio_section if _active_tab == "radio" else _nav_section)
	)
	var first_ctrl := _find_first_focusable_control(section)
	if first_ctrl != null and first_ctrl.is_inside_tree():
		first_ctrl.grab_focus()
		return
	if _tab_buttons.has(_active_tab):
		var tab_btn: Button = _tab_buttons[_active_tab]
		if tab_btn != null and tab_btn.is_inside_tree():
			tab_btn.grab_focus()


static func _find_first_focusable_control(root_ctrl: Control) -> Control:
	if root_ctrl == null:
		return null
	for child in root_ctrl.get_children():
		if child is Control:
			var ctrl := child as Control
			if not ctrl.visible:
				continue
			if ctrl is BaseButton and (ctrl as BaseButton).disabled:
				continue
			if ctrl.focus_mode != Control.FOCUS_NONE:
				return ctrl
			var nested := _find_first_focusable_control(ctrl)
			if nested != null:
				return nested
	return null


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


func _load_optional_ui_textures() -> void:
	_crew_avatars.clear()
	for role in CREW_AVATAR_PATHS.keys():
		var path := str(CREW_AVATAR_PATHS[role])
		if ResourceLoader.exists(path):
			var tex := ResourceLoader.load(path) as Texture2D
			if tex != null:
				_crew_avatars[role] = tex


func _pick_crew_avatar(text: String) -> Texture2D:
	if _crew_avatars.is_empty():
		return null
	var lower := text.to_lower()
	var role := "dispatch"
	if "medic" in lower or "hoist" in lower or "rescue" in lower:
		role = "medic"
	elif "pad" in lower or "marshall" in lower or "sling" in lower or "hook" in lower:
		role = "marshaller"
	if _crew_avatars.has(role):
		return _crew_avatars[role] as Texture2D
	if _crew_avatars.has("dispatch"):
		return _crew_avatars["dispatch"] as Texture2D
	return null


func set_job_state(state: Dictionary) -> void:
	_job_state = state
	if _tablet_panel != null and _tablet_panel.visible:
		_refresh_job_label()


func get_dispatch_buttons() -> Array[Button]:
	return _dispatch_buttons


func get_world_switch_button() -> Button:
	return _world_switch_button


func get_m4_extension() -> KneeboardM4Extension:
	return m4_extension


func set_world_switch_state(world_name: String, can_switch_to_stylized: bool) -> void:
	if world_name == "stylized_zermatt":
		world_label_text = "Stylized Zermatt Valley"
		if _world_switch_button != null:
			_world_switch_button.disabled = false
			_world_switch_button.text = "F2: Switch to Alpine Proving Ground"
	else:
		world_label_text = "Alpine Proving Ground"
		if _world_switch_button != null:
			_world_switch_button.disabled = not can_switch_to_stylized
			_world_switch_button.text = (
				"F2: Switch to Stylized Zermatt Valley"
				if can_switch_to_stylized
				else "F2: Stylized Zermatt (No Manifest)"
			)
	if _tablet_panel != null and _tablet_panel.visible:
		_refresh_tablet()


func _refresh_job_label() -> void:
	if _job_label == null:
		return
	if _job_state.is_empty() or int(_job_state.get("job_type", 0)) == 0:
		_job_label.text = "ACTIVE DISPATCH: Free Flight — Press 1-4 or click a contract below:"
		return
	var title := str(_job_state.get("title", "Job"))
	var stg := str(_job_state.get("stage", "IDLE"))
	var instr := str(_job_state.get("instruction", ""))
	var dmg: Dictionary = _job_state.get("damage", {})
	var grade := str(dmg.get("grade", "S"))
	_job_label.text = "ACTIVE DISPATCH: %s [%s | Grade %s]\n%s" % [title, stg, grade, instr]


func _refresh_tablet() -> void:
	_sync_nav_map()
	if target_heli == null:
		return
	var ac_name := brand.get_aircraft_name(target_heli.spec.id)
	var reg := brand.get_registration(target_heli.spec.id)
	_header_label.text = "%s  |  %s (%s)  |  %s" % [
		brand.company_name, ac_name, reg, world_label_text
	]
	var tel := target_heli.get_telemetry()
	var sas_txt := "ASSISTED (SAS ON)" if bool(tel["sas_enabled"]) else "PRO MODE (SAS OFF)"
	_flight_label.text = (
		"ASL: %d m   AGL: %d m   IAS: %d km/h   VSI: %+.1f m/s\n"
		+ "Torque: %d%%   Fuel: %.0f kg (%.0f%%)   Mode: %s\n"
		+ "Mass: %.0f / %.0f kg   Service Ceiling: %.0f m   %s"
	) % [
		roundi(float(tel["asl_m"])),
		roundi(float(tel["agl_m"])),
		roundi(float(tel["airspeed_kmh"])),
		float(tel["vario_mps"]),
		roundi(float(tel["torque_pct"])),
		float(tel["fuel_kg"]),
		float(tel["fuel_pct"]),
		sas_txt,
		target_heli.mass,
		target_heli.spec.max_takeoff_weight_kg,
		target_heli.spec.service_ceiling_m,
		brand.attribution_text,
	]

	var nav_lines := PackedStringArray(["LANDMARKS & PADS:"])
	var hpos := target_heli.global_position
	var entries: Array[Dictionary] = []
	for lm in landmarks:
		var pos_v: Variant = lm.get("pos", lm.get("local", Vector3.ZERO))
		if not (pos_v is Vector3):
			continue
		var lpos: Vector3 = pos_v
		var dist_m := Vector2(lpos.x - hpos.x, lpos.z - hpos.z).length()
		var alt_val: float = float(lm.get("alt_m", lm.get("elevation_m", lpos.y)))
		entries.append({
			"name": str(lm.get("name", "Site")),
			"pos": lpos,
			"alt_m": alt_val,
			"dist_m": dist_m,
		})
	entries.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return float(a["dist_m"]) < float(b["dist_m"])
	)
	for entry in entries.slice(0, 6):
		var lpos: Vector3 = entry["pos"]
		var dist_m := float(entry["dist_m"])
		var brg := rad_to_deg(atan2(lpos.x - hpos.x, -(lpos.z - hpos.z)))
		if brg < 0.0:
			brg += 360.0
		nav_lines.append(
			"- %s (%dm): %.1f km @ %03d deg"
			% [entry["name"], roundi(float(entry["alt_m"])), dist_m / 1000.0, roundi(brg)]
		)
	_nav_label.text = "\n".join(nav_lines)


func _build_ui() -> void:
	_tablet_panel = PanelContainer.new()
	_tablet_panel.name = "KneeboardPanel"
	_tablet_panel.anchor_left = 0.04
	_tablet_panel.anchor_top = 0.04
	_tablet_panel.anchor_right = 0.48
	_tablet_panel.anchor_bottom = 0.88

	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.08, 0.10, 0.13, 0.92)
	style.border_color = brand.primary_red
	style.set_border_width_all(3)
	style.set_corner_radius_all(8)
	style.set_content_margin_all(16)
	_tablet_panel.add_theme_stylebox_override("panel", style)
	add_child(_tablet_panel)

	var vbox := VBoxContainer.new()
	vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vbox.size_flags_vertical = Control.SIZE_EXPAND_FILL
	vbox.add_theme_constant_override("separation", 10)
	_tablet_panel.add_child(vbox)

	var header_row := HBoxContainer.new()
	header_row.add_theme_constant_override("separation", 8)
	vbox.add_child(header_row)

	if ResourceLoader.exists(BRAND_EMBLEM_PATH):
		var emblem_tex := ResourceLoader.load(BRAND_EMBLEM_PATH) as Texture2D
		if emblem_tex != null:
			var emblem := TextureRect.new()
			emblem.name = "BrandEmblemTexture"
			emblem.texture = emblem_tex
			emblem.custom_minimum_size = Vector2(32, 32)
			emblem.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			emblem.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			header_row.add_child(emblem)

	_header_label = Label.new()
	_header_label.add_theme_font_size_override("font_size", 18)
	_header_label.add_theme_color_override("font_color", brand.secondary_white)
	header_row.add_child(_header_label)

	var tab_row := HBoxContainer.new()
	tab_row.name = "KneeboardTabsRow"
	tab_row.add_theme_constant_override("separation", 6)
	vbox.add_child(tab_row)

	_tab_buttons.clear()
	for tdef in TAB_DEFS:
		var tid := str(tdef["id"])
		var tbtn := Button.new()
		tbtn.name = "TabBtn_%s" % tid
		tbtn.text = str(tdef["label"])
		tbtn.focus_mode = Control.FOCUS_ALL
		tbtn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		tbtn.pressed.connect(func() -> void: set_active_tab(tid))
		tab_row.add_child(tbtn)
		_tab_buttons[tid] = tbtn

	_scroll = ScrollContainer.new()
	_scroll.name = "KneeboardScrollContainer"
	_scroll.follow_focus = true
	_scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	_scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	vbox.add_child(_scroll)

	var scroll_holder := VBoxContainer.new()
	scroll_holder.name = "KneeboardScrollHolder"
	scroll_holder.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll_holder.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll_holder.add_theme_constant_override("separation", 8)
	_scroll.add_child(scroll_holder)

	_dispatch_section = VBoxContainer.new()
	_dispatch_section.name = "DispatchSection"
	_dispatch_section.add_theme_constant_override("separation", 10)
	scroll_holder.add_child(_dispatch_section)

	_flight_label = Label.new()
	_flight_label.add_theme_font_size_override("font_size", 14)
	_flight_label.add_theme_color_override("font_color", Color(0.82, 0.88, 0.94))
	_dispatch_section.add_child(_flight_label)

	_passenger_metric_label = Label.new()
	_passenger_metric_label.name = "KneeboardPassengerMetricLabel"
	_passenger_metric_label.add_theme_font_size_override("font_size", 14)
	_passenger_metric_label.visible = false
	_dispatch_section.add_child(_passenger_metric_label)
	_refresh_passenger_metric_label()

	_job_label = Label.new()
	_job_label.name = "JobStatusLabel"
	_job_label.add_theme_font_size_override("font_size", 14)
	_job_label.add_theme_color_override("font_color", Color(0.98, 0.84, 0.42))
	_job_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_dispatch_section.add_child(_job_label)
	_refresh_job_label()

	var btn_row := GridContainer.new()
	btn_row.name = "JobDispatcherRow"
	btn_row.columns = 2
	btn_row.add_theme_constant_override("h_separation", 8)
	btn_row.add_theme_constant_override("v_separation", 6)
	_dispatch_section.add_child(btn_row)
	var job_labels := [
		"1. VIP Tour",
		"2. Hut Supply (350kg)",
		"3. 25m Longline (800kg)",
		"4. Side-Hoist Rescue",
	]
	for idx in range(4):
		var btn := Button.new()
		btn.name = "DispatchJob%d" % (idx + 1)
		btn.text = job_labels[idx]
		var job_num := idx + 1
		btn.pressed.connect(func() -> void:
			if _toggled_open:
				close_tablet()
			job_dispatch_requested.emit(job_num)
		)
		btn_row.add_child(btn)
		_dispatch_buttons.append(btn)

	_world_switch_button = Button.new()
	_world_switch_button.name = "WorldSwitchButton"
	_world_switch_button.text = "F2: Switch World"
	_world_switch_button.pressed.connect(func() -> void: world_switch_requested.emit())
	_dispatch_section.add_child(_world_switch_button)

	m4_extension = KneeboardM4Extension.new()
	m4_extension.brand = brand
	_dispatch_section.add_child(m4_extension)

	_radio_section = VBoxContainer.new()
	_radio_section.name = "RadioSection"
	_radio_section.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_radio_section.add_theme_constant_override("separation", 8)
	_radio_section.visible = false
	scroll_holder.add_child(_radio_section)

	_radio_placeholder_label = Label.new()
	_radio_placeholder_label.name = "RadioPlaceholderLabel"
	_radio_placeholder_label.text = "VHF Radio transceiver not attached."
	_radio_placeholder_label.add_theme_font_size_override("font_size", 13)
	_radio_placeholder_label.add_theme_color_override("font_color", Color(0.66, 0.72, 0.80))
	_radio_section.add_child(_radio_placeholder_label)

	if _radio_comms != null:
		attach_radio_comms(_radio_comms)

	_nav_section = VBoxContainer.new()
	_nav_section.name = "NavSection"
	_nav_section.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_nav_section.add_theme_constant_override("separation", 8)
	_nav_section.visible = false
	scroll_holder.add_child(_nav_section)

	_nav_map = AlpineMovingMapControl.new()
	_nav_map.name = "KneeboardMovingMap"
	_nav_map.header_title = "KNEEBOARD NAV MAP"
	_nav_map.interactive = true
	_nav_map.custom_minimum_size = Vector2(0, 265)
	_nav_map.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_nav_map.map_pin_requested.connect(_on_nav_map_pin_requested)
	_nav_section.add_child(_nav_map)

	var map_btn_row := HBoxContainer.new()
	map_btn_row.name = "KneeboardMapButtonsRow"
	map_btn_row.add_theme_constant_override("separation", 6)
	_nav_section.add_child(map_btn_row)

	var next_lm_btn := Button.new()
	next_lm_btn.name = "KneeboardNextLandmarkButton"
	next_lm_btn.text = "Next Waypoint"
	next_lm_btn.focus_mode = Control.FOCUS_ALL
	next_lm_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	next_lm_btn.pressed.connect(func() -> void:
		if _nav_map != null:
			_nav_map.cycle_selected_landmark(1)
	)
	map_btn_row.add_child(next_lm_btn)

	var pin_lm_btn := Button.new()
	pin_lm_btn.name = "KneeboardPinLandmarkButton"
	pin_lm_btn.text = "Pin Direct-To"
	pin_lm_btn.focus_mode = Control.FOCUS_ALL
	pin_lm_btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	pin_lm_btn.pressed.connect(func() -> void:
		if _nav_map != null:
			_nav_map.pin_selected_landmark()
	)
	map_btn_row.add_child(pin_lm_btn)

	_nav_label = Label.new()
	_nav_label.add_theme_font_size_override("font_size", 14)
	_nav_label.add_theme_color_override("font_color", Color(0.74, 0.88, 0.78))
	_nav_section.add_child(_nav_label)

	_controls_label = Label.new()
	_controls_label.name = "ControlsHelpLabel"
	_controls_label.add_theme_font_size_override("font_size", 13)
	_controls_label.add_theme_color_override("font_color", Color(0.68, 0.73, 0.80))
	_controls_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_controls_label.text = ControllerSettings.format_kneeboard_controls_text()
	_nav_section.add_child(_controls_label)

	_replay_guides_button = Button.new()
	_replay_guides_button.name = "ReplayGuidesButton"
	_replay_guides_button.text = "Replay Guides"
	_replay_guides_button.focus_mode = Control.FOCUS_ALL
	_replay_guides_button.pressed.connect(func() -> void: replay_guides_requested.emit())
	_nav_section.add_child(_replay_guides_button)

	set_active_tab(_active_tab)

	# Optional crew avatar beside bottom radio callout subtitle.
	_avatar_rect = TextureRect.new()
	_avatar_rect.name = "CrewAvatarTexture"
	_avatar_rect.anchor_left = 0.115
	_avatar_rect.anchor_right = 0.155
	_avatar_rect.anchor_top = 0.92
	_avatar_rect.anchor_bottom = 0.98
	_avatar_rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_avatar_rect.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
	add_child(_avatar_rect)

	# Optional single-line bottom radio callout subtitle.
	_subtitle_label = Label.new()
	_subtitle_label.name = "RadioSubtitle"
	_subtitle_label.anchor_left = 0.16
	_subtitle_label.anchor_right = 0.77
	_subtitle_label.anchor_top = 0.925
	_subtitle_label.anchor_bottom = 0.975
	_subtitle_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_subtitle_label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_subtitle_label.add_theme_font_size_override("font_size", 16)
	_subtitle_label.add_theme_color_override("font_color", Color(0.98, 0.98, 0.95))
	var sub_style := StyleBoxFlat.new()
	sub_style.bg_color = Color(0.06, 0.08, 0.12, 0.82)
	sub_style.set_corner_radius_all(6)
	sub_style.set_content_margin_all(6)
	_subtitle_label.add_theme_stylebox_override("normal", sub_style)
	add_child(_subtitle_label)


func _on_nav_map_pin_requested(world_pos: Vector3, label: String) -> void:
	set_navigation_target(true, world_pos, label)
	map_pin_requested.emit(world_pos, label)
	var parent := get_parent()
	if parent != null and parent.has_method("_on_vhf_nav_pin_requested"):
		parent.call("_on_vhf_nav_pin_requested", world_pos, label)


func _refresh_passenger_metric_label() -> void:
	if _passenger_metric_label == null:
		return
	if _passenger_mode.is_empty():
		_passenger_metric_label.visible = false
		_passenger_metric_label.text = ""
		return
	_passenger_metric_label.visible = true
	var pct_i := roundi(_passenger_pct)
	if _passenger_mode == "vip_thrill" or _passenger_mode == "vip":
		_passenger_metric_label.text = "VIP THRILL: %d%%" % pct_i
		_passenger_metric_label.add_theme_color_override(
			"font_color",
			Color(0.45, 0.96, 0.62) if pct_i >= 75 else Color(0.98, 0.84, 0.36),
		)
	else:
		_passenger_metric_label.text = "PATIENT: %d%%" % pct_i
		_passenger_metric_label.add_theme_color_override(
			"font_color",
			Color(0.45, 0.96, 0.62) if pct_i >= 75 else Color(0.98, 0.62, 0.28),
		)


func _sync_nav_map() -> void:
	if _nav_map == null:
		return
	_nav_map.landmarks = landmarks
	_nav_map.has_active_target = _nav_target_active
	_nav_map.active_target_pos = _nav_target_pos
	_nav_map.active_target_name = _nav_target_label
	if target_heli != null and is_instance_valid(target_heli):
		_nav_map.telemetry = target_heli.get_telemetry()
		_nav_map.heli_velocity = target_heli.linear_velocity
		var inst := target_heli.find_child("CockpitInstruments", true, false)
		if inst != null:
			var gtn_v: Variant = inst.call("get_gtn_canvas") if inst.has_method("get_gtn_canvas") else null
			if gtn_v is AlpineMovingMapControl:
				var gtn := gtn_v as AlpineMovingMapControl
				_nav_map.rail_polylines = gtn.rail_polylines
				_nav_map.river_polylines = gtn.river_polylines
				_nav_map.piste_polylines = gtn.piste_polylines
				_nav_map.winter_active = gtn.winter_active
				_nav_map.local_time_hours = gtn.local_time_hours
				if gtn.has_active_target and not _nav_target_active:
					_nav_map.has_active_target = true
					_nav_map.active_target_pos = gtn.active_target_pos
					_nav_map.active_target_name = gtn.active_target_name
	_nav_map._redraw_all()


func _handle_ui_cancel_event(event: InputEvent) -> bool:
	if not _toggled_open:
		return false
	if get_tree() != null and get_tree().paused:
		return false
	if event.is_action_pressed("ui_cancel") and not event.is_echo():
		close_tablet()
		return true
	return false


func _on_radio_unread_changed(_unread_count: int) -> void:
	if _active_tab == "radio" and is_open() and _radio_comms != null:
		_radio_comms.mark_all_read()
	_refresh_tab_buttons()


func _refresh_tab_buttons() -> void:
	for tdef in TAB_DEFS:
		var tid := str(tdef["id"])
		var base_lbl := str(tdef["label"])
		var btn: Button = _tab_buttons.get(tid)
		if btn == null:
			continue
		if tid == "radio" and _radio_comms != null and _radio_comms.get_unread_count() > 0:
			base_lbl = "%s (%d)" % [base_lbl, _radio_comms.get_unread_count()]
		btn.text = "[%s]" % base_lbl if tid == _active_tab else base_lbl
