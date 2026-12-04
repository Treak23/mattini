class_name CompanyEconomy
extends RefCounted
## Company finances, reputation, heliport upgrades, evening ledger, and JSON save/load (SPEC §9-10).

const STARTING_BALANCE_CHF := 45000
const STARTING_LOAN_CHF := 25000
const DEFAULT_LOAN_UPKEEP_CHF := 250
const BASE_FUEL_PRICE_PER_KG_CHF := 2.40
const MAX_UPGRADE_LEVEL := 4

const REPUTATION_PILLARS: Array[String] = ["tourism", "construction", "rescue"]
const UPGRADE_IDS: Array[String] = ["hangar_bays", "fuel_depot", "workshop", "weather_station"]

const UPGRADE_BASE_COSTS_CHF := {
	"hangar_bays": 22000,
	"fuel_depot": 16000,
	"workshop": 24000,
	"weather_station": 14000,
}

var balance_chf: int = STARTING_BALANCE_CHF
var day_index: int = 1
var loan_balance_chf: int = STARTING_LOAN_CHF
var daily_loan_upkeep_chf: int = DEFAULT_LOAN_UPKEEP_CHF

var reputation: Dictionary = {
	"tourism": 25.0,
	"construction": 25.0,
	"rescue": 25.0,
}

var upgrades: Dictionary = {
	"hangar_bays": 1,
	"fuel_depot": 1,
	"workshop": 1,
	"weather_station": 1,
}

var fleet: FleetManager = null
var staff: StaffRoster = null
var ledger_history: Array[Dictionary] = []

var _shift_start_balance_chf: int = STARTING_BALANCE_CHF
var _shift_contract_revenue_chf: int = 0
var _shift_ai_revenue_chf: int = 0
var _shift_fuel_cost_chf: int = 0
var _shift_maintenance_bill_chf: int = 0
var _shift_rep_deltas: Dictionary = {
	"tourism": 0.0,
	"construction": 0.0,
	"rescue": 0.0,
}


func _init(
	fleet_manager: FleetManager = null,
	staff_roster: StaffRoster = null
) -> void:
	fleet = fleet_manager if fleet_manager != null else FleetManager.new()
	staff = staff_roster if staff_roster != null else StaffRoster.new()
	reset_career()


func reset_career() -> void:
	balance_chf = STARTING_BALANCE_CHF
	day_index = 1
	loan_balance_chf = STARTING_LOAN_CHF
	daily_loan_upkeep_chf = DEFAULT_LOAN_UPKEEP_CHF
	reputation = {
		"tourism": 25.0,
		"construction": 25.0,
		"rescue": 25.0,
	}
	upgrades = {
		"hangar_bays": 1,
		"fuel_depot": 1,
		"workshop": 1,
		"weather_station": 1,
	}
	ledger_history.clear()
	if fleet != null:
		fleet.reset_career()
	if staff != null:
		staff.reset()
	_reset_shift_accumulators()


func get_hangar_capacity() -> int:
	return 1 + int(upgrades.get("hangar_bays", 1))


func get_upgrade_level(upgrade_id: String) -> int:
	return int(upgrades.get(upgrade_id, 1))


func get_fuel_price_per_kg_chf() -> float:
	var depot_lvl := maxi(int(upgrades.get("fuel_depot", 1)), 1)
	var discount := clampf(float(depot_lvl - 1) * 0.10, 0.0, 0.35)
	return BASE_FUEL_PRICE_PER_KG_CHF * (1.0 - discount)


func get_upgrade_cost_chf(upgrade_id: String) -> int:
	if not UPGRADE_IDS.has(upgrade_id):
		return 0
	var current_lvl := int(upgrades.get(upgrade_id, 1))
	if current_lvl >= MAX_UPGRADE_LEVEL:
		return 0
	var base_cost := int(UPGRADE_BASE_COSTS_CHF.get(upgrade_id, 20000))
	return base_cost * current_lvl


