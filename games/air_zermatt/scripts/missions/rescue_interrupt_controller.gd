class_name RescueInterruptController
extends Node3D
## Seeded emergency rescue pager interrupts & diegetic alpine beacon spawner (SPEC §9).
##
## Spawns a pulsing orange strobe + flat-shaded rising orange smoke plume at
## alpine cliff/crevasse/pass coordinates and handles player divert, standby AI
## crew scramble, explicit decline, and response-window timeout expiry.

signal pager_triggered(interrupt: Dictionary)
signal pager_resolved(resolution: String, result: Dictionary)
signal pager_timer_updated(remaining_s: float, interrupt_id: String)

const RESOLUTION_DIVERTED := "diverted"
const RESOLUTION_AI_DISPATCHED := "ai_dispatched"
const RESOLUTION_DECLINED := "declined"
const RESOLUTION_EXPIRED := "expired"

const DEFAULT_INITIAL_GRACE_S := 120.0
const DEFAULT_RESPONSE_WINDOW_S := 90.0
const DEFAULT_COOLDOWN_MIN_S := 180.0
const DEFAULT_COOLDOWN_MAX_S := 300.0
const DEFAULT_MAX_PER_SHIFT := 2
const NIGHT_HAZARD_BONUS_MULT := 1.5

const DIVERT_REP_BONUS := 4.0
const AI_RESCUE_REP_BONUS := 3.0
const DECLINE_REP_PENALTY := -8.0
const EXPIRE_REP_PENALTY := -8.0

const SMOKE_PUFF_COUNT := 8

@export var auto_step_timers: bool = true
@export var max_interrupts_per_shift: int = DEFAULT_MAX_PER_SHIFT

var _seed_value: int = 1
var _rng: RandomNumberGenerator = RandomNumberGenerator.new()
var _candidate_sites: Array[Dictionary] = []
var _heliport_pos: Vector3 = ProvingGroundBuilder.VALLEY_PAD_POS
var _heliport_name: String = "Valley Heliport"

var _active_interrupt: Dictionary = {}
var _cooldown_remaining_s: float = DEFAULT_INITIAL_GRACE_S
var _triggered_count: int = 0
var _beacon_time_s: float = 0.0

var _active_beacon: Node3D = null
var _strobe_mesh: MeshInstance3D = null
var _strobe_mat: StandardMaterial3D = null
var _strobe_light: OmniLight3D = null
var _smoke_puffs: Array[Dictionary] = []


func _ready() -> void:
	if _candidate_sites.is_empty():
		configure(_seed_value)
	set_process(true)


func _process(delta: float) -> void:
	if delta <= 0.0:
		return
	if _active_beacon != null and is_instance_valid(_active_beacon):
		step_beacon_animation(delta)
	if auto_step_timers and has_active_interrupt():
		step_timers(delta)


func configure(
	seed_value: int,
	landmarks: Array = [],
	heliport_pos: Vector3 = ProvingGroundBuilder.VALLEY_PAD_POS
) -> void:
	_seed_value = seed_value
	_rng = RandomNumberGenerator.new()
	_rng.seed = int(seed_value * 3571 + 17)
	_heliport_pos = heliport_pos

	var brand := BrandCatalog.load_default()
	_heliport_name = (
		brand.home_base_name
		if brand != null and not brand.home_base_name.is_empty()
		else "Valley Heliport"
	)

	_candidate_sites = _extract_emergency_sites(landmarks, heliport_pos)
	reset_shift_state()


func reset_shift_state() -> void:
	_clear_beacon()
	_active_interrupt.clear()
	_triggered_count = 0
	_cooldown_remaining_s = DEFAULT_INITIAL_GRACE_S


func has_active_interrupt() -> bool:
	return not _active_interrupt.is_empty()


func get_active_interrupt() -> Dictionary:
	return _active_interrupt.duplicate(true)


func get_active_beacon() -> Node3D:
	if _active_beacon != null and is_instance_valid(_active_beacon):
		return _active_beacon
	return null


func get_cooldown_remaining_s() -> float:
	return _cooldown_remaining_s


func get_triggered_count() -> int:
	return _triggered_count


func update_shift_time(
	dt_sim_s: float,
	shift_active: bool,
	rescue_reputation: float = 0.0
) -> Dictionary:
	if not shift_active or dt_sim_s <= 0.0:
		return {}

	if has_active_interrupt():
		step_timers(dt_sim_s)
		return get_active_interrupt()

	if _triggered_count >= max_interrupts_per_shift:
		return {}

	_cooldown_remaining_s -= dt_sim_s
	if _cooldown_remaining_s <= 0.0:
		_cooldown_remaining_s = _rng.randf_range(DEFAULT_COOLDOWN_MIN_S, DEFAULT_COOLDOWN_MAX_S)
		return trigger_interrupt({}, DEFAULT_RESPONSE_WINDOW_S, rescue_reputation)
	return {}


