class_name Aerodynamics
extends RefCounted
## Pure aerodynamic formulas for Air Zermatt sim-cade helicopter flight (SPEC §5).

const GRAVITY_MPS2 := 9.80665
const ISA_SEA_LEVEL_TEMP_K := 288.15
const ISA_LAPSE_RATE_K_PER_M := 0.0065
const ISA_SEA_LEVEL_RHO := 1.225
const ISA_EXPONENT := 4.25588

const IGE_MAX_BOOST := 0.16
const ETL_START_KMH := 16.0
const ETL_FULL_KMH := 45.0
const ETL_MAX_BOOST := 0.20

const VRS_MIN_SINK_MPS := 5.0
const VRS_MAX_SINK_MPS := 10.5
const VRS_MAX_HORIZ_KMH := 15.0
const VRS_MAX_LIFT_LOSS := 0.28

const LATERAL_ASSIST_MAX_KMH := 90.0
const LATERAL_ASSIST_ACCEL_MPS2 := 6.8
const TURN_COORD_MIN_FWD_MPS := 14.0
const DEFAULT_CLIMB_MAX_VSI_MPS := 12.6
const PRECISION_LOWER_MAX_VSI_MPS := 6.5
const PRECISION_LOWER_INPUT_SPLIT := 0.50
const DEFAULT_DUMP_MAX_VSI_MPS := 16.2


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
	var overload_boost := maxf(mass_ratio - 1.0, 0.0) * 0.65
	var power_demand := (
		(0.16 + 0.84 * pow(col, 1.20)) * (0.68 + 0.26 * mass_ratio + overload_boost)
	)
	var density_penalty := 1.0 / pow(maxf(sigma, 0.25), 0.22)
	return clampf(power_demand * density_penalty * 92.0, 0.0, 125.0)


static func compute_hover_collective(
	spec: HeliSpec,
	altitude_m: float,
	total_mass_kg: float,
	agl_m: float,
	horiz_airspeed_mps: float,
	tilt_cos: float = 1.0,
	extra_vertical_load_n: float = 0.0
) -> float:
	var weight_n := total_mass_kg * GRAVITY_MPS2 + maxf(extra_vertical_load_n, 0.0)
	var eff_cos := maxf(tilt_cos, 0.25)
	var required_thrust_n := weight_n / eff_cos
	var alt_scale := altitude_thrust_scale(altitude_m, spec.service_ceiling_m)
	var ige := ige_multiplier(agl_m, spec.get_rotor_diameter_m())
	var etl := etl_multiplier(horiz_airspeed_mps)
	var full_thrust_n := maxf(spec.sea_level_max_thrust_n * alt_scale * ige * etl, 1.0)
	var pitch_fraction := required_thrust_n / full_thrust_n
	return clampf((pitch_fraction - 0.08) / 0.92, 0.05, 1.0)


static func yaw_aligned_basis(body_basis: Basis) -> Basis:
	var fwd := Vector3(-body_basis.z.x, 0.0, -body_basis.z.z)
	if fwd.length_squared() < 1e-6:
		fwd = Vector3(-body_basis.y.x, 0.0, -body_basis.y.z)
	if fwd.length_squared() < 1e-6:
		return Basis.IDENTITY
	fwd = fwd.normalized()
	var right := fwd.cross(Vector3.UP).normalized()
	return Basis(right, Vector3.UP, -fwd)


static func compute_parasitic_drag(
	rel_vel_local: Vector3,
	air_density: float,
	spec: HeliSpec,
	body_basis: Basis = Basis.IDENTITY
) -> Vector3:
	var areas := Vector3(spec.drag_area_side_m2, spec.drag_area_vert_m2, spec.drag_area_front_m2)
	if body_basis == Basis.IDENTITY:
		return Vector3(
			-0.5 * air_density * areas.x * absf(rel_vel_local.x) * rel_vel_local.x,
			-0.5 * air_density * areas.y * absf(rel_vel_local.y) * rel_vel_local.y,
			-0.5 * air_density * areas.z * absf(rel_vel_local.z) * rel_vel_local.z
		)
	var yaw_basis := yaw_aligned_basis(body_basis)
	var world_vel := body_basis * rel_vel_local
	var yaw_vel := yaw_basis.inverse() * world_vel
	var yaw_drag := Vector3(
		-0.5 * air_density * areas.x * absf(yaw_vel.x) * yaw_vel.x,
		-0.5 * air_density * areas.y * absf(yaw_vel.y) * yaw_vel.y,
		-0.5 * air_density * areas.z * absf(yaw_vel.z) * yaw_vel.z
	)
	return body_basis.inverse() * (yaw_basis * yaw_drag)


