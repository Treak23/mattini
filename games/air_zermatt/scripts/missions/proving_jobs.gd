class_name ProvingJobs
extends Node
## State machines and scoring for all 4 Air Zermatt job prototypes.
##
## 1. VIP Sightseeing Tour (comfort G-load & bank-rate across viewpoints)
## 2. Alpine Hut Supply Sling (valley -> 3,300 m ridge pad weight/power delivery)
## 3. High-Alpine Construction Longline (25 m belly line into tight ridge collar)
## 4. Cliff & Crevasse Side-Hoist Rescue (0-50 m side hoist beside 2,800 m smoke)
## 5. Heli-Ski Summit Drop (comfort-scored flight -> >= 2,800 m ridge low hover)
## 6. Avalanche-Control Charge Drop (belly charge canister -> ridge blast ring)

signal job_started(job_type: int, title: String)
signal stage_changed(stage_name: String, instruction: String)
signal radio_message(message: String)
signal avalanche_detonated(blast_pos: Vector3)
signal job_completed(job_type: int, summary: Dictionary)
signal job_failed(job_type: int, reason: String, summary: Dictionary)

enum JobType {
	VIP_SIGHTSEEING = 1,
	HUT_SUPPLY = 2,
	CONSTRUCTION_LONGLINE = 3,
	SIDE_HOIST_RESCUE = 4,
	HELI_SKI_DROP = 5,
	AVALANCHE_CONTROL = 6,
}

enum JobStatus {
	IDLE,
	ACTIVE,
	COMPLETED,
	FAILED,
}

const BOARD_CABLE_MAX_M: float = 1.8
const LANDING_RADIUS_M: float = 28.0
const LANDING_SPEED_MAX_MPS: float = 1.6
const LANDING_AGL_MAX_M: float = 1.8
const HELI_SKI_MIN_ELEV_M: float = 2800.0
const HELI_SKI_RADIUS_M: float = 24.0
const HELI_SKI_AGL_MAX_M: float = 2.2
const HELI_SKI_SPEED_MAX_MPS: float = 1.6
const HELI_SKI_DWELL_S: float = 2.0
const AVALANCHE_RADIUS_M: float = 22.0
const AVALANCHE_MIN_HEIGHT_M: float = 8.0
const AVALANCHE_MAX_HEIGHT_M: float = 40.0

var damage_tracker: DamageTracker = DamageTracker.new()
var active_job: int = 0
var status: JobStatus = JobStatus.IDLE
var stage: String = "IDLE"
var instruction: String = ""
var elapsed_s: float = 0.0
var comfort_score: float = 100.0
var current_waypoint_idx: int = 0
var viewpoint_dwell_s: float = 0.0
var ski_drop_dwell_s: float = 0.0
var board_timer_s: float = 0.0
var load_hooked: bool = false
var load_delivered: bool = false
var charge_detonated: bool = false
var patient_boarded: bool = false
var active_rig_required: String = "none"
var required_cable_length_m: float = 0.0
var base_payout_chf: int = 0

var valley_pad_pos: Vector3 = Vector3(0.0, 1620.0, 0.0)
var hut_pad_pos: Vector3 = Vector3(1100.0, 3300.0, -900.0)
var construction_pickup_pos: Vector3 = Vector3(18.0, 1620.0, 18.0)
var construction_collar_pos: Vector3 = Vector3(1120.0, 3300.0, -860.0)
var rescue_cliff_pos: Vector3 = Vector3(-650.0, 2800.0, -450.0)
var heli_ski_drop_pos: Vector3 = Vector3(560.0, 3300.0, -680.0)
var avalanche_blast_pos: Vector3 = Vector3(520.0, 3260.0, -740.0)
var vip_viewpoints: Array[Dictionary] = [
	{"name": "North Ridge Overlook", "pos": Vector3(-500.0, 2750.0, -350.0), "radius_m": 180.0},
	{"name": "Glacier Crevasse Face", "pos": Vector3(200.0, 2950.0, -750.0), "radius_m": 180.0},
	{"name": "High Alpine Summit", "pos": Vector3(1050.0, 3420.0, -900.0), "radius_m": 180.0},
]

