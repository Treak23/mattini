class_name MissionSpawner
extends Node3D
## Spawns physical cargo loads, hover zones, marshallers, flares, and collars.
##
## Works uniformly on both the M1-M2 Proving Ground and real Stylized Zermatt
## landmark coordinates (Milestone 3+).

@export var terrain_height_query: Callable = Callable()

var jobs: ProvingJobs = null
var pickup_zone: HoverZone = null
var drop_zone: HoverZone = null

var _sites: Dictionary = {}
var _spawned_props: Array[Node] = []
var _active_cargo: CargoLoad = null
var _valley_marshaller: Marshaller = null
var _site_marshaller: Marshaller = null
var _collar_prop: Marshaller = null


func _ready() -> void:
	_ensure_core()


func configure_proving_ground_defaults() -> void:
	configure_world_sites({
		"valley_pad": ProvingGroundBuilder.VALLEY_PAD_POS,
		"construction_pickup": ProvingGroundBuilder.VALLEY_PAD_POS + Vector3(24.0, 0.0, 18.0),
		"hut_pad": ProvingGroundBuilder.RIDGE_PAD_POS,
		"construction_collar": ProvingGroundBuilder.RIDGE_PAD_POS + Vector3(-16.0, 0.0, 14.0),
		"rescue_cliff": ProvingGroundBuilder.CLIFF_LEDGE_POS,
		"viewpoints": [
			{"name": "Canyon Overlook", "pos": Vector3(0.0, 2150.0, -340.0), "radius_m": 180.0},
			{"name": "Cliff Glacier Face", "pos": Vector3(-420.0, 2880.0, -500.0), "radius_m": 180.0},
			{"name": "High Ridge Crest", "pos": Vector3(540.0, 3380.0, -680.0), "radius_m": 180.0},
		],
	})


func configure_from_landmarks(landmarks: Array, heliport_pos: Vector3) -> void:
	## Build mission site coordinates dynamically from Stylized Zermatt landmarks.
	var huts: Array[Dictionary] = []
	var peaks: Array[Dictionary] = []
	var passes: Array[Dictionary] = []

	for lm in landmarks:
		if not (lm is Dictionary):
			continue
		var kind := str(lm.get("kind", ""))
		var pos_val: Variant = lm.get("local", lm.get("position", lm.get("pos", Vector3.ZERO)))
		var pos: Vector3 = pos_val if pos_val is Vector3 else Vector3.ZERO
		var dist_h := Vector2(pos.x - heliport_pos.x, pos.z - heliport_pos.z).length()
		var entry := {
			"name": str(lm.get("name", "Alpine Site")),
			"pos": pos,
			"dist": dist_h,
		}
		if kind == "hut" and dist_h >= 600.0:
			huts.append(entry)
		elif kind == "peak" and dist_h >= 600.0:
			peaks.append(entry)
		elif kind == "pass" and dist_h >= 800.0:
			passes.append(entry)

	var by_dist := func(a: Dictionary, b: Dictionary) -> bool:
		return float(a["dist"]) < float(b["dist"])
	huts.sort_custom(by_dist)
	peaks.sort_custom(by_dist)
	passes.sort_custom(by_dist)

	var hut_pos: Vector3 = (
		huts[0]["pos"] as Vector3
		if not huts.is_empty()
		else heliport_pos + Vector3(1200.0, 1450.0, -1400.0)
	)
	var rescue_pos: Vector3 = (
		passes[0]["pos"] as Vector3
		if not passes.is_empty()
		else heliport_pos + Vector3(-850.0, 1180.0, -950.0)
	)
	# Keep construction collar cleanly on the 12 m x 12 m hut pad surface (+0.05 m).
	var collar_pos: Vector3 = hut_pos + Vector3(3.2, 0.05, 2.8)

	var vps: Array[Dictionary] = []
	for p in peaks.slice(0, 3):
		var peak_pos: Vector3 = p["pos"] as Vector3
		vps.append({
			"name": p["name"],
			"pos": peak_pos + Vector3(0.0, 140.0, 0.0),
			"radius_m": 260.0,
		})
	while vps.size() < 3:
		var idx := vps.size()
		vps.append({
			"name": "Alpine Vista %d" % (idx + 1),
			"pos": heliport_pos + Vector3(600.0 * (idx + 1), 1100.0 + idx * 350.0, -900.0),
			"radius_m": 220.0,
		})

	configure_world_sites({
		"valley_pad": heliport_pos,
		"construction_pickup": heliport_pos + Vector3(7.5, 0.05, 7.5),
		"hut_pad": hut_pos,
		"construction_collar": collar_pos,
		"rescue_cliff": rescue_pos,
		"viewpoints": vps,
	})


func configure_world_sites(sites: Dictionary) -> void:
	_ensure_core()
	_sites = sites.duplicate(true)
	jobs.valley_pad_pos = _sites.get("valley_pad", Vector3(0.0, 1620.0, 0.0))
	jobs.construction_pickup_pos = _sites.get("construction_pickup", Vector3(22.0, 1620.0, 14.0))
	jobs.hut_pad_pos = _sites.get("hut_pad", Vector3(1100.0, 3300.0, -900.0))
	jobs.construction_collar_pos = _sites.get(
		"construction_collar",
		Vector3(1130.0, 3300.0, -865.0)
	)
	jobs.rescue_cliff_pos = _sites.get("rescue_cliff", Vector3(-650.0, 2800.0, -450.0))
	var vp_list: Variant = _sites.get("viewpoints", [])
	if vp_list is Array and not (vp_list as Array).is_empty():
		var typed_vps: Array[Dictionary] = []
		for item in vp_list:
			if item is Dictionary:
				typed_vps.append(item)
		if not typed_vps.is_empty():
			jobs.vip_viewpoints = typed_vps


