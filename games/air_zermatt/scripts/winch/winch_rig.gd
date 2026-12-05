class_name WinchRig
extends Node3D
## Dual-mode helicopter winch rig (Belly Cargo Longline 10-40 m & Side Hoist 0-50 m).
##
## Connects CoupledPendulum and VerletCable to a helicopter RigidBody3D via its
## apply_external_cable_force() / get_mount_global_position() hooks, handles
## tap Hook/Unhook, 1.0 s hold Emergency Jettison, and motorized reel control.

signal load_hooked(load_body: CargoLoad, rig_name: String)
signal load_unhooked(load_body: CargoLoad, rig_name: String)
signal load_jettisoned(load_body: CargoLoad, rig_name: String)
signal jettison_progress(ratio: float)

enum RigType {
	BELLY_SLING,
	SIDE_HOIST,
}

const BELLY_MIN_LEN_M: float = 10.0
const BELLY_MAX_LEN_M: float = 40.0
const BELLY_DEFAULT_LEN_M: float = 18.0
const BELLY_REEL_SPEED_MPS: float = 2.5

const HOIST_MIN_LEN_M: float = 0.0
const HOIST_MAX_LEN_M: float = 50.0
const HOIST_DEFAULT_LEN_M: float = 2.0
const HOIST_REEL_SPEED_MPS: float = 3.2

const JETTISON_HOLD_S: float = 1.0
const MAX_AIRBORNE_STRETCH_M: float = 0.35
const HOIST_DOCK_MAX_LEN_M: float = 0.35
const HOIST_DOCK_STOWED_LEN_M: float = 0.20
const HOIST_DOCK_CLEARANCE_Y_M: float = -0.14

@export var rig_type: RigType = RigType.BELLY_SLING

var pendulum: CoupledPendulum = CoupledPendulum.new()
var cable: VerletCable = null
var heli_body: Node3D = null
var active_load: CargoLoad = null
var terrain_height_query: Callable = Callable()
var is_hoist_docked: bool = false

var _reel_input: float = 0.0
var _jettison_hold_s: float = 0.0
var _last_tension_n: float = 0.0
var _last_is_taut: bool = false
var _hook_pos_world: Vector3 = Vector3.ZERO
var _hook_vel_world: Vector3 = Vector3.ZERO


func _ready() -> void:
	configure_rig(rig_type)
	_ensure_cable()


func configure_rig(type: RigType) -> void:
	rig_type = type
	if rig_type == RigType.BELLY_SLING:
		pendulum.min_length_m = BELLY_MIN_LEN_M
		pendulum.max_length_m = BELLY_MAX_LEN_M
		pendulum.set_target_length(BELLY_DEFAULT_LEN_M)
		pendulum.swing_damping = 0.35
	else:
		pendulum.min_length_m = HOIST_MIN_LEN_M
		pendulum.max_length_m = HOIST_MAX_LEN_M
		pendulum.set_target_length(HOIST_DEFAULT_LEN_M)
		pendulum.swing_damping = 0.5
	_ensure_cable()


func get_rig_key() -> String:
	return "belly" if rig_type == RigType.BELLY_SLING else "side_hoist"


func get_mount_world_position() -> Vector3:
	if heli_body != null and heli_body.has_method("get_mount_global_position"):
		var pos: Variant = heli_body.get_mount_global_position(get_rig_key())
		if pos is Vector3:
			return pos
	if heli_body != null:
		var local_fallback := (
			Vector3(0.0, -1.1, 0.0)
			if rig_type == RigType.BELLY_SLING
			else Vector3(1.05, 0.35, 0.0)
		)
		return heli_body.global_position + heli_body.global_basis * local_fallback
	return global_position


func get_mount_local_offset() -> Vector3:
	if heli_body == null:
		return Vector3.ZERO
	return heli_body.global_basis.transposed() * (
		get_mount_world_position() - heli_body.global_position
	)


func set_reel_input(axis: float) -> void:
	_reel_input = clampf(axis, -1.0, 1.0)
	var speed := (
		BELLY_REEL_SPEED_MPS
		if rig_type == RigType.BELLY_SLING
		else HOIST_REEL_SPEED_MPS
	)
	pendulum.reel_rate_mps = _reel_input * speed


func set_cable_length(length_m: float) -> void:
	pendulum.set_target_length(length_m)


func get_cable_length_m() -> float:
	return pendulum.target_length_m


func get_tension_n() -> float:
	return _last_tension_n


