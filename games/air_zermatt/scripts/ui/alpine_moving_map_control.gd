class_name AlpineMovingMapControl
extends Control
## Shared vector moving-map control for Cockpit GTN 750Xi and Kneeboard Nav & Controls tab.

signal map_pin_requested(world_pos: Vector3, label: String)
signal map_state_changed

const RANGE_STEPS_M: Array[float] = [500.0, 1000.0, 2000.0, 4000.0, 8000.0, 16000.0]
const SOFTKEY_DEFS := [
	{"id": "rng_minus", "label": "RNG -"},
	{"id": "rng_plus", "label": "RNG +"},
	{"id": "recenter", "label": "CTR"},
	{"id": "orient", "label": "HDG/N-UP"},
]
const DEFAULT_MATTERTAL_RIVER: Array = [
	[10.0, 1716.0, 1207.0],
	[222.0, 1662.0, 778.0],
	[362.0, 1619.0, 291.0],
	[544.0, 1611.0, -91.0],
	[907.0, 1606.0, -482.0],
	[1424.0, 1585.0, -1511.0],
	[1630.0, 1578.0, -1849.0],
	[2059.0, 1530.0, -2603.0],
	[2611.0, 1464.0, -3827.0],
	[2954.0, 1445.0, -4756.0],
	[2948.0, 1432.0, -6111.0],
	[3280.0, 1420.0, -8300.0],
]

var range_index: int = 2
var pan_offset_m: Vector2 = Vector2.ZERO
var north_up: bool = false
var interactive: bool = true
var header_title: String = "ALPINE MOVING MAP"

var telemetry: Dictionary = {}
var heli_velocity: Vector3 = Vector3.ZERO
var landmarks: Array = []
var rail_polylines: Array = []
var river_polylines: Array = []
var piste_polylines: Array = []
var winter_active: bool = false
var active_target_pos: Vector3 = Vector3.ZERO
var active_target_name: String = ""
var has_active_target: bool = false
var local_time_hours: float = 9.5
var selected_landmark_idx: int = -1

var _map_clip_control: Control = null
var _softkey_rects: Dictionary = {}
var _dragging: bool = false
var _drag_moved: bool = false


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP if interactive else Control.MOUSE_FILTER_IGNORE
	focus_mode = Control.FOCUS_ALL if interactive else Control.FOCUS_NONE
	_ensure_clip_layer()
	queue_redraw()


func _notification(what: int) -> void:
	if what == NOTIFICATION_RESIZED:
		_sync_clip_layer_rect()
		queue_redraw()


func get_range_m() -> float:
	return RANGE_STEPS_M[clampi(range_index, 0, RANGE_STEPS_M.size() - 1)]


func set_range_index(idx: int) -> void:
	var clamped := clampi(idx, 0, RANGE_STEPS_M.size() - 1)
	if clamped == range_index:
		return
	range_index = clamped
	map_state_changed.emit()
	_redraw_all()


func zoom_in() -> bool:
	if range_index <= 0:
		return false
	set_range_index(range_index - 1)
	return true


func zoom_out() -> bool:
	if range_index >= RANGE_STEPS_M.size() - 1:
		return false
	set_range_index(range_index + 1)
	return true


func cycle_range() -> float:
	set_range_index((range_index + 1) % RANGE_STEPS_M.size())
	return get_range_m()


func set_north_up(enabled: bool) -> void:
	if north_up == enabled:
		return
	north_up = enabled
	map_state_changed.emit()
	_redraw_all()


func toggle_orientation() -> bool:
	set_north_up(not north_up)
	return north_up


func recenter_pan() -> void:
	if pan_offset_m.is_zero_approx():
		return
	pan_offset_m = Vector2.ZERO
	map_state_changed.emit()
	_redraw_all()


func pan_by_world_delta(delta_xz_m: Vector2) -> void:
	pan_offset_m += delta_xz_m
	map_state_changed.emit()
	_redraw_all()


