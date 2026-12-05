class_name HeliBody
extends RigidBody3D
## Sim-cade helicopter RigidBody3D under Jolt Physics (SPEC §5).

signal sas_changed(enabled: bool)
signal searchlight_changed(enabled: bool)
signal strobes_changed(enabled: bool)
signal nvg_changed(enabled: bool)
signal hoist_power_changed(enabled: bool)
signal jettison_triggered
signal systems_changed
signal heli_reset
signal heli_crashed(world_pos: Vector3, reason: String)
signal hull_damaged(integrity_pct: float, delta_v: float)

const INPUT_SMOOTH_TAU_S := 0.045
const SAS_KP_PITCH := 42000.0
const SAS_KD_PITCH := 27500.0
const SAS_KP_ROLL := 54000.0
const SAS_KD_ROLL := 31500.0
const SAS_KD_YAW := 26000.0

const CRASH_DELTA_V_MPS := 13.5
const DAMAGE_DELTA_V_MIN_MPS := 5.5
const GENTLE_TOUCHDOWN_MAX_MPS := 4.2
const ROTOR_STRIKE_AGL_M := 1.8
const ROTOR_STRIKE_TILT_DEG := 68.0
const ROTOR_STRIKE_MIN_UP_Y := 0.35

@export var spec: HeliSpec
@export var brand: BrandCatalog
@export var sas_enabled: bool = true
@export var searchlight_enabled: bool = false
@export var strobes_enabled: bool = true
@export var nvg_enabled: bool = false
@export var hoist_enabled: bool = true
@export var read_player_input: bool = true

var collective: float = 0.0
var throttle_cmd: float = 0.0
var cyclic_input: Vector2 = Vector2.ZERO
var yaw_input: float = 0.0
var fuel_kg: float = 0.0
var rotor_rpm_pct: float = 1.0
var cable_length_m: float = 0.0
var cable_tension_n: float = 0.0
var vrs_intensity: float = 0.0
var torque_pct: float = 0.0
var agl_m: float = 0.0
var asl_m: float = 0.0
var airspeed_kmh: float = 0.0
var vario_mps: float = 0.0
var current_wind: Vector3 = Vector3.ZERO
var spawn_transform: Transform3D = Transform3D.IDENTITY
var hull_integrity: float = 100.0
var is_crashed: bool = false
var g_load: float = 1.0
var pad_parked: bool = false
var cabin_payload_mass_kg: float = 0.0
var rig_mass_kg: float = 0.0
var night_factor: float = 0.0:
	set(value):
		night_factor = clampf(value, 0.0, 1.0)
		_manual_night_override = true
		if is_inside_tree():
			_update_lights_visuals()

var _eff_cyclic: Vector2 = Vector2.ZERO
var _eff_yaw: float = 0.0
var _prev_l_key: bool = false
var _disc_tilt: Vector2 = Vector2.ZERO
var _wind_field: WindField = WindField.new()
var _sim_time: float = 0.0
var _visuals: Dictionary = {}
var _ige_ray: RayCast3D
var _rotor_wash: GPUParticles3D
var _pending_cable_forces: Array[Dictionary] = []
var _last_cable_tension: float = 0.0
var _pending_cable_down_n: float = 0.0
var _last_cable_vertical_load_n: float = 0.0
var _manual_collective_override: bool = false
var _prev_vel: Vector3 = Vector3.ZERO
var _prev_pos: Vector3 = Vector3.ZERO
var _has_prev_pos: bool = false
var _impact_cooldown_s: float = 0.0
var _intro_spool_active: bool = false
var _crash_fx: CrashExplosionFx = null
var _manual_night_override: bool = false
var _dnc_ref: WeakRef = null


func _ready() -> void:
	if spec == null:
		spec = ResourceLoader.load("res://data/helicopters/h125.tres") as HeliSpec
	if spec == null:
		spec = HeliSpec.new()
	if brand == null:
		brand = BrandCatalog.load_default()

	fuel_kg = spec.fuel_capacity_kg * 0.65
	inertia = Vector3(3800.0, 5400.0, 4200.0)
	mass = spec.get_default_payload_mass_kg(0.65) + cabin_payload_mass_kg + rig_mass_kg
	center_of_mass_mode = RigidBody3D.CENTER_OF_MASS_MODE_CUSTOM
	center_of_mass = Vector3(0.0, 0.85, 0.0)
	linear_damp_mode = RigidBody3D.DAMP_MODE_REPLACE
	angular_damp_mode = RigidBody3D.DAMP_MODE_REPLACE
	linear_damp = 0.0
	angular_damp = 0.0
	can_sleep = false
	contact_monitor = true
	max_contacts_reported = 6

	if physics_material_override == null:
		var pmat := PhysicsMaterial.new()
		pmat.friction = 0.85
		pmat.bounce = 0.04
		physics_material_override = pmat

	spawn_transform = global_transform
	_ensure_colliders()
	_ensure_sockets()
	_visuals = H125MeshBuilder.build_h125_visuals(self, brand, spec)
	_ensure_ige_ray()
	_ensure_rotor_wash()
	_update_lights_visuals()
	_update_cockpit_controls()
	_prev_vel = linear_velocity
	_prev_pos = global_position
	_has_prev_pos = true


