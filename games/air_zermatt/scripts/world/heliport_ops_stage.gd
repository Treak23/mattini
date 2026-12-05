class_name HeliportOpsStage
extends Node3D
## M5 3D Heliport Operations Compound, Parked Fleet Stage, and Camera Framing (SPEC §3, §9, §10).

const FLEET_ORDER: Array[String] = ["lama", "h125", "h130", "bell429"]

const VIEW_FOVS := {
	"title": 54.0,
	"loadout": 58.0,
	"contracts": 62.0,
	"hangar": 60.0,
}

const PARKING_SLOTS := [
	{"pos": Vector3(-12.0, 0.08, 20.0), "yaw_deg": -28.0},
	{"pos": Vector3(2.0, 0.08, 21.5), "yaw_deg": -15.0},
	{"pos": Vector3(-22.0, 0.08, 12.0), "yaw_deg": -45.0},
]

const WORKSHOP_SLOTS := [
	{"pos": Vector3(19.0, 0.08, 13.0), "yaw_deg": 25.0},
	{"pos": Vector3(19.0, 0.08, 23.5), "yaw_deg": 20.0},
]

var _heliport_pos: Vector3 = ProvingGroundBuilder.VALLEY_PAD_POS
var _brand: BrandCatalog = null
var _stage_mat: StandardMaterial3D = null
var _marker_emissive_mat: StandardMaterial3D = null
var _floodlight_emissive_mat: StandardMaterial3D = null

var _compound_root: Node3D = null
var _parked_fleet_root: Node3D = null
var _parked_nodes: Dictionary = {}
var _workshop_active_markers: Node3D = null
var _snow_dressing_root: Node3D = null
var _floodlights: Array[SpotLight3D] = []
var _snowline_elevation_m: float = 2950.0
var _winter_amount: float = 0.0
var _night_factor: float = 0.0


func configure_stage(heliport_pos: Vector3, brand: BrandCatalog = null) -> void:
	_heliport_pos = heliport_pos
	_brand = brand if brand != null else BrandCatalog.load_default()
	position = _heliport_pos
	if _stage_mat == null:
		_stage_mat = _make_stage_material()

	_clear_compound()
	_compound_root = Node3D.new()
	_compound_root.name = "CompoundProps"
	add_child(_compound_root)

	_parked_fleet_root = Node3D.new()
	_parked_fleet_root.name = "ParkedFleetRoot"
	add_child(_parked_fleet_root)

	_build_apron_extensions(_compound_root)
	_build_fuel_bowser(_compound_root, Vector3(-12.2, 0.06, 7.5))
	_build_staged_rigging_props(_compound_root)
	_build_workshop_bay(_compound_root, Vector3(19.0, 0.08, 13.0))
	_build_fato_perimeter_markers(_compound_root)
	_build_hangar_floodlights(_compound_root)
	_build_snow_dressing(_compound_root)
	set_season_snowline(_snowline_elevation_m, _winter_amount)
	set_night_factor(_night_factor)


