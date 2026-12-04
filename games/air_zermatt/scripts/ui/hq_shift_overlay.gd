class_name HqShiftOverlay
extends CanvasLayer
## M4 Morning HQ Briefing/Prep & Evening HQ Ledger overlay (SPEC §8, §9, §10).

signal start_shift_requested(config: Dictionary)
signal free_flight_requested
signal aircraft_selected(aircraft_id: String)
signal aircraft_purchase_requested(aircraft_id: String)
signal rig_selected(rig_id: String)
signal fuel_fraction_changed(fuel_fraction: float)
signal staff_hire_requested(role: String)
signal ai_route_assigned(aircraft_id: String, route_kind: String)
signal upgrade_requested(upgrade_id: String)
signal advance_day_requested

const FLEET_ORDER: Array[String] = ["lama", "h125", "h130", "bell429"]
const DEFAULT_PRICES := {"lama": 0, "h125": 18500, "h130": 26000, "bell429": 44000}
const DEFAULT_HIRE_COSTS := {"pilot": 1800, "winch_medic": 1400, "mechanic": 1200}
const RIG_DEFS := [
	{"id": "vip", "label": "VIP Cabin", "mass_kg": 45.0},
	{"id": "belly_hook", "label": "Belly Hook", "mass_kg": 25.0},
	{"id": "belly_longline", "label": "Belly Longline", "mass_kg": 65.0},
	{"id": "side_hoist", "label": "EMS Side Hoist", "mass_kg": 95.0},
]
const STAFF_ROLES := [
	{"id": "pilot", "label": "Pilot"},
	{"id": "winch_medic", "label": "Winch Medic"},
	{"id": "mechanic", "label": "Mechanic"},
]
const UPGRADE_DEFS := [
	{"id": "hangar_bays", "label": "Hangar Bays"},
	{"id": "fuel_depot", "label": "Fuel Depot"},
	{"id": "workshop", "label": "Workshop"},
	{"id": "weather_station", "label": "Weather Station"},
]
const AI_ROUTE_CYCLE := ["none", "tourism", "cargo", "rescue_standby"]
const AI_ROUTE_LABELS := {
	"none": "Idle",
	"tourism": "Tourism",
	"cargo": "Cargo",
	"rescue_standby": "Rescue Standby",
}
const ALTITUDE_PRESETS_M := [1620.0, 2800.0, 3300.0, 4478.0]
const DEFAULT_PILOT_MASS_KG := 85.0
const IGE_HOVER_AGL_M := 2.0
const OGE_HOVER_AGL_M := 50.0

var brand: BrandCatalog = null

var _specs: Dictionary = {}
var _current_view: String = "hidden"
var _morning_state: Dictionary = {}
var _evening_ledger: Dictionary = {}

var _selected_aircraft_id: String = "lama"
var _selected_rig_id: String = "belly_hook"
var _fuel_fraction: float = 0.65
var _target_altitude_m: float = 3300.0
var _preview_payload_kg: float = 0.0
var _fleet_state: Dictionary = {}
var _ai_routes: Dictionary = {}

var _backdrop: ColorRect
var _panel: PanelContainer
var _title_label: Label
var _company_sub_label: Label
var _morning_view: VBoxContainer
var _evening_view: VBoxContainer

var _day_header_label: Label
var _balance_label: Label
var _reputation_label: Label
var _weather_brief_label: Label

var _fleet_select_buttons: Dictionary = {}
var _fleet_buy_buttons: Dictionary = {}
var _fleet_status_labels: Dictionary = {}
var _ai_route_buttons: Dictionary = {}

var _rig_buttons: Dictionary = {}
var _fuel_slider: HSlider
var _fuel_value_label: Label
var _alt_preset_buttons: Dictionary = {}
var _hover_ceiling_label: Label
var _hover_warning_label: Label

var _staff_summary_label: Label
var _hire_buttons: Dictionary = {}
var _upgrade_buttons: Dictionary = {}

var _start_shift_button: Button
var _free_flight_button: Button

var _ledger_day_label: Label
var _ledger_revenue_label: Label
var _ledger_expenses_label: Label
var _ledger_net_label: Label
var _ledger_rep_label: Label
var _ledger_workshop_label: Label
var _advance_day_button: Button


func _init() -> void:
	layer = 8
	process_mode = Node.PROCESS_MODE_ALWAYS


func _ready() -> void:
	layer = 8
	process_mode = Node.PROCESS_MODE_ALWAYS
	if brand == null:
		brand = BrandCatalog.load_default()
	_load_specs()
	_build_ui()
	hide_overlay()


func show_morning_prep(state: Dictionary) -> void:
	_ensure_ready_state()
	_morning_state = state.duplicate(true)
	_apply_morning_state(_morning_state)
	_current_view = "morning_prep"
	_morning_view.visible = true
	_evening_view.visible = false
	_set_overlay_visible(true)
	_refresh_morning_ui()
	_grab_initial_focus(_start_shift_button)


func show_evening_ledger(ledger: Dictionary) -> void:
	_ensure_ready_state()
	_evening_ledger = ledger.duplicate(true)
	_current_view = "evening_ledger"
	_morning_view.visible = false
	_evening_view.visible = true
	_set_overlay_visible(true)
	_refresh_evening_ui()
	_grab_initial_focus(_advance_day_button)


