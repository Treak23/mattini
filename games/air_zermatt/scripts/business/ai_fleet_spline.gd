class_name AIFleetSpline
extends Node3D
## Visible 3D AI fleet controller flying collision-safe Curve3D loops (SPEC §10).

signal ai_sortie_completed(
	sortie_id: String, aircraft_id: String, payout_chf: int, wear_hours: float
)
signal ai_rescue_scrambled(sortie_id: String, aircraft_id: String, target_pos: Vector3)
signal ai_flight_launched(sortie_id: String, aircraft_id: String, route_kind: String)

enum Phase {
	TAKEOFF = 0,
	CRUISE_SPLINE = 1,
	RESCUE_HOIST = 2,
	LANDING = 3,
	PAD_TURNAROUND = 4,
	COMPLETED = 5,
}

const DEFAULT_MIN_AGL_M := 65.0
const DEFAULT_CRUISE_AGL_M := 115.0
const TAKEOFF_SPEED_MPS := 18.0
const LANDING_SPEED_MPS := 14.0
const RESCUE_HOIST_DURATION_S := 2.5
const TURNAROUND_DURATION_S := 1.5
const MAX_BANK_DEG := 28.0
const CRUISE_PITCH_DEG := -5.0

const AIRCRAFT_CRUISE_SPEED_MPS := {
	"lama": 38.0,
	"h125": 48.0,
	"h130": 50.0,
	"bell429": 56.0,
}

const ROUTE_BASE_PAYOUT_CHF := {
	"tourism": 1650,
	"supply": 2200,
	"construction": 2850,
	"rescue": 3800,
}

const AIRCRAFT_PAYOUT_MULT := {
	"lama": 0.90,
	"h125": 1.00,
	"h130": 1.25,
	"bell429": 1.40,
}

@export var terrain_height_query: Callable = Callable()
@export var heliport_pos: Vector3 = Vector3(0.0, 1620.0, 0.0)
@export var min_agl_m: float = DEFAULT_MIN_AGL_M
@export var cruise_agl_m: float = DEFAULT_CRUISE_AGL_M
@export var brand: BrandCatalog = null
@export var auto_process: bool = true

var _landmarks: Array = []
var _sorties: Dictionary = {}
var _completed_sorties: Array[Dictionary] = []
var _next_sortie_seq: int = 1
var _pad_slot_counter: int = 0


func _ready() -> void:
	if brand == null:
		brand = BrandCatalog.load_default()


func _process(delta: float) -> void:
	if auto_process:
		step_simulation(delta)


func configure(
	p_heliport_pos: Vector3,
	p_landmarks: Array,
	p_terrain_query: Callable = Callable(),
	p_brand: BrandCatalog = null
) -> void:
	heliport_pos = p_heliport_pos
	_landmarks = p_landmarks.duplicate(true)
	if p_terrain_query.is_valid():
		terrain_height_query = p_terrain_query
	if p_brand != null:
		brand = p_brand


func set_terrain_height_query(query: Callable) -> void:
	terrain_height_query = query


func set_landmarks(p_landmarks: Array) -> void:
	_landmarks = p_landmarks.duplicate(true)


func spawn_sortie(
	aircraft_id: String,
	route_kind: String = "tourism",
	loop_forever: bool = true
) -> String:
	var use_brand := _resolve_brand()
	var resolved_id := _normalize_aircraft_id(aircraft_id)
	var normalized_kind := route_kind.strip_edges().to_lower()
	if normalized_kind.is_empty():
		normalized_kind = "tourism"

	var pad_pos := _allocate_pad_position()
	var waypoints := _build_route_waypoints(pad_pos, normalized_kind)
	var target_agl := maxf(cruise_agl_m, min_agl_m + 10.0)
	var curve := build_safe_loop_curve(waypoints, target_agl)
	return _create_sortie_entry(
		resolved_id,
		normalized_kind,
		curve,
		pad_pos,
		waypoints[mini(1, waypoints.size() - 1)],
		loop_forever,
		false,
		use_brand
	)