func trigger_interrupt(
	site_override: Dictionary = {},
	response_window_s: float = DEFAULT_RESPONSE_WINDOW_S,
	rescue_reputation: float = 0.0
) -> Dictionary:
	if has_active_interrupt():
		return {}

	var site := _pick_emergency_site(site_override)
	_triggered_count += 1
	var interrupt_id := "rescue_s%d_%02d" % [_seed_value, _triggered_count]
	var built := _build_emergency_contract(interrupt_id, site, rescue_reputation, 1.0, false)
	var contract: Dictionary = built["contract"]
	var target_pos: Vector3 = contract["target_pos"]
	var site_name := String(contract["site_name"])
	var site_kind := String(site.get("kind", "cliff"))
	var target_alt_m := float(contract["target_alt_m"])
	var base_payout := int(built["base_payout_chf"])
	var urgency_bonus := int(contract["urgency_bonus_chf"])
	var window_s := maxf(response_window_s, 1.0)

	_active_interrupt = {
		"interrupt_id": interrupt_id,
		"title": "EMERGENCY: %s" % site_name,
		"site_name": site_name,
		"site_kind": site_kind,
		"target_pos": target_pos,
		"target_alt_m": target_alt_m,
		"required_rig": ShiftContractBoard.RIG_SIDE_HOIST,
		"payload_kg": 180.0,
		"base_payout_chf": base_payout,
		"urgency_bonus_chf": urgency_bonus,
		"response_window_s": window_s,
		"remaining_s": window_s,
		"reputation_pillar": ShiftContractBoard.PILLAR_RESCUE,
		"briefing_text": contract["briefing_text"],
		"contract": contract,
	}

	_spawn_beacon(target_pos)
	var snapshot := get_active_interrupt()
	pager_triggered.emit(snapshot)
	return snapshot


func build_night_scramble_contract(
	rescue_reputation: float = 0.0,
	night_bonus_mult: float = NIGHT_HAZARD_BONUS_MULT,
	site_override: Dictionary = {}
) -> Dictionary:
	var site := _pick_emergency_site(site_override)
	var scramble_id := "night_scramble_s%d_%02d" % [_seed_value, _triggered_count + 1]
	var built := _build_emergency_contract(
		scramble_id, site, rescue_reputation, maxf(night_bonus_mult, 1.0), true
	)
	var contract: Dictionary = built["contract"]
	_spawn_beacon(contract["target_pos"] as Vector3)
	return contract


func _pick_emergency_site(site_override: Dictionary = {}) -> Dictionary:
	if _candidate_sites.is_empty():
		_candidate_sites = _extract_emergency_sites([], _heliport_pos)
	var site := site_override.duplicate(true)
	if site.is_empty():
		var idx := _rng.randi_range(0, _candidate_sites.size() - 1)
		site = _candidate_sites[idx].duplicate(true)
	return site