static func compute_rotor_h_force(
	yaw_vel: Vector3,
	air_density: float,
	spec: HeliSpec
) -> Vector3:
	var horiz := Vector2(yaw_vel.x, yaw_vel.z)
	var horiz_speed := horiz.length()
	if horiz_speed < 1e-4:
		return Vector3.ZERO
	var drag_rise_start_mps := (maxf(spec.vne_kmh, 120.0) * 0.53) / 3.6
	var excess := maxf(horiz_speed - drag_rise_start_mps, 0.0)
	var rho_ratio := air_density / ISA_SEA_LEVEL_RHO
	var rotor_scale := maxf(spec.sea_level_max_thrust_n / 29500.0, 0.5)
	var f_mag := rho_ratio * rotor_scale * (24.0 * horiz_speed + 9.2 * excess * excess)
	var dir := horiz / horiz_speed
	return Vector3(-dir.x * f_mag, 0.0, -dir.y * f_mag)


static func compute_input_smoothing_alpha(delta: float, tau_s: float = 0.085) -> float:
	if tau_s <= 0.0:
		return 1.0
	return clampf(1.0 - exp(-maxf(delta, 0.0) / tau_s), 0.0, 1.0)


static func compute_sideslip_beta(local_vel: Vector3) -> float:
	var fwd_speed := maxf(-local_vel.z, 0.0)
	return atan2(local_vel.x, maxf(fwd_speed, 8.0))


static func compute_weathervane_torque_y(local_vel: Vector3, spec: HeliSpec) -> float:
	var fwd_speed := maxf(-local_vel.z, 0.0)
	if fwd_speed < 1.0:
		return 0.0
	var beta := compute_sideslip_beta(local_vel)
	var speed_factor := clampf(fwd_speed / 28.0, 0.0, 1.25)
	return -sin(beta) * spec.yaw_authority * 0.85 * speed_factor


static func compute_lateral_cyclic_assist_force(
	eff_cyclic_x: float,
	horiz_airspeed_mps: float,
	total_mass_kg: float,
	collective: float,
	rotor_rpm_pct: float,
	yaw_basis: Basis
) -> Vector3:
	## Responsive lateral cyclic translation assist below 90 km/h (25 m/s).
	var max_mps := LATERAL_ASSIST_MAX_KMH / 3.6
	if horiz_airspeed_mps >= max_mps or absf(eff_cyclic_x) < 1e-4:
		return Vector3.ZERO
	var speed_fade := 1.0 - clampf(horiz_airspeed_mps / max_mps, 0.0, 1.0)
	var lift_scale := clampf((collective - 0.12) / 0.25, 0.0, 1.0) * clampf(rotor_rpm_pct, 0.0, 1.0)
	var force_mag := (
		eff_cyclic_x * total_mass_kg * LATERAL_ASSIST_ACCEL_MPS2 * speed_fade * lift_scale
	)
	return yaw_basis.x * force_mag


static func compute_cyclic_propulsion_force(
	eff_cyclic: Vector2,
	horiz_airspeed_mps: float,
	total_mass_kg: float,
	collective: float,
	rotor_rpm_pct: float,
	yaw_basis: Basis,
	spec: HeliSpec = null
) -> Vector3:
	## Crisp forward/aft longitudinal cyclic propulsion tapering smoothly near 0.88 * Vne.
	if absf(eff_cyclic.y) < 1e-4 or total_mass_kg <= 0.0:
		return Vector3.ZERO
	var vne_kmh := spec.vne_kmh if spec != null else 287.0
	var vne_mps := maxf(vne_kmh / 3.6, 20.0)
	var taper_start := 0.88 * vne_mps
	var t := clampf((horiz_airspeed_mps - taper_start) / maxf(vne_mps - taper_start, 1.0), 0.0, 1.0)
	var speed_taper := 1.0 - t * t * (3.0 - 2.0 * t)
	var lift_scale := (
		clampf((collective - 0.12) / 0.25, 0.0, 1.0) * clampf(rotor_rpm_pct, 0.0, 1.0)
	)
	return -yaw_basis.z * eff_cyclic.y * total_mass_kg * 5.2 * speed_taper * lift_scale


