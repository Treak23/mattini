class_name HqShiftOverlay
extends CanvasLayer
## M5 Left-Docked 3-Tab HQ Operations Deck & Evening Ledger overlay (SPEC §8, §9, §10).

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
signal stage_tab_changed(tab_id: String)
signal season_selected(season_id: String)
signal contract_selected(contract_id: String)
signal rush_repair_requested(aircraft_id: String)
signal overlay_closed

const FLEET_ORDER: Array[String] = ["lama", "h125", "h130", "bell429"]
const DEFAULT_PRICES := {"lama": 0, "h125": 18500, "h130": 26000, "bell429": 44000}
const DEFAULT_HIRE_COSTS := {"pilot": 1800, "winch_medic": 1400, "mechanic": 1200}
const RIG_DEFS := [
	{"id": "vip", "label": "VIP Cabin", "mass_kg": 45.0},
	{"id": "belly_hook", "label": "Belly Hook", "mass_kg": 25.0},
	{"id": "belly_longline", "label": "Belly Longline", "mass_kg": 65.0},
	{"id": "side_hoist", "label": "EMS Side Hoist", "mass_kg": 95.0},
	{"id": "ski_basket", "label": "Ski Basket", "mass_kg": 40.0},
]
const SEASON_DEFS := [
	{"id": "auto_career", "label": "Auto Career"}, {"id": "summer_autumn", "label": "Summer / Autumn"},
	{"id": "early_winter", "label": "Early Winter"}, {"id": "deep_winter", "label": "Deep Winter"},
]
const TAB_DEFS := [
	{"id": "loadout", "name": "ApronTabButton", "label": "Apron & Rig"},
	{"id": "contracts", "name": "ContractsTabButton", "label": "Contracts"},
	{"id": "hangar", "name": "HangarTabButton", "label": "Hangar & Crew"},
]
const TAB_ORDER: Array[String] = ["loadout", "contracts", "hangar"]
const STAFF_ROLES := [
	{"id": "pilot", "label": "Pilot"}, {"id": "winch_medic", "label": "Winch Medic"},
	{"id": "mechanic", "label": "Mechanic"},
]
const UPGRADE_DEFS := [
	{"id": "hangar_bays", "label": "Hangar Bays"}, {"id": "fuel_depot", "label": "Fuel Depot"},
	{"id": "workshop", "label": "Workshop"}, {"id": "weather_station", "label": "Weather Station"},
]
const AI_ROUTE_CYCLE := ["none", "tourism", "cargo", "rescue_standby"]
const AI_ROUTE_LABELS := {
	"none": "Idle", "tourism": "Tourism", "cargo": "Cargo", "rescue_standby": "Rescue Standby",
}
const ALTITUDE_PRESETS_M := [1620.0, 2800.0, 3300.0, 4478.0]
const DEFAULT_PILOT_MASS_KG := 85.0
const IGE_HOVER_AGL_M := 2.0
const OGE_HOVER_AGL_M := 50.0
const RUSH_REPAIR_DAY_COST_CHF := 2500

var brand: BrandCatalog = null
var _specs: Dictionary = {}
var _current_view: String = "hidden"
var _active_tab_id: String = "loadout"
var _morning_state: Dictionary = {}
var _evening_ledger: Dictionary = {}
var _selected_aircraft_id: String = "lama"
var _selected_rig_id: String = "belly_hook"
var _selected_season_id: String = "auto_career"
var _selected_contract_id: String = ""
var _fuel_fraction: float = 0.65
var _target_altitude_m: float = 3300.0
var _preview_payload_kg: float = 0.0
var _fleet_state: Dictionary = {}
var _ai_routes: Dictionary = {}
var _contracts: Array[Dictionary] = []

var _backdrop: ColorRect
var _panel: PanelContainer
var _morning_view: VBoxContainer
var _evening_view: VBoxContainer
var _fuel_slider: HSlider
var _hover_ceiling_bar: ProgressBar
var _contracts_list_box: VBoxContainer
var _start_shift_button: Button
var _advance_day_button: Button
var _lbl: Dictionary = {}
var _btns: Dictionary = {
	"tab": {}, "sel": {}, "buy": {}, "rush": {}, "ai": {},
	"rig": {}, "season": {}, "alt": {}, "hire": {}, "upg": {},
}
var _tab_contents: Dictionary = {}
var _fleet_status_labels: Dictionary = {}
var _hangar_status_labels: Dictionary = {}
var _contract_cards: Dictionary = {}


func _init() -> void:
	layer = 8
	process_mode = Node.PROCESS_MODE_ALWAYS


func _ready() -> void:
	layer = 8
	process_mode = Node.PROCESS_MODE_ALWAYS
	ControllerSettings.ensure_ui_joypad_navigation()
	_ensure_ready_state()
	hide_overlay()


func _unhandled_input(event: InputEvent) -> void:
	if not is_open() or _current_view != "morning_prep" or event.is_echo():
		return
	var dir := -1 if InputMap.has_action("yaw_left") and event.is_action_pressed("yaw_left") else 0
	if dir == 0 and InputMap.has_action("yaw_right") and event.is_action_pressed("yaw_right"):
		dir = 1
	if dir != 0:
		set_active_tab(TAB_ORDER[wrapi(maxi(TAB_ORDER.find(_active_tab_id), 0) + dir, 0, 3)])
		if get_viewport() != null:
			get_viewport().set_input_as_handled()


func show_morning_prep(state: Dictionary) -> void:
	_ensure_ready_state()
	_morning_state = state.duplicate(true)
	_apply_morning_state(_morning_state)
	_current_view = "morning_prep"
	_morning_view.visible = true
	_evening_view.visible = false
	_set_overlay_visible(true)
	set_active_tab(_active_tab_id if _active_tab_id in TAB_ORDER else "loadout")
	_refresh_morning_ui()
	if _start_shift_button != null and _start_shift_button.is_inside_tree():
		_start_shift_button.grab_focus()