func scramble_ai_rescue(
	aircraft_id: String,
	target_pos: Vector3,
	p_brand: BrandCatalog = null
) -> String:
	var use_brand := p_brand if p_brand != null else _resolve_brand()
	var resolved_id := _normalize_aircraft_id(aircraft_id)
	var pad_pos := _allocate_pad_position()
	var safe_clearance := maxf(min_agl_m, DEFAULT_MIN_AGL_M)
	var pad_ground := _query_terrain_height(pad_pos.x, pad_pos.z)
	var entry_y := maxf(pad_pos.y + safe_clearance, pad_ground + safe_clearance)
	var entry_pt := Vector3(pad_pos.x, entry_y, pad_pos.z)

	var target_ground := _query_terrain_height(target_pos.x, target_pos.z)
	var hover_y := maxf(target_pos.y + 45.0, target_ground + safe_clearance)
	var hover_pt := Vector3(target_pos.x, hover_y, target_pos.z)

	var mid_out := entry_pt.lerp(hover_pt, 0.5) + Vector3(80.0, 45.0, 0.0)
	var mid_in := hover_pt.lerp(entry_pt, 0.5) + Vector3(-80.0, 45.0, 0.0)
	var waypoints: Array[Vector3] = [entry_pt, mid_out, hover_pt, mid_in, entry_pt]
	var curve := build_safe_loop_curve(waypoints, safe_clearance)

	var sortie_id := _create_sortie_entry(
		resolved_id,
		"rescue",
		curve,
		pad_pos,
		hover_pt,
		false,
		true,
		use_brand
	)
	ai_rescue_scrambled.emit(sortie_id, resolved_id, target_pos)
	return sortie_id


func build_safe_loop_curve(
	waypoints: Array[Vector3],
	clearance_m: float = -1.0
) -> Curve3D:
	var effective_min_agl := maxf(min_agl_m, DEFAULT_MIN_AGL_M)
	var desired_agl := maxf(
		clearance_m if clearance_m > 0.0 else cruise_agl_m,
		effective_min_agl
	)
	var dense := _subdivide_and_lift_waypoints(waypoints, desired_agl)
	var curve := _build_smooth_curve_from_points(dense)
	_enforce_baked_clearance(curve, effective_min_agl)
	return curve


func verify_curve_clearance(curve: Curve3D, step_m: float = 20.0) -> Dictionary:
	if curve == null or curve.get_point_count() < 2:
		return {"safe": false, "min_agl_m": 0.0, "worst_pos": Vector3.ZERO}
	var total_len := curve.get_baked_length()
	if total_len <= 0.1:
		return {"safe": false, "min_agl_m": 0.0, "worst_pos": Vector3.ZERO}

	var worst_agl := INF
	var worst_pos := Vector3.ZERO
	var steps := maxi(int(ceil(total_len / maxf(step_m, 2.0))), 8)
	for i in steps + 1:
		var dist := total_len * float(i) / float(steps)
		var pos := curve.sample_baked(dist)
		var ground_y := _query_terrain_height(pos.x, pos.z)
		var agl := pos.y - ground_y
		if agl < worst_agl:
			worst_agl = agl
			worst_pos = pos
	var req := maxf(min_agl_m, DEFAULT_MIN_AGL_M)
	return {
		"safe": worst_agl >= req - 0.05,
		"min_agl_m": worst_agl,
		"worst_pos": worst_pos,
	}


func step_simulation(delta: float) -> void:
	if delta <= 0.0:
		return
	var step_dt := minf(delta, 0.25)
	var remaining := delta
	while remaining > 1e-5:
		var dt := minf(remaining, step_dt)
		remaining -= dt
		var ids := _sorties.keys()
		for sid in ids:
			if _sorties.has(sid):
				_step_single_sortie(String(sid), dt)


func get_active_sortie_ids() -> Array[String]:
	var out: Array[String] = []
	for sid in _sorties:
		var entry: Dictionary = _sorties[sid]
		if int(entry["phase"]) != Phase.COMPLETED:
			out.append(String(sid))
	return out


func get_sortie_info(sortie_id: String) -> Dictionary:
	if not _sorties.has(sortie_id):
		return {}
	return (_sorties[sortie_id] as Dictionary).duplicate()


func get_completed_sorties() -> Array[Dictionary]:
	return _completed_sorties.duplicate(true)