var _pickup_hover_zone: HoverZone = null
var _drop_hover_zone: HoverZone = null
var _comfort_warn_cooldown_s: float = 0.0
var _ski_disembark_announced: bool = false
var _avalanche_zone_announced: bool = false


func configure_zones(pickup_zone: HoverZone, drop_zone: HoverZone) -> void:
	_pickup_hover_zone = pickup_zone
	_drop_hover_zone = drop_zone


func start_job(job_type: JobType) -> void:
	damage_tracker.reset()
	active_job = job_type
	status = JobStatus.ACTIVE
	elapsed_s = 0.0
	comfort_score = 100.0
	current_waypoint_idx = 0
	viewpoint_dwell_s = 0.0
	ski_drop_dwell_s = 0.0
	board_timer_s = 0.0
	load_hooked = false
	load_delivered = false
	charge_detonated = false
	patient_boarded = false
	_comfort_warn_cooldown_s = 0.0
	_ski_disembark_announced = false
	_avalanche_zone_announced = false

	match job_type:
		JobType.VIP_SIGHTSEEING:
			active_rig_required = "none"
			required_cable_length_m = 0.0
			base_payout_chf = 1800
			_set_stage(
				"SCENIC_TOUR",
				"Fly smooth toward %s (keep G-load & bank gentle)." % _vp_name(0)
			)
			radio_message.emit(
				"Dispatch: VIP guests aboard. Smooth climb toward %s." % _vp_name(0)
			)
		JobType.HUT_SUPPLY:
			active_rig_required = "belly"
			required_cable_length_m = 16.0
			base_payout_chf = 2600
			_set_stage(
				"PICKUP_HOOK",
				"Hover over Valley Supply Net (350 kg) within 2 m to hook."
			)
			radio_message.emit(
				"Ground Crew: Supply net 350 kg ready on staging pad. Hover in for hookup."
			)
		JobType.CONSTRUCTION_LONGLINE:
			active_rig_required = "belly"
			required_cable_length_m = 25.0
			base_payout_chf = 4200
			_set_stage(
				"PICKUP_HOOK",
				"Rig 25 m longline and hover over Steel Lift Tower (800 kg)."
			)
			radio_message.emit(
				"Site Lead: 800 kg steel tower rigged for 25 m longline. Watch ridge crosswind."
			)
		JobType.SIDE_HOIST_RESCUE:
			active_rig_required = "side_hoist"
			required_cable_length_m = 2.0
			base_payout_chf = 5400
			load_hooked = true
			_set_stage(
				"TRANSIT_TO_RESCUE",
				"Fly to orange smoke at 2,800 m cliff; lower medic via Side Hoist."
			)
			radio_message.emit(
				"Air Rescue: Climber injured on 2,800 m ledge! Spot orange smoke and hoist medic."
			)
		JobType.HELI_SKI_DROP:
			active_rig_required = "none"
			required_cable_length_m = 0.0
			base_payout_chf = 3400
			_set_stage(
				"TRANSIT_TO_SUMMIT",
				"Fly skiers smoothly to >= 2,800 m ridge drop zone and hold low hover."
			)
			radio_message.emit(
				"Dispatch: Heli-ski party aboard. Smooth climb to high-alpine summit drop."
			)
		JobType.AVALANCHE_CONTROL:
			active_rig_required = "belly"
			required_cable_length_m = 14.0
			base_payout_chf = 4600
			_set_stage(
				"PICKUP_HOOK",
				"Hover over orange Avalanche Charge Canister (120 kg) within 2 m to hook."
			)
			radio_message.emit(
				"Patrol Lead: 120 kg avalanche charge armed on pad. Hook via belly sling."
			)

	job_started.emit(job_type, get_job_title(job_type))


func reset_job() -> void:
	damage_tracker.reset()
	active_job = 0
	status = JobStatus.IDLE
	stage = "IDLE"
	instruction = ""
	elapsed_s = 0.0
	comfort_score = 100.0
	current_waypoint_idx = 0
	viewpoint_dwell_s = 0.0
	ski_drop_dwell_s = 0.0
	board_timer_s = 0.0
	load_hooked = false
	load_delivered = false
	charge_detonated = false
	patient_boarded = false
	active_rig_required = "none"
	required_cable_length_m = 0.0
	base_payout_chf = 0
	_comfort_warn_cooldown_s = 0.0
	_ski_disembark_announced = false
	_avalanche_zone_announced = false


