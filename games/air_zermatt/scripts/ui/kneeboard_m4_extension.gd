class_name KneeboardM4Extension
extends VBoxContainer
## Self-contained M4 shift, pad-service & rescue-pager section for KneeboardTablet (SPEC §8, §9).

signal pad_refuel_requested
signal pad_rig_swap_requested(rig_id: String)
signal rescue_divert_requested
signal rescue_dispatch_ai_requested
signal rescue_decline_requested
signal open_hq_prep_requested

const PAD_RIG_BUTTONS := [
	{"id": "vip", "label": "VIP"},
	{"id": "belly_hook", "label": "Hook"},
	{"id": "belly_longline", "label": "Longline"},
	{"id": "side_hoist", "label": "Hoist"},
	{"id": "ski_basket", "label": "Ski"},
]
const RIG_DISPLAY_NAMES := {
	"vip": "VIP Cabin",
	"belly_hook": "Belly Hook",
	"belly_longline": "Belly Longline",
	"side_hoist": "EMS Side Hoist",
	"ski_basket": "Ski Basket",
}

var brand: BrandCatalog = null

var _shift_status_label: Label
var _open_hq_button: Button

var _pad_service_panel: PanelContainer
var _pad_service_label: Label
var _pad_refuel_button: Button
var _pad_rig_buttons: Dictionary = {}

var _rescue_banner: PanelContainer
var _rescue_info_label: Label
var _rescue_timer_label: Label
var _rescue_divert_button: Button
var _rescue_dispatch_ai_button: Button
var _rescue_decline_button: Button

var _hover_summary_label: Label
var _ai_fleet_summary_label: Label

var _in_live_shift: bool = false
var _pad_available: bool = false
var _pad_name: String = ""
var _active_rig_id: String = "belly_hook"
var _rescue_active: bool = false
var _rescue_data: Dictionary = {}


func _init() -> void:
	name = "KneeboardM4Extension"
	add_theme_constant_override("separation", 8)
	_build_ui()


func _ready() -> void:
	if brand == null:
		brand = BrandCatalog.load_default()


func update_shift_state(state: Dictionary) -> void:
	if brand == null:
		brand = BrandCatalog.load_default()
	var phase_name := str(state.get("phase", "LIVE_SHIFT"))
	_in_live_shift = bool(state.get("in_live_shift", phase_name == "LIVE_SHIFT"))
	_active_rig_id = str(state.get("active_rig_id", state.get("rig_id", _active_rig_id)))

	var clock_str := str(state.get("shift_clock_text", ""))
	if clock_str.is_empty():
		clock_str = format_clock_hhmm(float(state.get("shift_hours", 7.0)))
	var bal := int(state.get("balance_chf", 0))
	var rep: Dictionary = state.get("reputation", {})
	var tour := roundi(float(rep.get("tourism", 50.0)))
	var constr := roundi(float(rep.get("construction", 50.0)))
	var rescue := roundi(float(rep.get("rescue", 50.0)))
	var fuel_kg := float(state.get("fuel_kg", 0.0))
	var fuel_pct := roundi(float(state.get("fuel_pct", state.get("fuel_fraction", 0.65) * 100.0)))
	var rig_lbl := str(RIG_DISPLAY_NAMES.get(_active_rig_id, _active_rig_id))

	_shift_status_label.text = (
		"[%s]  Clock %s  |  CHF %d\n"
		+ "Rep: Tour %d / Const %d / Rescue %d  |  Rig: %s  |  Fuel: %.0f kg (%d%%)"
	) % [phase_name, clock_str, bal, tour, constr, rescue, rig_lbl, fuel_kg, fuel_pct]

	var pad_avail := bool(state.get("pad_service_available", _pad_available))
	var pad_name := str(state.get("pad_name", state.get("pad_id", _pad_name)))
	set_pad_service_available(pad_avail, pad_name)

	if state.has("rescue_interrupt"):
		var raw_irq: Variant = state.get("rescue_interrupt")
		if raw_irq is Dictionary and not (raw_irq as Dictionary).is_empty():
			set_rescue_interrupt(raw_irq as Dictionary)
		else:
			clear_rescue_interrupt()

	_refresh_hover_and_ai_summary(state)