func cancel_sortie(sortie_id: String) -> bool:
	if not _sorties.has(sortie_id):
		return false
	var entry: Dictionary = _sorties[sortie_id]
	var node := entry.get("node") as Node3D
	if node != null and is_instance_valid(node):
		if node.get_parent() != null:
			node.get_parent().remove_child(node)
		node.queue_free()
	_sorties.erase(sortie_id)
	return true


func clear_all_sorties() -> void:
	for sid in _sorties.keys():
		cancel_sortie(String(sid))
	_pad_slot_counter = 0


func _create_sortie_entry(
	aircraft_id: String,
	route_kind: String,
	curve: Curve3D,
	pad_pos: Vector3,
	target_pos: Vector3,
	loop_forever: bool,
	is_rescue: bool,
	use_brand: BrandCatalog
) -> String:
	var sortie_id := "ai_%s_%03d" % [route_kind, _next_sortie_seq]
	_next_sortie_seq += 1

	var node := FleetMeshBuilder.create_standalone_aircraft_node(aircraft_id, use_brand)
	node.name = "AIFleet_%s" % sortie_id
	node.position = pad_pos
	add_child(node)

	var spec := node.get_meta("spec", null) as HeliSpec
	var rpm := spec.main_rotor_rpm if spec != null else 386.0
	var speed_mps := float(AIRCRAFT_CRUISE_SPEED_MPS.get(aircraft_id, 48.0))
	var curve_len := curve.get_baked_length()
	var hoist_dist := curve_len * 0.5 if is_rescue else -1.0

	var start_dir := _sample_curve_forward(curve, 0.0)
	if start_dir.length_squared() > 1e-4:
		var flat_dir := Vector3(start_dir.x, 0.0, start_dir.z).normalized()
		if flat_dir.length_squared() > 1e-4:
			node.basis = Basis.looking_at(flat_dir, Vector3.UP)

	var entry := {
		"sortie_id": sortie_id,
		"aircraft_id": aircraft_id,
		"route_kind": route_kind,
		"phase": Phase.TAKEOFF,
		"node": node,
		"curve": curve,
		"pad_pos": pad_pos,
		"target_pos": target_pos,
		"progress_m": 0.0,
		"speed_mps": speed_mps,
		"rotor_rpm": rpm,
		"rotor_pct": 0.35,
		"hoist_dist_m": hoist_dist,
		"hoist_done": false,
		"hoist_timer_s": 0.0,
		"turnaround_timer_s": 0.0,
		"loop_forever": loop_forever,
		"is_rescue": is_rescue,
		"elapsed_s": 0.0,
	}
	_sorties[sortie_id] = entry
	_update_node_rotors(node, rpm, 0.35, 0.0)
	ai_flight_launched.emit(sortie_id, aircraft_id, route_kind)
	return sortie_id


