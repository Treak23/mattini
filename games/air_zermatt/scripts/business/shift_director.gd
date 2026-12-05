class_name ShiftDirector
extends Node
## Continuous valley shift state machine, pad turnaround service, and rescue hook (SPEC §9).
##
## Manages FREE_FLIGHT, MORNING_PREP, LIVE_SHIFT (08:00 -> 18:30), and
## EVENING_LEDGER transitions with seamless back-to-back contracts, open-world
## pad refuel/rig-swap turnarounds, emergency pager interrupts, 24h night
## scrambles, and crash recovery.

signal phase_changed(new_phase: int, payload: Dictionary)
signal shift_clock_updated(hours: float)
signal contract_activated(contract: Dictionary)
signal contract_finished(outcome: Dictionary)
signal pad_service_changed(available: bool, pad_id: String)

enum Phase {
	FREE_FLIGHT,
	MORNING_PREP,
	LIVE_SHIFT,
	EVENING_LEDGER,
}

const SHIFT_START_HOURS := 8.0
const SHIFT_END_HOURS := 18.5
const DEFAULT_TIME_SCALE := 60.0
const NIGHT_HAZARD_BONUS_MULT := 1.5
const NIGHT_SCRAMBLE_PRESET_HOURS := [21.75, 1.5, 5.5]

const PAD_MAX_GROUNDSPEED_MPS := 1.4
const PAD_MAX_AGL_M := 2.2
const PAD_RADIUS_M := 28.0

const VALID_RIGS := [
	ShiftContractBoard.RIG_VIP,
	ShiftContractBoard.RIG_BELLY_HOOK,
	ShiftContractBoard.RIG_BELLY_LONGLINE,
	ShiftContractBoard.RIG_SIDE_HOIST,
	ShiftContractBoard.RIG_SKI_BASKET,
]

@export var time_scale: float = DEFAULT_TIME_SCALE
@export var auto_interrupts_enabled: bool = true

var phase: Phase = Phase.FREE_FLIGHT
var day_index: int = 1
var shift_clock_hours: float = SHIFT_START_HOURS
var active_aircraft_id: String = "lama"
var active_rig_id: String = ShiftContractBoard.RIG_VIP
var active_fuel_kg: float = 280.0
var active_fuel_capacity_kg: float = 426.0
var remaining_airworthy_ships: int = 1
var standby_rescue_crew: bool = false
var standby_crew_label: String = ""
var side_hoist_owned: bool = false
var is_night_scramble: bool = false
var searchlight_requested: bool = false

var pad_service_available: bool = false
var active_pad_id: String = ""

var contract_board: ShiftContractBoard = ShiftContractBoard.new()
var rescue_controller: RescueInterruptController = null
var deferred_contract_id: String = ""
var reputations: Dictionary = {
	ShiftContractBoard.PILLAR_TOURISM: 0.0,
	ShiftContractBoard.PILLAR_CONSTRUCTION: 0.0,
	ShiftContractBoard.PILLAR_RESCUE: 0.0,
}

var _heliport_pos: Vector3 = ProvingGroundBuilder.VALLEY_PAD_POS
var _pads: Array[Dictionary] = []
var _active_contract: Dictionary = {}
var _ledger: Dictionary = {}
var _handled_interrupt_ids: Dictionary = {}


func _init() -> void:
	_ensure_rescue_controller(false)
	_reset_shift_ledger()
	_register_default_pads()


func _ready() -> void:
	_ensure_rescue_controller(true)


func _notification(what: int) -> void:
	if what == NOTIFICATION_PREDELETE:
		if (
			rescue_controller != null
			and is_instance_valid(rescue_controller)
			and rescue_controller.get_parent() == null
		):
			rescue_controller.free()


func get_rescue_controller() -> RescueInterruptController:
	_ensure_rescue_controller(is_inside_tree())
	return rescue_controller


func _is_rescue_capable() -> bool:
	return (
		side_hoist_owned
		or active_rig_id == ShiftContractBoard.RIG_SIDE_HOIST
		or standby_rescue_crew
	)