func show_evening_ledger(ledger: Dictionary) -> void:
	_ensure_ready_state()
	_evening_ledger = ledger.duplicate(true)
	_current_view = "evening_ledger"
	_morning_view.visible = false
	_evening_view.visible = true
	_set_overlay_visible(true)
	_refresh_evening_ui()
	if _advance_day_button != null and _advance_day_button.is_inside_tree():
		_advance_day_button.grab_focus()


func hide_overlay() -> void:
	var was_open := _backdrop != null and _backdrop.visible
	_current_view = "hidden"
	if _backdrop != null:
		_backdrop.visible = false
		_backdrop.mouse_filter = Control.MOUSE_FILTER_IGNORE
	if _panel != null:
		_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	if was_open and _can_manage_cursor() and (get_tree() == null or not get_tree().paused):
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	if was_open:
		overlay_closed.emit()


func is_open() -> bool:
	return _backdrop != null and _backdrop.visible


func get_current_view() -> String:
	return _current_view


func set_active_tab(tab_id: String) -> void:
	if not (tab_id in TAB_ORDER):
		tab_id = "loadout"
	var changed := tab_id != _active_tab_id
	_active_tab_id = tab_id
	for tdef in TAB_DEFS:
		var tid := str(tdef["id"])
		var content: Control = _tab_contents.get(tid)
		if content != null:
			content.visible = tid == _active_tab_id
		var tbtn: Button = _btns["tab"].get(tid)
		if tbtn != null:
			var txt := str(tdef["label"])
			tbtn.text = ("[%s]" % txt) if tid == _active_tab_id else txt
	if changed or is_open():
		stage_tab_changed.emit(_active_tab_id)


func get_active_tab() -> String:
	return _active_tab_id


func set_available_contracts(contracts: Array) -> void:
	_ensure_ready_state()
	_contracts.clear()
	for raw in contracts:
		if raw is Dictionary:
			_contracts.append((raw as Dictionary).duplicate(true))
	var found := false
	for c in _contracts:
		if str(c.get("contract_id", "")) == _selected_contract_id:
			found = true
			break
	if not found:
		_selected_contract_id = (
			str(_contracts[0].get("contract_id", "")) if not _contracts.is_empty() else ""
		)
	_rebuild_contract_cards()
	_refresh_contract_card_badges()


func set_season_id(season_id: String) -> void:
	for sdef in SEASON_DEFS:
		if str(sdef["id"]) == season_id:
			_selected_season_id = season_id
			_refresh_choice_buttons()
			return


func get_season_id() -> String:
	return _selected_season_id


func set_target_altitude_m(alt_m: float) -> void:
	_target_altitude_m = clampf(alt_m, 500.0, 6500.0)
	_refresh_hover_ceiling_readout()
	_refresh_choice_buttons()


func set_preview_payload_kg(payload_kg: float) -> void:
	_preview_payload_kg = maxf(payload_kg, 0.0)
	_refresh_hover_ceiling_readout()


func get_current_config() -> Dictionary:
	var spec := _get_spec(_selected_aircraft_id)
	return {
		"aircraft_id": _selected_aircraft_id, "rig_id": _selected_rig_id,
		"season_id": _selected_season_id, "selected_contract_id": _selected_contract_id,
		"fuel_fraction": _fuel_fraction,
		"fuel_kg": spec.fuel_capacity_kg * _fuel_fraction if spec != null else 0.0,
		"target_altitude_m": _target_altitude_m, "payload_kg": _preview_payload_kg,
		"ai_routes": _ai_routes.duplicate(true),
		"hover_eval": compute_hover_evaluation(
			spec, _fuel_fraction, _selected_rig_id, _preview_payload_kg, _target_altitude_m
		),
	}


func compute_hover_evaluation(
	spec: HeliSpec, fuel_fraction: float, rig_id: String, payload_kg: float, target_alt_m: float
) -> Dictionary:
	if spec == null:
		return {
			"total_mass_kg": 0.0, "mtow_kg": 0.0, "over_mtow": false, "mtow_margin_kg": 0.0,
			"oge_ceiling_m": 0.0, "ige_ceiling_m": 0.0, "hover_margin_m": 0.0,
			"can_hover_oge": false, "can_hover_ige": false,
		}
	var fuel_kg := spec.fuel_capacity_kg * clampf(fuel_fraction, 0.15, 1.0)
	var total_mass := (
		spec.mass_empty_kg + DEFAULT_PILOT_MASS_KG + fuel_kg
		+ _get_rig_mass_kg(rig_id) + maxf(payload_kg, 0.0)
	)
	var over_mtow := total_mass > spec.max_takeoff_weight_kg
	var oge_m := _solve_hover_ceiling_m(spec, total_mass, OGE_HOVER_AGL_M)
	var ige_m := _solve_hover_ceiling_m(spec, total_mass, IGE_HOVER_AGL_M)
	return {
		"total_mass_kg": total_mass, "mtow_kg": spec.max_takeoff_weight_kg,
		"over_mtow": over_mtow, "mtow_margin_kg": spec.max_takeoff_weight_kg - total_mass,
		"oge_ceiling_m": oge_m, "ige_ceiling_m": ige_m, "hover_margin_m": oge_m - target_alt_m,
		"can_hover_oge": (not over_mtow) and oge_m >= target_alt_m,
		"can_hover_ige": (not over_mtow) and ige_m >= target_alt_m,
	}


func _ensure_ready_state() -> void:
	if brand == null:
		brand = BrandCatalog.load_default()
	if _specs.is_empty():
		for ac_id in FLEET_ORDER:
			var path := "res://data/helicopters/%s.tres" % ac_id
			if ResourceLoader.exists(path):
				var res := ResourceLoader.load(path) as HeliSpec
				if res != null:
					_specs[ac_id] = res
	if _backdrop == null:
		_build_ui()


