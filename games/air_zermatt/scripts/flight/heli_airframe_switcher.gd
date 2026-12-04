class_name HeliAirframeSwitcher
extends RefCounted
## Runtime airframe switcher for HeliBody without modifying heli_body.gd (SPEC §10).

const GENERATED_VISUAL_NAMES := [
	"FuselageMesh",
	"CanopyMesh",
	"SwashplateUpper",
	"ExteriorDecals",
	"CockpitInteriorMesh",
	"CockpitConsole",
	"SideHoistBoom",
	"CyclicStickPivot",
	"CollectiveLeverPivot",
	"PedalLeftPivot",
	"PedalRightPivot",
	"RotorBrakePivot",
	"SearchlightSpot",
	"SearchlightBulb",
	"NavBulbPort",
	"NavBulbStarboard",
	"NavLightPort",
	"NavLightStarboard",
	"StrobeBeaconTop",
	"StrobeBulbTop",
	"StrobeBeaconBelly",
	"StrobeBulbBelly",
]

const PRESERVED_NODE_NAMES := [
	"MainRotorSocket",
	"TailRotorSocket",
	"BellyHookSocket",
	"SideHoistSocket",
	"CockpitCameraSocket",
	"CockpitInstrumentsSocket",
	"BellyMirrorSocket",
	"SkidContactPoints",
	"IgeRayCast",
	"RotorWashParticles",
	"VisualRoot",
]


static func switch_heli_airframe(
	heli: HeliBody,
	aircraft_id_or_spec: Variant,
	brand: BrandCatalog = null,
	fuel_fraction: float = 0.65
) -> bool:
	if heli == null or not is_instance_valid(heli):
		return false

	var target_spec := _resolve_spec(aircraft_id_or_spec)
	if target_spec == null:
		return false

	var use_brand := brand if brand != null else (
		heli.brand if heli.brand != null else BrandCatalog.load_default()
	)
	var clamped_fuel := clampf(fuel_fraction, 0.0, 1.0)

	_cleanup_previous_visuals(heli)

	FleetMeshBuilder.ensure_standard_sockets(heli, target_spec)
	var main_sock := heli.get_node_or_null("MainRotorSocket") as Node3D
	if main_sock != null:
		main_sock.rotation = Vector3.ZERO
	var tail_sock := heli.get_node_or_null("TailRotorSocket") as Node3D
	if tail_sock != null:
		tail_sock.rotation = Vector3.ZERO

	var visuals := FleetMeshBuilder.build_aircraft_visuals(heli, use_brand, target_spec)

	heli.spec = target_spec
	heli.brand = use_brand
	heli.fuel_kg = target_spec.fuel_capacity_kg * clamped_fuel
	heli.mass = target_spec.get_default_payload_mass_kg(clamped_fuel)
	heli.set("_visuals", visuals)

	_sync_rotor_wash_radius(heli, target_spec)
	_refresh_heli_visual_state(heli)
	return true


static func _resolve_spec(aircraft_id_or_spec: Variant) -> HeliSpec:
	if aircraft_id_or_spec is HeliSpec:
		var direct_spec := aircraft_id_or_spec as HeliSpec
		if direct_spec.id.strip_edges().is_empty():
			return null
		return direct_spec
	if aircraft_id_or_spec is String:
		var key := String(aircraft_id_or_spec).strip_edges().to_lower()
		if key.is_empty():
			return null
		var path := "res://data/helicopters/%s.tres" % key
		if not ResourceLoader.exists(path):
			return null
		return ResourceLoader.load(path) as HeliSpec
	return null


static func _cleanup_previous_visuals(heli: HeliBody) -> void:
	var visual_root := heli.get_node_or_null("VisualRoot") as Node3D
	if visual_root != null:
		_clear_non_socket_children(visual_root)

	for sock_name in ["MainRotorSocket", "TailRotorSocket"]:
		var sock := heli.get_node_or_null(sock_name) as Node3D
		if sock != null:
			_clear_all_children(sock)

	for child in heli.get_children():
		if _should_remove_root_child(child):
			heli.remove_child(child)
			child.queue_free()


static func _should_remove_root_child(child: Node) -> bool:
	if child == null:
		return false
	if child.name in PRESERVED_NODE_NAMES:
		return false
	if child is CollisionShape3D:
		return false
	if child.name in GENERATED_VISUAL_NAMES:
		return true
	if child is MeshInstance3D or child is Light3D or child is Label3D:
		return true
	return false


static func _clear_non_socket_children(parent: Node) -> void:
	for child in parent.get_children():
		if child.name in PRESERVED_NODE_NAMES:
			continue
		parent.remove_child(child)
		child.queue_free()


static func _clear_all_children(parent: Node) -> void:
	for child in parent.get_children():
		parent.remove_child(child)
		child.queue_free()


static func _sync_rotor_wash_radius(heli: HeliBody, target_spec: HeliSpec) -> void:
	var wash := heli.get_node_or_null("RotorWashParticles") as GPUParticles3D
	if wash == null:
		return
	var pmat := wash.process_material as ParticleProcessMaterial
	if pmat != null:
		pmat.emission_ring_radius = maxf(target_spec.rotor_radius_m * 0.78, 2.5)
		pmat.emission_ring_inner_radius = maxf(target_spec.rotor_radius_m * 0.36, 1.0)


static func _refresh_heli_visual_state(heli: HeliBody) -> void:
	if heli.has_method("_update_lights_visuals"):
		heli.call("_update_lights_visuals")
	if heli.has_method("_update_cockpit_controls"):
		heli.call("_update_cockpit_controls")
	if heli.has_method("_update_rotor_visuals"):
		heli.call("_update_rotor_visuals", 0.0)
	heli.systems_changed.emit()