func enter_free_flight() -> void:
	_clear_pad_service()
	_active_contract.clear()
	deferred_contract_id = ""
	is_night_scramble = false
	searchlight_requested = false
	if rescue_controller != null:
		rescue_controller.reset_shift_state()
	phase = Phase.FREE_FLIGHT
	phase_changed.emit(phase, {"mode": "training", "zero_penalty": true})


func enter_morning_prep(
	target_day: int = -1,
	landmarks: Array = [],
	rep_overrides: Dictionary = {},
	heliport_pos_override: Variant = null,
	season_id: String = SeasonController.SEASON_SUMMER_AUTUMN,
) -> Array[Dictionary]:
	if target_day >= 1:
		day_index = target_day
	if not rep_overrides.is_empty():
		for key in [
			ShiftContractBoard.PILLAR_TOURISM,
			ShiftContractBoard.PILLAR_CONSTRUCTION,
			ShiftContractBoard.PILLAR_RESCUE,
		]:
			reputations[key] = clampf(float(rep_overrides.get(key, reputations[key])), 0.0, 100.0)

	_clear_pad_service()
	_active_contract.clear()
	deferred_contract_id = ""
	is_night_scramble = false
	searchlight_requested = false
	_handled_interrupt_ids.clear()
	_reset_shift_ledger()

	shift_clock_hours = SHIFT_START_HOURS
	var manifest := contract_board.generate_daily_manifest(
		day_index,
		landmarks,
		reputations,
		heliport_pos_override,
		6,
		0,
		season_id,
	)

	var resolved_base := ProvingGroundBuilder.VALLEY_PAD_POS
	if not manifest.is_empty():
		resolved_base = manifest[0].get("heliport_pos", ProvingGroundBuilder.VALLEY_PAD_POS)
	elif heliport_pos_override is Vector3:
		resolved_base = heliport_pos_override as Vector3
	_heliport_pos = resolved_base
	_configure_pads_from_landmarks(landmarks, _heliport_pos)

	var rc := get_rescue_controller()
	rc.configure(day_index, landmarks, _heliport_pos)

	phase = Phase.MORNING_PREP
	shift_clock_updated.emit(shift_clock_hours)
	phase_changed.emit(phase, {
		"day_index": day_index,
		"contracts": manifest,
		"reputations": reputations.duplicate(true),
	})
	return manifest


func _apply_shift_config(config: Dictionary) -> void:
	if config.has("day_index"):
		day_index = maxi(int(config["day_index"]), 1)
	if config.has("aircraft_id"):
		active_aircraft_id = String(config["aircraft_id"])
	if config.has("rig_id") and String(config["rig_id"]) in VALID_RIGS:
		active_rig_id = String(config["rig_id"])
	if config.has("fuel_capacity_kg"):
		active_fuel_capacity_kg = maxf(float(config["fuel_capacity_kg"]), 50.0)
	if config.has("fuel_kg"):
		active_fuel_kg = clampf(float(config["fuel_kg"]), 0.0, active_fuel_capacity_kg)
	if config.has("airworthy_ship_count"):
		remaining_airworthy_ships = maxi(int(config["airworthy_ship_count"]), 0)
	if config.has("standby_rescue_crew"):
		standby_rescue_crew = bool(config["standby_rescue_crew"])
	if config.has("standby_crew_label"):
		standby_crew_label = String(config["standby_crew_label"])
	if config.has("side_hoist_owned"):
		side_hoist_owned = bool(config["side_hoist_owned"])
	elif active_rig_id == ShiftContractBoard.RIG_SIDE_HOIST:
		side_hoist_owned = true
	if config.has("time_scale"):
		time_scale = maxf(float(config["time_scale"]), 0.0)
	if config.has("reputations") and config["reputations"] is Dictionary:
		var reps: Dictionary = config["reputations"]
		for key in reputations.keys():
			if reps.has(key):
				reputations[key] = clampf(float(reps[key]), 0.0, 100.0)
	if config.has("heliport_pos") and config["heliport_pos"] is Vector3:
		_heliport_pos = config["heliport_pos"] as Vector3
		_register_default_pads()
	if config.has("staging_pads") and config["staging_pads"] is Array:
		_register_pads(config["staging_pads"] as Array, true)


