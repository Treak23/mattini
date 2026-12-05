class_name M4OpsBridge
extends Node
## Coordinates M4 economy, fleet, staff, shift loop, AI spline sorties, and HQ/kneeboard UI.

var main: AirZermattMain = null
var ai_routes: Dictionary = {}
var active_ai_sorties: Dictionary = {}
var fuel_fraction_pref: float = 0.65
var selected_initial_contract_id: String = ""
var last_shift_ledger: Dictionary = {}
var last_evening_ui_ledger: Dictionary = {}
var _helipad_auto_open_armed: bool = false
var _helipad_settled_s: float = 0.0


func setup(p_main: AirZermattMain) -> void:
	main = p_main
	main.fleet_manager = FleetManager.new(main.brand)
	main.staff_roster = StaffRoster.new()
	main.economy = CompanyEconomy.new(main.fleet_manager, main.staff_roster)

	main.shift_director = main.get_node_or_null("ShiftDirector") as ShiftDirector
	if main.shift_director == null:
		main.shift_director = ShiftDirector.new()
		main.shift_director.name = "ShiftDirector"
		main.add_child(main.shift_director)
	main.shift_contract_board = main.shift_director.contract_board
	main.rescue_interrupt_controller = main.shift_director.get_rescue_controller()

	main.ai_fleet = main.get_node_or_null("AIFleetSpline") as AIFleetSpline
	if main.ai_fleet == null:
		main.ai_fleet = AIFleetSpline.new()
		main.ai_fleet.name = "AIFleetSpline"
		main.ai_fleet.brand = main.brand
		main.add_child(main.ai_fleet)

	main.hq_overlay = main.get_node_or_null("HqShiftOverlay") as HqShiftOverlay
	if main.hq_overlay == null:
		main.hq_overlay = HqShiftOverlay.new()
		main.hq_overlay.name = "HqShiftOverlay"
		main.hq_overlay.brand = main.brand
		main.add_child(main.hq_overlay)

	main.tutorial_director = main.get_node_or_null("CareerTutorialDirector") as CareerTutorialDirector
	if main.tutorial_director == null:
		main.tutorial_director = CareerTutorialDirector.new()
		main.tutorial_director.name = "CareerTutorialDirector"
		main.add_child(main.tutorial_director)
	main.tutorial_director.bind_to_main(main)

	_connect_signals()
	main.shift_director.enter_free_flight()
	sync_kneeboard_m4()


func _connect_signals() -> void:
	var jobs := main.winch_controller.mission_spawner.jobs
	if not jobs.job_completed.is_connected(_on_proving_job_completed):
		jobs.job_completed.connect(_on_proving_job_completed)
	if not jobs.job_failed.is_connected(_on_proving_job_failed):
		jobs.job_failed.connect(_on_proving_job_failed)

	main.shift_director.phase_changed.connect(_on_shift_phase_changed)
	main.shift_director.shift_clock_updated.connect(_on_shift_clock_updated)
	main.shift_director.contract_activated.connect(_on_shift_contract_activated)
	main.shift_director.contract_finished.connect(_on_shift_contract_finished)
	main.shift_director.pad_service_changed.connect(_on_pad_service_changed)

	main.rescue_interrupt_controller.pager_triggered.connect(_on_rescue_pager_triggered)
	main.rescue_interrupt_controller.pager_timer_updated.connect(_on_rescue_pager_timer_updated)
	main.rescue_interrupt_controller.pager_resolved.connect(_on_rescue_pager_resolved)

	main.ai_fleet.ai_sortie_completed.connect(_on_ai_sortie_completed)

	main.hq_overlay.start_shift_requested.connect(_on_hq_start_shift_requested)
	if main.hq_overlay.has_signal("end_shift_requested"):
		main.hq_overlay.end_shift_requested.connect(_on_hq_end_shift_requested)
	main.hq_overlay.free_flight_requested.connect(_on_hq_free_flight_requested)
	main.hq_overlay.aircraft_selected.connect(_on_hq_aircraft_selected)
	main.hq_overlay.aircraft_purchase_requested.connect(_on_hq_aircraft_purchase_requested)
	main.hq_overlay.rig_selected.connect(_on_hq_rig_selected)
	main.hq_overlay.fuel_fraction_changed.connect(_on_hq_fuel_fraction_changed)
	main.hq_overlay.staff_hire_requested.connect(_on_hq_staff_hire_requested)
	main.hq_overlay.ai_route_assigned.connect(_on_hq_ai_route_assigned)
	main.hq_overlay.upgrade_requested.connect(_on_hq_upgrade_requested)
	main.hq_overlay.advance_day_requested.connect(_on_hq_advance_day_requested)
	main.hq_overlay.stage_tab_changed.connect(_on_hq_stage_tab_changed)
	main.hq_overlay.season_selected.connect(_on_hq_season_selected)
	main.hq_overlay.contract_selected.connect(_on_hq_contract_selected)
	main.hq_overlay.rush_repair_requested.connect(_on_hq_rush_repair_requested)
	main.hq_overlay.overlay_closed.connect(_on_hq_overlay_closed)
	if main.hq_overlay.has_signal("night_scramble_requested"):
		var ncb := _on_hq_night_scramble_requested
		if not main.hq_overlay.is_connected("night_scramble_requested", ncb):
			main.hq_overlay.connect("night_scramble_requested", ncb)
	if main.kneeboard != null:
		if main.kneeboard.has_signal("map_pin_requested"):
			var pcb := _on_kneeboard_map_pin_requested
			if not main.kneeboard.is_connected("map_pin_requested", pcb):
				main.kneeboard.connect("map_pin_requested", pcb)
		if main.kneeboard.m4_extension != null:
			var m4 := main.kneeboard.m4_extension
			m4.open_hq_prep_requested.connect(open_hq_operations)
			m4.pad_refuel_requested.connect(request_pad_refuel)
			m4.pad_rig_swap_requested.connect(request_pad_rig_swap)
			m4.rescue_divert_requested.connect(accept_rescue_divert)
			m4.rescue_dispatch_ai_requested.connect(dispatch_rescue_ai)
			m4.rescue_decline_requested.connect(decline_rescue_interrupt)