func spawn_job(job_type: ProvingJobs.JobType) -> CargoLoad:
	## Clear previous job props, spawn loads/zones/marshallers, and start job state machine.
	_ensure_core()
	clear_props()
	pickup_zone.reset()
	drop_zone.reset()
	pickup_zone.set_active(false)
	drop_zone.set_active(false)

	var pickup_pos := jobs.construction_pickup_pos
	_valley_marshaller = Marshaller.create(Marshaller.Role.GROUND_CREW)
	_valley_marshaller.position = pickup_pos + Vector3(3.2, 0.0, 2.5)
	_add_prop(_valley_marshaller)

	match job_type:
		ProvingJobs.JobType.VIP_SIGHTSEEING:
			_active_cargo = null
		ProvingJobs.JobType.HUT_SUPPLY:
			_active_cargo = _spawn_cargo(LoadMeshBuilder.LoadType.SUPPLY_NET, pickup_pos)
			pickup_zone.global_position = _active_cargo.get_hook_global_position()
			pickup_zone.completion_callout = "Hooked!"
			pickup_zone.set_active(true)
			drop_zone.global_position = jobs.hut_pad_pos + Vector3(0.0, 1.0, 0.0)
			drop_zone.completion_callout = "Load set!"
			drop_zone.set_active(true)
			_site_marshaller = Marshaller.create(Marshaller.Role.GROUND_CREW)
			_site_marshaller.position = jobs.hut_pad_pos + Vector3(3.5, 0.0, 2.5)
			_add_prop(_site_marshaller)
		ProvingJobs.JobType.CONSTRUCTION_LONGLINE:
			_active_cargo = _spawn_cargo(LoadMeshBuilder.LoadType.STEEL_LIFT_TOWER, pickup_pos)
			pickup_zone.global_position = _active_cargo.get_hook_global_position()
			pickup_zone.completion_callout = "Hooked!"
			pickup_zone.set_active(true)
			drop_zone.global_position = jobs.construction_collar_pos + Vector3(0.0, 2.1, 0.0)
			drop_zone.completion_callout = "Tower seated in collar!"
			drop_zone.set_active(true)
			_collar_prop = Marshaller.create(Marshaller.Role.COLLAR_TARGET)
			_collar_prop.position = jobs.construction_collar_pos
			_add_prop(_collar_prop)
			_site_marshaller = Marshaller.create(Marshaller.Role.GROUND_CREW)
			_site_marshaller.position = jobs.construction_collar_pos + Vector3(3.8, 0.0, 0.0)
			_add_prop(_site_marshaller)
		ProvingJobs.JobType.SIDE_HOIST_RESCUE:
			_active_cargo = _spawn_cargo(
				LoadMeshBuilder.LoadType.RESCUE_MEDIC_STRETCHER,
				jobs.valley_pad_pos + Vector3(1.2, 2.5, 0.0)
			)
			drop_zone.global_position = jobs.rescue_cliff_pos + Vector3(0.0, 1.0, 0.0)
			drop_zone.completion_callout = "Patient secured!"
			drop_zone.set_active(true)
			_site_marshaller = Marshaller.create(Marshaller.Role.RESCUE_MEDIC)
			_site_marshaller.position = jobs.rescue_cliff_pos
			_add_prop(_site_marshaller)

	jobs.start_job(job_type)
	return _active_cargo


func get_active_cargo() -> CargoLoad:
	return _active_cargo


func clear_props() -> void:
	for prop in _spawned_props:
		if is_instance_valid(prop):
			prop.queue_free()
	_spawned_props.clear()
	_active_cargo = null
	_valley_marshaller = null
	_site_marshaller = null
	_collar_prop = null


func reset_jobs() -> void:
	_ensure_core()
	clear_props()
	pickup_zone.reset()
	drop_zone.reset()
	pickup_zone.set_active(false)
	drop_zone.set_active(false)
	jobs.reset_job()


func _spawn_cargo(type: LoadMeshBuilder.LoadType, pos: Vector3) -> CargoLoad:
	var load_node := CargoLoad.create(type)
	load_node.terrain_height_query = terrain_height_query
	var spec := LoadMeshBuilder.get_load_spec(type)
	var col_size: Vector3 = spec.get("collider_size", Vector3.ONE)
	load_node.position = pos + Vector3(0.0, col_size.y * 0.5 + 0.05, 0.0)
	_add_prop(load_node)
	return load_node


func _add_prop(node: Node) -> void:
	add_child(node)
	_spawned_props.append(node)


func _ensure_core() -> void:
	if jobs == null:
		jobs = ProvingJobs.new()
		jobs.name = "ProvingJobs"
		add_child(jobs)
	if pickup_zone == null:
		pickup_zone = HoverZone.new()
		pickup_zone.name = "PickupHoverZone"
		pickup_zone.zone_id = "pickup"
		add_child(pickup_zone)
	if drop_zone == null:
		drop_zone = HoverZone.new()
		drop_zone.name = "DropHoverZone"
		drop_zone.zone_id = "drop"
		add_child(drop_zone)
	jobs.configure_zones(pickup_zone, drop_zone)
