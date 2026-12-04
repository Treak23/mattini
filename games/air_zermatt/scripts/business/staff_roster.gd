class_name StaffRoster
extends RefCounted
## AI staff hiring, salaries, helicopter route assignment, and standby rescue crew (SPEC §10).

const VALID_ROLES: Array[String] = ["pilot", "winch_medic", "mechanic"]

const BASE_DAILY_SALARY_CHF := {
	"pilot": 420,
	"winch_medic": 340,
	"mechanic": 310,
}

const DEFAULT_NAMES := {
	"pilot": ["Lukas Biner", "Marc Julen", "Nadine Perren", "Fabian Summermatter"],
	"winch_medic": ["Elena Zurbriggen", "Timo Truffer", "Sina Imboden", "Reto Kronig"],
	"mechanic": ["Kaspar Lauber", "Jonas Aufdenblatten", "Vera Fux", "Dario Brantschen"],
}

const AI_SORTIE_BASE_CHF := {
	"lama": 950,
	"h125": 1450,
	"h130": 1850,
	"bell429": 2500,
}

var _staff: Dictionary = {}
var _staff_order: Array[String] = []
var _next_id_num: int = 1


func reset() -> void:
	_staff.clear()
	_staff_order.clear()
	_next_id_num = 1


func hire_staff(
	role: String,
	staff_name: String = "",
	skill: float = 0.75
) -> Dictionary:
	if not VALID_ROLES.has(role):
		return {}
	var clamped_skill := clampf(skill, 0.4, 1.0)
	var staff_id := "staff_%d" % _next_id_num
	_next_id_num += 1

	var resolved_name := staff_name.strip_edges()
	if resolved_name.is_empty():
		var pool: Array = DEFAULT_NAMES.get(role, ["Alpine Crew"])
		resolved_name = String(pool[(_next_id_num - 2) % pool.size()])

	var base_salary := int(BASE_DAILY_SALARY_CHF.get(role, 320))
	var salary_chf := int(round(float(base_salary) * (0.75 + 0.50 * clamped_skill)))

	var member := {
		"id": staff_id,
		"name": resolved_name,
		"role": role,
		"skill": clamped_skill,
		"daily_salary_chf": salary_chf,
		"assigned_aircraft_id": "",
		"standby_rescue": false,
	}
	_staff[staff_id] = member
	_staff_order.append(staff_id)
	return member


func dismiss_staff(staff_id: String, fleet: FleetManager = null) -> bool:
	if not _staff.has(staff_id):
		return false
	var member: Dictionary = _staff[staff_id]
	var prev_aircraft := String(member["assigned_aircraft_id"])
	if fleet != null and not prev_aircraft.is_empty():
		var ship := fleet.get_aircraft(prev_aircraft)
		if String(ship.get("assigned_ai_crew_id", "")) == staff_id:
			fleet.assign_ai_crew(prev_aircraft, "")
	_staff.erase(staff_id)
	_staff_order.erase(staff_id)
	return true


func get_staff(staff_id: String) -> Dictionary:
	return _staff.get(staff_id, {})


func get_all_staff() -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	for staff_id in _staff_order:
		if _staff.has(staff_id):
			result.append(_staff[staff_id])
	return result


func get_staff_by_role(role: String) -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	for staff_id in _staff_order:
		if _staff.has(staff_id) and String(_staff[staff_id]["role"]) == role:
			result.append(_staff[staff_id])
	return result


func get_total_daily_salary_chf() -> int:
	var total := 0
	for staff_id in _staff_order:
		if _staff.has(staff_id):
			total += int(_staff[staff_id]["daily_salary_chf"])
	return total


func get_mechanic_bonus_days() -> float:
	var bonus := 0.0
	for staff_id in _staff_order:
		if not _staff.has(staff_id):
			continue
		var member: Dictionary = _staff[staff_id]
		if String(member["role"]) == "mechanic":
			bonus += 0.5 * float(member["skill"])
	return bonus


func get_idle_airworthy_aircraft_ids(fleet: FleetManager) -> Array[String]:
	var result: Array[String] = []
	if fleet == null:
		return result
	for aircraft_id in fleet.get_airworthy_aircraft_ids():
		if aircraft_id == fleet.active_aircraft_id:
			continue
		var ship := fleet.get_aircraft(aircraft_id)
		if String(ship.get("assigned_ai_crew_id", "")).is_empty():
			result.append(aircraft_id)
	return result


func assign_to_aircraft(
	staff_id: String,
	aircraft_id: String,
	fleet: FleetManager = null
) -> bool:
	if not _staff.has(staff_id) or aircraft_id.is_empty():
		return false
	var member: Dictionary = _staff[staff_id]
	if String(member["role"]) == "mechanic":
		return false
	if fleet != null and not fleet.is_airworthy(aircraft_id):
		return false

	# Clear previous assignment of this staff member.
	unassign_staff(staff_id, fleet)

	# Clear any existing staff assigned to target aircraft.
	for other_id in _staff_order:
		if _staff.has(other_id) and String(_staff[other_id]["assigned_aircraft_id"]) == aircraft_id:
			_staff[other_id]["assigned_aircraft_id"] = ""

	member["assigned_aircraft_id"] = aircraft_id
	member["standby_rescue"] = false
	if fleet != null:
		fleet.assign_ai_crew(aircraft_id, staff_id)
	return true