func _physics_process(delta: float) -> void:
	_sim_time += delta
	var alt_m := global_position.y
	asl_m = alt_m
	current_wind = _wind_field.sample_wind(global_position, _sim_time)
	agl_m = _measure_agl()

	var dt := maxf(delta, 0.001)
	var teleported := _has_prev_pos and global_position.distance_to(_prev_pos) > 15.0
	if teleported:
		_prev_vel = linear_velocity
	var dv_vec := linear_velocity - _prev_vel
	var delta_v := dv_vec.length()
	var accel_g := (dv_vec / dt + Vector3(0.0, Aerodynamics.GRAVITY_MPS2, 0.0)).length()
	var raw_g := accel_g / Aerodynamics.GRAVITY_MPS2
	g_load = 1.0 if teleported else clampf(raw_g, 0.0, 16.0)
	if _impact_cooldown_s > 0.0:
		_impact_cooldown_s = maxf(_impact_cooldown_s - delta, 0.0)
	if not is_crashed and not teleported and not _intro_spool_active and not pad_parked:
		_check_crash_and_hull_damage(delta_v)
	_prev_vel = linear_velocity
	_prev_pos = global_position
	_has_prev_pos = true

	var rel_vel := linear_velocity - current_wind
	var local_vel := global_basis.inverse() * rel_vel
	airspeed_kmh = rel_vel.length() * 3.6
	vario_mps = linear_velocity.y

	if is_crashed:
		collective = 0.0
		torque_pct = 0.0
		vrs_intensity = 0.0
		rotor_rpm_pct = 0.0
		_pending_cable_forces.clear()
		_last_cable_tension = 0.0
		_pending_cable_down_n = 0.0
		if _rotor_wash != null:
			_rotor_wash.emitting = false
		if read_player_input and Input.is_action_just_pressed("reset_heli"):
			reset_to_pad()
		return

	if pad_parked:
		freeze = true
		_zero_flight_state(spawn_transform.origin)
		torque_pct = 12.0 * clampf(rotor_rpm_pct, 0.0, 1.0)
		if is_inside_tree():
			global_transform = spawn_transform
		_update_rotor_visuals(delta)
		_update_cockpit_controls()
		_update_lights_visuals()
		_update_rotor_wash()
		return

	if _intro_spool_active:
		collective = 0.0
		torque_pct = 12.0 * clampf(rotor_rpm_pct, 0.0, 1.0)
		vrs_intensity = 0.0
		_pending_cable_forces.clear()
		_last_cable_tension = 0.0
		_pending_cable_down_n = 0.0
		_update_rotor_visuals(delta)
		_update_cockpit_controls()
		_update_lights_visuals()
		_update_rotor_wash()
		return

	if read_player_input:
		_poll_inputs(delta)
		_eff_cyclic = cyclic_input
		_eff_yaw = yaw_input
	else:
		var alpha := Aerodynamics.compute_input_smoothing_alpha(delta, INPUT_SMOOTH_TAU_S)
		_eff_cyclic = _eff_cyclic.lerp(cyclic_input, alpha)
		_eff_yaw = lerpf(_eff_yaw, yaw_input, alpha)

	var horiz_air := Vector2(rel_vel.x, rel_vel.z).length()
	vrs_intensity = Aerodynamics.vrs_intensity(linear_velocity.y, horiz_air)

	# Burn fuel gently with collective power.
	var burn_rate := (spec.fuel_burn_kg_per_min / 60.0) * (0.35 + 0.65 * collective)
	fuel_kg = maxf(fuel_kg - burn_rate * delta, 0.0)
	_sync_active_mass()

	# Fast, responsive rotor disc tilt driven by smoothed cyclic.
	var max_tilt := 0.28
	var target_tilt := _eff_cyclic * max_tilt
	_disc_tilt = _disc_tilt.lerp(target_tilt, clampf(delta * 16.0, 0.0, 1.0))

	var disc_basis := (
		Basis(Vector3.RIGHT, -_disc_tilt.y) * Basis(Vector3.BACK, -_disc_tilt.x)
	)
	var world_thrust_dir := (global_basis * (disc_basis * Vector3.UP)).normalized()
	if sas_enabled:
		var max_world_tilt := lerpf(0.30, 0.40, clampf(horiz_air / 15.0, 0.0, 1.0))
		var world_tilt := acos(clampf(world_thrust_dir.y, -1.0, 1.0))
		if world_tilt > max_world_tilt:
			var horiz_dir := Vector3(world_thrust_dir.x, 0.0, world_thrust_dir.z)
			if horiz_dir.length_squared() > 1e-6:
				world_thrust_dir = (
					Vector3.UP * cos(max_world_tilt)
					+ horiz_dir.normalized() * sin(max_world_tilt)
				).normalized()

	# Spring-centered Auto-Hover Collective & Rapid Collective-Dump Descent.
	var vsi_err := 0.0
	var ground_settle := false
	if not _manual_collective_override:
		var target_vsi := Aerodynamics.compute_target_vsi(throttle_cmd, spec, alt_m, horiz_air, mass)
		var tilt_cos := maxf(world_thrust_dir.y, 0.25)
		var cable_down_n := (
			_pending_cable_down_n if not _pending_cable_forces.is_empty()
			else _last_cable_vertical_load_n
		)
		var hover_col := Aerodynamics.compute_hover_collective(
			spec, alt_m, mass, agl_m, horiz_air, tilt_cos, cable_down_n
		)
		vsi_err = target_vsi - linear_velocity.y
		var desired_col := clampf(hover_col + vsi_err * 0.22, 0.02, 1.0)
		var blend_rate := 16.0
		if throttle_cmd < 0.0:
			var dump_col := lerpf(hover_col, 0.0, -throttle_cmd)
			if vsi_err <= 0.0:
				desired_col = clampf(minf(dump_col, desired_col), 0.0, 1.0)
			blend_rate = 20.0
		ground_settle = (
			agl_m < 0.16 and absf(linear_velocity.y) < 1.5
			and (throttle_cmd <= -0.05 or (throttle_cmd <= 0.0 and horiz_air < 6.0))
		)
		if ground_settle:
			desired_col = 0.08
		collective = lerpf(collective, desired_col, clampf(delta * blend_rate, 0.0, 1.0))

	# Main rotor thrust vector tilted by cyclic in helicopter local frame.
	var thrust_mag := Aerodynamics.compute_thrust_n(
		spec, alt_m, collective, agl_m, horiz_air, vrs_intensity
	)
	if fuel_kg <= 0.01:
		thrust_mag *= 0.15
	torque_pct = Aerodynamics.compute_torque_pct(collective, alt_m, mass, spec)

	apply_central_force(world_thrust_dir * thrust_mag)
	var fadec_on := not _manual_collective_override and rotor_rpm_pct > 0.5 and fuel_kg > 0.01
	if fadec_on and not ground_settle:
		var envelope := (
			clampf(1.0 - maxf(mass - spec.max_takeoff_weight_kg, 0.0) / 250.0, 0.0, 1.0)
			* clampf((spec.service_ceiling_m + 400.0 - alt_m) / 900.0, 0.0, 1.0)
			* (1.0 - clampf(vrs_intensity, 0.0, 0.85))
		)
		if absf(throttle_cmd) > 0.02 or absf(vsi_err) > 0.25:
			apply_central_force(Vector3.UP * (clampf(vsi_err * 2.5, -3.2, 7.5) * mass * envelope))

	# Parasitic aerodynamic drag, rotor H-force, and cyclic translation assists.
	var rho := Aerodynamics.isa_air_density(alt_m)
	var yaw_basis := Aerodynamics.yaw_aligned_basis(global_basis)
	var yaw_vel := yaw_basis.inverse() * rel_vel
	var local_drag := Aerodynamics.compute_parasitic_drag(local_vel, rho, spec, global_basis)
	apply_central_force(global_basis * local_drag)
	var h_force := Aerodynamics.compute_rotor_h_force(yaw_vel, rho, spec)
	apply_central_force(yaw_basis * h_force)
	var assist := (
		Aerodynamics.compute_lateral_cyclic_assist_force(
			_eff_cyclic.x, horiz_air, mass, collective, rotor_rpm_pct, yaw_basis
		)
		+ Aerodynamics.compute_cyclic_propulsion_force(
			_eff_cyclic, horiz_air, mass, collective, rotor_rpm_pct, yaw_basis, spec
		)
	)
	if assist.length_squared() > 1e-4:
		apply_central_force(assist)

	# Rotational torques (cyclic, yaw, smooth weathervane, critically damped SAS, VRS buffet).
	var local_torque := _compute_rotational_torque(local_vel)
	apply_torque(global_basis * local_torque)

	# Apply any pending M2 external winch/sling forces.
	cable_tension_n = _last_cable_tension
	_last_cable_tension = 0.0
	_last_cable_vertical_load_n = _pending_cable_down_n
	_pending_cable_down_n = 0.0
	for item in _pending_cable_forces:
		var wf: Vector3 = item["force"]
		var wp: Vector3 = item["point"]
		apply_force(wf, wp - global_position)
	_pending_cable_forces.clear()

	_update_rotor_visuals(delta)
	_update_cockpit_controls()
	_update_lights_visuals()
	_update_rotor_wash()


