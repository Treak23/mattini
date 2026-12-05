class_name CareerTutorialDirector
extends Node
## Progressive diegetic career onboarding, flight coaching, and equipment certifications.

signal guide_completed(guide_id: String)
signal hq_spotlight_changed(step_dict: Dictionary)
signal equipment_explainer_triggered(card_dict: Dictionary)
signal coaching_callout(text: String, duration_s: float, meta: Dictionary)
signal certification_contract_pinned(contract: Dictionary)

const GUIDE_WELCOME_HQ := "welcome_hq_tour"
const GUIDE_FIRST_MISSION := "guided_first_mission"

const HQ_TOUR_STEPS := [
	{
		"step_id": "apron_rig",
		"step_index": 0,
		"total_steps": 3,
		"tab_id": "loadout",
		"target_control": "RigButton_belly_hook",
		"title": "1/3 · Apron & Rigging",
		"body": (
			"Welcome to Zermatt Base! Inspect fuel load, Hover Ceiling margin, "
			+ "and your active rig on the Apron tab."
		),
	},
	{
		"step_id": "contract_board",
		"step_index": 1,
		"total_steps": 3,
		"tab_id": "contracts",
		"target_control": "ContractsTabButton",
		"title": "2/3 · Contract Board",
		"body": (
			"Check site altitude, payload mass, and Hover Ceiling margin on the "
			+ "Contracts tab before picking today's sortie."
		),
	},
	{
		"step_id": "launch_shift",
		"step_index": 2,
		"total_steps": 3,
		"tab_id": "loadout",
		"target_control": "StartShiftButton",
		"title": "3/3 · Launch 08:00 Shift",
		"body": (
			"Press Start 08:00 Shift to lift off from Zermatt Heliport. "
			+ "Chief Pilot will coach your first flight on VHF 122.85 MHz."
		),
	},
]

const FLIGHT_COACHING_STEPS := [
	{
		"id": "spool_up",
		"sender": "DISPATCH",
		"text": (
			"Chief Pilot: Raise collective smoothly (Shift / Right Trigger) to lift "
			+ "into a light pad hover."
		),
		"duration_s": 5.5,
	},
	{
		"id": "hover",
		"sender": "DISPATCH",
		"text": (
			"Chief Pilot: Hold a steady 3-15 m AGL hover with SAS active "
			+ "before pitching forward into climb."
		),
		"duration_s": 5.5,
	},
	{
		"id": "gtn_dto",
		"sender": "DISPATCH",
		"text": (
			"Chief Pilot: Follow the GTN 750Xi magenta DTO ► course line "
			+ "(tap L3 or [ / ] to cycle zoom range)."
		),
		"duration_s": 6.0,
	},
	{
		"id": "approach_beacon",
		"sender": "DISPATCH",
		"text": (
			"Chief Pilot: Watch the approach beacon & windsock as you decelerate "
			+ "toward your target site."
		),
		"duration_s": 5.5,
	},
	{
		"id": "fato_return",
		"sender": "DISPATCH",
		"text": (
			"Chief Pilot: Great flying! Return to Zermatt FATO pad and touch down "
			+ "gently to log the sortie."
		),
		"duration_s": 5.5,
	},
]