func pan_by_screen_delta(screen_delta_px: Vector2) -> void:
	var map_rect := get_map_rect()
	var scale_px := _compute_scale_px_per_m(map_rect)
	if scale_px <= 1e-6:
		return
	var rel_m := screen_delta_px / scale_px
	var rot_rad := _get_map_rotation_rad()
	var c := cos(rot_rad)
	var s := sin(rot_rad)
	pan_offset_m += Vector2(rel_m.x * c - rel_m.y * s, rel_m.x * s + rel_m.y * c)
	map_state_changed.emit()
	_redraw_all()


func cycle_selected_landmark(step: int = 1) -> Dictionary:
	if landmarks.is_empty():
		selected_landmark_idx = -1
		return {}
	selected_landmark_idx = wrapi(selected_landmark_idx + step, 0, landmarks.size())
	_redraw_all()
	var lm: Variant = landmarks[selected_landmark_idx]
	return lm as Dictionary if lm is Dictionary else {}


func pin_selected_landmark() -> bool:
	if selected_landmark_idx < 0 or selected_landmark_idx >= landmarks.size():
		if landmarks.is_empty():
			return false
		selected_landmark_idx = 0
	var lm: Variant = landmarks[selected_landmark_idx]
	if not (lm is Dictionary):
		return false
	var d := lm as Dictionary
	var pos_v: Variant = d.get("pos", d.get("local", Vector3.ZERO))
	if not (pos_v is Vector3):
		return false
	var lpos := pos_v as Vector3
	var lname := str(d.get("name", "Waypoint"))
	map_pin_requested.emit(lpos, lname)
	return true


func get_map_rect() -> Rect2:
	var top_h := 32.0
	var bottom_h := 70.0
	return Rect2(
		10.0,
		top_h + 4.0,
		maxf(size.x - 20.0, 60.0),
		maxf(size.y - top_h - bottom_h - 8.0, 60.0),
	)


func get_softkey_rect(softkey_id: String) -> Rect2:
	_update_softkey_rects()
	return _softkey_rects.get(softkey_id, Rect2()) as Rect2


func handle_tap_at_local_pos(local_pos: Vector2) -> String:
	_update_softkey_rects()
	for sk_id in _softkey_rects.keys():
		var rect: Rect2 = _softkey_rects[sk_id]
		if rect.has_point(local_pos):
			_trigger_softkey(str(sk_id))
			return str(sk_id)

	var map_rect := get_map_rect()
	if map_rect.has_point(local_pos):
		var hit_lm := _find_landmark_near_local_pos(local_pos, map_rect, 22.0)
		if not hit_lm.is_empty():
			var lpos: Vector3 = hit_lm["pos"]
			var lname := str(hit_lm["name"])
			selected_landmark_idx = int(hit_lm["index"])
			map_pin_requested.emit(lpos, lname)
			_redraw_all()
			return "landmark:%s" % lname
	return ""


func _gui_input(event: InputEvent) -> void:
	if not interactive or not is_visible_in_tree():
		return
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_WHEEL_UP and mb.pressed:
			zoom_in()
			accept_event()
		elif mb.button_index == MOUSE_BUTTON_WHEEL_DOWN and mb.pressed:
			zoom_out()
			accept_event()
		elif mb.button_index == MOUSE_BUTTON_LEFT:
			if mb.pressed:
				grab_focus()
				_dragging = true
				_drag_moved = false
				accept_event()
			else:
				var was_drag := _drag_moved
				_dragging = false
				_drag_moved = false
				if not was_drag:
					handle_tap_at_local_pos(mb.position)
				accept_event()
	elif event is InputEventMouseMotion and _dragging:
		var mm := event as InputEventMouseMotion
		if mm.relative.length() > 0.5:
			_drag_moved = true
			pan_by_screen_delta(-mm.relative)
			accept_event()
	elif event is InputEventKey and event.pressed and not event.is_echo():
		var ke := event as InputEventKey
		if ke.keycode == KEY_BRACKETLEFT or ke.keycode == KEY_MINUS:
			zoom_out()
			accept_event()
		elif ke.keycode == KEY_BRACKETRIGHT or ke.keycode == KEY_EQUAL:
			zoom_in()
			accept_event()
		elif ke.keycode == KEY_N:
			toggle_orientation()
			accept_event()
		elif ke.keycode == KEY_HOME:
			recenter_pan()
			accept_event()
		elif ke.keycode == KEY_TAB and has_focus():
			cycle_selected_landmark(1)
			accept_event()
	elif event.is_action_pressed("ui_accept") and has_focus():
		pin_selected_landmark()
		accept_event()


