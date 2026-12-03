class_name Aerodynamics
extends RefCounted
## Pure aerodynamic formulas for Air Zermatt sim-cade helicopter flight (SPEC §5).

const GRAVITY_MPS2 := 9.80665
const ISA_SEA_LEVEL_TEMP_K := 288.15
const ISA_LAPSE_RATE_K_PER_M := 0.0065
const ISA_SEA_LEVEL_RHO := 1.225
const ISA_EXPONENT := 4.25588

const IGE_MAX_BOOST := 0.16
const ETL_START_KMH := 25.0
const ETL_FULL_KMH := 45.0
const ETL_MAX_BOOST := 0.14

const VRS_MIN_SINK_MPS := 5.0
const VRS_MAX_SINK_MPS := 10.5
const VRS_MAX_HORIZ_KMH := 15.0
const VRS_MAX_LIFT_LOSS := 0.28


static func isa_air_density(altitude_m: float) -> float:
	var h := clampf(altitude_m, -500.0, 11000.0)
	var temp_ratio := (ISA_SEA_LEVEL_TEMP_K - ISA_LAPSE_RATE_K_PER_M * h) / ISA_SEA_LEVEL_TEMP_K
	return ISA_SEA_LEVEL_RHO * pow(maxf(temp_ratio, 0.05), ISA_EXPONENT)


static func isa_density_ratio(altitude_m: float) -> float:
	return isa_air_density(altitude_m) / ISA_SEA_LEVEL_RHO


static func ige_multiplier(agl_m: float, rotor_diameter_m: float) -> float:
	if rotor_diameter_m <= 0.1 or agl_m < 0.0 or agl_m >= rotor_diameter_m:
		return 1.0
	var proximity := 1.0 - clampf(agl_m / rotor_diameter_m, 0.0, 1.0)
	return 1.0 + IGE_MAX_BOOST * pow(proximity, 1.5)


static func etl_multiplier(horiz_airspeed_mps: float) -> float:
	var kmh := maxf(horiz_airspeed_mps * 3.6, 0.0)
	var t := clampf((kmh - ETL_START_KMH) / (ETL_FULL_KMH - ETL_START_KMH), 0.0, 1.0)
	var smooth := t * t * (3.0 - 2.0 * t)
	return 1.0 + ETL_MAX_BOOST * smooth


static func vrs_intensity(vertical_vel_mps: float, horiz_airspeed_mps: float) -> float:
	var sink_mps := -vertical_vel_mps
	if sink_mps <= VRS_MIN_SINK_MPS:
		return 0.0
	var horiz_kmh := maxf(horiz_airspeed_mps * 3.6, 0.0)
	if horiz_kmh >= VRS_MAX_HORIZ_KMH:
		return 0.0
	var sink_t := clampf(
		(sink_mps - VRS_MIN_SINK_MPS) / (VRS_MAX_SINK_MPS - VRS_MIN_SINK_MPS),
		0.0,
		1.0
	)
	var horiz_t := 1.0 - clampf(horiz_kmh / VRS_MAX_HORIZ_KMH, 0.0, 1.0)
	return sink_t * horiz_t


static func vrs_lift_factor(vrs_amount: float) -> float:
	return 1.0 - VRS_MAX_LIFT_LOSS * clampf(vrs_amount, 0.0, 1.0)


static func altitude_thrust_scale(altitude_m: float, service_ceiling_m: float) -> float:
	var sigma := isa_density_ratio(altitude_m)
	var base := pow(maxf(sigma, 0.1), 0.72)
	if service_ceiling_m > 1000.0 and altitude_m > service_ceiling_m * 0.75:
		var over := clampf(
			(altitude_m - service_ceiling_m * 0.75) / (service_ceiling_m * 0.5),
			0.0,
			1.0
		)
		base *= (1.0 - 0.18 * over)
	return base


static func compute_thrust_n(
	spec: HeliSpec,
	altitude_m: float,
	collective: float,
	agl_m: float,
	horiz_airspeed_mps: float,
	vrs_amount: float
) -> float:
	var col := clampf(collective, 0.0, 1.0)
	var pitch_fraction := 0.08 + 0.92 * col
	var alt_scale := altitude_thrust_scale(altitude_m, spec.service_ceiling_m)
	var ige := ige_multiplier(agl_m, spec.get_rotor_diameter_m())
	var etl := etl_multiplier(horiz_airspeed_mps)
	var vrs := vrs_lift_factor(vrs_amount)
	return spec.sea_level_max_thrust_n * pitch_fraction * alt_scale * ige * etl * vrs


static func compute_torque_pct(
	collective: float,
	altitude_m: float,
	total_mass_kg: float,
	spec: HeliSpec
) -> float:
	var col := clampf(collective, 0.0, 1.0)
	var sigma := isa_density_ratio(altitude_m)
	var mass_ratio := total_mass_kg / maxf(spec.max_takeoff_weight_kg, 100.0)
	var power_demand := (0.14 + 0.86 * pow(col, 1.25)) * (0.82 + 0.28 * mass_ratio)
	var density_penalty := 1.0 / pow(maxf(sigma, 0.25), 0.42)
	return clampf(power_demand * density_penalty * 92.0, 0.0, 125.0)


static func compute_parasitic_drag(
	rel_vel_local: Vector3,
	air_density: float,
	spec: HeliSpec
) -> Vector3:
	var areas := Vector3(spec.drag_area_side_m2, spec.drag_area_vert_m2, spec.drag_area_front_m2)
	var drag := Vector3.ZERO
	drag.x = -0.5 * air_density * areas.x * absf(rel_vel_local.x) * rel_vel_local.x
	drag.y = -0.5 * air_density * areas.y * absf(rel_vel_local.y) * rel_vel_local.y
	drag.z = -0.5 * air_density * areas.z * absf(rel_vel_local.z) * rel_vel_local.z
	return drag