const EQUIPMENT_CATALOG := {
	"belly_longline": {
		"equip_id": "belly_longline",
		"title": "Belly Longline Rig (25-35 m)",
		"controls_hint": "Space / South: Hook & Release · 1/3/Ctrl+Scroll: Adjust Line",
		"weight_kg": 55.0,
		"technique": (
			"Maintain steady hover 25 m above ridge collar; damp pendulum swing "
			+ "with gentle opposite cyclic nudges before release."
		),
		"required_rig": ShiftContractBoard.RIG_BELLY_LONGLINE,
		"cert_job_type": ProvingJobs.JobType.CONSTRUCTION_LONGLINE,
		"cert_title": "CERTIFICATION: Longline Precision Lift",
		"cert_payload_kg": 450.0,
		"cert_cable_m": 25.0,
	},
	"side_hoist": {
		"equip_id": "side_hoist",
		"title": "EMS Side Rescue Hoist",
		"controls_hint": "H: Arm Hoist · D-Pad Up/Down or Wheel: Reel Cable · Y/M: Kneeboard",
		"weight_kg": 65.0,
		"technique": (
			"Spot orange smoke, hold steady hover beside cliff ledge, lower medic "
			+ "to patient, reel flush under boom (<= 0.35 m), and fly smooth to base."
		),
		"required_rig": ShiftContractBoard.RIG_SIDE_HOIST,
		"cert_job_type": ProvingJobs.JobType.SIDE_HOIST_RESCUE,
		"cert_title": "CERTIFICATION: Side-Hoist Mountain Rescue",
		"cert_payload_kg": 180.0,
		"cert_cable_m": 2.0,
	},
	"bambi_bucket": {
		"equip_id": "bambi_bucket",
		"title": "Bambi Fire & Water Bucket",
		"controls_hint": "Space / South: Dip & Drop Water · Watch Belly Sling Swing",
		"weight_kg": 45.0,
		"technique": (
			"Dip smoothly into alpine glacial water at low hover, climb clear of "
			+ "ridge trees, and release accurately over target drop zone."
		),
		"required_rig": ShiftContractBoard.RIG_BELLY_HOOK,
		"cert_job_type": ProvingJobs.JobType.HUT_SUPPLY,
		"cert_title": "CERTIFICATION: Bucket / Precision Sling Ops",
		"cert_payload_kg": 320.0,
		"cert_cable_m": 16.0,
	},
	"ski_basket": {
		"equip_id": "ski_basket",
		"title": "External Heli-Ski Basket",
		"controls_hint": "Select Ski Basket Rig · Hold <= 2.2 m AGL & <= 1.6 m/s at Summit",
		"weight_kg": 40.0,
		"technique": (
			"Climb to >= 2,800 m ridge drop, flare smoothly into wind, and hold "
			+ "steady low hover or light skid touch for 2.0 s to disembark skiers."
		),
		"required_rig": ShiftContractBoard.RIG_SKI_BASKET,
		"cert_job_type": ProvingJobs.JobType.HELI_SKI_DROP,
		"cert_title": "CERTIFICATION: High-Alpine Heli-Ski Drop",
		"cert_payload_kg": 280.0,
		"cert_cable_m": 0.0,
	},
	"avalanche_mortar": {
		"equip_id": "avalanche_mortar",
		"title": "Avalanche Control Charge Rig",
		"controls_hint": "Space / South: Hook Canister & Release Over Cornice (8-40 m AGL)",
		"weight_kg": 25.0,
		"technique": (
			"Hook 120 kg orange charge canister on belly sling, hold 8-40 m height "
			+ "over cornice blast ring, and release cleanly before clearing slope."
		),
		"required_rig": ShiftContractBoard.RIG_BELLY_HOOK,
		"cert_job_type": ProvingJobs.JobType.AVALANCHE_CONTROL,
		"cert_title": "CERTIFICATION: Cornice Avalanche Control",
		"cert_payload_kg": 120.0,
		"cert_cable_m": 14.0,
	},
	"h125": {
		"equip_id": "h125",
		"title": "Airbus H125 Ecureuil Unlocked",
		"controls_hint": "Apron Tab: Select H125 · Use 55 kt (28 m/s) Vy for Best Climb",
		"weight_kg": 0.0,
		"technique": (
			"High-altitude workhorse with strong 3,500 m OGE margin. Pitch for "
			+ "55 kt translational lift on long climbs up the Mattertal."
		),
		"required_rig": ShiftContractBoard.RIG_BELLY_HOOK,
		"cert_job_type": ProvingJobs.JobType.HUT_SUPPLY,
		"cert_title": "CERTIFICATION: H125 High-Altitude Hut Sling",
		"cert_payload_kg": 350.0,
		"cert_cable_m": 16.0,
	},
	"h130": {
		"equip_id": "h130",
		"title": "Airbus H130 T2 Scenic Cruiser",
		"controls_hint": "Apron Tab: Select H130 · Fenestron Tail & Wide VIP Cabin",
		"weight_kg": 35.0,
		"technique": (
			"Quiet panoramic tour helicopter. Skim ridges 12-110 m AGL and carve "
			+ "18-52 deg turns to boost VIP Thrill & tip payouts."
		),
		"required_rig": ShiftContractBoard.RIG_VIP,
		"cert_job_type": ProvingJobs.JobType.VIP_SIGHTSEEING,
		"cert_title": "CERTIFICATION: H130 VIP Scenic Ridge Tour",
		"cert_payload_kg": 240.0,
		"cert_cable_m": 0.0,
	},
	"bell429": {
		"equip_id": "bell429",
		"title": "Bell 429 Twin EMS Flagship",
		"controls_hint": "Apron Tab: Select Bell 429 · Standard EMS Side Hoist Equipped",
		"weight_kg": 65.0,
		"technique": (
			"Twin-engine flagship with top sea-level & 3,500 m climb power. Ideal "
			+ "for 24h rescue scrambles and heavy multi-casualty hoists."
		),
		"required_rig": ShiftContractBoard.RIG_SIDE_HOIST,
		"cert_job_type": ProvingJobs.JobType.SIDE_HOIST_RESCUE,
		"cert_title": "CERTIFICATION: Bell 429 Twin EMS Hoist",
		"cert_payload_kg": 180.0,
		"cert_cable_m": 2.0,
	},
	"standby_ai_pilot": {
		"equip_id": "standby_ai_pilot",
		"title": "Standby AI Pilot & 24h Dispatch",
		"controls_hint": "Hangar Tab: Assign AI Route / Rescue Standby · Kneeboard: Scramble AI",
		"weight_kg": 0.0,
		"technique": (
			"Assign spare airworthy ships to Tourism/Cargo sorties or Rescue Standby "
			+ "to answer 123.10 MHz GUARD pagers while you fly another contract."
		),
		"required_rig": ShiftContractBoard.RIG_SIDE_HOIST,
		"cert_job_type": ProvingJobs.JobType.SIDE_HOIST_RESCUE,
		"cert_title": "CERTIFICATION: Co-Op 24h Rescue Readiness",
		"cert_payload_kg": 180.0,
		"cert_cable_m": 2.0,
	},
}