func configure_world_context(
	heliport_pos: Vector3,
	landmarks: Array,
	height_query: Callable
) -> void:
	if main.heliport_ops_stage != null:
		main.heliport_ops_stage.configure_stage(heliport_pos, main.brand)
		sync_heliport_stage_fleet()
	if main.ai_fleet != null:
		main.ai_fleet.configure(heliport_pos, landmarks, height_query, main.brand)
		if main.shift_director != null and main.shift_director.phase == ShiftDirector.Phase.LIVE_SHIFT:
			_launch_configured_ai_sorties()
	if main.shift_director != null:
		main.shift_director._configure_pads_from_landmarks(landmarks, heliport_pos)
		main.shift_director._heliport_pos = heliport_pos
		if main.rescue_interrupt_controller != null:
			main.rescue_interrupt_controller.configure(main.economy.day_index, landmarks, heliport_pos)
	if (
		main.winch_controller != null
		and main.winch_controller.mission_spawner != null
		and main.winch_controller.mission_spawner.jobs != null
	):
		var peak_pts: Array[Vector3] = []
		for raw_lm in landmarks:
			if raw_lm is Dictionary and String((raw_lm as Dictionary).get("kind", "")) == "peak":
				var lm_d := raw_lm as Dictionary
				var pval: Variant = lm_d.get("local", lm_d.get("position", lm_d.get("pos", null)))
				if pval is Vector3:
					peak_pts.append(pval as Vector3)
		main.winch_controller.mission_spawner.jobs.peak_positions = peak_pts
	sync_kneeboard_m4()


func step_shift(delta: float) -> void:
	if main == null or main.shift_director == null or main.heli == null:
		return
	if main.shift_director.phase == ShiftDirector.Phase.LIVE_SHIFT:
		if main.fleet_manager != null and main.heli.spec != null:
			main.fleet_manager.set_fuel_kg(
				main.fleet_manager.active_aircraft_id, main.heli.fuel_kg
			)
			main.shift_director.active_fuel_kg = main.heli.fuel_kg
			main.shift_director.active_fuel_capacity_kg = main.heli.spec.fuel_capacity_kg
		main.shift_director.step_shift(delta, {
			"heli_pos": main.heli.global_position,
			"heli_vel": main.heli.linear_velocity,
			"agl_m": main.heli.agl_m,
		})
		if main.tutorial_director != null:
			main.tutorial_director.step_from_main(main)
	M5OpsCoordinator._sync_passenger_metric(main)
	if main.kneeboard != null and main.kneeboard.is_open():
		sync_kneeboard_m4()


func open_hq_operations() -> void:
	if main.hq_overlay == null:
		return
	if (
		main.shift_director != null
		and main.shift_director.phase == ShiftDirector.Phase.EVENING_LEDGER
		and not last_evening_ui_ledger.is_empty()
	):
		_disarm_helipad_auto_open()
		sync_heliport_stage_fleet()
		main.hq_overlay.show_evening_ledger(last_evening_ui_ledger)
		apply_stage_camera_view("hangar")
		main.sync_modal_input_locks()
		return
	if (
		main.shift_director != null
		and main.shift_director.phase == ShiftDirector.Phase.LIVE_SHIFT
	):
		open_mid_shift_turnaround()
		return
	open_morning_hq_prep()


func open_mid_shift_turnaround() -> void:
	M5OpsCoordinator.open_mid_shift_turnaround(self, main)


func open_morning_hq_prep() -> void:
	if main.shift_director == null or main.hq_overlay == null:
		return
	_disarm_helipad_auto_open()
	if not main.fleet_manager.is_airworthy(main.fleet_manager.active_aircraft_id):
		var fallback := _first_airworthy_aircraft_id()
		if not fallback.is_empty():
			main.fleet_manager.select_aircraft(fallback)
	if (
		main.heli != null
		and main.heli.spec != null
		and main.heli.spec.id != main.fleet_manager.active_aircraft_id
	):
		var active_ship := main.fleet_manager.get_aircraft(main.fleet_manager.active_aircraft_id)
		var active_spec := main.fleet_manager.get_spec(main.fleet_manager.active_aircraft_id)
		var cap := active_spec.fuel_capacity_kg if active_spec != null else 426.0
		var frac := clampf(
			float(active_ship.get("fuel_kg", cap * fuel_fraction_pref)) / maxf(cap, 1.0),
			0.15,
			1.0,
		)
		_switch_active_helicopter(main.fleet_manager.active_aircraft_id, frac)
	if main.season_controller != null:
		main.season_controller.set_career_day(main.economy.day_index)
	var landmarks := _get_current_landmarks()
	var heliport_pos := _get_current_heliport_pos()
	main.shift_director.enter_morning_prep(
		main.economy.day_index,
		landmarks,
		main.economy.reputation,
		heliport_pos,
		main.get_active_season_id(),
	)
	sync_heliport_stage_fleet()
	main.hq_overlay.show_morning_prep(_build_hq_morning_state())
	apply_stage_camera_view(main.hq_overlay.get_active_tab())
	main.sync_modal_input_locks()
	if main.tutorial_director != null:
		main.tutorial_director.maybe_start_welcome_hq_tour(main.economy.day_index)
	sync_kneeboard_m4()