func update_parked_fleet(fleet_state: Dictionary, active_aircraft_id: String) -> void:
	if _compound_root == null:
		configure_stage(_heliport_pos, _brand)
	_clear_parked_fleet()

	var ordered_ids := _collect_fleet_ids(fleet_state)
	var apron_idx := 0
	var workshop_idx := 0

	for ac_id in ordered_ids:
		if ac_id == active_aircraft_id:
			continue
		var raw_entry: Variant = fleet_state.get(ac_id, {})
		if not (raw_entry is Dictionary):
			continue
		var ship: Dictionary = raw_entry
		if not bool(ship.get("owned", false)):
			continue

		var grounded_days := int(
			ship.get("grounded_days_remaining", ship.get("grounded_days", 0))
		)
		var is_grounded := grounded_days > 0 or not bool(ship.get("airworthy", true))

		var ship_node := FleetMeshBuilder.create_standalone_aircraft_node(ac_id, _brand)
		ship_node.name = "ParkedShip_%s" % ac_id
		_hide_rotor_blur_discs(ship_node)

		if is_grounded:
			var wslot: Dictionary = WORKSHOP_SLOTS[mini(workshop_idx, WORKSHOP_SLOTS.size() - 1)]
			var wpos: Vector3 = wslot["pos"] as Vector3
			if workshop_idx >= WORKSHOP_SLOTS.size():
				wpos += Vector3(0.0, 0.0, float(workshop_idx - WORKSHOP_SLOTS.size() + 1) * 10.0)
			ship_node.position = wpos
			ship_node.rotation_degrees = Vector3(0.0, float(wslot["yaw_deg"]), 0.0)
			ship_node.set_meta("parked_zone", "workshop")
			ship_node.set_meta("grounded", true)
			workshop_idx += 1
		else:
			var pslot: Dictionary = PARKING_SLOTS[mini(apron_idx, PARKING_SLOTS.size() - 1)]
			var ppos: Vector3 = pslot["pos"] as Vector3
			if apron_idx >= PARKING_SLOTS.size():
				ppos += Vector3(-float(apron_idx - PARKING_SLOTS.size() + 1) * 10.0, 0.0, 0.0)
			ship_node.position = ppos
			ship_node.rotation_degrees = Vector3(0.0, float(pslot["yaw_deg"]), 0.0)
			ship_node.set_meta("parked_zone", "apron")
			ship_node.set_meta("grounded", false)
			apron_idx += 1

		_parked_fleet_root.add_child(ship_node)
		_parked_nodes[ac_id] = ship_node

	if _workshop_active_markers != null:
		_workshop_active_markers.visible = workshop_idx > 0


func get_parked_ship_node(aircraft_id: String) -> Node3D:
	return _parked_nodes.get(aircraft_id, null) as Node3D


func get_parked_aircraft_nodes() -> Array[Node3D]:
	var out: Array[Node3D] = []
	for node in _parked_nodes.values():
		if node is Node3D and is_instance_valid(node):
			out.append(node as Node3D)
	return out


func get_stage_camera_transform(view_id: String) -> Dictionary:
	var origin := global_position if is_inside_tree() else _heliport_pos
	var cam_offset := Vector3(8.5, 3.2, -9.5)
	var look_offset := Vector3(-2.2, 1.3, 0.5)
	var fov := float(VIEW_FOVS.get("loadout", 58.0))

	match view_id:
		"title":
			cam_offset = Vector3(7.5, 3.8, -14.5)
			look_offset = Vector3(-22.0, 6.2, 14.0)
			fov = float(VIEW_FOVS["title"])
		"loadout":
			cam_offset = Vector3(8.5, 3.2, -9.5)
			look_offset = Vector3(-2.2, 1.3, 0.5)
			fov = float(VIEW_FOVS["loadout"])
		"contracts":
			cam_offset = Vector3(16.0, 26.0, 34.0)
			look_offset = Vector3(-12.0, 8.0, -48.0)
			fov = float(VIEW_FOVS["contracts"])
		"hangar":
			cam_offset = Vector3(-8.0, 9.5, 36.0)
			look_offset = Vector3(4.0, 1.8, 16.0)
			fov = float(VIEW_FOVS["hangar"])

	var cam_pos := origin + cam_offset
	var look_target := origin + look_offset
	var basis := Basis.looking_at((look_target - cam_pos).normalized(), Vector3.UP)
	return {
		"transform": Transform3D(basis, cam_pos),
		"fov": fov,
	}


func _collect_fleet_ids(fleet_state: Dictionary) -> Array[String]:
	var ids: Array[String] = []
	for ac_id in FLEET_ORDER:
		if fleet_state.has(ac_id):
			ids.append(ac_id)
	for key in fleet_state.keys():
		var k := String(key)
		if not (k in ids):
			ids.append(k)
	return ids


func set_season_snowline(elev_m: float, winter_amount: float) -> void:
	_snowline_elevation_m = elev_m
	_winter_amount = clampf(winter_amount, 0.0, 1.0)
	if _snow_dressing_root != null and is_instance_valid(_snow_dressing_root):
		var show_snow := _winter_amount > 0.05 and _heliport_pos.y >= _snowline_elevation_m - 60.0
		_snow_dressing_root.visible = show_snow
		if show_snow:
			_snow_dressing_root.scale = Vector3(1.0, clampf(_winter_amount, 0.3, 1.0), 1.0)


