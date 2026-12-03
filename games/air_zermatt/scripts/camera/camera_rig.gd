class_name CameraRig
extends Node3D
## 3-way helicopter camera: Elevated Diorama, Close Tail-Chase, First-Person Cockpit (SPEC §4).

signal mode_changed(new_mode: int)

enum Mode { DIORAMA = 0, TAIL_CHASE = 1, COCKPIT = 2 }

@export var target_heli: HeliBody
@export var current_mode: int = Mode.DIORAMA

var camera: Camera3D
var _orbit_yaw: float = 0.45
var _orbit_pitch: float = 0.0
var _cockpit_look_yaw: float = 0.0
var _cockpit_look_pitch: float = 0.0
var _velocity_lead: Vector3 = Vector3.ZERO
var _orbit_idle_timer: float = 0.0

# Winch framing state ready for M2.
var _winch_active: bool = false
var _winch_cable_len: float = 0.0
var _winch_load_pos: Vector3 = Vector3.ZERO
var _winch_blend: float = 0.0


func _ready() -> void:
	camera = get_node_or_null("Camera3D") as Camera3D
	if camera == null:
		camera = Camera3D.new()
		camera.name = "Camera3D"
		camera.far = 90000.0
		camera.near = 0.15
		add_child(camera)
	else:
		camera.far = maxf(camera.far, 90000.0)
	camera.current = true
	_apply_mode_fov()


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("cam_cycle"):
		cycle_mode()
		return
	if event is InputEventMouseMotion and (
		Input.mouse_mode == Input.MOUSE_MODE_CAPTURED
		or Input.is_mouse_button_pressed(MOUSE_BUTTON_RIGHT)
		or (event.button_mask & MOUSE_BUTTON_MASK_RIGHT) != 0
	):
		_apply_look_delta(event.relative * 0.0045)
	if event is InputEventJoypadButton:
		if event.pressed and event.button_index == JOY_BUTTON_RIGHT_STICK:
			recenter_look()


func _process(delta: float) -> void:
	if target_heli == null:
		return

	var rstick := Input.get_vector(
		"cam_look_left", "cam_look_right", "cam_look_up", "cam_look_down"
	)
	if rstick.length_squared() > 0.0001:
		_apply_look_delta(rstick * delta * 2.1)
	else:
		_orbit_idle_timer += delta
		if current_mode == Mode.DIORAMA and _orbit_idle_timer > 4.0:
			_orbit_pitch = lerpf(_orbit_pitch, 0.0, clampf(delta * 1.2, 0.0, 1.0))

	_winch_blend = lerpf(_winch_blend, 1.0 if _winch_active else 0.0, clampf(delta * 3.0, 0.0, 1.0))

	match current_mode:
		Mode.DIORAMA:
			_update_diorama(delta)
		Mode.TAIL_CHASE:
			_update_tail_chase(delta)
		Mode.COCKPIT:
			_update_cockpit()


func cycle_mode() -> int:
	set_mode((current_mode + 1) % 3)
	return current_mode


func set_mode(new_mode: int) -> void:
	current_mode = clampi(new_mode, 0, 2)
	_apply_mode_fov()
	mode_changed.emit(current_mode)


func recenter_look() -> void:
	_orbit_yaw = 0.45
	_orbit_pitch = 0.0
	_cockpit_look_yaw = 0.0
	_cockpit_look_pitch = 0.0


## Dynamic Winch Framing hook ready for M2 (SPEC §4).
func set_winch_focus(active: bool, cable_len: float, load_pos: Vector3) -> void:
	_winch_active = active
	_winch_cable_len = maxf(cable_len, 0.0)
	_winch_load_pos = load_pos


func set_diorama_orbit(yaw_rad: float, pitch_rad: float = 0.0) -> void:
	_orbit_yaw = yaw_rad
	_orbit_pitch = clampf(pitch_rad, -0.35, 0.45)


func _apply_look_delta(delta_vec: Vector2) -> void:
	_orbit_idle_timer = 0.0
	if current_mode == Mode.COCKPIT:
		_cockpit_look_yaw = clampf(_cockpit_look_yaw - delta_vec.x, -1.8, 1.8)
		_cockpit_look_pitch = clampf(_cockpit_look_pitch - delta_vec.y, -0.95, 0.75)
	else:
		_orbit_yaw -= delta_vec.x
		_orbit_pitch = clampf(_orbit_pitch + delta_vec.y, -0.35, 0.45)


func _apply_mode_fov() -> void:
	if camera == null:
		return
	match current_mode:
		Mode.DIORAMA:
			camera.fov = 38.0
		Mode.TAIL_CHASE:
			camera.fov = 56.0
		Mode.COCKPIT:
			camera.fov = 72.0


func _update_diorama(delta: float) -> void:
	var vel := target_heli.linear_velocity
	var horiz_vel := Vector3(vel.x, 0.0, vel.z)
	var desired_lead := horiz_vel.limit_length(24.0) * 0.35
	_velocity_lead = _velocity_lead.lerp(desired_lead, clampf(delta * 3.5, 0.0, 1.0))

	var anchor := target_heli.global_position + Vector3(0.0, 1.2, 0.0) + _velocity_lead
	var extra_dist := 0.0
	var extra_pitch := 0.0
	if _winch_blend > 0.01:
		var mid := target_heli.global_position.lerp(_winch_load_pos, 0.45 * _winch_blend)
		anchor = anchor.lerp(mid + _velocity_lead * 0.5, _winch_blend)
		extra_dist = clampf(_winch_cable_len * 0.75, 0.0, 28.0) * _winch_blend
		extra_pitch = 0.16 * _winch_blend

	var pitch_rad := deg_to_rad(32.0) + _orbit_pitch + extra_pitch
	var dist := 26.0 + extra_dist
	var offset := Vector3(
		sin(_orbit_yaw) * cos(pitch_rad),
		sin(pitch_rad),
		cos(_orbit_yaw) * cos(pitch_rad)
	) * dist

	var desired_pos := anchor + offset
	if camera.global_position.distance_to(desired_pos) > 120.0:
		camera.global_position = desired_pos
	else:
		camera.global_position = camera.global_position.lerp(desired_pos, clampf(delta * 7.5, 0.0, 1.0))
	camera.look_at(anchor, Vector3.UP)


func _update_tail_chase(delta: float) -> void:
	var heli_basis := target_heli.global_basis
	var back_dir := heli_basis.z
	var flat_back := Vector3(back_dir.x, 0.0, back_dir.z).normalized()
	if flat_back.length_squared() < 0.01:
		flat_back = Vector3.BACK
	var desired_pos := (
		target_heli.global_position
		+ flat_back * 11.5
		+ Vector3(0.0, 3.3, 0.0)
	)
	if camera.global_position.distance_to(desired_pos) > 100.0:
		camera.global_position = desired_pos
	else:
		camera.global_position = camera.global_position.lerp(desired_pos, clampf(delta * 8.5, 0.0, 1.0))
	var look_pt := target_heli.global_position + heli_basis * Vector3(0.0, 1.4, -4.0)
	var up_vec := Vector3.UP.lerp(heli_basis.y, 0.25).normalized()
	camera.look_at(look_pt, up_vec)


func _update_cockpit() -> void:
	var seat := target_heli.get_node_or_null("CockpitCameraSocket") as Node3D
	var eye_xf := seat.global_transform if seat != null else target_heli.global_transform
	camera.global_position = eye_xf.origin
	var look_basis := (
		Basis(Vector3.UP, _cockpit_look_yaw) * Basis(Vector3.RIGHT, _cockpit_look_pitch)
	)
	camera.global_basis = eye_xf.basis * look_basis