func hide_overlay() -> void:
	var was_open := _backdrop != null and _backdrop.visible
	_current_view = "hidden"
	if _backdrop != null:
		_backdrop.visible = false
		_backdrop.mouse_filter = Control.MOUSE_FILTER_IGNORE
	if was_open and _can_manage_cursor():
		if get_tree() == null or not get_tree().paused:
			Input.mouse_mode = Input.MOUSE_MODE_CAPTURED


func is_open() -> bool:
	return _backdrop != null and _backdrop.visible


func get_current_view() -> String:
	return _current_view


func set_target_altitude_m(alt_m: float) -> void:
	_target_altitude_m = clampf(alt_m, 500.0, 6500.0)
	_refresh_hover_ceiling_readout()
	_refresh_alt_preset_buttons()


func set_preview_payload_kg(payload_kg: float) -> void:
	_preview_payload_kg = maxf(payload_kg, 0.0)
	_refresh_hover_ceiling_readout()


func get_current_config() -> Dictionary:
	var spec := _get_spec(_selected_aircraft_id)
	var fuel_kg := spec.fuel_capacity_kg * _fuel_fraction if spec != null else 0.0
	return {
		"aircraft_id": _selected_aircraft_id,
		"rig_id": _selected_rig_id,
		"fuel_fraction": _fuel_fraction,
		"fuel_kg": fuel_kg,
		"target_altitude_m": _target_altitude_m,
		"payload_kg": _preview_payload_kg,
		"ai_routes": _ai_routes.duplicate(true),
		"hover_eval": compute_hover_evaluation(
			spec, _fuel_fraction, _selected_rig_id, _preview_payload_kg, _target_altitude_m
		),
	}


func compute_hover_evaluation(
	spec: HeliSpec,
	fuel_fraction: float,
	rig_id: String,
	payload_kg: float,
	target_alt_m: float
) -> Dictionary:
	if spec == null:
		return {
			"total_mass_kg": 0.0,
			"mtow_kg": 0.0,
			"over_mtow": false,
			"mtow_margin_kg": 0.0,
			"oge_ceiling_m": 0.0,
			"ige_ceiling_m": 0.0,
			"hover_margin_m": 0.0,
			"can_hover_oge": false,
			"can_hover_ige": false,
		}
	var clamped_fuel := clampf(fuel_fraction, 0.15, 1.0)
	var fuel_kg := spec.fuel_capacity_kg * clamped_fuel
	var rig_mass := _get_rig_mass_kg(rig_id)
	var total_mass := (
		spec.mass_empty_kg + DEFAULT_PILOT_MASS_KG + fuel_kg + rig_mass + maxf(payload_kg, 0.0)
	)
	var over_mtow := total_mass > spec.max_takeoff_weight_kg
	var oge_m := _solve_hover_ceiling_m(spec, total_mass, OGE_HOVER_AGL_M)
	var ige_m := _solve_hover_ceiling_m(spec, total_mass, IGE_HOVER_AGL_M)
	return {
		"total_mass_kg": total_mass,
		"mtow_kg": spec.max_takeoff_weight_kg,
		"over_mtow": over_mtow,
		"mtow_margin_kg": spec.max_takeoff_weight_kg - total_mass,
		"oge_ceiling_m": oge_m,
		"ige_ceiling_m": ige_m,
		"hover_margin_m": oge_m - target_alt_m,
		"can_hover_oge": (not over_mtow) and oge_m >= target_alt_m,
		"can_hover_ige": (not over_mtow) and ige_m >= target_alt_m,
	}


func _ensure_ready_state() -> void:
	if brand == null:
		brand = BrandCatalog.load_default()
	if _specs.is_empty():
		_load_specs()
	if _backdrop == null:
		_build_ui()


func _load_specs() -> void:
	_specs.clear()
	for ac_id in FLEET_ORDER:
		var path := "res://data/helicopters/%s.tres" % ac_id
		if ResourceLoader.exists(path):
			var res := ResourceLoader.load(path) as HeliSpec
			if res != null:
				_specs[ac_id] = res


func _get_spec(ac_id: String) -> HeliSpec:
	if _specs.has(ac_id):
		return _specs[ac_id] as HeliSpec
	if _specs.has("lama"):
		return _specs["lama"] as HeliSpec
	return null


func _set_overlay_visible(vis: bool) -> void:
	if _backdrop == null:
		return
	var was_open := _backdrop.visible
	_backdrop.visible = vis
	_backdrop.mouse_filter = Control.MOUSE_FILTER_STOP if vis else Control.MOUSE_FILTER_IGNORE
	if vis and not was_open and _can_manage_cursor():
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE


func _grab_initial_focus(ctrl: Control) -> void:
	if ctrl != null and ctrl.is_inside_tree() and not ctrl.disabled:
		ctrl.grab_focus()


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


