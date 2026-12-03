class_name CargoLoad
extends RigidBody3D
## Scripted flat-shaded low-poly RigidBody3D sling/hoist load with crisp ground shadow.
##
## Supports Supply Net (350 kg), Concrete Bucket (650 kg), Steel Lift Tower (800 kg),
## and Rescue Medic + Stretcher (180 kg), tracking impacts and projecting a crisp
## ground-shadow disc directly below the load for diegetic depth perception.

signal impact_detected(speed_mps: float, load_name: String)

@export var load_type: LoadMeshBuilder.LoadType = LoadMeshBuilder.LoadType.SUPPLY_NET
@export var is_attached: bool = false

var load_name: String = "Supply Net"
var drag_area_m2: float = 1.6
var hook_offset_local: Vector3 = Vector3(0.0, 1.15, 0.0)
var shadow_radius_m: float = 0.95
var terrain_height_query: Callable = Callable()
var last_ground_height_m: float = NAN
var last_agl_m: float = 0.0

var _hook_socket: Marker3D = null
var _mesh_instance: MeshInstance3D = null
var _collision_shape: CollisionShape3D = null
var _shadow_disc: MeshInstance3D = null
var _prev_vel: Vector3 = Vector3.ZERO
var _configured: bool = false


static func create(type: LoadMeshBuilder.LoadType) -> CargoLoad:
	var node := CargoLoad.new()
	node.load_type = type
	node.configure(type)
	return node


func _ready() -> void:
	if not _configured:
		configure(load_type)
	contact_monitor = true
	max_contacts_reported = 4
	if not body_entered.is_connected(_on_body_entered):
		body_entered.connect(_on_body_entered)


func configure(type: LoadMeshBuilder.LoadType) -> void:
	load_type = type
	var spec := LoadMeshBuilder.get_load_spec(type)
	load_name = spec.get("name", "Cargo")
	mass = float(spec.get("mass_kg", 350.0))
	drag_area_m2 = float(spec.get("drag_area_m2", 1.5))
	hook_offset_local = spec.get("hook_offset", Vector3(0.0, 1.0, 0.0))
	shadow_radius_m = float(spec.get("shadow_radius_m", 0.9))
	linear_damp = 0.15
	angular_damp = 0.85

	_ensure_children()
	_mesh_instance.mesh = LoadMeshBuilder.build_load_mesh(type)

	var box := BoxShape3D.new()
	box.size = spec.get("collider_size", Vector3.ONE)
	_collision_shape.shape = box
	_collision_shape.position = spec.get("collider_center", Vector3.ZERO)
	_hook_socket.position = hook_offset_local
	_shadow_disc.mesh = LoadMeshBuilder.build_shadow_disc_mesh(shadow_radius_m)
	_configured = true


func get_hook_global_position() -> Vector3:
	if _hook_socket != null:
		return _hook_socket.global_position
	return global_position + global_basis * hook_offset_local


func get_hook_local_offset() -> Vector3:
	return hook_offset_local


func get_shadow_disc() -> MeshInstance3D:
	return _shadow_disc


func update_ground_shadow(ground_query: Callable = Callable()) -> void:
	## Update the crisp ground-shadow disc directly beneath the load.
	if _shadow_disc == null:
		return
	var query := ground_query if ground_query.is_valid() else terrain_height_query
	var hit_pos := Vector3(global_position.x, global_position.y - 2.0, global_position.z)
	var hit_normal := Vector3.UP
	var found := false

	if is_inside_tree() and get_world_3d() != null:
		var space := get_world_3d().direct_space_state
		if space != null:
			var params := PhysicsRayQueryParameters3D.create(
				global_position,
				global_position + Vector3(0.0, -150.0, 0.0)
			)
			params.exclude = [get_rid()]
			var res := space.intersect_ray(params)
			if not res.is_empty():
				hit_pos = res["position"]
				hit_normal = res.get("normal", Vector3.UP)
				found = true

	if not found and query.is_valid():
		var h_val: Variant = query.call(global_position)
		if h_val is float or h_val is int:
			var h := float(h_val)
			if is_finite(h):
				hit_pos = Vector3(global_position.x, h, global_position.z)
				found = true

	_shadow_disc.visible = found
	if not found:
		last_ground_height_m = NAN
		last_agl_m = 0.0
		return

	last_ground_height_m = hit_pos.y
	last_agl_m = maxf(global_position.y - hit_pos.y, 0.0)
	_shadow_disc.global_position = hit_pos + hit_normal * 0.04
	var up := hit_normal.normalized() if hit_normal.length_squared() > 1e-4 else Vector3.UP
	var ref := Vector3.FORWARD if absf(up.dot(Vector3.FORWARD)) < 0.9 else Vector3.RIGHT
	var right := up.cross(ref).normalized()
	var fwd := right.cross(up).normalized()
	var s := clampf(0.85 + last_agl_m * 0.018, 0.85, 1.85)
	_shadow_disc.global_basis = Basis(right * s, up, fwd * s)
	_shadow_disc.transparency = clampf(last_agl_m * 0.008, 0.0, 0.55)


func _physics_process(_delta: float) -> void:
	_prev_vel = linear_velocity
	update_ground_shadow()


func _on_body_entered(_body: Node) -> void:
	var delta_v := (linear_velocity - _prev_vel).length()
	var speed := maxf(delta_v, _prev_vel.length())
	if speed > 0.6:
		impact_detected.emit(speed, load_name)


func _ensure_children() -> void:
	if _mesh_instance == null:
		_mesh_instance = MeshInstance3D.new()
		_mesh_instance.name = "LoadMesh"
		_mesh_instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
		add_child(_mesh_instance)
	if _collision_shape == null:
		_collision_shape = CollisionShape3D.new()
		_collision_shape.name = "LoadCollider"
		add_child(_collision_shape)
	if _hook_socket == null:
		_hook_socket = Marker3D.new()
		_hook_socket.name = "HookSocket"
		add_child(_hook_socket)
	if _shadow_disc == null:
		_shadow_disc = MeshInstance3D.new()
		_shadow_disc.name = "GroundShadowDisc"
		_shadow_disc.top_level = true
		_shadow_disc.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(_shadow_disc)