func step_gamepad_pan(delta: float) -> void:
	if not interactive or not is_visible_in_tree() or not has_focus():
		return
	var joy_vec := Vector2.ZERO
	if Input.is_action_pressed("ui_left"):
		joy_vec.x -= 1.0
	if Input.is_action_pressed("ui_right"):
		joy_vec.x += 1.0
	if Input.is_action_pressed("ui_up"):
		joy_vec.y -= 1.0
	if Input.is_action_pressed("ui_down"):
		joy_vec.y += 1.0
	if joy_vec.length_squared() > 0.01:
		pan_by_screen_delta(joy_vec.normalized() * 140.0 * maxf(delta, 0.016))


func _process(delta: float) -> void:
	if interactive and is_visible_in_tree() and has_focus():
		step_gamepad_pan(delta)


func _redraw_all() -> void:
	queue_redraw()
	if _map_clip_control != null:
		_map_clip_control.queue_redraw()


func _ensure_clip_layer() -> void:
	if _map_clip_control != null and is_instance_valid(_map_clip_control):
		return
	_map_clip_control = _ClippedMapCanvas.new()
	_map_clip_control.name = "ClippedMapCanvas"
	_map_clip_control.owner_map = self
	_map_clip_control.clip_contents = true
	_map_clip_control.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_map_clip_control)
	_sync_clip_layer_rect()


func _sync_clip_layer_rect() -> void:
	if _map_clip_control == null:
		return
	var r := get_map_rect()
	_map_clip_control.position = r.position
	_map_clip_control.size = r.size


func _trigger_softkey(softkey_id: String) -> void:
	match softkey_id:
		"rng_minus":
			zoom_in()
		"rng_plus":
			zoom_out()
		"recenter":
			recenter_pan()
		"orient":
			toggle_orientation()


func _update_softkey_rects() -> void:
	_softkey_rects.clear()
	var y := size.y - 64.0
	var h := 26.0
	var x0 := 10.0
	var w_total := maxf(size.x - 20.0, 120.0)
	var gap := 6.0
	var btn_w := (w_total - gap * float(SOFTKEY_DEFS.size() - 1)) / float(SOFTKEY_DEFS.size())
	for idx in SOFTKEY_DEFS.size():
		var sk_id := str(SOFTKEY_DEFS[idx]["id"])
		var bx := x0 + float(idx) * (btn_w + gap)
		_softkey_rects[sk_id] = Rect2(bx, y, btn_w, h)


func _get_heli_pos() -> Vector3:
	var pos_v: Variant = telemetry.get("position", Vector3.ZERO)
	return pos_v as Vector3 if pos_v is Vector3 else Vector3.ZERO


func _get_heading_deg() -> float:
	return fposmod(float(telemetry.get("heading_deg", 0.0)), 360.0)


func _get_map_rotation_rad() -> float:
	return 0.0 if north_up else deg_to_rad(_get_heading_deg())


func _compute_scale_px_per_m(map_rect: Rect2) -> float:
	var radius_px := 0.45 * minf(map_rect.size.x, map_rect.size.y)
	return radius_px / maxf(get_range_m(), 100.0)


