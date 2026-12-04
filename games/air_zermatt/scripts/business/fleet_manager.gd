class_name FleetManager
extends RefCounted
## Fleet roster, career progression, rig assignment, and workshop repairs (SPEC §9 & §10).

const ROSTER_ORDER: Array[String] = ["lama", "h125", "h130", "bell429"]
const RIG_TYPES: Array[String] = [
	"vip",
	"belly_hook",
	"belly_longline",
	"side_hoist",
	"ski_basket",
]
const DEFAULT_FUEL_FRACTION := 0.65

const AIRCRAFT_PRICES_CHF := {
	"lama": 35000,
	"h125": 65000,
	"h130": 110000,
	"bell429": 195000,
}

const PREREQUISITES := {
	"lama": "",
	"h125": "lama",
	"h130": "h125",
	"bell429": "h130",
}

const DEFAULT_RIGS := {
	"lama": "belly_hook",
	"h125": "belly_hook",
	"h130": "vip",
	"bell429": "side_hoist",
}

var brand: BrandCatalog
var active_aircraft_id: String = "lama"
var _fleet: Dictionary = {}


func _init(catalog: BrandCatalog = null) -> void:
	brand = catalog if catalog != null else BrandCatalog.load_default()
	reset_career()


func reset_career() -> void:
	_fleet.clear()
	for idx in range(ROSTER_ORDER.size()):
		var aircraft_id := ROSTER_ORDER[idx]
		var spec := _load_spec(aircraft_id)
		var cap_kg := spec.fuel_capacity_kg if spec != null else 400.0
		_fleet[aircraft_id] = {
			"id": aircraft_id,
			"display_name": brand.get_aircraft_name(aircraft_id),
			"registration": brand.get_registration(aircraft_id),
			"spec": spec,
			"purchase_price_chf": int(AIRCRAFT_PRICES_CHF.get(aircraft_id, 50000)),
			"prerequisite_id": String(PREREQUISITES.get(aircraft_id, "")),
			"owned": aircraft_id == "lama",
			"fuel_kg": cap_kg * DEFAULT_FUEL_FRACTION,
			"assigned_rig": String(DEFAULT_RIGS.get(aircraft_id, "belly_hook")),
			"skids_integrity": 100.0,
			"airframe_integrity": 100.0,
			"rotor_integrity": 100.0,
			"wear_hours": 0.0,
			"grounded_days_remaining": 0,
			"repair_progress_days": 0.0,
			"assigned_ai_crew_id": "",
		}
	active_aircraft_id = "lama"


func unlock_all_for_sandbox() -> void:
	for aircraft_id in ROSTER_ORDER:
		var ship: Dictionary = _fleet[aircraft_id]
		var spec: HeliSpec = ship["spec"]
		ship["owned"] = true
		ship["skids_integrity"] = 100.0
		ship["airframe_integrity"] = 100.0
		ship["rotor_integrity"] = 100.0
		ship["wear_hours"] = 0.0
		ship["grounded_days_remaining"] = 0
		ship["repair_progress_days"] = 0.0
		if spec != null:
			ship["fuel_kg"] = spec.fuel_capacity_kg * DEFAULT_FUEL_FRACTION


func get_aircraft(aircraft_id: String) -> Dictionary:
	return _fleet.get(aircraft_id, {})


func get_spec(aircraft_id: String) -> HeliSpec:
	var ship: Dictionary = _fleet.get(aircraft_id, {})
	return ship.get("spec", null) as HeliSpec


func get_all_aircraft() -> Array[Dictionary]:
	var result: Array[Dictionary] = []
	for aircraft_id in ROSTER_ORDER:
		result.append(_fleet[aircraft_id])
	return result


func get_owned_aircraft_ids() -> Array[String]:
	var result: Array[String] = []
	for aircraft_id in ROSTER_ORDER:
		if bool(_fleet[aircraft_id]["owned"]):
			result.append(aircraft_id)
	return result


func get_airworthy_aircraft_ids() -> Array[String]:
	var result: Array[String] = []
	for aircraft_id in ROSTER_ORDER:
		if is_airworthy(aircraft_id):
			result.append(aircraft_id)
	return result


func is_owned(aircraft_id: String) -> bool:
	if not _fleet.has(aircraft_id):
		return false
	return bool(_fleet[aircraft_id]["owned"])