func start_live_shift_from_config(config: Dictionary) -> bool:
	if main.shift_director == null or main.fleet_manager == null:
		return false
	if config.has("season_id") and not String(config.get("season_id", "")).is_empty():
		main.set_season(String(config["season_id"]))
	var ac_id := String(config.get("aircraft_id", main.fleet_manager.active_aircraft_id))
	if not main.fleet_manager.is_airworthy(ac_id):
		ac_id = _first_airworthy_aircraft_id()
	if ac_id.is_empty():
		return false

	main.fleet_manager.select_aircraft(ac_id)
	var rig_id := String(config.get("rig_id", "belly_hook"))
	main.fleet_manager.set_assigned_rig(ac_id, rig_id)

	var fuel_frac := clampf(float(config.get("fuel_fraction", fuel_fraction_pref)), 0.15, 1.0)
	fuel_fraction_pref = fuel_frac
	var spec := main.fleet_manager.get_spec(ac_id)
	var fuel_cap := spec.fuel_capacity_kg if spec != null else 426.0
	var fuel_kg := fuel_cap * fuel_frac
	main.fleet_manager.set_fuel_kg(ac_id, fuel_kg)

	var cfg_routes: Variant = config.get("ai_routes", {})
	if cfg_routes is Dictionary:
		for key in (cfg_routes as Dictionary).keys():
			ai_routes[String(key)] = String((cfg_routes as Dictionary)[key])
	ai_routes[ac_id] = "none"

	M5OpsCoordinator.prepare_heli_for_flight(main, true)
	_switch_active_helicopter(ac_id, fuel_frac)
	M4PayloadBuilder.apply_rig_to_winch(main.winch_controller, rig_id)

	var requested_cid := String(config.get("selected_contract_id", selected_initial_contract_id))
	var initial_contract: Dictionary = {}
	if not requested_cid.is_empty() and main.shift_contract_board != null:
		var cand := main.shift_contract_board.get_contract_by_id(requested_cid)
		if (
			not cand.is_empty()
			and String(cand.get("status", ShiftContractBoard.STATUS_AVAILABLE))
			== ShiftContractBoard.STATUS_AVAILABLE
		):
			initial_contract = cand
	if initial_contract.is_empty():
		initial_contract = _pick_initial_contract_for_rig(rig_id)
	var initial_id := String(initial_contract.get("contract_id", ""))
	var started := main.shift_director.start_live_shift({
		"day_index": main.economy.day_index,
		"aircraft_id": ac_id,
		"rig_id": rig_id,
		"side_hoist_owned": M5OpsCoordinator._is_side_hoist_owned(main),
		"fuel_capacity_kg": fuel_cap,
		"fuel_kg": fuel_kg,
		"airworthy_ship_count": main.fleet_manager.get_airworthy_aircraft_ids().size(),
		"standby_rescue_crew": M4PayloadBuilder.has_standby_rescue_capacity(
			main.fleet_manager, main.staff_roster, ai_routes
		),
		"standby_crew_label": M4PayloadBuilder.get_standby_crew_label(
			main.fleet_manager, main.staff_roster, ai_routes, main.brand
		),
		"reputations": main.economy.reputation,
		"heliport_pos": _get_current_heliport_pos(),
		"initial_contract_id": initial_id,
	})
	if started:
		_disarm_helipad_auto_open()
		if main.hq_overlay != null and main.hq_overlay.is_open():
			main.hq_overlay.hide_overlay()
		release_stage_camera_if_idle()
		selected_initial_contract_id = ""
		M5OpsCoordinator.sync_rig_and_contract_mass(main, rig_id, initial_contract)
		sync_heliport_stage_fleet()
		_launch_configured_ai_sorties()
		sync_kneeboard_m4()
		if main.tutorial_director != null:
			main.tutorial_director.complete_welcome_hq_tour()
			if main.economy.day_index == 1:
				main.tutorial_director.start_guided_first_mission()
		main.sync_modal_input_locks()
		main.autosave_career()
	return started


func resume_live_shift_from_turnaround(config: Dictionary) -> bool:
	return M5OpsCoordinator.resume_live_shift_from_turnaround(self, main, config)


func step_helipad_auto_open(dt: float, telemetry: Dictionary = {}) -> void:
	M5OpsCoordinator.step_helipad_auto_open(self, main, dt, telemetry)


func _disarm_helipad_auto_open() -> void:
	_helipad_auto_open_armed = false
	_helipad_settled_s = 0.0


func request_pad_refuel() -> Dictionary:
	if main.shift_director == null or main.heli == null or main.heli.spec == null:
		return {"ok": false, "reason": "Aircraft unavailable."}
	var cap := main.heli.spec.fuel_capacity_kg
	var price_per_kg := main.economy.get_fuel_price_per_kg_chf()
	var res := main.shift_director.service_refuel_on_pad(main.heli.fuel_kg, cap, price_per_kg)
	if bool(res.get("ok", false)):
		var added_kg := float(res.get("added_kg", 0.0))
		var cost := main.economy.record_fuel_cost(added_kg)
		main.fleet_manager.set_fuel_kg(main.fleet_manager.active_aircraft_id, cap)
		main.heli.fuel_kg = cap
		main.heli.mass = main.heli.spec.get_default_payload_mass_kg(1.0)
		fuel_fraction_pref = 1.0
		if main.kneeboard != null:
			main.transmit_radio_callout(
				"Pad Service: Refueled +%.0f kg (CHF %d) at %s."
				% [added_kg, cost, String(res.get("pad_id", "Pad"))], 3.5, {"sender": "PAD CREW"},
			)
		sync_kneeboard_m4()
	elif main.kneeboard != null:
		main.transmit_radio_callout(
			String(res.get("reason", "Refuel unavailable.")), 3.0,
			{"sender": "PAD CREW", "priority": "caution"},
		)
	return res