func _world_xz_to_map_local(world_xz: Vector2, map_rect: Rect2) -> Vector2:
	var heli_pos := _get_heli_pos()
	var center_world := Vector2(heli_pos.x, heli_pos.z) + pan_offset_m
	var delta_xz := world_xz - center_world
	var rot_rad := _get_map_rotation_rad()
	var c := cos(rot_rad)
	var s := sin(rot_rad)
	var mapped := Vector2(
		delta_xz.x * c + delta_xz.y * s,
		-delta_xz.x * s + delta_xz.y * c,
	)
	var local_center := map_rect.size * 0.5
	return local_center + mapped * _compute_scale_px_per_m(map_rect)


func _find_landmark_near_local_pos(
	control_pos: Vector2,
	map_rect: Rect2,
	max_dist_px: float,
) -> Dictionary:
	var local_in_map := control_pos - map_rect.position
	var best_idx := -1
	var best_dist := max_dist_px
	var best_pos := Vector3.ZERO
	var best_name := ""
	for idx in landmarks.size():
		var lm: Variant = landmarks[idx]
		if not (lm is Dictionary):
			continue
		var d := lm as Dictionary
		var pos_v: Variant = d.get("pos", d.get("world_pos", d.get("local", Vector3.ZERO)))
		if not (pos_v is Vector3):
			continue
		var lpos := pos_v as Vector3
		var pt := _world_xz_to_map_local(Vector2(lpos.x, lpos.z), map_rect)
		var dist := pt.distance_to(local_in_map)
		if dist <= best_dist:
			best_dist = dist
			best_idx = idx
			best_pos = lpos
			best_name = str(d.get("name", "Waypoint"))
	if best_idx < 0:
		return {}
	return {"index": best_idx, "pos": best_pos, "name": best_name}


func _draw() -> void:
	_ensure_clip_layer()
	_sync_clip_layer_rect()
	_update_softkey_rects()
	draw_rect(Rect2(Vector2.ZERO, size), Color(0.04, 0.06, 0.08))

	var font := ThemeDB.fallback_font
	var hdg_deg := _get_heading_deg()
	var range_m := get_range_m()
	var range_lbl := (
		"%.1f km" % (range_m / 1000.0) if range_m < 1000.0
		else "%d km" % roundi(range_m / 1000.0)
	)

	# Header bar with title, top HDG lubber readout, and LT clock.
	draw_rect(Rect2(0, 0, size.x, 32), Color(0.08, 0.11, 0.15))
	draw_string(
		font, Vector2(10, 22), header_title,
		HORIZONTAL_ALIGNMENT_LEFT, 190, 14, Color(0.84, 0.92, 1.0)
	)

	var hdg_box := Rect2(size.x * 0.5 - 48.0, 4.0, 96.0, 24.0)
	draw_rect(hdg_box, Color(0.04, 0.06, 0.08))
	draw_rect(hdg_box, Color(0.95, 0.80, 0.22), false, 1.5)
	draw_string(
		font, Vector2(hdg_box.position.x + 4.0, 21.0),
		"HDG %03d°" % (posmod(roundi(hdg_deg), 360)),
		HORIZONTAL_ALIGNMENT_CENTER, hdg_box.size.x - 8.0, 13, Color.WHITE
	)

	var hr := int(floor(local_time_hours)) % 24
	var mn := int(floor((local_time_hours - floor(local_time_hours)) * 60.0)) % 60
	draw_string(
		font, Vector2(size.x - 116.0, 22), "%02d:%02d LT" % [hr, mn],
		HORIZONTAL_ALIGNMENT_RIGHT, 106, 13, Color(0.95, 0.86, 0.45)
	)

	var map_rect := get_map_rect()
	draw_rect(map_rect, Color(0.24, 0.30, 0.38), false, 1.5)

	# Bezel softkeys row.
	for sk in SOFTKEY_DEFS:
		var sk_id := str(sk["id"])
		var sk_rect: Rect2 = _softkey_rects.get(sk_id, Rect2())
		var active := (
			(sk_id == "orient" and north_up)
			or (sk_id == "recenter" and not pan_offset_m.is_zero_approx())
		)
		var bg := Color(0.16, 0.24, 0.30) if active else Color(0.09, 0.12, 0.16)
		var bd := Color(0.36, 0.88, 0.95) if active else Color(0.28, 0.36, 0.44)
		draw_rect(sk_rect, bg)
		draw_rect(sk_rect, bd, false, 1.2)
		var sk_txt := str(sk["label"])
		if sk_id == "orient":
			sk_txt = "N-UP" if north_up else "HDG/N-UP"
		draw_string(
			font, Vector2(sk_rect.position.x + 2.0, sk_rect.position.y + 18.0),
			sk_txt, HORIZONTAL_ALIGNMENT_CENTER, sk_rect.size.x - 4.0, 11,
			Color(0.90, 0.96, 1.0)
		)

	# Bottom DTO / status strip.
	var strip_rect := Rect2(10.0, size.y - 34.0, maxf(size.x - 20.0, 60.0), 26.0)
	draw_rect(strip_rect, Color(0.08, 0.11, 0.15))
	var orient_txt := "NORTH-UP" if north_up else "HDG-UP"
	var pan_txt := " · PAN" if not pan_offset_m.is_zero_approx() else ""
	var status_txt := "NO ACTIVE DTO  ·  RNG %s  ·  %s%s" % [range_lbl, orient_txt, pan_txt]
	var status_col := Color(0.72, 0.84, 0.92)
	if has_active_target:
		var heli_pos := _get_heli_pos()
		var d_xz := Vector2(active_target_pos.x - heli_pos.x, active_target_pos.z - heli_pos.z)
		var dist_m := d_xz.length()
		var brg_deg := posmod(roundi(rad_to_deg(atan2(d_xz.x, -d_xz.y))), 360)
		var dist_s := (
			"%.1f km" % (dist_m / 1000.0) if dist_m >= 1000.0 else "%d m" % roundi(dist_m)
		)
		status_txt = "DTO ► %s · %s · %03d° · %s" % [
			active_target_name.left(14), dist_s, brg_deg, range_lbl
		]
		status_col = Color(0.96, 0.56, 0.98)
	draw_string(
		font, Vector2(18.0, size.y - 16.0), status_txt,
		HORIZONTAL_ALIGNMENT_LEFT, maxf(size.x - 36.0, 40.0), 12, status_col
	)