func is_airworthy(aircraft_id: String) -> bool:
	if not _fleet.has(aircraft_id):
		return false
	var ship: Dictionary = _fleet[aircraft_id]
	if not bool(ship["owned"]):
		return false
	if int(ship["grounded_days_remaining"]) > 0:
		return false
	if float(ship["rotor_integrity"]) <= 0.0:
		return false
	if float(ship["airframe_integrity"]) <= 10.0 or float(ship["skids_integrity"]) <= 0.0:
		return false
	return true


func is_purchasable(aircraft_id: String) -> bool:
	if not _fleet.has(aircraft_id):
		return false
	var ship: Dictionary = _fleet[aircraft_id]
	if bool(ship["owned"]):
		return false
	var prereq := String(ship["prerequisite_id"])
	if prereq.is_empty():
		return true
	return is_owned(prereq)


func _validate_purchase(
	aircraft_id: String,
	available_chf: int,
	hangar_slots: int = 4
) -> Dictionary:
	if not _fleet.has(aircraft_id):
		return {"ok": false, "reason": "Unknown aircraft id: %s" % aircraft_id}
	var ship: Dictionary = _fleet[aircraft_id]
	if bool(ship["owned"]):
		return {"ok": false, "reason": "Aircraft already owned."}
	var prereq := String(ship["prerequisite_id"])
	if not prereq.is_empty() and not is_owned(prereq):
		return {
			"ok": false,
			"reason": "Requires %s first." % brand.get_aircraft_name(prereq),
		}
	if get_owned_aircraft_ids().size() >= hangar_slots:
		return {"ok": false, "reason": "Hangar bay capacity reached; expand hangar bays."}
	var price := int(ship["purchase_price_chf"])
	if available_chf < price:
		return {"ok": false, "reason": "Insufficient funds (%d CHF required)." % price}
	return {"ok": true, "cost_chf": price, "reason": ""}


func purchase_aircraft(
	aircraft_id: String,
	available_chf: int,
	hangar_slots: int = 4
) -> Dictionary:
	var check := _validate_purchase(aircraft_id, available_chf, hangar_slots)
	if not bool(check["ok"]):
		return check
	var ship: Dictionary = _fleet[aircraft_id]
	var spec: HeliSpec = ship["spec"]
	ship["owned"] = true
	ship["skids_integrity"] = 100.0
	ship["airframe_integrity"] = 100.0
	ship["rotor_integrity"] = 100.0
	ship["wear_hours"] = 0.0
	ship["grounded_days_remaining"] = 0
	ship["repair_progress_days"] = 0.0
	if spec != null:
		ship["fuel_kg"] = spec.fuel_capacity_kg * DEFAULT_FUEL_FRACTION
	return {
		"ok": true,
		"aircraft_id": aircraft_id,
		"cost_chf": int(ship["purchase_price_chf"]),
		"reason": "",
	}


func select_aircraft(aircraft_id: String) -> bool:
	if not is_airworthy(aircraft_id):
		return false
	active_aircraft_id = aircraft_id
	return true


func _first_airworthy_aircraft_id() -> String:
	for aircraft_id in ROSTER_ORDER:
		if is_airworthy(aircraft_id):
			return aircraft_id
	return ""


func set_assigned_rig(aircraft_id: String, rig_id: String) -> bool:
	if not _fleet.has(aircraft_id) or not RIG_TYPES.has(rig_id):
		return false
	var ship: Dictionary = _fleet[aircraft_id]
	ship["assigned_rig"] = rig_id
	return true


func set_fuel_kg(aircraft_id: String, fuel_kg: float) -> float:
	if not _fleet.has(aircraft_id):
		return 0.0
	var ship: Dictionary = _fleet[aircraft_id]
	var spec: HeliSpec = ship["spec"]
	var cap := spec.fuel_capacity_kg if spec != null else 500.0
	var clamped := clampf(fuel_kg, 0.0, cap)
	ship["fuel_kg"] = clamped
	return clamped