func request_pad_rig_swap(rig_id: String) -> Dictionary:
	if main.shift_director == null:
		return {"ok": false, "reason": "Shift director unavailable."}
	var res := main.shift_director.service_swap_rig_on_pad(rig_id)
	if bool(res.get("ok", false)):
		main.fleet_manager.set_assigned_rig(main.fleet_manager.active_aircraft_id, rig_id)
		M4PayloadBuilder.apply_rig_to_winch(main.winch_controller, rig_id)
		var active_c := main.shift_director.get_active_contract()
		M5OpsCoordinator.sync_rig_and_contract_mass(main, rig_id, active_c)
		if main.kneeboard != null:
			main.transmit_radio_callout("Pad Crew: Rig swapped to %s." % rig_id, 3.0, {"sender": "PAD CREW"})
		sync_kneeboard_m4()
	elif main.kneeboard != null:
		main.transmit_radio_callout(
			String(res.get("reason", "Rig swap unavailable.")), 3.0,
			{"sender": "PAD CREW", "priority": "caution"},
		)
	return res


func accept_rescue_divert() -> Dictionary:
	if main.shift_director == null:
		return {"ok": false, "reason": "Shift director unavailable."}
	var res := main.shift_director.resolve_interrupt_divert()
	if bool(res.get("ok", false)):
		main.economy.adjust_reputation(
			ShiftContractBoard.PILLAR_RESCUE, float(res.get("reputation_delta", 0.0))
		)
		_clear_pager_and_callout(
			"DIVERTED TO RESCUE: %s — Side Hoist armed!" % String(res.get("site_name", "")),
			4.5,
			{
				"sender": "DISPATCH",
				"target_pos": res.get("target_pos", Vector3.ZERO),
				"target_label": String(res.get("site_name", "Rescue")),
			}
		)
	return res


func dispatch_rescue_ai() -> Dictionary:
	if main.shift_director == null or main.rescue_interrupt_controller == null:
		return {"ok": false, "reason": "Rescue controller unavailable."}
	var active_irq := main.rescue_interrupt_controller.get_active_interrupt()
	var target_pos: Vector3 = active_irq.get("target_pos", ProvingGroundBuilder.CLIFF_LEDGE_POS)
	var standby_ac := M4PayloadBuilder.find_standby_rescue_aircraft_id(
		main.fleet_manager, ai_routes
	)
	var has_standby := (
		not standby_ac.is_empty()
		and M4PayloadBuilder.has_standby_rescue_capacity(
			main.fleet_manager, main.staff_roster, ai_routes
		)
	)
	var res := main.shift_director.resolve_interrupt_dispatch_ai(
		has_standby,
		M4PayloadBuilder.get_standby_crew_label(
			main.fleet_manager, main.staff_roster, ai_routes, main.brand
		)
	)
	if bool(res.get("ok", false)):
		main.economy.record_ai_sortie_revenue(int(res.get("payout_chf", 0)))
		main.economy.adjust_reputation(
			ShiftContractBoard.PILLAR_RESCUE, float(res.get("reputation_delta", 0.0))
		)
		if main.ai_fleet != null and not standby_ac.is_empty():
			active_ai_sorties[standby_ac] = main.ai_fleet.scramble_ai_rescue(
				standby_ac, target_pos, main.brand
			)
		_clear_pager_and_callout(
			"AI RESCUE SCRAMBLED: %s en route to %s!"
			% [main.brand.get_registration(standby_ac), String(res.get("site_name", ""))],
			4.5,
			{"sender": "DISPATCH"}
		)
	else:
		main.transmit_radio_callout(
			String(res.get("reason", "No standby rescue crew available.")),
			3.5,
			{"sender": "DISPATCH", "priority": "caution"}
		)
	return res


func decline_rescue_interrupt() -> Dictionary:
	if main.shift_director == null:
		return {"ok": false, "reason": "Shift director unavailable."}
	var res := main.shift_director.resolve_interrupt_decline()
	if bool(res.get("ok", false)):
		var rep_delta := float(res.get("reputation_delta", -8.0))
		main.economy.adjust_reputation(ShiftContractBoard.PILLAR_RESCUE, rep_delta)
		_clear_pager_and_callout(
			"Emergency rescue declined (Rescue Rep %+.1f)." % rep_delta,
			4.0,
			{"sender": "DISPATCH", "priority": "caution"}
		)
	return res


func _clear_pager_and_callout(msg: String, duration_s: float, meta: Dictionary) -> void:
	if main.kneeboard != null and main.kneeboard.m4_extension != null:
		main.kneeboard.m4_extension.clear_rescue_interrupt()
	main.transmit_radio_callout(msg, duration_s, meta)
	sync_kneeboard_m4()


func _on_kneeboard_job_dispatch_requested(job_id: int) -> void:
	if (
		main.shift_director != null
		and main.shift_director.phase == ShiftDirector.Phase.LIVE_SHIFT
	):
		for contract in main.shift_contract_board.get_available_contracts():
			if int(contract.get("job_type", 0)) == job_id:
				main.shift_director.activate_contract(contract)
				return
	if main.winch_controller != null:
		main.winch_controller.dispatch_job(job_id)