const EQUIP_ALIASES := {
	"pilot": "standby_ai_pilot",
	"ai_pilot": "standby_ai_pilot",
	"rescue_standby": "standby_ai_pilot",
	"avalanche_control": "avalanche_mortar",
}

var completed_guides: Dictionary = {}
var auto_bypass: bool = false
var hq_tour_active: bool = false
var hq_tour_step_idx: int = 0
var first_mission_active: bool = false
var first_mission_step_idx: int = 0
var last_explainer_card: Dictionary = {}


func set_auto_bypass(enabled: bool) -> void:
	auto_bypass = enabled


func is_guide_completed(guide_id: String) -> bool:
	return bool(completed_guides.get(guide_id, false))


func mark_guide_completed(guide_id: String) -> void:
	if guide_id.is_empty():
		return
	var already := is_guide_completed(guide_id)
	completed_guides[guide_id] = true
	if not already:
		guide_completed.emit(guide_id)


func reset_guides() -> void:
	completed_guides.clear()
	hq_tour_active = false
	hq_tour_step_idx = 0
	first_mission_active = false
	first_mission_step_idx = 0
	last_explainer_card.clear()
	hq_spotlight_changed.emit({"visible": false})


func maybe_start_welcome_hq_tour(day_index: int = 1, force: bool = false) -> Dictionary:
	if auto_bypass and not force:
		return {}
	if not force and (day_index > 1 or is_guide_completed(GUIDE_WELCOME_HQ)):
		return {}
	hq_tour_active = true
	hq_tour_step_idx = 0
	var step := get_current_hq_tour_step()
	coaching_callout.emit(
		"Chief Pilot: Grüezi! Welcome to Air Zermatt HQ. Check Apron rigging & "
		+ "Hover Ceiling, review Contracts, and launch your 08:00 shift.",
		6.5,
		{"sender": "DISPATCH"},
	)
	hq_spotlight_changed.emit(step)
	return step


