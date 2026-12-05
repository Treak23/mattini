class_name CameraRig
extends Node3D
## 3-way helicopter camera: Free 360 Diorama, Dynamic Tail-Chase, Seated Cockpit (v0.3.0).

signal mode_changed(new_mode: int)
signal camera_mode_changed(new_mode: int)
signal cockpit_interact_hit(hit: Dictionary)

enum Mode { DIORAMA = 0, TAIL_CHASE = 1, COCKPIT = 2 }

const DIORAMA_BASE_FOV := 72.0
const DIORAMA_DISTANCE_M := 18.5
const DIORAMA_PITCH_DEG := 22.0

const TAIL_CHASE_BASE_FOV := 78.0
const TAIL_CHASE_SPEED_BOOST_FOV := 8.0
const TAIL_CHASE_MAX_SPEED_KMH := 250.0
const TAIL_CHASE_DISTANCE_M := 9.2
const TAIL_CHASE_HEIGHT_M := 2.75

const COCKPIT_FOV := 74.0

const EXTERNAL_FOV_MIN := 55.0
const EXTERNAL_FOV_MAX := 95.0
const PHOTO_FOV_MIN := 35.0
const PHOTO_FOV_MAX := 95.0
const PHOTO_FOV_WHEEL_STEP := 3.5
const PHOTO_TRIGGER_FOV_SPEED := 38.0

const FOLLOW_SMOOTH_K := 10.5
const LEAD_SMOOTH_K := 5.0
const FOV_SMOOTH_K := 6.0
const WINCH_BLEND_K := 3.0
const DIORAMA_LOOK_SMOOTH_K := 14.0
const DIORAMA_GROUND_CLEARANCE_M := 2.2
const IDLE_PITCH_K := 1.2
const CRASH_FOCUS_DISTANCE_M := 16.0
const CRASH_ORBIT_SPEED_RAD := 0.32

@export var target_heli: HeliBody
@export var current_mode: int = Mode.DIORAMA

var camera: Camera3D
var _orbit_yaw: float = 0.45
var _orbit_pitch: float = 0.0
var _cockpit_look_yaw: float = 0.0
var _cockpit_look_pitch: float = 0.0
var _velocity_lead: Vector3 = Vector3.ZERO
var _orbit_idle_timer: float = 0.0
var _external_fov_override: float = DIORAMA_BASE_FOV
var _has_external_fov_override: bool = false

# Winch framing state ready for M2.
var _winch_active: bool = false
var _winch_cable_len: float = 0.0
var _winch_load_pos: Vector3 = Vector3.ZERO
var _winch_blend: float = 0.0
var _winch_rig: WinchRig = null
var _diorama_look_anchor: Vector3 = Vector3.ZERO
var _has_diorama_look_anchor: bool = false

# Crash orbit & intro sequence camera overrides (v0.4.0).
var _crash_focus_active: bool = false
var _crash_orbit_yaw: float = 0.45
var _intro_override_active: bool = false
var _intro_cam_xf: Transform3D = Transform3D.IDENTITY
var _intro_fov_deg: float = DIORAMA_BASE_FOV

# M5 Stage & Photo Orbit overrides.
var _stage_override_active: bool = false
var _stage_target_xf: Transform3D = Transform3D.IDENTITY
var _stage_target_fov: float = 58.0
var _stage_smooth_k: float = 4.5
var _photo_orbit_active: bool = false
var _photo_fov_deg: float = DIORAMA_BASE_FOV
var _base_process_mode: ProcessMode = Node.PROCESS_MODE_INHERIT


func _init() -> void:
	physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
	_base_process_mode = process_mode


func _ready() -> void:
	physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
	_base_process_mode = process_mode
	camera = get_node_or_null("Camera3D") as Camera3D
	if camera == null:
		camera = Camera3D.new()
		camera.name = "Camera3D"
		camera.far = 90000.0
		camera.near = 0.15
		camera.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
		add_child(camera)
	else:
		camera.far = maxf(camera.far, 90000.0)
		camera.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
	camera.current = true
	_apply_mode_fov()


