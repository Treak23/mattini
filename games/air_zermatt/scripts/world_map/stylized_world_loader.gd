class_name StylizedWorldLoader
extends Node3D
## Streams stylized low-poly Zermatt chunks, Jolt colliders, trees, markers,
## and helipads from a validated `StylizedWorldManifest` (M3).

const COLLIDER_RADIUS_M := 3500.0
const COLLIDER_HYSTERESIS_M := 400.0
const TREE_REGION_KM := 5000.0
const TREE_VISIBILITY_END_M := 7000.0
const DEFAULT_HELIPORT_POS := Vector3(1371.77, 1620.55, -1574.69)

const _TERRAIN_SHADER_CODE := """
shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, diffuse_burley, specular_schlick_ggx;

uniform vec4 albedo_tint : source_color = vec4(1.0, 1.0, 1.0, 1.0);
uniform float matte_roughness = 0.90;
uniform float snow_roughness = 0.34;
uniform float water_roughness = 0.16;

varying flat vec3 v_col;
varying flat float v_mat_kind;

vec3 srgb_to_linear(vec3 c) {
	return mix(
		pow((c + 0.055) / 1.055, vec3(2.4)),
		c / 12.92,
		lessThanEqual(c, vec3(0.04045))
	);
}

void vertex() {
	vec3 c = COLOR.rgb * albedo_tint.rgb;
	if (!OUTPUT_IS_SRGB) {
		c = srgb_to_linear(c);
	}
	v_col = c;
	v_mat_kind = UV.x;
}

void fragment() {
	vec3 face_n = cross(dFdx(VERTEX), dFdy(VERTEX));
	float n_len = length(face_n);
	if (n_len > 1e-6) {
		face_n /= n_len;
		if (dot(face_n, NORMAL) < 0.0) {
			face_n = -face_n;
		}
		NORMAL = face_n;
	}
	ALBEDO = v_col;
	SPECULAR = 0.25;
	METALLIC = 0.0;
	if (v_mat_kind > 0.5 && v_mat_kind < 1.5) {
		ROUGHNESS = snow_roughness;
		SPECULAR = 0.45;
	} else if (v_mat_kind >= 1.5 && v_mat_kind < 2.5) {
		ROUGHNESS = water_roughness;
		SPECULAR = 0.65;
	} else if (v_mat_kind >= 2.5) {
		ROUGHNESS = 0.72;
	} else {
		ROUGHNESS = matte_roughness;
	}
}
"""

const _INFRA_SHADER_CODE := """
shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, diffuse_burley, specular_schlick_ggx;

varying flat vec3 v_col;
varying flat float v_kind;

vec3 srgb_to_linear(vec3 c) {
	return mix(
		pow((c + 0.055) / 1.055, vec3(2.4)),
		c / 12.92,
		lessThanEqual(c, vec3(0.04045))
	);
}

void vertex() {
	vec3 c = COLOR.rgb;
	if (!OUTPUT_IS_SRGB) {
		c = srgb_to_linear(c);
	}
	v_col = c;
	v_kind = UV.x;
}

void fragment() {
	vec3 face_n = cross(dFdx(VERTEX), dFdy(VERTEX));
	float n_len = length(face_n);
	if (n_len > 1e-6) {
		face_n /= n_len;
		if (dot(face_n, NORMAL) < 0.0) {
			face_n = -face_n;
		}
		NORMAL = face_n;
	}
	ALBEDO = v_col;
	SPECULAR = 0.25;
	if (v_kind < 0.5) {
		ROUGHNESS = 0.90;
		METALLIC = 0.0;
	} else if (v_kind < 1.5) {
		ROUGHNESS = 0.45;
		METALLIC = 0.65;
	} else {
		ROUGHNESS = 0.35;
		METALLIC = 0.0;
		EMISSION = v_col * 0.6;
	}
}
"""