static func compute_max_climb_roc_mps(
	spec: HeliSpec,
	altitude_m: float,
	horiz_airspeed_mps: float = 0.0,
	total_mass_kg: float = 0.0
) -> float:
	var sl_roc := spec.sea_level_max_roc_mps if spec != null else DEFAULT_CLIMB_MAX_VSI_MPS
	var ceiling_m := spec.service_ceiling_m if spec != null else 7010.0
	var vy_spd := spec.vy_speed_mps if spec != null else 28.0
	var vy_bonus_max := spec.vy_climb_bonus_mps if spec != null else 2.5

	var sigma := isa_density_ratio(maxf(altitude_m, 0.0))
	var eff_alt := maxf(altitude_m - 2500.0, 0.0)
	var sigma_eff := isa_density_ratio(eff_alt)
	var alt_frac := clampf(eff_alt / maxf(ceiling_m - 2500.0, 1500.0), 0.0, 1.25)
	var alt_factor := pow(maxf(sigma_eff, 0.20), 0.85) * clampf(
		1.0 - 0.30 * pow(alt_frac, 1.45), 0.15, 1.0
	)

	var weight_scale := 1.0
	if spec != null and total_mass_kg > 0.0:
		var ref_mass := spec.get_default_payload_mass_kg(0.65)
		var payload_span := maxf(spec.max_takeoff_weight_kg - spec.mass_empty_kg, 200.0)
		var mass_delta_ratio := (total_mass_kg - ref_mass) / payload_span
		weight_scale = clampf(1.0 - 0.42 * mass_delta_ratio, 0.45, 1.18)

	var vy_bonus := 0.0
	if vy_spd > 1.0 and vy_bonus_max > 0.0 and horiz_airspeed_mps > 0.1:
		var spd_ratio := clampf(horiz_airspeed_mps / vy_spd, 0.0, 2.2)
		var vy_curve := 0.0
		if spd_ratio <= 1.0:
			vy_curve = spd_ratio * spd_ratio * (3.0 - 2.0 * spd_ratio)
		else:
			vy_curve = maxf(1.0 - 0.45 * pow(spd_ratio - 1.0, 1.5), 0.15)
		vy_bonus = vy_bonus_max * vy_curve * clampf(
			pow(maxf(sigma, 0.2), 0.5) * weight_scale, 0.35, 1.15
		)

	return maxf(sl_roc * alt_factor * weight_scale + vy_bonus, 0.5)


static func compute_target_vsi(
	throttle_cmd: float,
	spec: HeliSpec = null,
	altitude_m: float = 0.0,
	horiz_airspeed_mps: float = 0.0,
	total_mass_kg: float = 0.0
) -> float:
	## POH altitude/weight-aware climb with Vy lift bonus vs two-stage progressive lowering.
	var cmd := clampf(throttle_cmd, -1.0, 1.0)
	if cmd >= 0.0:
		var max_roc := compute_max_climb_roc_mps(
			spec, altitude_m, horiz_airspeed_mps, total_mass_kg
		)
		return cmd * max_roc
	var down := -cmd
	if down <= PRECISION_LOWER_INPUT_SPLIT:
		return -PRECISION_LOWER_MAX_VSI_MPS * (down / PRECISION_LOWER_INPUT_SPLIT)
	var dump_max := spec.max_descent_rate_mps if spec != null else DEFAULT_DUMP_MAX_VSI_MPS
	var stage2_t := (down - PRECISION_LOWER_INPUT_SPLIT) / (1.0 - PRECISION_LOWER_INPUT_SPLIT)
	return -lerpf(PRECISION_LOWER_MAX_VSI_MPS, dump_max, clampf(stage2_t, 0.0, 1.0))