func get_job_title(job_type: int) -> String:
	const TITLES := {
		JobType.VIP_SIGHTSEEING: "1. VIP Sightseeing Tour",
		JobType.HUT_SUPPLY: "2. Alpine Hut Supply Sling",
		JobType.CONSTRUCTION_LONGLINE: "3. High-Alpine Construction Longline",
		JobType.SIDE_HOIST_RESCUE: "4. Cliff & Crevasse Side-Hoist Rescue",
		JobType.HELI_SKI_DROP: "5. Heli-Ski Summit Drop",
		JobType.AVALANCHE_CONTROL: "6. Avalanche-Control Charge Drop",
	}
	return String(TITLES.get(job_type, "Free Flight"))


func notify_load_hooked() -> void:
	if status != JobStatus.ACTIVE:
		return
	load_hooked = true
	if active_job == JobType.HUT_SUPPLY and stage == "PICKUP_HOOK":
		_set_stage(
			"DELIVER_CARGO",
			"Climb to 3,300 m ridge hut pad; stabilize net inside drop zone."
		)
		radio_message.emit("Ground Crew: Supply net hooked! Watch power margin climbing to 3,300 m.")
	elif active_job == JobType.CONSTRUCTION_LONGLINE and stage == "PICKUP_HOOK":
		_set_stage(
			"DELIVER_CARGO",
			"Fly 25 m longline to ridge construction collar in crosswind."
		)
		radio_message.emit("Site Lead: Tower airborne! Line up with the ridge collar.")
	elif active_job == JobType.AVALANCHE_CONTROL and stage == "PICKUP_HOOK":
		_set_stage(
			"TRANSIT_TO_BLAST_ZONE",
			"Fly charge 8-40 m over high-ridge cornice blast zone."
		)
		radio_message.emit(
			"Patrol Lead: Charge hooked! Climb to cornice blast zone (8-40 m clearance)."
		)


func notify_load_unhooked(load_pos: Vector3) -> void:
	if status != JobStatus.ACTIVE:
		return
	load_hooked = false
	if active_job in [JobType.HUT_SUPPLY, JobType.CONSTRUCTION_LONGLINE]:
		var target := (
			hut_pad_pos
			if active_job == JobType.HUT_SUPPLY
			else construction_collar_pos
		)
		var horiz := Vector2(load_pos.x - target.x, load_pos.z - target.z).length()
		var vert := absf(load_pos.y - target.y)
		if stage == "UNHOOK_AT_DROP" or (horiz <= 3.5 and vert <= 4.0):
			load_delivered = true
			_complete_job("Load placed cleanly on target!")
		else:
			radio_message.emit("Ground Crew: Load unhooked off-target! Re-hook to finish delivery.")
			_set_stage("PICKUP_HOOK", "Re-hook load and bring it to the target zone.")
	elif active_job == JobType.AVALANCHE_CONTROL:
		var blast_horiz := Vector2(
			load_pos.x - avalanche_blast_pos.x,
			load_pos.z - avalanche_blast_pos.z
		).length()
		var blast_vert := absf(load_pos.y - avalanche_blast_pos.y)
		if stage == "DROP_CHARGE" or (blast_horiz <= AVALANCHE_RADIUS_M and blast_vert <= 45.0):
			charge_detonated = true
			load_delivered = true
			avalanche_detonated.emit(avalanche_blast_pos)
			_set_stage(
				"RETURN_TO_BASE",
				"Charge detonated! Return and land smoothly at valley pad."
			)
			radio_message.emit(
				"Patrol Lead: Boom! Clean snow-plume blast on the cornice! Return to valley pad."
			)
		else:
			radio_message.emit(
				"Patrol Lead: Charge released off-target! Re-hook and fly to cornice."
			)
			_set_stage("PICKUP_HOOK", "Re-hook avalanche charge and bring it to the cornice.")