func _draw_clipped_map(canvas: Control) -> void:
	var map_rect := Rect2(Vector2.ZERO, canvas.size)
	canvas.draw_rect(map_rect, Color(0.05, 0.09, 0.08))

	var font := ThemeDB.fallback_font
	var center := map_rect.size * 0.5
	var radius_px := 0.45 * minf(map_rect.size.x, map_rect.size.y)
	var scale_px := _compute_scale_px_per_m(map_rect)
	var outer_m := get_range_m()
	var rot_rad := _get_map_rotation_rad()
	var hdg_deg := _get_heading_deg()

	# Range rings (inner half-range & outer range).
	for frac: float in [0.5, 1.0]:
		var ring_r: float = radius_px * frac
		canvas.draw_arc(
			center, ring_r, 0.0, TAU, 48, Color(0.18, 0.30, 0.28, 0.72), 1.2
		)
		var ring_km: float = (outer_m * frac) / 1000.0
		var km_str := (
			"%d km" % roundi(ring_km) if fmod(ring_km, 1.0) < 0.05 else "%.1f km" % ring_km
		)
		var r_txt := km_str if ring_km >= 1.0 else "%d m" % roundi(outer_m * frac)
		canvas.draw_string(
			font, center + Vector2(4.0, -ring_r + 12.0), r_txt,
			HORIZONTAL_ALIGNMENT_LEFT, 60, 10, Color(0.42, 0.68, 0.64)
		)

	# Valley river polylines.
	_draw_polylines(canvas, river_polylines, map_rect, Color(0.24, 0.62, 0.92, 0.85), 2.4)

	# Valley rail polylines.
	_draw_polylines(canvas, rail_polylines, map_rect, Color(0.76, 0.78, 0.82, 0.80), 1.6)

	# Winter ski pistes (visible only when winter is active).
	if winter_active:
		_draw_piste_polylines(canvas, map_rect)

	# Rotating 360-degree compass rose.
	_draw_compass_rose(canvas, center, radius_px, rot_rad, font)

	# Landmarks with zoom-based decluttering and overlap culling.
	_draw_landmarks(canvas, map_rect, outer_m, font)

	var heli_pos := _get_heli_pos()
	var ownship_px := _world_xz_to_map_local(Vector2(heli_pos.x, heli_pos.z), map_rect)

	# Magenta DTO course line STRICTLY when has_active_target == true.
	if has_active_target:
		var trg_px := _world_xz_to_map_local(
			Vector2(active_target_pos.x, active_target_pos.z), map_rect
		)
		canvas.draw_line(ownship_px, trg_px, Color(0.96, 0.30, 0.90, 0.92), 2.4)
		canvas.draw_circle(trg_px, 6.0, Color(0.98, 0.36, 0.92))
		canvas.draw_circle(trg_px, 9.0, Color(0.98, 0.72, 0.98), false, 1.5)
		if not active_target_name.is_empty():
			canvas.draw_string(
				font, trg_px + Vector2(8.0, -4.0), "DTO ► " + active_target_name.left(12),
				HORIZONTAL_ALIGNMENT_LEFT, 130, 11, Color(0.98, 0.62, 0.96)
			)

	# Cyan ground-track velocity vector.
	_draw_velocity_vector(canvas, ownship_px, rot_rad, scale_px)

	# Crisp directional helicopter silhouette.
	var ownship_rot := deg_to_rad(hdg_deg) if north_up else 0.0
	_draw_helicopter_silhouette(canvas, ownship_px, ownship_rot)


