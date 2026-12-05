class_name HqShiftOverlay
extends CanvasLayer
## M5 Left-Docked 3-Tab HQ Operations Deck & Evening Ledger overlay (SPEC §8, §9, §10).

signal start_shift_requested(config: Dictionary)
signal end_shift_requested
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
signal replay_guides_requested
signal night_scramble_requested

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
	{"id": "auto_career", "label": "Auto Career"},
	{"id": "summer_autumn", "label": "Summer / Autumn"},
	{"id": "early_winter", "label": "Early Winter"},
	{"id": "deep_winter", "label": "Deep Winter"},
]
const TAB_DEFS := [
	{"id": "loadout", "name": "ApronTabButton", "label": "Apron & Rig", "box": "ApronTabContent"},
	{"id": "contracts", "name": "ContractsTabButton",
		"label": "Contracts", "box": "ContractsTabContent"},
	{"id": "hangar", "name": "HangarTabButton", "label": "Hangar & Crew", "box": "HangarTabContent"},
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
var _start_shift_button: Button
var _end_shift_button: Button
var _explainer_modal: PanelContainer
var _ui: Dictionary = {}
var _pre_explainer_focus_name: String = ""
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
	ControllerSettings.ensure_ui_joypad_navigation()
	_ensure_ready_state()
	hide_overlay()


func _cycle_tab(dir: int) -> void:
	set_active_tab(TAB_ORDER[wrapi(maxi(TAB_ORDER.find(_active_tab_id), 0) + dir, 0, 3)])
	_focus_first_control_in_active_tab()


func _input(event: InputEvent) -> void:
	if not is_open() or event.is_echo():
		return
	var vp := get_viewport()
	if _explainer_modal != null and _explainer_modal.visible:
		if event.is_action_pressed("ui_cancel"):
			hide_equipment_explainer()
			if vp != null:
				vp.set_input_as_handled()
		return
	if _current_view != "morning_prep":
		return
	var dir := int(InputMap.has_action("ui_tab_next") and event.is_action_pressed("ui_tab_next"))
	if InputMap.has_action("ui_tab_prev") and event.is_action_pressed("ui_tab_prev"):
		dir = -1
	if dir != 0:
		_cycle_tab(dir)
	elif event.is_action_pressed("ui_cancel"):
		if _active_tab_id != "loadout":
			set_active_tab("loadout")
			_focus_first_control_in_active_tab()
		else:
			hide_overlay()
	else:
		return
	if vp != null:
		vp.set_input_as_handled()


func _unhandled_input(event: InputEvent) -> void:
	if not is_open() or _current_view != "morning_prep" or event.is_echo():
		return
	if is_equipment_explainer_open():
		return
	var dir := -1 if InputMap.has_action("yaw_left") and event.is_action_pressed("yaw_left") else 0
	if dir == 0 and InputMap.has_action("yaw_right") and event.is_action_pressed("yaw_right"):
		dir = 1
	if dir != 0:
		_cycle_tab(dir)
		if get_viewport() != null:
			get_viewport().set_input_as_handled()


func show_morning_prep(state: Dictionary, preserve_focus := false) -> void:
	_ensure_ready_state()
	var vp := get_viewport()
	var owner := vp.gui_get_focus_owner() if (preserve_focus and vp != null) else null
	var ok_owner := owner != null and _panel != null and _panel.is_ancestor_of(owner)
	var saved: String = str(owner.name) if ok_owner else ""
	_morning_state = state.duplicate(true)
	_apply_morning_state(_morning_state)
	_set_overlay_visible(true, "morning_prep")
	set_active_tab(_active_tab_id if _active_tab_id in TAB_ORDER else "loadout")
	_refresh_morning_ui()
	if preserve_focus and not saved.is_empty():
		_restore_focus_after_refresh(saved)
	elif _start_shift_button != null and _start_shift_button.is_inside_tree():
		_start_shift_button.grab_focus()


func refresh_morning_prep_preserving_focus(state: Dictionary) -> void:
	show_morning_prep(state, true)


func show_tutorial_spotlight(step_dict: Dictionary) -> void:
	_ensure_ready_state()
	var tut := _ui.get("tut") as Control
	if tut == null:
		return
	(_lbl["tut_title"] as Label).text = str(step_dict.get("title", "CHIEF PILOT BRIEFING"))
	(_lbl["tut_body"] as Label).text = str(
		step_dict.get("body", step_dict.get("text", step_dict.get("message", ""))))
	var tt := str(step_dict.get("target_tab", ""))
	if tt in TAB_ORDER:
		set_active_tab(tt)
	tut.visible = true


func hide_tutorial_spotlight() -> void:
	if _ui.get("tut") is Control:
		(_ui["tut"] as Control).visible = false


func show_equipment_explainer(card_dict: Dictionary) -> void:
	_ensure_ready_state()
	if _explainer_modal == null:
		return
	var owner := get_viewport().gui_get_focus_owner() if get_viewport() != null else null
	if owner != null and _panel != null and _panel.is_ancestor_of(owner):
		_pre_explainer_focus_name = owner.name
	var ctrl := str(card_dict.get("controls_hint", card_dict.get("controls", "")))
	var wv: Variant = card_dict.get("weight_kg", null)
	var wt := "Weight Penalty: %.0f kg" % float(wv) if wv != null else str(card_dict.get("weight", ""))
	var tech := str(card_dict.get("technique", ""))
	(_lbl["exp_title"] as Label).text = str(
		card_dict.get("title", card_dict.get("equip_id", "EQUIPMENT BRIEFING")))
	for p in [
		["exp_ctrl", "Controls: %s" % ctrl if not ctrl.is_empty() else ""], ["exp_wt", wt],
		["exp_tech", "Technique: %s" % tech if not tech.is_empty() else ""],
	]:
		(_lbl[p[0]] as Label).text = p[1]
		(_lbl[p[0]] as Label).visible = not p[1].is_empty()
	_explainer_modal.visible = true
	if _ui.get("exp_btn") is Control and (_ui["exp_btn"] as Control).is_inside_tree():
		(_ui["exp_btn"] as Control).grab_focus()


func hide_equipment_explainer() -> void:
	if not is_equipment_explainer_open():
		return
	_explainer_modal.visible = false
	if not _pre_explainer_focus_name.is_empty():
		_restore_focus_after_refresh(_pre_explainer_focus_name)
		_pre_explainer_focus_name = ""
	elif _start_shift_button != null and _start_shift_button.is_inside_tree():
		_start_shift_button.grab_focus()


func is_equipment_explainer_open() -> bool:
	return _explainer_modal != null and _explainer_modal.visible


func show_evening_ledger(ledger: Dictionary) -> void:
	_ensure_ready_state()
	_evening_ledger = ledger.duplicate(true)
	_set_overlay_visible(true, "evening_ledger")
	_refresh_evening_ui()
	var btn := _ui.get("adv_btn") as Control
	if btn != null and btn.is_inside_tree():
		btn.grab_focus()


func hide_overlay() -> void:
	var was_open := is_open()
	_set_overlay_visible(false, "hidden")
	if was_open and _can_manage_cursor() and (get_tree() == null or not get_tree().paused):
		Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
	if was_open:
		overlay_closed.emit()


func is_open() -> bool:
	return _backdrop != null and _backdrop.visible


func get_current_view() -> String:
	return _current_view


func set_active_tab(tab_id: String) -> void:
	var next_id := tab_id if tab_id in TAB_ORDER else "loadout"
	var changed := next_id != _active_tab_id
	_active_tab_id = next_id
	for tdef in TAB_DEFS:
		var tid := str(tdef["id"])
		if _tab_contents.get(tid) is Control:
			(_tab_contents[tid] as Control).visible = tid == _active_tab_id
		if _btns["tab"].get(tid) is Button:
			var t := str(tdef["label"])
			(_btns["tab"][tid] as Button).text = ("[%s]" % t) if tid == _active_tab_id else t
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
	if not _contracts.any(
		func(c: Dictionary) -> bool: return str(c.get("contract_id", "")) == _selected_contract_id
	):
		_selected_contract_id = "" if _contracts.is_empty() else str(_contracts[0].get("contract_id", ""))
	_rebuild_contract_cards()
	_refresh_contract_card_badges()


func set_season_id(season_id: String) -> void:
	if SEASON_DEFS.any(func(s: Dictionary) -> bool: return str(s["id"]) == season_id):
		_selected_season_id = season_id
		_refresh_choice_buttons()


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
	var spec := _specs.get(_selected_aircraft_id, _specs.get("lama", null)) as HeliSpec
	return {
		"aircraft_id": _selected_aircraft_id, "rig_id": _selected_rig_id,
		"season_id": _selected_season_id, "selected_contract_id": _selected_contract_id,
		"fuel_fraction": _fuel_fraction,
		"fuel_kg": spec.fuel_capacity_kg * _fuel_fraction if spec != null else 0.0,
		"target_altitude_m": _target_altitude_m, "payload_kg": _preview_payload_kg,
		"ai_routes": _ai_routes.duplicate(true),
		"hover_eval": compute_hover_evaluation(
			spec, _fuel_fraction, _selected_rig_id, _preview_payload_kg, _target_altitude_m),
	}


func compute_hover_evaluation(
	spec: HeliSpec, fuel_fraction: float, rig_id: String, payload_kg: float, target_alt_m: float
) -> Dictionary:
	if spec == null:
		return {"total_mass_kg": 0.0, "mtow_kg": 0.0, "over_mtow": false, "mtow_margin_kg": 0.0,
			"oge_ceiling_m": 0.0, "ige_ceiling_m": 0.0, "hover_margin_m": 0.0,
			"can_hover_oge": false, "can_hover_ige": false}
	var cm: Variant = _morning_state.get("rig_masses", {})
	var rm := float(cm[rig_id]) if (cm is Dictionary and (cm as Dictionary).has(rig_id)) else 25.0
	for rd in ([] if (cm is Dictionary and (cm as Dictionary).has(rig_id)) else RIG_DEFS):
		if str(rd["id"]) == rig_id:
			rm = float(rd["mass_kg"])
			break
	var m := spec.mass_empty_kg + DEFAULT_PILOT_MASS_KG + maxf(payload_kg, 0.0) + rm \
		+ spec.fuel_capacity_kg * clampf(fuel_fraction, 0.15, 1.0)
	var over := m > spec.max_takeoff_weight_kg
	var oge := _solve_hover_ceiling_m(spec, m, OGE_HOVER_AGL_M)
	var ige := _solve_hover_ceiling_m(spec, m, IGE_HOVER_AGL_M)
	return {"total_mass_kg": m, "mtow_kg": spec.max_takeoff_weight_kg, "over_mtow": over,
		"mtow_margin_kg": spec.max_takeoff_weight_kg - m, "oge_ceiling_m": oge, "ige_ceiling_m": ige,
		"hover_margin_m": oge - target_alt_m, "can_hover_oge": not over and oge >= target_alt_m,
		"can_hover_ige": not over and ige >= target_alt_m}


func _ensure_ready_state() -> void:
	if brand == null:
		brand = BrandCatalog.load_default()
	if _specs.is_empty():
		for ac_id in FLEET_ORDER:
			var res := ResourceLoader.load("res://data/helicopters/%s.tres" % ac_id) as HeliSpec
			if res != null:
				_specs[ac_id] = res
	if _backdrop == null:
		_build_ui()


func _set_overlay_visible(vis: bool, view := "") -> void:
	if not view.is_empty():
		_current_view = view
	if _ui.get("morning") is Control:
		(_ui["morning"] as Control).visible = _current_view == "morning_prep"
	if _ui.get("evening") is Control:
		(_ui["evening"] as Control).visible = _current_view == "evening_ledger"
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
	var t := get_tree()
	var gut := t != null and t.root != null and t.root.get_node_or_null("GutRunner") != null
	return (
		DisplayServer.get_name() != "headless"
		and not gut
		and "gut" not in " ".join(OS.get_cmdline_args()).to_lower()
	)


func _apply_morning_state(state: Dictionary) -> void:
	var sid := str(state.get("selected_aircraft_id", "lama"))
	_selected_aircraft_id = sid if _specs.has(sid) else "lama"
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
	var rf: Variant = state.get("fleet", {})
	var by_id: Dictionary = rf if rf is Dictionary else {}
	for it in (rf if rf is Array else []):
		if it is Dictionary and not str(it.get("id", "")).is_empty():
			by_id[str(it["id"])] = it
	for ac_id in FLEET_ORDER:
		_fleet_state[ac_id] = _normalize_ship(ac_id, by_id.get(ac_id, {}) as Dictionary)
		_ai_routes[ac_id] = str((_fleet_state[ac_id] as Dictionary).get("assigned_route", "none"))
	if state.has("contracts") and state["contracts"] is Array:
		set_available_contracts(state["contracts"] as Array)


func _normalize_ship(ac_id: String, raw: Dictionary) -> Dictionary:
	var own := bool(raw.get("owned", ac_id == "lama"))
	var grd := int(raw.get("grounded_days_remaining", raw.get("grounded_days", 0)))
	var rc := int(raw.get("rush_repair_cost_chf", maxi(grd, 1) * RUSH_REPAIR_DAY_COST_CHF))
	return {"id": ac_id, "owned": own, "grounded_days_remaining": grd,
		"airworthy": bool(raw.get("airworthy", own and grd <= 0)),
		"purchasable": bool(raw.get("purchasable", not own)),
		"price_chf": int(raw.get("purchase_cost_chf",
			raw.get("price_chf", int(DEFAULT_PRICES.get(ac_id, 20000))))),
		"assigned_route": str(raw.get("assigned_route", raw.get("ai_route", "none"))),
		"wear_hours": float(raw.get("wear_hours", 0.0)), "rush_repair_cost_chf": rc}


func _solve_hover_ceiling_m(spec: HeliSpec, total_mass_kg: float, agl_m: float) -> float:
	var w_n := total_mass_kg * Aerodynamics.GRAVITY_MPS2
	var lo := 0.0
	var hi := maxf(spec.service_ceiling_m, 1600.0)
	if Aerodynamics.compute_thrust_n(spec, lo, 1.0, agl_m, 0.0, 0.0) < w_n:
		return 0.0
	if Aerodynamics.compute_thrust_n(spec, hi, 1.0, agl_m, 0.0, 0.0) >= w_n:
		return hi
	for _i in range(24):
		var mid := 0.5 * (lo + hi)
		var ok := Aerodynamics.compute_thrust_n(spec, mid, 1.0, agl_m, 0.0, 0.0) >= w_n
		lo = mid if ok else lo
		hi = hi if ok else mid
	return lo


func _refresh_morning_ui() -> void:
	var rep: Dictionary = _morning_state.get("reputation", {})
	var is_mid := bool(_morning_state.get("is_mid_shift", false))
	var day_num := int(_morning_state.get("day_index", 1))
	var clk_h := float(_morning_state.get("shift_clock_hours", 8.0))
	var clk := "%02d:%02d" % [int(floor(clk_h)) % 24, int(floor((clk_h - floor(clk_h)) * 60.0)) % 60]
	(_lbl["title"] as Label).text = "%s  —  %s" % [brand.company_name.to_upper(),
		"MID-SHIFT TURNAROUND" if is_mid else "MORNING HQ BRIEFING"]
	(_lbl["sub"] as Label).text = ("MID-SHIFT TURNAROUND · %s · %s" % [brand.home_base_name, clk]
		if is_mid else "%s  |  %s" % [brand.home_base_name, brand.attribution_text])
	(_lbl["day"] as Label).text = ("DAY %d — %s TURNAROUND" % [day_num, clk]
		if is_mid else "DAY %d — OPERATIONS PREP" % day_num)
	if _start_shift_button != null:
		_start_shift_button.text = "Launch Sortie" if is_mid else "Start Operating Shift"
	if _end_shift_button != null:
		_end_shift_button.visible = is_mid
	(_lbl["bal"] as Label).text = "Balance: CHF %d" % int(_morning_state.get("balance_chf", 0))
	var rep_fmt := "Reputation: Tourism %.0f | Construction/Huts %.0f | Alpine Rescue %.0f"
	(_lbl["rep"] as Label).text = rep_fmt % [
		float(rep.get("tourism", 50)), float(rep.get("construction", 50)),
		float(rep.get("rescue", 50)),
	]
	(_lbl["weather"] as Label).text = _format_weather_brief(_morning_state.get("weather", {}))
	_refresh_fleet_rows()
	_refresh_choice_buttons()
	if _ui.get("fuel") is Slider:
		(_ui["fuel"] as Slider).set_value_no_signal(roundf(_fuel_fraction * 100.0))
	_refresh_hover_ceiling_readout(true)
	_refresh_staff_and_upgrades()
	if _ui.get("scramble") is Control:
		var scr := _ui["scramble"] as Control
		scr.visible = bool(_morning_state.get("rescue_capable", false)) and not is_mid


func _focus_first_control_in_active_tab() -> void:
	var t := _find_first_focusable_control(_tab_contents.get(_active_tab_id) as Control)
	if t != null and t.is_inside_tree():
		t.grab_focus()
	elif _start_shift_button != null and _start_shift_button.is_inside_tree():
		_start_shift_button.grab_focus()


func _restore_focus_after_refresh(saved_name: String) -> void:
	var ok := func(c: Control) -> bool:
		return c != null and c.is_visible_in_tree() and c.focus_mode != Control.FOCUS_NONE \
			and not (c is BaseButton and (c as BaseButton).disabled)
	var cands := [saved_name]
	for p in ["FleetBuy_", "RushRepair_"]:
		if saved_name.begins_with(p):
			var ac_id := saved_name.substr(p.length())
			cands.append_array(["AiRouteButton_%s" % ac_id, "FleetSelect_%s" % ac_id])
	for nm in cands:
		if not str(nm).is_empty() and _panel != null:
			var hit := _panel.find_child(str(nm), true, false) as Control
			if ok.call(hit):
				hit.grab_focus()
				return
	_focus_first_control_in_active_tab()


static func _find_first_focusable_control(root_ctrl: Control) -> Control:
	for ch in (root_ctrl.get_children() if root_ctrl != null else []):
		if ch is Control:
			var c := ch as Control
			if not c.visible or (c is BaseButton and (c as BaseButton).disabled):
				continue
			if c.focus_mode != Control.FOCUS_NONE:
				return c
			var nested := _find_first_focusable_control(c)
			if nested != null:
				return nested
	return null


func _format_weather_brief(weather_val: Variant) -> String:
	if weather_val is String and not String(weather_val).is_empty():
		return "%s Weather: %s" % [brand.home_base_name, String(weather_val)]
	var w: Dictionary = weather_val if weather_val is Dictionary else {}
	return "%s Weather: Wind %03d° @ %.0f km/h | OAT %.0f °C | Vis %.0f km — %s" % [
		brand.home_base_name, int(w.get("wind_dir_deg", 235)), float(w.get("wind_speed_kmh", 16.0)),
		float(w.get("temp_c", 4.0)), float(w.get("visibility_km", 24.0)),
		str(w.get("summary", "Clear alpine visibility.")),
	]


func _refresh_fleet_rows() -> void:
	for ac_id in FLEET_ORDER:
		var ship: Dictionary = _fleet_state.get(ac_id, {})
		var own := bool(ship.get("owned", false))
		var grd := int(ship.get("grounded_days_remaining", 0))
		var air := bool(ship.get("airworthy", own and grd <= 0))
		var nm := brand.get_aircraft_name(ac_id)
		var sel := ac_id == _selected_aircraft_id
		(_btns["sel"][ac_id] as Button).text = "[%s]" % nm if sel else nm
		(_btns["sel"][ac_id] as Button).disabled = not (own and air)
		var bb := _btns["buy"][ac_id] as Button
		bb.visible = not own
		bb.disabled = not bool(ship.get("purchasable", not own))
		bb.text = "Locked" if bb.disabled else "Buy CHF %d" % int(ship.get("price_chf", 0))
		var rb := _btns["rush"][ac_id] as Button
		rb.visible = own and grd > 0
		rb.disabled = not rb.visible
		rb.text = "Rush (CHF %d)" % int(ship.get("rush_repair_cost_chf", 2500))
		var ab := _btns["ai"][ac_id] as Button
		ab.disabled = not (own and air) or sel
		var rt := str(AI_ROUTE_LABELS.get(str(_ai_routes.get(ac_id, "none")), "Idle"))
		ab.text = "%s: %s" % [nm, "Player" if sel else rt]
		var ss := "Not Owned" if not own else ("Workshop (%d d)" % grd if grd > 0 else (
			"Active Ship" if sel else "Ready"))
		var st := "%s — %s" % [brand.get_registration(ac_id), ss]
		var col := Color(0.65, 0.70, 0.78) if not own else (Color(0.98, 0.54, 0.36) if grd > 0
			else (Color(0.55, 0.95, 0.65) if sel else Color(0.84, 0.90, 0.96)))
		for d in [[_fleet_status_labels, st], [_hangar_status_labels, "%s: %s" % [nm, st]]]:
			((d[0] as Dictionary)[ac_id] as Label).text = str(d[1])
			((d[0] as Dictionary)[ac_id] as Label).add_theme_color_override("font_color", col)


func _refresh_choice_buttons() -> void:
	for rd in RIG_DEFS:
		var l := "%s (+%.0f kg)" % [str(rd["label"]), float(rd["mass_kg"])]
		var rb := _btns["rig"][str(rd["id"])] as Button
		rb.text = "[%s]" % l if str(rd["id"]) == _selected_rig_id else l
	for sd in SEASON_DEFS:
		var sl := str(sd["label"])
		var sb := _btns["season"][str(sd["id"])] as Button
		sb.text = "[%s]" % sl if str(sd["id"]) == _selected_season_id else sl
	for alt_m in ALTITUDE_PRESETS_M:
		var t := "%d m" % roundi(alt_m)
		var ab := _btns["alt"][str(roundi(alt_m))] as Button
		ab.text = "[%s]" % t if is_equal_approx(_target_altitude_m, alt_m) else t


func _refresh_hover_ceiling_readout(update_cards := false) -> void:
	var spec := _specs.get(_selected_aircraft_id, _specs.get("lama", null)) as HeliSpec
	if spec == null:
		return
	(_lbl["fuel"] as Label).text = "Fuel Load: %d%% (%.0f / %.0f kg)" % [
		roundi(_fuel_fraction * 100.0), spec.fuel_capacity_kg * _fuel_fraction, spec.fuel_capacity_kg]
	var ev := compute_hover_evaluation(
		spec, _fuel_fraction, _selected_rig_id, _preview_payload_kg, _target_altitude_m)
	var tot := float(ev["total_mass_kg"])
	var oge := float(ev["oge_ceiling_m"])
	if _ui.get("ceil_bar") is ProgressBar:
		var cb := _ui["ceil_bar"] as ProgressBar
		cb.max_value = maxf(spec.service_ceiling_m, 5000.0)
		cb.value = clampf(oge, 0.0, cb.max_value)
	(_lbl["ceiling"] as Label).text = "%s | Mass: %.0f/%.0f kg | OGE: %d m | IGE: %d m" % [
		brand.get_aircraft_name(spec.id), tot, float(ev["mtow_kg"]),
		roundi(oge), roundi(ev["ige_ceiling_m"])]
	var mm := float(ev["hover_margin_m"])
	var ti := roundi(_target_altitude_m)
	var w := [Color(0.55, 0.94, 0.64), "MARGIN OK: +%d m OGE margin at %d m." % [roundi(mm), ti]]
	if bool(ev["over_mtow"]):
		w = [Color(0.98, 0.34, 0.34),
			"WARNING: OVER MTOW by %.0f kg — reduce fuel or cargo!" % (tot - float(ev["mtow_kg"]))]
	elif not bool(ev["can_hover_ige"]):
		w = [Color(0.98, 0.34, 0.34), "WARNING: Exceeds IGE & OGE ceilings at %d m target!" % ti]
	elif not bool(ev["can_hover_oge"]):
		w = [Color(0.98, 0.72, 0.28),
			"CAUTION: Above OGE ceiling at %d m (IGE hover only, -%d m)." % [ti, roundi(-mm)]]
	elif mm < 350.0:
		w = [Color(0.98, 0.84, 0.36), "CAUTION: Tight OGE margin (+%d m at %d m)." % [roundi(mm), ti]]
	(_lbl["warn"] as Label).text = str(w[1])
	(_lbl["warn"] as Label).add_theme_color_override("font_color", w[0] as Color)
	if update_cards:
		_refresh_contract_card_badges()


func _rebuild_contract_cards() -> void:
	var box := _ui.get("contracts_box") as Control
	if box == null:
		return
	for child in box.get_children():
		child.queue_free()
	_contract_cards.clear()
	(_lbl["contracts_empty"] as Label).visible = _contracts.is_empty()
	for c in _contracts:
		var cid := str(c.get("contract_id", ""))
		if cid.is_empty():
			continue
		var card := _make_styled_panel(box, "ContractCard_%s" % cid,
			Color(0.11, 0.14, 0.2, 0.9), Color(0.28, 0.35, 0.44, 0.9), 8, 10)
		var vb := _add_box(card, true, "CardVBox_%s" % cid, 4)
		var tr := _add_box(vb, false, "", 8)
		_add_lbl(tr, "ContractTitle_%s" % cid, 13, Color(0.95, 0.97, 1.0),
			"", str(c.get("title", cid))).size_flags_horizontal = Control.SIZE_EXPAND_FILL
		var bl := _add_lbl(tr, "ContractBadge_%s" % cid, 12, Color(0.55, 0.94, 0.64))
		bl.autowrap_mode = TextServer.AUTOWRAP_OFF
		_add_lbl(vb, "ContractMeta_%s" % cid, 12, Color(0.76, 0.85, 0.94), "",
			"%s · %.0f m ASL | Rig: %s (%.0f kg) | CHF %d" % [
				str(c.get("site_name", "Alpine Site")), float(c.get("target_alt_m", 1620)),
				str(c.get("required_rig", "belly_hook")), float(c.get("payload_kg", 0)),
				int(c.get("base_payout_chf", 0))])
		var cc := cid
		_contract_cards[cid] = {
			"panel": card, "style": card.get_theme_stylebox("panel"), "badge": bl, "contract": c,
			"button": _add_btn(vb, "ContractSelect_%s" % cid, "Select Contract",
				func() -> void: _on_contract_card_pressed(cc))}


func _refresh_contract_card_badges() -> void:
	var spec := _specs.get(_selected_aircraft_id, _specs.get("lama", null)) as HeliSpec
	for cid in _contract_cards.keys():
		var e: Dictionary = _contract_cards[cid]
		var c: Dictionary = e["contract"]
		var ev := compute_hover_evaluation(spec, _fuel_fraction,
			str(c.get("required_rig", _selected_rig_id)),
			float(c.get("payload_kg", 0.0)), float(c.get("target_alt_m", 1620.0)))
		var oge := bool(ev["can_hover_oge"])
		var ige := bool(ev["can_hover_ige"])
		(e["badge"] as Label).text = "[CLEAR]" if oge else ("[IGE ONLY]" if ige else "[OVER MTOW]")
		(e["badge"] as Label).add_theme_color_override("font_color",
			Color(0.5, 0.94, 0.62) if oge else (Color(0.98, 0.78, 0.28) if ige else Color(0.98, 0.36, 0.36)))
		var sel := str(cid) == _selected_contract_id
		(e["button"] as Button).text = "[Selected Contract]" if sel else "Select Contract"
		(e["style"] as StyleBoxFlat).border_color = (
			brand.primary_red if sel else Color(0.28, 0.35, 0.44, 0.9))


func _refresh_staff_and_upgrades() -> void:
	var st: Dictionary = _morning_state.get("staff", {})
	(_lbl["staff"] as Label).text = "Crew Roster: Pilots %d | Winch Medics %d | Mechanics %d" % [
		int(st.get("pilots", 1)), int(st.get("winch_medics", 1)), int(st.get("mechanics", 1))]
	var hc_map: Dictionary = st.get("hire_costs", {})
	for rdef in STAFF_ROLES:
		var rid := str(rdef["id"])
		(_btns["hire"][rid] as Button).text = "Hire %s (CHF %d)" % [
			str(rdef["label"]), int(hc_map.get(rid, int(DEFAULT_HIRE_COSTS.get(rid, 1500))))]
	var upg: Dictionary = _morning_state.get("upgrades", {})
	for udef in UPGRADE_DEFS:
		var uid := str(udef["id"])
		var ub := _btns["upg"][uid] as Button
		var ud: Dictionary = upg.get(uid, {})
		var lvl := int(ud.get("level", 1))
		ub.disabled = lvl >= int(ud.get("max_level", 3))
		ub.text = "%s Lv.%d (MAX)" % [str(udef["label"]), lvl] if ub.disabled else (
			"%s Lv.%d -> %d (CHF %d)" % [
				str(udef["label"]), lvl, lvl + 1, int(ud.get("cost_chf", 8000 * lvl))])


func _refresh_evening_ui() -> void:
	var el := _evening_ledger
	var pr := int(el.get("player_contracts_chf", el.get("contract_revenue_chf", 0)))
	var ar := int(el.get("ai_sorties_chf", el.get("ai_revenue_chf", 0)))
	var tr := int(el.get("total_revenue_chf", pr + ar))
	var ex := [int(el.get("fuel_cost_chf", 0)),
		int(el.get("maintenance_cost_chf", el.get("repair_cost_chf", 0))),
		int(el.get("crash_deductible_chf", 0)), int(el.get("staff_salaries_chf", 0)),
		int(el.get("upkeep_chf", 0))]
	var te := int(el.get("total_expenses_chf", ex[0] + ex[1] + ex[2] + ex[3] + ex[4]))
	var net := int(el.get("net_chf", tr - te))
	(_lbl["title"] as Label).text = "%s  —  EVENING HQ LEDGER" % brand.company_name.to_upper()
	(_lbl["sub"] as Label).text = "%s  |  %s" % [brand.home_base_name, brand.attribution_text]
	(_lbl["l_day"] as Label).text = "END OF DAY %d — SUMMARY" % int(el.get("day_index", 1))
	var rev := PackedStringArray([
		"REVENUE:\n  Player Contracts:  +CHF %d\n  AI Crew Sorties:   +CHF %d" % [pr, ar],
		"  Total Revenue:     +CHF %d" % tr])
	for item in (el.get("revenue_items", []) as Array).slice(0, 4):
		if item is Dictionary:
			rev.append("    - %s: +CHF %d" % [
				str(item.get("label", "Sortie")), int(item.get("amount_chf", 0))])
	(_lbl["l_rev"] as Label).text = "\n".join(rev)
	(_lbl["l_exp"] as Label).text = (
		"EXPENSES:\n  Aviation Fuel: -CHF %d\n  Maintenance: -CHF %d\n" % [ex[0], ex[1]]
		+ "  Crash Deductible: -CHF %d\n  Staff Salaries: -CHF %d\n" % [ex[2], ex[3]]
		+ "  Base & Loan Upkeep: -CHF %d\n  Total Expenses: -CHF %d" % [ex[4], te])
	var net_l := _lbl["l_net"] as Label
	net_l.text = "Net Day: %sCHF %d  |  New Balance: CHF %d" % [
		"+" if net >= 0 else "-", absi(net),
		int(el.get("ending_balance_chf", el.get("balance_chf", 0)))]
	net_l.add_theme_color_override("font_color",
		Color(0.55, 0.94, 0.64) if net >= 0 else Color(0.98, 0.42, 0.42))
	var rd: Dictionary = el.get("reputation_deltas", {})
	(_lbl["l_rep"] as Label).text = "Rep Delta: Tourism %+.1f | Huts %+.1f | Rescue %+.1f" % [
		float(rd.get("tourism", 0)), float(rd.get("construction", 0)), float(rd.get("rescue", 0))]
	var wl := PackedStringArray()
	var comp := (el.get("repairs_completed", []) as Array).map(
		func(a: Variant) -> String: return brand.get_aircraft_name(str(a)))
	if not comp.is_empty():
		wl.append("  Returned to Service: %s" % ", ".join(PackedStringArray(comp)))
	for ac_id in (el.get("grounded_ships", {}) as Dictionary).keys():
		wl.append("  %s: %d repair day(s) remaining" % [
			brand.get_aircraft_name(str(ac_id)), int(el["grounded_ships"][ac_id])])
	(_lbl["l_work"] as Label).text = "WORKSHOP & HANGAR PROGRESS:\n" + (
		"\n".join(wl) if not wl.is_empty() else "  All owned aircraft airworthy on the flight line.")


func _on_contract_card_pressed(contract_id: String) -> void:
	_selected_contract_id = contract_id
	var entry: Dictionary = _contract_cards.get(contract_id, {})
	if not entry.is_empty():
		var c: Dictionary = entry["contract"]
		_target_altitude_m = float(c.get("target_alt_m", _target_altitude_m))
		_preview_payload_kg = maxf(float(c.get("payload_kg", _preview_payload_kg)), 0.0)
		_refresh_choice_buttons()
	_refresh_hover_ceiling_readout(true)
	contract_selected.emit(contract_id)


func _on_apron_choice(kind: String, val: String) -> void:
	if kind == "ac":
		_selected_aircraft_id = val
		_refresh_fleet_rows()
		aircraft_selected.emit(val)
	elif kind == "rig":
		_selected_rig_id = val
		_refresh_choice_buttons()
		rig_selected.emit(val)
	else:
		_selected_season_id = val
		_refresh_choice_buttons()
		season_selected.emit(val)
		return
	_refresh_hover_ceiling_readout(true)


func _build_ui() -> void:
	_backdrop = ColorRect.new()
	_backdrop.name = "HqOverlayBackdrop"
	_backdrop.color = Color(0, 0, 0, 0)
	_backdrop.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_backdrop.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_backdrop.process_mode = Node.PROCESS_MODE_ALWAYS
	add_child(_backdrop)
	_panel = _make_styled_panel(
		_backdrop, "HqOverlayPanel", Color(0.06, 0.09, 0.14, 0.88), brand.primary_red, 12, 16)
	_panel.anchor_bottom = 1.0
	_panel.offset_left = 18.0
	_panel.offset_right = 518.0
	_panel.offset_top = 18.0
	_panel.offset_bottom = -18.0
	_panel.custom_minimum_size = Vector2(500, 0)
	var rv := _add_box(_panel, true, "RootVBox", 8)
	rv.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_add_lbl(rv, "HqTitleLabel", 18, brand.secondary_white, "title")
	_add_lbl(rv, "HqSubtitleLabel", 12, Color(0.72, 0.80, 0.88), "sub")
	var sc := ScrollContainer.new()
	sc.name = "HqScrollContainer"
	sc.follow_focus = true
	sc.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	sc.size_flags_vertical = Control.SIZE_EXPAND_FILL
	sc.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	rv.add_child(sc)
	var holder := _add_box(sc, true, "ContentHolder", 8)
	_ui["morning"] = _add_box(holder, true, "MorningPrepView", 8)
	_build_morning_view(_ui["morning"] as VBoxContainer)
	var ev := _add_box(holder, true, "EveningLedgerView", 10)
	_ui["evening"] = ev
	_add_lbl(ev, "LedgerDayLabel", 15, Color(0.98, 0.86, 0.42), "l_day")
	_add_lbl(ev, "LedgerRevenueLabel", 13, Color(0.68, 0.94, 0.76), "l_rev")
	_add_lbl(ev, "LedgerExpensesLabel", 13, Color(0.96, 0.72, 0.68), "l_exp")
	_add_lbl(ev, "LedgerNetLabel", 15, Color(0.96, 0.96, 0.98), "l_net")
	_add_lbl(ev, "LedgerRepLabel", 13, Color(0.82, 0.90, 0.96), "l_rep")
	_add_lbl(ev, "LedgerWorkshopLabel", 13, Color(0.86, 0.88, 0.92), "l_work")
	_ui["adv_btn"] = _add_btn(ev, "AdvanceDayButton", "Advance to Next Day",
		func() -> void: advance_day_requested.emit(), 40.0, false, 260.0)
	_explainer_modal = _make_styled_panel(_backdrop, "EquipmentExplainerModal",
		Color(0.07, 0.1, 0.16, 0.96), Color(0.95, 0.78, 0.25), 10, 18)
	_explainer_modal.set_anchors_and_offsets_preset(Control.PRESET_CENTER)
	_explainer_modal.custom_minimum_size = Vector2(480, 260)
	_explainer_modal.visible = false
	var mv := _add_box(_explainer_modal, true, "ExplainerModalVBox", 10)
	_add_lbl(mv, "ExplainerTitleLabel", 17, Color(0.98, 0.88, 0.45), "exp_title")
	_add_lbl(mv, "ExplainerControlsLabel", 13, Color(0.74, 0.92, 0.98), "exp_ctrl")
	_add_lbl(mv, "ExplainerWeightLabel", 13, Color(0.96, 0.74, 0.36), "exp_wt")
	_add_lbl(mv, "ExplainerTechniqueLabel", 13, Color(0.88, 0.94, 0.98), "exp_tech")
	_ui["exp_btn"] = _add_btn(mv, "ExplainerGotItButton", "Got It", hide_equipment_explainer, 36)


func _build_morning_view(parent: VBoxContainer) -> void:
	var tb_row := _add_box(parent, false, "", 10)
	var day_lbl := _add_lbl(tb_row, "DayHeaderLabel", 14, Color(0.98, 0.86, 0.42), "day")
	day_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	var bal_lbl := _add_lbl(tb_row, "BalanceLabel", 14, Color(0.55, 0.94, 0.64), "bal")
	bal_lbl.autowrap_mode = TextServer.AUTOWRAP_OFF
	_add_lbl(parent, "ReputationLabel", 12, Color(0.82, 0.90, 0.96), "rep")
	_add_lbl(parent, "WeatherBriefLabel", 12, Color(0.74, 0.88, 0.92), "weather")
	var tut := _make_styled_panel(parent, "TutorialSpotlightBanner",
		Color(0.10, 0.16, 0.22, 0.94), Color(0.32, 0.86, 0.96), 8, 10)
	tut.visible = false
	_ui["tut"] = tut
	var tb := _add_box(tut, true, "TutorialBannerVBox", 4)
	_add_lbl(tb, "TutorialTitleLabel", 13, Color(0.45, 0.94, 0.98), "tut_title")
	_add_lbl(tb, "TutorialBodyLabel", 12, Color(0.92, 0.96, 1.0), "tut_body")
	_add_btn(tb, "TutorialDismissButton", "Dismiss Tip", hide_tutorial_spotlight, 28.0)
	var tab_row := _add_box(parent, false, "HqTabBar", 6)
	for td in TAB_DEFS:
		var tid := str(td["id"])
		_btns["tab"][tid] = _add_btn(
			tab_row, str(td["name"]), str(td["label"]), func() -> void: set_active_tab(tid))
		_tab_contents[tid] = _add_box(parent, true, str(td["box"]), 8)
	_build_apron_tab(_tab_contents["loadout"] as VBoxContainer)
	_build_hangar_tab(_tab_contents["hangar"] as VBoxContainer)
	var sc_card := _make_styled_panel(parent, "NightScrambleCard",
		Color(0.22, 0.09, 0.11, 0.92), Color(0.96, 0.32, 0.28), 8, 8)
	sc_card.visible = false
	_ui["scramble"] = sc_card
	var sv := _add_box(sc_card, true, "NightScrambleVBox", 4)
	_add_lbl(sv, "NightScrambleLabel", 12, Color(1.0, 0.78, 0.64), "",
		"24H RESCUE STANDBY: High-reward Night/Dawn Alpine Scramble (1.5x Hazard Bonus)")
	_add_btn(sv, "NightScrambleButton", "24h On-Call Scramble",
		func() -> void: night_scramble_requested.emit(), 32.0)
	var act := _add_box(parent, false, "", 10)
	_start_shift_button = _add_btn(act, "StartShiftButton", "Start Operating Shift",
		func() -> void: start_shift_requested.emit(get_current_config()))
	_add_btn(act, "FreeFlightButton", "Free Flight / Training",
		func() -> void: free_flight_requested.emit())
	_end_shift_button = _add_btn(parent, "EndShiftButton", "End Shift & Evening Ledger",
		func() -> void: end_shift_requested.emit(), 34.0)
	_end_shift_button.visible = false
	_add_btn(parent, "HqReplayGuidesButton", "Replay Guides",
		func() -> void: replay_guides_requested.emit(), 30)


func _build_apron_tab(parent: VBoxContainer) -> void:
	_add_lbl(parent, "", 12, Color(0.94, 0.45, 0.47), "", "APRON HELICOPTER SELECTION")
	for ac_id in FLEET_ORDER:
		var row := _add_box(parent, false, "", 6)
		var ac := ac_id
		_btns["sel"][ac_id] = _add_btn(row, "FleetSelect_%s" % ac_id, ac_id,
			func() -> void: _on_apron_choice("ac", ac), 30, false, 180.0)
		var lbl := _add_lbl(row, "FleetStatusLabel_%s" % ac_id, 12, Color(0.84, 0.90, 0.96))
		lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		_fleet_status_labels[ac_id] = lbl
	_add_lbl(parent, "", 12, Color(0.94, 0.45, 0.47), "", "MISSION RIGGING")
	_populate_grid_btns(parent, RIG_DEFS, "RigButton_%s", _btns["rig"],
		func(rid: String) -> void: _on_apron_choice("rig", rid))
	_add_lbl(parent, "", 12, Color(0.94, 0.45, 0.47), "", "FUEL LOAD & HOVER CEILING CALCULATOR")
	_add_lbl(parent, "FuelValueLabel", 12, Color(0.90, 0.94, 0.98), "fuel")
	var fs := _init_range(parent, HSlider.new(), "FuelSlider", 15.0, 100.0, 65.0) as HSlider
	fs.focus_mode = Control.FOCUS_ALL
	fs.value_changed.connect(func(pv: float) -> void:
		_fuel_fraction = clampf(pv / 100.0, 0.15, 1.0)
		_refresh_hover_ceiling_readout(true)
		fuel_fraction_changed.emit(_fuel_fraction))
	_ui["fuel"] = fs
	var hb := _init_range(
		parent, ProgressBar.new(), "HoverCeilingBar", 0.0, 6500.0, 3500.0) as ProgressBar
	hb.show_percentage = false
	hb.custom_minimum_size = Vector2(0, 10)
	_ui["ceil_bar"] = hb
	var alt_row := _add_box(parent, false, "", 6)
	for alt_m in ALTITUDE_PRESETS_M:
		var k := str(roundi(alt_m))
		var pv := float(alt_m)
		_btns["alt"][k] = _add_btn(
			alt_row, "AltPreset_%s" % k, "%s m" % k, func() -> void: set_target_altitude_m(pv))
	_add_lbl(parent, "HoverCeilingLabel", 12, Color(0.84, 0.92, 0.98), "ceiling")
	_add_lbl(parent, "HoverWarningLabel", 12, Color(0.55, 0.94, 0.64), "warn")
	_add_lbl(parent, "", 12, Color(0.94, 0.45, 0.47), "", "ALPINE SEASON")
	_populate_grid_btns(parent, SEASON_DEFS, "SeasonButton_%s", _btns["season"],
		func(sid: String) -> void: _on_apron_choice("season", sid))
	var ct := _tab_contents["contracts"] as Control
	_add_lbl(ct, "", 12, Color(0.94, 0.45, 0.47), "", "DAILY CONTRACT BOARD")
	_add_lbl(ct, "ContractsEmptyLabel", 12, Color(0.75, 0.82, 0.90), "contracts_empty",
		"No daily contracts generated yet — start shift for dispatch.")
	_ui["contracts_box"] = _add_box(ct, true, "ContractsListBox", 8)


func _build_hangar_tab(parent: VBoxContainer) -> void:
	_add_lbl(parent, "", 12, Color(0.94, 0.45, 0.47), "", "FLEET ACQUISITION & WORKSHOP BAYS")
	for ac_id in FLEET_ORDER:
		var row := _add_box(parent, false, "", 6)
		var lbl := _add_lbl(row, "HangarStatusLabel_%s" % ac_id, 12, Color(0.84, 0.90, 0.96))
		lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		_hangar_status_labels[ac_id] = lbl
		var ac := ac_id
		_btns["buy"][ac_id] = _add_btn(row, "FleetBuy_%s" % ac_id, "Buy",
			func() -> void: aircraft_purchase_requested.emit(ac), 30, false, 125.0)
		var rb := _add_btn(row, "RushRepair_%s" % ac_id, "Rush Repair",
			func() -> void: rush_repair_requested.emit(ac), 30, false, 130.0)
		rb.visible = false
		_btns["rush"][ac_id] = rb
	_add_lbl(parent, "", 12, Color(0.94, 0.45, 0.47), "", "STAFF ROSTER & HIRING")
	_add_lbl(parent, "StaffSummaryLabel", 12, Color(0.84, 0.90, 0.96), "staff")
	for rdef in STAFF_ROLES:
		var rid := str(rdef["id"])
		_btns["hire"][rid] = _add_btn(parent, "HireButton_%s" % rid, "Hire %s" % str(rdef["label"]),
			func() -> void: staff_hire_requested.emit(rid), 32.0, false)
	_add_lbl(parent, "", 12, Color(0.94, 0.45, 0.47), "", "AI CREW ROUTE ASSIGNMENTS")
	for ac_id in FLEET_ORDER:
		var rac := ac_id
		_btns["ai"][ac_id] = _add_btn(parent, "AiRouteButton_%s" % ac_id, ac_id, func() -> void:
			var idx := (AI_ROUTE_CYCLE.find(str(_ai_routes.get(rac, "none"))) + 1) % AI_ROUTE_CYCLE.size()
			var nr := str(AI_ROUTE_CYCLE[idx])
			_ai_routes[rac] = nr
			_refresh_fleet_rows()
			ai_route_assigned.emit(rac, nr), 32.0, false)
	_add_lbl(parent, "", 12, Color(0.94, 0.45, 0.47), "", "HELIPORT UPGRADES")
	_populate_grid_btns(parent, UPGRADE_DEFS, "UpgradeButton_%s", _btns["upg"],
		func(uid: String) -> void: upgrade_requested.emit(uid))


func _init_range(parent: Control, r: Range, nm: String, lo: float, hi: float, v: float) -> Range:
	r.name = nm; r.min_value = lo; r.max_value = hi; r.value = v
	parent.add_child(r); return r


func _make_styled_panel(
	parent: Control, nm: String, bg: Color, bd: Color, r: int, m: int
) -> PanelContainer:
	var p := PanelContainer.new(); p.name = nm; p.mouse_filter = Control.MOUSE_FILTER_STOP
	var s := StyleBoxFlat.new(); s.bg_color = bg; s.border_color = bd
	s.set_border_width_all(2); s.set_corner_radius_all(r); s.set_content_margin_all(m)
	p.add_theme_stylebox_override("panel", s); parent.add_child(p); return p


func _populate_grid_btns(
	parent: Control, defs: Array, fmt: String, target: Dictionary, cb: Callable
) -> void:
	var g := GridContainer.new(); g.columns = 2
	g.add_theme_constant_override("h_separation", 6); g.add_theme_constant_override("v_separation", 6)
	parent.add_child(g)
	for d in defs:
		var did := str(d["id"])
		target[did] = _add_btn(g, fmt % did, str(d["label"]), func() -> void: cb.call(did))


func _add_box(parent: Control, vert: bool, nm: String = "", sep: int = 6) -> BoxContainer:
	var box: BoxContainer = VBoxContainer.new() if vert else HBoxContainer.new()
	box.name = nm if not nm.is_empty() else "Box"
	if vert:
		box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_theme_constant_override("separation", sep); parent.add_child(box); return box


func _add_lbl(parent: Control, nm: String, sz: int, col: Color, key := "", txt := "") -> Label:
	var lbl := Label.new(); lbl.name = nm if not nm.is_empty() else "Lbl"; lbl.text = txt
	lbl.add_theme_font_size_override("font_size", sz); lbl.add_theme_color_override("font_color", col)
	lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART; parent.add_child(lbl)
	if not key.is_empty():
		_lbl[key] = lbl
	return lbl


func _add_btn(
	parent: Control, nm: String, txt: String, cb: Callable, mh := 32.0, eh := true, mw := 0.0
) -> Button:
	var btn := Button.new(); btn.name = nm; btn.text = txt; btn.focus_mode = Control.FOCUS_ALL
	btn.custom_minimum_size = Vector2(mw, mh)
	if eh:
		btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	btn.pressed.connect(cb); parent.add_child(btn); return btn
