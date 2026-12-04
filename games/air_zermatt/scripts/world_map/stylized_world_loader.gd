class_name StylizedWorldLoader
extends Node3D
## Streams stylized low-poly Zermatt chunks, Jolt HeightMap/trimesh colliders,
## Walliser chalets, animated alpine water, trees, markers, transit, and RTX sky.

const COLLIDER_RADIUS_M := 3500.0
const COLLIDER_HYSTERESIS_M := 400.0
const TREE_REGION_KM := 5000.0
const TREE_VISIBILITY_END_M := 7000.0
const DEFAULT_HELIPORT_POS := Vector3(1371.77, 1620.55, -1574.69)

const TERRAIN_SHADER_PATH := "res://shaders/zermatt_terrain.gdshader"
const WATER_SHADER_PATH := "res://shaders/alpine_water.gdshader"

const _FLAT_SHADER_HEADER := """shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, diffuse_burley, specular_schlick_ggx;"""

const _FLAT_SHADER_COMMON := """
varying flat vec3 v_col;
vec3 srgb_to_linear(vec3 c) {
	return mix(pow((c + 0.055) / 1.055, vec3(2.4)), c / 12.92, lessThanEqual(c, vec3(0.04045)));
}
"""

const _FLAT_NORMAL_SNIPPET := """\tvec3 face_n = cross(dFdx(VERTEX), dFdy(VERTEX));
\tfloat n_len = length(face_n);
\tif (n_len > 1e-6) {
\t\tface_n /= n_len;
\t\tif (dot(face_n, NORMAL) < 0.0) { face_n = -face_n; }
\t\tNORMAL = face_n;
\t}"""

const _BUILDING_BODY := """
uniform float night_factor : hint_range(0.0, 1.0) = 0.0;
uniform float snowline_elevation_m = 2950.0;
uniform float winter_amount : hint_range(0.0, 1.0) = 0.0;
varying vec3 v_world_pos;
void vertex() {
	vec3 c = COLOR.rgb;
	if (!OUTPUT_IS_SRGB) { c = srgb_to_linear(c); }
	v_col = c; v_world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}
void fragment() {
%s
	vec3 world_n = normalize((INV_VIEW_MATRIX * vec4(NORMAL, 0.0)).xyz);
	vec3 world_pos = v_world_pos;
	ALBEDO = v_col; ROUGHNESS = 0.88; SPECULAR = 0.25; METALLIC = 0.0;
	if (winter_amount > 0.001 && world_n.y > 0.45) {
		float rs = smoothstep(snowline_elevation_m - 30.0, snowline_elevation_m + 50.0, world_pos.y);
		float roof_snow = rs * smoothstep(0.45, 0.72, world_n.y) * winter_amount;
		ALBEDO = mix(v_col, vec3(0.93, 0.96, 1.0), roof_snow);
		ROUGHNESS = mix(0.88, 0.36, roof_snow);
	}
	if (UV.x < 0.5 && abs(world_n.y) < 0.55) {
		float b_hash = fract(sin(dot(floor(world_pos.xz / 12.0), vec2(127.1, 311.7))) * 43758.5453);
		float dim_level = (b_hash < 0.22) ? 0.025 : mix(0.075, 0.145, b_hash);
		EMISSION = mix(v_col, vec3(1.0, 0.66, 0.32), 0.65) * night_factor * dim_level;
	} else {
		EMISSION = vec3(0.0);
	}
}
"""

const _TREE_BODY := """uniform float snowline_elevation_m = 2950.0;
uniform float winter_amount : hint_range(0.0, 1.0) = 0.0;
varying vec3 v_world_pos; varying float v_local_y;
void vertex() {
	vec3 c = COLOR.rgb; if (!OUTPUT_IS_SRGB) { c = srgb_to_linear(c); }
	v_col = c; v_world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz; v_local_y = VERTEX.y;
}
void fragment() {
%s	vec3 world_n = normalize((INV_VIEW_MATRIX * vec4(NORMAL, 0.0)).xyz);
	vec3 out_col = v_col; float out_rough = 0.84;
	if (winter_amount > 0.001 && v_local_y > 0.22 && world_n.y > 0.05) {
		float et = smoothstep(snowline_elevation_m - 40.0, snowline_elevation_m + 60.0, v_world_pos.y);
		float snow_t = clamp(et * smoothstep(0.05, 0.55, world_n.y) * winter_amount, 0.0, 1.0);
		out_col = mix(v_col, vec3(0.92, 0.96, 1.0), snow_t); out_rough = mix(0.84, 0.42, snow_t);
	}
	ALBEDO = out_col; ROUGHNESS = out_rough; SPECULAR = 0.22; METALLIC = 0.0;
}"""