const _PROP_SHADER_CODE := """
shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, diffuse_burley, specular_schlick_ggx;

uniform float emission_strength = 0.0;
varying flat vec3 v_col;

vec3 srgb_to_linear(vec3 c) {
	return mix(
		pow((c + 0.055) / 1.055, vec3(2.4)),
		c / 12.92,
		lessThanEqual(c, vec3(0.04045))
	);
}

void vertex() {
	vec3 c = COLOR.rgb;
	if (!OUTPUT_IS_SRGB) {
		c = srgb_to_linear(c);
	}
	v_col = c;
}

void fragment() {
	vec3 face_n = cross(dFdx(VERTEX), dFdy(VERTEX));
	float n_len = length(face_n);
	if (n_len > 1e-6) {
		face_n /= n_len;
		if (dot(face_n, NORMAL) < 0.0) {
			face_n = -face_n;
		}
		NORMAL = face_n;
	}
	ALBEDO = v_col;
	ROUGHNESS = 0.82;
	SPECULAR = 0.2;
	if (emission_strength > 0.0) {
		EMISSION = v_col * emission_strength;
	}
}
"""

var manifest: StylizedWorldManifest = null
var focus_target: Node3D = null
var heliport_position := DEFAULT_HELIPORT_POS
var hut_pads: Array = []
var wind_field: WindField = WindField.new()

var _terrain_material: ShaderMaterial = null
var _infra_material: ShaderMaterial = null
var _prop_material: ShaderMaterial = null
var _marker_material: ShaderMaterial = null
var _windsock_pivot: Node3D = null
var _wind_time := 0.0
var _stream_timer := 0.0
var _last_focus_pos := Vector3(INF, INF, INF)

## Array of `{ "aabb": AABB, "mesh": ArrayMesh, "parent": Node3D, "name": String,
## "body": StaticBody3D, "shape": CollisionShape3D, "active": bool }`.
var _collidable_chunks: Array = []


func _ready() -> void:
	set_process(true)
	wind_field.set_terrain_sampler(Callable(self, "sample_height_at"))


## Queries stylized terrain/pad elevation at (x, z) via Jolt Physics raycast.
func sample_height_at(x: float, z: float) -> float:
	if is_inside_tree() and get_world_3d() != null:
		var space := get_world_3d().direct_space_state
		if space != null:
			var params := PhysicsRayQueryParameters3D.create(
				Vector3(x, 5000.0, z),
				Vector3(x, -100.0, z)
			)
			var res := space.intersect_ray(params)
			if not res.is_empty():
				return float((res["position"] as Vector3).y)
	return heliport_position.y


## Vector3 wrapper for `sample_height_at` compatible with WinchController/CargoLoad.
func sample_height_at_pos(pos: Vector3) -> float:
	return sample_height_at(pos.x, pos.z)


func _process(delta: float) -> void:
	_wind_time += delta
	if _windsock_pivot != null and is_instance_valid(_windsock_pivot):
		_windsock_pivot.rotation.y = 0.45 + 0.14 * sin(_wind_time * 1.7)
		_windsock_pivot.rotation.x = -0.18 + 0.06 * cos(_wind_time * 2.9)

	_stream_timer += delta
	if _stream_timer >= 0.25 and not _collidable_chunks.is_empty():
		_stream_timer = 0.0
		var focus := _resolve_focus_position()
		if is_finite(focus.x) and focus.distance_squared_to(_last_focus_pos) > 10000.0:
			update_streaming(focus)


