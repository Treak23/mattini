class_name ShiftContractBoard
extends RefCounted
## Daily valley contract manifest generator across all ProvingJobs archetypes.
##
## Consumes real Stylized Zermatt landmark arrays (hut, peak, pass, station,
## heliport) with automatic Proving Ground fallback, seasonal winter expansion,
## and reputation-scaled payouts.

const RIG_VIP := "vip"
const RIG_BELLY_HOOK := "belly_hook"
const RIG_BELLY_LONGLINE := "belly_longline"
const RIG_SIDE_HOIST := "side_hoist"
const RIG_SKI_BASKET := "ski_basket"

const PILLAR_TOURISM := "tourism"
const PILLAR_CONSTRUCTION := "construction"
const PILLAR_RESCUE := "rescue"

const STATUS_AVAILABLE := "available"
const STATUS_ACTIVE := "active"
const STATUS_COMPLETED := "completed"
const STATUS_FAILED := "failed"

const DEFAULT_PAYOUTS_CHF := {
	ProvingJobs.JobType.VIP_SIGHTSEEING: 1800,
	ProvingJobs.JobType.HUT_SUPPLY: 2600,
	ProvingJobs.JobType.CONSTRUCTION_LONGLINE: 4200,
	ProvingJobs.JobType.SIDE_HOIST_RESCUE: 5400,
	ProvingJobs.JobType.HELI_SKI_DROP: 3400,
	ProvingJobs.JobType.AVALANCHE_CONTROL: 4600,
}

const DEFAULT_PAYLOADS_KG := {
	ProvingJobs.JobType.VIP_SIGHTSEEING: 240.0,
	ProvingJobs.JobType.HUT_SUPPLY: 350.0,
	ProvingJobs.JobType.CONSTRUCTION_LONGLINE: 800.0,
	ProvingJobs.JobType.SIDE_HOIST_RESCUE: 180.0,
	ProvingJobs.JobType.HELI_SKI_DROP: 320.0,
	ProvingJobs.JobType.AVALANCHE_CONTROL: 120.0,
}

const ARCHETYPE_ORDER := [
	ProvingJobs.JobType.VIP_SIGHTSEEING,
	ProvingJobs.JobType.HUT_SUPPLY,
	ProvingJobs.JobType.CONSTRUCTION_LONGLINE,
	ProvingJobs.JobType.SIDE_HOIST_RESCUE,
]

const WINTER_ARCHETYPE_ORDER := [
	ProvingJobs.JobType.HELI_SKI_DROP,
	ProvingJobs.JobType.AVALANCHE_CONTROL,
	ProvingJobs.JobType.SIDE_HOIST_RESCUE,
	ProvingJobs.JobType.HUT_SUPPLY,
	ProvingJobs.JobType.VIP_SIGHTSEEING,
	ProvingJobs.JobType.CONSTRUCTION_LONGLINE,
]

var _contracts: Array[Dictionary] = []
var _day_index: int = 1
var _heliport_pos: Vector3 = ProvingGroundBuilder.VALLEY_PAD_POS
var _heliport_name: String = "Valley Heliport"


static func get_pillar_for_job_type(job_type: int) -> String:
	match job_type:
		ProvingJobs.JobType.VIP_SIGHTSEEING, ProvingJobs.JobType.HELI_SKI_DROP:
			return PILLAR_TOURISM
		ProvingJobs.JobType.HUT_SUPPLY, ProvingJobs.JobType.CONSTRUCTION_LONGLINE:
			return PILLAR_CONSTRUCTION
		ProvingJobs.JobType.SIDE_HOIST_RESCUE, ProvingJobs.JobType.AVALANCHE_CONTROL:
			return PILLAR_RESCUE
	return PILLAR_TOURISM


