class_name BridgeLoader
extends RefCounted
## Builds 3D bridge deck meshes from BridgeChunks, one MeshInstance3D per chunk (FB-004, 1.0.0).
##
## Every triangle gets its own three flat-shaded vertices and outward normal `(b - a) x (c - a)`
## normalized, submitted clockwise as `(a, c, b)` for Godot's front-face winding (identical to
## BuildingLoader). Positions stay untouched in local coordinates at the scene origin (Hard Rule
## 4). When a PhotoGrid (single-grid or tiled) and optional CaptureShadowGrid are given, top
## faces sample the shared aerial-photo texture and capture-shadow lift; sides and undersides use
## a neutral matte concrete placeholder.

const NODE_NAME := "Bridges"
const SHADER_PATH := "res://shaders/bridge_deck.gdshader"
const BRIDGES_NOTE := (
	"Bridges: deck thickness (0.6 m road, 0.9 m rail), railway deck widths, and neutral concrete"
	+ " sides/undersides are assumed placeholders: swissTLM3D gives 3D centrelines and road"
	+ " widths, not structural profiles."
)


## Adds a Node3D named "Bridges" to [param parent], holding one MeshInstance3D per chunk named by
## its tile, and returns it.
static func create(
	chunks: BridgeChunks, parent: Node, photo: PhotoGrid = null, shadows: CaptureShadowGrid = null
) -> Node3D:
	var bridges := Node3D.new()
	bridges.name = NODE_NAME
	var material := _material(photo, shadows)
	for chunk: Dictionary in chunks.chunks:
		var instance := MeshInstance3D.new()
		instance.name = chunk["tile"]
		instance.mesh = _mesh(chunk["positions"], chunk["indices"], material)
		instance.material_override = material
		bridges.add_child(instance)
	parent.add_child(bridges)
	return bridges


static func _material(photo: PhotoGrid, shadows: CaptureShadowGrid) -> ShaderMaterial:
	var material := ShaderMaterial.new()
	material.shader = load(SHADER_PATH)
	if photo != null:
		if photo.is_tiled:
			var params := photo.shader_params()
			for key: String in params:
				material.set_shader_parameter(key, params[key])
		elif photo.texture != null:
			material.set_shader_parameter("has_photo", true)
			material.set_shader_parameter("photo", photo.texture)
			material.set_shader_parameter("photo_rect", photo.rect())
	if shadows != null:
		if shadows.is_tiled:
			var sparams := shadows.shader_params()
			for key: String in sparams:
				material.set_shader_parameter(key, sparams[key])
		elif shadows.texture != null:
			material.set_shader_parameter("capture_shadow", shadows.texture)
			material.set_shader_parameter("capture_shadow_rect", shadows.rect())
	return material


static func _mesh(
	positions: PackedVector3Array, indices: PackedInt32Array, material: Material
) -> ArrayMesh:
	var vertices := PackedVector3Array()
	var normals := PackedVector3Array()
	var tri_count := indices.size() / 3
	vertices.resize(tri_count * 3)
	normals.resize(tri_count * 3)
	for t in tri_count:
		var a := positions[indices[3 * t]]
		var b := positions[indices[3 * t + 1]]
		var c := positions[indices[3 * t + 2]]
		var normal := (b - a).cross(c - a).normalized()
		# Godot's front faces are clockwise: (a, c, b).
		vertices[3 * t] = a
		vertices[3 * t + 1] = c
		vertices[3 * t + 2] = b
		normals[3 * t] = normal
		normals[3 * t + 1] = normal
		normals[3 * t + 2] = normal
	var mesh := ArrayMesh.new()
	if not vertices.is_empty():
		var arrays := []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = vertices
		arrays[Mesh.ARRAY_NORMAL] = normals
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		mesh.surface_set_name(0, "decks")
		mesh.surface_set_material(0, material)
	return mesh