func _apply_morning_state(state: Dictionary) -> void:
	_selected_aircraft_id = str(state.get("selected_aircraft_id", "lama"))
	if not _specs.has(_selected_aircraft_id):
		_selected_aircraft_id = "lama"
	_selected_rig_id = str(state.get("selected_rig_id", "belly_hook"))
	_fuel_fraction = clampf(float(state.get("fuel_fraction", 0.65)), 0.15, 1.0)
	_target_altitude_m = float(
		state.get("target_altitude_m", state.get("target_alt_m", 3300.0))
	)
	_preview_payload_kg = maxf(float(state.get("payload_kg", 0.0)), 0.0)

	_fleet_state.clear()
	_ai_routes.clear()
	var raw_fleet: Variant = state.get("fleet", {})
	if raw_fleet is Dictionary:
		var fleet_dict: Dictionary = raw_fleet
		for ac_id in FLEET_ORDER:
			var ship: Dictionary = fleet_dict.get(ac_id, {})
			_fleet_state[ac_id] = _normalize_ship_entry(ac_id, ship)
	elif raw_fleet is Array:
		for item in raw_fleet:
			if item is Dictionary:
				var ac_id := str(item.get("id", ""))
				if not ac_id.is_empty():
					_fleet_state[ac_id] = _normalize_ship_entry(ac_id, item)
	for ac_id in FLEET_ORDER:
		if not _fleet_state.has(ac_id):
			_fleet_state[ac_id] = _normalize_ship_entry(ac_id, {})
		var ship_norm: Dictionary = _fleet_state[ac_id]
		_ai_routes[ac_id] = str(ship_norm.get("assigned_route", "none"))


func _normalize_ship_entry(ac_id: String, raw: Dictionary) -> Dictionary:
	var owned := bool(raw.get("owned", ac_id == "lama"))
	var grounded := int(raw.get("grounded_days_remaining", raw.get("grounded_days", 0)))
	var airworthy := bool(raw.get("airworthy", owned and grounded <= 0))
	var purchasable := bool(raw.get("purchasable", not owned))
	var def_price := int(DEFAULT_PRICES.get(ac_id, 20000))
	var price_chf := int(raw.get("purchase_cost_chf", raw.get("price_chf", def_price)))
	var route := str(raw.get("assigned_route", raw.get("ai_route", "none")))
	return {
		"id": ac_id,
		"owned": owned,
		"grounded_days_remaining": grounded,
		"airworthy": airworthy,
		"purchasable": purchasable,
		"price_chf": price_chf,
		"assigned_route": route,
		"wear_hours": float(raw.get("wear_hours", 0.0)),
	}


func _get_rig_mass_kg(rig_id: String) -> float:
	var custom_masses: Variant = _morning_state.get("rig_masses", {})
	if custom_masses is Dictionary and custom_masses.has(rig_id):
		return float(custom_masses[rig_id])
	for rdef in RIG_DEFS:
		if str(rdef["id"]) == rig_id:
			return float(rdef["mass_kg"])
	return 25.0


func _solve_hover_ceiling_m(spec: HeliSpec, total_mass_kg: float, agl_m: float) -> float:
	var weight_n := total_mass_kg * Aerodynamics.GRAVITY_MPS2
	var low := 0.0
	var high := maxf(spec.service_ceiling_m, 1600.0)
	if Aerodynamics.compute_thrust_n(spec, low, 1.0, agl_m, 0.0, 0.0) < weight_n:
		return 0.0
	if Aerodynamics.compute_thrust_n(spec, high, 1.0, agl_m, 0.0, 0.0) >= weight_n:
		return high
	for _i in range(24):
		var mid := 0.5 * (low + high)
		var thrust := Aerodynamics.compute_thrust_n(spec, mid, 1.0, agl_m, 0.0, 0.0)
		if thrust >= weight_n:
			low = mid
		else:
			high = mid
	return low


func _refresh_morning_ui() -> void:
	var day_num := int(_morning_state.get("day_index", 1))
	var bal := int(_morning_state.get("balance_chf", 0))
	var rep: Dictionary = _morning_state.get("reputation", {})
	var tour := float(rep.get("tourism", 50.0))
	var constr := float(rep.get("construction", 50.0))
	var rescue := float(rep.get("rescue", 50.0))

	_title_label.text = "%s  —  MORNING HQ BRIEFING" % brand.company_name.to_upper()
	_company_sub_label.text = "%s  |  %s" % [brand.home_base_name, brand.attribution_text]
	_day_header_label.text = "DAY %d — OPERATIONS PREP" % day_num
	_balance_label.text = "Balance: CHF %d" % bal
	_reputation_label.text = (
		"Reputation:  Tourism %.0f  |  Construction/Huts %.0f  |  Alpine Rescue %.0f"
		% [tour, constr, rescue]
	)
	_weather_brief_label.text = _format_weather_brief(_morning_state.get("weather", {}))

	_refresh_fleet_rows()
	_refresh_rig_buttons()
	if _fuel_slider != null:
		_fuel_slider.set_value_no_signal(roundf(_fuel_fraction * 100.0))
	_refresh_alt_preset_buttons()
	_refresh_hover_ceiling_readout()
	_refresh_staff_and_upgrades()


func _format_weather_brief(weather_val: Variant) -> String:
	if weather_val is String and not String(weather_val).is_empty():
		return "%s Weather: %s" % [brand.home_base_name, String(weather_val)]
	var w: Dictionary = weather_val if weather_val is Dictionary else {}
	var wind_dir := int(w.get("wind_dir_deg", 235))
	var wind_kmh := float(w.get("wind_speed_kmh", 16.0))
	var temp_c := float(w.get("temp_c", 4.0))
	var vis_km := float(w.get("visibility_km", 24.0))
	var note := str(w.get("summary", "Clear alpine visibility, light ridge breeze."))
	return (
		"%s Weather: Wind %03d° @ %.0f km/h  |  OAT %.0f °C  |  Vis %.0f km  —  %s"
		% [brand.home_base_name, wind_dir, wind_kmh, temp_c, vis_km, note]
	)


