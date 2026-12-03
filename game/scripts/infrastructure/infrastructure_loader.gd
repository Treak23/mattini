class_name InfrastructureLoader
extends RefCounted
## Builds 3D infrastructure meshes from InfrastructureChunks, one MeshInstance3D per chunk
## (1.1.0).
##
## Every triangle gets its own three flat-shaded vertices and outward normal `(b - a) x (c - a)`
## normalized, submitted clockwise as `(a, c, b)` for Godot's front-face winding. Vertex colours
## (`Color(r/255.0, g/255.0, b/255.0, 1.0)`) go into `ARRAY_COLOR` and material kind `float(a)`
## goes into `ARRAY_TEX_UV` as `Vector2(float(a), 0.0)` so `COLOR.a` stays 1.0.

const NODE_NAME := "Infrastructure"
const SHADER_PATH := "res://shaders/infrastructure.gdshader"
const INFRASTRUCTURE_NOTE := (
	"Infrastructure: railway track/catenary profiles, cableway/power-line cable and pylon"
	+ " dimensions, barrier/dam profiles, summit crosses, and night beacons are assumed"
	+ " placeholders along measured swissTLM3D 3D coordinates."
)


## Adds a Node3D named "Infrastructure" to [param parent] at the scene origin, holding one
## MeshInstance3D per chunk named by its tile, and returns it.
static func create(chunks: InfrastructureChunks, parent: Node) -> Node3D:
	var infra := Node3D.new()
	infra.name = NODE_NAME
	var material := ShaderMaterial.new()
	material.shader = load(SHADER_PATH)
	for chunk: Dictionary in chunks.chunks:
		var instance := MeshInstance3D.new()
		instance.name = chunk["tile"]
		instance.mesh = _mesh(
			chunk["positions"],
			chunk["colors"],
			chunk["kinds"],
			chunk["indices"],
			material,
		)
		instance.material_override = material
		infra.add_child(instance)
	parent.add_child(infra)
	return infra


static func _mesh(
	positions: PackedVector3Array,
	chunk_colors: PackedColorArray,
	kinds: PackedByteArray,
	indices: PackedInt32Array,
	material: Material,
) -> ArrayMesh:
	var tri_count := indices.size() / 3
	var vertices := PackedVector3Array()
	var normals := PackedVector3Array()
	var colors := PackedColorArray()
	var uvs := PackedVector2Array()
	vertices.resize(tri_count * 3)
	normals.resize(tri_count * 3)
	colors.resize(tri_count * 3)
	uvs.resize(tri_count * 3)
	for t in tri_count:
		var ia := indices[3 * t]
		var ib := indices[3 * t + 1]
		var ic := indices[3 * t + 2]
		var a := positions[ia]
		var b := positions[ib]
		var c := positions[ic]
		var normal := (b - a).cross(c - a).normalized()
		# Godot's front faces are clockwise: (a, c, b).
		var base := 3 * t
		vertices[base] = a
		vertices[base + 1] = c
		vertices[base + 2] = b
		normals[base] = normal
		normals[base + 1] = normal
		normals[base + 2] = normal
		colors[base] = chunk_colors[ia]
		colors[base + 1] = chunk_colors[ic]
		colors[base + 2] = chunk_colors[ib]
		uvs[base] = Vector2(float(kinds[ia]), 0.0)
		uvs[base + 1] = Vector2(float(kinds[ic]), 0.0)
		uvs[base + 2] = Vector2(float(kinds[ib]), 0.0)
	var mesh := ArrayMesh.new()
	if not vertices.is_empty():
		var arrays := []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = vertices
		arrays[Mesh.ARRAY_NORMAL] = normals
		arrays[Mesh.ARRAY_COLOR] = colors
		arrays[Mesh.ARRAY_TEX_UV] = uvs
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		mesh.surface_set_name(0, "infrastructure")
		mesh.surface_set_material(0, material)
	return mesh