const _INFRA_BODY := """varying flat float v_kind;
void vertex() {
	vec3 c = COLOR.rgb; if (!OUTPUT_IS_SRGB) { c = srgb_to_linear(c); }
	v_col = c; v_kind = UV.x;
}
void fragment() {
%s	ALBEDO = v_col; SPECULAR = 0.25;
	if (v_kind < 0.5) { ROUGHNESS = 0.90; METALLIC = 0.0; }
	else if (v_kind < 1.5) { ROUGHNESS = 0.45; METALLIC = 0.65; }
	else { ROUGHNESS = 0.35; METALLIC = 0.0; EMISSION = v_col * 0.6; }
}"""

const _PROP_BODY := """uniform float emission_strength = 0.0;
void vertex() { vec3 c = COLOR.rgb; if (!OUTPUT_IS_SRGB) { c = srgb_to_linear(c); } v_col = c; }
void fragment() {
%s	ALBEDO = v_col; ROUGHNESS = 0.82; SPECULAR = 0.2;
	if (emission_strength > 0.0) { EMISSION = v_col * emission_strength; }
}"""

var manifest: StylizedWorldManifest = null
var focus_target: Node3D = null
var heliport_position := DEFAULT_HELIPORT_POS
var hut_pads: Array = []
var wind_field: WindField = WindField.new()
var day_night_controller: DayNightController = null
var transit_animator: TransitAnimator = null

var _terrain_material: ShaderMaterial = null
var _terrain_chunk_materials: Array[ShaderMaterial] = []
var _building_material: ShaderMaterial = null
var _tree_material: ShaderMaterial = null
var _water_material: ShaderMaterial = null
var _infra_material: ShaderMaterial = null
var _prop_material: ShaderMaterial = null
var _marker_material: ShaderMaterial = null
var _snowline_elevation_m: float = 2950.0
var _winter_amount: float = 0.0
var _windsock_pivot: Node3D = null
var _wind_time := 0.0
var _stream_timer := 0.0
var _last_focus_pos := Vector3(INF, INF, INF)

## Array of `{ "aabb": AABB, "mesh": ArrayMesh, "parent": Node3D, "name": String,
## "body": StaticBody3D, "shape": CollisionShape3D, "active": bool, "entry": Dictionary,
## "collider_kind": String }`.
var _collidable_chunks: Array = []


func _ready() -> void:
	set_process(true)
	wind_field.set_terrain_sampler(Callable(self, "sample_height_at"))


## Queries stylized terrain/pad elevation at (x, z) via Jolt Physics raycast.
func sample_height_at(x: float, z: float) -> float:
	if is_inside_tree() and get_world_3d() != null:
		var space := get_world_3d().direct_space_state
		if space != null:
			var exclude: Array[RID] = []
			if focus_target is CollisionObject3D:
				exclude.append((focus_target as CollisionObject3D).get_rid())
			for _attempt in range(4):
				var params := PhysicsRayQueryParameters3D.create(
					Vector3(x, 5000.0, z),
					Vector3(x, -100.0, z)
				)
				params.exclude = exclude
				var res := space.intersect_ray(params)
				if res.is_empty():
					break
				var col: Object = res.get("collider", null)
				if col is RigidBody3D:
					exclude.append((col as CollisionObject3D).get_rid())
					continue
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
	_spawn_terrain()
	_spawn_roads_rivers()
	_spawn_mesh_group(
		"Buildings", manifest.building_chunks, _building_material, true, manifest.buildings_format
	)
	_spawn_mesh_group("Bridges", manifest.bridge_chunks, _terrain_material, true)
	_spawn_mesh_group("Infrastructure", manifest.infrastructure_chunks, _infra_material, false)
	_spawn_trees()
	_spawn_cable_markers()
	_spawn_heliports()
	_spawn_transit()

	update_streaming(heliport_position)
	return true