func get_tension_ratio() -> float:
	## Normalized 0..1+ cable tension relative to 1,000 kg max reference load.
	return _last_tension_n / (1000.0 * 9.81)


func has_load() -> bool:
	return active_load != null and is_instance_valid(active_load)


func hook_load(load_body: CargoLoad, initial_length_m: float = -1.0) -> void:
	if load_body == null:
		return
	active_load = load_body
	active_load.is_attached = true
	active_load.freeze = false
	is_hoist_docked = false
	if heli_body is PhysicsBody3D:
		active_load.add_collision_exception_with(heli_body)
	if initial_length_m >= 0.0:
		pendulum.set_target_length(initial_length_m)
	else:
		var mount_pos := get_mount_world_position()
		var dist := mount_pos.distance_to(active_load.get_hook_global_position())
		pendulum.set_target_length(dist)
	pendulum.load_drag_area_m2 = active_load.drag_area_m2
	if _should_dock_hoist():
		is_hoist_docked = true
		active_load.freeze = true
		_apply_docked_load_transform()
	load_hooked.emit(active_load, get_rig_key())


func unhook_load() -> CargoLoad:
	if not has_load():
		is_hoist_docked = false
		return null
	var released := active_load
	released.is_attached = false
	released.freeze = false
	if is_hoist_docked:
		released.linear_velocity = _read_vec3_prop(heli_body, "linear_velocity", Vector3.ZERO)
		released.angular_velocity = Vector3.ZERO
	is_hoist_docked = false
	if heli_body is PhysicsBody3D:
		released.remove_collision_exception_with(heli_body)
	active_load = null
	_last_tension_n = 0.0
	_last_is_taut = false
	_jettison_hold_s = 0.0
	jettison_progress.emit(0.0)
	load_unhooked.emit(released, get_rig_key())
	return released


func jettison_load() -> CargoLoad:
	## Emergency release of an attached load mid-flight.
	if not has_load():
		is_hoist_docked = false
		return null
	var dropped := active_load
	dropped.is_attached = false
	dropped.freeze = false
	if is_hoist_docked:
		dropped.linear_velocity = _read_vec3_prop(heli_body, "linear_velocity", Vector3.ZERO)
		dropped.angular_velocity = Vector3.ZERO
	is_hoist_docked = false
	if heli_body is PhysicsBody3D:
		dropped.remove_collision_exception_with(heli_body)
	active_load = null
	_last_tension_n = 0.0
	_last_is_taut = false
	_jettison_hold_s = 0.0
	jettison_progress.emit(0.0)
	load_jettisoned.emit(dropped, get_rig_key())
	return dropped


func update_jettison_hold(dt: float, is_held: bool) -> bool:
	## Track 1.0 s continuous hold for Emergency Load Jettison.
	if not has_load():
		_jettison_hold_s = 0.0
		jettison_progress.emit(0.0)
		return false
	if is_held:
		_jettison_hold_s += maxf(dt, 0.0)
		jettison_progress.emit(clampf(_jettison_hold_s / JETTISON_HOLD_S, 0.0, 1.0))
		if _jettison_hold_s >= JETTISON_HOLD_S:
			jettison_load()
			return true
	else:
		if _jettison_hold_s > 0.0:
			_jettison_hold_s = 0.0
			jettison_progress.emit(0.0)
	return false


func get_probe_world_position() -> Vector3:
	if has_load():
		return active_load.global_position
	return _hook_pos_world


func get_probe_world_position_interpolated() -> Vector3:
	if has_load():
		if is_hoist_docked and heli_body != null:
			var hxf := (
				heli_body.get_global_transform_interpolated()
				if heli_body.is_inside_tree()
				else heli_body.global_transform
			)
			var mount_local := get_mount_local_offset()
			var dock_local := (
				mount_local
				+ Vector3(0.0, HOIST_DOCK_CLEARANCE_Y_M, 0.0)
				- active_load.get_hook_local_offset()
			)
			return hxf.origin + hxf.basis * dock_local
		if active_load.is_inside_tree():
			return active_load.get_global_transform_interpolated().origin
		return active_load.global_position
	return _hook_pos_world


func get_probe_world_velocity() -> Vector3:
	if has_load():
		if is_hoist_docked:
			return _read_vec3_prop(heli_body, "linear_velocity", Vector3.ZERO)
		return active_load.linear_velocity
	return _hook_vel_world