func _draw_polylines(
	canvas: Control,
	lines: Array,
	map_rect: Rect2,
	col: Color,
	width: float,
) -> void:
	for poly_v in lines:
		var pts_in: Array = []
		if poly_v is Dictionary:
			pts_in = (poly_v as Dictionary).get("points", []) as Array
		elif poly_v is Array:
			pts_in = poly_v as Array
		if pts_in.size() < 2:
			continue
		var screen_pts := PackedVector2Array()
		var any_in := false
		var pad_rect := map_rect.grow(40.0)
		for pt_v in pts_in:
			var xz := _extract_xz(pt_v)
			if not is_finite(xz.x):
				continue
			var sp := _world_xz_to_map_local(xz, map_rect)
			if pad_rect.has_point(sp):
				any_in = true
			screen_pts.append(sp)
		if any_in and screen_pts.size() >= 2:
			canvas.draw_polyline(screen_pts, col, width, true)


func _draw_piste_polylines(canvas: Control, map_rect: Rect2) -> void:
	const DIFF_COLORS := [
		Color(0.24, 0.56, 0.96, 0.85),
		Color(0.92, 0.24, 0.24, 0.85),
		Color(0.18, 0.20, 0.24, 0.90),
		Color(0.95, 0.80, 0.20, 0.85),
	]
	var pad_rect := map_rect.grow(40.0)
	for piste_v in piste_polylines:
		if not (piste_v is Dictionary):
			continue
		var pd := piste_v as Dictionary
		var pts_in: Variant = pd.get("points", [])
		if not (pts_in is Array) or (pts_in as Array).size() < 2:
			continue
		var diff := clampi(int(pd.get("difficulty", 0)), 0, 3)
		var screen_pts := PackedVector2Array()
		var any_in := false
		for pt_v in (pts_in as Array):
			var xz := _extract_xz(pt_v)
			if not is_finite(xz.x):
				continue
			var sp := _world_xz_to_map_local(xz, map_rect)
			if pad_rect.has_point(sp):
				any_in = true
			screen_pts.append(sp)
		if any_in and screen_pts.size() >= 2:
			if diff == 2:
				canvas.draw_polyline(screen_pts, Color(0.86, 0.90, 0.95, 0.50), 3.0, true)
			canvas.draw_polyline(screen_pts, DIFF_COLORS[diff], 1.8, true)