func _on_heli_reset() -> void:
	_disarm_helipad_auto_open()
	if main.shift_director != null and main.shift_director.phase == ShiftDirector.Phase.LIVE_SHIFT:
		if main.fleet_manager != null and main.heli != null and main.heli.spec != null:
			var ship := main.fleet_manager.get_aircraft(main.fleet_manager.active_aircraft_id)
			if not ship.is_empty():
				var cap := main.heli.spec.fuel_capacity_kg
				var ship_fuel := float(ship.get("fuel_kg", cap * 0.65))
				main.heli.fuel_kg = clampf(ship_fuel, 0.0, cap)
				var frac := main.heli.fuel_kg / maxf(cap, 1.0)
				main.heli.mass = main.heli.spec.get_default_payload_mass_kg(frac)
		sync_kneeboard_m4()


func _handle_live_shift_crash() -> void:
	M5OpsCoordinator._handle_live_shift_crash(self, main)


func sync_kneeboard_m4() -> void:
	if (
		main == null
		or main.kneeboard == null
		or main.kneeboard.m4_extension == null
		or main.shift_director == null
	):
		return
	main.kneeboard.m4_extension.update_shift_state(
		M4PayloadBuilder.build_kneeboard_shift_state(
			main.shift_director,
			main.economy,
			main.heli,
			main.ai_fleet,
			active_ai_sorties,
			ai_routes
		)
	)


func _on_hq_start_shift_requested(config: Dictionary) -> void:
	if main.hq_overlay != null:
		main.hq_overlay.hide_overlay()
	release_stage_camera_if_idle()
	if (
		main.shift_director != null
		and main.shift_director.phase == ShiftDirector.Phase.LIVE_SHIFT
	):
		resume_live_shift_from_turnaround(config)
	else:
		start_live_shift_from_config(config)


func _on_hq_end_shift_requested() -> void:
	_disarm_helipad_auto_open()
	if main.hq_overlay != null and main.hq_overlay.is_open():
		main.hq_overlay.hide_overlay()
	if main.shift_director != null:
		main.shift_director.end_shift("pilot_ended_at_base")


func _on_hq_free_flight_requested() -> void:
	_disarm_helipad_auto_open()
	if main.hq_overlay != null:
		main.hq_overlay.hide_overlay()
	release_stage_camera_if_idle()
	if main.ai_fleet != null:
		main.ai_fleet.clear_all_sorties()
	active_ai_sorties.clear()
	if main.shift_director != null:
		main.shift_director.enter_free_flight()
	M5OpsCoordinator.prepare_heli_for_flight(main, true)
	M5OpsCoordinator.sync_rig_and_contract_mass(main, "none")
	main.sync_modal_input_locks()
	sync_kneeboard_m4()
	main.transmit_radio_callout(
		"Free Flight / Training Mode — zero crash penalty.",
		3.5,
		{"sender": "DISPATCH"},
	)


func _on_hq_aircraft_selected(aircraft_id: String) -> void:
	if not main.fleet_manager.select_aircraft(aircraft_id):
		return
	ai_routes[aircraft_id] = "none"
	for member in main.staff_roster.get_all_staff():
		if String(member.get("assigned_aircraft_id", "")) == aircraft_id:
			main.staff_roster.unassign_staff(String(member["id"]), main.fleet_manager)
	var ship := main.fleet_manager.get_aircraft(aircraft_id)
	var spec := main.fleet_manager.get_spec(aircraft_id)
	var cap := spec.fuel_capacity_kg if spec != null else 426.0
	var frac := clampf(float(ship.get("fuel_kg", cap * fuel_fraction_pref)) / cap, 0.15, 1.0)
	fuel_fraction_pref = frac
	_switch_active_helicopter(aircraft_id, frac)
	main.shift_director.active_aircraft_id = aircraft_id
	main.shift_director.active_rig_id = String(ship.get("assigned_rig", "belly_hook"))
	main.shift_director.active_fuel_capacity_kg = cap
	main.shift_director.active_fuel_kg = main.heli.fuel_kg
	M5OpsCoordinator.sync_rig_and_contract_mass(main, main.shift_director.active_rig_id)
	sync_heliport_stage_fleet()
	sync_kneeboard_m4()


func _on_hq_aircraft_purchase_requested(aircraft_id: String) -> void:
	var res := main.economy.purchase_aircraft(aircraft_id)
	var ok := bool(res.get("ok", false))
	var ok_msg := "%s acquired %s (%s)!" % [
		main.brand.company_name,
		main.brand.get_aircraft_name(aircraft_id),
		main.brand.get_registration(aircraft_id),
	]
	_finish_hq_tx(
		ok,
		ok_msg,
		String(res.get("reason", "Purchase unavailable.")),
		"DISPATCH",
		aircraft_id,
		true
	)


func _on_hq_rig_selected(rig_id: String) -> void:
	main.fleet_manager.set_assigned_rig(main.fleet_manager.active_aircraft_id, rig_id)
	main.shift_director.active_rig_id = rig_id
	if rig_id == ShiftContractBoard.RIG_SIDE_HOIST:
		main.shift_director.side_hoist_owned = true
	M4PayloadBuilder.apply_rig_to_winch(main.winch_controller, rig_id)
	M5OpsCoordinator.sync_rig_and_contract_mass(main, rig_id)
	if rig_id in [
		ShiftContractBoard.RIG_BELLY_LONGLINE,
		ShiftContractBoard.RIG_SIDE_HOIST,
		ShiftContractBoard.RIG_SKI_BASKET,
	]:
		_trigger_tutorial_equipment(rig_id)
	if main.hq_overlay != null and main.hq_overlay.is_open():
		if main.hq_overlay.has_method("refresh_morning_prep_preserving_focus"):
			_refresh_hq_morning_preserving_focus()
	sync_kneeboard_m4()