## Removes any previously spawned children and cached collider state.
func clear_world() -> void:
	for child in get_children():
		remove_child(child)
		child.queue_free()
	_collidable_chunks.clear()
	_terrain_chunk_materials.clear()
	hut_pads.clear()
	_windsock_pivot = null
	day_night_controller = null
	transit_animator = null
	_last_focus_pos = Vector3(INF, INF, INF)


func _ensure_dnc() -> DayNightController:
	if day_night_controller == null or not is_instance_valid(day_night_controller):
		setup_rtx_day_night()
	return day_night_controller


## Attaches or adopts `DayNightController` with High quality environment, physical sky,
## Sun/Moon lights, and registers building/water/train materials for `night_factor`.
func setup_rtx_day_night(
	quality: String = DayNightController.QUALITY_HIGH
) -> DayNightController:
	if day_night_controller != null and is_instance_valid(day_night_controller):
		day_night_controller.set_graphics_quality(quality)
		_register_night_materials()
		return day_night_controller

	var existing_we := get_node_or_null("AlpineEnvironment") as WorldEnvironment
	var existing_sun := get_node_or_null("AlpineSun") as DirectionalLight3D

	var dnc := DayNightController.new()
	dnc.name = "DayNightController"
	dnc.graphics_quality = quality

	var rtx_env := DayNightController.create_ultra_rtx_environment()
	if existing_we != null:
		existing_we.environment = rtx_env
	dnc.setup(rtx_env, existing_we, existing_sun, null)
	add_child(dnc)
	day_night_controller = dnc
	_register_night_materials()
	return day_night_controller


## Modular quality switcher (`Ultra RTX`, `High`, `Performance`) for `PauseMenu` integration.
func set_graphics_quality(quality: String) -> void:
	_ensure_dnc().set_graphics_quality(quality)


## Returns the active graphics quality preset string.
func get_graphics_quality() -> String:
	if day_night_controller != null and is_instance_valid(day_night_controller):
		return day_night_controller.get_graphics_quality()
	return DayNightController.QUALITY_HIGH


## Modular time-of-day setter (hours `0.0..24.0`) for `PauseMenu` integration.
func set_time_of_day_hours(hours: float) -> void:
	_ensure_dnc().set_time_of_day_hours(hours)


## Modular time-passing toggle for `PauseMenu` integration.
func set_time_passing(enabled: bool) -> void:
	_ensure_dnc().set_time_passing(enabled)


## Modular time-scale multiplier setter (`1.0`, `60.0`, `240.0`) for `PauseMenu` integration.
func set_time_scale(scale: float) -> void:
	_ensure_dnc().set_time_scale(scale)


## Jumps to a named time preset (`dawn`, `morning`, `noon`, `alpenglow`, `night`).
func set_time_preset(preset_name: String) -> bool:
	return _ensure_dnc().set_preset(preset_name)


## Pushes `night_factor` onto building, water, and train ShaderMaterials directly.
func set_night_factor(nf: float) -> void:
	var clamped := clampf(nf, 0.0, 1.0)
	_ensure_materials()
	if _building_material != null:
		_building_material.set_shader_parameter("night_factor", clamped)
	if _water_material != null:
		_water_material.set_shader_parameter("night_factor", clamped)
	if transit_animator != null and is_instance_valid(transit_animator):
		transit_animator.set_night_factor(clamped)


## Pushes dynamic winter snowline uniforms onto terrain, chunk, chalet, and tree shaders.
func set_season_snowline(snowline_m: float, winter_amt: float) -> void:
	_snowline_elevation_m = snowline_m
	_winter_amount = clampf(winter_amt, 0.0, 1.0)
	_ensure_materials()
	var mats: Array[ShaderMaterial] = [_terrain_material, _building_material, _tree_material]
	mats.append_array(_terrain_chunk_materials)
	for mat in mats:
		_apply_snowline_to_material(mat)