func get_current_hq_tour_step() -> Dictionary:
	if not hq_tour_active or hq_tour_step_idx < 0 or hq_tour_step_idx >= HQ_TOUR_STEPS.size():
		return {"visible": false}
	var step: Dictionary = (HQ_TOUR_STEPS[hq_tour_step_idx] as Dictionary).duplicate(true)
	step["visible"] = true
	return step


func advance_hq_tour() -> Dictionary:
	if not hq_tour_active:
		return {"visible": false}
	hq_tour_step_idx += 1
	if hq_tour_step_idx >= HQ_TOUR_STEPS.size():
		complete_welcome_hq_tour()
		return {"visible": false}
	var step := get_current_hq_tour_step()
	hq_spotlight_changed.emit(step)
	return step


func on_hq_tab_visited(tab_id: String) -> void:
	if not hq_tour_active:
		return
	if hq_tour_step_idx == 0 and tab_id == "contracts":
		advance_hq_tour()
	elif hq_tour_step_idx == 1 and tab_id == "loadout":
		advance_hq_tour()


func on_hq_contract_picked() -> void:
	if hq_tour_active and hq_tour_step_idx == 1:
		advance_hq_tour()


func complete_welcome_hq_tour() -> void:
	hq_tour_active = false
	hq_tour_step_idx = HQ_TOUR_STEPS.size()
	mark_guide_completed(GUIDE_WELCOME_HQ)
	hq_spotlight_changed.emit({"visible": false})


func start_guided_first_mission(force: bool = false) -> bool:
	if auto_bypass and not force:
		return false
	if not force and is_guide_completed(GUIDE_FIRST_MISSION):
		return false
	first_mission_active = true
	first_mission_step_idx = 0
	_emit_flight_coaching_step(0)
	return true


func step_flight_coaching(telemetry: Dictionary, jobs: ProvingJobs = null) -> int:
	if not first_mission_active or auto_bypass:
		return -1
	var agl_m := float(telemetry.get("agl_m", 0.0))
	var speed_mps := float(telemetry.get("airspeed_kmh", 0.0)) / 3.6
	if telemetry.has("heli_vel") and telemetry["heli_vel"] is Vector3:
		speed_mps = (telemetry["heli_vel"] as Vector3).length()
	var has_target := bool(telemetry.get("has_active_target", false))
	var dist_to_target := float(telemetry.get("target_distance_m", 99999.0))
	var stage_name := jobs.stage if jobs != null else ""

	match first_mission_step_idx:
		0:
			if agl_m >= 1.5:
				first_mission_step_idx = 1
				_emit_flight_coaching_step(1)
				return 1
		1:
			if agl_m >= 3.0 and (speed_mps >= 8.0 or has_target):
				first_mission_step_idx = 2
				_emit_flight_coaching_step(2)
				return 2
		2:
			if dist_to_target <= 600.0 or stage_name in [
				"DELIVER_CARGO",
				"LOWER_MEDIC",
				"DISEMBARK_SKIERS",
				"TRANSIT_TO_BLAST_ZONE",
				"DROP_CHARGE",
			]:
				first_mission_step_idx = 3
				_emit_flight_coaching_step(3)
				return 3
		3:
			if stage_name in ["RETURN_TO_BASE", "TRANSIT_TO_HOSPITAL", "COMPLETED"] or (
				jobs != null and jobs.status == ProvingJobs.JobStatus.COMPLETED
			):
				first_mission_step_idx = 4
				_emit_flight_coaching_step(4)
				complete_guided_first_mission()
				return 4
	return -1


