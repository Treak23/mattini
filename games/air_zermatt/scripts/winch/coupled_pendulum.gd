class_name CoupledPendulum
extends RefCounted
## Sub-stepped two-body coupled rope constraint solver (8 substeps per physics tick).
##
## Models Helicopter + Suspended Load as two rigid bodies coupled by a unilateral
## inelastic cable constraint at each body's true attachment offset (supporting both
## symmetric belly longline and asymmetric side rescue hoist roll moments), with
## motorized reel rate, aerodynamic load drag, and swing damping.

const SUBSTEPS: int = 8
const POSITION_SLOP_M: float = 0.002
const BAUMGARTE_BIAS: float = 0.22
const MAX_TENSION_RATIO: float = 8.0


class BodyState:
	extends RefCounted
	## Lightweight rigid-body state used inside the 8-substep constraint solver.
	var pos: Vector3 = Vector3.ZERO
	var vel: Vector3 = Vector3.ZERO
	var basis: Basis = Basis.IDENTITY
	var ang_vel: Vector3 = Vector3.ZERO
	var attach_local: Vector3 = Vector3.ZERO
	var mass_kg: float = 1000.0
	var inertia_local: Vector3 = Vector3(1000.0, 1000.0, 1000.0)

	func inv_mass() -> float:
		return 0.0 if mass_kg <= 0.0 else 1.0 / mass_kg

	func attach_offset_world() -> Vector3:
		return basis * attach_local

	func attach_world() -> Vector3:
		return pos + attach_offset_world()

	func inv_inertia_world_mul(v: Vector3) -> Vector3:
		var local_v := basis.transposed() * v
		var ix := 0.0 if inertia_local.x <= 0.0 else local_v.x / inertia_local.x
		var iy := 0.0 if inertia_local.y <= 0.0 else local_v.y / inertia_local.y
		var iz := 0.0 if inertia_local.z <= 0.0 else local_v.z / inertia_local.z
		return basis * Vector3(ix, iy, iz)

	func apply_impulse_at(impulse: Vector3, offset_world: Vector3) -> void:
		vel += impulse * inv_mass()
		ang_vel += inv_inertia_world_mul(offset_world.cross(impulse))

	func integrate(sub_dt: float, accel: Vector3) -> void:
		vel += accel * sub_dt
		pos += vel * sub_dt
		var ang_speed := ang_vel.length()
		if ang_speed > 1e-6:
			var axis := ang_vel / ang_speed
			basis = (Basis(axis, ang_speed * sub_dt) * basis).orthonormalized()


var target_length_m: float = 15.0
var min_length_m: float = 0.0
var max_length_m: float = 50.0
var reel_rate_mps: float = 0.0
var load_drag_area_m2: float = 1.2
var load_drag_coeff: float = 1.05
var air_density_kgm3: float = 1.0
var swing_damping: float = 0.35
var compliance: float = 0.0
var gravity_mps2: float = 9.81


func set_target_length(length_m: float) -> void:
	target_length_m = clampf(length_m, min_length_m, max_length_m)


