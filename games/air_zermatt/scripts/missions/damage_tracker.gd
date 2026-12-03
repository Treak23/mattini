class_name DamageTracker
extends RefCounted
## Graded impact, wear, and maintenance damage tracker for Air Zermatt operations.
##
## Tracks Skids, Airframe, Main/Tail Rotors, and Cargo separately. Minor bumps
## cut payout rating and add maintenance wear hours; rotor strikes or crashes
## fail the active job and assess recovery/repair CHF charges.

signal damage_event(subsystem: String, severity: String, message: String)

const DEDUCTIBLE_CHF: int = 8500
const ROTOR_REPAIR_CHF: int = 45000
const AIRFRAME_CRASH_CHF: int = 32000

var skids_integrity: float = 100.0
var airframe_integrity: float = 100.0
var rotor_integrity: float = 100.0
var cargo_integrity: float = 100.0

var wear_hours: float = 0.0
var hard_landings: int = 0
var cargo_bumps: int = 0
var cargo_jettisoned: bool = false
var rotor_struck: bool = false
var crashed: bool = false
var repair_cost_chf: int = 0
var insurance_deductible_chf: int = 0


func reset() -> void:
	skids_integrity = 100.0
	airframe_integrity = 100.0
	rotor_integrity = 100.0
	cargo_integrity = 100.0
	wear_hours = 0.0
	hard_landings = 0
	cargo_bumps = 0
	cargo_jettisoned = false
	rotor_struck = false
	crashed = false
	repair_cost_chf = 0
	insurance_deductible_chf = 0


func record_skid_impact(
	vertical_speed_mps: float,
	horizontal_speed_mps: float = 0.0
) -> Dictionary:
	var v_spd := absf(vertical_speed_mps)
	var impact := maxf(v_spd, horizontal_speed_mps * 0.38)
	if impact <= 3.8:
		return {"severity": "smooth", "damage_pct": 0.0}

	if impact <= 6.8:
		var dmg := (impact - 3.8) * 4.0
		skids_integrity = maxf(skids_integrity - dmg, 0.0)
		wear_hours += 0.35
		repair_cost_chf += int(round(dmg * 110.0))
		damage_event.emit("skids", "firm", "Firm touchdown, check skid alignment.")
		return {"severity": "firm", "damage_pct": dmg}

	if impact <= 11.5:
		var dmg := 12.0 + (impact - 6.8) * 6.0
		skids_integrity = maxf(skids_integrity - dmg, 0.0)
		airframe_integrity = maxf(airframe_integrity - dmg * 0.35, 0.0)
		hard_landings += 1
		wear_hours += 2.5
		repair_cost_chf += int(round(dmg * 350.0))
		damage_event.emit("skids", "hard", "Hard landing! Skid wear logged.")
		return {"severity": "hard", "damage_pct": dmg}

	var severe := minf(42.0 + (impact - 11.5) * 10.0, 100.0)
	skids_integrity = maxf(skids_integrity - severe, 0.0)
	airframe_integrity = maxf(airframe_integrity - severe * 0.65, 0.0)
	hard_landings += 1
	wear_hours += 8.0
	repair_cost_chf += int(round(severe * 600.0))
	if impact > 12.5 or skids_integrity <= 0.0 or airframe_integrity <= 0.0:
		crashed = true
		insurance_deductible_chf = DEDUCTIBLE_CHF
		repair_cost_chf += AIRFRAME_CRASH_CHF
		damage_event.emit("skids", "crash", "Critical skid collapse! Aircraft grounded.")
		return {"severity": "crash", "damage_pct": severe}
	damage_event.emit("skids", "severe", "Severe skid impact! Airframe inspection required.")
	return {"severity": "severe", "damage_pct": severe}


