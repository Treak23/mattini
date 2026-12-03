class_name CrashExplosionFx
extends Node3D
## Multi-stage helicopter crash fireball, shockwave flash, flying debris, and black smoke plume.

const DEBRIS_COUNT := 14
const FLASH_DURATION_S := 0.45
const FIREBALL_DURATION_S := 1.15

var _elapsed_s: float = 0.0
var _spawn_y: float = 0.0
var _flash_light: OmniLight3D = null
var _fireball_mesh: MeshInstance3D = null
var _fireball_mat: StandardMaterial3D = null
var _smoke_particles: GPUParticles3D = null
var _ember_particles: GPUParticles3D = null
var _debris_items: Array[Dictionary] = []


func _ready() -> void:
	name = "CrashExplosionFx"
	top_level = true
	_spawn_y = global_position.y
	_build_flash_light()
	_build_fireball()
	_build_debris()
	_build_smoke_and_embers()


func setup_at(world_pos: Vector3) -> void:
	global_position = world_pos
	_spawn_y = world_pos.y


func _process(delta: float) -> void:
	if delta <= 0.0:
		return
	_elapsed_s += delta
	_update_flash()
	_update_fireball()
	_update_debris(delta)


func _build_flash_light() -> void:
	_flash_light = OmniLight3D.new()
	_flash_light.name = "ShockwaveFlashLight"
	_flash_light.position = Vector3(0.0, 1.4, 0.0)
	_flash_light.light_color = Color(1.0, 0.72, 0.34)
	_flash_light.light_energy = 28.0
	_flash_light.omni_range = 42.0
	_flash_light.omni_attenuation = 1.2
	add_child(_flash_light)


func _build_fireball() -> void:
	_fireball_mesh = MeshInstance3D.new()
	_fireball_mesh.name = "FireballMesh"
	_fireball_mesh.position = Vector3(0.0, 1.1, 0.0)

	var sphere := SphereMesh.new()
	sphere.radius = 1.2
	sphere.height = 2.4
	sphere.radial_segments = 10
	sphere.rings = 6
	_fireball_mesh.mesh = sphere
	_fireball_mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF

	_fireball_mat = StandardMaterial3D.new()
	_fireball_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_fireball_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_fireball_mat.albedo_color = Color(1.0, 0.85, 0.45, 0.95)
	_fireball_mat.emission_enabled = true
	_fireball_mat.emission = Color(1.0, 0.52, 0.12)
	_fireball_mat.emission_energy_multiplier = 6.0
	_fireball_mesh.material_override = _fireball_mat
	_fireball_mesh.scale = Vector3.ONE * 0.6
	add_child(_fireball_mesh)


func _build_debris() -> void:
	var debris_root := Node3D.new()
	debris_root.name = "DebrisChunks"
	add_child(debris_root)

	var red_mat := StandardMaterial3D.new()
	red_mat.albedo_color = Color(0.84, 0.12, 0.15)
	red_mat.roughness = 0.65

	var char_mat := StandardMaterial3D.new()
	char_mat.albedo_color = Color(0.14, 0.14, 0.16)
	char_mat.roughness = 0.88

	for i in DEBRIS_COUNT:
		var chunk := MeshInstance3D.new()
		chunk.name = "DebrisChunk_%d" % i
		var box := BoxMesh.new()
		var sx := 0.20 + fmod(float(i) * 0.17, 0.32)
		var sy := 0.08 + fmod(float(i) * 0.11, 0.14)
		var sz := 0.24 + fmod(float(i) * 0.23, 0.42)
		box.size = Vector3(sx, sy, sz)
		chunk.mesh = box
		chunk.material_override = red_mat if (i % 3 == 0) else char_mat
		chunk.position = Vector3(0.0, 0.85, 0.0)
		debris_root.add_child(chunk)

		var angle := TAU * float(i) / float(DEBRIS_COUNT) + 0.21 * float(i % 4)
		var horiz_spd := 6.5 + float(i % 5) * 2.4
		var vert_spd := 7.5 + float((i * 3) % 5) * 2.1
		var vel := Vector3(cos(angle) * horiz_spd, vert_spd, sin(angle) * horiz_spd)
		var spin := Vector3(
			2.5 + float(i % 4) * 1.9,
			-3.2 + float((i * 2) % 5) * 1.7,
			1.8 + float((i + 1) % 3) * 2.2
		)
		_debris_items.append({
			"node": chunk,
			"vel": vel,
			"spin": spin,
			"settled": false,
		})