func _refresh_fleet_rows() -> void:
	for ac_id in FLEET_ORDER:
		var ship: Dictionary = _fleet_state.get(ac_id, {})
		var owned := bool(ship.get("owned", false))
		var grounded := int(ship.get("grounded_days_remaining", 0))
		var airworthy := bool(ship.get("airworthy", owned and grounded <= 0))
		var purchasable := bool(ship.get("purchasable", not owned))
		var price := int(ship.get("price_chf", 0))
		var ac_name := brand.get_aircraft_name(ac_id)
		var reg := brand.get_registration(ac_id)
		var is_selected: bool = ac_id == _selected_aircraft_id

		var sel_btn: Button = _fleet_select_buttons.get(ac_id)
		if sel_btn != null:
			sel_btn.text = ("[%s]" % ac_name) if is_selected else ac_name
			sel_btn.disabled = not (owned and airworthy)

		var buy_btn: Button = _fleet_buy_buttons.get(ac_id)
		if buy_btn != null:
			buy_btn.visible = not owned
			buy_btn.disabled = not purchasable
			buy_btn.text = "Buy CHF %d" % price if purchasable else "Locked"

		var lbl: Label = _fleet_status_labels.get(ac_id)
		if lbl != null:
			if not owned:
				lbl.text = "%s — Not Owned" % reg
				lbl.add_theme_color_override("font_color", Color(0.65, 0.70, 0.78))
			elif grounded > 0:
				lbl.text = "%s — Workshop (%d d)" % [reg, grounded]
				lbl.add_theme_color_override("font_color", Color(0.98, 0.54, 0.36))
			elif is_selected:
				lbl.text = "%s — Active Ship" % reg
				lbl.add_theme_color_override("font_color", Color(0.55, 0.95, 0.65))
			else:
				lbl.text = "%s — Ready" % reg
				lbl.add_theme_color_override("font_color", Color(0.84, 0.90, 0.96))

		var ai_btn: Button = _ai_route_buttons.get(ac_id)
		if ai_btn != null:
			var route_kind := str(_ai_routes.get(ac_id, "none"))
			var route_lbl := str(AI_ROUTE_LABELS.get(route_kind, route_kind))
			ai_btn.disabled = not (owned and airworthy) or is_selected
			if is_selected:
				ai_btn.text = "%s: Player" % ac_name
			else:
				ai_btn.text = "%s: %s" % [ac_name, route_lbl]


func _refresh_rig_buttons() -> void:
	for rdef in RIG_DEFS:
		var rid := str(rdef["id"])
		var btn: Button = _rig_buttons.get(rid)
		if btn != null:
			var lbl := "%s (+%.0f kg)" % [str(rdef["label"]), float(rdef["mass_kg"])]
			btn.text = "[%s]" % lbl if rid == _selected_rig_id else lbl


func _refresh_alt_preset_buttons() -> void:
	for alt_m in ALTITUDE_PRESETS_M:
		var key := str(roundi(alt_m))
		var btn: Button = _alt_preset_buttons.get(key)
		if btn != null:
			var txt := "%d m" % roundi(alt_m)
			btn.text = "[%s]" % txt if is_equal_approx(_target_altitude_m, alt_m) else txt


func _refresh_hover_ceiling_readout() -> void:
	var spec := _get_spec(_selected_aircraft_id)
	if spec == null:
		return
	var fuel_kg := spec.fuel_capacity_kg * _fuel_fraction
	if _fuel_value_label != null:
		_fuel_value_label.text = (
			"Fuel Load: %d%% (%.0f / %.0f kg)"
			% [roundi(_fuel_fraction * 100.0), fuel_kg, spec.fuel_capacity_kg]
		)
	var eval := compute_hover_evaluation(
		spec, _fuel_fraction, _selected_rig_id, _preview_payload_kg, _target_altitude_m
	)
	var total_kg := float(eval["total_mass_kg"])
	var mtow_kg := float(eval["mtow_kg"])
	var oge_m := float(eval["oge_ceiling_m"])
	var ige_m := float(eval["ige_ceiling_m"])
	var over_mtow := bool(eval["over_mtow"])
	var ac_name := brand.get_aircraft_name(spec.id)

	if _hover_ceiling_label != null:
		_hover_ceiling_label.text = (
			"%s  |  Mass: %.0f / %.0f kg  |  OGE Ceiling: %d m  |  IGE Ceiling: %d m"
			% [ac_name, total_kg, mtow_kg, roundi(oge_m), roundi(ige_m)]
		)
	if _hover_warning_label != null:
		var margin_m := float(eval["hover_margin_m"])
		var target_i := roundi(_target_altitude_m)
		if over_mtow:
			_hover_warning_label.text = (
				"WARNING: OVER MTOW by %.0f kg — reduce fuel or cargo!"
				% (total_kg - mtow_kg)
			)
			_hover_warning_label.add_theme_color_override("font_color", Color(0.98, 0.34, 0.34))
		elif not bool(eval["can_hover_ige"]):
			_hover_warning_label.text = (
				"WARNING: Exceeds IGE & OGE ceilings at %d m target!" % target_i
			)
			_hover_warning_label.add_theme_color_override("font_color", Color(0.98, 0.34, 0.34))
		elif not bool(eval["can_hover_oge"]):
			_hover_warning_label.text = (
				"CAUTION: Above OGE ceiling at %d m (IGE hover only, -%d m)."
				% [target_i, roundi(-margin_m)]
			)
			_hover_warning_label.add_theme_color_override("font_color", Color(0.98, 0.72, 0.28))
		elif margin_m < 350.0:
			_hover_warning_label.text = (
				"CAUTION: Tight high-altitude OGE margin (+%d m at %d m)."
				% [roundi(margin_m), target_i]
			)
			_hover_warning_label.add_theme_color_override("font_color", Color(0.98, 0.84, 0.36))
		else:
			_hover_warning_label.text = (
				"MARGIN OK: +%d m OGE hover margin at %d m." % [roundi(margin_m), target_i]
			)
			_hover_warning_label.add_theme_color_override("font_color", Color(0.55, 0.94, 0.64))