## Loads all stylized world assets from [param manifest_path]. Returns true on success.
func load_world(manifest_path: String, verify_hashes: bool = true) -> bool:
	clear_world()
	manifest = StylizedWorldManifest.from_manifest(manifest_path, verify_hashes)
	if manifest == null:
		return false

	_ensure_materials()
	_spawn_surroundings()
	_spawn_mesh_group("Terrain", manifest.terrain_chunks, _terrain_material, true, true)
	_spawn_mesh_group(
		"RoadsRivers", manifest.roads_rivers_chunks, _terrain_material, true, false
	)
	_spawn_mesh_group("Buildings", manifest.building_chunks, _terrain_material, true, true)
	_spawn_mesh_group("Bridges", manifest.bridge_chunks, _terrain_material, true, true)
	_spawn_mesh_group(
		"Infrastructure", manifest.infrastructure_chunks, _infra_material, true, true
	)
	_spawn_trees()
	_spawn_cable_markers()
	_spawn_heliports()

	update_streaming(heliport_position)
	return true


## Removes any previously spawned children and cached collider state.
func clear_world() -> void:
	for child in get_children():
		remove_child(child)
		child.queue_free()
	_collidable_chunks.clear()
	hut_pads.clear()
	_windsock_pivot = null
	_last_focus_pos = Vector3(INF, INF, INF)


## Enables Jolt `ConcavePolygonShape3D` colliders within `3.5 km` of [param focus_pos].
func update_streaming(focus_pos: Vector3) -> void:
	_last_focus_pos = focus_pos
	var enter_r2 := COLLIDER_RADIUS_M * COLLIDER_RADIUS_M
	var exit_r := COLLIDER_RADIUS_M + COLLIDER_HYSTERESIS_M
	var exit_r2 := exit_r * exit_r

	for i in _collidable_chunks.size():
		var rec: Dictionary = _collidable_chunks[i]
		var dist2 := _aabb_dist_sq(rec["aabb"], focus_pos)
		var is_active: bool = rec["active"]
		if not is_active and dist2 <= enter_r2:
			_enable_chunk_collider(rec)
		elif is_active and dist2 > exit_r2:
			_disable_chunk_collider(rec)


## Returns count of currently enabled streamed `ConcavePolygonShape3D` chunk colliders.
func get_active_collider_count() -> int:
	var count := 0
	for rec: Dictionary in _collidable_chunks:
		if rec["active"]:
			count += 1
	return count


## Returns total registered collidable chunk count.
func get_total_collidable_chunk_count() -> int:
	return _collidable_chunks.size()


## Returns all landmarks parsed from `manifest.json`.
func get_landmarks() -> Array:
	return manifest.landmarks if manifest != null else []


func _resolve_focus_position() -> Vector3:
	if focus_target != null and is_instance_valid(focus_target):
		return focus_target.global_position
	var vp := get_viewport()
	if vp != null:
		var cam := vp.get_camera_3d()
		if cam != null:
			return cam.global_position
	return heliport_position


func _ensure_materials() -> void:
	if _terrain_material == null:
		var t_shader := Shader.new()
		t_shader.code = _TERRAIN_SHADER_CODE
		_terrain_material = ShaderMaterial.new()
		_terrain_material.shader = t_shader
	if _infra_material == null:
		var i_shader := Shader.new()
		i_shader.code = _INFRA_SHADER_CODE
		_infra_material = ShaderMaterial.new()
		_infra_material.shader = i_shader
	if _prop_material == null:
		var p_shader := Shader.new()
		p_shader.code = _PROP_SHADER_CODE
		_prop_material = ShaderMaterial.new()
		_prop_material.shader = p_shader
	if _marker_material == null:
		var m_shader := Shader.new()
		m_shader.code = _PROP_SHADER_CODE
		_marker_material = ShaderMaterial.new()
		_marker_material.shader = m_shader
		_marker_material.set_shader_parameter("emission_strength", 0.35)


func _spawn_surroundings() -> void:
	if manifest.surroundings.is_empty():
		return
	var parsed := StylizedWorldManifest.read_mesh_bin(manifest.base_dir, manifest.surroundings)
	if parsed.is_empty():
		return
	var mesh := _build_unrolled_mesh(
		parsed["positions"],
		parsed["colors"],
		parsed["kinds"],
		parsed["indices"],
		_terrain_material,
		"surroundings",
	)
	var inst := MeshInstance3D.new()
	inst.name = "Surroundings"
	inst.mesh = mesh
	inst.material_override = _terrain_material
	add_child(inst)