func start_live_shift(config: Dictionary = {}) -> bool:
	_apply_shift_config(config)

	if remaining_airworthy_ships <= 0:
		return false

	if contract_board.get_contracts().is_empty():
		contract_board.generate_daily_manifest(day_index, [], reputations, _heliport_pos)

	_reset_shift_ledger()
	_active_contract.clear()
	deferred_contract_id = ""
	is_night_scramble = false
	searchlight_requested = false
	_handled_interrupt_ids.clear()
	shift_clock_hours = clampf(
		float(config.get("start_hours", SHIFT_START_HOURS)),
		SHIFT_START_HOURS,
		SHIFT_END_HOURS
	)
	_clear_pad_service()

	phase = Phase.LIVE_SHIFT
	shift_clock_updated.emit(shift_clock_hours)
	phase_changed.emit(phase, {
		"day_index": day_index,
		"aircraft_id": active_aircraft_id,
		"rig_id": active_rig_id,
		"fuel_kg": active_fuel_kg,
		"clock_hours": shift_clock_hours,
		"is_night_scramble": false,
		"searchlight_enabled": false,
	})

	var initial_id := String(config.get("initial_contract_id", ""))
	if not initial_id.is_empty():
		activate_contract(initial_id)
	return true


func start_night_emergency_scramble(
	hour_of_day: float = 21.75,
	config: Dictionary = {}
) -> Dictionary:
	_apply_shift_config(config)
	if remaining_airworthy_ships <= 0:
		return {"ok": false, "reason": "No airworthy ship available for night scramble."}

	active_rig_id = ShiftContractBoard.RIG_SIDE_HOIST
	side_hoist_owned = true
	is_night_scramble = true
	searchlight_requested = true

	var resolved_hour := fposmod(
		hour_of_day if hour_of_day >= 0.0 else float(NIGHT_SCRAMBLE_PRESET_HOURS[0]),
		24.0
	)
	_reset_shift_ledger()
	_active_contract.clear()
	deferred_contract_id = ""
	_handled_interrupt_ids.clear()
	shift_clock_hours = resolved_hour
	_clear_pad_service()

	var rc := get_rescue_controller()
	rc.configure(day_index, config.get("landmarks", []), _heliport_pos)
	var rescue_rep := float(reputations.get(ShiftContractBoard.PILLAR_RESCUE, 0.0))
	var scramble_contract := rc.build_night_scramble_contract(
		rescue_rep,
		NIGHT_HAZARD_BONUS_MULT,
		config.get("site_override", {})
	)

	phase = Phase.LIVE_SHIFT
	shift_clock_updated.emit(shift_clock_hours)
	phase_changed.emit(phase, {
		"day_index": day_index,
		"aircraft_id": active_aircraft_id,
		"rig_id": active_rig_id,
		"fuel_kg": active_fuel_kg,
		"clock_hours": shift_clock_hours,
		"is_night_scramble": true,
		"searchlight_enabled": true,
	})
	activate_contract(scramble_contract)

	var heli_val: Variant = config.get("heli_body", null)
	if heli_val != null and is_instance_valid(heli_val):
		(heli_val as Object).set("searchlight_enabled", true)

	return {
		"ok": true,
		"clock_hours": shift_clock_hours,
		"night_hazard_bonus_mult": NIGHT_HAZARD_BONUS_MULT,
		"searchlight_enabled": true,
		"contract": get_active_contract(),
	}


func _register_pads(pad_entries: Array, keep_heliport: bool = true) -> void:
	var next_pads: Array[Dictionary] = []
	if keep_heliport:
		next_pads.append({"id": "valley_heliport", "pos": _heliport_pos})
	for item in pad_entries:
		if item is Dictionary:
			var pad_id := String(item.get("id", item.get("name", "staging_pad")))
			var pos_val: Variant = item.get("pos", item.get("local", Vector3.ZERO))
			if pos_val is Vector3:
				next_pads.append({"id": pad_id, "pos": pos_val as Vector3})
	if next_pads.is_empty():
		next_pads.append({"id": "valley_heliport", "pos": _heliport_pos})
	_pads = next_pads