func unassign_staff(staff_id: String, fleet: FleetManager = null) -> bool:
	if not _staff.has(staff_id):
		return false
	var member: Dictionary = _staff[staff_id]
	var prev_aircraft := String(member["assigned_aircraft_id"])
	member["assigned_aircraft_id"] = ""
	if fleet != null and not prev_aircraft.is_empty():
		var ship := fleet.get_aircraft(prev_aircraft)
		if String(ship.get("assigned_ai_crew_id", "")) == staff_id:
			fleet.assign_ai_crew(prev_aircraft, "")
	return true


func set_standby_rescue(
	staff_id: String,
	enabled: bool,
	fleet: FleetManager = null
) -> bool:
	if not _staff.has(staff_id):
		return false
	var member: Dictionary = _staff[staff_id]
	if String(member["role"]) == "mechanic":
		return false
	if enabled:
		unassign_staff(staff_id, fleet)
	member["standby_rescue"] = enabled
	return true


func get_standby_rescue_crew() -> Array[Dictionary]:
	var crew: Array[Dictionary] = []
	for staff_id in _staff_order:
		if _staff.has(staff_id) and bool(_staff[staff_id]["standby_rescue"]):
			crew.append(_staff[staff_id])
	return crew


func has_standby_rescue_crew() -> bool:
	for staff_id in _staff_order:
		if not _staff.has(staff_id):
			continue
		var member: Dictionary = _staff[staff_id]
		if bool(member["standby_rescue"]) and String(member["role"]) == "pilot":
			return true
	return false


func compute_ai_sorties(
	fleet: FleetManager,
	reputation: Dictionary = {},
	weather_level: int = 1
) -> Dictionary:
	var sorties: Array[Dictionary] = []
	var total_revenue := 0
	if fleet == null:
		return {"total_revenue_chf": 0, "sorties": sorties}

	var avg_rep := 50.0
	if not reputation.is_empty():
		var rep_sum := 0.0
		for key in reputation.keys():
			rep_sum += float(reputation[key])
		avg_rep = rep_sum / float(reputation.size())
	var rep_mult := 0.85 + 0.45 * (clampf(avg_rep, 0.0, 100.0) / 100.0)
	var weather_mult := 1.0 + 0.05 * float(maxi(weather_level - 1, 0))

	for staff_id in _staff_order:
		if not _staff.has(staff_id):
			continue
		var member: Dictionary = _staff[staff_id]
		if String(member["role"]) != "pilot":
			continue
		var aircraft_id := String(member["assigned_aircraft_id"])
		if aircraft_id.is_empty():
			continue
		if not fleet.is_airworthy(aircraft_id):
			continue
		if aircraft_id == fleet.active_aircraft_id:
			continue

		var base := float(AI_SORTIE_BASE_CHF.get(aircraft_id, 1200))
		var skill_mult := 0.75 + 0.55 * float(member["skill"])
		var revenue := int(round(base * skill_mult * rep_mult * weather_mult))
		total_revenue += revenue

		var ship := fleet.get_aircraft(aircraft_id)
		ship["wear_hours"] = float(ship["wear_hours"]) + 0.8
		sorties.append({
			"staff_id": staff_id,
			"staff_name": String(member["name"]),
			"aircraft_id": aircraft_id,
			"revenue_chf": revenue,
		})

	return {
		"total_revenue_chf": total_revenue,
		"sorties": sorties,
	}


func to_dict() -> Dictionary:
	var entries: Array[Dictionary] = []
	for staff_id in _staff_order:
		if _staff.has(staff_id):
			entries.append(_staff[staff_id].duplicate())
	return {
		"next_id_num": _next_id_num,
		"staff": entries,
	}


func from_dict(data: Dictionary) -> void:
	reset()
	_next_id_num = maxi(int(data.get("next_id_num", 1)), 1)
	var entries: Variant = data.get("staff", [])
	if entries is Array:
		for item in entries:
			if not (item is Dictionary):
				continue
			var entry: Dictionary = item
			var staff_id := String(entry.get("id", ""))
			var role := String(entry.get("role", ""))
			if staff_id.is_empty() or not VALID_ROLES.has(role):
				continue
			_staff[staff_id] = {
				"id": staff_id,
				"name": String(entry.get("name", "Alpine Crew")),
				"role": role,
				"skill": clampf(float(entry.get("skill", 0.75)), 0.4, 1.0),
				"daily_salary_chf": int(entry.get("daily_salary_chf", 350)),
				"assigned_aircraft_id": String(entry.get("assigned_aircraft_id", "")),
				"standby_rescue": bool(entry.get("standby_rescue", false)),
			}
			_staff_order.append(staff_id)