func _spawn_mesh_group(
	group_name: String,
	entries: Array,
	mat: Material,
	unroll_small: bool,
	collidable: bool,
) -> void:
	var group := Node3D.new()
	group.name = group_name
	add_child(group)

	for entry: Dictionary in entries:
		var parsed := StylizedWorldManifest.read_mesh_bin(manifest.base_dir, entry)
		if parsed.is_empty():
			continue
		var positions: PackedVector3Array = parsed["positions"]
		var colors: PackedColorArray = parsed["colors"]
		var kinds: PackedByteArray = parsed["kinds"]
		var indices: PackedInt32Array = parsed["indices"]
		var tri_count := indices.size() / 3
		var mesh: ArrayMesh
		if unroll_small and tri_count <= 2000000:
			mesh = _build_unrolled_mesh(
				positions, colors, kinds, indices, mat, group_name.to_lower()
			)
		else:
			mesh = _build_indexed_mesh(
				positions, colors, kinds, indices, mat, group_name.to_lower()
			)
		var inst := MeshInstance3D.new()
		inst.name = String(entry.get("region", "chunk"))
		inst.mesh = mesh
		inst.material_override = mat
		if group_name == "RoadsRivers":
			inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		group.add_child(inst)

		if collidable:
			_collidable_chunks.append({
				"aabb": _entry_aabb(entry, mesh),
				"active": false,
				"body": null,
				"mesh": mesh,
				"name": "%s_%s_col" % [group_name, inst.name],
				"parent": group,
				"shape": null,
			})


func _spawn_trees() -> void:
	if manifest.trees.is_empty():
		return
	var raw := StylizedWorldManifest.read_trees_bin(manifest.base_dir, manifest.trees)
	var total := raw.size() / 4
	if total <= 0:
		return

	var tree_root := Node3D.new()
	tree_root.name = "Trees"
	add_child(tree_root)

	var tree_mesh := StylizedProps.build_tree_mesh()
	# Bucket trees into 5 km regional MultiMeshInstance3D nodes for frustum/range culling
	var buckets := {}
	for i in total:
		var base := i * 4
		var tx := raw[base]
		var tz := raw[base + 2]
		var rx := int(floor(tx / TREE_REGION_KM))
		var rz := int(floor(tz / TREE_REGION_KM))
		var key := "%d_%d" % [rx, rz]
		if not buckets.has(key):
			buckets[key] = []
		(buckets[key] as Array).append(i)

	var keys: Array = buckets.keys()
	keys.sort()
	for key: String in keys:
		var idxs: Array = buckets[key]
		var count := idxs.size()
		var mm := MultiMesh.new()
		mm.transform_format = MultiMesh.TRANSFORM_3D
		mm.use_colors = true
		mm.mesh = tree_mesh
		mm.instance_count = count

		var buf := PackedFloat32Array()
		buf.resize(count * 16)
		for k in count:
			var idx: int = idxs[k]
			var sbase := idx * 4
			var tx := raw[sbase]
			var ty := raw[sbase + 1]
			var tz := raw[sbase + 2]
			var sat := raw[sbase + 3]
			var h_m := clampf(floorf(sat), 3.0, 40.0)
			var tint: float = sat - floorf(sat)
			var xz_scale := h_m * 0.62
			var yaw := fmod(absf(tx * 0.37 + tz * 0.71), TAU)
			var c_yaw := cos(yaw)
			var s_yaw := sin(yaw)
			var col := _tree_color_from_tint(tint, tx, tz)

			var b := k * 16
			buf[b + 0] = c_yaw * xz_scale
			buf[b + 1] = 0.0
			buf[b + 2] = -s_yaw * xz_scale
			buf[b + 3] = tx
			buf[b + 4] = 0.0
			buf[b + 5] = h_m
			buf[b + 6] = 0.0
			buf[b + 7] = ty
			buf[b + 8] = s_yaw * xz_scale
			buf[b + 9] = 0.0
			buf[b + 10] = c_yaw * xz_scale
			buf[b + 11] = tz
			buf[b + 12] = col.r
			buf[b + 13] = col.g
			buf[b + 14] = col.b
			buf[b + 15] = 1.0
		mm.buffer = buf

		var mmi := MultiMeshInstance3D.new()
		mmi.name = "Trees_%s" % key
		mmi.multimesh = mm
		mmi.material_override = _prop_material
		mmi.visibility_range_end = TREE_VISIBILITY_END_M
		tree_root.add_child(mmi)