func purchase_upgrade(upgrade_id: String) -> Dictionary:
	if not UPGRADE_IDS.has(upgrade_id):
		return {"ok": false, "reason": "Unknown upgrade: %s" % upgrade_id}
	var current_lvl := int(upgrades.get(upgrade_id, 1))
	if current_lvl >= MAX_UPGRADE_LEVEL:
		return {"ok": false, "reason": "Upgrade already at max level."}
	var cost := get_upgrade_cost_chf(upgrade_id)
	if balance_chf < cost:
		return {"ok": false, "reason": "Insufficient funds (%d CHF required)." % cost}
	balance_chf -= cost
	upgrades[upgrade_id] = current_lvl + 1
	return {
		"ok": true,
		"upgrade_id": upgrade_id,
		"new_level": current_lvl + 1,
		"cost_chf": cost,
	}


func purchase_aircraft(aircraft_id: String) -> Dictionary:
	if fleet == null:
		return {"ok": false, "reason": "No fleet manager attached."}
	var res := fleet.purchase_aircraft(aircraft_id, balance_chf, get_hangar_capacity())
	if bool(res.get("ok", false)):
		balance_chf -= int(res.get("cost_chf", 0))
	return res


func repay_loan(amount_chf: int) -> int:
	if loan_balance_chf <= 0 or amount_chf <= 0:
		return 0
	var payment := mini(amount_chf, mini(loan_balance_chf, maxi(balance_chf, 0)))
	if payment <= 0:
		return 0
	balance_chf -= payment
	loan_balance_chf -= payment
	if loan_balance_chf <= 0:
		loan_balance_chf = 0
		daily_loan_upkeep_chf = 0
	return payment


func adjust_reputation(pillar: String, delta: float) -> float:
	if not REPUTATION_PILLARS.has(pillar):
		return 0.0
	var prev := float(reputation.get(pillar, 0.0))
	var updated := clampf(prev + delta, 0.0, 100.0)
	reputation[pillar] = updated
	_shift_rep_deltas[pillar] = float(_shift_rep_deltas.get(pillar, 0.0)) + (updated - prev)
	return updated


func record_contract_revenue(
	amount_chf: int,
	category: String = "",
	rep_delta: float = 0.0
) -> void:
	var earned := maxi(amount_chf, 0)
	balance_chf += earned
	_shift_contract_revenue_chf += earned
	if not category.is_empty() and absf(rep_delta) > 0.0001:
		adjust_reputation(category, rep_delta)


func record_ai_sortie_revenue(amount_chf: int) -> void:
	var earned := maxi(amount_chf, 0)
	balance_chf += earned
	_shift_ai_revenue_chf += earned


func record_fuel_cost(fuel_kg: float) -> int:
	var cost := int(round(maxf(fuel_kg, 0.0) * get_fuel_price_per_kg_chf()))
	balance_chf -= cost
	_shift_fuel_cost_chf += cost
	return cost


func record_maintenance_bill(repair_chf: int, deductible_chf: int = 0) -> int:
	var total := maxi(repair_chf, 0) + maxi(deductible_chf, 0)
	balance_chf -= total
	_shift_maintenance_bill_chf += total
	return total


func apply_flight_damage(aircraft_id: String, dmg_summary: Dictionary) -> Dictionary:
	if fleet == null:
		return {"grounded": false, "grounded_days_remaining": 0, "total_bill_chf": 0}
	var mech_bonus := staff.get_mechanic_bonus_days() if staff != null else 0.0
	var result := fleet.apply_damage_summary(
		aircraft_id,
		dmg_summary,
		get_upgrade_level("workshop"),
		mech_bonus
	)
	record_maintenance_bill(
		int(result.get("repair_cost_chf", 0)),
		int(result.get("insurance_deductible_chf", 0))
	)
	return result