func notify_load_jettisoned() -> void:
	if status != JobStatus.ACTIVE:
		return
	load_hooked = false
	damage_tracker.record_cargo_jettison()
	_fail_job("Emergency load jettisoned — cargo lost.")


func notify_rotor_strike(part: String = "main_rotor", speed_mps: float = 6.0) -> void:
	damage_tracker.record_rotor_strike(part, speed_mps)
	if status == JobStatus.ACTIVE:
		_fail_job("Rotor strike (%s)! Aircraft grounded for repair." % part)


func update_job(dt: float, telemetry: Dictionary) -> Dictionary:
	## Step the active job state machine using helicopter & winch telemetry.
	if status != JobStatus.ACTIVE or dt <= 0.0:
		return get_state()

	elapsed_s += dt
	_comfort_warn_cooldown_s = maxf(_comfort_warn_cooldown_s - dt, 0.0)

	if damage_tracker.crashed or damage_tracker.rotor_struck:
		_fail_job("Aircraft damaged beyond flight limits.")
		return get_state()

	var heli_pos: Vector3 = telemetry.get("heli_pos", Vector3.ZERO)
	var heli_vel: Vector3 = telemetry.get("heli_vel", Vector3.ZERO)
	var heli_basis: Basis = telemetry.get("heli_basis", Basis.IDENTITY)
	var agl_m: float = float(telemetry.get("agl_m", 10.0))
	var g_load: float = float(telemetry.get("g_load", 1.0))
	var bank_rate_deg_s: float = float(telemetry.get("bank_rate_deg_s", 0.0))
	var probe_pos: Vector3 = telemetry.get("probe_pos", heli_pos)
	var probe_vel: Vector3 = telemetry.get("probe_vel", heli_vel)
	var cable_len_m: float = float(telemetry.get("cable_len_m", 0.0))

	match active_job:
		JobType.VIP_SIGHTSEEING:
			_step_vip(dt, heli_pos, heli_vel, agl_m, g_load, bank_rate_deg_s)
		JobType.HUT_SUPPLY:
			_step_sling_job(dt, probe_pos, probe_vel, heli_basis, hut_pad_pos)
		JobType.CONSTRUCTION_LONGLINE:
			_step_sling_job(dt, probe_pos, probe_vel, heli_basis, construction_collar_pos)
		JobType.SIDE_HOIST_RESCUE:
			_step_rescue(
				dt,
				heli_pos,
				heli_vel,
				heli_basis,
				agl_m,
				g_load,
				bank_rate_deg_s,
				probe_pos,
				probe_vel,
				cable_len_m
			)
		JobType.HELI_SKI_DROP:
			_step_heli_ski(dt, heli_pos, heli_vel, agl_m, g_load, bank_rate_deg_s)
		JobType.AVALANCHE_CONTROL:
			_step_avalanche(
				dt,
				heli_pos,
				heli_vel,
				agl_m,
				telemetry.has("agl_m"),
				probe_pos,
				probe_vel,
				heli_basis
			)

	return get_state()


func get_active_target_position() -> Vector3:
	var target := valley_pad_pos
	match active_job:
		JobType.VIP_SIGHTSEEING:
			if stage == "SCENIC_TOUR" and current_waypoint_idx < vip_viewpoints.size():
				target = vip_viewpoints[current_waypoint_idx]["pos"]
		JobType.HUT_SUPPLY:
			target = construction_pickup_pos if stage == "PICKUP_HOOK" else hut_pad_pos
		JobType.CONSTRUCTION_LONGLINE:
			target = (
				construction_pickup_pos
				if stage == "PICKUP_HOOK"
				else construction_collar_pos
			)
		JobType.SIDE_HOIST_RESCUE:
			if stage in ["TRANSIT_TO_RESCUE", "LOWER_MEDIC", "HOIST_PATIENT"]:
				target = rescue_cliff_pos
		JobType.HELI_SKI_DROP:
			target = heli_ski_drop_pos
		JobType.AVALANCHE_CONTROL:
			if stage == "PICKUP_HOOK":
				target = construction_pickup_pos
			elif stage in ["TRANSIT_TO_BLAST_ZONE", "DROP_CHARGE"]:
				target = avalanche_blast_pos
	return target