func _compute_rotational_torque(local_vel: Vector3) -> Vector3:
	var torque := Vector3.ZERO

	# Manual yaw pedal torque (Q left -> +Y, E right -> -Y).
	torque.y += -_eff_yaw * spec.yaw_authority

	# Collective anti-torque reaction (compensated by SAS tail-rotor governor when SAS ON).
	var reaction := -collective * spec.yaw_authority * 0.42
	torque.y += reaction * (0.0 if sas_enabled else 0.72)

	# Smooth sideslip angle weathervane torque (no bang-bang saturation at low sideslip).
	var fwd_speed := maxf(-local_vel.z, 0.0)
	torque.y += Aerodynamics.compute_weathervane_torque_y(local_vel, spec)

	# Stability Augmentation System (Critically damped PD) vs Pro Mode (Rate + Guard).
	var local_ang := global_basis.inverse() * angular_velocity
	var local_up := global_basis.inverse() * Vector3.UP
	if sas_enabled:
		var target_pitch := deg_to_rad(-18.0 if _eff_cyclic.y >= 0.0 else -16.0) * _eff_cyclic.y
		var target_roll := deg_to_rad(38.0) * _eff_cyclic.x
		var yaw_basis := Aerodynamics.yaw_aligned_basis(global_basis)
		var target_basis := (
			yaw_basis
			* Basis(Vector3.RIGHT, target_pitch)
			* Basis(Vector3.BACK, -target_roll)
		)
		var err_basis := global_basis.inverse() * target_basis
		var err_q := err_basis.get_rotation_quaternion()
		if err_q.w < 0.0:
			err_q = -err_q
		var err_angle := 2.0 * acos(clampf(err_q.w, -1.0, 1.0))
		var err_axis := Vector3.ZERO
		if err_angle > 1e-5:
			err_axis = Vector3(err_q.x, err_q.y, err_q.z).normalized() * err_angle

		torque.x += err_axis.x * SAS_KP_PITCH - local_ang.x * SAS_KD_PITCH
		torque.z += err_axis.z * SAS_KP_ROLL - local_ang.z * SAS_KD_ROLL
		torque.y += -local_ang.y * SAS_KD_YAW

		# Cruise turn coordination only above 14 m/s (50 km/h) so low-speed lateral strafes stay crisp.
		if fwd_speed > Aerodynamics.TURN_COORD_MIN_FWD_MPS and absf(_eff_yaw) < 0.05:
			var bank_sin := clampf(local_up.x, -0.7, 0.7)
			torque.y += bank_sin * spec.yaw_authority * 0.35
	else:
		torque.x += -_eff_cyclic.y * spec.cyclic_authority
		torque.z += -_eff_cyclic.x * spec.roll_authority
		torque.x += -local_ang.x * (spec.sas_pitch_gain * 0.45)
		torque.y += -local_ang.y * (spec.sas_yaw_gain * 0.35)
		torque.z += -local_ang.z * (spec.sas_roll_gain * 0.45)

		# Progressive restoring protection past 55 deg tilt so it cannot get stuck inverted.
		var tilt_angle := acos(clampf(global_basis.y.y, -1.0, 1.0))
		var guard_start := deg_to_rad(55.0)
		if tilt_angle > guard_start:
			var excess := clampf((tilt_angle - guard_start) / deg_to_rad(35.0), 0.0, 2.0)
			var level_axis := Vector3.UP.cross(local_up)
			if level_axis.length_squared() < 1e-4:
				torque.z += 28000.0
			else:
				var damp_scale := clampf(excess, 0.0, 1.0)
				torque.x += level_axis.x * 36000.0 * excess - local_ang.x * 8500.0 * damp_scale
				torque.z += level_axis.z * 36000.0 * excess - local_ang.z * 8500.0 * damp_scale

	# Soft Vortex Ring State buffet torque.
	if vrs_intensity > 0.01:
		var buffet_x := sin(_sim_time * 19.0) * 1450.0 * vrs_intensity
		var buffet_z := cos(_sim_time * 23.0) * 1850.0 * vrs_intensity
		torque.x += buffet_x
		torque.z += buffet_z

	return torque