func _on_hq_fuel_fraction_changed(fuel_fraction: float) -> void:
	fuel_fraction_pref = clampf(fuel_fraction, 0.15, 1.0)
	if main.heli != null and main.heli.spec != null:
		var target_kg := main.heli.spec.fuel_capacity_kg * fuel_fraction_pref
		main.fleet_manager.set_fuel_kg(main.fleet_manager.active_aircraft_id, target_kg)
		main.heli.fuel_kg = target_kg
		main.heli.mass = main.heli.spec.get_default_payload_mass_kg(fuel_fraction_pref)
		main.shift_director.active_fuel_kg = target_kg
		M5OpsCoordinator.sync_rig_and_contract_mass(main, main.shift_director.active_rig_id)
	sync_kneeboard_m4()


func _on_hq_staff_hire_requested(role: String) -> void:
	var hire_cost := int(HqShiftOverlay.DEFAULT_HIRE_COSTS.get(role, 1200))
	if main.economy.balance_chf < hire_cost:
		_finish_hq_tx(false, "", "Insufficient funds to hire %s (CHF %d)." % [role, hire_cost])
		return
	main.economy.balance_chf -= hire_cost
	var member := main.staff_roster.hire_staff(role)
	var ok_msg := "Hired %s (%s) — CHF %d." % [String(member.get("name", "")), role, hire_cost]
	_finish_hq_tx(
		not member.is_empty(), ok_msg, "Staff hire failed.", "DISPATCH",
		"standby_ai_pilot" if role == "pilot" else ""
	)


func _on_hq_ai_route_assigned(aircraft_id: String, route_kind: String) -> void:
	ai_routes[aircraft_id] = route_kind
	M4PayloadBuilder.sync_staff_to_ai_route(
		main.staff_roster, main.fleet_manager, aircraft_id, route_kind
	)
	if route_kind == "rescue_standby":
		_trigger_tutorial_equipment("standby_ai_pilot")
	if main.hq_overlay != null and main.hq_overlay.is_open():
		if main.hq_overlay.has_method("refresh_morning_prep_preserving_focus"):
			_refresh_hq_morning_preserving_focus()
	sync_kneeboard_m4()


func _on_hq_upgrade_requested(upgrade_id: String) -> void:
	var res := main.economy.purchase_upgrade(upgrade_id)
	_finish_hq_tx(
		bool(res.get("ok", false)),
		"Upgraded %s to Lv.%d." % [upgrade_id, int(res.get("new_level", 1))],
		String(res.get("reason", "Upgrade unavailable."))
	)


func _on_hq_advance_day_requested() -> void:
	open_morning_hq_prep()


func _on_hq_stage_tab_changed(tab_id: String) -> void:
	if main == null or main.hq_overlay == null or not main.hq_overlay.is_open():
		return
	apply_stage_camera_view(tab_id)
	if main.tutorial_director != null:
		main.tutorial_director.on_hq_tab_visited(tab_id)


func _on_hq_season_selected(season_id: String) -> void:
	if main == null:
		return
	main.set_season(season_id)
	if main.shift_director != null and main.shift_director.phase == ShiftDirector.Phase.MORNING_PREP:
		var manifest := main.shift_contract_board.generate_daily_manifest(
			main.economy.day_index, _get_current_landmarks(), main.economy.reputation,
			_get_current_heliport_pos(), 6, 0, main.get_active_season_id(),
		)
		if main.hq_overlay != null:
			if main.hq_overlay.has_method("refresh_morning_prep_preserving_focus"):
				_refresh_hq_morning_preserving_focus()
			else:
				main.hq_overlay.set_available_contracts(manifest)


func _on_hq_contract_selected(contract_id: String) -> void:
	selected_initial_contract_id = contract_id
	if main.tutorial_director != null:
		main.tutorial_director.on_hq_contract_picked()
		if main.shift_contract_board != null:
			var picked := main.shift_contract_board.get_contract_by_id(contract_id)
			if int(picked.get("job_type", 0)) == ProvingJobs.JobType.AVALANCHE_CONTROL:
				_trigger_tutorial_equipment("avalanche_mortar")


func _on_hq_rush_repair_requested(aircraft_id: String) -> void:
	if main == null or main.economy == null:
		return
	var res := M5OpsCoordinator.rush_repair_aircraft(main.economy, main.fleet_manager, aircraft_id)
	_finish_hq_tx(
		bool(res.get("ok", false)),
		"Workshop: Rush repair complete on %s (-CHF %d)."
		% [main.brand.get_registration(aircraft_id), int(res.get("cost_chf", 0))],
		String(res.get("reason", "Rush repair unavailable.")), "PAD CREW", "", true
	)


func _finish_hq_tx(
	ok: bool, ok_msg: String, err_msg: String, sender: String = "DISPATCH",
	equip_id: String = "", sync_stage: bool = false
) -> void:
	if ok:
		if not ok_msg.is_empty():
			main.transmit_radio_callout(ok_msg, 3.5, {"sender": sender})
		if sync_stage:
			sync_heliport_stage_fleet()
		_refresh_hq_morning_preserving_focus()
		if not equip_id.is_empty():
			_trigger_tutorial_equipment(equip_id)
		sync_kneeboard_m4()
	else:
		main.transmit_radio_callout(err_msg, 3.5, {"sender": sender, "priority": "caution"})


func _on_hq_overlay_closed() -> void:
	if main.hq_overlay != null and main.hq_overlay.has_method("hide_tutorial_spotlight"):
		main.hq_overlay.call("hide_tutorial_spotlight")
	release_stage_camera_if_idle()
	main.sync_modal_input_locks()