func get_state() -> Dictionary:
	return {
		"job_type": active_job,
		"title": get_job_title(active_job),
		"status": status,
		"stage": stage,
		"instruction": instruction,
		"elapsed_s": elapsed_s,
		"comfort_score": comfort_score,
		"waypoint_idx": current_waypoint_idx,
		"ski_drop_dwell_s": ski_drop_dwell_s,
		"load_hooked": load_hooked,
		"load_delivered": load_delivered,
		"charge_detonated": charge_detonated,
		"patient_boarded": patient_boarded,
		"target_pos": get_active_target_position(),
		"damage": damage_tracker.get_summary(),
	}


func _step_vip(
	dt: float,
	heli_pos: Vector3,
	heli_vel: Vector3,
	agl_m: float,
	g_load: float,
	bank_rate_deg_s: float
) -> void:
	_update_comfort(dt, g_load, bank_rate_deg_s, "VIP guests feel every bump — fly smoother.")
	if stage == "SCENIC_TOUR":
		var vp := vip_viewpoints[current_waypoint_idx]
		var dist := heli_pos.distance_to(vp["pos"])
		if dist <= float(vp.get("radius_m", 180.0)):
			viewpoint_dwell_s += dt
			if viewpoint_dwell_s >= 1.5:
				viewpoint_dwell_s = 0.0
				current_waypoint_idx += 1
				if current_waypoint_idx >= vip_viewpoints.size():
					_set_stage("RETURN_TO_BASE", "Return and land smoothly at Zermatt Valley Pad.")
					radio_message.emit("VIP: Unforgettable views! Take us back to Zermatt Heliport.")
				else:
					var next_name := _vp_name(current_waypoint_idx)
					_set_stage("SCENIC_TOUR", "Proceed smoothly to %s." % next_name)
					radio_message.emit("Co-Pilot: Guests got great photos. Next up: %s." % next_name)
	elif stage == "RETURN_TO_BASE":
		if _is_landed_at_valley(heli_pos, heli_vel, agl_m):
			_complete_job("VIP charter landed smoothly at Zermatt Heliport!")


func _step_sling_job(
	dt: float,
	probe_pos: Vector3,
	probe_vel: Vector3,
	heli_basis: Basis,
	drop_target: Vector3
) -> void:
	if stage == "PICKUP_HOOK":
		if _pickup_hover_zone != null:
			var res := _pickup_hover_zone.update_probe(dt, probe_pos, probe_vel, heli_basis)
			if bool(res.get("completed", false)):
				notify_load_hooked()
	elif stage == "DELIVER_CARGO":
		if _drop_hover_zone != null:
			var res := _drop_hover_zone.update_probe(dt, probe_pos, probe_vel, heli_basis)
			if bool(res.get("completed", false)):
				_set_stage(
					"UNHOOK_AT_DROP",
					"Hold steady and tap Space/South to release load!"
				)
				radio_message.emit("Ground Crew: On target! Release the hook!")
		else:
			var dist := Vector2(probe_pos.x - drop_target.x, probe_pos.z - drop_target.z).length()
			if dist <= 2.0 and probe_vel.length() < 1.5:
				_set_stage("UNHOOK_AT_DROP", "Tap Space/South to release load!")