func _spawn_cable_markers() -> void:
	var markers := manifest.cable_marker_positions
	if markers.is_empty():
		return
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.mesh = StylizedProps.build_marker_sphere_mesh(0.75)
	mm.instance_count = markers.size()

	var buf := PackedFloat32Array()
	buf.resize(markers.size() * 16)
	for i in markers.size():
		var p := markers[i]
		var b := i * 16
		buf[b + 0] = 1.0
		buf[b + 1] = 0.0
		buf[b + 2] = 0.0
		buf[b + 3] = p.x
		buf[b + 4] = 0.0
		buf[b + 5] = 1.0
		buf[b + 6] = 0.0
		buf[b + 7] = p.y
		buf[b + 8] = 0.0
		buf[b + 9] = 0.0
		buf[b + 10] = 1.0
		buf[b + 11] = p.z
		buf[b + 12] = 1.0
		buf[b + 13] = 0.34
		buf[b + 14] = 0.04
		buf[b + 15] = 1.0
	mm.buffer = buf

	var mmi := MultiMeshInstance3D.new()
	mmi.name = "CableMarkers"
	mmi.multimesh = mm
	mmi.material_override = _marker_material
	add_child(mmi)


func _spawn_heliports() -> void:
	var pads_root := Node3D.new()
	pads_root.name = "Helipads"
	add_child(pads_root)

	heliport_position = DEFAULT_HELIPORT_POS
	for lm: Dictionary in manifest.landmarks:
		if String(lm["kind"]) == "heliport":
			heliport_position = lm["local"]
			break

	var hq := StylizedProps.spawn_heliport_hq(pads_root, heliport_position, _prop_material)
	_windsock_pivot = hq["windsock"]

	var hut_idx := 0
	for lm: Dictionary in manifest.landmarks:
		if String(lm["kind"]) != "hut":
			continue
		var pos: Vector3 = lm["local"]
		var pad_name := "HutPad_%02d" % hut_idx
		StylizedProps.spawn_hut_pad(pads_root, pad_name, pos, _prop_material)
		hut_pads.append({
			"name": String(lm["name"]),
			"elevation_m": int(lm["elevation_m"]),
			"position": pos,
		})
		hut_idx += 1


func _enable_chunk_collider(rec: Dictionary) -> void:
	if rec["body"] == null:
		var body := StaticBody3D.new()
		body.name = String(rec["name"])
		var col := CollisionShape3D.new()
		var shape := ConcavePolygonShape3D.new()
		var mesh: ArrayMesh = rec["mesh"]
		shape.set_faces(mesh.get_faces())
		col.shape = shape
		body.add_child(col)
		(rec["parent"] as Node3D).add_child(body)
		rec["body"] = body
		rec["shape"] = col
	else:
		(rec["shape"] as CollisionShape3D).disabled = false
	rec["active"] = true


func _disable_chunk_collider(rec: Dictionary) -> void:
	if rec["shape"] != null:
		(rec["shape"] as CollisionShape3D).disabled = true
	rec["active"] = false