func _refresh_staff_and_upgrades() -> void:
	var staff: Dictionary = _morning_state.get("staff", {})
	var pilots := int(staff.get("pilots", 1))
	var medics := int(staff.get("winch_medics", 1))
	var mechanics := int(staff.get("mechanics", 1))
	if _staff_summary_label != null:
		_staff_summary_label.text = (
			"Crew Roster: Pilots %d  |  Winch Medics %d  |  Mechanics %d"
			% [pilots, medics, mechanics]
		)
	var hire_costs: Dictionary = staff.get("hire_costs", {})
	for rdef in STAFF_ROLES:
		var rid := str(rdef["id"])
		var btn: Button = _hire_buttons.get(rid)
		if btn != null:
			var cost := int(hire_costs.get(rid, int(DEFAULT_HIRE_COSTS.get(rid, 1500))))
			btn.text = "Hire %s (CHF %d)" % [str(rdef["label"]), cost]

	var upgrades: Dictionary = _morning_state.get("upgrades", {})
	for udef in UPGRADE_DEFS:
		var uid := str(udef["id"])
		var ubtn: Button = _upgrade_buttons.get(uid)
		if ubtn != null:
			var udata: Dictionary = upgrades.get(uid, {})
			var lvl := int(udata.get("level", 1))
			var max_lvl := int(udata.get("max_level", 3))
			var cost := int(udata.get("cost_chf", 8000 * lvl))
			if lvl >= max_lvl:
				ubtn.text = "%s Lv.%d (MAX)" % [str(udef["label"]), lvl]
				ubtn.disabled = true
			else:
				ubtn.text = "%s Lv.%d -> %d (CHF %d)" % [
					str(udef["label"]), lvl, lvl + 1, cost
				]
				ubtn.disabled = false


func _refresh_evening_ui() -> void:
	var day_num := int(_evening_ledger.get("day_index", 1))
	var player_rev := int(
		_evening_ledger.get("player_contracts_chf", _evening_ledger.get("contract_revenue_chf", 0))
	)
	var ai_rev := int(
		_evening_ledger.get("ai_sorties_chf", _evening_ledger.get("ai_revenue_chf", 0))
	)
	var total_rev := int(_evening_ledger.get("total_revenue_chf", player_rev + ai_rev))

	var fuel_cost := int(_evening_ledger.get("fuel_cost_chf", 0))
	var maint_cost := int(
		_evening_ledger.get("maintenance_cost_chf", _evening_ledger.get("repair_cost_chf", 0))
	)
	var crash_cost := int(_evening_ledger.get("crash_deductible_chf", 0))
	var staff_cost := int(_evening_ledger.get("staff_salaries_chf", 0))
	var upkeep_cost := int(_evening_ledger.get("upkeep_chf", 0))
	var total_exp := int(
		_evening_ledger.get(
			"total_expenses_chf",
			fuel_cost + maint_cost + crash_cost + staff_cost + upkeep_cost
		)
	)
	var net := int(_evening_ledger.get("net_chf", total_rev - total_exp))
	var ending_bal := int(
		_evening_ledger.get("ending_balance_chf", _evening_ledger.get("balance_chf", 0))
	)

	_title_label.text = "%s  —  EVENING HQ LEDGER" % brand.company_name.to_upper()
	_company_sub_label.text = "%s  |  %s" % [brand.home_base_name, brand.attribution_text]
	_ledger_day_label.text = "END OF DAY %d — FINANCIAL & WORKSHOP SUMMARY" % day_num

	var rev_lines := PackedStringArray([
		"REVENUE:",
		"  Player Contracts:  +CHF %d" % player_rev,
		"  AI Crew Sorties:   +CHF %d" % ai_rev,
		"  Total Revenue:     +CHF %d" % total_rev,
	])
	var items: Variant = _evening_ledger.get("revenue_items", [])
	if items is Array and not items.is_empty():
		for item in items.slice(0, 4):
			if item is Dictionary:
				rev_lines.append(
					"    - %s: +CHF %d"
					% [str(item.get("label", "Sortie")), int(item.get("amount_chf", 0))]
				)
	_ledger_revenue_label.text = "\n".join(rev_lines)

	_ledger_expenses_label.text = (
		"EXPENSES:\n"
		+ "  Aviation Fuel:          -CHF %d\n" % fuel_cost
		+ "  Maintenance Wear:       -CHF %d\n" % maint_cost
		+ "  Crash / Deductible:     -CHF %d\n" % crash_cost
		+ "  Staff Salaries:         -CHF %d\n" % staff_cost
		+ "  Base & Loan Upkeep:     -CHF %d\n" % upkeep_cost
		+ "  Total Expenses:         -CHF %d" % total_exp
	)

	var net_sign := "+" if net >= 0 else "-"
	_ledger_net_label.text = (
		"Net Day Result: %sCHF %d    |    New Company Balance: CHF %d"
		% [net_sign, absi(net), ending_bal]
	)
	_ledger_net_label.add_theme_color_override(
		"font_color",
		Color(0.55, 0.94, 0.64) if net >= 0 else Color(0.98, 0.42, 0.42)
	)

	var rep_deltas: Dictionary = _evening_ledger.get("reputation_deltas", {})
	_ledger_rep_label.text = (
		"Reputation Delta:  Tourism %+.1f  |  Construction/Huts %+.1f  |  Alpine Rescue %+.1f"
		% [
			float(rep_deltas.get("tourism", 0.0)),
			float(rep_deltas.get("construction", 0.0)),
			float(rep_deltas.get("rescue", 0.0)),
		]
	)
	_ledger_workshop_label.text = _format_workshop_progress(_evening_ledger)


