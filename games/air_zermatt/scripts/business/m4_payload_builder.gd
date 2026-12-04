class_name M4PayloadBuilder
extends RefCounted
## Pure static payload builders and rig/crew helpers for M4OpsBridge.


static func apply_rig_to_winch(winch_controller: WinchController, rig_id: String) -> void:
	if winch_controller == null:
		return
	if winch_controller.active_rig != null and winch_controller.active_rig.has_load():
		winch_controller.active_rig.unhook_load()
	match rig_id:
		ShiftContractBoard.RIG_VIP:
			winch_controller.active_rig = winch_controller.sling_rig
			winch_controller.sling_rig.set_cable_length(0.0)
		ShiftContractBoard.RIG_BELLY_HOOK:
			winch_controller.active_rig = winch_controller.sling_rig
			winch_controller.sling_rig.configure_rig(WinchRig.RigType.BELLY_SLING)
			winch_controller.sling_rig.set_cable_length(16.0)
		ShiftContractBoard.RIG_BELLY_LONGLINE:
			winch_controller.active_rig = winch_controller.sling_rig
			winch_controller.sling_rig.configure_rig(WinchRig.RigType.BELLY_SLING)
			winch_controller.sling_rig.set_cable_length(25.0)
		ShiftContractBoard.RIG_SIDE_HOIST:
			winch_controller.active_rig = winch_controller.hoist_rig
			winch_controller.hoist_rig.configure_rig(WinchRig.RigType.SIDE_HOIST)
			winch_controller.hoist_rig.set_cable_length(2.0)


static func sync_staff_to_ai_route(
	staff_roster: StaffRoster,
	fleet_manager: FleetManager,
	aircraft_id: String,
	route_kind: String
) -> void:
	for member in staff_roster.get_staff_by_role("pilot"):
		var sid := String(member["id"])
		if String(member.get("assigned_aircraft_id", "")) == aircraft_id:
			staff_roster.unassign_staff(sid, fleet_manager)
		if route_kind == "none" and bool(member.get("standby_rescue", false)):
			staff_roster.set_standby_rescue(sid, false, fleet_manager)
	if route_kind == "none":
		return
	for member in staff_roster.get_staff_by_role("pilot"):
		var sid := String(member["id"])
		if not String(member.get("assigned_aircraft_id", "")).is_empty():
			continue
		if route_kind == "rescue_standby":
			staff_roster.set_standby_rescue(sid, true, fleet_manager)
			return
		if not bool(member.get("standby_rescue", false)):
			staff_roster.assign_to_aircraft(sid, aircraft_id, fleet_manager)
			return


static func find_standby_rescue_aircraft_id(
	fleet_manager: FleetManager,
	p_ai_routes: Dictionary
) -> String:
	for ac_id in FleetManager.ROSTER_ORDER:
		if ac_id == fleet_manager.active_aircraft_id:
			continue
		if fleet_manager.is_airworthy(ac_id) and String(p_ai_routes.get(ac_id, "")) == "rescue_standby":
			return ac_id
	for ac_id in FleetManager.ROSTER_ORDER:
		if ac_id != fleet_manager.active_aircraft_id and fleet_manager.is_airworthy(ac_id):
			return ac_id
	return ""


static func has_standby_rescue_capacity(
	fleet_manager: FleetManager,
	staff_roster: StaffRoster,
	p_ai_routes: Dictionary
) -> bool:
	if find_standby_rescue_aircraft_id(fleet_manager, p_ai_routes).is_empty():
		return false
	if staff_roster.has_standby_rescue_crew():
		return true
	for ac_id in p_ai_routes.keys():
		if (
			String(p_ai_routes[ac_id]) == "rescue_standby"
			and fleet_manager.is_airworthy(String(ac_id))
		):
			return true
	return false


static func get_standby_crew_label(
	fleet_manager: FleetManager,
	staff_roster: StaffRoster,
	p_ai_routes: Dictionary,
	brand: BrandCatalog
) -> String:
	var standby_list := staff_roster.get_standby_rescue_crew()
	if not standby_list.is_empty():
		return String(standby_list[0].get("name", "Standby Rescue Crew"))
	var ac_id := find_standby_rescue_aircraft_id(fleet_manager, p_ai_routes)
	if not ac_id.is_empty():
		return "%s Standby Crew" % brand.get_registration(ac_id)
	return "Standby Rescue Crew"