static func _build_indexed_mesh(
	positions: PackedVector3Array,
	colors: PackedColorArray,
	kinds: PackedByteArray,
	raw_indices: PackedInt32Array,
	mat: Material,
	surface_name: String,
) -> ArrayMesh:
	var v_count := positions.size()
	var tri_count := raw_indices.size() / 3
	var normals := PackedVector3Array()
	normals.resize(v_count)
	normals.fill(Vector3.ZERO)
	var uvs := PackedVector2Array()
	uvs.resize(v_count)
	for v in v_count:
		uvs[v] = Vector2(float(kinds[v]), 0.0)

	var cw_indices := PackedInt32Array()
	cw_indices.resize(raw_indices.size())
	for t in tri_count:
		var ia := raw_indices[3 * t]
		var ib := raw_indices[3 * t + 1]
		var ic := raw_indices[3 * t + 2]
		var n := (positions[ib] - positions[ia]).cross(positions[ic] - positions[ia])
		normals[ia] += n
		normals[ib] += n
		normals[ic] += n
		# Godot front faces are clockwise: (a, c, b)
		cw_indices[3 * t] = ia
		cw_indices[3 * t + 1] = ic
		cw_indices[3 * t + 2] = ib

	for v in v_count:
		var nv := normals[v]
		normals[v] = nv.normalized() if nv.length_squared() > 1e-12 else Vector3.UP

	var mesh := ArrayMesh.new()
	if v_count > 0 and tri_count > 0:
		var arrays := []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = positions
		arrays[Mesh.ARRAY_NORMAL] = normals
		arrays[Mesh.ARRAY_COLOR] = colors
		arrays[Mesh.ARRAY_TEX_UV] = uvs
		arrays[Mesh.ARRAY_INDEX] = cw_indices
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		mesh.surface_set_name(0, surface_name)
		mesh.surface_set_material(0, mat)
	return mesh


static func _build_unrolled_mesh(
	positions: PackedVector3Array,
	chunk_colors: PackedColorArray,
	kinds: PackedByteArray,
	indices: PackedInt32Array,
	mat: Material,
	surface_name: String,
) -> ArrayMesh:
	var tri_count := indices.size() / 3
	var out_count := tri_count * 3
	var vertices := PackedVector3Array()
	var normals := PackedVector3Array()
	var colors := PackedColorArray()
	var uvs := PackedVector2Array()
	vertices.resize(out_count)
	normals.resize(out_count)
	colors.resize(out_count)
	uvs.resize(out_count)

	for t in tri_count:
		var ia := indices[3 * t]
		var ib := indices[3 * t + 1]
		var ic := indices[3 * t + 2]
		var a := positions[ia]
		var b := positions[ib]
		var c := positions[ic]
		var n := (b - a).cross(c - a)
		var normal := n.normalized() if n.length_squared() > 1e-12 else Vector3.UP

		var ka := kinds[ia]
		var kb := kinds[ib]
		var kc := kinds[ic]
		var ca := chunk_colors[ia]
		var cb := chunk_colors[ib]
		var cc := chunk_colors[ic]
		var tri_kind := ka
		var tri_col := ca
		if ka == kb and kb == kc:
			tri_col = (ca + cb + cc) / 3.0
		elif ka == kb:
			tri_col = (ca + cb) * 0.5
		elif ka == kc:
			tri_col = (ca + cc) * 0.5
		elif kb == kc:
			tri_kind = kb
			tri_col = (cb + cc) * 0.5
		var tri_uv := Vector2(float(tri_kind), 0.0)

		var base := 3 * t
		vertices[base] = a
		vertices[base + 1] = c
		vertices[base + 2] = b
		normals[base] = normal
		normals[base + 1] = normal
		normals[base + 2] = normal
		colors[base] = tri_col
		colors[base + 1] = tri_col
		colors[base + 2] = tri_col
		uvs[base] = tri_uv
		uvs[base + 1] = tri_uv
		uvs[base + 2] = tri_uv

	var mesh := ArrayMesh.new()
	if out_count > 0:
		var arrays := []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = vertices
		arrays[Mesh.ARRAY_NORMAL] = normals
		arrays[Mesh.ARRAY_COLOR] = colors
		arrays[Mesh.ARRAY_TEX_UV] = uvs
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		mesh.surface_set_name(0, surface_name)
		mesh.surface_set_material(0, mat)
	return mesh