func _build_emergency_contract(
	contract_id: String,
	site: Dictionary,
	rescue_reputation: float,
	hazard_mult: float,
	is_night_scramble: bool
) -> Dictionary:
	var target_pos: Vector3 = site.get("pos", ProvingGroundBuilder.CLIFF_LEDGE_POS)
	var site_name := String(site.get("name", "Alpine Cliff Ledge"))
	var site_kind := String(site.get("kind", "cliff"))
	var target_alt_m := float(site.get("alt_m", target_pos.y))
	var rep_clamped := clampf(rescue_reputation, 0.0, 100.0)
	var base_payout := ShiftContractBoard.compute_scaled_payout(
		5400,
		rep_clamped,
		target_alt_m,
		_heliport_pos.y,
		Vector2(target_pos.x - _heliport_pos.x, target_pos.z - _heliport_pos.z).length()
	)
	var urgency_bonus := int(round((1400.0 + rep_clamped * 16.0) / 50.0)) * 50
	var total_payout := int(round(float(base_payout + urgency_bonus) * hazard_mult / 50.0)) * 50
	var title_prefix := "24H NIGHT SCRAMBLE" if is_night_scramble else "EMERGENCY RESCUE"
	var briefing := (
		"NIGHT SCRAMBLE (1.5x Hazard Bonus): Injured mountaineer on %s (%.0f m ASL, %s). "
		+ "Searchlight ON — spot orange strobe, hoist medic/stretcher, return to %s."
	) % [site_name, target_alt_m, site_kind, _heliport_name] if is_night_scramble else (
		"URGENT PAGER: Injured mountaineer on %s (%.0f m ASL, %s). "
		+ "Spot pulsing orange strobe & smoke, hoist medic/stretcher, return to %s."
	) % [site_name, target_alt_m, site_kind, _heliport_name]

	var contract := {
		"contract_id": contract_id,
		"job_type": ProvingJobs.JobType.SIDE_HOIST_RESCUE,
		"title": "%s: %s" % [title_prefix, site_name],
		"site_name": site_name,
		"target_pos": target_pos,
		"target_alt_m": target_alt_m,
		"pickup_pos": _heliport_pos + Vector3(7.5, 0.05, 7.5),
		"heliport_pos": _heliport_pos,
		"required_rig": ShiftContractBoard.RIG_SIDE_HOIST,
		"cable_length_m": 2.0,
		"payload_kg": 180.0,
		"base_payout_chf": total_payout,
		"urgency_bonus_chf": urgency_bonus,
		"night_hazard_bonus_mult": hazard_mult,
		"is_night_scramble": is_night_scramble,
		"reputation_pillar": ShiftContractBoard.PILLAR_RESCUE,
		"tier": ShiftContractBoard.compute_tier_for_reputation(rep_clamped),
		"difficulty": "night_emergency" if is_night_scramble else "emergency",
		"is_emergency_divert": not is_night_scramble,
		"briefing_text": briefing,
		"status": ShiftContractBoard.STATUS_AVAILABLE,
	}
	return {"contract": contract, "base_payout_chf": base_payout}


func step_timers(dt: float) -> void:
	if not has_active_interrupt() or dt <= 0.0:
		return
	var remaining := float(_active_interrupt.get("remaining_s", 0.0)) - dt
	_active_interrupt["remaining_s"] = maxf(remaining, 0.0)
	pager_timer_updated.emit(
		float(_active_interrupt["remaining_s"]),
		String(_active_interrupt["interrupt_id"])
	)
	if remaining <= 0.0:
		_expire_interrupt()


func accept_divert() -> Dictionary:
	if not has_active_interrupt():
		return {"ok": false, "reason": "No active rescue interrupt."}

	var snapshot := get_active_interrupt()
	var base_payout := int(snapshot.get("base_payout_chf", 5400))
	var urgency_bonus := int(snapshot.get("urgency_bonus_chf", 1400))
	var result := {
		"ok": true,
		"resolution": RESOLUTION_DIVERTED,
		"interrupt_id": String(snapshot["interrupt_id"]),
		"site_name": String(snapshot["site_name"]),
		"target_pos": snapshot["target_pos"],
		"base_payout_chf": base_payout,
		"urgency_bonus_chf": urgency_bonus,
		"total_payout_chf": base_payout + urgency_bonus,
		"reputation_pillar": ShiftContractBoard.PILLAR_RESCUE,
		"reputation_delta": DIVERT_REP_BONUS,
		"contract": (snapshot["contract"] as Dictionary).duplicate(true),
	}
	_clear_interrupt_state()
	pager_resolved.emit(RESOLUTION_DIVERTED, result)
	return result


func dispatch_ai_crew(has_standby_crew: bool, crew_label: String = "") -> Dictionary:
	if not has_active_interrupt():
		return {"ok": false, "reason": "No active rescue interrupt."}

	if not has_standby_crew:
		# Do NOT consume the interrupt or clear beacon so player can still divert or decline.
		return {
			"ok": false,
			"reason": "No standby AI rescue crew available.",
			"interrupt_id": String(_active_interrupt["interrupt_id"]),
		}

	var snapshot := get_active_interrupt()
	var base_payout := int(snapshot.get("base_payout_chf", 5400))
	var standby_payout := int(round(float(base_payout) * 0.65 / 50.0)) * 50
	var resolved_crew := crew_label if not crew_label.is_empty() else "Standby Rescue Crew"
	var result := {
		"ok": true,
		"resolution": RESOLUTION_AI_DISPATCHED,
		"interrupt_id": String(snapshot["interrupt_id"]),
		"site_name": String(snapshot["site_name"]),
		"crew_label": resolved_crew,
		"payout_chf": standby_payout,
		"reputation_pillar": ShiftContractBoard.PILLAR_RESCUE,
		"reputation_delta": AI_RESCUE_REP_BONUS,
	}
	_clear_interrupt_state()
	pager_resolved.emit(RESOLUTION_AI_DISPATCHED, result)
	return result