func step_shift(dt: float, telemetry: Dictionary = {}) -> void:
	if phase != Phase.LIVE_SHIFT or dt <= 0.0:
		return

	var delta_hours := (dt * time_scale) / 3600.0
	if is_night_scramble:
		shift_clock_hours = fposmod(shift_clock_hours + delta_hours, 24.0)
	else:
		shift_clock_hours = minf(shift_clock_hours + delta_hours, SHIFT_END_HOURS)
	shift_clock_updated.emit(shift_clock_hours)

	_update_pad_service(telemetry)

	if auto_interrupts_enabled and rescue_controller != null:
		var rescue_rep := float(reputations.get(ShiftContractBoard.PILLAR_RESCUE, 0.0))
		rescue_controller.update_shift_time(dt, _is_rescue_capable(), rescue_rep)

	if not is_night_scramble and shift_clock_hours >= SHIFT_END_HOURS and _active_contract.is_empty():
		end_shift("shift_cutoff_reached")


func _evaluate_pad_proximity(telemetry: Dictionary) -> Dictionary:
	var pos_val: Variant = telemetry.get("heli_pos", Vector3(INF, INF, INF))
	if not (pos_val is Vector3):
		return {"available": false, "pad_id": ""}
	var pos := pos_val as Vector3
	if not pos.is_finite():
		return {"available": false, "pad_id": ""}

	var agl_m := float(telemetry.get("agl_m", 999.0))
	var groundspeed_mps := float(telemetry.get("groundspeed_mps", -1.0))
	if groundspeed_mps < 0.0:
		var vel_val: Variant = telemetry.get("heli_vel", Vector3.ZERO)
		var vel := vel_val as Vector3 if vel_val is Vector3 else Vector3.ZERO
		groundspeed_mps = Vector2(vel.x, vel.z).length()

	if groundspeed_mps > PAD_MAX_GROUNDSPEED_MPS or agl_m > PAD_MAX_AGL_M:
		return {"available": false, "pad_id": ""}

	var best_id := ""
	var best_dist := PAD_RADIUS_M + 1.0
	for pad_entry in _pads:
		var pad_pos: Vector3 = pad_entry["pos"] as Vector3
		var horiz := Vector2(pos.x - pad_pos.x, pos.z - pad_pos.z).length()
		var vert := absf(pos.y - pad_pos.y)
		if horiz <= PAD_RADIUS_M and vert <= 18.0 and horiz < best_dist:
			best_dist = horiz
			best_id = String(pad_entry["id"])

	return {"available": not best_id.is_empty(), "pad_id": best_id}


func service_refuel_on_pad(
	current_fuel_kg: float,
	capacity_kg: float,
	chf_per_kg: float = 2.4
) -> Dictionary:
	if phase != Phase.LIVE_SHIFT:
		return {"ok": false, "reason": "Refuel service is only available during LIVE_SHIFT."}
	if not pad_service_available:
		return {"ok": false, "reason": "Land at a heliport or staging pad to refuel."}
	if capacity_kg <= 0.0:
		return {"ok": false, "reason": "Invalid fuel tank capacity."}

	var clamped_cur := clampf(current_fuel_kg, 0.0, capacity_kg)
	var added_kg := maxf(capacity_kg - clamped_cur, 0.0)
	var cost_chf := int(round(added_kg * maxf(chf_per_kg, 0.0)))

	active_fuel_capacity_kg = capacity_kg
	active_fuel_kg = capacity_kg
	_ledger["fuel_added_kg"] = float(_ledger["fuel_added_kg"]) + added_kg
	_ledger["fuel_cost_chf"] = int(_ledger["fuel_cost_chf"]) + cost_chf

	return {
		"ok": true,
		"pad_id": active_pad_id,
		"added_kg": added_kg,
		"new_fuel_kg": capacity_kg,
		"cost_chf": cost_chf,
	}