static func _entry_aabb(entry: Dictionary, mesh: ArrayMesh) -> AABB:
	var b: Variant = entry.get("bounds_local")
	if typeof(b) == TYPE_DICTIONARY:
		var bd: Dictionary = b
		var bmin: Variant = bd.get("min")
		var bmax: Variant = bd.get("max")
		if typeof(bmin) == TYPE_ARRAY and typeof(bmax) == TYPE_ARRAY:
			var p0 := Vector3(float(bmin[0]), float(bmin[1]), float(bmin[2]))
			var p1 := Vector3(float(bmax[0]), float(bmax[1]), float(bmax[2]))
			return AABB(p0, p1 - p0)
	return mesh.get_aabb()


static func _aabb_dist_sq(aabb: AABB, p: Vector3) -> float:
	var c := p.clamp(aabb.position, aabb.position + aabb.size)
	return p.distance_squared_to(c)


## Creates the bright, horizon-matched summer alpine Environment (AgX + SSAO + aerial fog).
static func create_alpine_environment() -> Environment:
	var env := Environment.new()
	env.background_mode = Environment.BG_SKY
	var sky := Sky.new()
	var sky_mat := ProceduralSkyMaterial.new()
	sky_mat.sky_top_color = Color(0.15, 0.41, 0.82)
	sky_mat.sky_horizon_color = Color(0.66, 0.80, 0.93)
	sky_mat.ground_horizon_color = Color(0.66, 0.80, 0.93)
	sky_mat.ground_bottom_color = Color(0.56, 0.71, 0.86)
	sky_mat.ground_curve = 0.08
	sky_mat.sun_angle_max = 1.2
	sky.sky_material = sky_mat
	env.sky = sky
	env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	env.ambient_light_sky_contribution = 0.46
	env.tonemap_mode = Environment.TONE_MAPPER_AGX
	env.tonemap_exposure = 0.96
	env.tonemap_white = 6.0
	if RenderingServer.get_current_rendering_method() != "gl_compatibility":
		env.ssao_enabled = true
		env.ssao_radius = 2.5
		env.ssao_intensity = 1.4
	env.fog_enabled = true
	env.fog_mode = Environment.FOG_MODE_EXPONENTIAL
	env.fog_density = 0.000018
	env.fog_light_color = Color(0.72, 0.83, 0.94)
	env.fog_aerial_perspective = 0.58
	env.fog_sky_affect = 0.0
	return env


static func _tree_color_from_tint(tint: float, tx: float, tz: float) -> Color:
	var jitter := fmod(absf(sin(tx * 0.13 + tz * 0.29)), 1.0) * 0.06 - 0.03
	# 100% rich alpine summer greens: deep spruce, Swiss stone pine, fresh summer larch
	var s := clampf(tint * 2.0, 0.0, 1.0)
	var sr: float
	var sg: float
	var sb: float
	if s < 0.5:
		var u := s * 2.0
		sr = lerpf(0.09, 0.14, u)
		sg = lerpf(0.28, 0.36, u)
		sb = lerpf(0.11, 0.15, u)
	else:
		var u := (s - 0.5) * 2.0
		sr = lerpf(0.14, 0.22, u)
		sg = lerpf(0.36, 0.48, u)
		sb = lerpf(0.15, 0.18, u)
	return Color(
		clampf(sr + jitter * 0.5, 0.04, 0.36),
		clampf(sg + jitter, 0.18, 0.62),
		clampf(sb + jitter * 0.4, 0.06, 0.30),
		1.0,
	)