func step_rig(dt: float, wind_vel: Vector3 = Vector3.ZERO) -> Dictionary:
	## Run one physics tick of coupled pendulum, forces, and Verlet cable visual.
	_ensure_cable()
	if terrain_height_query.is_valid():
		cable.terrain_height_query = terrain_height_query
	var mount_world := get_mount_world_position()

	if not has_load():
		is_hoist_docked = false
		pendulum.set_target_length(pendulum.target_length_m + pendulum.reel_rate_mps * dt)
		var target_hook := mount_world + Vector3(0.0, -pendulum.target_length_m, 0.0)
		if _hook_pos_world == Vector3.ZERO:
			_hook_pos_world = target_hook
		var prev_hook := _hook_pos_world
		var heli_vel := _read_vec3_prop(heli_body, "linear_velocity", Vector3.ZERO)
		_hook_pos_world = _hook_pos_world.lerp(
			target_hook + (wind_vel - heli_vel) * 0.08,
			clampf(dt * 7.5, 0.0, 1.0)
		)
		if dt > 1e-5:
			_hook_vel_world = (_hook_pos_world - prev_hook) / dt
		_last_tension_n = 0.0
		_last_is_taut = pendulum.target_length_m > 0.25
		if pendulum.target_length_m > 0.05:
			cable.step_cable(
				dt,
				mount_world,
				_hook_pos_world,
				pendulum.target_length_m,
				_last_is_taut
			)
		else:
			cable.clear_mesh()
		return {
			"tension_n": 0.0,
			"cable_length_m": pendulum.target_length_m,
			"is_taut": false,
			"is_hoist_docked": false,
			"load_pos": _hook_pos_world,
		}

	var heli_mass := _read_float_prop(heli_body, "mass", 1600.0)
	var heli_vel := _read_vec3_prop(heli_body, "linear_velocity", Vector3.ZERO)
	var heli_ang := _read_vec3_prop(heli_body, "angular_velocity", Vector3.ZERO)
	var heli_xform := heli_body.global_transform if heli_body != null else Transform3D.IDENTITY

	if is_hoist_docked:
		pendulum.set_target_length(pendulum.target_length_m + pendulum.reel_rate_mps * dt)
		if _should_dock_hoist():
			return _step_hoist_docked(dt, mount_world, heli_xform, heli_vel)
		is_hoist_docked = false
		active_load.freeze = false
		active_load.linear_velocity = heli_vel
		active_load.angular_velocity = Vector3.ZERO
	elif _should_dock_hoist():
		return _step_hoist_docked(dt, mount_world, heli_xform, heli_vel)

	# Keep CoupledPendulum upper anchor at true SideHoistSocket mount_world (no 1.82 m
	# dual-anchor conflict), while applying heli_force via a roll-attenuated lever offset.
	var raw_local := get_mount_local_offset()
	var physics_attach_local := _get_roll_attenuated_attach_local(raw_local)
	var physics_mount_world := heli_xform.origin + heli_xform.basis * physics_attach_local

	var heli_params := {
		"pos": heli_xform.origin,
		"vel": heli_vel,
		"basis": heli_xform.basis,
		"ang_vel": heli_ang,
		"attach_local": raw_local,
		"mass_kg": heli_mass,
		"inertia_local": Vector3(3800.0, 5400.0, 4200.0),
	}
	var load_params := {
		"pos": active_load.global_position,
		"vel": active_load.linear_velocity,
		"basis": active_load.global_basis,
		"ang_vel": active_load.angular_velocity,
		"attach_local": active_load.get_hook_local_offset(),
		"mass_kg": active_load.mass,
		"inertia_local": Vector3.ONE * maxf(active_load.mass * 0.45, 40.0),
	}

	var res := pendulum.solve_for_rigid_bodies(dt, heli_params, load_params, wind_vel)
	var heli_force: Vector3 = res["heli_force_n"]
	var load_constraint_force: Vector3 = res["load_constraint_force_n"]
	var load_drag_force: Vector3 = res["load_drag_force_n"]

	_apply_heli_cable_force(heli_force, physics_mount_world)

	var load_attach := active_load.get_hook_global_position()
	active_load.apply_force(
		load_constraint_force,
		load_attach - active_load.global_position
	)
	active_load.apply_central_force(load_drag_force)

	# Prevent Jolt over-stretch during extreme maneuvers without joint chains
	var delta := load_attach - mount_world
	var dist := delta.length()
	if dist > pendulum.target_length_m + MAX_AIRBORNE_STRETCH_M and dist > 1e-4:
		var n := delta / dist
		var excess := dist - (pendulum.target_length_m + MAX_AIRBORNE_STRETCH_M)
		active_load.global_position -= n * excess * 0.65
		var rel_out := (active_load.linear_velocity - heli_vel).dot(n)
		if rel_out > 0.0:
			active_load.linear_velocity -= n * rel_out * 0.85

	if _should_dock_hoist():
		is_hoist_docked = true
		active_load.freeze = true
		active_load.linear_velocity = Vector3.ZERO
		active_load.angular_velocity = Vector3.ZERO
		_apply_docked_load_transform()

	_last_tension_n = float(res["tension_n"])
	_last_is_taut = bool(res["is_taut"])
	_hook_pos_world = active_load.get_hook_global_position()
	_hook_vel_world = heli_vel if is_hoist_docked else active_load.linear_velocity
	res["is_hoist_docked"] = is_hoist_docked

	cable.step_cable(
		dt,
		mount_world,
		_hook_pos_world,
		pendulum.target_length_m,
		_last_is_taut
	)
	return res