func set_night_factor(nf: float) -> void:
	_night_factor = clampf(nf, 0.0, 1.0)
	var energy := lerpf(2.4, 6.8, _night_factor)
	for spot in _floodlights:
		if spot != null and is_instance_valid(spot):
			spot.light_energy = energy
	if _floodlight_emissive_mat != null:
		_floodlight_emissive_mat.emission_energy_multiplier = lerpf(1.2, 4.0, _night_factor)
	if _marker_emissive_mat != null:
		_marker_emissive_mat.emission_energy_multiplier = lerpf(1.0, 2.8, _night_factor)


func get_floodlights() -> Array[SpotLight3D]:
	return _floodlights


func is_snow_dressing_visible() -> bool:
	return (
		_snow_dressing_root != null
		and is_instance_valid(_snow_dressing_root)
		and _snow_dressing_root.visible
	)


func _clear_compound() -> void:
	_clear_parked_fleet()
	if _compound_root != null and is_instance_valid(_compound_root):
		_compound_root.queue_free()
		_compound_root = null
	if _parked_fleet_root != null and is_instance_valid(_parked_fleet_root):
		_parked_fleet_root.queue_free()
		_parked_fleet_root = null
	_workshop_active_markers = null
	_snow_dressing_root = null
	_floodlights.clear()


func _clear_parked_fleet() -> void:
	for node in _parked_nodes.values():
		if node is Node and is_instance_valid(node):
			(node as Node).queue_free()
	_parked_nodes.clear()


func _hide_rotor_blur_discs(ship_node: Node3D) -> void:
	for disc_name in ["MainRotorBlurDisc", "TailRotorBlurDisc"]:
		var disc := ship_node.find_child(disc_name, true, false) as Node3D
		if disc != null:
			disc.visible = false


func _build_apron_extensions(parent: Node3D) -> void:
	var apron_root := Node3D.new()
	apron_root.name = "SecondaryParkingAprons"
	parent.add_child(apron_root)

	var st := H125MeshBuilder._begin_flat_st()
	var concrete := Color(0.31, 0.33, 0.36, 1.0)
	var plinth := Color(0.44, 0.43, 0.41, 1.0)
	var stripe := Color(0.95, 0.78, 0.16, 1.0)
	var slate := _brand.slate_dark if _brand != null else Color(0.14, 0.16, 0.19, 1.0)

	for i in PARKING_SLOTS.size():
		var slot: Dictionary = PARKING_SLOTS[i]
		var pos: Vector3 = slot["pos"] as Vector3
		var base_c := Vector3(pos.x, -2.96, pos.z)
		H125MeshBuilder._add_box(st, base_c, Vector3(9.4, 6.0, 9.4), plinth)
		H125MeshBuilder._add_box(st, Vector3(pos.x, 0.05, pos.z), Vector3(9.0, 0.04, 9.0), concrete)
		H125MeshBuilder._add_box(st, Vector3(pos.x, 0.08, pos.z - 2.6), Vector3(3.6, 0.02, 0.28), stripe)
		H125MeshBuilder._add_box(st, Vector3(pos.x, 0.08, pos.z), Vector3(0.28, 0.02, 5.2), stripe)
		# Wheel/skid chocks along parking spot edge
		for sx in [-1.1, 1.1]:
			H125MeshBuilder._add_box(
				st, Vector3(pos.x + sx, 0.14, pos.z - 1.9), Vector3(0.32, 0.12, 0.24), slate
			)

	var mesh := _commit_srgb_mesh(st)
	var inst := MeshInstance3D.new()
	inst.name = "ApronExtensionMesh"
	inst.mesh = mesh
	apron_root.add_child(inst)