func _poll_inputs(delta: float) -> void:
	var raw_cyc_x := Input.get_axis("cyclic_left", "cyclic_right")
	var raw_cyc_y := Input.get_axis("cyclic_back", "cyclic_forward")
	if is_zero_approx(raw_cyc_x):
		raw_cyc_x = float(Input.is_key_pressed(KEY_RIGHT)) - float(Input.is_key_pressed(KEY_LEFT))
	if is_zero_approx(raw_cyc_y):
		raw_cyc_y = float(Input.is_key_pressed(KEY_UP)) - float(Input.is_key_pressed(KEY_DOWN))

	var raw_cyc := Vector2(raw_cyc_x, raw_cyc_y)
	if raw_cyc.length() > 1.0:
		raw_cyc = raw_cyc.normalized()

	var raw_yaw := ControllerSettings.get_axis_value("yaw_left", "yaw_right")
	var alpha := Aerodynamics.compute_input_smoothing_alpha(delta, INPUT_SMOOTH_TAU_S)
	cyclic_input = cyclic_input.lerp(raw_cyc, alpha)
	yaw_input = lerpf(yaw_input, raw_yaw, alpha)

	throttle_cmd = ControllerSettings.get_axis_value("collective_down", "collective_up")
	if is_zero_approx(throttle_cmd):
		var allow_std := (
			SteamControllerMapper.is_action_unmapped_or_axis("collective_up", JOY_AXIS_TRIGGER_RIGHT)
			and SteamControllerMapper.is_action_unmapped_or_axis(
				"collective_down", JOY_AXIS_TRIGGER_LEFT
			)
		)
		throttle_cmd = _poll_steam_controller_trigger_fallback(allow_std)
	_manual_collective_override = false

	if Input.is_action_just_pressed("sas_toggle"):
		toggle_sas()
	if Input.is_action_just_pressed("reset_heli"):
		reset_to_pad()
	if InputMap.has_action("heli_lights"):
		if Input.is_action_just_pressed("heli_lights"):
			toggle_searchlight()
	else:
		var l_down := Input.is_key_pressed(KEY_L)
		if l_down and not _prev_l_key:
			toggle_searchlight()
		_prev_l_key = l_down


func toggle_sas() -> void:
	sas_enabled = not sas_enabled
	sas_changed.emit(sas_enabled)
	systems_changed.emit()


func toggle_searchlight() -> void:
	searchlight_enabled = not searchlight_enabled
	_update_lights_visuals()
	searchlight_changed.emit(searchlight_enabled)
	systems_changed.emit()


func toggle_strobes() -> void:
	strobes_enabled = not strobes_enabled
	_update_lights_visuals()
	strobes_changed.emit(strobes_enabled)
	systems_changed.emit()


func toggle_nvg() -> void:
	nvg_enabled = not nvg_enabled
	nvg_changed.emit(nvg_enabled)
	systems_changed.emit()


func toggle_hoist_power() -> void:
	hoist_enabled = not hoist_enabled
	hoist_power_changed.emit(hoist_enabled)
	systems_changed.emit()


func trigger_jettison() -> void:
	jettison_triggered.emit()
	systems_changed.emit()


func set_intro_spool(active: bool, rpm_pct: float = 1.0) -> void:
	_intro_spool_active = active
	rotor_rpm_pct = clampf(rpm_pct, 0.0, 1.0)
	if active:
		collective = 0.0
		throttle_cmd = 0.0
	_update_rotor_visuals(0.0)


func set_throttle_command(cmd: float) -> void:
	throttle_cmd = clampf(cmd, -1.0, 1.0)
	_manual_collective_override = false


