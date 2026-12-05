class_name MountainNameOverlay
extends CanvasLayer
## Subtle 3D-projected mountain peak & VIP sightseeing viewpoint popups (layer 3).

const LAYER_INDEX := 3
const MIN_PEAK_ELEVATION_M := 2500.0
const DEDUP_RADIUS_M := 600.0
const PROJECT_HEIGHT_OFFSET_M := 55.0

const STD_FADE_FAR_M := 3400.0
const STD_FADE_NEAR_M := 2300.0
const STD_FADE_OUT_BELOW_M := 200.0
const STD_MAX_ALPHA := 0.78

const VIP_FADE_FAR_M := 5200.0
const VIP_FADE_NEAR_M := 3500.0
const VIP_MAX_ALPHA := 0.90

const SCREEN_MIN_X := 0.12
const SCREEN_MAX_X := 0.88
const SCREEN_MIN_Y := 0.08
const SCREEN_MAX_Y := 0.74
const MIN_PILL_SEPARATION_PX := 160.0
const MAX_VISIBLE_PILLS := 2
const PILL_BG_COLOR := Color(0.06, 0.09, 0.14, 0.34)
const ALPHA_FADE_SPEED := 3.0

var _peaks: Array[Dictionary] = []
var _extra_vip_peaks: Array[Dictionary] = []
var _slots: Array[Dictionary] = []


func _init() -> void:
	layer = LAYER_INDEX


func _ready() -> void:
	layer = LAYER_INDEX
	_ensure_pills()


func set_landmarks(landmarks: Array) -> void:
	var raw_peaks: Array[Dictionary] = []
	for raw in landmarks:
		if not (raw is Dictionary):
			continue
		var lm := raw as Dictionary
		if String(lm.get("kind", "")).strip_edges().to_lower() != "peak":
			continue
		var pos: Variant = _extract_vec3(lm)
		if pos == null:
			continue
		var p_vec := pos as Vector3
		var elev_m := float(lm.get("elevation_m", lm.get("alt_m", p_vec.y)))
		if elev_m < MIN_PEAK_ELEVATION_M:
			continue
		var clean_name := String(lm.get("name", "")).split("|")[0].strip_edges()
		if clean_name.is_empty():
			continue
		raw_peaks.append({
			"name": clean_name,
			"pos": p_vec,
			"elevation_m": elev_m,
			"is_vip": false,
			"vip_order": 999,
		})

	# Sort highest summit first so deduplication within 600 m always keeps the highest peak.
	raw_peaks.sort_custom(
		func(a: Dictionary, b: Dictionary) -> bool:
			return float(a["elevation_m"]) > float(b["elevation_m"])
	)

	var kept: Array[Dictionary] = []
	for cand in raw_peaks:
		var cname := String(cand["name"]).to_lower()
		var cpos: Vector3 = cand["pos"]
		var duplicate := false
		for existing in kept:
			if (
				String(existing["name"]).to_lower() == cname
				and cpos.distance_to(existing["pos"] as Vector3) <= DEDUP_RADIUS_M
			):
				duplicate = true
				break
		if not duplicate:
			kept.append(cand)

	_peaks = kept


func set_vip_target_peaks(vip_viewpoints: Array, current_idx: int, active: bool) -> void:
	for p in _peaks:
		p["is_vip"] = false
		p["vip_order"] = 999
	_extra_vip_peaks.clear()

	if not active or vip_viewpoints.is_empty():
		return

	var start_idx := maxi(current_idx, 0)
	for i in range(start_idx, vip_viewpoints.size()):
		var raw_vp: Variant = vip_viewpoints[i]
		if not (raw_vp is Dictionary):
			continue
		var vp := raw_vp as Dictionary
		var vp_pos_var: Variant = _extract_vec3(vp)
		if vp_pos_var == null:
			continue
		var vp_pos := vp_pos_var as Vector3
		var vp_name := String(vp.get("name", "")).split("|")[0].strip_edges()
		if vp_name.is_empty():
			vp_name = "Scenic Viewpoint"

		var matched_idx := _find_matching_peak_index(vp_name, vp_pos)
		if matched_idx >= 0:
			_peaks[matched_idx]["is_vip"] = true
			_peaks[matched_idx]["vip_order"] = mini(int(_peaks[matched_idx]["vip_order"]), i)
		else:
			var elev_m := float(vp.get("elevation_m", vp.get("alt_m", vp_pos.y)))
			_extra_vip_peaks.append({
				"name": vp_name,
				"pos": vp_pos,
				"elevation_m": elev_m,
				"is_vip": true,
				"vip_order": i,
			})


func get_peaks() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for p in _peaks:
		out.append(p.duplicate())
	return out


func get_visible_pills() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for slot in _slots:
		var panel := slot["panel"] as PanelContainer
		if panel != null and panel.visible:
			var lbl := slot["label"] as Label
			out.append({
				"key": String(slot["key"]),
				"text": lbl.text if lbl != null else "",
				"alpha": float(slot["alpha"]),
				"position": panel.position,
			})
	return out