## Enables Jolt `HeightMapShape3D` / `ConcavePolygonShape3D` colliders within `3.5 km`.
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


## Returns count of currently enabled streamed chunk colliders.
func get_active_collider_count() -> int:
	var count := 0
	for rec: Dictionary in _collidable_chunks:
		if rec["active"]:
			count += 1
	return count


## Returns count of active Jolt `HeightMapShape3D` terrain colliders.
func get_active_heightmap_collider_count() -> int:
	var count := 0
	for rec: Dictionary in _collidable_chunks:
		if rec["active"] and String(rec.get("collider_kind", "")) == "heightmap":
			count += 1
	return count


## Returns total registered collidable chunk count.
func get_total_collidable_chunk_count() -> int:
	return _collidable_chunks.size()


## Returns all landmarks parsed from `manifest.json`.
func get_landmarks() -> Array:
	return manifest.landmarks if manifest != null else []


func get_building_material() -> ShaderMaterial:
	_ensure_materials()
	return _building_material


func get_water_material() -> ShaderMaterial:
	_ensure_materials()
	return _water_material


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
		var t_shader := ResourceLoader.load(TERRAIN_SHADER_PATH) as Shader
		_terrain_material = ShaderMaterial.new()
		_terrain_material.shader = t_shader
		_terrain_material.set_shader_parameter("has_albedo_tex", false)
		_apply_snowline_to_material(_terrain_material)
	if _building_material == null:
		_building_material = _make_flat_shader_mat(_BUILDING_BODY)
		_apply_snowline_to_material(_building_material)
	if _tree_material == null:
		_tree_material = _make_flat_shader_mat(_TREE_BODY)
		_apply_snowline_to_material(_tree_material)
	if _water_material == null:
		var w_shader := ResourceLoader.load(WATER_SHADER_PATH) as Shader
		_water_material = ShaderMaterial.new()
		_water_material.shader = w_shader
	if _infra_material == null:
		_infra_material = _make_flat_shader_mat(_INFRA_BODY)
	if _prop_material == null:
		_prop_material = _make_flat_shader_mat(_PROP_BODY)
	if _marker_material == null:
		_marker_material = _make_flat_shader_mat(_PROP_BODY)
		_marker_material.set_shader_parameter("emission_strength", 0.0)


func _apply_snowline_to_material(mat: ShaderMaterial) -> void:
	if mat == null:
		return
	mat.set_shader_parameter("snowline_elevation_m", _snowline_elevation_m)
	mat.set_shader_parameter("winter_amount", _winter_amount)


static func _make_flat_shader_mat(body_tpl: String) -> ShaderMaterial:
	var sh := Shader.new()
	sh.code = _FLAT_SHADER_HEADER + _FLAT_SHADER_COMMON + (body_tpl % _FLAT_NORMAL_SNIPPET)
	var mat := ShaderMaterial.new()
	mat.shader = sh
	return mat


func _register_night_materials() -> void:
	_ensure_materials()
	if day_night_controller == null or not is_instance_valid(day_night_controller):
		return
	day_night_controller.register_night_material(_building_material)
	day_night_controller.register_night_material(_water_material)
	if transit_animator != null and is_instance_valid(transit_animator):
		day_night_controller.register_night_material(transit_animator.get_transit_material())


func _spawn_surroundings() -> void:
	if manifest.surroundings.is_empty():
		return
	var parsed := StylizedWorldManifest.read_mesh_bin(manifest.base_dir, manifest.surroundings)
	if parsed.is_empty():
		return
	var mesh := _build_unrolled_mesh(
		parsed["positions"], parsed["colors"], parsed["kinds"],
		parsed["indices"], _terrain_material, "surroundings",
	)
	var inst := MeshInstance3D.new()
	inst.name = "Surroundings"
	inst.mesh = mesh
	inst.material_override = _terrain_material
	add_child(inst)