func service_swap_rig_on_pad(new_rig_id: String) -> Dictionary:
	if phase != Phase.LIVE_SHIFT:
		return {"ok": false, "reason": "Rig swap is only available during LIVE_SHIFT."}
	if not pad_service_available:
		return {"ok": false, "reason": "Land at a heliport or staging pad to swap rigging."}
	if not (new_rig_id in VALID_RIGS):
		return {"ok": false, "reason": "Unsupported rig id: %s" % new_rig_id}

	var prev_rig := active_rig_id
	active_rig_id = new_rig_id
	if new_rig_id == ShiftContractBoard.RIG_SIDE_HOIST:
		side_hoist_owned = true
	return {
		"ok": true,
		"pad_id": active_pad_id,
		"previous_rig": prev_rig,
		"new_rig": new_rig_id,
	}


func activate_contract(contract_or_id: Variant) -> Dictionary:
	if phase != Phase.LIVE_SHIFT:
		return {}

	var contract: Dictionary = {}
	if contract_or_id is String:
		contract = contract_board.get_contract_by_id(String(contract_or_id))
	elif contract_or_id is Dictionary:
		contract = (contract_or_id as Dictionary).duplicate(true)

	if contract.is_empty():
		return {}

	var cid := String(contract.get("contract_id", ""))
	if not cid.is_empty():
		contract_board.mark_contract_status(cid, ShiftContractBoard.STATUS_ACTIVE)
	contract["status"] = ShiftContractBoard.STATUS_ACTIVE
	_active_contract = contract.duplicate(true)
	contract_activated.emit(get_active_contract())
	return get_active_contract()


func get_active_contract() -> Dictionary:
	return _active_contract.duplicate(true)


func has_active_contract() -> bool:
	return not _active_contract.is_empty()


func complete_active_contract(outcome: Dictionary = {}) -> Dictionary:
	if _active_contract.is_empty():
		return {"ok": false, "reason": "No active contract."}

	var cid := String(_active_contract.get("contract_id", ""))
	var base_payout := int(_active_contract.get("base_payout_chf", 0))
	var mult := float(outcome.get("payout_multiplier", 1.0))
	var comfort_mult := float(outcome.get("comfort_multiplier", 1.0))
	var payout_chf := int(outcome.get(
		"payout_chf",
		int(round(float(base_payout) * clampf(mult, 0.0, 1.5) * clampf(comfort_mult, 0.5, 1.25)))
	))
	var grade := String(outcome.get("grade", "S"))
	var pillar := String(_active_contract.get(
		"reputation_pillar",
		ShiftContractBoard.PILLAR_TOURISM
	))
	var rep_bonus := float(outcome.get("reputation_bonus", 0.0))
	var rep_gain := float(outcome.get("reputation_delta", _rep_gain_for_grade(grade))) + rep_bonus

	_apply_reputation_delta(pillar, rep_gain)
	contract_board.mark_contract_status(cid, ShiftContractBoard.STATUS_COMPLETED)

	_ledger["contracts_completed"] = int(_ledger["contracts_completed"]) + 1
	_ledger["contract_revenue_chf"] = int(_ledger["contract_revenue_chf"]) + payout_chf

	var result := {
		"ok": true,
		"status": ShiftContractBoard.STATUS_COMPLETED,
		"contract_id": cid,
		"title": String(_active_contract.get("title", "")),
		"job_type": int(_active_contract.get("job_type", 0)),
		"payout_chf": payout_chf,
		"grade": grade,
		"reputation_pillar": pillar,
		"reputation_delta": rep_gain,
	}
	_active_contract.clear()
	contract_finished.emit(result)

	if not is_night_scramble and shift_clock_hours >= SHIFT_END_HOURS and phase == Phase.LIVE_SHIFT:
		end_shift("shift_cutoff_reached")
	return result