func _get_spec(ac_id: String) -> HeliSpec:
	return _specs.get(ac_id, _specs.get("lama", null)) as HeliSpec


func _set_overlay_visible(vis: bool) -> void:
	if _backdrop == null:
		return
	var was_open := _backdrop.visible
	_backdrop.visible = vis
	_backdrop.mouse_filter = Control.MOUSE_FILTER_IGNORE
	if _panel != null:
		_panel.mouse_filter = Control.MOUSE_FILTER_STOP if vis else Control.MOUSE_FILTER_IGNORE
	if vis and not was_open and _can_manage_cursor():
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE


func _can_manage_cursor() -> bool:
	if DisplayServer.get_name() == "headless":
		return false
	var tree := get_tree()
	if tree != null and tree.root != null and tree.root.get_node_or_null("GutRunner") != null:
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
	if state.has("season_id"):
		set_season_id(str(state.get("season_id", "auto_career")))
	if state.has("selected_contract_id"):
		_selected_contract_id = str(state.get("selected_contract_id", ""))
	_fuel_fraction = clampf(float(state.get("fuel_fraction", 0.65)), 0.15, 1.0)
	_target_altitude_m = float(state.get("target_altitude_m", state.get("target_alt_m", 3300.0)))
	_preview_payload_kg = maxf(float(state.get("payload_kg", 0.0)), 0.0)
	_fleet_state.clear()
	_ai_routes.clear()
	var raw_fleet: Variant = state.get("fleet", {})
	if raw_fleet is Dictionary:
		for ac_id in FLEET_ORDER:
			_fleet_state[ac_id] = _normalize_ship(ac_id, (raw_fleet as Dictionary).get(ac_id, {}))
	elif raw_fleet is Array:
		for item in raw_fleet:
			if item is Dictionary and not str(item.get("id", "")).is_empty():
				_fleet_state[str(item.get("id", ""))] = _normalize_ship(str(item.get("id", "")), item)
	for ac_id in FLEET_ORDER:
		if not _fleet_state.has(ac_id):
			_fleet_state[ac_id] = _normalize_ship(ac_id, {})
		_ai_routes[ac_id] = str((_fleet_state[ac_id] as Dictionary).get("assigned_route", "none"))
	if state.has("contracts") and state["contracts"] is Array:
		set_available_contracts(state["contracts"] as Array)