func refuel_aircraft(
	aircraft_id: String,
	target_fraction: float = 1.0,
	price_per_kg_chf: float = 2.4
) -> Dictionary:
	if not _fleet.has(aircraft_id):
		return {"added_kg": 0.0, "cost_chf": 0, "fuel_kg": 0.0}
	var ship: Dictionary = _fleet[aircraft_id]
	var spec: HeliSpec = ship["spec"]
	var cap := spec.fuel_capacity_kg if spec != null else 500.0
	var current_kg := float(ship["fuel_kg"])
	var target_kg := clampf(target_fraction, 0.0, 1.0) * cap
	var added_kg := maxf(target_kg - current_kg, 0.0)
	if added_kg > 0.0:
		ship["fuel_kg"] = target_kg
	var cost_chf := int(round(added_kg * maxf(price_per_kg_chf, 0.0)))
	return {
		"added_kg": added_kg,
		"cost_chf": cost_chf,
		"fuel_kg": float(ship["fuel_kg"]),
	}


func assign_ai_crew(aircraft_id: String, staff_id: String) -> bool:
	if not _fleet.has(aircraft_id):
		return false
	if not staff_id.is_empty() and not is_airworthy(aircraft_id):
		return false
	var ship: Dictionary = _fleet[aircraft_id]
	ship["assigned_ai_crew_id"] = staff_id
	return true


func apply_damage_summary(
	aircraft_id: String,
	dmg_summary: Dictionary,
	workshop_level: int = 1,
	mechanic_bonus_days: float = 0.0
) -> Dictionary:
	if not _fleet.has(aircraft_id):
		return {"grounded": false, "grounded_days_remaining": 0, "total_bill_chf": 0}
	var ship: Dictionary = _fleet[aircraft_id]

	var skids_loss := maxf(100.0 - float(dmg_summary.get("skids_integrity", 100.0)), 0.0)
	var airframe_loss := maxf(100.0 - float(dmg_summary.get("airframe_integrity", 100.0)), 0.0)
	var rotor_loss := maxf(100.0 - float(dmg_summary.get("rotor_integrity", 100.0)), 0.0)
	var wear_added := maxf(float(dmg_summary.get("wear_hours", 0.0)), 0.0)

	ship["skids_integrity"] = maxf(float(ship["skids_integrity"]) - skids_loss, 0.0)
	ship["airframe_integrity"] = maxf(float(ship["airframe_integrity"]) - airframe_loss, 0.0)
	ship["rotor_integrity"] = maxf(float(ship["rotor_integrity"]) - rotor_loss, 0.0)
	ship["wear_hours"] = float(ship["wear_hours"]) + wear_added

	var rotor_struck := bool(dmg_summary.get("rotor_struck", false))
	var crashed := bool(dmg_summary.get("crashed", false))
	var min_integrity := minf(
		float(ship["skids_integrity"]),
		minf(float(ship["airframe_integrity"]), float(ship["rotor_integrity"]))
	)
	var needs_grounding := crashed or rotor_struck or min_integrity <= 20.0

	var repair_raw := int(dmg_summary.get("repair_cost_chf", 0))
	var deductible_chf := int(dmg_summary.get("insurance_deductible_chf", 0))
	if rotor_struck and repair_raw <= 0:
		repair_raw = DamageTracker.ROTOR_REPAIR_CHF
	elif crashed and repair_raw <= 0:
		repair_raw = DamageTracker.AIRFRAME_CRASH_CHF
	if (crashed or rotor_struck) and deductible_chf <= 0:
		deductible_chf = DamageTracker.DEDUCTIBLE_CHF

	var discount := clampf(float(maxi(workshop_level - 1, 0)) * 0.10, 0.0, 0.30)
	var bill_repair := int(round(float(repair_raw) * (1.0 - discount)))

	if needs_grounding:
		var base_days := 2
		if rotor_struck and crashed:
			base_days = 5
		elif rotor_struck:
			base_days = 4
		elif crashed:
			base_days = 3
		if min_integrity < 25.0:
			base_days += 1
		var speed_reduction := maxi(workshop_level - 1, 0) + int(floor(maxf(mechanic_bonus_days, 0.0)))
		var final_days := maxi(1, base_days - speed_reduction)
		ship["grounded_days_remaining"] = maxi(int(ship["grounded_days_remaining"]), final_days)
		ship["repair_progress_days"] = maxf(
			float(ship["repair_progress_days"]),
			float(ship["grounded_days_remaining"])
		)
		ship["assigned_ai_crew_id"] = ""

	return {
		"aircraft_id": aircraft_id,
		"grounded": int(ship["grounded_days_remaining"]) > 0,
		"grounded_days_remaining": int(ship["grounded_days_remaining"]),
		"repair_cost_chf": bill_repair,
		"insurance_deductible_chf": deductible_chf,
		"total_bill_chf": bill_repair + deductible_chf,
		"wear_hours_added": wear_added,
	}