static func get_required_rig_for_job_type(job_type: int) -> String:
	match job_type:
		ProvingJobs.JobType.VIP_SIGHTSEEING:
			return RIG_VIP
		ProvingJobs.JobType.HELI_SKI_DROP:
			return RIG_SKI_BASKET
		ProvingJobs.JobType.HUT_SUPPLY, ProvingJobs.JobType.AVALANCHE_CONTROL:
			return RIG_BELLY_HOOK
		ProvingJobs.JobType.CONSTRUCTION_LONGLINE:
			return RIG_BELLY_LONGLINE
		ProvingJobs.JobType.SIDE_HOIST_RESCUE:
			return RIG_SIDE_HOIST
	return RIG_VIP


static func to_proving_rig_id(rig_id: String) -> String:
	match rig_id:
		RIG_VIP, RIG_SKI_BASKET:
			return "none"
		RIG_BELLY_HOOK, RIG_BELLY_LONGLINE:
			return "belly"
		RIG_SIDE_HOIST:
			return "side_hoist"
	return "none"


static func compute_tier_for_reputation(rep: float) -> int:
	var clamped := clampf(rep, 0.0, 100.0)
	if clamped >= 70.0:
		return 3
	if clamped >= 35.0:
		return 2
	return 1


static func get_difficulty_label(tier: int) -> String:
	match tier:
		3:
			return "extreme_alpine"
		2:
			return "high_alpine"
	return "standard"


static func compute_scaled_payout(
	base_chf: int,
	reputation: float,
	target_alt_m: float,
	valley_alt_m: float = 1620.0,
	distance_m: float = 1000.0
) -> int:
	var rep_clamped := clampf(reputation, 0.0, 100.0)
	var rep_mult := 1.0 + (rep_clamped / 100.0) * 0.75
	var alt_gain_m := maxf(target_alt_m - valley_alt_m, 0.0)
	var alt_bonus := clampf(alt_gain_m / 2500.0, 0.0, 0.45)
	var dist_bonus := clampf(distance_m / 8000.0, 0.0, 0.25)
	var raw := float(base_chf) * rep_mult * (1.0 + alt_bonus + dist_bonus)
	return int(round(raw / 50.0)) * 50


func generate_daily_manifest(
	day_index: int,
	landmarks: Array = [],
	reputations: Dictionary = {},
	heliport_pos_override: Variant = null,
	count: int = 6,
	seed_offset: int = 0,
	season_id: String = SeasonController.SEASON_SUMMER_AUTUMN
) -> Array[Dictionary]:
	_day_index = maxi(day_index, 1)
	_contracts.clear()

	var brand := BrandCatalog.load_default()
	var fallback_base := (
		brand.home_base_name
		if brand != null and not brand.home_base_name.is_empty()
		else "Valley Heliport"
	)

	var buckets := _classify_landmarks(landmarks, fallback_base, heliport_pos_override)
	_heliport_pos = buckets["heliport_pos"] as Vector3
	_heliport_name = String(buckets["heliport_name"])

	var rng := RandomNumberGenerator.new()
	rng.seed = int(_day_index * 7919 + seed_offset * 104729 + 42)

	var is_winter := season_id in [
		SeasonController.SEASON_EARLY_WINTER,
		SeasonController.SEASON_DEEP_WINTER,
	]
	var archetype_order: Array = WINTER_ARCHETYPE_ORDER if is_winter else ARCHETYPE_ORDER
	var target_count := maxi(count, ARCHETYPE_ORDER.size())
	for slot_idx in range(target_count):
		var job_type: int = archetype_order[slot_idx % archetype_order.size()]
		var contract := _build_contract_for_slot(
			slot_idx,
			job_type,
			buckets,
			reputations,
			rng,
			season_id
		)
		_contracts.append(contract)

	return get_contracts()


## Alias for `generate_daily_manifest` supporting seasonal contract generation.
func generate_daily_contracts(
	day_index: int,
	landmarks: Array = [],
	reputations: Dictionary = {},
	heliport_pos_override: Variant = null,
	count: int = 6,
	seed_offset: int = 0,
	season_id: String = SeasonController.SEASON_SUMMER_AUTUMN
) -> Array[Dictionary]:
	return generate_daily_manifest(
		day_index,
		landmarks,
		reputations,
		heliport_pos_override,
		count,
		seed_offset,
		season_id
	)