func decline_interrupt() -> Dictionary:
	if not has_active_interrupt():
		return {"ok": false, "reason": "No active rescue interrupt."}

	var snapshot := get_active_interrupt()
	var result := {
		"ok": true,
		"resolution": RESOLUTION_DECLINED,
		"interrupt_id": String(snapshot["interrupt_id"]),
		"site_name": String(snapshot["site_name"]),
		"payout_chf": 0,
		"reputation_pillar": ShiftContractBoard.PILLAR_RESCUE,
		"reputation_delta": DECLINE_REP_PENALTY,
	}
	_clear_interrupt_state()
	pager_resolved.emit(RESOLUTION_DECLINED, result)
	return result


func step_beacon_animation(delta: float) -> void:
	_beacon_time_s += delta
	if _strobe_mesh != null and is_instance_valid(_strobe_mesh):
		var pulse := 0.2 + 0.8 * maxf(sin(_beacon_time_s * 7.5), 0.0)
		_strobe_mesh.scale = Vector3.ONE * (0.75 + 0.65 * pulse)
		if _strobe_mat != null:
			_strobe_mat.emission_energy_multiplier = 1.2 + 5.5 * pulse
		if _strobe_light != null and is_instance_valid(_strobe_light):
			_strobe_light.light_energy = 0.5 + 6.0 * pulse

	for puff_entry in _smoke_puffs:
		var mesh_inst: MeshInstance3D = puff_entry["node"]
		if mesh_inst == null or not is_instance_valid(mesh_inst):
			continue
		var phase := float(puff_entry["phase"])
		var life := fmod(phase + _beacon_time_s * 0.32, 1.0)
		var drift_x := float(puff_entry["drift_x"])
		var drift_z := float(puff_entry["drift_z"])
		mesh_inst.position = Vector3(
			life * 4.2 + sin(_beacon_time_s * 1.4 + phase * TAU) * 0.45 + drift_x * life,
			0.45 + life * 19.5,
			drift_z * life + cos(_beacon_time_s * 1.1 + phase * TAU) * 0.35
		)
		var puff_scale := 0.45 + life * 1.65
		mesh_inst.scale = Vector3.ONE * puff_scale
		mesh_inst.rotation.y = phase * TAU + _beacon_time_s * 0.7


func _expire_interrupt() -> void:
	var snapshot := get_active_interrupt()
	var result := {
		"ok": true,
		"resolution": RESOLUTION_EXPIRED,
		"expired": true,
		"interrupt_id": String(snapshot.get("interrupt_id", "")),
		"site_name": String(snapshot.get("site_name", "")),
		"payout_chf": 0,
		"reputation_pillar": ShiftContractBoard.PILLAR_RESCUE,
		"reputation_delta": EXPIRE_REP_PENALTY,
	}
	_clear_interrupt_state()
	pager_resolved.emit(RESOLUTION_EXPIRED, result)


func _clear_interrupt_state() -> void:
	_active_interrupt.clear()
	_clear_beacon()