static func collect_crash_damage_summary(winch_controller: WinchController) -> Dictionary:
	if winch_controller != null and winch_controller.mission_spawner != null:
		var jobs := winch_controller.mission_spawner.jobs
		if jobs != null and jobs.damage_tracker != null:
			if not jobs.damage_tracker.crashed:
				jobs.damage_tracker.record_airframe_impact(14.0)
			return jobs.damage_tracker.get_summary()
	var tracker := DamageTracker.new()
	tracker.record_airframe_impact(14.0)
	return tracker.get_summary()


static func build_hq_morning_state(
	economy: CompanyEconomy,
	fleet_manager: FleetManager,
	staff_roster: StaffRoster,
	p_ai_routes: Dictionary,
	p_fuel_fraction_pref: float,
	wind_vec: Vector3
) -> Dictionary:
	var active_ac := fleet_manager.active_aircraft_id
	var ship := fleet_manager.get_aircraft(active_ac)
	var spec := fleet_manager.get_spec(active_ac)
	var cap := spec.fuel_capacity_kg if spec != null else 426.0
	var fuel_frac := clampf(
		float(ship.get("fuel_kg", cap * p_fuel_fraction_pref)) / cap, 0.15, 1.0
	)

	var fleet_dict := {}
	for ac_id in FleetManager.ROSTER_ORDER:
		var item := fleet_manager.get_aircraft(ac_id)
		fleet_dict[ac_id] = {
			"owned": bool(item.get("owned", false)),
			"grounded_days_remaining": int(item.get("grounded_days_remaining", 0)),
			"airworthy": fleet_manager.is_airworthy(ac_id),
			"purchasable": fleet_manager.is_purchasable(ac_id),
			"purchase_cost_chf": int(item.get("purchase_price_chf", 0)),
			"assigned_route": String(p_ai_routes.get(ac_id, "none")),
			"wear_hours": float(item.get("wear_hours", 0.0)),
		}

	var upg_dict := {}
	for uid in CompanyEconomy.UPGRADE_IDS:
		upg_dict[uid] = {
			"level": economy.get_upgrade_level(uid),
			"max_level": CompanyEconomy.MAX_UPGRADE_LEVEL,
			"cost_chf": economy.get_upgrade_cost_chf(uid),
		}

	var wind_kmh := Vector2(wind_vec.x, wind_vec.z).length() * 3.6
	var wind_dir := (
		int(fposmod(rad_to_deg(atan2(-wind_vec.x, -wind_vec.z)), 360.0))
		if wind_kmh > 0.5
		else 235
	)

	return {
		"day_index": economy.day_index,
		"balance_chf": economy.balance_chf,
		"reputation": economy.reputation.duplicate(),
		"weather": {
			"wind_dir_deg": wind_dir,
			"wind_speed_kmh": wind_kmh,
			"temp_c": 4.0,
			"visibility_km": 22.0,
			"summary": "Wx Station Lv.%d — %s" % [
				economy.get_upgrade_level("weather_station"),
				"Clear alpine ridge wind." if wind_kmh < 25.0 else "Strong ridge gusts.",
			],
		},
		"selected_aircraft_id": active_ac,
		"selected_rig_id": String(ship.get("assigned_rig", "belly_hook")),
		"fuel_fraction": fuel_frac,
		"target_altitude_m": 3300.0,
		"payload_kg": 0.0,
		"rig_masses": HoverCeilingCalc.RIG_MASS_KG,
		"fleet": fleet_dict,
		"staff": {
			"pilots": staff_roster.get_staff_by_role("pilot").size(),
			"winch_medics": staff_roster.get_staff_by_role("winch_medic").size(),
			"mechanics": staff_roster.get_staff_by_role("mechanic").size(),
			"hire_costs": HqShiftOverlay.DEFAULT_HIRE_COSTS,
		},
		"upgrades": upg_dict,
	}