func _step_single_sortie(sortie_id: String, dt: float) -> void:
	var entry: Dictionary = _sorties[sortie_id]
	var node := entry["node"] as Node3D
	if node == null or not is_instance_valid(node):
		_sorties.erase(sortie_id)
		return

	var curve := entry["curve"] as Curve3D
	var curve_len := curve.get_baked_length()
	var pad_pos: Vector3 = entry["pad_pos"]
	var phase: int = int(entry["phase"])
	entry["elapsed_s"] = float(entry["elapsed_s"]) + dt

	match phase:
		Phase.TAKEOFF:
			entry["rotor_pct"] = minf(float(entry["rotor_pct"]) + dt * 1.2, 1.0)
			var start_pt := curve.sample_baked(0.0)
			var target_y := start_pt.y
			var next_pos := node.position.move_toward(start_pt, TAKEOFF_SPEED_MPS * dt)
			node.position = next_pos
			var fwd := _sample_curve_forward(curve, 0.0)
			_orient_aircraft(node, fwd, 0.0, -2.0, dt)
			if next_pos.distance_to(start_pt) <= 0.25 or next_pos.y >= target_y - 0.1:
				node.position = start_pt
				entry["progress_m"] = 0.0
				entry["phase"] = Phase.CRUISE_SPLINE

		Phase.CRUISE_SPLINE:
			entry["rotor_pct"] = 1.0
			var speed: float = float(entry["speed_mps"])
			var prev_dist: float = float(entry["progress_m"])
			var next_dist := minf(prev_dist + speed * dt, curve_len)
			var hoist_dist: float = float(entry["hoist_dist_m"])
			if (
				bool(entry["is_rescue"])
				and not bool(entry["hoist_done"])
				and hoist_dist > 0.0
				and prev_dist < hoist_dist
				and next_dist >= hoist_dist
			):
				next_dist = hoist_dist
				entry["progress_m"] = next_dist
				node.position = curve.sample_baked(next_dist)
				entry["phase"] = Phase.RESCUE_HOIST
				entry["hoist_timer_s"] = RESCUE_HOIST_DURATION_S
			else:
				entry["progress_m"] = next_dist
				node.position = curve.sample_baked(next_dist)
				var fwd := _sample_curve_forward(curve, next_dist)
				var bank_rad := _compute_turn_bank_rad(curve, next_dist, speed)
				_orient_aircraft(node, fwd, bank_rad, CRUISE_PITCH_DEG, dt)
				if next_dist >= curve_len - 0.1:
					entry["phase"] = Phase.LANDING

		Phase.RESCUE_HOIST:
			entry["rotor_pct"] = 1.0
			var remaining_hoist := float(entry["hoist_timer_s"]) - dt
			entry["hoist_timer_s"] = remaining_hoist
			var hover_fwd := _sample_curve_forward(curve, float(entry["progress_m"]))
			_orient_aircraft(node, hover_fwd, 0.0, 1.5, dt)
			if remaining_hoist <= 0.0:
				entry["hoist_done"] = true
				entry["phase"] = Phase.CRUISE_SPLINE

		Phase.LANDING:
			entry["rotor_pct"] = maxf(float(entry["rotor_pct"]) - dt * 0.15, 0.65)
			var next_pos := node.position.move_toward(pad_pos, LANDING_SPEED_MPS * dt)
			node.position = next_pos
			var flat_fwd := Vector3(-node.basis.z.x, 0.0, -node.basis.z.z).normalized()
			if flat_fwd.length_squared() < 1e-4:
				flat_fwd = Vector3.FORWARD
			_orient_aircraft(node, flat_fwd, 0.0, 2.0, dt)
			if next_pos.distance_to(pad_pos) <= 0.20:
				node.position = pad_pos
				_complete_sortie(sortie_id, entry)
				return

		Phase.PAD_TURNAROUND:
			entry["rotor_pct"] = maxf(float(entry["rotor_pct"]) - dt * 0.35, 0.35)
			var rem := float(entry["turnaround_timer_s"]) - dt
			entry["turnaround_timer_s"] = rem
			if rem <= 0.0:
				_relaunch_loop_sortie(sortie_id, entry)
				return

		Phase.COMPLETED:
			entry["rotor_pct"] = maxf(float(entry["rotor_pct"]) - dt * 0.5, 0.0)

	_update_node_rotors(
		node,
		float(entry["rotor_rpm"]),
		float(entry["rotor_pct"]),
		dt
	)


func _complete_sortie(sortie_id: String, entry: Dictionary) -> void:
	var aircraft_id: String = String(entry["aircraft_id"])
	var route_kind: String = String(entry["route_kind"])
	var curve := entry["curve"] as Curve3D
	var dist_km := curve.get_baked_length() / 1000.0 if curve != null else 2.5

	var base_pay := int(ROUTE_BASE_PAYOUT_CHF.get(route_kind, 1650))
	var mult := float(AIRCRAFT_PAYOUT_MULT.get(aircraft_id, 1.0))
	var dist_bonus := int(round(dist_km * 140.0))
	var payout_chf := int(round(float(base_pay + dist_bonus) * mult))
	var wear_hours := snappedf(clampf(0.25 + dist_km * 0.06, 0.25, 1.50), 0.01)

	var record := {
		"sortie_id": sortie_id,
		"aircraft_id": aircraft_id,
		"route_kind": route_kind,
		"payout_chf": payout_chf,
		"wear_hours": wear_hours,
	}
	_completed_sorties.append(record)
	ai_sortie_completed.emit(sortie_id, aircraft_id, payout_chf, wear_hours)

	if bool(entry["loop_forever"]):
		entry["phase"] = Phase.PAD_TURNAROUND
		entry["turnaround_timer_s"] = TURNAROUND_DURATION_S
	else:
		entry["phase"] = Phase.COMPLETED
		entry["rotor_pct"] = 0.0
		_update_node_rotors(entry["node"] as Node3D, float(entry["rotor_rpm"]), 0.0, 0.0)