func _spawn_terrain() -> void:
	var group := Node3D.new()
	group.name = "Terrain"
	add_child(group)

	for entry: Dictionary in manifest.terrain_chunks:
		var parsed := StylizedWorldManifest.read_mesh_bin(manifest.base_dir, entry)
		if parsed.is_empty():
			continue
		var chunk_mat := _create_terrain_chunk_material(entry)
		var mesh := _build_unrolled_mesh(
			parsed["positions"], parsed["colors"], parsed["kinds"],
			parsed["indices"], chunk_mat, "terrain", true,
		)
		var inst := MeshInstance3D.new()
		inst.name = String(entry.get("region", "chunk"))
		inst.mesh = mesh
		inst.material_override = chunk_mat
		group.add_child(inst)
		_register_collidable_chunk(group, "Terrain", inst.name, entry, mesh)


func _create_terrain_chunk_material(entry: Dictionary) -> ShaderMaterial:
	var rel := String(entry.get("albedo_file", ""))
	if rel.is_empty():
		return _terrain_material
	var png_bytes := FileAccess.get_file_as_bytes(manifest.base_dir.path_join(rel))
	var img := Image.new()
	if png_bytes.is_empty() or img.load_png_from_buffer(png_bytes) != OK:
		return _terrain_material
	img.generate_mipmaps()
	var tex := ImageTexture.create_from_image(img)
	var chunk_mat := _terrain_material.duplicate() as ShaderMaterial
	chunk_mat.set_shader_parameter("albedo_tex", tex)
	chunk_mat.set_shader_parameter("has_albedo_tex", true)
	var rect_v: Variant = entry.get("albedo_rect_local")
	if rect_v is Array and (rect_v as Array).size() >= 4:
		var r: Array = rect_v
		chunk_mat.set_shader_parameter(
			"albedo_rect", Vector4(float(r[0]), float(r[1]), float(r[2]), float(r[3]))
		)
	_apply_snowline_to_material(chunk_mat)
	_terrain_chunk_materials.append(chunk_mat)
	return chunk_mat


func _spawn_mesh_group(
	group_name: String,
	entries: Array,
	mat: Material,
	collidable: bool,
	format_hint: String = "",
) -> void:
	var group := Node3D.new()
	group.name = group_name
	add_child(group)

	for entry: Dictionary in entries:
		var parsed := StylizedWorldManifest.read_mesh_bin(manifest.base_dir, entry, format_hint)
		if parsed.is_empty():
			continue
		var mesh := _build_unrolled_mesh(
			parsed["positions"], parsed["colors"], parsed["kinds"],
			parsed["indices"], mat, group_name.to_lower(),
		)
		var inst := MeshInstance3D.new()
		inst.name = String(entry.get("region", "chunk"))
		inst.mesh = mesh
		inst.material_override = mat
		group.add_child(inst)
		if collidable:
			_register_collidable_chunk(group, group_name, inst.name, entry, mesh)


func _spawn_roads_rivers() -> void:
	var group := Node3D.new()
	group.name = "RoadsRivers"
	add_child(group)

	for entry: Dictionary in manifest.roads_rivers_chunks:
		var parsed := StylizedWorldManifest.read_mesh_bin(
			manifest.base_dir, entry, manifest.roads_rivers_format
		)
		if parsed.is_empty():
			continue
		var mesh := _build_roads_rivers_mesh(
			parsed["positions"], parsed["colors"], parsed["kinds"],
			parsed.get("uvs", PackedVector2Array()), parsed["indices"],
			_terrain_material, _water_material,
		)
		var inst := MeshInstance3D.new()
		inst.name = String(entry.get("region", "chunk"))
		inst.mesh = mesh
		inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		group.add_child(inst)