func advance_day(mechanic_bonus_days: float = 0.0) -> Array[String]:
	var newly_airworthy: Array[String] = []
	var daily_progress := 1.0 + maxf(mechanic_bonus_days, 0.0)
	for aircraft_id in ROSTER_ORDER:
		var ship: Dictionary = _fleet[aircraft_id]
		var days_left := int(ship["grounded_days_remaining"])
		if days_left <= 0:
			continue
		var rem := maxf(float(ship["repair_progress_days"]), float(days_left))
		if float(ship["repair_progress_days"]) <= 0.0:
			rem = float(days_left)
		rem = maxf(rem - daily_progress, 0.0)
		ship["repair_progress_days"] = rem
		var new_days := int(ceil(rem - 0.0001)) if rem > 0.0001 else 0
		ship["grounded_days_remaining"] = new_days
		if new_days <= 0:
			ship["skids_integrity"] = 100.0
			ship["airframe_integrity"] = 100.0
			ship["rotor_integrity"] = 100.0
			ship["wear_hours"] = 0.0
			ship["repair_progress_days"] = 0.0
			newly_airworthy.append(aircraft_id)
	return newly_airworthy


func to_dict() -> Dictionary:
	var ships := {}
	for aircraft_id in ROSTER_ORDER:
		var ship: Dictionary = _fleet[aircraft_id]
		ships[aircraft_id] = {
			"owned": bool(ship["owned"]),
			"fuel_kg": float(ship["fuel_kg"]),
			"assigned_rig": String(ship["assigned_rig"]),
			"skids_integrity": float(ship["skids_integrity"]),
			"airframe_integrity": float(ship["airframe_integrity"]),
			"rotor_integrity": float(ship["rotor_integrity"]),
			"wear_hours": float(ship["wear_hours"]),
			"grounded_days_remaining": int(ship["grounded_days_remaining"]),
			"repair_progress_days": float(ship["repair_progress_days"]),
			"assigned_ai_crew_id": String(ship["assigned_ai_crew_id"]),
		}
	return {
		"active_aircraft_id": active_aircraft_id,
		"ships": ships,
	}


func from_dict(data: Dictionary) -> void:
	reset_career()
	var ships: Variant = data.get("ships", {})
	if ships is Dictionary:
		for aircraft_id in ROSTER_ORDER:
			if not ships.has(aircraft_id):
				continue
			var saved: Dictionary = ships[aircraft_id]
			var ship: Dictionary = _fleet[aircraft_id]
			ship["owned"] = bool(saved.get("owned", ship["owned"]))
			ship["fuel_kg"] = float(saved.get("fuel_kg", ship["fuel_kg"]))
			var rig := String(saved.get("assigned_rig", ship["assigned_rig"]))
			if RIG_TYPES.has(rig):
				ship["assigned_rig"] = rig
			ship["skids_integrity"] = float(saved.get("skids_integrity", 100.0))
			ship["airframe_integrity"] = float(saved.get("airframe_integrity", 100.0))
			ship["rotor_integrity"] = float(saved.get("rotor_integrity", 100.0))
			ship["wear_hours"] = float(saved.get("wear_hours", 0.0))
			ship["grounded_days_remaining"] = int(saved.get("grounded_days_remaining", 0))
			ship["repair_progress_days"] = float(
				saved.get("repair_progress_days", float(ship["grounded_days_remaining"]))
			)
			ship["assigned_ai_crew_id"] = String(saved.get("assigned_ai_crew_id", ""))
	var saved_active := String(data.get("active_aircraft_id", "lama"))
	if is_airworthy(saved_active):
		active_aircraft_id = saved_active
	else:
		var fallback := _first_airworthy_aircraft_id()
		active_aircraft_id = fallback if not fallback.is_empty() else "lama"


func _load_spec(aircraft_id: String) -> HeliSpec:
	var path := "res://data/helicopters/%s.tres" % aircraft_id
	var res := ResourceLoader.load(path) as HeliSpec
	if res == null:
		push_error("FleetManager: failed to load %s" % path)
	return res