func _on_hq_night_scramble_requested(hour_of_day: float = 21.75) -> void:
	var res := M5OpsCoordinator.start_night_emergency_scramble(self, main, hour_of_day)
	if not bool(res.get("ok", false)):
		main.transmit_radio_callout(
			String(res.get("reason", "Night scramble unavailable.")), 3.5,
			{"sender": "DISPATCH", "priority": "caution"}
		)


func _on_kneeboard_map_pin_requested(world_pos: Vector3, label: String) -> void:
	if main != null and main.has_method("_on_vhf_nav_pin_requested"):
		main.call("_on_vhf_nav_pin_requested", world_pos, label)


func _trigger_tutorial_equipment(equip_id: String) -> void:
	if main != null and main.tutorial_director != null:
		main.tutorial_director.trigger_for_main(
			main, equip_id, _get_current_landmarks(), _get_current_heliport_pos()
		)


func _refresh_hq_morning_preserving_focus() -> void:
	if main == null or main.hq_overlay == null:
		return
	var state := _build_hq_morning_state()
	if main.hq_overlay.has_method("refresh_morning_prep_preserving_focus"):
		main.hq_overlay.call("refresh_morning_prep_preserving_focus", state)
	else:
		main.hq_overlay.show_morning_prep(state)


func _on_shift_phase_changed(new_phase: int, payload: Dictionary) -> void:
	if new_phase == ShiftDirector.Phase.EVENING_LEDGER:
		last_shift_ledger = payload.duplicate(true)
		if main.ai_fleet != null:
			main.ai_fleet.clear_all_sorties()
		active_ai_sorties.clear()
		var econ_ledger := main.economy.settle_evening_ledger(main.fleet_manager, main.staff_roster)
		last_evening_ui_ledger = M4PayloadBuilder.build_evening_ui_ledger(
			econ_ledger, last_shift_ledger, main.fleet_manager, main.brand
		)
		sync_heliport_stage_fleet()
		main.autosave_career()
		if main.hq_overlay != null:
			main.hq_overlay.show_evening_ledger(last_evening_ui_ledger)
			apply_stage_camera_view("hangar")
	sync_kneeboard_m4()


func _on_shift_clock_updated(hours: float) -> void:
	if (
		main.shift_director != null
		and main.shift_director.phase == ShiftDirector.Phase.LIVE_SHIFT
		and main.active_world_name == AirZermattMain.WORLD_STYLIZED
		and main.stylized_world != null and main.stylized_world.day_night_controller != null
	):
		main.stylized_world.day_night_controller.set_time_of_day_hours(hours)


func _on_shift_contract_activated(contract: Dictionary) -> void:
	if main.winch_controller == null or main.winch_controller.mission_spawner == null:
		return
	var spawner := main.winch_controller.mission_spawner
	main.shift_contract_board.configure_mission_spawner(spawner, contract)
	var job_type := int(contract.get("job_type", ProvingJobs.JobType.VIP_SIGHTSEEING))
	main.winch_controller.dispatch_job(job_type)
	if spawner.jobs != null:
		spawner.jobs.base_payout_chf = int(contract.get("base_payout_chf", 1800))
	var active_rig := (
		main.shift_director.active_rig_id
		if main.shift_director != null else ShiftContractBoard.RIG_BELLY_HOOK
	)
	M5OpsCoordinator.sync_rig_and_contract_mass(main, active_rig, contract)
	main.transmit_radio_callout(
		"Contract Active: %s" % String(contract.get("title", "Mission")), 4.0,
		{
			"sender": "DISPATCH", "target_pos": contract.get("target_pos", Vector3.ZERO),
			"target_label": String(contract.get("site_name", contract.get("title", "Mission"))),
		},
	)
	M5OpsCoordinator._sync_passenger_metric(main)
	sync_kneeboard_m4()


func _on_shift_contract_finished(_outcome: Dictionary) -> void:
	if main.shift_director != null:
		M5OpsCoordinator.sync_rig_and_contract_mass(main, main.shift_director.active_rig_id)
	M5OpsCoordinator._sync_passenger_metric(main)
	sync_kneeboard_m4()


func _on_pad_service_changed(available: bool, pad_id: String) -> void:
	if main.kneeboard != null and main.kneeboard.m4_extension != null:
		main.kneeboard.m4_extension.set_pad_service_available(available, pad_id)


func _on_proving_job_completed(job_type: int, summary: Dictionary) -> void:
	if main.shift_director == null or main.shift_director.phase != ShiftDirector.Phase.LIVE_SHIFT:
		return
	if not main.shift_director.has_active_contract():
		return
	var comfort := float(summary.get("comfort_score", 100.0))
	var comfort_mult := 1.0
	if job_type == ProvingJobs.JobType.VIP_SIGHTSEEING:
		comfort_mult = float(summary.get("tip_multiplier", 1.0))
	elif job_type == ProvingJobs.JobType.SIDE_HOIST_RESCUE:
		comfort_mult = clampf(0.5 + 0.5 * (comfort / 100.0), 0.5, 1.0)
	var outcome := main.shift_director.complete_active_contract({
		"payout_multiplier": float(summary.get("payout_multiplier", 1.0)),
		"comfort_multiplier": comfort_mult, "grade": String(summary.get("grade", "S")),
		"reputation_bonus": float(summary.get("reputation_bonus", 0.0)),
	})
	if bool(outcome.get("ok", false)):
		main.economy.record_contract_revenue(
			int(outcome.get("payout_chf", 0)), String(outcome.get("reputation_pillar", "")),
			float(outcome.get("reputation_delta", 0.0))
		)
		main.economy.apply_flight_damage(main.fleet_manager.active_aircraft_id, summary)
		sync_heliport_stage_fleet()
		main.autosave_career()
	M5OpsCoordinator._sync_passenger_metric(main)
	sync_kneeboard_m4()