func set_pad_service_available(available: bool, pad_name: String = "") -> void:
	_pad_available = available
	if not pad_name.is_empty():
		_pad_name = pad_name
	var show_pad := _in_live_shift and _pad_available
	_pad_service_panel.visible = show_pad
	if show_pad:
		var display_pad := _pad_name if not _pad_name.is_empty() else brand.home_base_name
		_pad_service_label.text = "PAD SERVICE READY — %s" % display_pad
		_refresh_pad_rig_labels()


func set_rescue_interrupt(interrupt: Dictionary) -> void:
	if interrupt.is_empty() or not bool(interrupt.get("active", true)):
		clear_rescue_interrupt()
		return
	_rescue_active = true
	_rescue_data = interrupt.duplicate(true)
	_rescue_banner.visible = true

	var site := str(interrupt.get("site_name", "Alpine Sector"))
	var alt_m := roundi(float(interrupt.get("target_alt_m", interrupt.get("altitude_m", 2800.0))))
	var reason := str(interrupt.get("summary", interrupt.get("title", "Emergency Rescue")))
	_rescue_info_label.text = "EMERGENCY PAGER: %s (%d m) — %s" % [site, alt_m, reason]

	var has_standby := bool(interrupt.get("has_standby_crew", true))
	_rescue_dispatch_ai_button.text = (
		"[Dispatch AI Crew]" if has_standby else "[Dispatch AI Crew (No Standby)]"
	)
	var rem_s := float(interrupt.get("seconds_remaining", interrupt.get("time_remaining_s", 90.0)))
	update_rescue_countdown(rem_s)


func clear_rescue_interrupt() -> void:
	_rescue_active = false
	_rescue_data.clear()
	_rescue_banner.visible = false


func update_rescue_countdown(seconds_remaining: float) -> void:
	var clamped := maxf(seconds_remaining, 0.0)
	var total_s := ceili(clamped)
	var mins := total_s / 60
	var secs := total_s % 60
	_rescue_timer_label.text = "Response Window: %02d:%02d (%d s)" % [mins, secs, total_s]


func is_pad_service_visible() -> bool:
	return _pad_service_panel != null and _pad_service_panel.visible


func is_rescue_pager_visible() -> bool:
	return _rescue_banner != null and _rescue_banner.visible


func get_primary_focus_control() -> Control:
	if is_rescue_pager_visible() and _rescue_divert_button != null:
		return _rescue_divert_button
	if is_pad_service_visible() and _pad_refuel_button != null:
		return _pad_refuel_button
	return _open_hq_button


static func format_clock_hhmm(hours_val: float) -> String:
	var wrapped := fposmod(hours_val, 24.0)
	var total_mins := roundi(wrapped * 60.0)
	var hh := (total_mins / 60) % 24
	var mm := total_mins % 60
	return "%02d:%02d" % [hh, mm]


func _refresh_pad_rig_labels() -> void:
	for rdef in PAD_RIG_BUTTONS:
		var rid := str(rdef["id"])
		var btn: Button = _pad_rig_buttons.get(rid)
		if btn != null:
			var short_lbl := str(rdef["label"])
			btn.text = "[Rig: %s*]" % short_lbl if rid == _active_rig_id else "[Rig: %s]" % short_lbl