func _spawn_beacon(target_pos: Vector3) -> void:
	_clear_beacon()
	_beacon_time_s = 0.0

	var beacon := Node3D.new()
	beacon.name = "EmergencyRescueBeacon"
	beacon.position = target_pos
	add_child(beacon)
	_active_beacon = beacon

	# Procedural flat-shaded strobe canister + emitter cube
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_smooth_group(-1)
	LoadMeshBuilder._add_box(
		st,
		Vector3(0.0, 0.25, 0.0),
		Vector3(0.45, 0.5, 0.45),
		Color(0.98, 0.40, 0.06)
	)
	st.generate_normals()
	var strobe_mesh_res := st.commit()

	var smat := StandardMaterial3D.new()
	smat.vertex_color_use_as_albedo = true
	smat.vertex_color_is_srgb = true
	smat.emission_enabled = true
	smat.emission = Color(1.0, 0.42, 0.08)
	smat.emission_energy_multiplier = 4.0
	strobe_mesh_res.surface_set_material(0, smat)
	_strobe_mat = smat

	var strobe_inst := MeshInstance3D.new()
	strobe_inst.name = "EmergencyStrobe"
	strobe_inst.mesh = strobe_mesh_res
	beacon.add_child(strobe_inst)
	_strobe_mesh = strobe_inst

	var light := OmniLight3D.new()
	light.name = "EmergencyStrobeLight"
	light.position = Vector3(0.0, 0.9, 0.0)
	light.light_color = Color(1.0, 0.44, 0.1)
	light.omni_range = 48.0
	light.light_energy = 4.5
	beacon.add_child(light)
	_strobe_light = light

	# Procedural flat-shaded rising orange smoke plume puffs
	var plume_root := Node3D.new()
	plume_root.name = "EmergencySmokePlume"
	beacon.add_child(plume_root)

	var puff_st := SurfaceTool.new()
	puff_st.begin(Mesh.PRIMITIVE_TRIANGLES)
	puff_st.set_smooth_group(-1)
	LoadMeshBuilder._add_box(
		puff_st,
		Vector3.ZERO,
		Vector3(0.95, 0.78, 0.95),
		Color(0.98, 0.44, 0.09)
	)
	LoadMeshBuilder._add_box(
		puff_st,
		Vector3(0.28, 0.22, -0.18),
		Vector3(0.62, 0.56, 0.62),
		Color(1.0, 0.54, 0.16)
	)
	puff_st.generate_normals()
	var puff_mesh := puff_st.commit()

	var puff_mat := StandardMaterial3D.new()
	puff_mat.vertex_color_use_as_albedo = true
	puff_mat.vertex_color_is_srgb = true
	puff_mat.roughness = 0.92
	puff_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	puff_mat.albedo_color = Color(1.0, 1.0, 1.0, 0.78)
	puff_mesh.surface_set_material(0, puff_mat)

	for i in range(SMOKE_PUFF_COUNT):
		var puff := MeshInstance3D.new()
		puff.name = "SmokePuff_%d" % i
		puff.mesh = puff_mesh
		plume_root.add_child(puff)
		_smoke_puffs.append({
			"node": puff,
			"phase": float(i) / float(SMOKE_PUFF_COUNT),
			"drift_x": _rng.randf_range(-1.2, 1.6),
			"drift_z": _rng.randf_range(-1.2, 1.2),
		})
	step_beacon_animation(0.05)


func _clear_beacon() -> void:
	_strobe_mesh = null
	_strobe_mat = null
	_strobe_light = null
	_smoke_puffs.clear()
	if _active_beacon != null and is_instance_valid(_active_beacon):
		_active_beacon.visible = false
		if _active_beacon.is_inside_tree():
			_active_beacon.queue_free()
		else:
			_active_beacon.free()
	_active_beacon = null


func _extract_emergency_sites(landmarks: Array, heliport_pos: Vector3) -> Array[Dictionary]:
	var sites: Array[Dictionary] = []
	for raw_lm in landmarks:
		if not (raw_lm is Dictionary):
			continue
		var lm: Dictionary = raw_lm
		var kind := String(lm.get("kind", "")).to_lower()
		if not (kind in ["pass", "peak", "hut"]):
			continue
		var raw_pos: Variant = lm.get("local", lm.get("position", lm.get("pos", Vector3.ZERO)))
		var pos := Vector3.ZERO
		if raw_pos is Vector3:
			pos = raw_pos as Vector3
		elif raw_pos is Array and (raw_pos as Array).size() >= 3:
			var arr := raw_pos as Array
			pos = Vector3(float(arr[0]), float(arr[1]), float(arr[2]))
		if Vector2(pos.x - heliport_pos.x, pos.z - heliport_pos.z).length() < 400.0:
			continue
		var site_kind := "crevasse" if pos.y >= 3000.0 else ("pass" if kind == "pass" else "cliff")
		sites.append({
			"name": String(lm.get("name", "Alpine Ledge")),
			"kind": site_kind,
			"pos": pos,
			"alt_m": float(lm.get("elevation_m", lm.get("alt_m", pos.y))),
		})

	if sites.is_empty():
		sites = [
			{
				"name": "Cliff Rescue Ledge",
				"kind": "cliff",
				"pos": ProvingGroundBuilder.CLIFF_LEDGE_POS,
				"alt_m": ProvingGroundBuilder.CLIFF_ALT,
			},
			{
				"name": "High Glacier Crevasse",
				"kind": "crevasse",
				"pos": Vector3(240.0, 3050.0, -760.0),
				"alt_m": 3050.0,
			},
			{
				"name": "High Alpine Pass",
				"kind": "pass",
				"pos": ProvingGroundBuilder.RIDGE_PAD_POS + Vector3(-120.0, 40.0, 90.0),
				"alt_m": ProvingGroundBuilder.RIDGE_ALT + 40.0,
			},
		]
	return sites
