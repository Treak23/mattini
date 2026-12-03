class_name Windsock
extends Node3D
## Animated orange/white windsock driven by WindField direction and speed (SPEC §8).

var _pivot: Node3D
var _wind: Vector3 = Vector3(4.0, 0.0, -2.0)
var _time: float = 0.0


func _ready() -> void:
	_build_geometry()


func set_wind_vector(wind: Vector3) -> void:
	_wind = wind


func _process(delta: float) -> void:
	_time += delta
	if _pivot == null:
		return
	var horiz := Vector2(_wind.x, _wind.z)
	var speed := horiz.length()
	if speed > 0.1:
		var target_yaw := atan2(_wind.x, _wind.z)
		_pivot.rotation.y = lerp_angle(_pivot.rotation.y, target_yaw, clampf(delta * 5.0, 0.0, 1.0))

	# Droop at low wind (~65 deg down), extend horizontal at >= 14 m/s + subtle flutter.
	var extend_t := clampf(speed / 14.0, 0.0, 1.0)
	var base_pitch := lerpf(deg_to_rad(65.0), deg_to_rad(6.0), extend_t)
	var flutter := sin(_time * (5.0 + speed * 0.7)) * deg_to_rad(4.0 + 3.0 * extend_t)
	_pivot.rotation.x = base_pitch + flutter


func _build_geometry() -> void:
	if _pivot != null:
		return
	var pole := MeshInstance3D.new()
	pole.name = "Pole"
	var cyl := CylinderMesh.new()
	cyl.top_radius = 0.05
	cyl.bottom_radius = 0.07
	cyl.height = 4.2
	cyl.radial_segments = 6
	pole.mesh = cyl
	pole.position = Vector3(0.0, 2.1, 0.0)
	var pole_mat := StandardMaterial3D.new()
	pole_mat.albedo_color = Color(0.86, 0.88, 0.90)
	pole.material_override = pole_mat
	add_child(pole)

	_pivot = Node3D.new()
	_pivot.name = "SockPivot"
	_pivot.position = Vector3(0.0, 4.15, 0.0)
	add_child(_pivot)

	# 4 alternating aviation orange & white cone rings along +Z from pivot.
	var colors := [
		Color(0.96, 0.35, 0.05),
		Color(0.96, 0.96, 0.96),
		Color(0.96, 0.35, 0.05),
		Color(0.96, 0.96, 0.96),
	]
	for i in 4:
		var seg := MeshInstance3D.new()
		var cone := CylinderMesh.new()
		cone.top_radius = 0.24 - float(i) * 0.035
		cone.bottom_radius = 0.28 - float(i) * 0.035
		cone.height = 0.48
		cone.radial_segments = 8
		seg.mesh = cone
		seg.rotation = Vector3(deg_to_rad(90.0), 0.0, 0.0)
		seg.position = Vector3(0.0, 0.0, 0.32 + float(i) * 0.46)
		var mat := StandardMaterial3D.new()
		mat.albedo_color = colors[i]
		mat.roughness = 0.75
		seg.material_override = mat
		_pivot.add_child(seg)