func set_control_inputs(cyc: Vector2, yaw: float, col: float) -> void:
	cyclic_input = Vector2(clampf(cyc.x, -1.0, 1.0), clampf(cyc.y, -1.0, 1.0))
	yaw_input = clampf(yaw, -1.0, 1.0)
	collective = clampf(col, 0.0, 1.0)
	_manual_collective_override = true


func set_wind_field(wf: WindField) -> void:
	if wf != null:
		_wind_field = wf


func set_spawn_pad(xf: Transform3D) -> void:
	spawn_transform = xf
	if pad_parked:
		if is_inside_tree():
			global_transform = spawn_transform
			reset_physics_interpolation()
		else:
			transform = spawn_transform


func set_pad_parked(parked: bool) -> void:
	if pad_parked == parked and freeze == parked:
		return
	pad_parked = parked
	freeze = parked
	if parked:
		_zero_flight_state(spawn_transform.origin)
		if is_inside_tree():
			global_transform = spawn_transform
			reset_physics_interpolation()
		else:
			transform = spawn_transform
	else:
		linear_velocity = Vector3.ZERO
		angular_velocity = Vector3.ZERO
		_prev_vel = Vector3.ZERO
		_prev_pos = global_position if is_inside_tree() else position
		_has_prev_pos = true
		g_load = 1.0
		_impact_cooldown_s = 0.0
		if not is_crashed:
			rotor_rpm_pct = 1.0


func set_cabin_payload_mass_kg(kg: float) -> void:
	cabin_payload_mass_kg = maxf(kg, 0.0)
	_sync_active_mass()


func set_rig_mass_kg(kg: float) -> void:
	rig_mass_kg = maxf(kg, 0.0)
	_sync_active_mass()


func _zero_flight_state(origin_pos: Vector3) -> void:
	cyclic_input = Vector2.ZERO
	yaw_input = 0.0
	_eff_cyclic = Vector2.ZERO
	_eff_yaw = 0.0
	_disc_tilt = Vector2.ZERO
	throttle_cmd = 0.0
	collective = 0.0
	_manual_collective_override = false
	linear_velocity = Vector3.ZERO
	angular_velocity = Vector3.ZERO
	_prev_vel = Vector3.ZERO
	_prev_pos = origin_pos
	_has_prev_pos = true
	g_load = 1.0
	vrs_intensity = 0.0
	_pending_cable_forces.clear()
	_last_cable_tension = 0.0
	_pending_cable_down_n = 0.0


func _sync_active_mass() -> void:
	if spec == null:
		return
	var active_mass := (
		spec.mass_empty_kg + 85.0 + fuel_kg + cabin_payload_mass_kg + rig_mass_kg
	)
	if absf(mass - active_mass) > 0.5:
		mass = active_mass


func reset_to_pad() -> void:
	global_transform = spawn_transform
	if is_inside_tree():
		reset_physics_interpolation()
	freeze = pad_parked
	_zero_flight_state(spawn_transform.origin)
	hull_integrity = 100.0
	is_crashed = false
	rotor_rpm_pct = 1.0
	_intro_spool_active = false
	_impact_cooldown_s = 0.0
	fuel_kg = spec.fuel_capacity_kg * 0.65
	_sync_active_mass()
	_last_cable_vertical_load_n = 0.0
	if _crash_fx != null and is_instance_valid(_crash_fx):
		if _crash_fx.get_parent() != null:
			_crash_fx.get_parent().remove_child(_crash_fx)
		_crash_fx.queue_free()
	_crash_fx = null
	_apply_crashed_hull_tint(false)
	_set_rotors_intact_visible(true)
	_update_rotor_visuals(0.0)
	_update_cockpit_controls()
	heli_reset.emit()


func trigger_crash(reason: String = "Impact crash") -> void:
	if is_crashed:
		return
	is_crashed = true
	hull_integrity = 0.0
	rotor_rpm_pct = 0.0
	collective = 0.0
	torque_pct = 0.0
	vrs_intensity = 0.0
	_intro_spool_active = false
	_set_rotors_intact_visible(false)
	_apply_crashed_hull_tint(true)
	if _rotor_wash != null:
		_rotor_wash.emitting = false

	if _crash_fx != null and is_instance_valid(_crash_fx):
		_crash_fx.queue_free()
	_crash_fx = CrashExplosionFx.new()
	add_child(_crash_fx)
	var crash_pos := global_position if is_inside_tree() else position
	_crash_fx.setup_at(crash_pos)
	heli_crashed.emit(crash_pos, reason)


## Clean external force hook for M2 Winch / Longline coupled pendulum solver.
func apply_external_cable_force(world_force: Vector3, world_point: Vector3) -> void:
	if not world_force.is_finite() or not world_point.is_finite():
		return
	_pending_cable_forces.append({"force": world_force, "point": world_point})
	_last_cable_tension += world_force.length()
	_pending_cable_down_n += maxf(-world_force.y, 0.0)


## Clean socket lookup hook for M2 SlingRig & SideHoistRig.
func get_mount_global_position(rig_type: String) -> Vector3:
	var key := rig_type.to_lower()
	if key in ["side", "hoist", "side_hoist"]:
		var side := get_node_or_null("SideHoistSocket") as Node3D
		if side != null:
			return side.global_position
	var belly := get_node_or_null("BellyHookSocket") as Node3D
	if belly != null:
		return belly.global_position
	return global_position


func set_cable_readout(length_m: float, tension_n: float) -> void:
	cable_length_m = maxf(length_m, 0.0)
	cable_tension_n = maxf(tension_n, 0.0)