func _step_rescue(
	dt: float,
	heli_pos: Vector3,
	heli_vel: Vector3,
	heli_basis: Basis,
	agl_m: float,
	g_load: float,
	bank_rate_deg_s: float,
	probe_pos: Vector3,
	probe_vel: Vector3,
	cable_len_m: float
) -> void:
	if stage == "TRANSIT_TO_RESCUE":
		var horiz := Vector2(
			heli_pos.x - rescue_cliff_pos.x,
			heli_pos.z - rescue_cliff_pos.z
		).length()
		if horiz <= 65.0:
			_set_stage(
				"LOWER_MEDIC",
				"Hover beside 2,800 m ledge; reel Side Hoist down to smoke flare."
			)
			radio_message.emit("Medic: Smoke spotted! Hold hover clearance and reel me down.")
	elif stage == "LOWER_MEDIC":
		if _drop_hover_zone != null:
			var res := _drop_hover_zone.update_probe(dt, probe_pos, probe_vel, heli_basis)
			if bool(res.get("completed", false)):
				_set_stage(
					"HOIST_PATIENT",
					"Patient secured! Reel Side Hoist up to cabin door."
				)
				radio_message.emit("Medic: Patient strapped in! Reel us up to the skid!")
	elif stage == "HOIST_PATIENT":
		if cable_len_m <= BOARD_CABLE_MAX_M:
			board_timer_s += dt
			if board_timer_s >= 0.8:
				patient_boarded = true
				_set_stage(
					"TRANSIT_TO_HOSPITAL",
					"Patient aboard! Fly smoothly to Zermatt ambulance pad."
				)
				radio_message.emit(
					"Medic: Patient aboard cabin! Smooth flight back to valley ambulance pad."
				)
		else:
			board_timer_s = maxf(board_timer_s - dt, 0.0)
	elif stage == "TRANSIT_TO_HOSPITAL":
		_update_comfort(dt, g_load, bank_rate_deg_s, "Keep G-loads gentle for the patient!")
		if _is_landed_at_valley(heli_pos, heli_vel, agl_m):
			_complete_job("Patient delivered safely to Zermatt ambulance pad!")


func _step_heli_ski(
	dt: float,
	heli_pos: Vector3,
	heli_vel: Vector3,
	agl_m: float,
	g_load: float,
	bank_rate_deg_s: float
) -> void:
	_update_comfort(dt, g_load, bank_rate_deg_s, "Skiers feel every bump — fly smoother.")
	var horiz := Vector2(
		heli_pos.x - heli_ski_drop_pos.x,
		heli_pos.z - heli_ski_drop_pos.z
	).length()
	if stage == "TRANSIT_TO_SUMMIT" and horiz <= 90.0:
		_set_stage(
			"DISEMBARK_SKIERS",
			"Hold low hover (AGL <= 2.2 m, <= 1.6 m/s) within 24 m for 2.0 s."
		)
		radio_message.emit(
			"Lead Guide: Drop zone in sight! Hold steady low hover or light skid touch."
		)
	if stage == "DISEMBARK_SKIERS":
		var high_enough := heli_ski_drop_pos.y >= HELI_SKI_MIN_ELEV_M
		if (
			high_enough
			and horiz <= HELI_SKI_RADIUS_M
			and agl_m <= HELI_SKI_AGL_MAX_M
			and heli_vel.length() <= HELI_SKI_SPEED_MAX_MPS
		):
			if not _ski_disembark_announced:
				_ski_disembark_announced = true
				radio_message.emit("Lead Guide: Skis off! Hold steady while guests step out.")
			ski_drop_dwell_s += dt
			if ski_drop_dwell_s >= HELI_SKI_DWELL_S:
				radio_message.emit(
					"Lead Guide: All skiers clear on the ridge! Enjoy the run!"
				)
				_complete_job("Heli-ski party dropped cleanly at high-alpine summit!")
		else:
			ski_drop_dwell_s = maxf(ski_drop_dwell_s - dt * 1.5, 0.0)


