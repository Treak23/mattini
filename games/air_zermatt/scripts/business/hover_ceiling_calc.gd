class_name HoverCeilingCalc
extends RefCounted
## Pure ISA hover ceiling, mass budget, and mission envelope calculations (SPEC §5).

const DEFAULT_CREW_KG := 85.0
const DEFAULT_IGE_AGL_M := 2.0
const BINARY_SEARCH_STEPS := 28

const RIG_MASS_KG := {
	"none": 0.0,
	"vip": 35.0,
	"belly_hook": 25.0,
	"belly_longline": 55.0,
	"side_hoist": 65.0,
	"ski_basket": 40.0,
}


static func get_rig_mass_kg(rig_id: String) -> float:
	return float(RIG_MASS_KG.get(rig_id, 0.0))


static func compute_total_mass_kg(
	spec: HeliSpec,
	fuel_kg: float,
	rig_mass_kg: float = 0.0,
	payload_kg: float = 0.0,
	crew_kg: float = DEFAULT_CREW_KG
) -> float:
	if spec == null:
		return 0.0
	return (
		spec.mass_empty_kg
		+ maxf(fuel_kg, 0.0)
		+ maxf(rig_mass_kg, 0.0)
		+ maxf(payload_kg, 0.0)
		+ maxf(crew_kg, 0.0)
	)


static func compute_max_hover_thrust_n(
	spec: HeliSpec,
	altitude_m: float,
	agl_m: float = -1.0
) -> float:
	if spec == null:
		return 0.0
	var sigma := Aerodynamics.isa_density_ratio(altitude_m)
	var alt_scale := pow(maxf(sigma, 0.1), 0.72)
	if spec.service_ceiling_m > 1000.0 and altitude_m > spec.service_ceiling_m * 0.75:
		var over := clampf(
			(altitude_m - spec.service_ceiling_m * 0.75) / (spec.service_ceiling_m * 0.5),
			0.0,
			1.0
		)
		alt_scale *= (1.0 - 0.18 * over)
	var ige := 1.0
	if agl_m >= 0.0:
		ige = Aerodynamics.ige_multiplier(agl_m, spec.get_rotor_diameter_m())
	return spec.sea_level_max_thrust_n * alt_scale * ige


static func estimate_hover_ceiling_oge_m(spec: HeliSpec, total_mass_kg: float) -> float:
	return _solve_hover_ceiling_m(spec, total_mass_kg, -1.0)


static func estimate_hover_ceiling_ige_m(
	spec: HeliSpec,
	total_mass_kg: float,
	agl_m: float = DEFAULT_IGE_AGL_M
) -> float:
	return _solve_hover_ceiling_m(spec, total_mass_kg, maxf(agl_m, 0.0))


static func evaluate_mission_envelope(
	spec: HeliSpec,
	fuel_kg: float,
	rig_mass_kg: float,
	payload_kg: float,
	target_alt_m: float
) -> Dictionary:
	var total_mass_kg := compute_total_mass_kg(spec, fuel_kg, rig_mass_kg, payload_kg)
	if spec == null:
		return {
			"total_mass_kg": total_mass_kg,
			"over_mtow": true,
			"mtow_margin_kg": 0.0,
			"oge_ceiling_m": 0.0,
			"ige_ceiling_m": 0.0,
			"hover_margin_pct": -100.0,
			"can_hover_oge": false,
			"can_hover_ige": false,
		}

	var mtow_margin_kg := spec.max_takeoff_weight_kg - total_mass_kg
	var over_mtow := total_mass_kg > spec.max_takeoff_weight_kg
	var oge_ceiling_m := estimate_hover_ceiling_oge_m(spec, total_mass_kg)
	var ige_ceiling_m := estimate_hover_ceiling_ige_m(spec, total_mass_kg, DEFAULT_IGE_AGL_M)

	var weight_n := total_mass_kg * Aerodynamics.GRAVITY_MPS2
	var max_oge_n := compute_max_hover_thrust_n(spec, target_alt_m, -1.0)
	var hover_margin_pct := ((max_oge_n - weight_n) / maxf(max_oge_n, 1.0)) * 100.0
	if target_alt_m > spec.service_ceiling_m:
		hover_margin_pct = minf(hover_margin_pct, -0.1)

	var can_hover_oge := (not over_mtow) and (target_alt_m <= oge_ceiling_m)
	var can_hover_ige := (not over_mtow) and (target_alt_m <= ige_ceiling_m)

	return {
		"total_mass_kg": total_mass_kg,
		"over_mtow": over_mtow,
		"mtow_margin_kg": mtow_margin_kg,
		"oge_ceiling_m": oge_ceiling_m,
		"ige_ceiling_m": ige_ceiling_m,
		"hover_margin_pct": hover_margin_pct,
		"can_hover_oge": can_hover_oge,
		"can_hover_ige": can_hover_ige,
	}


static func _solve_hover_ceiling_m(
	spec: HeliSpec,
	total_mass_kg: float,
	agl_m: float
) -> float:
	if spec == null or total_mass_kg <= 0.0:
		return 0.0
	var weight_n := total_mass_kg * Aerodynamics.GRAVITY_MPS2
	if compute_max_hover_thrust_n(spec, 0.0, agl_m) < weight_n:
		return 0.0
	var ceiling_cap := maxf(spec.service_ceiling_m, 0.0)
	if compute_max_hover_thrust_n(spec, ceiling_cap, agl_m) >= weight_n:
		return ceiling_cap

	var low := 0.0
	var high := ceiling_cap
	for _i in range(BINARY_SEARCH_STEPS):
		var mid := 0.5 * (low + high)
		if compute_max_hover_thrust_n(spec, mid, agl_m) >= weight_n:
			low = mid
		else:
			high = mid
	return low