func _normalize_ship(ac_id: String, raw: Dictionary) -> Dictionary:
	var owned := bool(raw.get("owned", ac_id == "lama"))
	var grounded := int(raw.get("grounded_days_remaining", raw.get("grounded_days", 0)))
	var def_price := int(DEFAULT_PRICES.get(ac_id, 20000))
	return {
		"id": ac_id, "owned": owned, "grounded_days_remaining": grounded,
		"airworthy": bool(raw.get("airworthy", owned and grounded <= 0)),
		"purchasable": bool(raw.get("purchasable", not owned)),
		"price_chf": int(raw.get("purchase_cost_chf", raw.get("price_chf", def_price))),
		"assigned_route": str(raw.get("assigned_route", raw.get("ai_route", "none"))),
		"wear_hours": float(raw.get("wear_hours", 0.0)),
		"rush_repair_cost_chf": int(
			raw.get("rush_repair_cost_chf", maxi(grounded, 1) * RUSH_REPAIR_DAY_COST_CHF)
		),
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
		if Aerodynamics.compute_thrust_n(spec, mid, 1.0, agl_m, 0.0, 0.0) >= weight_n:
			low = mid
		else:
			high = mid
	return low


func _refresh_morning_ui() -> void:
	var rep: Dictionary = _morning_state.get("reputation", {})
	(_lbl["title"] as Label).text = "%s  —  MORNING HQ BRIEFING" % brand.company_name.to_upper()
	(_lbl["sub"] as Label).text = "%s  |  %s" % [brand.home_base_name, brand.attribution_text]
	(_lbl["day"] as Label).text = "DAY %d — OPERATIONS PREP" % int(_morning_state.get("day_index", 1))
	(_lbl["bal"] as Label).text = "Balance: CHF %d" % int(_morning_state.get("balance_chf", 0))
	(_lbl["rep"] as Label).text = (
		"Reputation:  Tourism %.0f  |  Construction/Huts %.0f  |  Alpine Rescue %.0f"
		% [float(rep.get("tourism", 50.0)), float(rep.get("construction", 50.0)),
		float(rep.get("rescue", 50.0))]
	)
	(_lbl["weather"] as Label).text = _format_weather_brief(_morning_state.get("weather", {}))
	_refresh_fleet_rows()
	_refresh_choice_buttons()
	if _fuel_slider != null:
		_fuel_slider.set_value_no_signal(roundf(_fuel_fraction * 100.0))
	_refresh_hover_ceiling_readout()
	_refresh_contract_card_badges()
	_refresh_staff_and_upgrades()


func _format_weather_brief(weather_val: Variant) -> String:
	if weather_val is String and not String(weather_val).is_empty():
		return "%s Weather: %s" % [brand.home_base_name, String(weather_val)]
	var w: Dictionary = weather_val if weather_val is Dictionary else {}
	return "%s Weather: Wind %03d° @ %.0f km/h  |  OAT %.0f °C  |  Vis %.0f km  —  %s" % [
		brand.home_base_name, int(w.get("wind_dir_deg", 235)),
		float(w.get("wind_speed_kmh", 16.0)), float(w.get("temp_c", 4.0)),
		float(w.get("visibility_km", 24.0)),
		str(w.get("summary", "Clear alpine visibility, light ridge breeze.")),
	]


func _refresh_fleet_rows() -> void:
	for ac_id in FLEET_ORDER:
		var ship: Dictionary = _fleet_state.get(ac_id, {})
		var owned := bool(ship.get("owned", false))
		var grounded := int(ship.get("grounded_days_remaining", 0))
		var airworthy := bool(ship.get("airworthy", owned and grounded <= 0))
		var purchasable := bool(ship.get("purchasable", not owned))
		var ac_name := brand.get_aircraft_name(ac_id)
		var reg := brand.get_registration(ac_id)
		var is_sel: bool = ac_id == _selected_aircraft_id
		var sel_btn: Button = _btns["sel"].get(ac_id)
		if sel_btn != null:
			sel_btn.text = ("[%s]" % ac_name) if is_sel else ac_name
			sel_btn.disabled = not (owned and airworthy)
		var buy_btn: Button = _btns["buy"].get(ac_id)
		if buy_btn != null:
			buy_btn.visible = not owned
			buy_btn.disabled = not purchasable
			buy_btn.text = "Buy CHF %d" % int(ship.get("price_chf", 0)) if purchasable else "Locked"
		var rush_btn: Button = _btns["rush"].get(ac_id)
		if rush_btn != null:
			rush_btn.visible = owned and grounded > 0
			rush_btn.disabled = not rush_btn.visible
			rush_btn.text = "Rush (CHF %d)" % int(ship.get("rush_repair_cost_chf", 2500))
		var st_txt := "%s — %s" % [reg, (
			"Not Owned" if not owned else (
				"Workshop (%d d)" % grounded if grounded > 0
				else ("Active Ship" if is_sel else "Ready")
			)
		)]
		var st_col := (
			Color(0.65, 0.70, 0.78) if not owned else (
				Color(0.98, 0.54, 0.36) if grounded > 0 else (
					Color(0.55, 0.95, 0.65) if is_sel else Color(0.84, 0.90, 0.96)
				)
			)
		)
		for d in [_fleet_status_labels, _hangar_status_labels]:
			var lbl: Label = d.get(ac_id)
			if lbl != null:
				lbl.text = st_txt if d == _fleet_status_labels else "%s: %s" % [ac_name, st_txt]
				lbl.add_theme_color_override("font_color", st_col)
		var ai_btn: Button = _btns["ai"].get(ac_id)
		if ai_btn != null:
			var r_lbl := str(AI_ROUTE_LABELS.get(str(_ai_routes.get(ac_id, "none")), "Idle"))
			ai_btn.disabled = not (owned and airworthy) or is_sel
			ai_btn.text = "%s: Player" % ac_name if is_sel else "%s: %s" % [ac_name, r_lbl]


func _refresh_choice_buttons() -> void:
	for rdef in RIG_DEFS:
		var rid := str(rdef["id"])
		var btn: Button = _btns["rig"].get(rid)
		if btn != null:
			var lbl := "%s (+%.0f kg)" % [str(rdef["label"]), float(rdef["mass_kg"])]
			btn.text = "[%s]" % lbl if rid == _selected_rig_id else lbl
	for sdef in SEASON_DEFS:
		var sid := str(sdef["id"])
		var sbtn: Button = _btns["season"].get(sid)
		if sbtn != null:
			var slbl := str(sdef["label"])
			sbtn.text = ("[%s]" % slbl) if sid == _selected_season_id else slbl
	for alt_m in ALTITUDE_PRESETS_M:
		var key := str(roundi(alt_m))
		var abtn: Button = _btns["alt"].get(key)
		if abtn != null:
			var txt := "%d m" % roundi(alt_m)
			abtn.text = "[%s]" % txt if is_equal_approx(_target_altitude_m, alt_m) else txt


func _refresh_hover_ceiling_readout() -> void:
	var spec := _get_spec(_selected_aircraft_id)
	if spec == null:
		return
	var fuel_kg := spec.fuel_capacity_kg * _fuel_fraction
	(_lbl["fuel"] as Label).text = "Fuel Load: %d%% (%.0f / %.0f kg)" % [
		roundi(_fuel_fraction * 100.0), fuel_kg, spec.fuel_capacity_kg
	]
	var eval := compute_hover_evaluation(
		spec, _fuel_fraction, _selected_rig_id, _preview_payload_kg, _target_altitude_m
	)
	var total_kg := float(eval["total_mass_kg"])
	var mtow_kg := float(eval["mtow_kg"])
	var oge_m := float(eval["oge_ceiling_m"])
	var ige_m := float(eval["ige_ceiling_m"])
	if _hover_ceiling_bar != null:
		_hover_ceiling_bar.max_value = maxf(spec.service_ceiling_m, 5000.0)
		_hover_ceiling_bar.value = clampf(oge_m, 0.0, _hover_ceiling_bar.max_value)
	(_lbl["ceiling"] as Label).text = (
		"%s  |  Mass: %.0f / %.0f kg  |  OGE Ceiling: %d m  |  IGE Ceiling: %d m"
		% [brand.get_aircraft_name(spec.id), total_kg, mtow_kg, roundi(oge_m), roundi(ige_m)]
	)
	var warn_lbl: Label = _lbl["warn"]
	var margin_m := float(eval["hover_margin_m"])
	var target_i := roundi(_target_altitude_m)
	var wcol := Color(0.55, 0.94, 0.64)
	var wtxt := "MARGIN OK: +%d m OGE hover margin at %d m." % [roundi(margin_m), target_i]
	if bool(eval["over_mtow"]):
		wtxt = "WARNING: OVER MTOW by %.0f kg — reduce fuel or cargo!" % (total_kg - mtow_kg)
		wcol = Color(0.98, 0.34, 0.34)
	elif not bool(eval["can_hover_ige"]):
		wtxt = "WARNING: Exceeds IGE & OGE ceilings at %d m target!" % target_i
		wcol = Color(0.98, 0.34, 0.34)
	elif not bool(eval["can_hover_oge"]):
		wtxt = "CAUTION: Above OGE ceiling at %d m (IGE hover only, -%d m)." % [
			target_i, roundi(-margin_m)
		]
		wcol = Color(0.98, 0.72, 0.28)
	elif margin_m < 350.0:
		wtxt = "CAUTION: Tight high-altitude OGE margin (+%d m at %d m)." % [
			roundi(margin_m), target_i
		]
		wcol = Color(0.98, 0.84, 0.36)
	warn_lbl.text = wtxt
	warn_lbl.add_theme_color_override("font_color", wcol)


func _rebuild_contract_cards() -> void:
	if _contracts_list_box == null:
		return
	for child in _contracts_list_box.get_children():
		child.queue_free()
	_contract_cards.clear()
	(_lbl["contracts_empty"] as Label).visible = _contracts.is_empty()

	for contract in _contracts:
		var cid := str(contract.get("contract_id", ""))
		if cid.is_empty():
			continue
		var card := PanelContainer.new()
		card.name = "ContractCard_%s" % cid
		var style := _make_panel_style(
			Color(0.11, 0.14, 0.20, 0.90), Color(0.28, 0.35, 0.44, 0.90), 8, 10
		)
		card.add_theme_stylebox_override("panel", style)
		_contracts_list_box.add_child(card)
		var vbox := _add_vbox(card, "CardVBox_%s" % cid, 4)
		var top_row := _add_hbox(vbox, 8)
		var t_lbl := _add_lbl(top_row, "ContractTitle_%s" % cid, 13, Color(0.95, 0.97, 1.0))
		t_lbl.text = str(contract.get("title", cid))
		t_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		var b_lbl := _add_lbl(top_row, "ContractBadge_%s" % cid, 12, Color(0.55, 0.94, 0.64))
		b_lbl.autowrap_mode = TextServer.AUTOWRAP_OFF
		var m_lbl := _add_lbl(vbox, "ContractMeta_%s" % cid, 12, Color(0.76, 0.85, 0.94))
		m_lbl.text = "%s · %.0f m ASL  |  Rig: %s (%.0f kg)  |  CHF %d" % [
			str(contract.get("site_name", "Alpine Site")), float(contract.get("target_alt_m", 1620)),
			str(contract.get("required_rig", "belly_hook")), float(contract.get("payload_kg", 0)),
			int(contract.get("base_payout_chf", 0)),
		]
		var chosen_cid := cid
		var s_btn := _add_btn(
			vbox, "ContractSelect_%s" % cid, "Select Contract",
			func() -> void: _on_contract_card_pressed(chosen_cid)
		)
		_contract_cards[cid] = {
			"panel": card, "style": style, "badge": b_lbl, "button": s_btn, "contract": contract,
		}


func _refresh_contract_card_badges() -> void:
	var spec := _get_spec(_selected_aircraft_id)
	for cid in _contract_cards.keys():
		var entry: Dictionary = _contract_cards[cid]
		var contract: Dictionary = entry["contract"]
		var badge: Label = entry["badge"]
		var eval := compute_hover_evaluation(
			spec, _fuel_fraction, str(contract.get("required_rig", _selected_rig_id)),
			float(contract.get("payload_kg", 0.0)), float(contract.get("target_alt_m", 1620.0))
		)
		if bool(eval["can_hover_oge"]):
			badge.text = "[CLEAR]"
			badge.add_theme_color_override("font_color", Color(0.50, 0.94, 0.62))
		elif bool(eval["can_hover_ige"]):
			badge.text = "[IGE ONLY]"
			badge.add_theme_color_override("font_color", Color(0.98, 0.78, 0.28))
		else:
			badge.text = "[OVER MTOW]"
			badge.add_theme_color_override("font_color", Color(0.98, 0.36, 0.36))
		var is_sel: bool = str(cid) == _selected_contract_id
		(entry["button"] as Button).text = "[Selected Contract]" if is_sel else "Select Contract"
		(entry["style"] as StyleBoxFlat).border_color = (
			brand.primary_red if is_sel else Color(0.28, 0.35, 0.44, 0.90)
		)


func _refresh_staff_and_upgrades() -> void:
	var staff: Dictionary = _morning_state.get("staff", {})
	(_lbl["staff"] as Label).text = (
		"Crew Roster: Pilots %d  |  Winch Medics %d  |  Mechanics %d" % [
			int(staff.get("pilots", 1)), int(staff.get("winch_medics", 1)),
			int(staff.get("mechanics", 1)),
		]
	)
	var hire_costs: Dictionary = staff.get("hire_costs", {})
	for rdef in STAFF_ROLES:
		var rid := str(rdef["id"])
		var btn: Button = _btns["hire"].get(rid)
		if btn != null:
			btn.text = "Hire %s (CHF %d)" % [
				str(rdef["label"]), int(hire_costs.get(rid, int(DEFAULT_HIRE_COSTS.get(rid, 1500))))
			]
	var upgrades: Dictionary = _morning_state.get("upgrades", {})
	for udef in UPGRADE_DEFS:
		var uid := str(udef["id"])
		var ubtn: Button = _btns["upg"].get(uid)
		if ubtn != null:
			var udata: Dictionary = upgrades.get(uid, {})
			var lvl := int(udata.get("level", 1))
			ubtn.disabled = lvl >= int(udata.get("max_level", 3))
			ubtn.text = (
				"%s Lv.%d (MAX)" % [str(udef["label"]), lvl] if ubtn.disabled
				else "%s Lv.%d -> %d (CHF %d)" % [
					str(udef["label"]), lvl, lvl + 1, int(udata.get("cost_chf", 8000 * lvl))
				]
			)


func _refresh_evening_ui() -> void:
	var el := _evening_ledger
	var p_rev := int(el.get("player_contracts_chf", el.get("contract_revenue_chf", 0)))
	var ai_rev := int(el.get("ai_sorties_chf", el.get("ai_revenue_chf", 0)))
	var tot_rev := int(el.get("total_revenue_chf", p_rev + ai_rev))
	var fuel_c := int(el.get("fuel_cost_chf", 0))
	var maint_c := int(el.get("maintenance_cost_chf", el.get("repair_cost_chf", 0)))
	var crash_c := int(el.get("crash_deductible_chf", 0))
	var staff_c := int(el.get("staff_salaries_chf", 0))
	var upkeep_c := int(el.get("upkeep_chf", 0))
	var tot_exp := int(el.get("total_expenses_chf", fuel_c + maint_c + crash_c + staff_c + upkeep_c))
	var net := int(el.get("net_chf", tot_rev - tot_exp))
	var end_bal := int(el.get("ending_balance_chf", el.get("balance_chf", 0)))

	(_lbl["title"] as Label).text = "%s  —  EVENING HQ LEDGER" % brand.company_name.to_upper()
	(_lbl["sub"] as Label).text = "%s  |  %s" % [brand.home_base_name, brand.attribution_text]
	(_lbl["l_day"] as Label).text = (
		"END OF DAY %d — FINANCIAL & WORKSHOP SUMMARY" % int(el.get("day_index", 1))
	)
	var rev_lines := PackedStringArray([
		"REVENUE:", "  Player Contracts:  +CHF %d" % p_rev,
		"  AI Crew Sorties:   +CHF %d" % ai_rev, "  Total Revenue:     +CHF %d" % tot_rev,
	])
	var items: Variant = el.get("revenue_items", [])
	if items is Array:
		for item in (items as Array).slice(0, 4):
			if item is Dictionary:
				rev_lines.append("    - %s: +CHF %d" % [
					str(item.get("label", "Sortie")), int(item.get("amount_chf", 0))
				])
	(_lbl["l_rev"] as Label).text = "\n".join(rev_lines)
	(_lbl["l_exp"] as Label).text = (
		"EXPENSES:\n  Aviation Fuel:          -CHF %d\n  Maintenance Wear:       -CHF %d\n"
		% [fuel_c, maint_c] + "  Crash / Deductible:     -CHF %d\n  Staff Salaries:         -CHF %d\n"
		% [crash_c, staff_c] + "  Base & Loan Upkeep:     -CHF %d\n  Total Expenses:         -CHF %d"
		% [upkeep_c, tot_exp]
	)
	var net_lbl: Label = _lbl["l_net"]
	net_lbl.text = "Net Day Result: %sCHF %d    |    New Company Balance: CHF %d" % [
		"+" if net >= 0 else "-", absi(net), end_bal
	]
	net_lbl.add_theme_color_override(
		"font_color", Color(0.55, 0.94, 0.64) if net >= 0 else Color(0.98, 0.42, 0.42)
	)
	var rep_d: Dictionary = el.get("reputation_deltas", {})
	(_lbl["l_rep"] as Label).text = (
		"Reputation Delta:  Tourism %+.1f  |  Construction/Huts %+.1f  |  Alpine Rescue %+.1f" % [
			float(rep_d.get("tourism", 0)), float(rep_d.get("construction", 0)),
			float(rep_d.get("rescue", 0)),
		]
	)
	var w_lines := PackedStringArray(["WORKSHOP & HANGAR PROGRESS:"])
	var completed: Variant = el.get("repairs_completed", [])
	if completed is Array and not completed.is_empty():
		var names := PackedStringArray()
		for ac_id in completed:
			names.append(brand.get_aircraft_name(str(ac_id)))
		w_lines.append("  Returned to Service: %s" % ", ".join(names))
	var grounded: Variant = el.get("grounded_ships", {})
	if grounded is Dictionary and not grounded.is_empty():
		for ac_id in grounded.keys():
			w_lines.append("  %s: %d repair day(s) remaining" % [
				brand.get_aircraft_name(str(ac_id)), int(grounded[ac_id])
			])
	elif w_lines.size() == 1:
		w_lines.append("  All owned aircraft airworthy on the flight line.")
	(_lbl["l_work"] as Label).text = "\n".join(w_lines)


func _on_aircraft_select_pressed(ac_id: String) -> void:
	_selected_aircraft_id = ac_id
	_refresh_fleet_rows()
	_refresh_loadout_readouts()
	aircraft_selected.emit(ac_id)


func _on_rig_pressed(rig_id: String) -> void:
	_selected_rig_id = rig_id
	_refresh_choice_buttons()
	_refresh_loadout_readouts()
	rig_selected.emit(rig_id)


func _on_season_pressed(season_id: String) -> void:
	_selected_season_id = season_id
	_refresh_choice_buttons()
	season_selected.emit(season_id)


func _on_contract_card_pressed(contract_id: String) -> void:
	_selected_contract_id = contract_id
	var entry: Dictionary = _contract_cards.get(contract_id, {})
	if not entry.is_empty():
		var c: Dictionary = entry["contract"]
		_target_altitude_m = float(c.get("target_alt_m", _target_altitude_m))
		_preview_payload_kg = maxf(float(c.get("payload_kg", _preview_payload_kg)), 0.0)
		_refresh_choice_buttons()
	_refresh_loadout_readouts()
	contract_selected.emit(contract_id)


func _on_fuel_slider_changed(pct_value: float) -> void:
	_fuel_fraction = clampf(pct_value / 100.0, 0.15, 1.0)
	_refresh_loadout_readouts()
	fuel_fraction_changed.emit(_fuel_fraction)


func _refresh_loadout_readouts() -> void:
	_refresh_hover_ceiling_readout()
	_refresh_contract_card_badges()


func _on_ai_route_pressed(ac_id: String) -> void:
	var cur := str(_ai_routes.get(ac_id, "none"))
	var next_route := str(AI_ROUTE_CYCLE[(AI_ROUTE_CYCLE.find(cur) + 1) % AI_ROUTE_CYCLE.size()])
	_ai_routes[ac_id] = next_route
	_refresh_fleet_rows()
	ai_route_assigned.emit(ac_id, next_route)


func _build_ui() -> void:
	_backdrop = ColorRect.new()
	_backdrop.name = "HqOverlayBackdrop"
	_backdrop.color = Color(0.0, 0.0, 0.0, 0.0)
	_backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_backdrop.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_backdrop.process_mode = Node.PROCESS_MODE_ALWAYS
	add_child(_backdrop)

	_panel = PanelContainer.new()
	_panel.name = "HqOverlayPanel"
	_panel.anchor_bottom = 1.0
	_panel.offset_left = 18.0
	_panel.offset_right = 518.0
	_panel.offset_top = 18.0
	_panel.offset_bottom = -18.0
	_panel.custom_minimum_size = Vector2(500, 0)
	_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	_panel.add_theme_stylebox_override(
		"panel", _make_panel_style(Color(0.06, 0.09, 0.14, 0.88), brand.primary_red, 12, 16)
	)
	_backdrop.add_child(_panel)
	var root_vbox := _add_vbox(_panel, "RootVBox", 8)
	root_vbox.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_lbl["title"] = _add_lbl(root_vbox, "HqTitleLabel", 18, brand.secondary_white)
	_lbl["sub"] = _add_lbl(root_vbox, "HqSubtitleLabel", 12, Color(0.72, 0.80, 0.88))
	var scroll := ScrollContainer.new()
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	root_vbox.add_child(scroll)
	var holder := _add_vbox(scroll, "ContentHolder", 8)
	_morning_view = _add_vbox(holder, "MorningPrepView", 8)
	_build_morning_view(_morning_view)
	_evening_view = _add_vbox(holder, "EveningLedgerView", 10)
	_lbl["l_day"] = _add_lbl(_evening_view, "LedgerDayLabel", 15, Color(0.98, 0.86, 0.42))
	_lbl["l_rev"] = _add_lbl(_evening_view, "LedgerRevenueLabel", 13, Color(0.68, 0.94, 0.76))
	_lbl["l_exp"] = _add_lbl(_evening_view, "LedgerExpensesLabel", 13, Color(0.96, 0.72, 0.68))
	_lbl["l_net"] = _add_lbl(_evening_view, "LedgerNetLabel", 15, Color(0.96, 0.96, 0.98))
	_lbl["l_rep"] = _add_lbl(_evening_view, "LedgerRepLabel", 13, Color(0.82, 0.90, 0.96))
	_lbl["l_work"] = _add_lbl(_evening_view, "LedgerWorkshopLabel", 13, Color(0.86, 0.88, 0.92))
	_advance_day_button = _add_btn(
		_evening_view, "AdvanceDayButton", "Advance to Next Day",
		func() -> void: advance_day_requested.emit(), 40.0, false, 260.0
	)


func _build_morning_view(parent: VBoxContainer) -> void:
	var top_bar := _add_hbox(parent, 10)
	_lbl["day"] = _add_lbl(top_bar, "DayHeaderLabel", 14, Color(0.98, 0.86, 0.42))
	(_lbl["day"] as Label).size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_lbl["bal"] = _add_lbl(top_bar, "BalanceLabel", 14, Color(0.55, 0.94, 0.64))
	(_lbl["bal"] as Label).autowrap_mode = TextServer.AUTOWRAP_OFF
	_lbl["rep"] = _add_lbl(parent, "ReputationLabel", 12, Color(0.82, 0.90, 0.96))
	_lbl["weather"] = _add_lbl(parent, "WeatherBriefLabel", 12, Color(0.74, 0.88, 0.92))
	var tab_row := _add_hbox(parent, 6)
	tab_row.name = "HqTabBar"
	for tdef in TAB_DEFS:
		var tid := str(tdef["id"])
		_btns["tab"][tid] = _add_btn(
			tab_row, str(tdef["name"]), str(tdef["label"]), func() -> void: set_active_tab(tid)
		)
	_tab_contents["loadout"] = _add_vbox(parent, "ApronTabContent", 8)
	_tab_contents["contracts"] = _add_vbox(parent, "ContractsTabContent", 8)
	_tab_contents["hangar"] = _add_vbox(parent, "HangarTabContent", 8)
	_build_apron_tab(_tab_contents["loadout"] as VBoxContainer)
	_build_hangar_tab(_tab_contents["hangar"] as VBoxContainer)
	var action_row := _add_hbox(parent, 10)
	_start_shift_button = _add_btn(
		action_row, "StartShiftButton", "Start Operating Shift",
		func() -> void: start_shift_requested.emit(get_current_config())
	)
	_add_btn(
		action_row, "FreeFlightButton", "Free Flight / Training",
		func() -> void: free_flight_requested.emit()
	)


func _build_apron_tab(parent: VBoxContainer) -> void:
	_add_sec(parent, "APRON HELICOPTER SELECTION")
	for ac_id in FLEET_ORDER:
		var row := _add_hbox(parent, 6)
		var ac := ac_id
		_btns["sel"][ac_id] = _add_btn(
			row, "FleetSelect_%s" % ac_id, ac_id,
			func() -> void: _on_aircraft_select_pressed(ac), 30, false, 180.0
		)
		var lbl := _add_lbl(row, "FleetStatusLabel_%s" % ac_id, 12, Color(0.84, 0.90, 0.96))
		lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		_fleet_status_labels[ac_id] = lbl
	_add_sec(parent, "MISSION RIGGING")
	_populate_grid_btns(parent, RIG_DEFS, "RigButton_%s", _btns["rig"], _on_rig_pressed)
	_add_sec(parent, "FUEL LOAD & HOVER CEILING CALCULATOR")
	_lbl["fuel"] = _add_lbl(parent, "FuelValueLabel", 12, Color(0.90, 0.94, 0.98))
	_fuel_slider = HSlider.new()
	_fuel_slider.name = "FuelSlider"
	_fuel_slider.min_value = 15.0
	_fuel_slider.max_value = 100.0
	_fuel_slider.step = 1.0
	_fuel_slider.value = 65.0
	_fuel_slider.focus_mode = Control.FOCUS_ALL
	_fuel_slider.value_changed.connect(_on_fuel_slider_changed)
	parent.add_child(_fuel_slider)
	_hover_ceiling_bar = ProgressBar.new()
	_hover_ceiling_bar.name = "HoverCeilingBar"
	_hover_ceiling_bar.max_value = 6500.0
	_hover_ceiling_bar.value = 3500.0
	_hover_ceiling_bar.show_percentage = false
	_hover_ceiling_bar.custom_minimum_size = Vector2(0, 10)
	parent.add_child(_hover_ceiling_bar)
	var alt_row := _add_hbox(parent, 6)
	for alt_m in ALTITUDE_PRESETS_M:
		var key := str(roundi(alt_m))
		var pval := float(alt_m)
		_btns["alt"][key] = _add_btn(
			alt_row, "AltPreset_%s" % key, "%s m" % key, func() -> void: set_target_altitude_m(pval)
		)
	_lbl["ceiling"] = _add_lbl(parent, "HoverCeilingLabel", 12, Color(0.84, 0.92, 0.98))
	_lbl["warn"] = _add_lbl(parent, "HoverWarningLabel", 12, Color(0.55, 0.94, 0.64))
	_add_sec(parent, "ALPINE SEASON")
	_populate_grid_btns(parent, SEASON_DEFS, "SeasonButton_%s", _btns["season"], _on_season_pressed)
	var c_tab := _tab_contents["contracts"] as Control
	_add_sec(c_tab, "DAILY CONTRACT BOARD")
	var elbl := _add_lbl(c_tab, "ContractsEmptyLabel", 12, Color(0.75, 0.82, 0.90))
	elbl.text = "No daily contracts generated yet — start shift for dispatch."
	_lbl["contracts_empty"] = elbl
	_contracts_list_box = _add_vbox(c_tab, "ContractsListBox", 8)


func _build_hangar_tab(parent: VBoxContainer) -> void:
	_add_sec(parent, "FLEET ACQUISITION & WORKSHOP BAYS")
	for ac_id in FLEET_ORDER:
		var row := _add_hbox(parent, 6)
		var lbl := _add_lbl(row, "HangarStatusLabel_%s" % ac_id, 12, Color(0.84, 0.90, 0.96))
		lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		_hangar_status_labels[ac_id] = lbl
		var ac := ac_id
		_btns["buy"][ac_id] = _add_btn(
			row, "FleetBuy_%s" % ac_id, "Buy",
			func() -> void: aircraft_purchase_requested.emit(ac), 30, false, 125.0
		)
		var r_btn := _add_btn(
			row, "RushRepair_%s" % ac_id, "Rush Repair",
			func() -> void: rush_repair_requested.emit(ac), 30, false, 130.0
		)
		r_btn.visible = false
		_btns["rush"][ac_id] = r_btn
	_add_sec(parent, "STAFF ROSTER & HIRING")
	_lbl["staff"] = _add_lbl(parent, "StaffSummaryLabel", 12, Color(0.84, 0.90, 0.96))
	for rdef in STAFF_ROLES:
		var rid := str(rdef["id"])
		_btns["hire"][rid] = _add_btn(
			parent, "HireButton_%s" % rid, "Hire %s" % str(rdef["label"]),
			func() -> void: staff_hire_requested.emit(rid), 32.0, false
		)
	_add_sec(parent, "AI CREW ROUTE ASSIGNMENTS")
	for ac_id in FLEET_ORDER:
		var rac := ac_id
		_btns["ai"][ac_id] = _add_btn(
			parent, "AiRouteButton_%s" % ac_id, ac_id,
			func() -> void: _on_ai_route_pressed(rac), 32.0, false
		)
	_add_sec(parent, "HELIPORT UPGRADES")
	_populate_grid_btns(
		parent, UPGRADE_DEFS, "UpgradeButton_%s", _btns["upg"],
		func(uid: String) -> void: upgrade_requested.emit(uid)
	)


func _populate_grid_btns(
	parent: Control, defs: Array, fmt: String, target: Dictionary, cb: Callable
) -> void:
	var grid := GridContainer.new()
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", 6)
	grid.add_theme_constant_override("v_separation", 6)
	parent.add_child(grid)
	for d in defs:
		var did := str(d["id"])
		target[did] = _add_btn(grid, fmt % did, str(d["label"]), func() -> void: cb.call(did))


func _make_panel_style(bg: Color, border: Color, radius: int, margin: int) -> StyleBoxFlat:
	var s := StyleBoxFlat.new()
	s.bg_color = bg
	s.border_color = border
	s.set_border_width_all(2)
	s.set_corner_radius_all(radius)
	s.set_content_margin_all(margin)
	return s


func _add_hbox(parent: Control, sep: int) -> HBoxContainer:
	var box := HBoxContainer.new()
	box.add_theme_constant_override("separation", sep)
	parent.add_child(box)
	return box


func _add_vbox(parent: Control, node_name: String, sep: int) -> VBoxContainer:
	var box := VBoxContainer.new()
	box.name = node_name
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_theme_constant_override("separation", sep)
	parent.add_child(box)
	return box


func _add_sec(parent: Control, text_val: String) -> void:
	_add_lbl(parent, "", 12, Color(0.94, 0.45, 0.47)).text = text_val


func _add_lbl(parent: Control, node_name: String, font_size: int, color: Color) -> Label:
	var lbl := Label.new()
	if not node_name.is_empty():
		lbl.name = node_name
	lbl.add_theme_font_size_override("font_size", font_size)
	lbl.add_theme_color_override("font_color", color)
	lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	parent.add_child(lbl)
	return lbl


func _add_btn(
	parent: Control, btn_name: String, label_text: String, cb: Callable,
	min_h: float = 32.0, expand_h: bool = true, min_w: float = 0.0
) -> Button:
	var btn := Button.new()
	btn.name = btn_name
	btn.text = label_text
	btn.focus_mode = Control.FOCUS_ALL
	btn.custom_minimum_size = Vector2(min_w, min_h)
	if expand_h:
		btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	btn.pressed.connect(cb)
	parent.add_child(btn)
	return btn