func _step_avalanche(
	dt: float,
	heli_pos: Vector3,
	heli_vel: Vector3,
	agl_m: float,
	has_agl: bool,
	probe_pos: Vector3,
	probe_vel: Vector3,
	heli_basis: Basis
) -> void:
	if stage == "PICKUP_HOOK":
		if _pickup_hover_zone != null:
			var res := _pickup_hover_zone.update_probe(dt, probe_pos, probe_vel, heli_basis)
			if bool(res.get("completed", false)):
				notify_load_hooked()
	elif stage == "TRANSIT_TO_BLAST_ZONE":
		var horiz := Vector2(
			heli_pos.x - avalanche_blast_pos.x,
			heli_pos.z - avalanche_blast_pos.z
		).length()
		var rel_h := heli_pos.y - avalanche_blast_pos.y
		var height_ok := (
			(rel_h >= AVALANCHE_MIN_HEIGHT_M and rel_h <= AVALANCHE_MAX_HEIGHT_M)
			or (
				has_agl
				and agl_m >= AVALANCHE_MIN_HEIGHT_M
				and agl_m <= AVALANCHE_MAX_HEIGHT_M
				and rel_h >= 4.0
				and rel_h <= 45.0
			)
		)
		var zone_ready := horiz <= AVALANCHE_RADIUS_M and height_ok
		if not zone_ready and _drop_hover_zone != null:
			var drop_res := _drop_hover_zone.update_probe(dt, probe_pos, probe_vel, heli_basis)
			if bool(drop_res.get("completed", false)):
				zone_ready = true
		if zone_ready:
			_set_stage(
				"DROP_CHARGE",
				"Over cornice blast zone! Tap Space/South to release & detonate charge!"
			)
			if not _avalanche_zone_announced:
				_avalanche_zone_announced = true
				radio_message.emit(
					"Patrol Lead: Over cornice target! Release charge to detonate!"
				)
	elif stage == "RETURN_TO_BASE":
		if _is_landed_at_valley(heli_pos, heli_vel, agl_m):
			_complete_job("Avalanche-control mission complete! Slope stabilized.")


func _update_comfort(
	dt: float,
	g_load: float,
	bank_rate_deg_s: float,
	warning_msg: String
) -> void:
	var g_dev := absf(g_load - 1.0)
	var b_rate := absf(bank_rate_deg_s)
	var penalty := 0.0
	if g_dev > 0.45:
		penalty += (g_dev - 0.45) * 18.0 * dt
	if b_rate > 35.0:
		penalty += (b_rate - 35.0) * 0.35 * dt
	if penalty > 0.0:
		comfort_score = maxf(comfort_score - penalty, 0.0)
		if _comfort_warn_cooldown_s <= 0.0:
			_comfort_warn_cooldown_s = 3.5
			radio_message.emit(warning_msg)


func _is_landed_at_valley(heli_pos: Vector3, heli_vel: Vector3, agl_m: float) -> bool:
	var horiz := Vector2(heli_pos.x - valley_pad_pos.x, heli_pos.z - valley_pad_pos.z).length()
	return (
		horiz <= LANDING_RADIUS_M
		and heli_vel.length() <= LANDING_SPEED_MAX_MPS
		and agl_m <= LANDING_AGL_MAX_M
	)


func _set_stage(new_stage: String, new_instruction: String) -> void:
	stage = new_stage
	instruction = new_instruction
	stage_changed.emit(stage, instruction)


func _complete_job(msg: String) -> void:
	status = JobStatus.COMPLETED
	_set_stage("COMPLETED", msg)
	var summary := damage_tracker.get_summary()
	var comfort_mult := (
		clampf(0.5 + 0.5 * (comfort_score / 100.0), 0.5, 1.0)
		if active_job in [
			JobType.VIP_SIGHTSEEING,
			JobType.SIDE_HOIST_RESCUE,
			JobType.HELI_SKI_DROP,
		]
		else 1.0
	)
	var payout := int(round(
		float(base_payout_chf) * float(summary["payout_multiplier"]) * comfort_mult
	))
	summary["payout_chf"] = payout
	summary["comfort_score"] = comfort_score
	summary["elapsed_s"] = elapsed_s
	radio_message.emit("%s Payout: %d CHF (Grade %s)" % [msg, payout, summary["grade"]])
	job_completed.emit(active_job, summary)


func _fail_job(reason: String) -> void:
	status = JobStatus.FAILED
	_set_stage("FAILED", reason)
	var summary := damage_tracker.get_summary()
	summary["payout_chf"] = 0
	summary["comfort_score"] = comfort_score
	summary["elapsed_s"] = elapsed_s
	radio_message.emit(reason)
	job_failed.emit(active_job, reason, summary)


func _vp_name(idx: int) -> String:
	if idx >= 0 and idx < vip_viewpoints.size():
		return str(vip_viewpoints[idx].get("name", "Viewpoint"))
	return "Viewpoint"