func complete_guided_first_mission() -> void:
	first_mission_active = false
	first_mission_step_idx = FLIGHT_COACHING_STEPS.size()
	mark_guide_completed(GUIDE_FIRST_MISSION)


func trigger_equipment_explainer(
	equip_id: String,
	contract_board: ShiftContractBoard = null,
	landmarks: Array = [],
	heliport_pos: Vector3 = ProvingGroundBuilder.VALLEY_PAD_POS,
	season_id: String = SeasonController.SEASON_SUMMER_AUTUMN,
	force: bool = false,
) -> Dictionary:
	if auto_bypass and not force:
		return {}
	var normalized := String(EQUIP_ALIASES.get(equip_id, equip_id))
	if not EQUIPMENT_CATALOG.has(normalized):
		return {}
	var guide_id := "equip_%s" % normalized
	if not force and is_guide_completed(guide_id):
		return {}

	var raw_def: Dictionary = EQUIPMENT_CATALOG[normalized]
	var card := {
		"equip_id": normalized,
		"guide_id": guide_id,
		"title": String(raw_def["title"]),
		"controls_hint": String(raw_def["controls_hint"]),
		"controls": String(raw_def["controls_hint"]),
		"weight_kg": float(raw_def["weight_kg"]),
		"technique": String(raw_def["technique"]),
		"required_rig": String(raw_def["required_rig"]),
		"cert_job_type": int(raw_def["cert_job_type"]),
		"cert_title": String(raw_def["cert_title"]),
		"cert_payload_kg": float(raw_def["cert_payload_kg"]),
		"cert_cable_m": float(raw_def["cert_cable_m"]),
	}
	last_explainer_card = card.duplicate(true)
	mark_guide_completed(guide_id)

	if contract_board != null:
		var cert_contract := contract_board.pin_certification_contract(
			card, landmarks, heliport_pos, season_id
		)
		if not cert_contract.is_empty():
			certification_contract_pinned.emit(cert_contract.duplicate(true))

	equipment_explainer_triggered.emit(card.duplicate(true))
	return card


func to_dict() -> Dictionary:
	return {
		"completed_guides": completed_guides.duplicate(true),
		"hq_tour_step_idx": hq_tour_step_idx,
		"first_mission_step_idx": first_mission_step_idx,
	}


func from_dict(data: Dictionary) -> void:
	reset_guides()
	var raw_completed: Variant = data.get("completed_guides", {})
	if raw_completed is Dictionary:
		for key in (raw_completed as Dictionary).keys():
			if bool((raw_completed as Dictionary)[key]):
				completed_guides[String(key)] = true
	hq_tour_step_idx = clampi(
		int(data.get("hq_tour_step_idx", 0)),
		0,
		HQ_TOUR_STEPS.size()
	)
	first_mission_step_idx = clampi(
		int(data.get("first_mission_step_idx", 0)),
		0,
		FLIGHT_COACHING_STEPS.size()
	)


func _emit_flight_coaching_step(idx: int) -> void:
	if idx < 0 or idx >= FLIGHT_COACHING_STEPS.size():
		return
	var step: Dictionary = FLIGHT_COACHING_STEPS[idx]
	coaching_callout.emit(
		String(step["text"]),
		float(step.get("duration_s", 5.5)),
		{"sender": String(step.get("sender", "DISPATCH"))},
	)