func get_contracts() -> Array[Dictionary]:
	var copy_list: Array[Dictionary] = []
	for item in _contracts:
		copy_list.append(item.duplicate(true))
	return copy_list


func get_available_contracts() -> Array[Dictionary]:
	var available: Array[Dictionary] = []
	for item in _contracts:
		if String(item.get("status", STATUS_AVAILABLE)) == STATUS_AVAILABLE:
			available.append(item.duplicate(true))
	return available


func get_contract_by_id(contract_id: String) -> Dictionary:
	for item in _contracts:
		if String(item.get("contract_id", "")) == contract_id:
			return item.duplicate(true)
	return {}


func mark_contract_status(contract_id: String, new_status: String) -> bool:
	for i in range(_contracts.size()):
		if String(_contracts[i].get("contract_id", "")) == contract_id:
			_contracts[i]["status"] = new_status
			return true
	return false


func pin_certification_contract(
	card: Dictionary,
	landmarks: Array = [],
	heliport_pos_override: Variant = null,
	season_id: String = SeasonController.SEASON_SUMMER_AUTUMN
) -> Dictionary:
	var equip_id := String(card.get("equip_id", "training"))
	var job_type := int(card.get("cert_job_type", ProvingJobs.JobType.VIP_SIGHTSEEING))
	var required_rig := String(
		card.get("required_rig", get_required_rig_for_job_type(job_type))
	)
	var brand := BrandCatalog.load_default()
	var fallback_base := (
		brand.home_base_name
		if brand != null and not brand.home_base_name.is_empty()
		else "Valley Heliport"
	)
	var buckets := _classify_landmarks(landmarks, fallback_base, heliport_pos_override)
	var base_pos := buckets["heliport_pos"] as Vector3
	var rng := RandomNumberGenerator.new()
	rng.seed = 4242 + equip_id.hash()
	var site := _pick_site_for_job(job_type, 1, 0, buckets, rng)
	var target_pos: Vector3 = site.get("pos", ProvingGroundBuilder.RIDGE_PAD_POS)
	var target_alt_m := float(site.get("alt_m", target_pos.y))
	var site_name := String(site.get("name", "Training Site"))
	var contract_id := "cert_%s" % equip_id

	for idx in range(_contracts.size() - 1, -1, -1):
		if String(_contracts[idx].get("contract_id", "")) == contract_id:
			_contracts.remove_at(idx)

	var viewpoints: Array[Dictionary] = []
	if job_type == ProvingJobs.JobType.VIP_SIGHTSEEING:
		viewpoints = _build_vip_viewpoints(buckets, 1, 0)

	var contract := {
		"contract_id": contract_id,
		"day_index": _day_index,
		"job_type": job_type,
		"title": String(card.get("cert_title", "CERTIFICATION: %s" % equip_id)),
		"site_name": site_name,
		"target_pos": target_pos,
		"target_alt_m": target_alt_m,
		"pickup_pos": base_pos + Vector3(7.5, 0.05, 7.5),
		"heliport_pos": base_pos,
		"required_rig": required_rig,
		"cable_length_m": float(card.get("cert_cable_m", 0.0)),
		"payload_kg": float(card.get("cert_payload_kg", DEFAULT_PAYLOADS_KG.get(job_type, 220.0))),
		"base_payout_chf": 1200,
		"reputation_pillar": get_pillar_for_job_type(job_type),
		"tier": 1,
		"difficulty": "certification",
		"is_certification": true,
		"risk_free": true,
		"equip_id": equip_id,
		"distance_m": Vector2(target_pos.x - base_pos.x, target_pos.z - base_pos.z).length(),
		"viewpoints": viewpoints,
		"briefing_text": (
			"CERTIFICATION (Risk-Free): %s — %s"
			% [String(card.get("controls_hint", "")), String(card.get("technique", ""))]
		),
		"season_id": season_id,
		"status": STATUS_AVAILABLE,
	}
	_contracts.push_front(contract)
	return contract.duplicate(true)