func _build_fuel_bowser(parent: Node3D, pos: Vector3) -> void:
	var bowser := Node3D.new()
	bowser.name = "FuelBowser"
	bowser.position = pos
	parent.add_child(bowser)

	var st := H125MeshBuilder._begin_flat_st()
	var tank_yellow := Color(0.94, 0.74, 0.14, 1.0)
	var red := _brand.primary_red if _brand != null else Color(0.84, 0.12, 0.15, 1.0)
	var white := _brand.secondary_white if _brand != null else Color(0.95, 0.96, 0.97, 1.0)
	var slate := _brand.slate_dark if _brand != null else Color(0.14, 0.16, 0.19, 1.0)

	# Skid chassis & wheels
	H125MeshBuilder._add_box(st, Vector3(0.0, 0.34, 0.0), Vector3(1.8, 0.24, 3.6), slate)
	for sx in [-0.92, 0.92]:
		for sz in [-1.15, 1.15]:
			H125MeshBuilder._add_taper_tube_hex(
				st, Vector3(sx - 0.14, 0.28, sz), Vector3(sx + 0.14, 0.28, sz), 0.28, 0.28, slate
			)
	# Horizontal cylindrical fuel tank
	H125MeshBuilder._add_taper_tube_hex(
		st, Vector3(0.0, 1.06, -1.55), Vector3(0.0, 1.06, 1.15), 0.68, 0.68, tank_yellow
	)
	# Red/white aviation hazard collar & pump cabinet
	H125MeshBuilder._add_taper_tube_hex(
		st, Vector3(0.0, 1.06, -0.35), Vector3(0.0, 1.06, 0.05), 0.70, 0.70, red
	)
	H125MeshBuilder._add_box(st, Vector3(0.0, 0.96, 1.50), Vector3(1.45, 1.05, 0.65), white)
	H125MeshBuilder._add_box(st, Vector3(0.0, 1.10, 1.84), Vector3(0.65, 0.45, 0.08), slate)
	# Hose reel & grounding bollards
	H125MeshBuilder._add_taper_tube_hex(
		st, Vector3(0.75, 0.92, 1.48), Vector3(0.96, 0.92, 1.48), 0.22, 0.22, red
	)
	for bx in [-1.25, 1.25]:
		H125MeshBuilder._add_taper_tube_hex(
			st, Vector3(bx, 0.0, -2.05), Vector3(bx, 0.85, -2.05), 0.08, 0.08, tank_yellow
		)

	var inst := MeshInstance3D.new()
	inst.name = "FuelBowserMesh"
	inst.mesh = _commit_srgb_mesh(st)
	bowser.add_child(inst)