func step_states(
	dt: float,
	heli: BodyState,
	load_state: BodyState,
	wind_vel: Vector3 = Vector3.ZERO,
	apply_heli_gravity: bool = false,
	apply_load_gravity: bool = true
) -> Dictionary:
	## Advance two-body state over dt seconds using SUBSTEPS constraint substeps.
	if dt <= 0.0 or not is_finite(dt):
		return _empty_result(heli, load_state)

	var sub_dt := dt / float(SUBSTEPS)
	var total_heli_impulse := Vector3.ZERO
	var total_load_impulse := Vector3.ZERO
	var total_drag_impulse := Vector3.ZERO
	var total_heli_ang_impulse := Vector3.ZERO
	var last_is_taut := false
	var last_stretch := 0.0

	var heli_accel := Vector3(0.0, -gravity_mps2, 0.0) if apply_heli_gravity else Vector3.ZERO
	var load_accel := Vector3(0.0, -gravity_mps2, 0.0) if apply_load_gravity else Vector3.ZERO

	for _i in range(SUBSTEPS):
		var old_len := target_length_m
		target_length_m = clampf(
			target_length_m + reel_rate_mps * sub_dt,
			min_length_m,
			max_length_m
		)
		var actual_reel_rate := (target_length_m - old_len) / sub_dt

		# Aerodynamic drag on load relative to ambient wind
		var rel_air := load_state.vel - wind_vel
		var air_speed := rel_air.length()
		var drag_force := Vector3.ZERO
		if air_speed > 1e-4 and load_state.mass_kg > 0.0:
			var q := 0.5 * air_density_kgm3 * air_speed * load_drag_coeff * load_drag_area_m2
			drag_force = -rel_air * q
			# Clamp drag impulse so it cannot reverse relative airspeed in one substep
			var max_drag_accel := air_speed / sub_dt
			var drag_accel_len := drag_force.length() * load_state.inv_mass()
			if drag_accel_len > max_drag_accel:
				drag_force *= max_drag_accel / drag_accel_len
		total_drag_impulse += drag_force * sub_dt

		heli.integrate(sub_dt, heli_accel)
		load_state.integrate(
			sub_dt,
			load_accel + drag_force * load_state.inv_mass()
		)

		var step_res := _solve_rope_substep(
			sub_dt,
			heli,
			load_state,
			actual_reel_rate
		)
		total_heli_impulse += step_res["heli_impulse"]
		total_load_impulse += step_res["load_impulse"]
		total_heli_ang_impulse += step_res["heli_ang_impulse"]
		last_is_taut = step_res["is_taut"]
		last_stretch = step_res["stretch_m"]

		_sanitize_state(heli)
		_sanitize_state(load_state)

	var heli_force := total_heli_impulse / dt
	var load_constraint_force := total_load_impulse / dt
	var load_drag_force := total_drag_impulse / dt
	var max_force := maxf(load_state.mass_kg, 100.0) * gravity_mps2 * MAX_TENSION_RATIO
	if heli_force.length() > max_force:
		heli_force = heli_force.normalized() * max_force
	if load_constraint_force.length() > max_force:
		load_constraint_force = load_constraint_force.normalized() * max_force

	var attach_dist := heli.attach_world().distance_to(load_state.attach_world())
	return {
		"tension_n": heli_force.length(),
		"cable_length_m": target_length_m,
		"actual_distance_m": attach_dist,
		"stretch_m": last_stretch,
		"is_taut": last_is_taut,
		"heli_force_n": heli_force,
		"load_force_n": load_constraint_force + load_drag_force,
		"load_constraint_force_n": load_constraint_force,
		"load_drag_force_n": load_drag_force,
		"heli_torque_nm": total_heli_ang_impulse / dt,
	}


func solve_for_rigid_bodies(
	dt: float,
	heli_params: Dictionary,
	load_params: Dictionary,
	wind_vel: Vector3 = Vector3.ZERO
) -> Dictionary:
	## Compute equivalent coupled tension & drag forces for live Jolt RigidBody3D nodes.
	var heli := BodyState.new()
	heli.pos = heli_params.get("pos", Vector3.ZERO)
	heli.vel = heli_params.get("vel", Vector3.ZERO)
	heli.basis = heli_params.get("basis", Basis.IDENTITY)
	heli.ang_vel = heli_params.get("ang_vel", Vector3.ZERO)
	heli.attach_local = heli_params.get("attach_local", Vector3.ZERO)
	heli.mass_kg = maxf(float(heli_params.get("mass_kg", 1600.0)), 1.0)
	heli.inertia_local = heli_params.get(
		"inertia_local",
		Vector3(3500.0, 5000.0, 4200.0)
	)

	var load_state := BodyState.new()
	load_state.pos = load_params.get("pos", Vector3.ZERO)
	load_state.vel = load_params.get("vel", Vector3.ZERO)
	load_state.basis = load_params.get("basis", Basis.IDENTITY)
	load_state.ang_vel = load_params.get("ang_vel", Vector3.ZERO)
	load_state.attach_local = load_params.get("attach_local", Vector3.ZERO)
	load_state.mass_kg = maxf(float(load_params.get("mass_kg", 350.0)), 1.0)
	load_state.inertia_local = load_params.get(
		"inertia_local",
		Vector3(120.0, 120.0, 120.0)
	)

	var result := step_states(dt, heli, load_state, wind_vel, false, true)
	result["predicted_load_pos"] = load_state.pos
	result["predicted_load_vel"] = load_state.vel
	return result