func _refresh_hover_and_ai_summary(state: Dictionary) -> void:
	var hover: Dictionary = state.get("hover_eval", {})
	var oge_m := roundi(float(state.get("oge_ceiling_m", hover.get("oge_ceiling_m", 0.0))))
	var ige_m := roundi(float(state.get("ige_ceiling_m", hover.get("ige_ceiling_m", 0.0))))
	var mass_kg := roundi(float(state.get("total_mass_kg", hover.get("total_mass_kg", 0.0))))
	var mtow_kg := roundi(float(state.get("mtow_kg", hover.get("mtow_kg", 0.0))))
	if mtow_kg > 0:
		_hover_summary_label.text = (
			"Hover Ceiling: OGE %d m | IGE %d m  (Mass %d / %d kg)"
			% [oge_m, ige_m, mass_kg, mtow_kg]
		)
	else:
		_hover_summary_label.text = "Hover Ceiling: OGE %d m | IGE %d m" % [oge_m, ige_m]

	var ai_entries: Variant = state.get("ai_fleet", [])
	if ai_entries is Array and not (ai_entries as Array).is_empty():
		var parts := PackedStringArray()
		for item in ai_entries:
			if item is Dictionary:
				var ac_id := str(item.get("aircraft_id", ""))
				var reg := brand.get_registration(ac_id) if not ac_id.is_empty() else "AI"
				var route := str(item.get("route_label", item.get("route_kind", "Active")))
				parts.append("%s (%s)" % [reg, route])
		_ai_fleet_summary_label.text = "AI Fleet: %s" % " | ".join(parts)
	elif ai_entries is Dictionary and not (ai_entries as Dictionary).is_empty():
		var dict_entries: Dictionary = ai_entries
		var parts_d := PackedStringArray()
		for ac_id in dict_entries.keys():
			var route_val := str(dict_entries[ac_id])
			if route_val == "none" or route_val.is_empty():
				continue
			parts_d.append("%s (%s)" % [brand.get_registration(str(ac_id)), route_val])
		_ai_fleet_summary_label.text = (
			"AI Fleet: %s" % " | ".join(parts_d)
			if not parts_d.is_empty()
			else "AI Fleet: Standby on apron"
		)
	else:
		_ai_fleet_summary_label.text = "AI Fleet: Standby on apron"


func _build_ui() -> void:
	if brand == null:
		brand = BrandCatalog.load_default()

	var status_row := HBoxContainer.new()
	status_row.add_theme_constant_override("separation", 8)
	add_child(status_row)

	_shift_status_label = Label.new()
	_shift_status_label.name = "ShiftStatusLabel"
	_shift_status_label.add_theme_font_size_override("font_size", 13)
	_shift_status_label.add_theme_color_override("font_color", Color(0.86, 0.92, 0.98))
	_shift_status_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_shift_status_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_shift_status_label.text = "[FREE_FLIGHT]  Clock 07:00  |  CHF 0"
	status_row.add_child(_shift_status_label)

	_open_hq_button = _make_button("OpenHqPrepButton", "HQ Prep")
	_open_hq_button.custom_minimum_size = Vector2(96, 30)
	_open_hq_button.pressed.connect(func() -> void: open_hq_prep_requested.emit())
	status_row.add_child(_open_hq_button)

	_build_pad_service_panel()
	_build_rescue_banner()

	_hover_summary_label = Label.new()
	_hover_summary_label.name = "HoverCeilingSummaryLabel"
	_hover_summary_label.add_theme_font_size_override("font_size", 12)
	_hover_summary_label.add_theme_color_override("font_color", Color(0.74, 0.90, 0.84))
	_hover_summary_label.text = "Hover Ceiling: OGE 0 m | IGE 0 m"
	add_child(_hover_summary_label)

	_ai_fleet_summary_label = Label.new()
	_ai_fleet_summary_label.name = "AiFleetSummaryLabel"
	_ai_fleet_summary_label.add_theme_font_size_override("font_size", 12)
	_ai_fleet_summary_label.add_theme_color_override("font_color", Color(0.76, 0.82, 0.92))
	_ai_fleet_summary_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_ai_fleet_summary_label.text = "AI Fleet: Standby on apron"
	add_child(_ai_fleet_summary_label)