func record_airframe_impact(speed_mps: float) -> Dictionary:
	var spd := absf(speed_mps)
	if spd <= 1.5:
		return {"severity": "none", "damage_pct": 0.0}
	var dmg := (spd - 1.5) * 9.0
	airframe_integrity = maxf(airframe_integrity - dmg, 0.0)
	wear_hours += 1.5 + dmg * 0.1
	repair_cost_chf += int(round(dmg * 420.0))
	if spd > 8.5 or airframe_integrity <= 10.0:
		crashed = true
		insurance_deductible_chf = DEDUCTIBLE_CHF
		repair_cost_chf += AIRFRAME_CRASH_CHF
		damage_event.emit("airframe", "crash", "Airframe crash! Mission aborted.")
		return {"severity": "crash", "damage_pct": dmg}
	damage_event.emit("airframe", "bump", "Airframe impact recorded.")
	return {"severity": "bump", "damage_pct": dmg}


func record_rotor_strike(part: String = "main_rotor", speed_mps: float = 5.0) -> Dictionary:
	rotor_integrity = 0.0
	rotor_struck = true
	crashed = true
	wear_hours += 24.0
	insurance_deductible_chf = DEDUCTIBLE_CHF
	repair_cost_chf += ROTOR_REPAIR_CHF + int(round(maxf(speed_mps, 1.0) * 500.0))
	damage_event.emit(
		"rotors",
		"strike",
		"Rotor strike (%s)! Recovery to Zermatt Heliport required." % part
	)
	return {"severity": "strike", "damage_pct": 100.0, "part": part}


func record_cargo_impact(speed_mps: float) -> Dictionary:
	var spd := absf(speed_mps)
	if spd <= 1.8:
		return {"severity": "clean", "damage_pct": 0.0}
	cargo_bumps += 1
	var dmg := 12.0 if spd <= 4.0 else minf(32.0 + (spd - 4.0) * 12.0, 80.0)
	cargo_integrity = maxf(cargo_integrity - dmg, 0.0)
	wear_hours += 0.25
	damage_event.emit("cargo", "bump", "Cargo bump logged! Watch descent rate.")
	return {"severity": "bump", "damage_pct": dmg}


func record_cargo_jettison() -> void:
	cargo_jettisoned = true
	cargo_integrity = 0.0
	wear_hours += 0.5
	damage_event.emit("cargo", "jettison", "Emergency load jettisoned! Cargo loss penalized.")


func get_composite_score() -> float:
	if crashed or rotor_struck:
		return 0.0
	var score := (
		0.40 * cargo_integrity
		+ 0.25 * skids_integrity
		+ 0.25 * airframe_integrity
		+ 0.10 * rotor_integrity
	)
	if cargo_jettisoned:
		score = minf(score, 35.0)
	return clampf(score, 0.0, 100.0)


func get_payout_multiplier() -> float:
	if crashed or rotor_struck:
		return 0.0
	if cargo_jettisoned:
		return 0.25
	return clampf(get_composite_score() / 100.0, 0.25, 1.0)


func get_grade() -> String:
	var grade := "D"
	if crashed or rotor_struck:
		grade = "F"
	elif not cargo_jettisoned:
		var score := get_composite_score()
		if score >= 95.0:
			grade = "S"
		elif score >= 85.0:
			grade = "A"
		elif score >= 70.0:
			grade = "B"
		elif score >= 50.0:
			grade = "C"
	return grade


func get_summary() -> Dictionary:
	return {
		"skids_integrity": skids_integrity,
		"airframe_integrity": airframe_integrity,
		"rotor_integrity": rotor_integrity,
		"cargo_integrity": cargo_integrity,
		"wear_hours": wear_hours,
		"hard_landings": hard_landings,
		"cargo_bumps": cargo_bumps,
		"cargo_jettisoned": cargo_jettisoned,
		"rotor_struck": rotor_struck,
		"crashed": crashed,
		"repair_cost_chf": repair_cost_chf,
		"insurance_deductible_chf": insurance_deductible_chf,
		"score": get_composite_score(),
		"payout_multiplier": get_payout_multiplier(),
		"grade": get_grade(),
	}