func _build_smoke_and_embers() -> void:
	_smoke_particles = GPUParticles3D.new()
	_smoke_particles.name = "SmokeColumnParticles"
	_smoke_particles.position = Vector3(0.0, 0.8, 0.0)
	_smoke_particles.amount = 48
	_smoke_particles.lifetime = 3.8
	_smoke_particles.emitting = true

	var smat := ParticleProcessMaterial.new()
	smat.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_SPHERE
	smat.emission_sphere_radius = 1.3
	smat.direction = Vector3(0.0, 1.0, 0.0)
	smat.spread = 18.0
	smat.initial_velocity_min = 3.6
	smat.initial_velocity_max = 7.2
	smat.gravity = Vector3(0.6, 1.4, 0.3)
	smat.scale_min = 1.2
	smat.scale_max = 3.8
	smat.color = Color(0.08, 0.08, 0.09, 0.78)
	_smoke_particles.process_material = smat

	var puff := SphereMesh.new()
	puff.radius = 0.65
	puff.height = 1.15
	puff.radial_segments = 7
	puff.rings = 4
	var puff_mat := StandardMaterial3D.new()
	puff_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	puff_mat.albedo_color = Color(0.09, 0.09, 0.10, 0.72)
	puff_mat.roughness = 0.95
	puff.material = puff_mat
	_smoke_particles.draw_pass_1 = puff
	add_child(_smoke_particles)

	_ember_particles = GPUParticles3D.new()
	_ember_particles.name = "FireEmberParticles"
	_ember_particles.position = Vector3(0.0, 0.55, 0.0)
	_ember_particles.amount = 24
	_ember_particles.lifetime = 1.5
	_ember_particles.emitting = true

	var emat := ParticleProcessMaterial.new()
	emat.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_SPHERE
	emat.emission_sphere_radius = 1.0
	emat.direction = Vector3(0.0, 1.0, 0.0)
	emat.spread = 32.0
	emat.initial_velocity_min = 2.2
	emat.initial_velocity_max = 5.4
	emat.gravity = Vector3(0.0, -1.5, 0.0)
	emat.scale_min = 0.25
	emat.scale_max = 0.75
	emat.color = Color(1.0, 0.52, 0.12, 0.92)
	_ember_particles.process_material = emat

	var spark := BoxMesh.new()
	spark.size = Vector3(0.18, 0.18, 0.18)
	var spark_mat := StandardMaterial3D.new()
	spark_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	spark_mat.albedo_color = Color(1.0, 0.64, 0.18, 0.95)
	spark.material = spark_mat
	_ember_particles.draw_pass_1 = spark
	add_child(_ember_particles)


func _update_flash() -> void:
	if _flash_light == null:
		return
	if _elapsed_s < FLASH_DURATION_S:
		var t := clampf(_elapsed_s / FLASH_DURATION_S, 0.0, 1.0)
		_flash_light.light_energy = lerpf(28.0, 2.2, t * t)
		_flash_light.light_color = Color(1.0, 0.72, 0.34).lerp(Color(1.0, 0.40, 0.10), t)
	else:
		var flicker := 1.6 + 0.55 * sin(_elapsed_s * 17.0)
		_flash_light.light_energy = flicker
		_flash_light.light_color = Color(1.0, 0.38, 0.08)


func _update_fireball() -> void:
	if _fireball_mesh == null or _fireball_mat == null:
		return
	if _elapsed_s >= FIREBALL_DURATION_S:
		_fireball_mesh.visible = false
		return
	var t := clampf(_elapsed_s / FIREBALL_DURATION_S, 0.0, 1.0)
	var grow := 1.0 - pow(1.0 - t, 2.5)
	_fireball_mesh.scale = Vector3.ONE * lerpf(0.6, 6.8, grow)
	_fireball_mesh.position.y = 1.1 + t * 2.8
	var alpha := clampf(1.0 - smoothstep(0.35, 1.0, t), 0.0, 1.0) * 0.95
	var col := Color(1.0, 0.85, 0.45, alpha).lerp(Color(0.55, 0.14, 0.04, alpha), t)
	_fireball_mat.albedo_color = col
	_fireball_mat.emission = Color(1.0, 0.52, 0.12).lerp(Color(0.45, 0.10, 0.02), t)
	_fireball_mat.emission_energy_multiplier = lerpf(6.0, 0.8, t)


func _update_debris(delta: float) -> void:
	for item in _debris_items:
		if bool(item["settled"]):
			continue
		var node := item["node"] as MeshInstance3D
		if node == null:
			continue
		var vel: Vector3 = item["vel"]
		var spin: Vector3 = item["spin"]
		vel.y -= 9.81 * delta
		node.position += vel * delta
		node.rotation += spin * delta
		if node.position.y <= 0.08 and vel.y < 0.0:
			node.position.y = 0.08
			if absf(vel.y) < 1.8:
				vel = Vector3.ZERO
				item["settled"] = true
			else:
				vel.y = -vel.y * 0.28
				vel.x *= 0.55
				vel.z *= 0.55
		item["vel"] = vel