func update_view(
	delta: float,
	camera: Camera3D,
	heli_pos: Vector3,
	modal_blocked: bool,
) -> void:
	_ensure_pills()
	if modal_blocked:
		visible = false
		_clear_all_slots()
		return

	visible = true
	if camera == null or not is_instance_valid(camera):
		_clear_all_slots()
		return

	var vp_size := _get_viewport_size(camera)
	var candidates: Array[Dictionary] = []
	_collect_candidates(_peaks, camera, heli_pos, vp_size, candidates)
	_collect_candidates(_extra_vip_peaks, camera, heli_pos, vp_size, candidates)

	candidates.sort_custom(_compare_candidates)

	var chosen: Array[Dictionary] = []
	for cand in candidates:
		var spos: Vector2 = cand["screen_pos"]
		var overlaps := false
		for picked in chosen:
			if spos.distance_to(picked["screen_pos"] as Vector2) < MIN_PILL_SEPARATION_PX:
				overlaps = true
				break
		if not overlaps:
			chosen.append(cand)
			if chosen.size() >= MAX_VISIBLE_PILLS:
				break

	_apply_chosen_to_slots(chosen, maxf(delta, 0.0))


func _collect_candidates(
	entries: Array[Dictionary],
	camera: Camera3D,
	heli_pos: Vector3,
	vp_size: Vector2,
	out: Array[Dictionary],
) -> void:
	for entry in entries:
		var peak_pos: Vector3 = entry["pos"]
		var proj_pos := peak_pos + Vector3(0.0, PROJECT_HEIGHT_OFFSET_M, 0.0)
		if camera.is_position_behind(proj_pos):
			continue

		var is_vip := bool(entry.get("is_vip", false))
		var dist := heli_pos.distance_to(peak_pos)
		var target_alpha := _compute_target_alpha(dist, is_vip)
		if target_alpha <= 0.01:
			continue

		var screen_pos := camera.unproject_position(proj_pos)
		if (
			screen_pos.x < vp_size.x * SCREEN_MIN_X
			or screen_pos.x > vp_size.x * SCREEN_MAX_X
			or screen_pos.y < vp_size.y * SCREEN_MIN_Y
			or screen_pos.y > vp_size.y * SCREEN_MAX_Y
		):
			continue

		var peak_name := String(entry["name"])
		var elev_m := float(entry["elevation_m"])
		var label_text := (
			"★ %s · %d m · VIP VIEW" % [peak_name, roundi(elev_m)]
			if is_vip
			else "▴ %s · %d m" % [peak_name, roundi(elev_m)]
		)
		var key := "%s|%s|%d" % [
			"vip" if is_vip else "std",
			peak_name,
			roundi(elev_m),
		]
		out.append({
			"key": key,
			"text": label_text,
			"screen_pos": screen_pos,
			"target_alpha": target_alpha,
			"is_vip": is_vip,
			"vip_order": int(entry.get("vip_order", 999)),
			"dist": dist,
		})


static func _compute_target_alpha(dist_m: float, is_vip: bool) -> float:
	if is_vip:
		var vip_far := clampf(
			(VIP_FADE_FAR_M - dist_m) / (VIP_FADE_FAR_M - VIP_FADE_NEAR_M),
			0.0,
			1.0,
		)
		return VIP_MAX_ALPHA * vip_far

	var std_far := clampf(
		(STD_FADE_FAR_M - dist_m) / (STD_FADE_FAR_M - STD_FADE_NEAR_M),
		0.0,
		1.0,
	)
	var std_near := clampf(dist_m / STD_FADE_OUT_BELOW_M, 0.0, 1.0)
	return STD_MAX_ALPHA * std_far * std_near


static func _compare_candidates(a: Dictionary, b: Dictionary) -> bool:
	var a_vip := bool(a["is_vip"])
	var b_vip := bool(b["is_vip"])
	if a_vip != b_vip:
		return a_vip
	if a_vip and int(a["vip_order"]) != int(b["vip_order"]):
		return int(a["vip_order"]) < int(b["vip_order"])
	return float(a["dist"]) < float(b["dist"])


