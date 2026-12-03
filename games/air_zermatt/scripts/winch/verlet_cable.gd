class_name VerletCable
extends Node3D
## 20-node Verlet rope simulation and ImmediateMesh 3D tube renderer.
##
## Sags realistically under gravity when slack, pulls taut under tension, and
## clamps intermediate nodes above terrain height queries without injecting
## unstable impulses into the helicopter flight physics.

const DEFAULT_NODE_COUNT: int = 20
const CONSTRAINT_ITERS: int = 8
const GROUND_CLEARANCE_M: float = 0.08
const CABLE_RADIUS_M: float = 0.026
const GRAVITY_MPS2: float = 9.81
const DAMPING: float = 0.94

var node_count: int = DEFAULT_NODE_COUNT
var cable_radius_m: float = CABLE_RADIUS_M
var ground_clearance_m: float = GROUND_CLEARANCE_M
var terrain_height_query: Callable = Callable()
var cable_color: Color = Color(0.18, 0.21, 0.25, 1.0)
var marker_color: Color = Color(0.95, 0.42, 0.08, 1.0)

var _nodes: PackedVector3Array = PackedVector3Array()
var _prev_nodes: PackedVector3Array = PackedVector3Array()
var _initialized: bool = false
var _mesh_instance: MeshInstance3D = null
var _immediate_mesh: ImmediateMesh = null
var _material: StandardMaterial3D = null


func _ready() -> void:
	_ensure_mesh()


func reset_line(top_world: Vector3, bottom_world: Vector3) -> void:
	## Reset all Verlet nodes linearly between endpoints.
	var count := maxi(node_count, 2)
	_nodes.resize(count)
	_prev_nodes.resize(count)
	for i in range(count):
		var t := float(i) / float(count - 1)
		var p := top_world.lerp(bottom_world, t)
		_nodes[i] = p
		_prev_nodes[i] = p
	_initialized = true


func step_cable(
	dt: float,
	top_world: Vector3,
	bottom_world: Vector3,
	target_length_m: float,
	is_taut: bool = false
) -> void:
	## Advance the Verlet curve and rebuild the ImmediateMesh 3D cable geometry.
	var count := maxi(node_count, 2)
	if not _initialized or _nodes.size() != count:
		reset_line(top_world, bottom_world)

	var direct_dist := top_world.distance_to(bottom_world)
	if is_taut or direct_dist >= maxf(target_length_m - 0.02, 0.0):
		for i in range(count):
			var t := float(i) / float(count - 1)
			var p := top_world.lerp(bottom_world, t)
			if i > 0 and i < count - 1:
				p = _clamp_to_terrain(p)
			_nodes[i] = p
			_prev_nodes[i] = p
	else:
		var clamped_dt := clampf(dt, 0.0, 0.05)
		var grav := Vector3(0.0, -GRAVITY_MPS2, 0.0) * (clamped_dt * clamped_dt)
		for i in range(1, count - 1):
			var cur := _nodes[i]
			var vel := (cur - _prev_nodes[i]) * DAMPING
			_prev_nodes[i] = cur
			_nodes[i] = cur + vel + grav

		var effective_len := maxf(target_length_m, direct_dist)
		var seg_len := effective_len / float(count - 1)
		for _iter in range(CONSTRAINT_ITERS):
			_nodes[0] = top_world
			_nodes[count - 1] = bottom_world
			for i in range(count - 1):
				var a := _nodes[i]
				var b := _nodes[i + 1]
				var diff := b - a
				var d := diff.length()
				if d > 1e-6:
					var corr := diff * ((d - seg_len) / d)
					if i == 0:
						_nodes[i + 1] = b - corr
					elif i + 1 == count - 1:
						_nodes[i] = a + corr
					else:
						_nodes[i] = a + corr * 0.5
						_nodes[i + 1] = b - corr * 0.5
			for i in range(1, count - 1):
				_nodes[i] = _clamp_to_terrain(_nodes[i])

		_nodes[0] = top_world
		_nodes[count - 1] = bottom_world

	rebuild_mesh()


func get_nodes() -> PackedVector3Array:
	return _nodes.duplicate()


func get_node_count() -> int:
	return _nodes.size()