func _unhandled_input(event: InputEvent) -> void:
	if _intro_override_active or _stage_override_active:
		return

	if _photo_orbit_active:
		_handle_photo_orbit_input(event)
		return

	if event.is_action_pressed("cam_cycle"):
		cycle_mode()
		return

	if current_mode == Mode.COCKPIT and _is_cockpit_interact_held():
		if event is InputEventMouseButton:
			var mb := event as InputEventMouseButton
			if mb.button_index == MOUSE_BUTTON_LEFT and mb.pressed:
				if try_cockpit_interact_at(mb.position):
					var vp := get_viewport()
					if vp != null:
						vp.set_input_as_handled()
		return

	if event is InputEventMouseMotion and (
		Input.mouse_mode == Input.MOUSE_MODE_CAPTURED
		or Input.is_mouse_button_pressed(MOUSE_BUTTON_RIGHT)
		or (event.button_mask & MOUSE_BUTTON_MASK_RIGHT) != 0
	):
		_apply_look_delta(event.relative * 0.0045)
	if InputMap.has_action("cam_recenter"):
		if event.is_action_pressed("cam_recenter") and not event.is_echo():
			recenter_look()
	elif event is InputEventJoypadButton:
		if event.pressed and event.button_index == JOY_BUTTON_RIGHT_STICK:
			recenter_look()


func _process(delta: float) -> void:
	if _intro_override_active:
		if camera != null:
			camera.global_transform = _intro_cam_xf
			camera.fov = clampf(_intro_fov_deg, 30.0, 120.0)
		return

	if _stage_override_active:
		_update_stage_override(delta)
		return

	if target_heli == null:
		return

	var heli_xf := (
		target_heli.get_global_transform_interpolated()
		if target_heli.is_inside_tree()
		else target_heli.global_transform
	)

	if _photo_orbit_active:
		_update_photo_orbit(delta, heli_xf)
		return

	if _crash_focus_active:
		_update_crash_focus(delta, heli_xf)
		return

	var rstick := Input.get_vector(
		"cam_look_left", "cam_look_right", "cam_look_up", "cam_look_down"
	)
	if rstick.length_squared() > 0.0001:
		_apply_look_delta(rstick * delta * 2.1)
	else:
		_orbit_idle_timer += delta
		if current_mode == Mode.DIORAMA and _orbit_idle_timer > 4.0:
			_orbit_pitch = lerpf(_orbit_pitch, 0.0, exp_smooth(IDLE_PITCH_K, delta))

	var winch_target_active := _winch_active
	if _winch_rig != null and is_instance_valid(_winch_rig):
		if _winch_rig.is_hoist_docked:
			winch_target_active = false
		else:
			_winch_load_pos = _winch_rig.get_probe_world_position_interpolated()
	_winch_blend = lerpf(
		_winch_blend, 1.0 if winch_target_active else 0.0, exp_smooth(WINCH_BLEND_K, delta)
	)

	match current_mode:
		Mode.DIORAMA:
			_update_diorama(delta, heli_xf)
		Mode.TAIL_CHASE:
			_update_tail_chase(delta, heli_xf)
		Mode.COCKPIT:
			_update_cockpit(heli_xf)


func cycle_mode() -> int:
	set_mode((current_mode + 1) % 3)
	return current_mode


func set_mode(new_mode: int) -> void:
	current_mode = clampi(new_mode, 0, 2)
	_apply_mode_fov()
	mode_changed.emit(current_mode)
	camera_mode_changed.emit(current_mode)


func set_external_fov(fov_deg: float) -> void:
	_external_fov_override = clampf(fov_deg, EXTERNAL_FOV_MIN, EXTERNAL_FOV_MAX)
	_has_external_fov_override = true
	if current_mode != Mode.COCKPIT:
		_apply_mode_fov()


func get_external_fov() -> float:
	if _has_external_fov_override:
		return _external_fov_override
	return TAIL_CHASE_BASE_FOV if current_mode == Mode.TAIL_CHASE else DIORAMA_BASE_FOV


func compute_tail_chase_fov(speed_kmh: float) -> float:
	var base := _external_fov_override if _has_external_fov_override else TAIL_CHASE_BASE_FOV
	var speed_t := clampf(speed_kmh / TAIL_CHASE_MAX_SPEED_KMH, 0.0, 1.0)
	return base + speed_t * TAIL_CHASE_SPEED_BOOST_FOV


func is_cockpit_interact_active() -> bool:
	return current_mode == Mode.COCKPIT and _is_cockpit_interact_held()