func _format_workshop_progress(ledger: Dictionary) -> String:
	var lines := PackedStringArray(["WORKSHOP & HANGAR PROGRESS:"])
	var completed: Variant = ledger.get("repairs_completed", [])
	if completed is Array and not completed.is_empty():
		var names := PackedStringArray()
		for ac_id in completed:
			names.append(brand.get_aircraft_name(str(ac_id)))
		lines.append("  Returned to Service: %s" % ", ".join(names))
	var grounded: Variant = ledger.get("grounded_ships", {})
	if grounded is Dictionary and not grounded.is_empty():
		for ac_id in grounded.keys():
			var days := int(grounded[ac_id])
			lines.append(
				"  %s: %d repair day(s) remaining"
				% [brand.get_aircraft_name(str(ac_id)), days]
			)
	elif lines.size() == 1:
		lines.append("  All owned aircraft airworthy on the flight line.")
	return "\n".join(lines)


func _on_aircraft_select_pressed(ac_id: String) -> void:
	_selected_aircraft_id = ac_id
	_refresh_fleet_rows()
	_refresh_hover_ceiling_readout()
	aircraft_selected.emit(ac_id)


func _on_rig_pressed(rig_id: String) -> void:
	_selected_rig_id = rig_id
	_refresh_rig_buttons()
	_refresh_hover_ceiling_readout()
	rig_selected.emit(rig_id)


func _on_fuel_slider_changed(pct_value: float) -> void:
	_fuel_fraction = clampf(pct_value / 100.0, 0.15, 1.0)
	_refresh_hover_ceiling_readout()
	fuel_fraction_changed.emit(_fuel_fraction)


func _on_ai_route_pressed(ac_id: String) -> void:
	var cur := str(_ai_routes.get(ac_id, "none"))
	var next_idx := (AI_ROUTE_CYCLE.find(cur) + 1) % AI_ROUTE_CYCLE.size()
	var next_route := str(AI_ROUTE_CYCLE[next_idx])
	_ai_routes[ac_id] = next_route
	_refresh_fleet_rows()
	ai_route_assigned.emit(ac_id, next_route)


func _build_ui() -> void:
	_backdrop = ColorRect.new()
	_backdrop.name = "HqOverlayBackdrop"
	_backdrop.color = Color(0.03, 0.05, 0.08, 0.78)
	_backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_backdrop.process_mode = Node.PROCESS_MODE_ALWAYS
	add_child(_backdrop)

	var center := CenterContainer.new()
	center.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_backdrop.add_child(center)

	_panel = PanelContainer.new()
	_panel.name = "HqOverlayPanel"
	_panel.custom_minimum_size = Vector2(1060, 620)
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.08, 0.10, 0.14, 0.96)
	style.border_color = brand.primary_red
	style.set_border_width_all(3)
	style.set_corner_radius_all(10)
	style.set_content_margin_all(18)
	_panel.add_theme_stylebox_override("panel", style)
	center.add_child(_panel)

	var root_vbox := VBoxContainer.new()
	root_vbox.add_theme_constant_override("separation", 10)
	_panel.add_child(root_vbox)

	_build_header(root_vbox)

	var scroll := ScrollContainer.new()
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.custom_minimum_size = Vector2(1020, 520)
	root_vbox.add_child(scroll)

	var content_holder := VBoxContainer.new()
	content_holder.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	content_holder.add_theme_constant_override("separation", 10)
	scroll.add_child(content_holder)

	_morning_view = VBoxContainer.new()
	_morning_view.name = "MorningPrepView"
	_morning_view.add_theme_constant_override("separation", 10)
	content_holder.add_child(_morning_view)
	_build_morning_view(_morning_view)

	_evening_view = VBoxContainer.new()
	_evening_view.name = "EveningLedgerView"
	_evening_view.add_theme_constant_override("separation", 12)
	content_holder.add_child(_evening_view)
	_build_evening_view(_evening_view)