func _register_collidable_chunk(
	group: Node3D, group_name: String, region_name: String, entry: Dictionary, mesh: ArrayMesh
) -> void:
	var rec := {
		"aabb": _entry_aabb(entry, mesh), "active": false, "body": null,
		"collider_kind": "", "entry": entry, "mesh": mesh,
		"name": "%s_%s_col" % [group_name, region_name], "parent": group, "shape": null,
	}
	_prebuild_chunk_collider(rec)
	_collidable_chunks.append(rec)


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
			var sbase: int = int(idxs[k]) * 4
			var tx := raw[sbase]
			var ty := raw[sbase + 1]
			var tz := raw[sbase + 2]
			var sat := raw[sbase + 3]
			var h_m := clampf(floorf(sat), 3.0, 40.0)
			var xz_scale := h_m * 0.62
			var yaw := fmod(absf(tx * 0.37 + tz * 0.71), TAU)
			var c_yaw := cos(yaw)
			var s_yaw := sin(yaw)
			var col := _tree_color_from_tint(sat - floorf(sat), tx, tz)
			var tree_b := Basis(
				Vector3(c_yaw * xz_scale, 0.0, s_yaw * xz_scale),
				Vector3(0.0, h_m, 0.0),
				Vector3(-s_yaw * xz_scale, 0.0, c_yaw * xz_scale),
			)
			TransitAnimator._write_mm_entry(buf, k, tree_b, Vector3(tx, ty, tz), col)
		mm.buffer = buf

		var mmi := MultiMeshInstance3D.new()
		mmi.name = "Trees_%s" % key
		mmi.multimesh = mm
		mmi.material_override = _tree_material
		mmi.visibility_range_end = TREE_VISIBILITY_END_M
		tree_root.add_child(mmi)


func _spawn_cable_markers() -> void:
	var markers := manifest.cable_marker_positions
	if markers.is_empty():
		return
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.mesh = StylizedProps.build_marker_sphere_mesh(0.38)
	mm.instance_count = markers.size()

	var buf := PackedFloat32Array()
	buf.resize(markers.size() * 16)
	var marker_col := Color(1.0, 0.34, 0.04, 1.0)
	for i in markers.size():
		TransitAnimator._write_mm_entry(buf, i, Basis.IDENTITY, markers[i], marker_col)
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
			"name": String(lm["name"]), "elevation_m": int(lm["elevation_m"]), "position": pos,
		})
		hut_idx += 1


func _spawn_transit() -> void:
	if manifest == null or manifest.transit.is_empty():
		return
	var anim := TransitAnimator.new()
	anim.name = "TransitAnimator"
	add_child(anim)
	anim.load_from_manifest_dict(manifest.transit)
	transit_animator = anim
	if day_night_controller != null and is_instance_valid(day_night_controller):
		day_night_controller.register_night_material(anim.get_transit_material())


func _prebuild_chunk_collider(rec: Dictionary) -> void:
	if rec["body"] != null:
		return
	var body := StaticBody3D.new()
	body.name = String(rec["name"])
	var col := CollisionShape3D.new()
	col.disabled = true
	var entry: Dictionary = rec.get("entry", {})
	var built_heightmap := false
	if not String(entry.get("col_file", "")).is_empty():
		var grid := StylizedWorldManifest.read_col_grid(manifest.base_dir, entry)
		if not grid.is_empty():
			var hm := HeightMapShape3D.new()
			hm.map_width = int(grid["side"])
			hm.map_depth = int(grid["side"])
			hm.map_data = grid["heights"]
			var spacing := float(grid["spacing_m"])
			col.shape = hm
			col.scale = Vector3(spacing, 1.0, spacing)
			col.position = grid["center_local"]
			rec["collider_kind"] = "heightmap"
			built_heightmap = true
	if not built_heightmap:
		var shape := ConcavePolygonShape3D.new()
		var mesh: ArrayMesh = rec["mesh"]
		shape.set_faces(mesh.get_faces())
		col.shape = shape
		rec["collider_kind"] = "trimesh"
	body.add_child(col)
	(rec["parent"] as Node3D).add_child(body)
	rec["body"] = body
	rec["shape"] = col
	rec["active"] = false


func _enable_chunk_collider(rec: Dictionary) -> void:
	if rec["body"] == null:
		_prebuild_chunk_collider(rec)
	(rec["shape"] as CollisionShape3D).disabled = false
	rec["active"] = true


func _disable_chunk_collider(rec: Dictionary) -> void:
	if rec["shape"] != null:
		(rec["shape"] as CollisionShape3D).disabled = true
	rec["active"] = false