func get_telemetry() -> Dictionary:
	var heading_rad := atan2(-global_basis.z.x, global_basis.z.z)
	var heading_deg := fposmod(rad_to_deg(heading_rad), 360.0)
	var pitch_rad := asin(clampf(-global_basis.z.y, -1.0, 1.0))
	var roll_rad := atan2(-global_basis.x.y, global_basis.y.y)
	var local_vel := global_basis.inverse() * (linear_velocity - current_wind)
	return {
		"airspeed_kmh": airspeed_kmh,
		"asl_m": asl_m,
		"agl_m": agl_m,
		"vario_mps": vario_mps,
		"torque_pct": torque_pct,
		"fuel_kg": fuel_kg,
		"fuel_pct": (fuel_kg / maxf(spec.fuel_capacity_kg, 1.0)) * 100.0,
		"sas_enabled": sas_enabled,
		"searchlight_enabled": searchlight_enabled,
		"strobes_enabled": strobes_enabled,
		"nvg_enabled": nvg_enabled,
		"hoist_enabled": hoist_enabled,
		"vrs_active": vrs_intensity > 0.05,
		"vrs_intensity": vrs_intensity,
		"collective": collective,
		"rotor_rpm_pct": rotor_rpm_pct,
		"cable_length_m": cable_length_m,
		"cable_tension_n": cable_tension_n,
		"heading_deg": heading_deg,
		"pitch_rad": pitch_rad,
		"roll_rad": roll_rad,
		"sideslip_mps": local_vel.x,
		"position": global_position,
		"cyclic_input": _eff_cyclic,
		"yaw_input": _eff_yaw,
		"hull_integrity": hull_integrity,
		"is_crashed": is_crashed,
		"g_load": g_load,
	}


func _poll_steam_controller_trigger_fallback(allow_std_triggers: bool = true) -> float:
	return SteamControllerMapper.poll_trigger_fallback(allow_std_triggers)


func _check_crash_and_hull_damage(delta_v: float) -> void:
	var tilt_angle := acos(clampf(global_basis.y.y, -1.0, 1.0))
	if agl_m < ROTOR_STRIKE_AGL_M and (
		tilt_angle > deg_to_rad(ROTOR_STRIKE_TILT_DEG)
		or global_basis.y.y < ROTOR_STRIKE_MIN_UP_Y
	):
		trigger_crash("Rotor strike")
		return

	var has_ground_contact := get_contact_count() > 0 or agl_m <= 0.25
	if not has_ground_contact or delta_v < GENTLE_TOUCHDOWN_MAX_MPS:
		return

	if delta_v >= CRASH_DELTA_V_MPS:
		trigger_crash("High-energy impact (%.1f m/s)" % delta_v)
		return

	if delta_v > DAMAGE_DELTA_V_MIN_MPS and _impact_cooldown_s <= 0.0:
		var dmg := (delta_v - DAMAGE_DELTA_V_MIN_MPS) * 12.5
		hull_integrity = maxf(hull_integrity - dmg, 0.0)
		_impact_cooldown_s = 0.20
		hull_damaged.emit(hull_integrity, delta_v)
		if hull_integrity <= 0.0:
			trigger_crash("Hull structural failure")


func _set_rotors_intact_visible(visible_flag: bool) -> void:
	for prefix in ["Main", "Tail"]:
		var sock := get_node_or_null("%sRotorSocket" % prefix) as Node3D
		if sock == null:
			continue
		var blades := sock.get_node_or_null("%sRotorBlades" % prefix) as Node3D
		if blades != null:
			blades.visible = visible_flag
		var disc := sock.get_node_or_null("%sRotorBlurDisc" % prefix) as Node3D
		if disc != null:
			disc.visible = visible_flag and rotor_rpm_pct > 0.2


func _apply_crashed_hull_tint(charred: bool) -> void:
	var fuse := get_node_or_null("FuselageMesh") as MeshInstance3D
	if fuse != null:
		if charred:
			var fmat := StandardMaterial3D.new()
			fmat.vertex_color_use_as_albedo = true
			fmat.vertex_color_is_srgb = true
			fmat.albedo_color = Color(0.18, 0.16, 0.15, 1.0)
			fmat.roughness = 0.94
			fmat.metallic = 0.05
			fuse.material_override = fmat
		else:
			fuse.material_override = null
	var canopy := get_node_or_null("CanopyMesh") as MeshInstance3D
	if canopy != null:
		if charred:
			var cmat := StandardMaterial3D.new()
			cmat.albedo_color = Color(0.08, 0.08, 0.09, 0.85)
			cmat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
			cmat.roughness = 0.88
			canopy.material_override = cmat
		else:
			canopy.material_override = null


func _measure_agl() -> float:
	if _ige_ray == null or not is_inside_tree():
		return 300.0
	_ige_ray.force_raycast_update()
	if _ige_ray.is_colliding():
		var hit_y := _ige_ray.get_collision_point().y
		return maxf(global_position.y - hit_y, 0.0)
	return 300.0