func raycast_cockpit_at(screen_pos: Vector2, max_dist_m: float = 3.5) -> Dictionary:
	if camera == null or not camera.is_inside_tree():
		return {}
	var world := camera.get_world_3d()
	if world == null or world.direct_space_state == null:
		return {}
	var origin := camera.project_ray_origin(screen_pos)
	var dir := camera.project_ray_normal(screen_pos)
	var query := PhysicsRayQueryParameters3D.create(origin, origin + dir * max_dist_m)
	query.collide_with_areas = true
	query.collide_with_bodies = true
	if target_heli != null and is_instance_valid(target_heli):
		query.exclude = [target_heli.get_rid()]
	return world.direct_space_state.intersect_ray(query)


func try_cockpit_interact_at(screen_pos: Vector2) -> bool:
	var hit := raycast_cockpit_at(screen_pos)
	if hit.is_empty():
		return false
	cockpit_interact_hit.emit(hit)
	var collider: Object = hit.get("collider", null)
	if collider != null:
		if collider.has_method("toggle_by_raycast"):
			collider.call("toggle_by_raycast")
		elif collider.has_method("on_cockpit_click"):
			collider.call("on_cockpit_click")
		elif collider.has_method("interact"):
			collider.call("interact")
	if target_heli != null and target_heli.has_method("handle_cockpit_raycast_hit"):
		target_heli.call("handle_cockpit_raycast_hit", hit)
	return true


func recenter_look() -> void:
	_orbit_yaw = 0.45
	_orbit_pitch = 0.0
	_cockpit_look_yaw = 0.0
	_cockpit_look_pitch = 0.0


## Dynamic Winch Framing hook ready for M2 (SPEC §4).
func set_winch_focus(
	active: bool,
	cable_len: float,
	load_pos: Vector3,
	winch_rig: WinchRig = null
) -> void:
	_winch_active = active
	_winch_cable_len = maxf(cable_len, 0.0)
	_winch_load_pos = load_pos
	_winch_rig = winch_rig


func set_diorama_orbit(yaw_rad: float, pitch_rad: float = 0.0) -> void:
	_orbit_yaw = yaw_rad
	_orbit_pitch = clampf(pitch_rad, -0.35, 0.55)


func set_crash_focus(crashed: bool) -> void:
	if crashed and not _crash_focus_active:
		_crash_orbit_yaw = _orbit_yaw
	_crash_focus_active = crashed
	if not crashed:
		_has_diorama_look_anchor = false
		_apply_mode_fov()


func is_crash_focus_active() -> bool:
	return _crash_focus_active


func set_intro_override(
	active: bool,
	cam_xf: Transform3D = Transform3D.IDENTITY,
	fov_deg: float = DIORAMA_BASE_FOV,
) -> void:
	_intro_override_active = active
	_intro_cam_xf = cam_xf
	_intro_fov_deg = clampf(fov_deg, 30.0, 120.0)
	if active and camera != null:
		camera.global_transform = _intro_cam_xf
		camera.fov = _intro_fov_deg
	elif not active:
		_has_diorama_look_anchor = false
		_apply_mode_fov()


func is_intro_override_active() -> bool:
	return _intro_override_active


func set_stage_override(
	active: bool,
	target_xf: Transform3D = Transform3D.IDENTITY,
	target_fov: float = 58.0,
	smooth_k: float = 4.5,
) -> void:
	var was_active := _stage_override_active
	_stage_override_active = active
	_stage_target_xf = target_xf
	_stage_target_fov = clampf(target_fov, 30.0, 120.0)
	_stage_smooth_k = maxf(smooth_k, 0.1)
	_sync_override_process_mode()

	if active and camera != null:
		var should_snap := (
			not was_active
			and (
				camera.global_transform.is_equal_approx(Transform3D.IDENTITY)
				or camera.global_position.is_zero_approx()
				or camera.global_position.distance_to(_stage_target_xf.origin) > 120.0
			)
		)
		if should_snap:
			camera.global_transform = _stage_target_xf
			camera.fov = _stage_target_fov
	elif not active:
		_has_diorama_look_anchor = false
		_apply_mode_fov()


func is_stage_override_active() -> bool:
	return _stage_override_active


func set_photo_orbit_mode(active: bool) -> void:
	if _photo_orbit_active == active:
		return
	_photo_orbit_active = active
	_sync_override_process_mode()
	if active:
		_photo_fov_deg = clampf(
			camera.fov if camera != null else get_external_fov(),
			PHOTO_FOV_MIN,
			PHOTO_FOV_MAX
		)
	else:
		_apply_mode_fov()


func is_photo_orbit_mode_active() -> bool:
	return _photo_orbit_active


static func exp_smooth(rate: float, delta: float) -> float:
	return 1.0 - exp(-rate * minf(maxf(delta, 0.0), 0.05))