func fail_active_contract(reason: String, dmg_summary: Dictionary = {}) -> Dictionary:
	if _active_contract.is_empty():
		return {"ok": false, "reason": "No active contract."}

	var cid := String(_active_contract.get("contract_id", ""))
	var pillar := String(_active_contract.get(
		"reputation_pillar",
		ShiftContractBoard.PILLAR_TOURISM
	))
	var rep_delta := 0.0 if bool(_active_contract.get("risk_free", false)) else -2.5
	_apply_reputation_delta(pillar, rep_delta)
	contract_board.mark_contract_status(cid, ShiftContractBoard.STATUS_FAILED)
	_ledger["contracts_failed"] = int(_ledger["contracts_failed"]) + 1

	var result := {
		"ok": true,
		"status": ShiftContractBoard.STATUS_FAILED,
		"contract_id": cid,
		"title": String(_active_contract.get("title", "")),
		"reason": reason,
		"payout_chf": 0,
		"grade": String(dmg_summary.get("grade", "F")),
		"reputation_pillar": pillar,
		"reputation_delta": rep_delta,
	}
	_active_contract.clear()
	contract_finished.emit(result)
	return result


func resolve_interrupt_divert() -> Dictionary:
	if phase != Phase.LIVE_SHIFT:
		return {"ok": false, "reason": "Emergency divert only applies during LIVE_SHIFT."}
	var rc := get_rescue_controller()
	var res := rc.accept_divert()
	if not bool(res.get("ok", false)):
		return res

	_record_interrupt_resolution(res)

	if not _active_contract.is_empty():
		deferred_contract_id = String(_active_contract.get("contract_id", ""))
		if not deferred_contract_id.is_empty():
			contract_board.mark_contract_status(
				deferred_contract_id,
				ShiftContractBoard.STATUS_AVAILABLE
			)
		_active_contract.clear()

	var emergency_contract: Dictionary = res.get("contract", {})
	if not emergency_contract.is_empty():
		activate_contract(emergency_contract)
	return res


func resolve_interrupt_dispatch_ai(
	has_standby_override: Variant = null,
	crew_label_override: String = ""
) -> Dictionary:
	if phase != Phase.LIVE_SHIFT:
		return {"ok": false, "reason": "AI dispatch only applies during LIVE_SHIFT."}
	var has_crew := (
		bool(has_standby_override)
		if has_standby_override != null
		else standby_rescue_crew
	)
	var label := crew_label_override if not crew_label_override.is_empty() else standby_crew_label
	var rc := get_rescue_controller()
	var res := rc.dispatch_ai_crew(has_crew, label)
	if bool(res.get("ok", false)):
		_record_interrupt_resolution(res)
	return res


func resolve_interrupt_decline() -> Dictionary:
	if phase != Phase.LIVE_SHIFT:
		return {"ok": false, "reason": "Decline only applies during LIVE_SHIFT."}
	var rc := get_rescue_controller()
	var res := rc.decline_interrupt()
	if bool(res.get("ok", false)):
		_record_interrupt_resolution(res)
	return res


