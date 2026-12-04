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
var _active_blast_rings: Array[Dictionary] = []
var _last_blast_ring: Node3D = null


func _ready() -> void:
	_ensure_core()


func _process(delta: float) -> void:
	if delta > 0.0 and not _active_blast_rings.is_empty():
		step_blast_rings(delta)


func configure_proving_ground_defaults() -> void:
	configure_world_sites({
		"valley_pad": ProvingGroundBuilder.VALLEY_PAD_POS,
		"construction_pickup": ProvingGroundBuilder.VALLEY_PAD_POS + Vector3(24.0, 0.0, 18.0),
		"hut_pad": ProvingGroundBuilder.RIDGE_PAD_POS,
		"construction_collar": ProvingGroundBuilder.RIDGE_PAD_POS + Vector3(-16.0, 0.0, 14.0),
		"rescue_cliff": ProvingGroundBuilder.CLIFF_LEDGE_POS,
		"heli_ski_drop": ProvingGroundBuilder.RIDGE_PAD_POS,
		"avalanche_blast": Vector3(520.0, 3260.0, -740.0),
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

	var heli_ski_pos: Vector3 = (
		hut_pos
		if hut_pos.y >= ProvingJobs.HELI_SKI_MIN_ELEV_M
		else heliport_pos + Vector3(1400.0, 1650.0, -1300.0)
	)
	for candidate_list in [peaks, passes, huts]:
		for item: Dictionary in candidate_list:
			var cand_pos: Vector3 = item["pos"] as Vector3
			if cand_pos.y >= ProvingJobs.HELI_SKI_MIN_ELEV_M:
				heli_ski_pos = cand_pos
				break
		if heli_ski_pos.y >= ProvingJobs.HELI_SKI_MIN_ELEV_M:
			break

	var avalanche_pos: Vector3 = rescue_pos
	if not peaks.is_empty():
		avalanche_pos = (peaks[0]["pos"] as Vector3) + Vector3(40.0, -25.0, -30.0)
	elif not passes.is_empty():
		avalanche_pos = passes[0]["pos"] as Vector3

	configure_world_sites({
		"valley_pad": heliport_pos,
		"construction_pickup": heliport_pos + Vector3(7.5, 0.05, 7.5),
		"hut_pad": hut_pos,
		"construction_collar": collar_pos,
		"rescue_cliff": rescue_pos,
		"heli_ski_drop": heli_ski_pos,
		"avalanche_blast": avalanche_pos,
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
	jobs.heli_ski_drop_pos = _sites.get("heli_ski_drop", jobs.hut_pad_pos)
	jobs.avalanche_blast_pos = _sites.get(
		"avalanche_blast",
		jobs.hut_pad_pos + Vector3(60.0, -40.0, -60.0)
	)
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
	_reset_hover_zones_to_defaults()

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
		ProvingJobs.JobType.HELI_SKI_DROP:
			_active_cargo = null
			_site_marshaller = Marshaller.create(Marshaller.Role.GROUND_CREW)
			_site_marshaller.position = jobs.heli_ski_drop_pos + Vector3(3.5, 0.0, 2.5)
			_add_prop(_site_marshaller)
		ProvingJobs.JobType.AVALANCHE_CONTROL:
			_active_cargo = _spawn_avalanche_charge_cargo(pickup_pos)
			pickup_zone.global_position = _active_cargo.get_hook_global_position()
			pickup_zone.completion_callout = "Charge hooked!"
			pickup_zone.set_active(true)
			drop_zone.global_position = jobs.avalanche_blast_pos
			drop_zone.target_radius_m = ProvingJobs.AVALANCHE_RADIUS_M
			drop_zone.min_vertical_offset_m = -ProvingJobs.AVALANCHE_MAX_HEIGHT_M
			drop_zone.max_vertical_offset_m = 2.0
			drop_zone.stabilization_duration_s = 0.4
			drop_zone.completion_callout = "Over cornice! Release charge!"
			drop_zone.set_active(true)
			_site_marshaller = Marshaller.create(Marshaller.Role.RESCUE_MEDIC)
			_site_marshaller.position = jobs.avalanche_blast_pos
			_add_prop(_site_marshaller)

	jobs.start_job(job_type)
	return _active_cargo


func get_active_cargo() -> CargoLoad:
	return _active_cargo


func get_last_blast_ring() -> Node3D:
	if _last_blast_ring != null and is_instance_valid(_last_blast_ring):
		return _last_blast_ring
	return null


func clear_props() -> void:
	for prop in _spawned_props:
		if is_instance_valid(prop):
			prop.queue_free()
	_spawned_props.clear()
	_active_blast_rings.clear()
	_last_blast_ring = null
	_active_cargo = null
	_valley_marshaller = null
	_site_marshaller = null
	_collar_prop = null


func reset_jobs() -> void:
	_ensure_core()
	clear_props()
	_reset_hover_zones_to_defaults()
	jobs.reset_job()


## Spawns a procedural flat-shaded expanding Snow-Plume Blast Ring (`Node3D`) at [param blast_pos].
func spawn_snow_plume_blast_ring(blast_pos: Vector3) -> Node3D:
	var ring_root := Node3D.new()
	ring_root.name = "SnowPlumeBlastRing"
	ring_root.position = blast_pos

	var ring_mesh_inst := MeshInstance3D.new()
	ring_mesh_inst.name = "BlastRingMesh"
	ring_mesh_inst.mesh = _build_blast_ring_mesh(2.5, 1.4, 16)
	ring_mesh_inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	ring_root.add_child(ring_mesh_inst)

	var puff_mesh := _build_snow_puff_mesh(1.15)
	var puffs: Array[MeshInstance3D] = []
	var puff_count := 12
	for i in range(puff_count):
		var angle := TAU * float(i) / float(puff_count)
		var puff := MeshInstance3D.new()
		puff.name = "SnowPuff_%d" % i
		puff.mesh = puff_mesh
		puff.position = Vector3(cos(angle) * 2.2, 0.5, sin(angle) * 2.2)
		puff.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		ring_root.add_child(puff)
		puffs.append(puff)

	_add_prop(ring_root)
	_last_blast_ring = ring_root
	_active_blast_rings.append({
		"node": ring_root,
		"ring": ring_mesh_inst,
		"puffs": puffs,
		"age_s": 0.0,
		"duration_s": 4.5,
	})
	return ring_root


## Advances active snow-plume blast ring expansion animations by [param delta] seconds.
func step_blast_rings(delta: float) -> void:
	for entry in _active_blast_rings:
		var ring_root: Node3D = entry["node"]
		if not is_instance_valid(ring_root):
			continue
		entry["age_s"] = float(entry["age_s"]) + delta
		var t := clampf(float(entry["age_s"]) / maxf(float(entry["duration_s"]), 0.1), 0.0, 1.0)
		var ease_out := 1.0 - pow(1.0 - t, 2.4)

		var ring_mesh: MeshInstance3D = entry["ring"]
		if is_instance_valid(ring_mesh):
			var r_scale := lerpf(1.0, 11.5, ease_out)
			var y_scale := lerpf(1.0, 0.35, t)
			ring_mesh.scale = Vector3(r_scale, y_scale, r_scale)

		var puffs: Array[MeshInstance3D] = entry["puffs"]
		var count := puffs.size()
		for i in range(count):
			var puff: MeshInstance3D = puffs[i]
			if not is_instance_valid(puff):
				continue
			var angle := TAU * float(i) / float(maxi(count, 1))
			var radial := lerpf(2.2, 26.0, ease_out)
			var rise := sin(t * PI) * 8.5 + t * 2.5
			var p_scale := lerpf(1.0, 2.8, sin(minf(t * 1.25, 1.0) * PI * 0.5)) * (1.0 - t * 0.45)
			puff.position = Vector3(cos(angle) * radial, rise, sin(angle) * radial)
			puff.scale = Vector3.ONE * maxf(p_scale, 0.25)


func _reset_hover_zones_to_defaults() -> void:
	pickup_zone.reset()
	drop_zone.reset()
	pickup_zone.set_active(false)
	drop_zone.set_active(false)
	drop_zone.target_radius_m = 2.0
	drop_zone.min_vertical_offset_m = -1.5
	drop_zone.max_vertical_offset_m = 3.0
	drop_zone.stabilization_duration_s = 1.5


func _spawn_avalanche_charge_cargo(pos: Vector3) -> CargoLoad:
	var load_node := CargoLoad.create(LoadMeshBuilder.LoadType.CONCRETE_BUCKET)
	load_node.load_name = "Avalanche Charge Canister"
	load_node.mass = 120.0
	load_node.drag_area_m2 = 0.85
	load_node.hook_offset_local = Vector3(0.0, 0.85, 0.0)
	load_node.shadow_radius_m = 0.65
	load_node.terrain_height_query = terrain_height_query

	var load_mesh := load_node.get_node_or_null("LoadMesh") as MeshInstance3D
	if load_mesh != null:
		load_mesh.mesh = _build_avalanche_charge_mesh()
	var hook_sock := load_node.get_node_or_null("HookSocket") as Marker3D
	if hook_sock != null:
		hook_sock.position = load_node.hook_offset_local
	var col_shape := load_node.get_node_or_null("LoadCollider") as CollisionShape3D
	if col_shape != null and col_shape.shape is BoxShape3D:
		(col_shape.shape as BoxShape3D).size = Vector3(0.85, 1.35, 0.85)
		col_shape.position = Vector3.ZERO
	load_node.position = pos + Vector3(0.0, 1.35 * 0.5 + 0.05, 0.0)
	_add_prop(load_node)
	return load_node


func _build_avalanche_charge_mesh() -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_smooth_group(-1)
	var safety_orange := Color(0.98, 0.36, 0.05)
	var hazard_yellow := Color(0.98, 0.82, 0.12)
	var steel_dark := Color(0.20, 0.23, 0.27)
	LoadMeshBuilder._add_frustum(st, -0.58, 0.34, -0.32, 0.36, 8, steel_dark)
	LoadMeshBuilder._add_frustum(st, -0.32, 0.36, 0.32, 0.36, 8, safety_orange)
	LoadMeshBuilder._add_frustum(st, 0.32, 0.36, 0.48, 0.30, 8, hazard_yellow)
	LoadMeshBuilder._add_box(st, Vector3(0.0, 0.68, 0.0), Vector3(0.16, 0.40, 0.16), steel_dark)
	st.generate_normals()
	var mesh := st.commit()
	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.vertex_color_is_srgb = true
	mat.roughness = 0.65
	mat.metallic = 0.2
	mesh.surface_set_material(0, mat)
	return mesh


func _build_blast_ring_mesh(radius_m: float, band_width_m: float, sides: int) -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_smooth_group(-1)
	var snow_col := Color(0.95, 0.98, 1.0, 0.92)
	var inner_r := maxf(radius_m - band_width_m * 0.5, 0.2)
	var outer_r := radius_m + band_width_m * 0.5
	for i in range(sides):
		var a0 := TAU * float(i) / float(sides)
		var a1 := TAU * float(i + 1) / float(sides)
		var i0 := Vector3(cos(a0) * inner_r, 0.15, sin(a0) * inner_r)
		var i1 := Vector3(cos(a1) * inner_r, 0.15, sin(a1) * inner_r)
		var o0 := Vector3(cos(a0) * outer_r, 0.85, sin(a0) * outer_r)
		var o1 := Vector3(cos(a1) * outer_r, 0.85, sin(a1) * outer_r)
		LoadMeshBuilder._add_quad_outward(st, i0, o0, o1, i1, Vector3.UP, snow_col)
	st.generate_normals()
	var mesh := st.commit()
	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.vertex_color_is_srgb = true
	mat.roughness = 0.52
	mesh.surface_set_material(0, mat)
	return mesh


func _build_snow_puff_mesh(radius_m: float) -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_smooth_group(-1)
	var col := Color(0.94, 0.97, 1.0)
	var top := Vector3(0.0, radius_m, 0.0)
	var bot := Vector3(0.0, -radius_m * 0.7, 0.0)
	var ring: Array[Vector3] = [
		Vector3(radius_m, 0.0, 0.0),
		Vector3(0.0, 0.0, radius_m),
		Vector3(-radius_m, 0.0, 0.0),
		Vector3(0.0, 0.0, -radius_m),
	]
	for i in range(4):
		var p0 := ring[i]
		var p1 := ring[(i + 1) % 4]
		var out_top := (top + p0 + p1).normalized()
		var out_bot := (bot + p0 + p1).normalized()
		LoadMeshBuilder._add_tri_outward(st, top, p1, p0, out_top, col)
		LoadMeshBuilder._add_tri_outward(st, bot, p0, p1, out_bot, col)
	st.generate_normals()
	var mesh := st.commit()
	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.vertex_color_is_srgb = true
	mat.roughness = 0.58
	mesh.surface_set_material(0, mat)
	return mesh


func _on_avalanche_detonated(blast_pos: Vector3) -> void:
	if _active_cargo != null and is_instance_valid(_active_cargo):
		_active_cargo.visible = false
		_active_cargo.freeze = true
	spawn_snow_plume_blast_ring(blast_pos)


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
		if not jobs.avalanche_detonated.is_connected(_on_avalanche_detonated):
			jobs.avalanche_detonated.connect(_on_avalanche_detonated)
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