func _should_dock_hoist() -> bool:
	return (
		rig_type == RigType.SIDE_HOIST
		and has_load()
		and pendulum.target_length_m <= HOIST_DOCK_MAX_LEN_M
	)


func _get_roll_attenuated_attach_local(raw_local: Vector3) -> Vector3:
	if rig_type == RigType.SIDE_HOIST:
		return Vector3(
			clampf(raw_local.x, -0.18, 0.18),
			0.0,
			raw_local.z * 0.25
		)
	return raw_local


func _apply_heli_cable_force(heli_force: Vector3, physics_mount_world: Vector3) -> void:
	if heli_body != null and heli_body.has_method("apply_external_cable_force"):
		heli_body.apply_external_cable_force(heli_force, physics_mount_world)
	elif heli_body is RigidBody3D:
		(heli_body as RigidBody3D).apply_force(
			heli_force,
			physics_mount_world - heli_body.global_position
		)


func _apply_docked_load_transform() -> void:
	if not has_load():
		return
	var heli_xform := heli_body.global_transform if heli_body != null else Transform3D.IDENTITY
	var mount_world := get_mount_world_position()
	active_load.global_basis = heli_xform.basis
	active_load.global_position = (
		mount_world
		+ heli_xform.basis * (
			Vector3(0.0, HOIST_DOCK_CLEARANCE_Y_M, 0.0)
			- active_load.get_hook_local_offset()
		)
	)


func _step_hoist_docked(
	dt: float,
	mount_world: Vector3,
	heli_xform: Transform3D,
	heli_vel: Vector3
) -> Dictionary:
	is_hoist_docked = true
	active_load.freeze = true
	active_load.linear_velocity = Vector3.ZERO
	active_load.angular_velocity = Vector3.ZERO
	_apply_docked_load_transform()

	var load_weight_n := Vector3(0.0, -active_load.mass * pendulum.gravity_mps2, 0.0)
	var raw_local := get_mount_local_offset()
	var physics_attach_local := _get_roll_attenuated_attach_local(raw_local)
	var physics_mount_world := heli_xform.origin + heli_xform.basis * physics_attach_local
	_apply_heli_cable_force(load_weight_n, physics_mount_world)

	_last_tension_n = load_weight_n.length()
	_last_is_taut = true
	_hook_pos_world = active_load.get_hook_global_position()
	_hook_vel_world = heli_vel
	if dt > 0.0:
		cable.step_cable(
			dt,
			mount_world,
			_hook_pos_world,
			absf(HOIST_DOCK_CLEARANCE_Y_M),
			true
		)
	return {
		"tension_n": _last_tension_n,
		"cable_length_m": pendulum.target_length_m,
		"actual_distance_m": mount_world.distance_to(_hook_pos_world),
		"stretch_m": 0.0,
		"is_taut": true,
		"is_hoist_docked": true,
		"heli_force_n": load_weight_n,
		"load_force_n": Vector3.ZERO,
		"load_pos": active_load.global_position,
	}


func _ensure_cable() -> void:
	if cable == null:
		cable = VerletCable.new()
		cable.name = "VerletCable"
		add_child(cable)


func _read_vec3_prop(obj: Object, prop: String, fallback: Vector3) -> Vector3:
	if obj != null and prop in obj:
		var val: Variant = obj.get(prop)
		if val is Vector3:
			return val
	return fallback


func _read_float_prop(obj: Object, prop: String, fallback: float) -> float:
	if obj != null and prop in obj:
		var val: Variant = obj.get(prop)
		if val is float or val is int:
			return float(val)
	return fallback