func configure_mission_spawner(spawner: MissionSpawner, contract: Dictionary) -> void:
	if spawner == null or contract.is_empty():
		return
	var job_type := int(contract.get("job_type", ProvingJobs.JobType.VIP_SIGHTSEEING))
	var target_pos: Vector3 = contract.get("target_pos", ProvingGroundBuilder.RIDGE_PAD_POS)
	var pickup_pos: Vector3 = contract.get("pickup_pos", _heliport_pos + Vector3(7.5, 0.05, 7.5))
	var base_pos: Vector3 = contract.get("heliport_pos", _heliport_pos)
	var sites := {
		"valley_pad": base_pos,
		"construction_pickup": pickup_pos,
		"hut_pad": target_pos if job_type == ProvingJobs.JobType.HUT_SUPPLY else (
			ProvingGroundBuilder.RIDGE_PAD_POS
		),
		"construction_collar": target_pos if job_type == ProvingJobs.JobType.CONSTRUCTION_LONGLINE
		else ProvingGroundBuilder.RIDGE_PAD_POS + Vector3(-16.0, 0.0, 14.0),
		"rescue_cliff": target_pos if job_type == ProvingJobs.JobType.SIDE_HOIST_RESCUE else (
			ProvingGroundBuilder.CLIFF_LEDGE_POS
		),
		"heli_ski_drop": target_pos if job_type == ProvingJobs.JobType.HELI_SKI_DROP else (
			ProvingGroundBuilder.RIDGE_PAD_POS
		),
		"avalanche_blast": target_pos if job_type == ProvingJobs.JobType.AVALANCHE_CONTROL else (
			Vector3(520.0, 3260.0, -740.0)
		),
	}
	var vps: Variant = contract.get("viewpoints", [])
	if vps is Array and not (vps as Array).is_empty():
		sites["viewpoints"] = vps
	spawner.configure_world_sites(sites)


func _classify_landmarks(
	landmarks: Array,
	fallback_base_name: String,
	heliport_pos_override: Variant
) -> Dictionary:
	var heliport_pos := ProvingGroundBuilder.VALLEY_PAD_POS
	var heliport_name := fallback_base_name
	var found_heliport := false

	var huts: Array[Dictionary] = []
	var peaks: Array[Dictionary] = []
	var passes: Array[Dictionary] = []
	var stations: Array[Dictionary] = []

	for raw_lm in landmarks:
		if not (raw_lm is Dictionary):
			continue
		var lm: Dictionary = raw_lm
		var kind := String(lm.get("kind", "")).to_lower()
		var pos := _extract_pos(lm)
		var alt_m := float(lm.get("elevation_m", lm.get("alt_m", pos.y)))
		var lm_name := String(lm.get("name", "Alpine Site"))
		var entry := {"name": lm_name, "kind": kind, "pos": pos, "alt_m": alt_m}

		if kind == "heliport" and not found_heliport:
			heliport_pos = pos
			heliport_name = lm_name
			found_heliport = true
		elif kind == "hut":
			huts.append(entry)
		elif kind == "peak":
			peaks.append(entry)
		elif kind == "pass":
			passes.append(entry)
		elif kind == "station":
			stations.append(entry)
		elif kind.is_empty():
			# Support ProvingGroundBuilder landmark entries without a `kind` tag.
			if "heliport" in lm_name.to_lower() and not found_heliport:
				heliport_pos = pos
				heliport_name = lm_name
				found_heliport = true
			elif "ridge" in lm_name.to_lower() or "hut" in lm_name.to_lower():
				huts.append(entry)
			elif "cliff" in lm_name.to_lower() or "rescue" in lm_name.to_lower():
				passes.append(entry)

	if heliport_pos_override is Vector3:
		heliport_pos = heliport_pos_override as Vector3

	# Ensure Proving Ground fallbacks if any category is empty.
	if huts.is_empty():
		huts.append({
			"name": "High Ridge Hut Pad",
			"kind": "hut",
			"pos": ProvingGroundBuilder.RIDGE_PAD_POS,
			"alt_m": ProvingGroundBuilder.RIDGE_ALT,
		})
	if stations.is_empty():
		stations.append({
			"name": "Ridge Lift Station",
			"kind": "station",
			"pos": ProvingGroundBuilder.RIDGE_PAD_POS + Vector3(-16.0, 0.0, 14.0),
			"alt_m": ProvingGroundBuilder.RIDGE_ALT,
		})
	if passes.is_empty():
		passes.append({
			"name": "Cliff Rescue Ledge",
			"kind": "pass",
			"pos": ProvingGroundBuilder.CLIFF_LEDGE_POS,
			"alt_m": ProvingGroundBuilder.CLIFF_ALT,
		})
	if peaks.is_empty():
		peaks.append({
			"name": "Canyon Overlook",
			"kind": "peak",
			"pos": Vector3(0.0, 2150.0, -340.0),
			"alt_m": 2150.0,
		})
		peaks.append({
			"name": "Glacier Crevasse Face",
			"kind": "peak",
			"pos": Vector3(-420.0, 2880.0, -500.0),
			"alt_m": 2880.0,
		})
		peaks.append({
			"name": "High Ridge Crest",
			"kind": "peak",
			"pos": Vector3(540.0, 3380.0, -680.0),
			"alt_m": 3380.0,
		})

	var by_alt := func(a: Dictionary, b: Dictionary) -> bool:
		return float(a["alt_m"]) < float(b["alt_m"])
	huts.sort_custom(by_alt)
	peaks.sort_custom(by_alt)
	passes.sort_custom(by_alt)
	stations.sort_custom(by_alt)

	return {
		"heliport_pos": heliport_pos,
		"heliport_name": heliport_name,
		"huts": huts,
		"peaks": peaks,
		"passes": passes,
		"stations": stations,
	}