func _build_staged_rigging_props(parent: Node3D) -> void:
	var props_root := Node3D.new()
	props_root.name = "StagedRiggingProps"
	parent.add_child(props_root)

	var red := _brand.primary_red if _brand != null else Color(0.84, 0.12, 0.15, 1.0)
	var white := _brand.secondary_white if _brand != null else Color(0.95, 0.96, 0.97, 1.0)
	var slate := _brand.slate_dark if _brand != null else Color(0.14, 0.16, 0.19, 1.0)

	# 1. Cargo net bundle on wooden pallet
	var cargo := Node3D.new()
	cargo.name = "RigProp_CargoNet"
	cargo.position = Vector3(-11.5, 0.06, -5.5)
	props_root.add_child(cargo)
	var st_cargo := H125MeshBuilder._begin_flat_st()
	var wood := Color(0.56, 0.40, 0.22, 1.0)
	var net_olive := Color(0.32, 0.40, 0.24, 1.0)
	var crate_tan := Color(0.72, 0.64, 0.48, 1.0)
	H125MeshBuilder._add_box(st_cargo, Vector3(0.0, 0.09, 0.0), Vector3(1.8, 0.18, 1.8), wood)
	H125MeshBuilder._add_box(
		st_cargo, Vector3(-0.28, 0.56, 0.0), Vector3(0.85, 0.76, 1.25), crate_tan
	)
	H125MeshBuilder._add_box(
		st_cargo, Vector3(0.45, 0.46, 0.12), Vector3(0.65, 0.56, 0.95), crate_tan * 0.9
	)
	H125MeshBuilder._add_box(st_cargo, Vector3(0.0, 0.62, 0.0), Vector3(1.62, 0.66, 1.42), net_olive)
	H125MeshBuilder._add_beam(
		st_cargo, Vector3(-0.75, 0.98, -0.65), Vector3(0.0, 1.38, 0.0), 0.04, slate
	)
	H125MeshBuilder._add_beam(
		st_cargo, Vector3(0.75, 0.98, 0.65), Vector3(0.0, 1.38, 0.0), 0.04, slate
	)
	var cargo_inst := MeshInstance3D.new()
	cargo_inst.name = "CargoNetMesh"
	cargo_inst.mesh = _commit_srgb_mesh(st_cargo)
	cargo.add_child(cargo_inst)

	# 2. External ski basket rack with alpine skis
	var ski := Node3D.new()
	ski.name = "RigProp_SkiBasket"
	ski.position = Vector3(-11.5, 0.06, -8.5)
	props_root.add_child(ski)
	var st_ski := H125MeshBuilder._begin_flat_st()
	var alu := Color(0.74, 0.78, 0.82, 1.0)
	H125MeshBuilder._add_box(st_ski, Vector3(0.0, 0.14, 0.0), Vector3(1.75, 0.24, 0.75), alu)
	for sz in [-0.34, 0.34]:
		H125MeshBuilder._add_beam(st_ski, Vector3(-0.86, 0.52, sz), Vector3(0.86, 0.52, sz), 0.04, alu)
	for sx in [-0.84, 0.84]:
		H125MeshBuilder._add_beam(st_ski, Vector3(sx, 0.24, -0.34), Vector3(sx, 0.52, -0.34), 0.04, alu)
		H125MeshBuilder._add_beam(st_ski, Vector3(sx, 0.24, 0.34), Vector3(sx, 0.52, 0.34), 0.04, alu)
	for i in 4:
		var zoff := -0.22 + float(i) * 0.15
		H125MeshBuilder._add_box(
			st_ski, Vector3(0.0, 0.32, zoff), Vector3(1.62, 0.05, 0.09),
			red if i % 2 == 0 else white
		)
	var ski_inst := MeshInstance3D.new()
	ski_inst.name = "SkiBasketMesh"
	ski_inst.mesh = _commit_srgb_mesh(st_ski)
	ski.add_child(ski_inst)

	# 3. EMS rescue crate & orange hoist stretcher container
	var rescue := Node3D.new()
	rescue.name = "RigProp_RescueCrate"
	rescue.position = Vector3(11.5, 0.06, 8.5)
	props_root.add_child(rescue)
	var st_res := H125MeshBuilder._begin_flat_st()
	var orange := Color(0.98, 0.42, 0.08, 1.0)
	H125MeshBuilder._add_box(st_res, Vector3(0.0, 0.38, 0.0), Vector3(1.6, 0.72, 1.05), red)
	H125MeshBuilder._add_box(st_res, Vector3(0.0, 0.76, 0.0), Vector3(1.64, 0.08, 1.09), white)
	H125MeshBuilder._add_box(st_res, Vector3(0.0, 0.88, 0.0), Vector3(1.95, 0.14, 0.62), orange)
	H125MeshBuilder._add_taper_tube_hex(
		st_res, Vector3(1.25, 0.0, 0.65), Vector3(1.25, 0.62, 0.65), 0.22, 0.06, orange
	)
	var res_inst := MeshInstance3D.new()
	res_inst.name = "RescueCrateMesh"
	res_inst.mesh = _commit_srgb_mesh(st_res)
	rescue.add_child(res_inst)