func get_shift_preview() -> Dictionary:
	var staff_salary := staff.get_total_daily_salary_chf() if staff != null else 0
	var loan_upkeep := daily_loan_upkeep_chf if loan_balance_chf > 0 else 0
	return {
		"day_index": day_index,
		"balance_chf": balance_chf,
		"contract_revenue_chf": _shift_contract_revenue_chf,
		"ai_sortie_revenue_chf": _shift_ai_revenue_chf,
		"fuel_cost_chf": _shift_fuel_cost_chf,
		"maintenance_bill_chf": _shift_maintenance_bill_chf,
		"projected_staff_salary_chf": staff_salary,
		"projected_loan_upkeep_chf": loan_upkeep,
		"reputation": reputation.duplicate(),
	}


func settle_evening_ledger(
	fleet_override: FleetManager = null,
	staff_override: StaffRoster = null
) -> Dictionary:
	var fleet_ref := fleet_override if fleet_override != null else fleet
	var staff_ref := staff_override if staff_override != null else staff

	var ai_sorties: Array[Dictionary] = []
	if fleet_ref != null and staff_ref != null:
		var sortie_res := staff_ref.compute_ai_sorties(
			fleet_ref,
			reputation,
			get_upgrade_level("weather_station")
		)
		var ai_rev := int(sortie_res.get("total_revenue_chf", 0))
		if ai_rev > 0:
			record_ai_sortie_revenue(ai_rev)
		var raw_sorties: Variant = sortie_res.get("sorties", [])
		if raw_sorties is Array:
			for s in raw_sorties:
				if s is Dictionary:
					ai_sorties.append(s)

	var staff_salary_chf := staff_ref.get_total_daily_salary_chf() if staff_ref != null else 0
	var loan_upkeep_chf := daily_loan_upkeep_chf if loan_balance_chf > 0 else 0
	balance_chf -= (staff_salary_chf + loan_upkeep_chf)

	var mech_bonus := staff_ref.get_mechanic_bonus_days() if staff_ref != null else 0.0
	var newly_airworthy: Array[String] = []
	if fleet_ref != null:
		newly_airworthy = fleet_ref.advance_day(mech_bonus)

	var total_revenue_chf := _shift_contract_revenue_chf + _shift_ai_revenue_chf
	var total_expenses_chf := (
		_shift_fuel_cost_chf
		+ _shift_maintenance_bill_chf
		+ staff_salary_chf
		+ loan_upkeep_chf
	)
	var net_change_chf := total_revenue_chf - total_expenses_chf
	var settled_day := day_index
	day_index += 1

	var ledger := {
		"day_index": settled_day,
		"next_day_index": day_index,
		"starting_balance_chf": _shift_start_balance_chf,
		"ending_balance_chf": balance_chf,
		"contract_revenue_chf": _shift_contract_revenue_chf,
		"ai_sortie_revenue_chf": _shift_ai_revenue_chf,
		"ai_sorties": ai_sorties,
		"total_revenue_chf": total_revenue_chf,
		"fuel_cost_chf": _shift_fuel_cost_chf,
		"maintenance_bill_chf": _shift_maintenance_bill_chf,
		"staff_salary_chf": staff_salary_chf,
		"loan_upkeep_chf": loan_upkeep_chf,
		"total_expenses_chf": total_expenses_chf,
		"net_change_chf": net_change_chf,
		"reputation": reputation.duplicate(),
		"reputation_deltas": _shift_rep_deltas.duplicate(),
		"newly_airworthy_aircraft": newly_airworthy,
	}
	ledger_history.append(ledger)
	_reset_shift_accumulators()
	return ledger


func to_dict() -> Dictionary:
	return {
		"version": 1,
		"balance_chf": balance_chf,
		"day_index": day_index,
		"loan_balance_chf": loan_balance_chf,
		"daily_loan_upkeep_chf": daily_loan_upkeep_chf,
		"reputation": reputation.duplicate(),
		"upgrades": upgrades.duplicate(),
		"shift_start_balance_chf": _shift_start_balance_chf,
		"shift_contract_revenue_chf": _shift_contract_revenue_chf,
		"shift_ai_revenue_chf": _shift_ai_revenue_chf,
		"shift_fuel_cost_chf": _shift_fuel_cost_chf,
		"shift_maintenance_bill_chf": _shift_maintenance_bill_chf,
		"shift_rep_deltas": _shift_rep_deltas.duplicate(),
		"ledger_history": ledger_history.duplicate(true),
		"fleet": fleet.to_dict() if fleet != null else {},
		"staff": staff.to_dict() if staff != null else {},
	}