func _apply_chosen_to_slots(chosen: Array[Dictionary], dt: float) -> void:
	var assigned_slot := {}
	var used_slots: Array[bool] = []
	for _i in range(_slots.size()):
		used_slots.append(false)

	for ci in range(chosen.size()):
		var ckey := String(chosen[ci]["key"])
		for si in range(_slots.size()):
			if not used_slots[si] and String(_slots[si]["key"]) == ckey:
				used_slots[si] = true
				assigned_slot[ci] = si
				break

	for ci in range(chosen.size()):
		if assigned_slot.has(ci):
			continue
		for si in range(_slots.size()):
			if not used_slots[si]:
				used_slots[si] = true
				assigned_slot[ci] = si
				_slots[si]["alpha"] = 0.0
				break

	var fade_delta := dt * ALPHA_FADE_SPEED
	for si in range(_slots.size()):
		if not used_slots[si]:
			var s_panel := _slots[si]["panel"] as PanelContainer
			_slots[si]["key"] = ""
			_slots[si]["alpha"] = 0.0
			if s_panel != null:
				s_panel.visible = false
				s_panel.modulate = Color(1.0, 1.0, 1.0, 0.0)

	for ci in range(chosen.size()):
		if not assigned_slot.has(ci):
			continue
		var si: int = int(assigned_slot[ci])
		var cand: Dictionary = chosen[ci]
		var slot: Dictionary = _slots[si]
		var panel := slot["panel"] as PanelContainer
		var lbl := slot["label"] as Label
		var style := slot["style"] as StyleBoxFlat
		var is_vip := bool(cand["is_vip"])

		slot["key"] = String(cand["key"])
		var target_alpha := float(cand["target_alpha"])
		var cur_alpha := float(slot["alpha"])
		var next_alpha := move_toward(cur_alpha, target_alpha, fade_delta)
		slot["alpha"] = next_alpha

		if lbl != null:
			lbl.text = String(cand["text"])
			lbl.add_theme_color_override(
				"font_color",
				Color(1.0, 0.90, 0.48) if is_vip else Color(0.92, 0.96, 1.0),
			)
		if style != null:
			style.bg_color = PILL_BG_COLOR
			style.border_color = (
				Color(0.98, 0.84, 0.34, 0.55) if is_vip else Color(0.80, 0.88, 0.96, 0.22)
			)
		if panel != null:
			var min_sz := panel.get_combined_minimum_size()
			var pill_sz := Vector2(maxf(panel.size.x, min_sz.x), maxf(panel.size.y, min_sz.y))
			panel.position = (cand["screen_pos"] as Vector2) - pill_sz * 0.5
			panel.modulate = Color(1.0, 1.0, 1.0, next_alpha)
			panel.visible = next_alpha > 0.01


func _clear_all_slots() -> void:
	for slot in _slots:
		slot["key"] = ""
		slot["alpha"] = 0.0
		var panel := slot["panel"] as PanelContainer
		if panel != null:
			panel.visible = false
			panel.modulate = Color(1.0, 1.0, 1.0, 0.0)


func _ensure_pills() -> void:
	if not _slots.is_empty():
		return
	for i in range(MAX_VISIBLE_PILLS):
		var panel := PanelContainer.new()
		panel.name = "MountainPeakPill_%d" % i
		panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
		panel.visible = false

		var style := StyleBoxFlat.new()
		style.bg_color = PILL_BG_COLOR
		style.border_color = Color(0.80, 0.88, 0.96, 0.22)
		style.set_border_width_all(1)
		style.set_corner_radius_all(10)
		style.content_margin_left = 10.0
		style.content_margin_right = 10.0
		style.content_margin_top = 4.0
		style.content_margin_bottom = 4.0
		panel.add_theme_stylebox_override("panel", style)
		add_child(panel)

		var lbl := Label.new()
		lbl.name = "MountainPeakLabel_%d" % i
		lbl.add_theme_font_size_override("font_size", 13)
		lbl.add_theme_color_override("font_color", Color(0.92, 0.96, 1.0))
		lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
		panel.add_child(lbl)

		_slots.append({
			"panel": panel,
			"label": lbl,
			"style": style,
			"key": "",
			"alpha": 0.0,
		})


func _find_matching_peak_index(vp_name: String, vp_pos: Vector3) -> int:
	var lname := vp_name.to_lower()
	var best_idx := -1
	var best_dist := INF
	for i in range(_peaks.size()):
		var p := _peaks[i]
		var pname := String(p["name"]).to_lower()
		var dist := vp_pos.distance_to(p["pos"] as Vector3)
		if pname == lname and dist < best_dist:
			best_dist = dist
			best_idx = i
	if best_idx >= 0:
		return best_idx
	for i in range(_peaks.size()):
		var p := _peaks[i]
		var dist := vp_pos.distance_to(p["pos"] as Vector3)
		if dist <= 320.0 and dist < best_dist:
			best_dist = dist
			best_idx = i
	return best_idx


func _get_viewport_size(camera: Camera3D = null) -> Vector2:
	if camera != null and is_instance_valid(camera):
		var cam_vp := camera.get_viewport()
		if cam_vp != null:
			var cam_sz := cam_vp.get_visible_rect().size
			if cam_sz.x > 1.0 and cam_sz.y > 1.0:
				return cam_sz
	var vp := get_viewport()
	if vp != null:
		var sz := vp.get_visible_rect().size
		if sz.x > 1.0 and sz.y > 1.0:
			return sz
	return Vector2(1280.0, 720.0)


static func _extract_vec3(item: Dictionary) -> Variant:
	var raw: Variant = item.get("local", item.get("pos", item.get("position", null)))
	if raw is Vector3:
		return raw as Vector3
	if raw is Array and (raw as Array).size() >= 3:
		var arr := raw as Array
		return Vector3(float(arr[0]), float(arr[1]), float(arr[2]))
	return null