func _update_rotor_visuals(delta: float) -> void:
	var rpm := 0.0 if is_crashed else maxf(rotor_rpm_pct, 0.0)
	var omega := (spec.main_rotor_rpm / 60.0) * TAU * rpm
	var main_sock := get_node_or_null("MainRotorSocket") as Node3D
	if main_sock != null:
		main_sock.rotate_y(omega * delta)
		var main_blades := main_sock.get_node_or_null("MainRotorBlades") as Node3D
		if main_blades != null:
			main_blades.visible = not is_crashed
		var main_disc := main_sock.get_node_or_null("MainRotorBlurDisc") as MeshInstance3D
		if main_disc != null:
			main_disc.visible = (not is_crashed) and rpm > 0.2
			if main_disc.mesh != null and main_disc.mesh.get_surface_count() > 0:
				var mmat := main_disc.mesh.surface_get_material(0) as StandardMaterial3D
				if mmat != null:
					mmat.albedo_color.a = clampf((rpm - 0.2) / 0.8, 0.0, 1.0)
	var swash := get_node_or_null("SwashplateUpper") as Node3D
	if swash != null:
		swash.rotation = Vector3(-_disc_tilt.y * 0.45, 0.0, -_disc_tilt.x * 0.45)
	var tail_sock := get_node_or_null("TailRotorSocket") as Node3D
	if tail_sock != null:
		# Non-aliasing 22.7 rad/s (~21.7 deg/frame at 60 FPS) prevents 180 deg wagon-wheel stall.
		tail_sock.rotate_x(22.7 * rpm * delta)
		var tail_blades := tail_sock.get_node_or_null("TailRotorBlades") as MeshInstance3D
		if tail_blades != null:
			tail_blades.visible = not is_crashed
			if tail_blades.mesh != null and tail_blades.mesh.get_surface_count() > 0:
				var tmat := tail_blades.mesh.surface_get_material(0) as StandardMaterial3D
				if tmat != null:
					tmat.albedo_color.a = lerpf(1.0, 0.38, clampf(rpm, 0.0, 1.0))
		var tail_disc := tail_sock.get_node_or_null("TailRotorBlurDisc") as MeshInstance3D
		if tail_disc != null:
			tail_disc.visible = (not is_crashed) and rpm > 0.2
			if tail_disc.mesh != null and tail_disc.mesh.get_surface_count() > 0:
				var dmat := tail_disc.mesh.surface_get_material(0) as StandardMaterial3D
				if dmat != null:
					dmat.albedo_color.a = clampf((rpm - 0.2) / 0.8, 0.0, 1.0)


func _get_visual_node(vkey: String, fallback_name: String) -> Node:
	var n := _visuals.get(vkey) as Node
	return n if n != null else get_node_or_null(fallback_name)


func _update_cockpit_controls() -> void:
	var cyclic_pivot := _get_visual_node("cyclic_pivot", "CyclicStickPivot") as Node3D
	if cyclic_pivot != null:
		var tilt_deg := deg_to_rad(18.0)
		cyclic_pivot.rotation = Vector3(-_eff_cyclic.y * tilt_deg, 0.0, -_eff_cyclic.x * tilt_deg)
	var col_pivot := _get_visual_node("collective_pivot", "CollectiveLeverPivot") as Node3D
	if col_pivot != null:
		col_pivot.rotation.x = deg_to_rad(lerpf(-8.0, 22.0, collective))
	var pedal_l := _get_visual_node("pedal_left_pivot", "PedalLeftPivot") as Node3D
	if pedal_l != null:
		pedal_l.position.z = -1.58 + _eff_yaw * 0.06
	var pedal_r := _get_visual_node("pedal_right_pivot", "PedalRightPivot") as Node3D
	if pedal_r != null:
		pedal_r.position.z = -1.58 - _eff_yaw * 0.06
	var brake_pivot := _get_visual_node("rotor_brake_pivot", "RotorBrakePivot") as Node3D
	if brake_pivot != null:
		brake_pivot.rotation.x = deg_to_rad(32.0 if rotor_rpm_pct < 0.2 else 0.0)


func _update_lights_visuals() -> void:
	var spot := _get_visual_node("searchlight_spot", "SearchlightSpot") as SpotLight3D
	if spot != null:
		spot.visible = searchlight_enabled

	var search_bulb := _visuals.get("searchlight_bulb") as MeshInstance3D
	if search_bulb != null and search_bulb.material_override is StandardMaterial3D:
		var smat := search_bulb.material_override as StandardMaterial3D
		smat.emission_enabled = searchlight_enabled
		smat.emission_energy_multiplier = 4.5 if searchlight_enabled else 0.0

	var nf := night_factor
	if not _manual_night_override:
		var dnc := _find_day_night_controller()
		if dnc != null:
			nf = clampf(float(dnc.get("night_factor")), 0.0, 1.0)
	var nav_energy := lerpf(0.03, 0.18, nf)

	for pair in [["nav_port", "NavLightPort"], ["nav_starboard", "NavLightStarboard"]]:
		var nl := _get_visual_node(str(pair[0]), str(pair[1])) as OmniLight3D
		if nl != null:
			nl.visible = strobes_enabled
			nl.omni_range = 1.5
			nl.omni_attenuation = 1.8
			nl.light_energy = nav_energy
	for bulb_key in ["nav_port_bulb", "nav_starboard_bulb", "nav_tail_bulb"]:
		var nbulb := _visuals.get(bulb_key) as MeshInstance3D
		if nbulb != null and nbulb.material_override is StandardMaterial3D:
			var nbmat := nbulb.material_override as StandardMaterial3D
			nbmat.emission_enabled = strobes_enabled
			nbmat.emission_energy_multiplier = lerpf(1.6, 2.8, nf) if strobes_enabled else 0.0

	var strobe_phase := fmod(_sim_time, 1.2)
	var pulse_on := strobes_enabled and (
		strobe_phase < 0.10 or (strobe_phase > 0.22 and strobe_phase < 0.32)
	)
	for key in ["strobe_top", "strobe_belly"]:
		var st_light := _visuals.get(key) as OmniLight3D
		if st_light != null:
			st_light.visible = strobes_enabled
			st_light.light_energy = 6.0 if pulse_on else 0.0
	for key in ["strobe_top_bulb", "strobe_belly_bulb"]:
		var bulb := _visuals.get(key) as MeshInstance3D
		if bulb != null and bulb.material_override is StandardMaterial3D:
			var bmat := bulb.material_override as StandardMaterial3D
			bmat.emission_energy_multiplier = 6.0 if pulse_on else (0.35 if strobes_enabled else 0.0)