static func _build_unrolled_mesh(
	positions: PackedVector3Array,
	chunk_colors: PackedColorArray,
	kinds: PackedByteArray,
	indices: PackedInt32Array,
	mat: Material,
	surface_name: String,
	smooth_normals: bool = false,
) -> ArrayMesh:
	var tri_count := indices.size() / 3
	var v_norms := PackedVector3Array()
	if smooth_normals:
		v_norms.resize(positions.size())
		v_norms.fill(Vector3.ZERO)
		for t in tri_count:
			var ia := indices[3 * t]
			var ib := indices[3 * t + 1]
			var ic := indices[3 * t + 2]
			var fn := (positions[ib] - positions[ia]).cross(positions[ic] - positions[ia])
			v_norms[ia] += fn
			v_norms[ib] += fn
			v_norms[ic] += fn
		for v in positions.size():
			var nv := v_norms[v]
			v_norms[v] = nv.normalized() if nv.length_squared() > 1e-12 else Vector3.UP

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
		var tri_pick := _pick_tri_color_and_kind(
			chunk_colors[ia], chunk_colors[ib], chunk_colors[ic],
			kinds[ia], kinds[ib], kinds[ic],
		)
		var tri_col: Color = tri_pick["color"]
		var tri_uv := Vector2(float(tri_pick["kind"]), 0.0)
		var base := 3 * t
		vertices[base] = a
		vertices[base + 1] = c
		vertices[base + 2] = b
		if smooth_normals:
			normals[base] = v_norms[ia]
			normals[base + 1] = v_norms[ic]
			normals[base + 2] = v_norms[ib]
		else:
			var n := (b - a).cross(c - a)
			var normal := n.normalized() if n.length_squared() > 1e-12 else Vector3.UP
			normals[base] = normal
			normals[base + 1] = normal
			normals[base + 2] = normal
		colors[base] = tri_col; colors[base + 1] = tri_col; colors[base + 2] = tri_col
		uvs[base] = tri_uv; uvs[base + 1] = tri_uv; uvs[base + 2] = tri_uv

	var mesh := ArrayMesh.new()
	if out_count > 0:
		var arrays := []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = vertices; arrays[Mesh.ARRAY_NORMAL] = normals
		arrays[Mesh.ARRAY_COLOR] = colors; arrays[Mesh.ARRAY_TEX_UV] = uvs
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		mesh.surface_set_name(0, surface_name)
		mesh.surface_set_material(0, mat)
	return mesh


static func _build_roads_rivers_mesh(
	positions: PackedVector3Array,
	chunk_colors: PackedColorArray,
	kinds: PackedByteArray,
	chunk_uvs: PackedVector2Array,
	indices: PackedInt32Array,
	road_mat: Material,
	water_mat: Material,
) -> ArrayMesh:
	var road_indices := PackedInt32Array()
	var water_indices := PackedInt32Array()
	var tri_count := indices.size() / 3
	for t in tri_count:
		var ia := indices[3 * t]
		var ib := indices[3 * t + 1]
		var ic := indices[3 * t + 2]
		var pick := _pick_tri_color_and_kind(
			chunk_colors[ia], chunk_colors[ib], chunk_colors[ic],
			kinds[ia], kinds[ib], kinds[ic],
		)
		var tri_kind := int(pick["kind"])
		if tri_kind == 2 or tri_kind == 5:
			water_indices.append_array([ia, ib, ic])
		else:
			road_indices.append_array([ia, ib, ic])

	var mesh := ArrayMesh.new()
	var surf_idx := 0
	if not road_indices.is_empty():
		var road_mesh := _build_unrolled_mesh(
			positions, chunk_colors, kinds, road_indices, road_mat, "roads"
		)
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, road_mesh.surface_get_arrays(0))
		mesh.surface_set_name(surf_idx, "roads")
		mesh.surface_set_material(surf_idx, road_mat)
		surf_idx += 1
	if not water_indices.is_empty():
		var water_mesh := _build_water_surface_mesh(
			positions, chunk_colors, kinds, chunk_uvs, water_indices, water_mat
		)
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, water_mesh.surface_get_arrays(0))
		mesh.surface_set_name(surf_idx, "water")
		mesh.surface_set_material(surf_idx, water_mat)
	return mesh