func _draw_compass_rose(
	canvas: Control,
	center: Vector2,
	radius_px: float,
	rot_rad: float,
	font: Font,
) -> void:
	for deg in range(0, 360, 15):
		var a_rad := deg_to_rad(float(deg)) - rot_rad
		var dir := Vector2(sin(a_rad), -cos(a_rad))
		var is_cardinal := (deg % 90) == 0
		var is_major := (deg % 30) == 0
		var tick_in := radius_px - (10.0 if is_cardinal else (7.0 if is_major else 4.0))
		var tick_col := (
			Color(0.96, 0.34, 0.28) if deg == 0
			else (Color(0.88, 0.94, 0.98) if is_major else Color(0.48, 0.62, 0.64))
		)
		canvas.draw_line(
			center + dir * tick_in, center + dir * radius_px,
			tick_col, 2.0 if is_cardinal else 1.2
		)
		if is_cardinal:
			var card := "N" if deg == 0 else ("E" if deg == 90 else ("S" if deg == 180 else "W"))
			var lbl_pos := center + dir * (radius_px + 10.0)
			canvas.draw_string(
				font, lbl_pos + Vector2(-8.0, 5.0), card,
				HORIZONTAL_ALIGNMENT_CENTER, 16, 12, tick_col
			)
		elif is_major and radius_px >= 95.0:
			var lbl_pos := center + dir * (radius_px - 17.0)
			canvas.draw_string(
				font, lbl_pos + Vector2(-10.0, 4.0), "%02d" % (deg / 10),
				HORIZONTAL_ALIGNMENT_CENTER, 20, 9, Color(0.58, 0.72, 0.74)
			)


func _draw_landmarks(
	canvas: Control,
	map_rect: Rect2,
	outer_m: float,
	font: Font,
) -> void:
	var placed_label_pts: Array[Vector2] = []
	for idx in landmarks.size():
		var lm: Variant = landmarks[idx]
		if not (lm is Dictionary):
			continue
		var d := lm as Dictionary
		var pos_v: Variant = d.get("pos", d.get("world_pos", d.get("local", Vector3.ZERO)))
		if not (pos_v is Vector3):
			continue
		var lpos := pos_v as Vector3
		var lname := str(d.get("name", "WPT"))
		var lkind := str(d.get("kind", "peak"))
		if outer_m >= 12000.0 and lkind == "pass" and idx != selected_landmark_idx:
			continue
		if outer_m >= 16000.0 and lkind == "hut" and (idx % 2) == 1 and idx != selected_landmark_idx:
			continue

		var pt := _world_xz_to_map_local(Vector2(lpos.x, lpos.z), map_rect)
		if not map_rect.grow(8.0).has_point(pt):
			continue

		var lcol := Color(0.96, 0.78, 0.35)
		if lkind == "heliport":
			lcol = Color(0.30, 0.90, 0.98)
			canvas.draw_circle(pt, 6.0, Color(0.05, 0.14, 0.18))
			canvas.draw_circle(pt, 6.0, lcol, false, 1.5)
			canvas.draw_string(
				font, pt + Vector2(-4.0, 4.0), "H",
				HORIZONTAL_ALIGNMENT_CENTER, 8, 10, lcol
			)
		elif lkind == "hut":
			lcol = Color(0.56, 0.94, 0.62)
			canvas.draw_rect(Rect2(pt - Vector2(3.5, 3.5), Vector2(7.0, 7.0)), lcol)
		else:
			var tri := PackedVector2Array([
				pt + Vector2(0.0, -5.0),
				pt + Vector2(4.5, 4.0),
				pt + Vector2(-4.5, 4.0),
			])
			canvas.draw_colored_polygon(tri, lcol)

		if idx == selected_landmark_idx:
			canvas.draw_circle(pt, 9.0, Color(1.0, 0.94, 0.42), false, 1.8)

		var too_close := false
		for prev_pt in placed_label_pts:
			if prev_pt.distance_to(pt) < 28.0:
				too_close = true
				break
		if not too_close or idx == selected_landmark_idx:
			placed_label_pts.append(pt)
			canvas.draw_string(
				font, pt + Vector2(7.0, 4.0), lname.left(14),
				HORIZONTAL_ALIGNMENT_LEFT, 120, 10, lcol
			)