func _solve_rope_substep(
	sub_dt: float,
	heli: BodyState,
	load_state: BodyState,
	actual_reel_rate: float
) -> Dictionary:
	var r_h := heli.attach_offset_world()
	var r_l := load_state.attach_offset_world()
	var p_h := heli.pos + r_h
	var p_l := load_state.pos + r_l
	var delta := p_l - p_h
	var dist := delta.length()

	if dist <= 1e-6 or dist <= target_length_m:
		return {
			"heli_impulse": Vector3.ZERO,
			"load_impulse": Vector3.ZERO,
			"heli_ang_impulse": Vector3.ZERO,
			"is_taut": false,
			"stretch_m": 0.0,
		}

	var n := delta / dist
	var stretch := dist - target_length_m

	var v_h := heli.vel + heli.ang_vel.cross(r_h)
	var v_l := load_state.vel + load_state.ang_vel.cross(r_l)
	var v_rel := v_l - v_h
	var v_rel_n := v_rel.dot(n)

	var w_h := _effective_inv_mass(heli, r_h, n)
	var w_l := _effective_inv_mass(load_state, r_l, n)
	var w_sum := w_h + w_l
	if w_sum <= 1e-12:
		return {
			"heli_impulse": Vector3.ZERO,
			"load_impulse": Vector3.ZERO,
			"heli_ang_impulse": Vector3.ZERO,
			"is_taut": false,
			"stretch_m": stretch,
		}

	var pos_error := maxf(stretch - POSITION_SLOP_M, 0.0)
	var raw_bias := (BAUMGARTE_BIAS / sub_dt) * pos_error
	var bias := minf(raw_bias, minf(pos_error * 3.5, 0.85))
	var soft := compliance / (sub_dt * sub_dt)

	# Unilateral tension impulse: pulls bodies together when separating or stretched
	var j_n := (v_rel_n + bias - actual_reel_rate) / (w_sum + soft)
	if j_n <= 0.0:
		return {
			"heli_impulse": Vector3.ZERO,
			"load_impulse": Vector3.ZERO,
			"heli_ang_impulse": Vector3.ZERO,
			"is_taut": false,
			"stretch_m": stretch,
		}

	var impulse_heli := n * j_n
	var impulse_load := -impulse_heli

	# Lateral swing damping perpendicular to rope vector
	var v_perp := v_rel - n * v_rel_n
	var swing_impulse := Vector3.ZERO
	if swing_damping > 0.0 and v_perp.length_squared() > 1e-8:
		var damp_frac := clampf(swing_damping * sub_dt, 0.0, 0.35)
		var reduced_mass := 1.0 / maxf(heli.inv_mass() + load_state.inv_mass(), 1e-9)
		swing_impulse = v_perp * (damp_frac * reduced_mass)
		impulse_heli += swing_impulse
		impulse_load -= swing_impulse

	heli.apply_impulse_at(impulse_heli, r_h)
	load_state.apply_impulse_at(impulse_load, r_l)

	# Positional projection to eliminate residual stretch under heavy loads
	if pos_error > 0.0:
		var corr := pos_error / w_sum
		var corr_vec := n * (corr * 0.5)
		heli.pos += corr_vec * heli.inv_mass()
		load_state.pos -= corr_vec * load_state.inv_mass()

	return {
		"heli_impulse": impulse_heli,
		"load_impulse": impulse_load,
		"heli_ang_impulse": r_h.cross(impulse_heli),
		"is_taut": true,
		"stretch_m": stretch,
	}


func _effective_inv_mass(body: BodyState, r: Vector3, dir: Vector3) -> float:
	var rxn := r.cross(dir)
	var ang_term := dir.dot(body.inv_inertia_world_mul(rxn).cross(r))
	return body.inv_mass() + maxf(ang_term, 0.0)


func _empty_result(heli: BodyState, load_state: BodyState) -> Dictionary:
	return {
		"tension_n": 0.0,
		"cable_length_m": target_length_m,
		"actual_distance_m": heli.attach_world().distance_to(load_state.attach_world()),
		"stretch_m": 0.0,
		"is_taut": false,
		"heli_force_n": Vector3.ZERO,
		"load_force_n": Vector3.ZERO,
		"heli_torque_nm": Vector3.ZERO,
	}


func _sanitize_state(body: BodyState) -> void:
	if not body.pos.is_finite():
		body.pos = Vector3.ZERO
	if not body.vel.is_finite():
		body.vel = Vector3.ZERO
	if not body.ang_vel.is_finite():
		body.ang_vel = Vector3.ZERO
	if not body.basis.is_finite():
		body.basis = Basis.IDENTITY