func get_total_curve_length() -> float:
	var total := 0.0
	for i in range(_nodes.size() - 1):
		total += _nodes[i].distance_to(_nodes[i + 1])
	return total


func get_mesh_instance() -> MeshInstance3D:
	_ensure_mesh()
	return _mesh_instance


func clear_mesh() -> void:
	if _immediate_mesh != null:
		_immediate_mesh.clear_surfaces()


func rebuild_mesh() -> void:
	## Emit a 4-sided flat-shaded prism strip along the Verlet polyline.
	_ensure_mesh()
	_immediate_mesh.clear_surfaces()
	var count := _nodes.size()
	if count < 2:
		return

	var total_span := _nodes[0].distance_to(_nodes[count - 1])
	if total_span < 0.01 and get_total_curve_length() < 0.01:
		return

	var rings: Array[PackedVector3Array] = []
	for i in range(count):
		var tangent := _compute_tangent(i)
		var up_ref := Vector3.FORWARD if absf(tangent.dot(Vector3.UP)) > 0.92 else Vector3.UP
		var right := tangent.cross(up_ref).normalized()
		var fwd := right.cross(tangent).normalized()
		var center := _nodes[i]
		var r := cable_radius_m
		var ring := PackedVector3Array([
			center + right * r,
			center + fwd * r,
			center - right * r,
			center - fwd * r,
		])
		rings.append(ring)

	_immediate_mesh.surface_begin(Mesh.PRIMITIVE_TRIANGLES, _material)
	for i in range(count - 1):
		var r0 := rings[i]
		var r1 := rings[i + 1]
		var seg_col := marker_color if i >= count - 3 else cable_color
		for side in range(4):
			var next_side := (side + 1) % 4
			var a := r0[side]
			var b := r0[next_side]
			var c := r1[next_side]
			var d := r1[side]
			_emit_quad_cw(a, b, c, d, seg_col)
	_immediate_mesh.surface_end()


func _emit_quad_cw(
	a: Vector3,
	b: Vector3,
	c: Vector3,
	d: Vector3,
	col: Color
) -> void:
	# Clockwise winding in Godot gives outward front-face normal (brain.md H16)
	var n1 := (c - a).cross(b - a).normalized()
	_immediate_mesh.surface_set_normal(n1)
	_immediate_mesh.surface_set_color(col)
	_immediate_mesh.surface_add_vertex(a)
	_immediate_mesh.surface_add_vertex(b)
	_immediate_mesh.surface_add_vertex(c)

	var n2 := (d - a).cross(c - a).normalized()
	_immediate_mesh.surface_set_normal(n2)
	_immediate_mesh.surface_set_color(col)
	_immediate_mesh.surface_add_vertex(a)
	_immediate_mesh.surface_add_vertex(c)
	_immediate_mesh.surface_add_vertex(d)


func _compute_tangent(idx: int) -> Vector3:
	var count := _nodes.size()
	var t := Vector3.DOWN
	if idx == 0:
		t = _nodes[1] - _nodes[0]
	elif idx == count - 1:
		t = _nodes[count - 1] - _nodes[count - 2]
	else:
		t = _nodes[idx + 1] - _nodes[idx - 1]
	return t.normalized() if t.length_squared() > 1e-8 else Vector3.DOWN


func _clamp_to_terrain(point: Vector3) -> Vector3:
	if not terrain_height_query.is_valid():
		return point
	var h_val: Variant = terrain_height_query.call(point)
	if h_val is float or h_val is int:
		var h := float(h_val)
		if is_finite(h) and point.y < h + ground_clearance_m:
			return Vector3(point.x, h + ground_clearance_m, point.z)
	return point


func _ensure_mesh() -> void:
	if _mesh_instance != null:
		return
	_immediate_mesh = ImmediateMesh.new()
	_material = StandardMaterial3D.new()
	_material.vertex_color_use_as_albedo = true
	_material.vertex_color_is_srgb = true
	_material.roughness = 0.85
	_material.metallic = 0.25

	_mesh_instance = MeshInstance3D.new()
	_mesh_instance.name = "CableMesh"
	_mesh_instance.mesh = _immediate_mesh
	_mesh_instance.top_level = true
	_mesh_instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	add_child(_mesh_instance)