func _relaunch_loop_sortie(old_sortie_id: String, entry: Dictionary) -> void:
	var new_id := "ai_%s_%03d" % [String(entry["route_kind"]), _next_sortie_seq]
	_next_sortie_seq += 1
	entry["sortie_id"] = new_id
	entry["progress_m"] = 0.0
	entry["hoist_done"] = false
	entry["elapsed_s"] = 0.0
	entry["rotor_pct"] = 0.45
	entry["phase"] = Phase.TAKEOFF
	var node := entry["node"] as Node3D
	if node != null:
		node.name = "AIFleet_%s" % new_id
	_sorties.erase(old_sortie_id)
	_sorties[new_id] = entry
	ai_flight_launched.emit(new_id, String(entry["aircraft_id"]), String(entry["route_kind"]))


func _allocate_pad_position() -> Vector3:
	var idx := _pad_slot_counter
	_pad_slot_counter += 1
	var col := idx % 4
	var row := idx / 4
	var offset := Vector3((float(col) - 1.5) * 16.0, 0.0, float(row) * 18.0)
	var pos := heliport_pos + offset
	if terrain_height_query.is_valid():
		pos.y = maxf(pos.y, _query_terrain_height(pos.x, pos.z))
	return pos


func _build_route_waypoints(pad_pos: Vector3, route_kind: String) -> Array[Vector3]:
	var safe_agl := maxf(cruise_agl_m, min_agl_m + 10.0)
	var entry_pt := Vector3(
		pad_pos.x,
		maxf(pad_pos.y + safe_agl, _query_terrain_height(pad_pos.x, pad_pos.z) + safe_agl),
		pad_pos.z
	)

	var candidates: Array[Vector3] = []
	for lm in _landmarks:
		if not (lm is Dictionary):
			continue
		var kind := String(lm.get("kind", "")).to_lower()
		var pos_val: Variant = lm.get("local", lm.get("position", lm.get("pos", Vector3.ZERO)))
		if not (pos_val is Vector3):
			continue
		var pos := pos_val as Vector3
		if Vector2(pos.x - pad_pos.x, pos.z - pad_pos.z).length() < 200.0:
			continue
		if route_kind == "supply" or route_kind == "construction":
			if kind in ["hut", "station", "pad"]:
				candidates.append(pos)
		elif route_kind == "rescue":
			if kind in ["pass", "peak", "hut"]:
				candidates.append(pos)
		else:
			if kind in ["peak", "pass", "station", "hut"]:
				candidates.append(pos)

	if candidates.is_empty():
		for lm in _landmarks:
			if lm is Dictionary:
				var pv: Variant = lm.get("local", lm.get("position", lm.get("pos", Vector3.ZERO)))
				if pv is Vector3:
					var p := pv as Vector3
					if Vector2(p.x - pad_pos.x, p.z - pad_pos.z).length() >= 200.0:
						candidates.append(p)

	var loop_pts: Array[Vector3] = [entry_pt]
	if candidates.is_empty():
		var slot := float(_pad_slot_counter)
		var angle_off := slot * 0.8
		var r1 := 750.0
		var r2 := 1050.0
		var p1 := pad_pos + Vector3(
			cos(angle_off) * r1, safe_agl + 120.0, -sin(angle_off) * r1 - 400.0
		)
		var p2 := pad_pos + Vector3(
			cos(angle_off + 1.1) * r2, safe_agl + 220.0, -sin(angle_off + 1.1) * r2 - 600.0
		)
		var p3 := pad_pos + Vector3(
			cos(angle_off + 2.2) * r1, safe_agl + 90.0, -sin(angle_off + 2.2) * r1 - 300.0
		)
		loop_pts.append(p1)
		loop_pts.append(p2)
		loop_pts.append(p3)
	else:
		var count := mini(candidates.size(), 2)
		var start_idx := _pad_slot_counter % candidates.size()
		for i in count:
			var target := candidates[(start_idx + i) % candidates.size()]
			var elevated := Vector3(
				target.x,
				maxf(target.y + safe_agl, _query_terrain_height(target.x, target.z) + safe_agl),
				target.z
			)
			loop_pts.append(elevated)
		if count == 1:
			var solo := loop_pts[1]
			var perp := Vector3(-(solo.z - entry_pt.z), 0.0, solo.x - entry_pt.x).normalized()
			if perp.length_squared() < 1e-4:
				perp = Vector3.RIGHT
			var mid_ret := entry_pt.lerp(solo, 0.5) + perp * 280.0
			mid_ret.y = maxf(mid_ret.y, _query_terrain_height(mid_ret.x, mid_ret.z) + safe_agl)
			loop_pts.append(mid_ret)

	loop_pts.append(entry_pt)
	return loop_pts


