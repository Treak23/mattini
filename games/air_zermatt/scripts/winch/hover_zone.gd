class_name HoverZone
extends Node3D
## Ground-Crew / Medic precision hover capture zone with diegetic radio guidance.
##
## Evaluates probe position & velocity against a 2.0 m target radius, < 1.5 m/s
## swing speed threshold, and 1.5 s stabilization timer, emitting concise radio
## guidance strings relative to the helicopter's orientation.

signal radio_callout(message: String)
signal stabilization_progress(ratio: float)
signal zone_completed(zone_id: String)

const NUMBER_WORDS: PackedStringArray = [
	"zero", "one", "two", "three", "four", "five",
	"six", "seven", "eight", "nine", "ten"
]

@export var zone_id: String = "hover_zone"
@export var target_radius_m: float = 2.0
@export var max_swing_speed_mps: float = 1.5
@export var stabilization_duration_s: float = 1.5
@export var min_vertical_offset_m: float = -1.5
@export var max_vertical_offset_m: float = 3.0
@export var callout_range_m: float = 50.0
@export var callout_interval_s: float = 1.4
@export var completion_callout: String = "Hooked!"

var active: bool = true
var completed: bool = false
var stabilization_timer_s: float = 0.0
var last_callout: String = ""
var in_zone: bool = false
var swing_speed_mps: float = 0.0
var horizontal_dist_m: float = 0.0

var _callout_cooldown_s: float = 0.0
var _was_holding_steady: bool = false
var _was_too_fast: bool = false


func reset() -> void:
	completed = false
	stabilization_timer_s = 0.0
	last_callout = ""
	in_zone = false
	swing_speed_mps = 0.0
	horizontal_dist_m = 0.0
	_callout_cooldown_s = 0.0
	_was_holding_steady = false
	_was_too_fast = false
	stabilization_progress.emit(0.0)


func set_active(is_active: bool) -> void:
	active = is_active
	if not active:
		stabilization_timer_s = 0.0
		_was_holding_steady = false
		_was_too_fast = false
		stabilization_progress.emit(0.0)


func update_probe(
	dt: float,
	probe_world_pos: Vector3,
	probe_world_vel: Vector3,
	heli_basis: Basis = Basis.IDENTITY
) -> Dictionary:
	## Evaluate probe proximity & swing velocity and update stabilization timer.
	if not active or completed or dt <= 0.0:
		return _build_state()

	_callout_cooldown_s = maxf(_callout_cooldown_s - dt, 0.0)
	var target_pos := global_position
	var to_target := target_pos - probe_world_pos
	var horiz_vec := Vector3(to_target.x, 0.0, to_target.z)
	horizontal_dist_m = horiz_vec.length()
	var vert_delta := to_target.y
	swing_speed_mps = Vector3(probe_world_vel.x, 0.0, probe_world_vel.z).length()
	var total_speed := probe_world_vel.length()
	var effective_speed := maxf(swing_speed_mps, total_speed * 0.65)

	var vert_ok := vert_delta >= min_vertical_offset_m and vert_delta <= max_vertical_offset_m
	in_zone = horizontal_dist_m <= target_radius_m and vert_ok

	if in_zone:
		if effective_speed < max_swing_speed_mps:
			_was_too_fast = false
			if not _was_holding_steady:
				_was_holding_steady = true
				_emit_callout("Hold steady...")
			stabilization_timer_s = minf(
				stabilization_timer_s + dt,
				stabilization_duration_s
			)
			stabilization_progress.emit(
				clampf(stabilization_timer_s / maxf(stabilization_duration_s, 0.01), 0.0, 1.0)
			)
			if stabilization_timer_s >= stabilization_duration_s:
				completed = true
				_emit_callout(completion_callout)
				zone_completed.emit(zone_id)
		else:
			_was_holding_steady = false
			stabilization_timer_s = maxf(stabilization_timer_s - dt * 1.5, 0.0)
			stabilization_progress.emit(
				clampf(stabilization_timer_s / maxf(stabilization_duration_s, 0.01), 0.0, 1.0)
			)
			if not _was_too_fast or _callout_cooldown_s <= 0.0:
				_was_too_fast = true
				_emit_callout("Steady the swing, too fast.")
	else:
		_was_holding_steady = false
		_was_too_fast = false
		if stabilization_timer_s > 0.0:
			stabilization_timer_s = maxf(stabilization_timer_s - dt * 2.0, 0.0)
			stabilization_progress.emit(
				clampf(stabilization_timer_s / maxf(stabilization_duration_s, 0.01), 0.0, 1.0)
			)
		var dist_3d := to_target.length()
		if dist_3d <= callout_range_m and _callout_cooldown_s <= 0.0:
			var guidance := format_guidance_callout(to_target, heli_basis)
			if not guidance.is_empty():
				_emit_callout(guidance)

	return _build_state()


func format_guidance_callout(to_target: Vector3, heli_basis: Basis) -> String:
	## Build concise meter-based radio callout relative to helicopter heading.
	var right_axis := heli_basis.x
	right_axis.y = 0.0
	right_axis = right_axis.normalized() if right_axis.length_squared() > 1e-6 else Vector3.RIGHT

	var fwd_axis := -heli_basis.z
	fwd_axis.y = 0.0
	fwd_axis = fwd_axis.normalized() if fwd_axis.length_squared() > 1e-6 else Vector3.FORWARD

	var right_m := int(round(to_target.dot(right_axis)))
	var fwd_m := int(round(to_target.dot(fwd_axis)))
	var up_m := int(round(to_target.y))

	var parts: PackedStringArray = []
	if abs(right_m) >= 1:
		var dir_lr := "right" if right_m > 0 else "left"
		parts.append("%s %s" % [_num_word(abs(right_m)), dir_lr])
	if abs(fwd_m) >= 1 and parts.size() < 2:
		var dir_fb := "forward" if fwd_m > 0 else "back"
		parts.append("%s %s" % [_num_word(abs(fwd_m)), dir_fb])
	if abs(up_m) >= 1:
		var dir_ud := "up" if up_m > 0 else "down"
		parts.append("%s %s" % [dir_ud, _num_word(abs(up_m))])

	if parts.is_empty():
		return "Center up, hold steady..."

	var joined := ", ".join(parts)
	return joined[0].to_upper() + joined.substr(1) + "."


func _num_word(val: int) -> String:
	if val >= 0 and val < NUMBER_WORDS.size():
		return NUMBER_WORDS[val]
	return str(val)


func _emit_callout(msg: String) -> void:
	last_callout = msg
	_callout_cooldown_s = callout_interval_s
	radio_callout.emit(msg)


func _build_state() -> Dictionary:
	return {
		"zone_id": zone_id,
		"active": active,
		"completed": completed,
		"in_zone": in_zone,
		"horizontal_dist_m": horizontal_dist_m,
		"swing_speed_mps": swing_speed_mps,
		"progress": clampf(
			stabilization_timer_s / maxf(stabilization_duration_s, 0.01),
			0.0,
			1.0
		),
		"last_callout": last_callout,
	}