func _build_contract_for_slot(
	slot_idx: int,
	job_type: int,
	buckets: Dictionary,
	reputations: Dictionary,
	rng: RandomNumberGenerator,
	season_id: String = SeasonController.SEASON_SUMMER_AUTUMN
) -> Dictionary:
	var pillar := get_pillar_for_job_type(job_type)
	var rep := clampf(float(reputations.get(pillar, 0.0)), 0.0, 100.0)
	var tier := compute_tier_for_reputation(rep)
	var difficulty := get_difficulty_label(tier)
	var required_rig := get_required_rig_for_job_type(job_type)
	var is_winter := season_id in [
		SeasonController.SEASON_EARLY_WINTER,
		SeasonController.SEASON_DEEP_WINTER,
	]

	var site := _pick_site_for_job(job_type, tier, slot_idx, buckets, rng)
	var site_name := String(site["name"])
	var target_pos: Vector3 = site["pos"] as Vector3
	var target_alt_m := float(site["alt_m"])
	var pickup_pos := _heliport_pos + Vector3(7.5, 0.05, 7.5)
	var dist_m := Vector2(target_pos.x - _heliport_pos.x, target_pos.z - _heliport_pos.z).length()

	var payload_kg := float(DEFAULT_PAYLOADS_KG.get(job_type, 250.0))
	var cable_len_m := 0.0
	var title := ""
	var briefing := ""
	var viewpoints: Array[Dictionary] = []

	match job_type:
		ProvingJobs.JobType.VIP_SIGHTSEEING:
			payload_kg = 210.0 + float(tier - 1) * 45.0
			viewpoints = _build_vip_viewpoints(buckets, tier, slot_idx)
			if not viewpoints.is_empty():
				site_name = String(viewpoints[0]["name"])
				target_pos = viewpoints[0]["pos"] as Vector3
				target_alt_m = target_pos.y
				dist_m = Vector2(
					target_pos.x - _heliport_pos.x,
					target_pos.z - _heliport_pos.z
				).length()
			title = "VIP Alpine Charter: %s" % site_name
			briefing = (
				"Depart %s with %d VIP guests (%.0f kg). Skim ridges and carve dynamic "
				+ "alpine turns near %s (%.0f m) to boost VIP Thrill before returning to base."
			) % [_heliport_name, tier + 1, payload_kg, site_name, target_alt_m]
		ProvingJobs.JobType.HUT_SUPPLY:
			cable_len_m = 16.0
			payload_kg = 320.0 + float(tier - 1) * 110.0
			title = "Hut Supply Sling: %s" % site_name
			briefing = (
				"Hook %.0f kg supply net on %s staging pad (%.0f m sling) and deliver to %s "
				+ "at %.0f m ASL. Watch high-altitude hover margin."
			) % [payload_kg, _heliport_name, cable_len_m, site_name, target_alt_m]
		ProvingJobs.JobType.CONSTRUCTION_LONGLINE:
			cable_len_m = 25.0 + float(tier - 1) * 5.0
			payload_kg = 650.0 + float(tier - 1) * 125.0
			title = "Longline Construction: %s" % site_name
			briefing = (
				"Rig %.0f m belly longline for %.0f kg structural lift to %s (%.0f m ASL). "
				+ "Stabilize pendulum swing over the ridge collar."
			) % [cable_len_m, payload_kg, site_name, target_alt_m]
		ProvingJobs.JobType.SIDE_HOIST_RESCUE:
			cable_len_m = 2.0
			payload_kg = 180.0
			if is_winter:
				title = (
					"Winter Glacier Rescue: %s" % site_name
					if slot_idx % 2 == 0
					else "Winter Piste Rescue: %s" % site_name
				)
				briefing = (
					"Winter emergency! Fly with EMS medic to %s (%.0f m ASL), spot orange "
					+ "smoke over snow/glacier, lower stretcher via side hoist, and return to %s."
				) % [site_name, target_alt_m, _heliport_name]
			else:
				title = "Alpine Side-Hoist Rescue: %s" % site_name
				briefing = (
					"Fly with EMS medic to %s (%.0f m ASL), spot orange smoke & strobe, "
					+ "lower stretcher via side hoist, and return patient to %s."
				) % [site_name, target_alt_m, _heliport_name]
		ProvingJobs.JobType.HELI_SKI_DROP:
			cable_len_m = 0.0
			payload_kg = 280.0 + float(tier - 1) * 50.0
			title = "Heli-Ski Summit Drop: %s" % site_name
			briefing = (
				"Fly ski party (%.0f kg) smoothly from %s to %s summit drop (%.0f m ASL). "
				+ "Hold steady low hover or light skid touch for disembark."
			) % [payload_kg, _heliport_name, site_name, target_alt_m]
		ProvingJobs.JobType.AVALANCHE_CONTROL:
			cable_len_m = 14.0
			payload_kg = 120.0
			title = "Avalanche Control Drop: %s" % site_name
			briefing = (
				"Hook %.0f kg orange explosive charge canister on %s pad (%.0f m belly sling), "
				+ "fly 8-40 m over %s cornice (%.0f m ASL), and release for snow-plume blast."
			) % [payload_kg, _heliport_name, cable_len_m, site_name, target_alt_m]

	var base_raw := int(DEFAULT_PAYOUTS_CHF.get(job_type, 2000))
	var scaled_payout := compute_scaled_payout(
		base_raw,
		rep,
		target_alt_m,
		_heliport_pos.y,
		dist_m
	)
	var contract_id := "day%d_slot%02d_%s" % [_day_index, slot_idx + 1, required_rig]

	return {
		"contract_id": contract_id,
		"day_index": _day_index,
		"job_type": job_type,
		"title": title,
		"site_name": site_name,
		"target_pos": target_pos,
		"target_alt_m": target_alt_m,
		"pickup_pos": pickup_pos,
		"heliport_pos": _heliport_pos,
		"required_rig": required_rig,
		"cable_length_m": cable_len_m,
		"payload_kg": payload_kg,
		"base_payout_chf": scaled_payout,
		"reputation_pillar": pillar,
		"tier": tier,
		"difficulty": difficulty,
		"distance_m": dist_m,
		"viewpoints": viewpoints,
		"briefing_text": briefing,
		"season_id": season_id,
		"status": STATUS_AVAILABLE,
	}