func _on_proving_job_failed(_job_type: int, reason: String, summary: Dictionary) -> void:
	if main.shift_director == null or main.shift_director.phase != ShiftDirector.Phase.LIVE_SHIFT:
		return
	if bool(summary.get("crashed", false)):
		return
	if main.shift_director.has_active_contract():
		var outcome := main.shift_director.fail_active_contract(reason, summary)
		main.economy.adjust_reputation(
			String(outcome.get("reputation_pillar", "")), float(outcome.get("reputation_delta", -2.5))
		)
		main.economy.apply_flight_damage(main.fleet_manager.active_aircraft_id, summary)
		sync_heliport_stage_fleet()
	sync_kneeboard_m4()


func _on_rescue_pager_triggered(interrupt: Dictionary) -> void:
	M5OpsCoordinator._on_rescue_pager_triggered(main, interrupt, ai_routes)


func _on_rescue_pager_timer_updated(remaining_s: float, _interrupt_id: String) -> void:
	if main.kneeboard != null and main.kneeboard.m4_extension != null:
		main.kneeboard.m4_extension.update_rescue_countdown(remaining_s)


func _on_rescue_pager_resolved(resolution: String, result: Dictionary) -> void:
	if resolution == RescueInterruptController.RESOLUTION_EXPIRED:
		var rep_delta := float(result.get("reputation_delta", -8.0))
		main.economy.adjust_reputation(ShiftContractBoard.PILLAR_RESCUE, rep_delta)
		_clear_pager_and_callout(
			"Emergency pager expired — Rescue Rep %+.1f." % rep_delta,
			4.5,
			{"sender": "DISPATCH", "priority": "caution"}
		)


func _on_ai_sortie_completed(
	sortie_id: String,
	aircraft_id: String,
	payout_chf: int,
	wear_hours: float
) -> void:
	var ship := main.fleet_manager.get_aircraft(aircraft_id)
	if not ship.is_empty():
		ship["wear_hours"] = float(ship.get("wear_hours", 0.0)) + wear_hours
	if main.shift_director != null and main.shift_director.phase == ShiftDirector.Phase.LIVE_SHIFT:
		if not ("ai_rescue_" in sortie_id) and String(ship.get("assigned_ai_crew_id", "")).is_empty():
			main.economy.record_ai_sortie_revenue(payout_chf)
		sync_kneeboard_m4()


func sync_heliport_stage_fleet(active_override: String = "") -> void:
	M5OpsCoordinator.sync_stage_fleet(main, active_override)


func apply_stage_camera_view(view_id: String) -> void:
	M5OpsCoordinator.apply_stage_camera(main, view_id)


func release_stage_camera_if_idle() -> void:
	M5OpsCoordinator.release_stage_camera_if_idle(main)


func reset_career_state() -> void:
	M5OpsCoordinator.reset_career_state(self, main)


func sync_after_career_load() -> void:
	M5OpsCoordinator.sync_after_career_load(self, main)


func _switch_active_helicopter(aircraft_id: String, fuel_fraction: float) -> void:
	if main.heli == null:
		return
	if main.heli.is_crashed:
		main.heli.reset_to_pad()
	HeliAirframeSwitcher.switch_heli_airframe(main.heli, aircraft_id, main.brand, fuel_fraction)
	if main.audio_synth != null and main.heli.spec != null:
		main.audio_synth.set_aircraft_profile_from_spec(main.heli.spec)


func _launch_configured_ai_sorties() -> void:
	if main.ai_fleet == null or main.fleet_manager == null:
		return
	main.ai_fleet.clear_all_sorties()
	active_ai_sorties.clear()
	for ac_id in FleetManager.ROSTER_ORDER:
		if ac_id == main.fleet_manager.active_aircraft_id:
			continue
		if not main.fleet_manager.is_airworthy(ac_id):
			continue
		var route := String(ai_routes.get(ac_id, "none"))
		if route == "tourism":
			active_ai_sorties[ac_id] = main.ai_fleet.spawn_sortie(ac_id, "tourism", true)
		elif route == "cargo":
			active_ai_sorties[ac_id] = main.ai_fleet.spawn_sortie(ac_id, "supply", true)


func _pick_initial_contract_for_rig(rig_id: String) -> Dictionary:
	var avail := main.shift_contract_board.get_available_contracts()
	for contract in avail:
		if String(contract.get("required_rig", "")) == rig_id:
			return contract
	return avail[0] if not avail.is_empty() else {}


func _first_airworthy_aircraft_id() -> String:
	var airworthy := main.fleet_manager.get_airworthy_aircraft_ids()
	return airworthy[0] if not airworthy.is_empty() else ""


func _get_current_landmarks() -> Array:
	if main.active_world_name == AirZermattMain.WORLD_STYLIZED and main.stylized_world != null:
		return main.stylized_world.get_landmarks()
	if main.proving_ground != null:
		return main.proving_ground.get_landmarks()
	return []


func _get_current_heliport_pos() -> Vector3:
	if main.active_world_name == AirZermattMain.WORLD_STYLIZED and main.stylized_world != null:
		return main.stylized_world.heliport_position
	if main.proving_ground != null:
		var pads := main.proving_ground.get_pads()
		var xf: Transform3D = pads.get(
			"valley_heliport", Transform3D(Basis.IDENTITY, ProvingGroundBuilder.VALLEY_PAD_POS)
		)
		return xf.origin
	return ProvingGroundBuilder.VALLEY_PAD_POS


func _build_hq_morning_state() -> Dictionary:
	return M5OpsCoordinator._build_hq_morning_state(self, main)