func _build_pad_service_panel() -> void:
	_pad_service_panel = PanelContainer.new()
	_pad_service_panel.name = "PadServiceBar"
	_pad_service_panel.visible = false
	var pad_style := StyleBoxFlat.new()
	pad_style.bg_color = Color(0.08, 0.16, 0.12, 0.90)
	pad_style.border_color = Color(0.32, 0.78, 0.48, 0.85)
	pad_style.set_border_width_all(2)
	pad_style.set_corner_radius_all(6)
	pad_style.set_content_margin_all(8)
	_pad_service_panel.add_theme_stylebox_override("panel", pad_style)
	add_child(_pad_service_panel)

	var pad_vbox := VBoxContainer.new()
	pad_vbox.add_theme_constant_override("separation", 6)
	_pad_service_panel.add_child(pad_vbox)

	_pad_service_label = Label.new()
	_pad_service_label.name = "PadServiceHeaderLabel"
	_pad_service_label.add_theme_font_size_override("font_size", 12)
	_pad_service_label.add_theme_color_override("font_color", Color(0.62, 0.96, 0.72))
	_pad_service_label.text = "PAD SERVICE READY"
	pad_vbox.add_child(_pad_service_label)

	var btn_row := HBoxContainer.new()
	btn_row.add_theme_constant_override("separation", 6)
	pad_vbox.add_child(btn_row)

	_pad_refuel_button = _make_button("PadRefuelButton", "[Refuel 100%]")
	_pad_refuel_button.pressed.connect(func() -> void: pad_refuel_requested.emit())
	btn_row.add_child(_pad_refuel_button)

	for rdef in PAD_RIG_BUTTONS:
		var rid := str(rdef["id"])
		var rbtn := _make_button("PadRigButton_%s" % rid, "[Rig: %s]" % str(rdef["label"]))
		rbtn.pressed.connect(func() -> void: _on_pad_rig_pressed(rid))
		btn_row.add_child(rbtn)
		_pad_rig_buttons[rid] = rbtn


func _build_rescue_banner() -> void:
	_rescue_banner = PanelContainer.new()
	_rescue_banner.name = "RescuePagerBanner"
	_rescue_banner.visible = false
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.24, 0.08, 0.06, 0.94)
	style.border_color = Color(0.98, 0.56, 0.18, 1.0)
	style.set_border_width_all(2)
	style.set_corner_radius_all(6)
	style.set_content_margin_all(8)
	_rescue_banner.add_theme_stylebox_override("panel", style)
	add_child(_rescue_banner)

	var vbox := VBoxContainer.new()
	vbox.add_theme_constant_override("separation", 6)
	_rescue_banner.add_child(vbox)

	_rescue_info_label = Label.new()
	_rescue_info_label.name = "RescuePagerInfoLabel"
	_rescue_info_label.add_theme_font_size_override("font_size", 13)
	_rescue_info_label.add_theme_color_override("font_color", Color(1.0, 0.86, 0.54))
	_rescue_info_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	vbox.add_child(_rescue_info_label)

	_rescue_timer_label = Label.new()
	_rescue_timer_label.name = "RescuePagerTimerLabel"
	_rescue_timer_label.add_theme_font_size_override("font_size", 12)
	_rescue_timer_label.add_theme_color_override("font_color", Color(0.98, 0.62, 0.48))
	vbox.add_child(_rescue_timer_label)

	var btn_row := HBoxContainer.new()
	btn_row.add_theme_constant_override("separation", 6)
	vbox.add_child(btn_row)

	_rescue_divert_button = _make_button("RescueDivertButton", "[Divert Self]")
	_rescue_divert_button.pressed.connect(func() -> void: rescue_divert_requested.emit())
	btn_row.add_child(_rescue_divert_button)

	_rescue_dispatch_ai_button = _make_button("RescueDispatchAiButton", "[Dispatch AI Crew]")
	_rescue_dispatch_ai_button.pressed.connect(func() -> void: rescue_dispatch_ai_requested.emit())
	btn_row.add_child(_rescue_dispatch_ai_button)

	_rescue_decline_button = _make_button("RescueDeclineButton", "[Decline]")
	_rescue_decline_button.pressed.connect(func() -> void: rescue_decline_requested.emit())
	btn_row.add_child(_rescue_decline_button)


func _on_pad_rig_pressed(rig_id: String) -> void:
	_active_rig_id = rig_id
	_refresh_pad_rig_labels()
	pad_rig_swap_requested.emit(rig_id)


func _make_button(btn_name: String, label_text: String) -> Button:
	var btn := Button.new()
	btn.name = btn_name
	btn.text = label_text
	btn.focus_mode = Control.FOCUS_ALL
	btn.custom_minimum_size = Vector2(0, 28)
	return btn