func _subdivide_and_lift_waypoints(
	waypoints: Array[Vector3],
	clearance_m: float
) -> Array[Vector3]:
	var pts: Array[Vector3] = []
	if waypoints.is_empty():
		return pts
	for i in waypoints.size() - 1:
		var a := waypoints[i]
		var b := waypoints[i + 1]
		var horiz := Vector2(b.x - a.x, b.z - a.z).length()
		var segs := maxi(int(ceil(horiz / 100.0)), 6)
		for s in segs:
			var t := float(s) / float(segs)
			var p := a.lerp(b, t)
			p.y = maxf(p.y, _query_terrain_height(p.x, p.z) + clearance_m)
			pts.append(p)
	var last := waypoints[waypoints.size() - 1]
	last.y = maxf(last.y, _query_terrain_height(last.x, last.z) + clearance_m)
	pts.append(last)
	return pts


func _build_smooth_curve_from_points(pts: Array[Vector3]) -> Curve3D:
	var curve := Curve3D.new()
	curve.bake_interval = 12.0
	var count := pts.size()
	for i in count:
		var p := pts[i]
		var prev := pts[maxi(i - 1, 0)]
		var next := pts[mini(i + 1, count - 1)]
		var tangent := (next - prev) * 0.22
		# Keep vertical Bezier handles gentle so curves cannot dip below terrain.
		tangent.y = clampf(tangent.y, -4.0, 12.0)
		var in_v := -tangent if i > 0 else Vector3.ZERO
		var out_v := tangent if i < count - 1 else Vector3.ZERO
		curve.add_point(p, in_v, out_v)
	return curve


func _enforce_baked_clearance(curve: Curve3D, req_agl: float) -> void:
	for _pass_idx in 4:
		var total_len := curve.get_baked_length()
		if total_len <= 0.1:
			return
		var steps := maxi(int(ceil(total_len / 20.0)), 12)
		var adjusted := false
		for s in steps + 1:
			var dist := total_len * float(s) / float(steps)
			var pos := curve.sample_baked(dist)
			var req_y := _query_terrain_height(pos.x, pos.z) + req_agl
			if pos.y < req_y:
				var deficit := req_y - pos.y + 4.0
				var closest_idx := _find_closest_curve_point_idx(curve, pos)
				var pt := curve.get_point_position(closest_idx)
				pt.y += deficit
				curve.set_point_position(closest_idx, pt)
				var in_h := curve.get_point_in(closest_idx)
				var out_h := curve.get_point_out(closest_idx)
				in_h.y = 0.0
				out_h.y = 0.0
				curve.set_point_in(closest_idx, in_h)
				curve.set_point_out(closest_idx, out_h)
				adjusted = true
		if not adjusted:
			return


func _find_closest_curve_point_idx(curve: Curve3D, pos: Vector3) -> int:
	var best_idx := 0
	var best_d2 := INF
	for i in curve.get_point_count():
		var p := curve.get_point_position(i)
		var d2 := Vector2(p.x - pos.x, p.z - pos.z).length_squared()
		if d2 < best_d2:
			best_d2 = d2
			best_idx = i
	return best_idx


func _query_terrain_height(x: float, z: float) -> float:
	if terrain_height_query.is_valid():
		var val: Variant = terrain_height_query.call(x, z)
		if typeof(val) == TYPE_FLOAT or typeof(val) == TYPE_INT:
			var h := float(val)
			if is_finite(h):
				return h
	return heliport_pos.y