func _pick_site_for_job(
	job_type: int,
	tier: int,
	slot_idx: int,
	buckets: Dictionary,
	rng: RandomNumberGenerator
) -> Dictionary:
	var pool: Array[Dictionary] = []
	match job_type:
		ProvingJobs.JobType.VIP_SIGHTSEEING:
			pool = _merge_pools(buckets["peaks"], buckets["passes"])
		ProvingJobs.JobType.HUT_SUPPLY:
			pool = _merge_pools(buckets["huts"], buckets["stations"])
		ProvingJobs.JobType.CONSTRUCTION_LONGLINE:
			pool = _merge_pools(buckets["stations"], buckets["huts"])
		ProvingJobs.JobType.SIDE_HOIST_RESCUE:
			pool = _merge_pools(buckets["passes"], buckets["peaks"])
		ProvingJobs.JobType.HELI_SKI_DROP:
			var raw_ski := _merge_pools(buckets["peaks"], buckets["passes"])
			for cand in raw_ski:
				if float(cand.get("alt_m", 0.0)) >= ProvingJobs.HELI_SKI_MIN_ELEV_M:
					pool.append(cand)
			if pool.is_empty():
				pool = raw_ski
		ProvingJobs.JobType.AVALANCHE_CONTROL:
			pool = _merge_pools(buckets["passes"], buckets["peaks"])

	if pool.is_empty():
		return {
			"name": "High Ridge Pad",
			"pos": ProvingGroundBuilder.RIDGE_PAD_POS,
			"alt_m": ProvingGroundBuilder.RIDGE_ALT,
		}

	# Higher reputation tiers unlock higher-altitude slices of the sorted pool.
	var max_idx := pool.size()
	if tier == 1 and pool.size() > 2:
		max_idx = maxi(int(ceil(float(pool.size()) * 0.5)), 2)
	elif tier == 2 and pool.size() > 3:
		max_idx = maxi(int(ceil(float(pool.size()) * 0.8)), 3)

	var min_idx := 0
	if tier == 3 and pool.size() >= 3:
		min_idx = int(floor(float(pool.size()) * 0.35))

	var span := maxi(max_idx - min_idx, 1)
	var chosen_idx := min_idx + ((slot_idx + rng.randi_range(0, span - 1)) % span)
	chosen_idx = clampi(chosen_idx, 0, pool.size() - 1)
	return pool[chosen_idx]