func from_dict(data: Dictionary) -> bool:
	if data.is_empty():
		return false
	balance_chf = int(data.get("balance_chf", STARTING_BALANCE_CHF))
	day_index = maxi(int(data.get("day_index", 1)), 1)
	loan_balance_chf = maxi(int(data.get("loan_balance_chf", STARTING_LOAN_CHF)), 0)
	daily_loan_upkeep_chf = maxi(int(data.get("daily_loan_upkeep_chf", DEFAULT_LOAN_UPKEEP_CHF)), 0)

	var rep_data: Variant = data.get("reputation", {})
	if rep_data is Dictionary:
		for pillar in REPUTATION_PILLARS:
			reputation[pillar] = clampf(float(rep_data.get(pillar, 25.0)), 0.0, 100.0)

	var upg_data: Variant = data.get("upgrades", {})
	if upg_data is Dictionary:
		for upgrade_id in UPGRADE_IDS:
			upgrades[upgrade_id] = clampi(
				int(upg_data.get(upgrade_id, 1)),
				1,
				MAX_UPGRADE_LEVEL
			)

	_shift_start_balance_chf = int(data.get("shift_start_balance_chf", balance_chf))
	_shift_contract_revenue_chf = int(data.get("shift_contract_revenue_chf", 0))
	_shift_ai_revenue_chf = int(data.get("shift_ai_revenue_chf", 0))
	_shift_fuel_cost_chf = int(data.get("shift_fuel_cost_chf", 0))
	_shift_maintenance_bill_chf = int(data.get("shift_maintenance_bill_chf", 0))

	var rep_deltas: Variant = data.get("shift_rep_deltas", {})
	if rep_deltas is Dictionary:
		for pillar in REPUTATION_PILLARS:
			_shift_rep_deltas[pillar] = float(rep_deltas.get(pillar, 0.0))

	ledger_history.clear()
	var history_raw: Variant = data.get("ledger_history", [])
	if history_raw is Array:
		for item in history_raw:
			if item is Dictionary:
				ledger_history.append(item)

	var fleet_data: Variant = data.get("fleet", {})
	if fleet != null and fleet_data is Dictionary and not fleet_data.is_empty():
		fleet.from_dict(fleet_data)

	var staff_data: Variant = data.get("staff", {})
	if staff != null and staff_data is Dictionary and not staff_data.is_empty():
		staff.from_dict(staff_data)

	return true


func save_to_path(path: String) -> bool:
	if path.is_empty():
		return false
	var dir_path := path.get_base_dir()
	if not dir_path.is_empty():
		var abs_dir := ProjectSettings.globalize_path(dir_path)
		DirAccess.make_dir_recursive_absolute(abs_dir)
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		push_error("CompanyEconomy: failed to open %s for writing" % path)
		return false
	file.store_string(JSON.stringify(to_dict(), "\t"))
	file.close()
	return true


func load_from_path(path: String) -> bool:
	if path.is_empty() or not FileAccess.file_exists(path):
		return false
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return false
	var text := file.get_as_text()
	file.close()
	var parsed: Variant = JSON.parse_string(text)
	if not (parsed is Dictionary):
		push_error("CompanyEconomy: invalid JSON in %s" % path)
		return false
	return from_dict(parsed as Dictionary)


func _reset_shift_accumulators() -> void:
	_shift_start_balance_chf = balance_chf
	_shift_contract_revenue_chf = 0
	_shift_ai_revenue_chf = 0
	_shift_fuel_cost_chf = 0
	_shift_maintenance_bill_chf = 0
	_shift_rep_deltas = {
		"tourism": 0.0,
		"construction": 0.0,
		"rescue": 0.0,
	}