func _is_cockpit_interact_held() -> bool:
	if InputMap.has_action("cockpit_interact") and Input.is_action_pressed("cockpit_interact"):
		return true
	return Input.is_key_pressed(KEY_ALT)


func _apply_look_delta(delta_vec: Vector2) -> void:
	_orbit_idle_timer = 0.0
	if current_mode == Mode.COCKPIT:
		_cockpit_look_yaw = clampf(_cockpit_look_yaw - delta_vec.x, -1.8, 1.8)
		_cockpit_look_pitch = clampf(_cockpit_look_pitch - delta_vec.y, -0.95, 0.75)
	else:
		_orbit_yaw -= delta_vec.x
		_orbit_pitch = clampf(_orbit_pitch + delta_vec.y, -0.35, 0.55)


func _apply_mode_fov() -> void:
	if camera == null:
		return
	match current_mode:
		Mode.DIORAMA:
			camera.fov = _external_fov_override if _has_external_fov_override else DIORAMA_BASE_FOV
		Mode.TAIL_CHASE:
			var speed_kmh := target_heli.linear_velocity.length() * 3.6 if target_heli != null else 0.0
			camera.fov = compute_tail_chase_fov(speed_kmh)
		Mode.COCKPIT:
			camera.fov = COCKPIT_FOV


func _update_crash_focus(delta: float, heli_xf: Transform3D) -> void:
	_crash_orbit_yaw += delta * CRASH_ORBIT_SPEED_RAD
	var anchor := heli_xf.origin + Vector3(0.0, 1.2, 0.0)
	var pitch_rad := deg_to_rad(18.0)
	var offset := Vector3(
		sin(_crash_orbit_yaw) * cos(pitch_rad),
		sin(pitch_rad),
		cos(_crash_orbit_yaw) * cos(pitch_rad)
	) * CRASH_FOCUS_DISTANCE_M
	var desired_pos := anchor + offset
	if camera.global_position.distance_to(desired_pos) > 120.0:
		camera.global_position = desired_pos
	else:
		camera.global_position = camera.global_position.lerp(
			desired_pos, exp_smooth(FOLLOW_SMOOTH_K, delta)
		)
	camera.look_at(anchor, Vector3.UP)
	camera.fov = lerpf(camera.fov, DIORAMA_BASE_FOV, exp_smooth(FOV_SMOOTH_K, delta))


func _update_diorama(delta: float, heli_xf: Transform3D) -> void:
	var heli_pos := heli_xf.origin
	var vel := target_heli.linear_velocity
	var horiz_vel := Vector3(vel.x, 0.0, vel.z)
	var desired_lead := horiz_vel.limit_length(24.0) * 0.35
	_velocity_lead = _velocity_lead.lerp(desired_lead, exp_smooth(LEAD_SMOOTH_K, delta))

	var desired_anchor := heli_pos + Vector3(0.0, 1.2, 0.0) + _velocity_lead
	var extra_dist := 0.0
	var extra_pitch := 0.0
	if _winch_blend > 0.01:
		var mid := heli_pos.lerp(_winch_load_pos, 0.45 * _winch_blend)
		desired_anchor = desired_anchor.lerp(mid + _velocity_lead * 0.5, _winch_blend)
		extra_dist = clampf(_winch_cable_len * 0.75, 0.0, 28.0) * _winch_blend
		extra_pitch = 0.16 * _winch_blend

	if not _has_diorama_look_anchor or _diorama_look_anchor.distance_to(desired_anchor) > 120.0:
		_diorama_look_anchor = desired_anchor
		_has_diorama_look_anchor = true
	else:
		_diorama_look_anchor = _diorama_look_anchor.lerp(
			desired_anchor, exp_smooth(DIORAMA_LOOK_SMOOTH_K, delta)
		)

	var pitch_rad := deg_to_rad(DIORAMA_PITCH_DEG) + _orbit_pitch + extra_pitch
	var dist := DIORAMA_DISTANCE_M + extra_dist
	var offset := Vector3(
		sin(_orbit_yaw) * cos(pitch_rad),
		sin(pitch_rad),
		cos(_orbit_yaw) * cos(pitch_rad)
	) * dist

	var desired_pos := _apply_diorama_terrain_clearance(
		_diorama_look_anchor + offset, _diorama_look_anchor
	)
	if camera.global_position.distance_to(desired_pos) > 120.0:
		camera.global_position = desired_pos
	else:
		var next_pos := camera.global_position.lerp(
			desired_pos, exp_smooth(FOLLOW_SMOOTH_K, delta)
		)
		camera.global_position = _apply_diorama_terrain_clearance(next_pos, _diorama_look_anchor)
	camera.look_at(_diorama_look_anchor, Vector3.UP)

	var desired_fov := _external_fov_override if _has_external_fov_override else DIORAMA_BASE_FOV
	camera.fov = lerpf(camera.fov, desired_fov, exp_smooth(FOV_SMOOTH_K, delta))