static func _build_water_surface_mesh(
	positions: PackedVector3Array, chunk_colors: PackedColorArray, kinds: PackedByteArray,
	chunk_uvs: PackedVector2Array, water_indices: PackedInt32Array, water_mat: Material,
) -> ArrayMesh:
	var has_uvs := chunk_uvs.size() == positions.size()
	var remap := PackedInt32Array()
	remap.resize(positions.size())
	remap.fill(-1)
	var sub_pos := PackedVector3Array()
	var sub_col := PackedColorArray()
	var sub_uv := PackedVector2Array()
	var sub_idx := PackedInt32Array()
	sub_idx.resize(water_indices.size())

	var tri_count := water_indices.size() / 3
	for t in tri_count:
		var tri_out := [0, 0, 0]
		for k in 3:
			var old_v: int = water_indices[3 * t + k]
			var new_v := remap[old_v]
			if new_v < 0:
				new_v = sub_pos.size()
				remap[old_v] = new_v
				sub_pos.append(positions[old_v])
				sub_uv.append(chunk_uvs[old_v] if has_uvs else Vector2.ZERO)
				sub_col.append(chunk_colors[old_v] if has_uvs else Color(
					0.0, chunk_colors[old_v].g, chunk_colors[old_v].b, float(kinds[old_v]) / 255.0
				))
			tri_out[k] = new_v
		sub_idx[3 * t] = tri_out[0]
		sub_idx[3 * t + 1] = tri_out[2]
		sub_idx[3 * t + 2] = tri_out[1]

	var sub_norm := PackedVector3Array()
	sub_norm.resize(sub_pos.size())
	sub_norm.fill(Vector3.ZERO)
	for t in tri_count:
		var ia := sub_idx[3 * t]
		var ib := sub_idx[3 * t + 1]
		var ic := sub_idx[3 * t + 2]
		var n := (sub_pos[ic] - sub_pos[ia]).cross(sub_pos[ib] - sub_pos[ia])
		sub_norm[ia] += n
		sub_norm[ib] += n
		sub_norm[ic] += n
	for v in sub_pos.size():
		var nv := sub_norm[v]
		sub_norm[v] = nv.normalized() if nv.length_squared() > 1e-12 else Vector3.UP

	var mesh := ArrayMesh.new()
	if not sub_pos.is_empty() and not sub_idx.is_empty():
		var arrays := []
		arrays.resize(Mesh.ARRAY_MAX)
		arrays[Mesh.ARRAY_VERTEX] = sub_pos; arrays[Mesh.ARRAY_NORMAL] = sub_norm
		arrays[Mesh.ARRAY_COLOR] = sub_col; arrays[Mesh.ARRAY_TEX_UV] = sub_uv
		arrays[Mesh.ARRAY_INDEX] = sub_idx
		mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
		mesh.surface_set_name(0, "water")
		mesh.surface_set_material(0, water_mat)
	return mesh


static func _pick_tri_color_and_kind(
	ca: Color, cb: Color, cc: Color, ka: int, kb: int, kc: int
) -> Dictionary:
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
	return {"color": tri_col, "kind": tri_kind}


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


## Creates the Ultra RTX Environment (SDFGI, SSAO, SSIL, SSR, VolumetricFog, AgX + Bloom).
static func create_ultra_rtx_environment() -> Environment:
	return DayNightController.create_ultra_rtx_environment()


static func _tree_color_from_tint(tint: float, tx: float, tz: float) -> Color:
	var jitter := fmod(absf(sin(tx * 0.13 + tz * 0.29)), 1.0) * 0.06 - 0.03
	var s := clampf(tint * 2.0, 0.0, 1.0)
	var base := (
		Color(0.08, 0.21, 0.09).lerp(Color(0.12, 0.27, 0.12), s * 2.0)
		if s < 0.5
		else Color(0.12, 0.27, 0.12).lerp(Color(0.18, 0.34, 0.15), (s - 0.5) * 2.0)
	)
	return Color(
		clampf(base.r + jitter * 0.4, 0.05, 0.24),
		clampf(base.g + jitter * 0.6, 0.18, 0.40),
		clampf(base.b + jitter * 0.4, 0.06, 0.22),
		1.0,
	)