func _build_header(parent: VBoxContainer) -> void:
	var header_row := HBoxContainer.new()
	header_row.add_theme_constant_override("separation", 12)
	parent.add_child(header_row)

	_title_label = Label.new()
	_title_label.name = "HqTitleLabel"
	_title_label.add_theme_font_size_override("font_size", 20)
	_title_label.add_theme_color_override("font_color", brand.secondary_white)
	_title_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	header_row.add_child(_title_label)

	_company_sub_label = Label.new()
	_company_sub_label.name = "HqSubtitleLabel"
	_company_sub_label.add_theme_font_size_override("font_size", 13)
	_company_sub_label.add_theme_color_override("font_color", Color(0.72, 0.80, 0.88))
	header_row.add_child(_company_sub_label)


func _build_morning_view(parent: VBoxContainer) -> void:
	var top_bar := HBoxContainer.new()
	top_bar.add_theme_constant_override("separation", 16)
	parent.add_child(top_bar)

	_day_header_label = _make_info_label("DayHeaderLabel", 15, Color(0.98, 0.86, 0.42))
	_day_header_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	top_bar.add_child(_day_header_label)

	_balance_label = _make_info_label("BalanceLabel", 15, Color(0.55, 0.94, 0.64))
	top_bar.add_child(_balance_label)

	_reputation_label = _make_info_label("ReputationLabel", 13, Color(0.82, 0.90, 0.96))
	parent.add_child(_reputation_label)

	_weather_brief_label = _make_info_label("WeatherBriefLabel", 13, Color(0.74, 0.88, 0.92))
	parent.add_child(_weather_brief_label)

	var cols := HBoxContainer.new()
	cols.add_theme_constant_override("separation", 18)
	parent.add_child(cols)

	var left_col := VBoxContainer.new()
	left_col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	left_col.add_theme_constant_override("separation", 8)
	cols.add_child(left_col)

	var right_col := VBoxContainer.new()
	right_col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	right_col.add_theme_constant_override("separation", 8)
	cols.add_child(right_col)

	_build_fleet_section(left_col)
	_build_rig_and_fuel_section(left_col)
	_build_staff_and_upgrades_section(right_col)

	var action_row := HBoxContainer.new()
	action_row.add_theme_constant_override("separation", 12)
	parent.add_child(action_row)

	_start_shift_button = _make_button("StartShiftButton", "Start Operating Shift")
	_start_shift_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_start_shift_button.pressed.connect(
		func() -> void: start_shift_requested.emit(get_current_config())
	)
	action_row.add_child(_start_shift_button)

	_free_flight_button = _make_button("FreeFlightButton", "Free Flight / Training")
	_free_flight_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_free_flight_button.pressed.connect(func() -> void: free_flight_requested.emit())
	action_row.add_child(_free_flight_button)


func _build_fleet_section(parent: VBoxContainer) -> void:
	parent.add_child(_make_section_label("FLEET HANGAR & WORKSHOP BAYS"))
	for ac_id in FLEET_ORDER:
		var row := HBoxContainer.new()
		row.add_theme_constant_override("separation", 6)
		parent.add_child(row)

		var sel_btn := _make_button("FleetSelect_%s" % ac_id, ac_id)
		sel_btn.custom_minimum_size = Vector2(150, 30)
		sel_btn.pressed.connect(func() -> void: _on_aircraft_select_pressed(ac_id))
		row.add_child(sel_btn)
		_fleet_select_buttons[ac_id] = sel_btn

		var buy_btn := _make_button("FleetBuy_%s" % ac_id, "Buy")
		buy_btn.custom_minimum_size = Vector2(115, 30)
		buy_btn.pressed.connect(func() -> void: aircraft_purchase_requested.emit(ac_id))
		row.add_child(buy_btn)
		_fleet_buy_buttons[ac_id] = buy_btn

		var status_lbl := _make_info_label("FleetStatusLabel_%s" % ac_id, 12, Color(0.84, 0.90, 0.96))
		status_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		row.add_child(status_lbl)
		_fleet_status_labels[ac_id] = status_lbl


func _build_rig_and_fuel_section(parent: VBoxContainer) -> void:
	parent.add_child(_make_section_label("MISSION RIGGING"))
	var rig_grid := GridContainer.new()
	rig_grid.columns = 2
	rig_grid.add_theme_constant_override("h_separation", 6)
	rig_grid.add_theme_constant_override("v_separation", 6)
	parent.add_child(rig_grid)
	for rdef in RIG_DEFS:
		var rid := str(rdef["id"])
		var btn := _make_button("RigButton_%s" % rid, str(rdef["label"]))
		btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		btn.pressed.connect(func() -> void: _on_rig_pressed(rid))
		rig_grid.add_child(btn)
		_rig_buttons[rid] = btn

	parent.add_child(_make_section_label("FUEL LOAD & HOVER CEILING CALCULATOR"))
	_fuel_value_label = _make_info_label("FuelValueLabel", 13, Color(0.90, 0.94, 0.98))
	parent.add_child(_fuel_value_label)

	_fuel_slider = HSlider.new()
	_fuel_slider.name = "FuelSlider"
	_fuel_slider.min_value = 15.0
	_fuel_slider.max_value = 100.0
	_fuel_slider.step = 1.0
	_fuel_slider.value = 65.0
	_fuel_slider.focus_mode = Control.FOCUS_ALL
	_fuel_slider.value_changed.connect(_on_fuel_slider_changed)
	parent.add_child(_fuel_slider)

	var alt_row := HBoxContainer.new()
	alt_row.add_theme_constant_override("separation", 6)
	parent.add_child(alt_row)
	for alt_m in ALTITUDE_PRESETS_M:
		var alt_key := str(roundi(alt_m))
		var abtn := _make_button("AltPreset_%s" % alt_key, "%s m" % alt_key)
		abtn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		var preset_val := float(alt_m)
		abtn.pressed.connect(func() -> void: set_target_altitude_m(preset_val))
		alt_row.add_child(abtn)
		_alt_preset_buttons[alt_key] = abtn

	_hover_ceiling_label = _make_info_label("HoverCeilingLabel", 13, Color(0.84, 0.92, 0.98))
	parent.add_child(_hover_ceiling_label)

	_hover_warning_label = _make_info_label("HoverWarningLabel", 13, Color(0.55, 0.94, 0.64))
	parent.add_child(_hover_warning_label)