func _build_workshop_bay(parent: Node3D, center: Vector3) -> void:
	var bay := Node3D.new()
	bay.name = "WorkshopBay"
	bay.position = center
	parent.add_child(bay)

	var concrete := Color(0.28, 0.30, 0.34, 1.0)
	var plinth := Color(0.42, 0.42, 0.40, 1.0)
	var orange := Color(0.98, 0.42, 0.06, 1.0)
	var yellow := Color(0.95, 0.78, 0.16, 1.0)
	var red := _brand.primary_red if _brand != null else Color(0.84, 0.12, 0.15, 1.0)
	var slate := _brand.slate_dark if _brand != null else Color(0.14, 0.16, 0.19, 1.0)

	var st := H125MeshBuilder._begin_flat_st()
	# Concrete workshop pad extending over both workshop slots
	H125MeshBuilder._add_box(st, Vector3(0.0, -3.02, 5.2), Vector3(11.0, 6.0, 21.0), plinth)
	H125MeshBuilder._add_box(st, Vector3(0.0, -0.02, 5.2), Vector3(10.6, 0.08, 20.6), concrete)
	# Overhead maintenance gantry frame
	for sx in [-4.5, 4.5]:
		for sz in [-3.5, 3.5]:
			H125MeshBuilder._add_box(st, Vector3(sx, 2.4, sz), Vector3(0.24, 4.8, 0.24), slate)
	H125MeshBuilder._add_box(st, Vector3(0.0, 4.85, -3.5), Vector3(9.4, 0.28, 0.28), yellow)
	H125MeshBuilder._add_box(st, Vector3(0.0, 4.85, 3.5), Vector3(9.4, 0.28, 0.28), yellow)
	H125MeshBuilder._add_box(st, Vector3(-4.5, 4.85, 0.0), Vector3(0.28, 0.28, 7.2), slate)
	H125MeshBuilder._add_box(st, Vector3(4.5, 4.85, 0.0), Vector3(0.28, 0.28, 7.2), slate)

	# Maintenance Work Stand + Tool Cabinet
	var stand := Node3D.new()
	stand.name = "WorkStand"
	stand.position = Vector3(-3.3, 0.0, 0.5)
	bay.add_child(stand)
	var st_stand := H125MeshBuilder._begin_flat_st()
	H125MeshBuilder._add_box(st_stand, Vector3(0.0, 1.35, 0.0), Vector3(0.95, 0.12, 2.1), yellow)
	for sx in [-0.4, 0.4]:
		for sz in [-0.95, 0.95]:
			H125MeshBuilder._add_beam(st_stand, Vector3(sx, 0.0, sz), Vector3(sx, 1.35, sz), 0.06, slate)
	H125MeshBuilder._add_beam(
		st_stand, Vector3(-0.42, 1.85, -0.95), Vector3(-0.42, 1.85, 0.95), 0.05, yellow
	)
	H125MeshBuilder._add_box(st_stand, Vector3(-0.5, 0.65, 2.1), Vector3(0.7, 1.25, 1.15), red)
	var stand_inst := MeshInstance3D.new()
	stand_inst.name = "WorkStandMesh"
	stand_inst.mesh = _commit_srgb_mesh(st_stand)
	stand.add_child(stand_inst)

	# Orange Maintenance Cones (kept visible when grounded ships occupy workshop, or subtly staged)
	_workshop_active_markers = Node3D.new()
	_workshop_active_markers.name = "MaintenanceCones"
	_workshop_active_markers.visible = false
	bay.add_child(_workshop_active_markers)
	var st_cones := H125MeshBuilder._begin_flat_st()
	var cone_pts := [
		Vector3(-3.6, 0.0, -3.4),
		Vector3(3.6, 0.0, -3.4),
		Vector3(-3.6, 0.0, 3.8),
		Vector3(3.6, 0.0, 3.8),
	]
	for cpt in cone_pts:
		H125MeshBuilder._add_box(
			st_cones, cpt + Vector3(0.0, 0.03, 0.0), Vector3(0.42, 0.06, 0.42), slate
		)
		H125MeshBuilder._add_taper_tube_hex(
			st_cones, cpt + Vector3(0.0, 0.06, 0.0), cpt + Vector3(0.0, 0.68, 0.0),
			0.18, 0.04, orange
		)
	var cones_inst := MeshInstance3D.new()
	cones_inst.name = "MaintenanceConesMesh"
	cones_inst.mesh = _commit_srgb_mesh(st_cones)
	_workshop_active_markers.add_child(cones_inst)

	var bay_inst := MeshInstance3D.new()
	bay_inst.name = "WorkshopBayMesh"
	bay_inst.mesh = _commit_srgb_mesh(st)
	bay.add_child(bay_inst)