func _apply_diorama_terrain_clearance(cam_pos: Vector3, anchor: Vector3) -> Vector3:
	if camera == null or not camera.is_inside_tree():
		return cam_pos
	var world := camera.get_world_3d()
	if world == null or world.direct_space_state == null:
		return cam_pos
	var space := world.direct_space_state
	var exclude: Array[RID] = []
	if target_heli != null and is_instance_valid(target_heli):
		exclude.append(target_heli.get_rid())
	if _winch_rig != null and is_instance_valid(_winch_rig) and _winch_rig.has_load():
		exclude.append(_winch_rig.active_load.get_rid())

	var out_pos := cam_pos
	var sight_delta := out_pos - anchor
	var sight_len := sight_delta.length()
	if sight_len > 0.5:
		var los_q := PhysicsRayQueryParameters3D.create(anchor, out_pos)
		los_q.collide_with_areas = false
		los_q.collide_with_bodies = true
		los_q.exclude = exclude
		var los_hit := space.intersect_ray(los_q)
		if not los_hit.is_empty():
			var hit_pt: Vector3 = los_hit["position"]
			var hit_n: Vector3 = los_hit.get("normal", Vector3.UP)
			var safe_pt := hit_pt + hit_n * 1.2 - (sight_delta / sight_len) * 0.6
			if anchor.distance_to(safe_pt) >= 3.5:
				out_pos = safe_pt
			else:
				out_pos.y = maxf(out_pos.y, hit_pt.y + DIORAMA_GROUND_CLEARANCE_M)

	var top_y := maxf(out_pos.y, anchor.y) + 120.0
	var bot_y := out_pos.y - 250.0
	var gnd_q := PhysicsRayQueryParameters3D.create(
		Vector3(out_pos.x, top_y, out_pos.z),
		Vector3(out_pos.x, bot_y, out_pos.z)
	)
	gnd_q.collide_with_areas = false
	gnd_q.collide_with_bodies = true
	gnd_q.exclude = exclude
	var gnd_hit := space.intersect_ray(gnd_q)
	if not gnd_hit.is_empty():
		var ground_y := float((gnd_hit["position"] as Vector3).y)
		out_pos.y = maxf(out_pos.y, ground_y + DIORAMA_GROUND_CLEARANCE_M)
	return out_pos


func _update_tail_chase(delta: float, heli_xf: Transform3D) -> void:
	var heli_pos := heli_xf.origin
	var heli_basis := heli_xf.basis
	var back_dir := heli_basis.z
	var flat_back := Vector3(back_dir.x, 0.0, back_dir.z).normalized()
	if flat_back.length_squared() < 0.01:
		flat_back = Vector3.BACK
	var desired_pos := (
		heli_pos
		+ flat_back * TAIL_CHASE_DISTANCE_M
		+ Vector3(0.0, TAIL_CHASE_HEIGHT_M, 0.0)
	)
	if camera.global_position.distance_to(desired_pos) > 100.0:
		camera.global_position = desired_pos
	else:
		camera.global_position = camera.global_position.lerp(
			desired_pos, exp_smooth(FOLLOW_SMOOTH_K, delta)
		)
	var look_pt := heli_pos + heli_basis * Vector3(0.0, 1.3, -4.0)
	var up_vec := Vector3.UP.lerp(heli_basis.y, 0.25).normalized()
	camera.look_at(look_pt, up_vec)

	var speed_kmh := target_heli.linear_velocity.length() * 3.6
	var target_fov := compute_tail_chase_fov(speed_kmh)
	camera.fov = lerpf(camera.fov, target_fov, exp_smooth(LEAD_SMOOTH_K, delta))