func _draw_velocity_vector(
	canvas: Control,
	ownship_px: Vector2,
	rot_rad: float,
	scale_px: float,
) -> void:
	var vel := heli_velocity
	if vel.length_squared() < 0.01 and telemetry.get("velocity") is Vector3:
		vel = telemetry.get("velocity") as Vector3
	var v_xz := Vector2(vel.x, vel.z)
	var spd_mps := v_xz.length()
	if spd_mps < 2.0:
		return
	var c := cos(rot_rad)
	var s := sin(rot_rad)
	var mapped := Vector2(v_xz.x * c + v_xz.y * s, -v_xz.x * s + v_xz.y * c)
	var dir := mapped.normalized()
	var vec_len := clampf(spd_mps * 15.0 * scale_px, 18.0, 88.0)
	var tip := ownship_px + dir * vec_len
	var col := Color(0.18, 0.92, 0.98, 0.92)
	canvas.draw_line(ownship_px, tip, col, 2.0)
	var perp := Vector2(-dir.y, dir.x)
	canvas.draw_line(tip, tip - dir * 6.0 + perp * 4.0, col, 1.8)
	canvas.draw_line(tip, tip - dir * 6.0 - perp * 4.0, col, 1.8)


func _draw_helicopter_silhouette(canvas: Control, pos: Vector2, rot_rad: float) -> void:
	var c := cos(rot_rad)
	var s := sin(rot_rad)
	var rot_fn := func(p: Vector2) -> Vector2:
		return pos + Vector2(p.x * c - p.y * s, p.x * s + p.y * c)

	var body := PackedVector2Array([
		rot_fn.call(Vector2(0.0, -11.0)),
		rot_fn.call(Vector2(4.0, -4.0)),
		rot_fn.call(Vector2(3.5, 3.0)),
		rot_fn.call(Vector2(1.2, 6.0)),
		rot_fn.call(Vector2(1.2, 11.0)),
		rot_fn.call(Vector2(5.0, 12.0)),
		rot_fn.call(Vector2(5.0, 13.5)),
		rot_fn.call(Vector2(-5.0, 13.5)),
		rot_fn.call(Vector2(-5.0, 12.0)),
		rot_fn.call(Vector2(-1.2, 11.0)),
		rot_fn.call(Vector2(-1.2, 6.0)),
		rot_fn.call(Vector2(-3.5, 3.0)),
		rot_fn.call(Vector2(-4.0, -4.0)),
	])
	canvas.draw_colored_polygon(body, Color.WHITE)
	canvas.draw_polyline(body, Color(0.06, 0.08, 0.10), 1.4, true)
	canvas.draw_arc(pos, 10.5, 0.0, TAU, 24, Color(0.88, 0.94, 1.0, 0.45), 1.2)


static func _extract_xz(pt_v: Variant) -> Vector2:
	if pt_v is Vector3:
		var v3 := pt_v as Vector3
		return Vector2(v3.x, v3.z)
	if pt_v is Vector2:
		return pt_v as Vector2
	if pt_v is Array and (pt_v as Array).size() >= 3:
		var arr := pt_v as Array
		return Vector2(float(arr[0]), float(arr[2]))
	return Vector2(NAN, NAN)


class _ClippedMapCanvas:
	extends Control
	var owner_map: AlpineMovingMapControl = null

	func _draw() -> void:
		if owner_map != null and is_instance_valid(owner_map):
			owner_map._draw_clipped_map(self)