func on_helicopter_crashed(dmg_summary: Dictionary = {}) -> Dictionary:
	if phase == Phase.FREE_FLIGHT:
		return {
			"mode": "free_flight",
			"penalty_applied": false,
			"instant_reset": true,
			"recovery_action": "instant_reset",
			"recovery_pos": _heliport_pos,
			"repair_cost_chf": 0,
			"insurance_deductible_chf": 0,
		}

	if phase != Phase.LIVE_SHIFT:
		return {
			"mode": "idle",
			"penalty_applied": false,
			"instant_reset": false,
			"recovery_action": "none",
		}

	var aborted_contract_id := ""
	if not _active_contract.is_empty():
		aborted_contract_id = String(_active_contract.get("contract_id", ""))
		fail_active_contract("Helicopter crashed during operation", dmg_summary)

	var repair_chf := int(dmg_summary.get("repair_cost_chf", DamageTracker.AIRFRAME_CRASH_CHF))
	var deductible_chf := int(
		dmg_summary.get("insurance_deductible_chf", DamageTracker.DEDUCTIBLE_CHF)
	)
	_ledger["crashes_count"] = int(_ledger["crashes_count"]) + 1
	_ledger["repair_cost_chf"] = int(_ledger["repair_cost_chf"]) + repair_chf
	_ledger["insurance_deductible_chf"] = (
		int(_ledger["insurance_deductible_chf"]) + deductible_chf
	)

	remaining_airworthy_ships = maxi(remaining_airworthy_ships - 1, 0)
	_clear_pad_service()

	if remaining_airworthy_ships > 0:
		return {
			"mode": "live_shift",
			"penalty_applied": true,
			"instant_reset": false,
			"aborted_contract_id": aborted_contract_id,
			"repair_cost_chf": repair_chf,
			"insurance_deductible_chf": deductible_chf,
			"remaining_airworthy_ships": remaining_airworthy_ships,
			"recovery_action": "recover_to_heliport",
			"recovery_pos": _heliport_pos,
		}

	var ledger := end_shift("no_airworthy_ship_remaining")
	return {
		"mode": "live_shift",
		"penalty_applied": true,
		"instant_reset": false,
		"aborted_contract_id": aborted_contract_id,
		"repair_cost_chf": repair_chf,
		"insurance_deductible_chf": deductible_chf,
		"remaining_airworthy_ships": 0,
		"recovery_action": "end_shift_no_airworthy_ship",
		"ledger": ledger,
	}


func end_shift(reason: String = "shift_complete") -> Dictionary:
	_clear_pad_service()
	if not _active_contract.is_empty():
		var cid := String(_active_contract.get("contract_id", ""))
		if not cid.is_empty():
			contract_board.mark_contract_status(cid, ShiftContractBoard.STATUS_AVAILABLE)
		_active_contract.clear()

	if rescue_controller != null:
		rescue_controller.reset_shift_state()

	phase = Phase.EVENING_LEDGER
	var ledger := get_shift_ledger()
	ledger["reason"] = reason
	ledger["end_clock_hours"] = shift_clock_hours
	phase_changed.emit(phase, ledger)
	return ledger


func get_shift_ledger() -> Dictionary:
	var contract_rev := int(_ledger.get("contract_revenue_chf", 0))
	var ai_rev := int(_ledger.get("ai_rescue_revenue_chf", 0))
	var total_rev := contract_rev + ai_rev
	var fuel_cost := int(_ledger.get("fuel_cost_chf", 0))
	var repair_cost := int(_ledger.get("repair_cost_chf", 0))
	var deductible := int(_ledger.get("insurance_deductible_chf", 0))
	var net := total_rev - fuel_cost - repair_cost - deductible

	var copy := _ledger.duplicate(true)
	copy["total_revenue_chf"] = total_rev
	copy["net_shift_chf"] = net
	copy["reputations"] = reputations.duplicate(true)
	return copy


func _ensure_rescue_controller(attach_if_needed: bool) -> void:
	if rescue_controller == null or not is_instance_valid(rescue_controller):
		rescue_controller = RescueInterruptController.new()
		rescue_controller.name = "RescueInterruptController"
		rescue_controller.auto_step_timers = false
	if not rescue_controller.pager_resolved.is_connected(_on_rescue_pager_resolved):
		rescue_controller.pager_resolved.connect(_on_rescue_pager_resolved)
	if attach_if_needed and is_inside_tree() and rescue_controller.get_parent() == null:
		add_child(rescue_controller)


func _on_rescue_pager_resolved(_resolution: String, result: Dictionary) -> void:
	_record_interrupt_resolution(result)


func _record_interrupt_resolution(result: Dictionary) -> void:
	var iid := String(result.get("interrupt_id", ""))
	if not iid.is_empty() and _handled_interrupt_ids.has(iid):
		return
	if not iid.is_empty():
		_handled_interrupt_ids[iid] = true

	var resolution := String(result.get("resolution", ""))
	var rep_delta := float(result.get("reputation_delta", 0.0))
	if not is_zero_approx(rep_delta):
		_apply_reputation_delta(ShiftContractBoard.PILLAR_RESCUE, rep_delta)

	match resolution:
		RescueInterruptController.RESOLUTION_AI_DISPATCHED:
			var payout := int(result.get("payout_chf", 0))
			_ledger["ai_rescues_dispatched"] = int(_ledger["ai_rescues_dispatched"]) + 1
			_ledger["ai_rescue_revenue_chf"] = int(_ledger["ai_rescue_revenue_chf"]) + payout
		RescueInterruptController.RESOLUTION_DECLINED:
			_ledger["interrupts_declined"] = int(_ledger["interrupts_declined"]) + 1
		RescueInterruptController.RESOLUTION_EXPIRED:
			_ledger["interrupts_expired"] = int(_ledger["interrupts_expired"]) + 1