func _update_cockpit(heli_xf: Transform3D) -> void:
	var seat := target_heli.get_node_or_null("CockpitCameraSocket") as Node3D
	var eye_xf := heli_xf
	if seat != null:
		eye_xf = (
			seat.get_global_transform_interpolated()
			if seat.is_inside_tree()
			else seat.global_transform
		)
	camera.global_position = eye_xf.origin
	var look_basis := (
		Basis(Vector3.UP, _cockpit_look_yaw) * Basis(Vector3.RIGHT, _cockpit_look_pitch)
	)
	camera.global_basis = eye_xf.basis * look_basis


func _sync_override_process_mode() -> void:
	if _stage_override_active or _photo_orbit_active:
		process_mode = Node.PROCESS_MODE_ALWAYS
	else:
		process_mode = _base_process_mode


func _update_stage_override(delta: float) -> void:
	if camera == null:
		return
	var alpha := exp_smooth(_stage_smooth_k, delta)
	camera.global_transform = camera.global_transform.interpolate_with(_stage_target_xf, alpha)
	camera.fov = lerpf(camera.fov, _stage_target_fov, alpha)


func _handle_photo_orbit_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion and (
		Input.mouse_mode == Input.MOUSE_MODE_CAPTURED
		or Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT)
		or Input.is_mouse_button_pressed(MOUSE_BUTTON_RIGHT)
		or (event.button_mask & (MOUSE_BUTTON_MASK_LEFT | MOUSE_BUTTON_MASK_RIGHT)) != 0
	):
		_orbit_yaw -= event.relative.x * 0.0045
		_orbit_pitch = clampf(_orbit_pitch + event.relative.y * 0.0045, -0.35, 0.85)
		return
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.pressed:
			if mb.button_index == MOUSE_BUTTON_WHEEL_UP:
				_photo_fov_deg = clampf(
					_photo_fov_deg - PHOTO_FOV_WHEEL_STEP, PHOTO_FOV_MIN, PHOTO_FOV_MAX
				)
				if camera != null:
					camera.fov = _photo_fov_deg
			elif mb.button_index == MOUSE_BUTTON_WHEEL_DOWN:
				_photo_fov_deg = clampf(
					_photo_fov_deg + PHOTO_FOV_WHEEL_STEP, PHOTO_FOV_MIN, PHOTO_FOV_MAX
				)
				if camera != null:
					camera.fov = _photo_fov_deg
		return
	if InputMap.has_action("cam_recenter"):
		if event.is_action_pressed("cam_recenter") and not event.is_echo():
			recenter_look()
			_photo_fov_deg = DIORAMA_BASE_FOV
	elif event is InputEventJoypadButton:
		if event.pressed and event.button_index == JOY_BUTTON_RIGHT_STICK:
			recenter_look()
			_photo_fov_deg = DIORAMA_BASE_FOV


func _update_photo_orbit(delta: float, heli_xf: Transform3D) -> void:
	if camera == null:
		return
	var rstick := Input.get_vector(
		"cam_look_left", "cam_look_right", "cam_look_up", "cam_look_down"
	)
	if rstick.length_squared() > 0.0001:
		_orbit_yaw -= rstick.x * delta * 2.1
		_orbit_pitch = clampf(_orbit_pitch + rstick.y * delta * 2.1, -0.35, 0.85)

	var trig_zoom := 0.0
	if InputMap.has_action("collective_up"):
		trig_zoom += Input.get_action_strength("collective_up")
	if InputMap.has_action("collective_down"):
		trig_zoom -= Input.get_action_strength("collective_down")
	if absf(trig_zoom) > 0.05:
		_photo_fov_deg = clampf(
			_photo_fov_deg - trig_zoom * PHOTO_TRIGGER_FOV_SPEED * delta,
			PHOTO_FOV_MIN,
			PHOTO_FOV_MAX
		)

	var anchor := heli_xf.origin + Vector3(0.0, 1.2, 0.0)
	var pitch_rad := deg_to_rad(DIORAMA_PITCH_DEG) + _orbit_pitch
	var offset := Vector3(
		sin(_orbit_yaw) * cos(pitch_rad),
		sin(pitch_rad),
		cos(_orbit_yaw) * cos(pitch_rad)
	) * DIORAMA_DISTANCE_M
	var desired_pos := anchor + offset
	if camera.global_position.distance_to(desired_pos) > 120.0:
		camera.global_position = desired_pos
	else:
		camera.global_position = camera.global_position.lerp(
			desired_pos, exp_smooth(FOLLOW_SMOOTH_K, delta)
		)
	camera.look_at(anchor, Vector3.UP)
	camera.fov = lerpf(camera.fov, _photo_fov_deg, exp_smooth(FOV_SMOOTH_K, delta))