func _build_staff_and_upgrades_section(parent: VBoxContainer) -> void:
	parent.add_child(_make_section_label("STAFF ROSTER & HIRING"))
	_staff_summary_label = _make_info_label("StaffSummaryLabel", 13, Color(0.84, 0.90, 0.96))
	parent.add_child(_staff_summary_label)

	for rdef in STAFF_ROLES:
		var role_id := str(rdef["id"])
		var hbtn := _make_button("HireButton_%s" % role_id, "Hire %s" % str(rdef["label"]))
		hbtn.pressed.connect(func() -> void: staff_hire_requested.emit(role_id))
		parent.add_child(hbtn)
		_hire_buttons[role_id] = hbtn

	parent.add_child(_make_section_label("AI CREW ROUTE ASSIGNMENTS"))
	for ac_id in FLEET_ORDER:
		var abtn := _make_button("AiRouteButton_%s" % ac_id, ac_id)
		abtn.pressed.connect(func() -> void: _on_ai_route_pressed(ac_id))
		parent.add_child(abtn)
		_ai_route_buttons[ac_id] = abtn

	parent.add_child(_make_section_label("HELIPORT UPGRADES"))
	var up_grid := GridContainer.new()
	up_grid.columns = 2
	up_grid.add_theme_constant_override("h_separation", 6)
	up_grid.add_theme_constant_override("v_separation", 6)
	parent.add_child(up_grid)
	for udef in UPGRADE_DEFS:
		var uid := str(udef["id"])
		var ubtn := _make_button("UpgradeButton_%s" % uid, str(udef["label"]))
		ubtn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		ubtn.pressed.connect(func() -> void: upgrade_requested.emit(uid))
		up_grid.add_child(ubtn)
		_upgrade_buttons[uid] = ubtn


func _build_evening_view(parent: VBoxContainer) -> void:
	_ledger_day_label = _make_info_label("LedgerDayLabel", 16, Color(0.98, 0.86, 0.42))
	parent.add_child(_ledger_day_label)

	var ledger_cols := HBoxContainer.new()
	ledger_cols.add_theme_constant_override("separation", 20)
	parent.add_child(ledger_cols)

	_ledger_revenue_label = _make_info_label("LedgerRevenueLabel", 14, Color(0.68, 0.94, 0.76))
	_ledger_revenue_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ledger_cols.add_child(_ledger_revenue_label)

	_ledger_expenses_label = _make_info_label("LedgerExpensesLabel", 14, Color(0.96, 0.72, 0.68))
	_ledger_expenses_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ledger_cols.add_child(_ledger_expenses_label)

	_ledger_net_label = _make_info_label("LedgerNetLabel", 16, Color(0.96, 0.96, 0.98))
	parent.add_child(_ledger_net_label)

	_ledger_rep_label = _make_info_label("LedgerRepLabel", 14, Color(0.82, 0.90, 0.96))
	parent.add_child(_ledger_rep_label)

	_ledger_workshop_label = _make_info_label("LedgerWorkshopLabel", 14, Color(0.86, 0.88, 0.92))
	parent.add_child(_ledger_workshop_label)

	_advance_day_button = _make_button("AdvanceDayButton", "Advance to Next Day")
	_advance_day_button.custom_minimum_size = Vector2(260, 40)
	_advance_day_button.pressed.connect(func() -> void: advance_day_requested.emit())
	parent.add_child(_advance_day_button)


func _make_section_label(text_val: String) -> Label:
	var lbl := Label.new()
	lbl.text = text_val
	lbl.add_theme_font_size_override("font_size", 12)
	lbl.add_theme_color_override("font_color", Color(0.94, 0.45, 0.47))
	return lbl


func _make_info_label(node_name: String, font_size: int, color: Color) -> Label:
	var lbl := Label.new()
	lbl.name = node_name
	lbl.add_theme_font_size_override("font_size", font_size)
	lbl.add_theme_color_override("font_color", color)
	lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	return lbl


func _make_button(btn_name: String, label_text: String) -> Button:
	var btn := Button.new()
	btn.name = btn_name
	btn.text = label_text
	btn.focus_mode = Control.FOCUS_ALL
	btn.custom_minimum_size = Vector2(0, 32)
	return btn