func _update_pad_service(telemetry: Dictionary) -> void:
	var eval := _evaluate_pad_proximity(telemetry)
	var now_avail := bool(eval["available"])
	var now_pad_id := String(eval["pad_id"])
	if now_avail != pad_service_available or (now_avail and now_pad_id != active_pad_id):
		pad_service_available = now_avail
		active_pad_id = now_pad_id
		pad_service_changed.emit(pad_service_available, active_pad_id)


func _clear_pad_service() -> void:
	if pad_service_available or not active_pad_id.is_empty():
		pad_service_available = false
		active_pad_id = ""
		pad_service_changed.emit(false, "")


func _register_default_pads() -> void:
	_pads = [
		{"id": "valley_heliport", "pos": _heliport_pos},
		{"id": "ridge_hut_staging", "pos": ProvingGroundBuilder.RIDGE_PAD_POS},
	]


func _configure_pads_from_landmarks(landmarks: Array, base_pos: Vector3) -> void:
	var custom_pads: Array[Dictionary] = [{"id": "valley_heliport", "pos": base_pos}]
	for raw_lm in landmarks:
		if not (raw_lm is Dictionary):
			continue
		var lm: Dictionary = raw_lm
		var kind := String(lm.get("kind", "")).to_lower()
		if kind in ["hut", "station"]:
			var raw_pos: Variant = lm.get("local", lm.get("position", lm.get("pos", Vector3.ZERO)))
			var pos := Vector3.ZERO
			if raw_pos is Vector3:
				pos = raw_pos as Vector3
			elif raw_pos is Array and (raw_pos as Array).size() >= 3:
				var arr := raw_pos as Array
				pos = Vector3(float(arr[0]), float(arr[1]), float(arr[2]))
			custom_pads.append({
				"id": String(lm.get("name", "staging_pad")),
				"pos": pos,
			})
	if custom_pads.size() == 1:
		custom_pads.append({"id": "ridge_hut_staging", "pos": ProvingGroundBuilder.RIDGE_PAD_POS})
	_pads = custom_pads


func _apply_reputation_delta(pillar: String, delta: float) -> void:
	var current := float(reputations.get(pillar, 0.0))
	reputations[pillar] = clampf(current + delta, 0.0, 100.0)
	var deltas: Dictionary = _ledger["reputation_deltas"]
	deltas[pillar] = float(deltas.get(pillar, 0.0)) + delta


func _rep_gain_for_grade(grade: String) -> float:
	match grade:
		"S":
			return 5.0
		"A":
			return 4.0
		"B":
			return 3.0
		"C":
			return 2.0
	return 1.0


func _reset_shift_ledger() -> void:
	_ledger = {
		"day_index": day_index,
		"contracts_completed": 0,
		"contracts_failed": 0,
		"ai_rescues_dispatched": 0,
		"interrupts_declined": 0,
		"interrupts_expired": 0,
		"contract_revenue_chf": 0,
		"ai_rescue_revenue_chf": 0,
		"fuel_added_kg": 0.0,
		"fuel_cost_chf": 0,
		"repair_cost_chf": 0,
		"insurance_deductible_chf": 0,
		"crashes_count": 0,
		"reputation_deltas": {
			ShiftContractBoard.PILLAR_TOURISM: 0.0,
			ShiftContractBoard.PILLAR_CONSTRUCTION: 0.0,
			ShiftContractBoard.PILLAR_RESCUE: 0.0,
		},
	}