func _build_fato_perimeter_markers(parent: Node3D) -> void:
	var markers_root := Node3D.new()
	markers_root.name = "FatoPerimeterMarkers"
	parent.add_child(markers_root)

	if _marker_emissive_mat == null:
		_marker_emissive_mat = StandardMaterial3D.new()
		_marker_emissive_mat.albedo_color = Color(0.24, 0.96, 0.44, 1.0)
		_marker_emissive_mat.emission_enabled = true
		_marker_emissive_mat.emission = Color(0.24, 0.96, 0.44, 1.0)
		_marker_emissive_mat.emission_energy_multiplier = 1.4
		_marker_emissive_mat.roughness = 0.3

	var st_bezel := H125MeshBuilder._begin_flat_st()
	var st_lens := H125MeshBuilder._begin_flat_st()
	var bezel_col := Color(0.14, 0.16, 0.19, 1.0)
	var lens_col := Color(0.32, 0.98, 0.48, 1.0)
	var edge := 12.6
	var offsets := [-8.5, 0.0, 8.5]
	var pts: Array[Vector3] = []
	for off in offsets:
		pts.append(Vector3(off, 0.07, -edge))
		pts.append(Vector3(off, 0.07, edge))
		pts.append(Vector3(-edge, 0.07, off))
		pts.append(Vector3(edge, 0.07, off))
	for pt in pts:
		H125MeshBuilder._add_box(st_bezel, pt, Vector3(0.42, 0.04, 0.42), bezel_col)
		H125MeshBuilder._add_box(
			st_lens, pt + Vector3(0.0, 0.02, 0.0), Vector3(0.22, 0.03, 0.22), lens_col
		)

	var bezel_inst := MeshInstance3D.new()
	bezel_inst.name = "FatoBezelMesh"
	bezel_inst.mesh = _commit_srgb_mesh(st_bezel)
	markers_root.add_child(bezel_inst)

	st_lens.generate_normals()
	var lens_mesh := st_lens.commit()
	lens_mesh.surface_set_material(0, _marker_emissive_mat)
	var lens_inst := MeshInstance3D.new()
	lens_inst.name = "FatoLensMesh"
	lens_inst.mesh = lens_mesh
	markers_root.add_child(lens_inst)


func _build_hangar_floodlights(parent: Node3D) -> void:
	var lights_root := Node3D.new()
	lights_root.name = "HangarFloodlights"
	parent.add_child(lights_root)

	if _floodlight_emissive_mat == null:
		_floodlight_emissive_mat = StandardMaterial3D.new()
		_floodlight_emissive_mat.albedo_color = Color(1.0, 0.92, 0.78, 1.0)
		_floodlight_emissive_mat.emission_enabled = true
		_floodlight_emissive_mat.emission = Color(1.0, 0.85, 0.60, 1.0)
		_floodlight_emissive_mat.emission_energy_multiplier = 1.6
		_floodlight_emissive_mat.roughness = 0.2

	var st_housing := H125MeshBuilder._begin_flat_st()
	var st_lamp := H125MeshBuilder._begin_flat_st()
	var slate := _brand.slate_dark if _brand != null else Color(0.14, 0.16, 0.19, 1.0)
	var lamp_col := Color(1.0, 0.92, 0.78, 1.0)

	var configs := [
		{"pos": Vector3(11.9, 6.2, -13.5), "target": Vector3(-2.0, 0.2, -2.0)},
		{"pos": Vector3(11.9, 6.2, -10.0), "target": Vector3(0.0, 0.2, 0.5)},
		{"pos": Vector3(11.9, 6.2, -6.5), "target": Vector3(-4.0, 0.2, 8.0)},
		{"pos": Vector3(14.6, 4.9, 13.0), "target": Vector3(19.0, 0.2, 16.0)},
	]

	for i in configs.size():
		var cfg: Dictionary = configs[i]
		var pos: Vector3 = cfg["pos"] as Vector3
		var target: Vector3 = cfg["target"] as Vector3
		H125MeshBuilder._add_box(st_housing, pos, Vector3(0.45, 0.28, 0.65), slate)
		H125MeshBuilder._add_box(
			st_lamp, pos + Vector3(-0.14, -0.06, 0.0), Vector3(0.14, 0.18, 0.52), lamp_col
		)

		var spot := SpotLight3D.new()
		spot.name = "ApronFloodlight_%d" % i
		spot.position = pos
		spot.light_color = Color(1.0, 0.84, 0.62)
		spot.light_energy = 2.6
		spot.spot_range = 34.0
		spot.spot_attenuation = 1.2
		spot.spot_angle = 54.0
		spot.spot_angle_attenuation = 1.15
		spot.shadow_enabled = false
		spot.basis = Basis.looking_at((target - pos).normalized(), Vector3.UP)
		lights_root.add_child(spot)
		_floodlights.append(spot)

	var housing_inst := MeshInstance3D.new()
	housing_inst.name = "FloodlightHousingsMesh"
	housing_inst.mesh = _commit_srgb_mesh(st_housing)
	lights_root.add_child(housing_inst)

	st_lamp.generate_normals()
	var lamp_mesh := st_lamp.commit()
	lamp_mesh.surface_set_material(0, _floodlight_emissive_mat)
	var lamp_inst := MeshInstance3D.new()
	lamp_inst.name = "FloodlightLampsMesh"
	lamp_inst.mesh = lamp_mesh
	lights_root.add_child(lamp_inst)