static func build_evening_ui_ledger(
	econ_ledger: Dictionary,
	shift_ledger: Dictionary,
	fleet_manager: FleetManager,
	brand: BrandCatalog
) -> Dictionary:
	var grounded := {}
	for ac_id in FleetManager.ROSTER_ORDER:
		var item := fleet_manager.get_aircraft(ac_id)
		var days := int(item.get("grounded_days_remaining", 0))
		if bool(item.get("owned", false)) and days > 0:
			grounded[ac_id] = days
	var total_maint := int(econ_ledger.get("maintenance_bill_chf", 0))
	var deductible := mini(int(shift_ledger.get("insurance_deductible_chf", 0)), total_maint)
	var repair_only := maxi(total_maint - deductible, 0)
	var rev_items: Array[Dictionary] = []
	var raw_sorties: Variant = econ_ledger.get("ai_sorties", [])
	if raw_sorties is Array:
		for s in raw_sorties:
			if s is Dictionary:
				var ac_id := String(s.get("aircraft_id", "lama"))
				rev_items.append({
					"label": "%s (%s)" % [
						String(s.get("staff_name", "AI Crew")),
						brand.get_registration(ac_id),
					],
					"amount_chf": int(s.get("revenue_chf", 0)),
				})
	return {
		"day_index": int(econ_ledger.get("day_index", 1)),
		"player_contracts_chf": int(econ_ledger.get("contract_revenue_chf", 0)),
		"ai_sorties_chf": int(econ_ledger.get("ai_sortie_revenue_chf", 0)),
		"total_revenue_chf": int(econ_ledger.get("total_revenue_chf", 0)),
		"revenue_items": rev_items,
		"fuel_cost_chf": int(econ_ledger.get("fuel_cost_chf", 0)),
		"maintenance_cost_chf": repair_only,
		"crash_deductible_chf": deductible,
		"staff_salaries_chf": int(econ_ledger.get("staff_salary_chf", 0)),
		"upkeep_chf": int(econ_ledger.get("loan_upkeep_chf", 0)),
		"total_expenses_chf": int(econ_ledger.get("total_expenses_chf", 0)),
		"net_chf": int(econ_ledger.get("net_change_chf", 0)),
		"ending_balance_chf": int(econ_ledger.get("ending_balance_chf", 0)),
		"reputation_deltas": econ_ledger.get("reputation_deltas", {}),
		"repairs_completed": econ_ledger.get("newly_airworthy_aircraft", []),
		"grounded_ships": grounded,
	}


static func build_kneeboard_shift_state(
	shift_director: ShiftDirector,
	economy: CompanyEconomy,
	heli: HeliBody,
	ai_fleet: AIFleetSpline,
	p_active_ai_sorties: Dictionary,
	p_ai_routes: Dictionary
) -> Dictionary:
	var spec := heli.spec if heli != null else null
	var fuel_kg := heli.fuel_kg if heli != null else 0.0
	var fuel_cap := spec.fuel_capacity_kg if spec != null else 426.0
	var rig_id := shift_director.active_rig_id
	var hover_eval := HoverCeilingCalc.evaluate_mission_envelope(
		spec, fuel_kg, HoverCeilingCalc.get_rig_mass_kg(rig_id), 0.0, 3300.0
	)
	var ai_entries: Array[Dictionary] = []
	for ac_id in FleetManager.ROSTER_ORDER:
		if p_active_ai_sorties.has(ac_id):
			var sid := String(p_active_ai_sorties[ac_id])
			var info := ai_fleet.get_sortie_info(sid) if ai_fleet != null else {}
			ai_entries.append({
				"aircraft_id": ac_id,
				"route_label": String(info.get("route_kind", p_ai_routes.get(ac_id, "active"))),
			})
		elif String(p_ai_routes.get(ac_id, "none")) != "none":
			ai_entries.append({
				"aircraft_id": ac_id,
				"route_label": String(p_ai_routes[ac_id]),
			})
	var phase_names := ["FREE_FLIGHT", "MORNING_PREP", "LIVE_SHIFT", "EVENING_LEDGER"]
	var phase_idx := clampi(int(shift_director.phase), 0, phase_names.size() - 1)
	return {
		"phase": phase_names[phase_idx],
		"in_live_shift": shift_director.phase == ShiftDirector.Phase.LIVE_SHIFT,
		"shift_hours": shift_director.shift_clock_hours,
		"balance_chf": economy.balance_chf,
		"reputation": economy.reputation,
		"active_rig_id": rig_id,
		"fuel_kg": fuel_kg,
		"fuel_pct": (fuel_kg / maxf(fuel_cap, 1.0)) * 100.0,
		"pad_service_available": shift_director.pad_service_available,
		"pad_id": shift_director.active_pad_id,
		"hover_eval": hover_eval,
		"total_mass_kg": heli.mass if heli != null else 0.0,
		"mtow_kg": spec.max_takeoff_weight_kg if spec != null else 0.0,
		"ai_fleet": ai_entries,
	}