func bind_to_main(main_ref: AirZermattMain) -> void:
	if main_ref == null:
		return
	set_auto_bypass(main_ref._is_headless_or_gut() and not main_ref.force_interactive)
	if not coaching_callout.is_connected(main_ref.transmit_radio_callout):
		coaching_callout.connect(main_ref.transmit_radio_callout)
	if not hq_spotlight_changed.is_connected(_on_main_hq_spotlight.bind(main_ref)):
		hq_spotlight_changed.connect(_on_main_hq_spotlight.bind(main_ref))
	if not equipment_explainer_triggered.is_connected(_on_main_explainer.bind(main_ref)):
		equipment_explainer_triggered.connect(_on_main_explainer.bind(main_ref))
	if not certification_contract_pinned.is_connected(_on_main_cert_pinned.bind(main_ref)):
		certification_contract_pinned.connect(_on_main_cert_pinned.bind(main_ref))
	if main_ref.hq_overlay != null and main_ref.hq_overlay.has_signal("replay_guides_requested"):
		var cb := _on_replay_guides_requested.bind(main_ref)
		if not main_ref.hq_overlay.is_connected("replay_guides_requested", cb):
			main_ref.hq_overlay.connect("replay_guides_requested", cb)
	if main_ref.kneeboard != null and main_ref.kneeboard.has_signal("replay_guides_requested"):
		var kb_cb := _on_replay_guides_requested.bind(main_ref)
		if not main_ref.kneeboard.is_connected("replay_guides_requested", kb_cb):
			main_ref.kneeboard.connect("replay_guides_requested", kb_cb)


func trigger_for_main(
	main_ref: AirZermattMain,
	equip_id: String,
	landmarks: Array,
	pad: Vector3
) -> void:
	if main_ref == null:
		return
	trigger_equipment_explainer(
		equip_id,
		main_ref.shift_contract_board,
		landmarks,
		pad,
		main_ref.get_active_season_id()
	)


func _on_replay_guides_requested(main_ref: AirZermattMain) -> void:
	reset_guides()
	if main_ref.hq_overlay != null and main_ref.hq_overlay.is_open():
		maybe_start_welcome_hq_tour(1, true)
	else:
		start_guided_first_mission(true)


func step_from_main(main_ref: AirZermattMain) -> void:
	if main_ref == null or not first_mission_active or main_ref.heli == null:
		return
	var jobs := (
		main_ref.winch_controller.mission_spawner.jobs
		if main_ref.winch_controller != null and main_ref.winch_controller.mission_spawner != null
		else null
	)
	var target_dist := 99999.0
	var has_target := false
	if jobs != null and jobs.status == ProvingJobs.JobStatus.ACTIVE:
		has_target = true
		target_dist = main_ref.heli.global_position.distance_to(jobs.get_active_target_position())
	step_flight_coaching({
		"agl_m": main_ref.heli.agl_m,
		"airspeed_kmh": main_ref.heli.airspeed_kmh,
		"heli_vel": main_ref.heli.linear_velocity,
		"has_active_target": has_target,
		"target_distance_m": target_dist,
	}, jobs)


func _on_main_hq_spotlight(step_dict: Dictionary, main_ref: AirZermattMain) -> void:
	if main_ref == null or main_ref.hq_overlay == null:
		return
	if bool(step_dict.get("visible", false)):
		if main_ref.hq_overlay.has_method("show_tutorial_spotlight"):
			main_ref.hq_overlay.call("show_tutorial_spotlight", step_dict)
	elif main_ref.hq_overlay.has_method("hide_tutorial_spotlight"):
		main_ref.hq_overlay.call("hide_tutorial_spotlight")


func _on_main_explainer(card_dict: Dictionary, main_ref: AirZermattMain) -> void:
	if main_ref == null:
		return
	if main_ref.hq_overlay != null and main_ref.hq_overlay.has_method("show_equipment_explainer"):
		main_ref.hq_overlay.call("show_equipment_explainer", card_dict)
	main_ref.transmit_radio_callout(
		"Training Certified: %s — %s"
		% [String(card_dict.get("title", "")), String(card_dict.get("controls_hint", ""))],
		5.0,
		{"sender": "DISPATCH"},
	)


func _on_main_cert_pinned(_contract: Dictionary, main_ref: AirZermattMain) -> void:
	if main_ref == null or main_ref.hq_overlay == null or main_ref.shift_contract_board == null:
		return
	if main_ref.hq_overlay.is_open():
		main_ref.hq_overlay.set_available_contracts(main_ref.shift_contract_board.get_contracts())