func _build_snow_dressing(parent: Node3D) -> void:
	_snow_dressing_root = Node3D.new()
	_snow_dressing_root.name = "ApronSnowDressing"
	_snow_dressing_root.visible = false
	parent.add_child(_snow_dressing_root)

	var st := H125MeshBuilder._begin_flat_st()
	var snow_col := Color(0.92, 0.95, 0.99, 1.0)
	var snow_shadow := Color(0.84, 0.90, 0.97, 1.0)

	# Plowed snow berms around outer FATO perimeter (clear of central |x|<=10, |z|<=10 pad)
	H125MeshBuilder._add_box(st, Vector3(0.0, 0.22, -13.6), Vector3(26.0, 0.36, 0.9), snow_col)
	H125MeshBuilder._add_box(st, Vector3(0.0, 0.22, 13.6), Vector3(26.0, 0.36, 0.9), snow_col)
	H125MeshBuilder._add_box(st, Vector3(-13.6, 0.22, 0.0), Vector3(0.9, 0.36, 26.0), snow_col)
	H125MeshBuilder._add_box(st, Vector3(13.6, 0.22, 0.0), Vector3(0.9, 0.36, 26.0), snow_shadow)

	# Snow banks around secondary parking aprons and workshop edges
	for slot in PARKING_SLOTS:
		var pos: Vector3 = slot["pos"] as Vector3
		H125MeshBuilder._add_box(
			st, Vector3(pos.x, 0.20, pos.z + 4.3), Vector3(8.6, 0.30, 0.75), snow_col
		)
		H125MeshBuilder._add_box(
			st, Vector3(pos.x - 4.3, 0.20, pos.z), Vector3(0.75, 0.30, 8.2), snow_shadow
		)
	H125MeshBuilder._add_box(st, Vector3(19.0, 5.06, 13.0), Vector3(9.8, 0.18, 7.6), snow_col)
	H125MeshBuilder._add_box(st, Vector3(20.0, 7.95, -10.0), Vector3(16.8, 0.22, 14.8), snow_col)

	var inst := MeshInstance3D.new()
	inst.name = "ApronSnowDressingMesh"
	inst.mesh = _commit_srgb_mesh(st)
	_snow_dressing_root.add_child(inst)


func _commit_srgb_mesh(st: SurfaceTool) -> ArrayMesh:
	st.generate_normals()
	var mesh := st.commit()
	if _stage_mat == null:
		_stage_mat = _make_stage_material()
	mesh.surface_set_material(0, _stage_mat)
	return mesh


func _make_stage_material() -> StandardMaterial3D:
	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.vertex_color_is_srgb = true
	mat.roughness = 0.64
	mat.metallic = 0.12
	return mat