func _find_day_night_controller() -> Node:
	if _dnc_ref != null:
		var cached := _dnc_ref.get_ref() as Node
		if cached != null and is_instance_valid(cached):
			return cached
	if not is_inside_tree():
		return null
	var parent := get_parent()
	if parent != null:
		var sw: Variant = parent.get("stylized_world")
		if sw is Object and (sw as Object).get("day_night_controller") is Node:
			var dnc := (sw as Object).get("day_night_controller") as Node
			_dnc_ref = weakref(dnc)
			return dnc
		for child in parent.get_children():
			if child is DayNightController:
				_dnc_ref = weakref(child)
				return child
	return null


func _update_rotor_wash() -> void:
	if _rotor_wash == null or not is_inside_tree():
		return
	var active := agl_m < 14.0 and collective > 0.12 and _ige_ray != null and _ige_ray.is_colliding()
	_rotor_wash.emitting = active
	if active:
		var hit_pos := _ige_ray.get_collision_point()
		_rotor_wash.global_position = hit_pos + Vector3(0.0, 0.15, 0.0)


func _ensure_colliders() -> void:
	if get_node_or_null("SkidLeftCollider") != null:
		return
	_add_box_collider("SkidLeftCollider", Vector3(-0.98, 0.08, -0.35), Vector3(0.18, 0.16, 3.9))
	_add_box_collider("SkidRightCollider", Vector3(0.98, 0.08, -0.35), Vector3(0.18, 0.16, 3.9))
	_add_box_collider("CabinCollider", Vector3(0.0, 1.18, -0.45), Vector3(1.65, 1.25, 3.2))
	_add_box_collider("TailCollider", Vector3(0.0, 1.35, 3.85), Vector3(0.65, 0.65, 5.2))


func _add_box_collider(col_name: String, pos: Vector3, size: Vector3) -> void:
	var shape := CollisionShape3D.new()
	shape.name = col_name
	var box := BoxShape3D.new()
	box.size = size
	shape.shape = box
	shape.position = pos
	add_child(shape)


func _ensure_sockets() -> void:
	var sockets := {
		"MainRotorSocket": Vector3(0.0, 2.55, 0.0),
		"TailRotorSocket": Vector3(-0.22, 1.38, 6.95),
		"BellyHookSocket": Vector3(0.0, 0.42, 0.0),
		"SideHoistSocket": Vector3(1.18, 1.50, -0.35),
		"CockpitCameraSocket": spec.cockpit_seat_offset,
		"CockpitInstrumentsSocket": Vector3(0.28, 1.20, -1.56),
		"BellyMirrorSocket": Vector3(0.58, 1.68, -1.48),
	}
	for sock_name in sockets:
		if get_node_or_null(sock_name) == null:
			var n := Node3D.new()
			n.name = sock_name
			n.position = sockets[sock_name]
			add_child(n)


func _ensure_ige_ray() -> void:
	_ige_ray = get_node_or_null("IgeRayCast") as RayCast3D
	if _ige_ray != null:
		return
	_ige_ray = RayCast3D.new()
	_ige_ray.name = "IgeRayCast"
	_ige_ray.position = Vector3(0.0, 0.45, 0.0)
	_ige_ray.target_position = Vector3(0.0, -300.0, 0.0)
	_ige_ray.exclude_parent = true
	add_child(_ige_ray)


func _ensure_rotor_wash() -> void:
	_rotor_wash = get_node_or_null("RotorWashParticles") as GPUParticles3D
	if _rotor_wash != null:
		return
	_rotor_wash = GPUParticles3D.new()
	_rotor_wash.name = "RotorWashParticles"
	_rotor_wash.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
	_rotor_wash.amount = 36
	_rotor_wash.lifetime = 0.85
	_rotor_wash.emitting = false
	_rotor_wash.top_level = true
	var pmat := ParticleProcessMaterial.new()
	pmat.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_RING
	pmat.emission_ring_radius = 4.2
	pmat.emission_ring_inner_radius = 2.0
	pmat.emission_ring_height = 0.2
	pmat.emission_ring_axis = Vector3.UP
	pmat.direction = Vector3(0.0, 0.2, 0.0)
	pmat.spread = 85.0
	pmat.initial_velocity_min = 4.5
	pmat.initial_velocity_max = 8.5
	pmat.gravity = Vector3(0.0, -2.5, 0.0)
	pmat.scale_min = 0.45
	pmat.scale_max = 1.1
	pmat.color = Color(0.88, 0.90, 0.92, 0.45)
	_rotor_wash.process_material = pmat
	var puff := SphereMesh.new()
	puff.radius = 0.35
	puff.height = 0.55
	puff.radial_segments = 6
	puff.rings = 3
	var puff_mat := StandardMaterial3D.new()
	puff_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	puff_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	puff_mat.albedo_color = Color(0.88, 0.90, 0.93, 0.32)
	puff.material = puff_mat
	_rotor_wash.draw_pass_1 = puff
	add_child(_rotor_wash)