func _sample_curve_forward(curve: Curve3D, dist_m: float) -> Vector3:
	var total := curve.get_baked_length()
	if total <= 0.1:
		return Vector3.FORWARD
	var d0 := clampf(dist_m - 6.0, 0.0, total)
	var d1 := clampf(dist_m + 6.0, 0.0, total)
	if absf(d1 - d0) < 0.1:
		d0 = maxf(0.0, total - 6.0)
		d1 = total
	var delta_v := curve.sample_baked(d1) - curve.sample_baked(d0)
	if delta_v.length_squared() < 1e-6:
		return Vector3.FORWARD
	return delta_v.normalized()


func _compute_turn_bank_rad(curve: Curve3D, dist_m: float, speed_mps: float) -> float:
	var total := curve.get_baked_length()
	var step := 24.0
	if total < step * 1.5:
		return 0.0
	var f0 := _sample_curve_forward(curve, maxf(dist_m - step * 0.5, 0.0))
	var f1 := _sample_curve_forward(curve, minf(dist_m + step * 0.5, total))
	var h0 := Vector3(f0.x, 0.0, f0.z).normalized()
	var h1 := Vector3(f1.x, 0.0, f1.z).normalized()
	if h0.length_squared() < 1e-4 or h1.length_squared() < 1e-4:
		return 0.0
	var signed_angle := atan2(h0.cross(h1).y, h0.dot(h1))
	var yaw_rate := (signed_angle / step) * speed_mps
	var max_bank := deg_to_rad(MAX_BANK_DEG)
	return clampf(-yaw_rate * 1.15, -max_bank, max_bank)


func _orient_aircraft(
	node: Node3D,
	fwd_dir: Vector3,
	bank_rad: float,
	cruise_pitch_deg: float,
	dt: float
) -> void:
	var dir := fwd_dir
	if dir.length_squared() < 1e-6:
		dir = Vector3.FORWARD
	var horiz := Vector3(dir.x, 0.0, dir.z)
	if horiz.length_squared() < 1e-4:
		horiz = Vector3.FORWARD
	else:
		horiz = horiz.normalized()

	var look_basis := Basis.looking_at(horiz, Vector3.UP)
	var flight_slope := atan2(dir.y, maxf(Vector2(dir.x, dir.z).length(), 0.1))
	var pitch_rad := clampf(flight_slope * 0.55 + deg_to_rad(cruise_pitch_deg), -0.35, 0.30)
	var target_basis := (
		look_basis
		* Basis(Vector3.RIGHT, pitch_rad)
		* Basis(Vector3.FORWARD, bank_rad)
	).orthonormalized()

	if dt <= 0.0:
		node.basis = target_basis
	else:
		var alpha := 1.0 - exp(-4.8 * dt)
		node.basis = node.basis.orthonormalized().slerp(target_basis, alpha)


func _update_node_rotors(
	node: Node3D,
	main_rpm: float,
	rpm_pct: float,
	dt: float
) -> void:
	var rpm := clampf(rpm_pct, 0.0, 1.0)
	var main_sock := node.get_node_or_null("MainRotorSocket") as Node3D
	if main_sock != null:
		if dt > 0.0:
			var omega := (main_rpm / 60.0) * TAU * rpm
			main_sock.rotate_y(omega * dt)
		var main_disc := main_sock.get_node_or_null("MainRotorBlurDisc") as Node3D
		if main_disc != null:
			main_disc.visible = rpm > 0.2
	var tail_sock := node.get_node_or_null("TailRotorSocket") as Node3D
	if tail_sock != null:
		if dt > 0.0:
			tail_sock.rotate_x(22.7 * rpm * dt)
		var tail_disc := tail_sock.get_node_or_null("TailRotorBlurDisc") as Node3D
		if tail_disc != null:
			tail_disc.visible = rpm > 0.2


func _resolve_brand() -> BrandCatalog:
	if brand == null:
		brand = BrandCatalog.load_default()
	return brand


func _normalize_aircraft_id(aircraft_id: String) -> String:
	var key := aircraft_id.strip_edges().to_lower()
	if key in FleetMeshBuilder.SUPPORTED_AIRCRAFT:
		return key
	return "h125"