func _build_vip_viewpoints(
	buckets: Dictionary,
	tier: int,
	slot_idx: int
) -> Array[Dictionary]:
	var pool := _merge_pools(buckets["peaks"], buckets["passes"])
	var vps: Array[Dictionary] = []
	if pool.is_empty():
		return vps
	var max_count := mini(3, pool.size())
	var start_idx := (slot_idx + tier - 1) % pool.size()
	for i in range(max_count):
		var item := pool[(start_idx + i) % pool.size()]
		var pos: Vector3 = item["pos"] as Vector3
		vps.append({
			"name": String(item["name"]),
			"pos": pos + Vector3(0.0, 120.0, 0.0),
			"radius_m": 220.0,
		})
	return vps


func _merge_pools(primary: Variant, secondary: Variant) -> Array[Dictionary]:
	var merged: Array[Dictionary] = []
	if primary is Array:
		for item in primary:
			if item is Dictionary:
				merged.append(item)
	if secondary is Array:
		for item in secondary:
			if item is Dictionary:
				merged.append(item)
	var by_alt := func(a: Dictionary, b: Dictionary) -> bool:
		return float(a.get("alt_m", 0.0)) < float(b.get("alt_m", 0.0))
	merged.sort_custom(by_alt)
	return merged


func _extract_pos(lm: Dictionary) -> Vector3:
	var raw: Variant = lm.get("local", lm.get("position", lm.get("pos", Vector3.ZERO)))
	if raw is Vector3:
		return raw as Vector3
	if raw is Array and (raw as Array).size() >= 3:
		var arr := raw as Array
		return Vector3(float(arr[0]), float(arr[1]), float(arr[2]))
	return Vector3.ZERO
