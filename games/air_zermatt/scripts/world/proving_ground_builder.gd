class_name ProvingGroundBuilder
extends Node3D
## Faceted Lonely-Mountains style alpine proving ground builder (SPEC §11 M1).

const VALLEY_ALT := 1620.0
const CLIFF_ALT := 2800.0
const RIDGE_ALT := 3300.0
const VALLEY_PAD_POS := Vector3(0.0, VALLEY_ALT, 0.0)
const CLIFF_LEDGE_POS := Vector3(-460.0, CLIFF_ALT, -520.0)
const RIDGE_PAD_POS := Vector3(560.0, RIDGE_ALT, -680.0)

const _CONIFER_SNOW_SHADER := """
shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, diffuse_burley, specular_schlick_ggx;
uniform float snowline_elevation_m = 2950.0;
uniform float winter_amount : hint_range(0.0, 1.0) = 0.0;
varying flat vec3 v_col;
varying vec3 v_world_pos;
varying float v_local_y;
vec3 srgb_to_linear(vec3 c) {
	return mix(pow((c + 0.055) / 1.055, vec3(2.4)), c / 12.92, lessThanEqual(c, vec3(0.04045)));
}
void vertex() {
	vec3 c = COLOR.rgb;
	if (!OUTPUT_IS_SRGB) { c = srgb_to_linear(c); }
	v_col = c;
	v_world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	v_local_y = VERTEX.y;
}
void fragment() {
	vec3 face_n = cross(dFdx(VERTEX), dFdy(VERTEX));
	float n_len = length(face_n);
	if (n_len > 1e-6) {
		face_n /= n_len;
		if (dot(face_n, NORMAL) < 0.0) { face_n = -face_n; }
		NORMAL = face_n;
	}
	vec3 world_n = normalize((INV_VIEW_MATRIX * vec4(NORMAL, 0.0)).xyz);
	vec3 out_col = v_col;
	float out_rough = 0.88;
	if (winter_amount > 0.001 && v_local_y > 2.4 && world_n.y > 0.05) {
		float elev_t = smoothstep(
			snowline_elevation_m - 40.0,
			snowline_elevation_m + 60.0,
			v_world_pos.y
		);
		float branch_t = smoothstep(0.05, 0.55, world_n.y);
		float snow_t = clamp(elev_t * branch_t * winter_amount, 0.0, 1.0);
		out_col = mix(v_col, vec3(0.92, 0.96, 1.0), snow_t);
		out_rough = mix(0.88, 0.42, snow_t);
	}
	ALBEDO = out_col; ROUGHNESS = out_rough; SPECULAR = 0.22; METALLIC = 0.0;
}
"""

var wind_field: WindField = WindField.new()
var _windsocks: Array[Dictionary] = []
var _strobe_light: OmniLight3D
var _strobe_bulb: MeshInstance3D
var _time: float = 0.0
var _terrain_material: ShaderMaterial = null
var _tree_material: ShaderMaterial = null
var _snowline_elevation_m: float = 2950.0
var _winter_amount: float = 0.0


func _ready() -> void:
	wind_field.set_terrain_sampler(Callable(ProvingGroundBuilder, "sample_height_at"))
	build_proving_ground()


func _process(delta: float) -> void:
	_time += delta
	for entry in _windsocks:
		var sock: Windsock = entry["node"]
		var pos: Vector3 = entry["pos"]
		if is_instance_valid(sock):
			sock.set_wind_vector(wind_field.sample_wind(pos, _time))
	if _strobe_light != null and _strobe_bulb != null:
		var flash := fmod(_time, 1.35) < 0.18
		_strobe_light.light_energy = 5.5 if flash else 0.0
		var bmat := _strobe_bulb.material_override as StandardMaterial3D
		if bmat != null:
			bmat.emission_energy_multiplier = 4.5 if flash else 0.3


static func sample_height_at(x: float, z: float) -> float:
	# Base gentle valley slope rising northward and outward.
	var h := VALLEY_ALT + maxf(-z - 140.0, 0.0) * 0.28 + absf(x) * 0.22

	# Steep granite canyon walls flanking [-140..140] for z in [-950..-140].
	var canyon_band := _smoothstep(-120.0, -260.0, z) * (1.0 - _smoothstep(-880.0, -1100.0, z))
	var wall_dist := maxf(absf(x) - 85.0, 0.0)
	h += canyon_band * clampf(wall_dist * 2.1, 0.0, 620.0)
	# Subtle river channel depression along canyon center.
	var river_t := 1.0 - clampf(absf(x - sin(z * 0.012) * 28.0) / 36.0, 0.0, 1.0)
	h -= canyon_band * river_t * 14.0

	# Cliff rescue massif & glacier crevasse peak around (-460, -520).
	var cliff_peak := _gaussian_hill(x, z, -560.0, -640.0, 290.0, 1450.0)
	h = maxf(h, VALLEY_ALT + cliff_peak)

	# High ridge massif around (+560, -680) rising to 3,300 m pad and 3,850 m crest.
	var ridge_massif := _gaussian_hill(x, z, 650.0, -820.0, 360.0, 1980.0)
	h = maxf(h, VALLEY_ALT + ridge_massif)

	# Dramatic background Matterhorn-style alpine backdrop peaks.
	var backdrop_a := _gaussian_hill(x, z, -120.0, -1380.0, 420.0, 2550.0)
	var backdrop_b := _gaussian_hill(x, z, -1150.0, -900.0, 460.0, 2150.0)
	var backdrop_c := _gaussian_hill(x, z, 1180.0, -350.0, 440.0, 1900.0)
	var south_rim := _gaussian_hill(x, z, 0.0, 1250.0, 520.0, 1420.0)
	h = maxf(h, VALLEY_ALT + maxf(maxf(backdrop_a, backdrop_b), maxf(backdrop_c, south_rim)))

	# Deterministic faceted micro-relief outside landing pads.
	var relief := sin(x * 0.023) * cos(z * 0.021) * 18.0 + sin((x + z) * 0.05) * 6.0
	h += relief

	# Carve clean flat pads for Valley Heliport (1620m), Cliff Ledge (2800m), Ridge Pad (3300m).
	h = _flatten_pad(x, z, h, VALLEY_PAD_POS, 78.0, 130.0)
	h = _flatten_pad(x, z, h, CLIFF_LEDGE_POS, 26.0, 72.0)
	h = _flatten_pad(x, z, h, RIDGE_PAD_POS, 32.0, 82.0)
	return h


func get_pads() -> Dictionary:
	return {
		"valley_heliport": Transform3D(Basis.IDENTITY, VALLEY_PAD_POS + Vector3(0.0, 0.12, 0.0)),
		"cliff_ledge": Transform3D(Basis.IDENTITY, CLIFF_LEDGE_POS + Vector3(0.0, 0.12, 0.0)),
		"ridge_hut": Transform3D(Basis.IDENTITY, RIDGE_PAD_POS + Vector3(0.0, 0.12, 0.0)),
	}


func get_landmarks() -> Array[Dictionary]:
	return [
		{"name": "Valley Heliport", "pos": VALLEY_PAD_POS, "alt_m": VALLEY_ALT},
		{"name": "Cliff Rescue Ledge", "pos": CLIFF_LEDGE_POS, "alt_m": CLIFF_ALT},
		{"name": "High Ridge Pad", "pos": RIDGE_PAD_POS, "alt_m": RIDGE_ALT},
		{"name": "Canyon Cable Span", "pos": Vector3(0.0, 2060.0, -340.0), "alt_m": 2060.0},
	]


## Updates dynamic snowline elevation and winter blend across Proving Ground materials.
func set_season_snowline(snowline_m: float, winter_amt: float) -> void:
	_snowline_elevation_m = snowline_m
	_winter_amount = clampf(winter_amt, 0.0, 1.0)
	if _terrain_material != null:
		_terrain_material.set_shader_parameter("snowline_elevation_m", _snowline_elevation_m)
		_terrain_material.set_shader_parameter("winter_amount", _winter_amount)
	if _tree_material != null:
		_tree_material.set_shader_parameter("snowline_elevation_m", _snowline_elevation_m)
		_tree_material.set_shader_parameter("winter_amount", _winter_amount)


func get_terrain_material() -> ShaderMaterial:
	return _terrain_material


func get_tree_material() -> ShaderMaterial:
	return _tree_material


func build_proving_ground() -> void:
	if get_node_or_null("TerrainBody") != null:
		return
	var brand := BrandCatalog.load_default()
	_build_sky_and_lighting()
	_build_terrain_mesh()
	_build_valley_heliport(brand)
	_build_cliff_rescue_site()
	_build_ridge_hut_pad()
	_build_cable_hazard()
	_build_trees_and_boulders()


func _build_sky_and_lighting() -> void:
	var env := StylizedWorldLoader.create_alpine_environment()

	var we := WorldEnvironment.new()
	we.name = "AlpineEnvironment"
	we.environment = env
	add_child(we)

	var sun := DirectionalLight3D.new()
	sun.name = "AlpineSun"
	sun.light_color = Color(1.0, 0.97, 0.91)
	sun.light_energy = 1.28
	sun.shadow_enabled = true
	sun.directional_shadow_max_distance = 3200.0
	sun.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS
	sun.rotation = Vector3(deg_to_rad(-42.0), deg_to_rad(32.0), 0.0)
	add_child(sun)


func _build_terrain_mesh() -> void:
	var half := 1600.0
	var step := 28.0
	var count := int(floor((half * 2.0) / step))
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_smooth_group(-1)

	for ix in count:
		for iz in count:
			var x0 := -half + float(ix) * step
			var z0 := -half + float(iz) * step
			var x1 := x0 + step
			var z1 := z0 + step

			var p00 := Vector3(x0, sample_height_at(x0, z0), z0)
			var p10 := Vector3(x1, sample_height_at(x1, z0), z0)
			var p11 := Vector3(x1, sample_height_at(x1, z1), z1)
			var p01 := Vector3(x0, sample_height_at(x0, z1), z1)

			_emit_terrain_tri(st, p00, p10, p11)
			_emit_terrain_tri(st, p00, p11, p01)

	st.generate_normals()
	var mesh := st.commit()
	var shader := ResourceLoader.load(StylizedWorldLoader.TERRAIN_SHADER_PATH) as Shader
	var mat := ShaderMaterial.new()
	mat.shader = shader
	mat.set_shader_parameter("has_albedo_tex", false)
	mat.set_shader_parameter("snowline_elevation_m", _snowline_elevation_m)
	mat.set_shader_parameter("winter_amount", _winter_amount)
	_terrain_material = mat
	mesh.surface_set_material(0, mat)

	var body := StaticBody3D.new()
	body.name = "TerrainBody"
	var mesh_inst := MeshInstance3D.new()
	mesh_inst.name = "TerrainMesh"
	mesh_inst.mesh = mesh
	body.add_child(mesh_inst)

	var col := CollisionShape3D.new()
	col.name = "TerrainCollider"
	col.shape = mesh.create_trimesh_shape()
	body.add_child(col)
	add_child(body)


func _emit_terrain_tri(st: SurfaceTool, a: Vector3, b: Vector3, c: Vector3) -> void:
	var n := (c - a).cross(b - a)
	if n.y < 0.0:
		var tmp := b
		b = c
		c = tmp
		n = -n
	var normal := n.normalized()
	var center := (a + b + c) / 3.0
	var col := _classify_facet_color(center, normal)
	st.set_color(col)
	st.add_vertex(a)
	st.add_vertex(b)
	st.add_vertex(c)


func _classify_facet_color(pos: Vector3, normal: Vector3) -> Color:
	var slope_deg := rad_to_deg(acos(clampf(normal.y, -1.0, 1.0)))
	var alt := pos.y
	var hash_var := sin(pos.x * 0.17 + pos.z * 0.23) * 0.03

	# River strip in canyon bottom.
	if pos.z < -130.0 and pos.z > -950.0:
		var river_x := sin(pos.z * 0.012) * 28.0
		if absf(pos.x - river_x) < 16.0 and alt < VALLEY_ALT + 35.0:
			return Color(0.16, 0.56, 0.68)

	# Permanent snow & glacier blue-white above 2,850 m on gentler slopes.
	if alt > 2820.0 and slope_deg < 44.0:
		if pos.distance_to(CLIFF_LEDGE_POS) < 140.0 and pos.x < CLIFF_LEDGE_POS.x - 10.0:
			return Color(0.76, 0.89, 0.98)
		return Color(0.92 + hash_var * 0.5, 0.95, 0.98)

	# Steep exposed granite rock faces.
	if slope_deg > 34.0 or alt > 2680.0:
		var g := 0.44 + hash_var + clampf((alt - 2000.0) / 4000.0, 0.0, 0.12)
		return Color(g, g * 0.97, g * 0.95)

	# Alpine meadow / tundra transition 1,950 - 2,680 m.
	if alt > 1950.0:
		var t := clampf((alt - 1950.0) / 730.0, 0.0, 1.0)
		var grass := Color(0.32, 0.52, 0.24)
		var scree := Color(0.50, 0.47, 0.36)
		return grass.lerp(scree, t) + Color(hash_var, hash_var, 0.0, 0.0)

	# Lush Zermatt valley pastures.
	return Color(0.20 + hash_var, 0.43 + hash_var, 0.19)


func _build_valley_heliport(brand: BrandCatalog) -> void:
	_build_helipad_surface(VALLEY_PAD_POS, 24.0, "ValleyHelipad")

	# Air Zermatt red/white hangar beside the valley pad.
	var hangar := Node3D.new()
	hangar.name = "ValleyHangar"
	hangar.position = VALLEY_PAD_POS + Vector3(-28.0, 0.0, -16.0)
	add_child(hangar)
	_add_colored_box(hangar, Vector3(0.0, 3.5, 0.0), Vector3(18.0, 7.0, 14.0), brand.secondary_white)
	_add_colored_box(hangar, Vector3(0.0, 7.3, 0.0), Vector3(19.0, 0.9, 15.0), brand.primary_red)
	_add_colored_box(hangar, Vector3(9.05, 2.6, 0.0), Vector3(0.2, 5.2, 10.0), brand.slate_dark)

	_spawn_windsock("ValleyWindsock", VALLEY_PAD_POS + Vector3(18.0, 0.0, -14.0))


func _build_cliff_rescue_site() -> void:
	# Glacier crevasse blue wedge + rescue marker platform beside the 2,800 m ledge.
	var site := Node3D.new()
	site.name = "CliffRescueSite"
	site.position = CLIFF_LEDGE_POS
	add_child(site)

	_add_colored_box(site, Vector3(0.0, -0.1, 0.0), Vector3(14.0, 0.4, 14.0), Color(0.46, 0.48, 0.52))
	# Orange rescue smoke plume.
	var smoke := GPUParticles3D.new()
	smoke.name = "RescueSmoke"
	smoke.position = Vector3(5.0, 0.4, 4.0)
	smoke.amount = 36
	smoke.lifetime = 3.2
	var pmat := ParticleProcessMaterial.new()
	pmat.direction = Vector3(0.4, 1.0, -0.2)
	pmat.spread = 18.0
	pmat.initial_velocity_min = 4.5
	pmat.initial_velocity_max = 7.5
	pmat.gravity = Vector3(0.0, 0.6, 0.0)
	pmat.scale_min = 0.8
	pmat.scale_max = 2.4
	pmat.color = Color(0.98, 0.42, 0.08, 0.72)
	smoke.process_material = pmat
	var puff := SphereMesh.new()
	puff.radius = 0.85
	puff.height = 1.4
	puff.radial_segments = 6
	puff.rings = 3
	var puff_mat := StandardMaterial3D.new()
	puff_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	puff_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	puff_mat.albedo_color = Color(0.98, 0.42, 0.08, 0.65)
	puff.material = puff_mat
	smoke.draw_pass_1 = puff
	site.add_child(smoke)

	# Pulsing orange/red rescue strobe.
	_strobe_bulb = MeshInstance3D.new()
	_strobe_bulb.name = "RescueStrobe"
	var sphere := SphereMesh.new()
	sphere.radius = 0.45
	sphere.height = 0.9
	_strobe_bulb.mesh = sphere
	_strobe_bulb.position = Vector3(-4.5, 0.8, 4.5)
	var bmat := StandardMaterial3D.new()
	bmat.albedo_color = Color(1.0, 0.28, 0.06)
	bmat.emission_enabled = true
	bmat.emission = Color(1.0, 0.35, 0.06)
	bmat.emission_energy_multiplier = 3.0
	_strobe_bulb.material_override = bmat
	site.add_child(_strobe_bulb)

	_strobe_light = OmniLight3D.new()
	_strobe_light.light_color = Color(1.0, 0.35, 0.06)
	_strobe_light.omni_range = 35.0
	_strobe_light.position = _strobe_bulb.position + Vector3(0.0, 0.5, 0.0)
	site.add_child(_strobe_light)


func _build_ridge_hut_pad() -> void:
	_build_helipad_surface(RIDGE_PAD_POS, 18.0, "RidgeHelipad")

	var hut := Node3D.new()
	hut.name = "RidgeHut"
	hut.position = RIDGE_PAD_POS + Vector3(16.0, 0.0, -10.0)
	add_child(hut)
	_add_colored_box(hut, Vector3(0.0, 2.4, 0.0), Vector3(9.0, 4.8, 7.0), Color(0.56, 0.38, 0.24))
	_add_colored_box(hut, Vector3(0.0, 5.2, 0.0), Vector3(10.0, 1.0, 8.0), Color(0.22, 0.25, 0.29))
	_spawn_windsock("RidgeWindsock", RIDGE_PAD_POS + Vector3(-13.0, 0.0, -11.0))


func _build_helipad_surface(pos: Vector3, size_m: float, pad_name: String) -> void:
	var pad := StaticBody3D.new()
	pad.name = pad_name
	pad.position = pos
	add_child(pad)

	var base := _add_colored_box(
		pad, Vector3(0.0, -0.05, 0.0), Vector3(size_m, 0.3, size_m), Color(0.32, 0.35, 0.39)
	)
	var col := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(size_m, 0.3, size_m)
	col.shape = box
	col.position = base.position
	pad.add_child(col)

	# Crisp white "H" marking.
	var h_col := Color(0.95, 0.96, 0.98)
	var bar_len := size_m * 0.42
	var bar_off := size_m * 0.14
	_add_colored_box(pad, Vector3(-bar_off, 0.12, 0.0), Vector3(1.1, 0.04, bar_len), h_col)
	_add_colored_box(pad, Vector3(bar_off, 0.12, 0.0), Vector3(1.1, 0.04, bar_len), h_col)
	_add_colored_box(pad, Vector3(0.0, 0.12, 0.0), Vector3(bar_off * 2.0, 0.04, 1.1), h_col)

	# Perimeter safety markers.
	var corner := size_m * 0.44
	for sx in [-1.0, 1.0]:
		for sz in [-1.0, 1.0]:
			_add_colored_box(
				pad,
				Vector3(sx * corner, 0.16, sz * corner),
				Vector3(0.7, 0.12, 0.7),
				Color(0.98, 0.78, 0.14)
			)


func _build_cable_hazard() -> void:
	var p_west := Vector3(-220.0, sample_height_at(-220.0, -340.0), -340.0)
	var p_east := Vector3(220.0, sample_height_at(220.0, -340.0), -340.0)
	var cable_root := Node3D.new()
	cable_root.name = "CableHazardSpan"
	add_child(cable_root)

	for end_pt in [p_west, p_east]:
		_add_colored_box(
			cable_root, end_pt + Vector3(0.0, 14.0, 0.0), Vector3(2.2, 28.0, 2.2), Color(0.32, 0.35, 0.40)
		)

	var top_w := p_west + Vector3(0.0, 27.0, 0.0)
	var top_e := p_east + Vector3(0.0, 27.0, 0.0)
	var segs := 24
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_smooth_group(-1)
	var wire_col := Color(0.14, 0.16, 0.18)

	for i in segs:
		var t0 := float(i) / float(segs)
		var t1 := float(i + 1) / float(segs)
		var q0 := top_w.lerp(top_e, t0) - Vector3(0.0, 22.0 * 4.0 * t0 * (1.0 - t0), 0.0)
		var q1 := top_w.lerp(top_e, t1) - Vector3(0.0, 22.0 * 4.0 * t1 * (1.0 - t1), 0.0)
		_emit_cable_seg(st, q0, q1, 0.22, wire_col)

		if i in [4, 8, 12, 16, 20]:
			var marker := MeshInstance3D.new()
			var sp := SphereMesh.new()
			sp.radius = 0.95
			sp.height = 1.9
			sp.radial_segments = 10
			sp.rings = 5
			marker.mesh = sp
			marker.position = q0
			var mmat := StandardMaterial3D.new()
			mmat.albedo_color = Color(1.0, 0.34, 0.04)
			mmat.roughness = 0.5
			marker.material_override = mmat
			cable_root.add_child(marker)

	st.generate_normals()
	var cable_inst := MeshInstance3D.new()
	cable_inst.name = "CatenaryWire"
	cable_inst.mesh = st.commit()
	var wmat := StandardMaterial3D.new()
	wmat.vertex_color_use_as_albedo = true
	wmat.vertex_color_is_srgb = true
	cable_inst.material_override = wmat
	cable_root.add_child(cable_inst)


func _build_trees_and_boulders() -> void:
	var tree_positions: Array[Transform3D] = []
	var tree_colors: Array[Color] = []
	var boulder_positions: Array[Transform3D] = []
	var rng := RandomNumberGenerator.new()
	rng.seed = 42019

	for _i in 420:
		var x := rng.randf_range(-1100.0, 1100.0)
		var z := rng.randf_range(-1050.0, 950.0)
		var p := Vector3(x, sample_height_at(x, z), z)
		if p.distance_to(VALLEY_PAD_POS) < 88.0:
			continue
		if p.distance_to(CLIFF_LEDGE_POS) < 42.0 or p.distance_to(RIDGE_PAD_POS) < 46.0:
			continue
		if p.y > 2240.0:
			if p.y < 3100.0 and rng.randf() < 0.35:
				var s := rng.randf_range(0.8, 2.5)
				var euler := Vector3(0.0, rng.randf() * TAU, 0.0)
				var b_xf := Transform3D(
					Basis.from_euler(euler).scaled(Vector3(s, s * 0.7, s)), p
				)
				boulder_positions.append(b_xf)
			continue
		var slope_x := absf(sample_height_at(x + 8.0, z) - sample_height_at(x - 8.0, z)) / 16.0
		if slope_x > 0.75:
			continue
		var scale_t := rng.randf_range(0.8, 1.55)
		var basis := Basis.from_euler(Vector3(0.0, rng.randf() * TAU, 0.0)).scaled(Vector3.ONE * scale_t)
		tree_positions.append(Transform3D(basis, p))
		var is_larch := rng.randf() < 0.42
		tree_colors.append(
			Color(0.23, 0.48, 0.19) if is_larch else Color(0.13, 0.34, 0.15)
		)

	_spawn_multimesh("AlpineTrees", _build_conifer_mesh(), tree_positions, tree_colors)
	var grey_colors: Array[Color] = []
	for _j in boulder_positions.size():
		grey_colors.append(Color(0.46, 0.46, 0.48))
	_spawn_multimesh("AlpineBoulders", _build_boulder_mesh(), boulder_positions, grey_colors)


func _spawn_multimesh(
	node_name: String,
	mesh: ArrayMesh,
	transforms: Array[Transform3D],
	colors: Array[Color]
) -> void:
	if transforms.is_empty():
		return
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.use_colors = true
	mm.mesh = mesh
	mm.instance_count = transforms.size()
	for i in transforms.size():
		mm.set_instance_transform(i, transforms[i])
		mm.set_instance_color(i, colors[i])
	var inst := MultiMeshInstance3D.new()
	inst.name = node_name
	inst.multimesh = mm
	add_child(inst)


func _build_conifer_mesh() -> ArrayMesh:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_smooth_group(-1)
	var trunk := CylinderMesh.new()
	trunk.top_radius = 0.25
	trunk.bottom_radius = 0.38
	trunk.height = 2.6
	trunk.radial_segments = 5
	st.append_from(trunk, 0, Transform3D(Basis.IDENTITY, Vector3(0.0, 1.3, 0.0)))

	for tier in 3:
		var cone := CylinderMesh.new()
		cone.top_radius = 0.02
		cone.bottom_radius = 2.6 - float(tier) * 0.55
		cone.height = 3.2 - float(tier) * 0.35
		cone.radial_segments = 6
		st.append_from(cone, 0, Transform3D(Basis.IDENTITY, Vector3(0.0, 3.2 + float(tier) * 1.9, 0.0)))

	st.generate_normals()
	var mesh := st.commit()
	var sh := Shader.new()
	sh.code = _CONIFER_SNOW_SHADER
	var mat := ShaderMaterial.new()
	mat.shader = sh
	mat.set_shader_parameter("snowline_elevation_m", _snowline_elevation_m)
	mat.set_shader_parameter("winter_amount", _winter_amount)
	_tree_material = mat
	mesh.surface_set_material(0, mat)
	return mesh


func _build_boulder_mesh() -> ArrayMesh:
	var box := BoxMesh.new()
	box.size = Vector3(1.8, 1.3, 1.6)
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	st.set_smooth_group(-1)
	st.append_from(box, 0, Transform3D(Basis.from_euler(Vector3(0.3, 0.5, 0.2)), Vector3(0, 0.45, 0)))
	st.generate_normals()
	var mesh := st.commit()
	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.vertex_color_is_srgb = true
	mat.roughness = 0.92
	mesh.surface_set_material(0, mat)
	return mesh


func _spawn_windsock(sock_name: String, pos: Vector3) -> void:
	var sock := Windsock.new()
	sock.name = sock_name
	sock.position = pos
	add_child(sock)
	_windsocks.append({"node": sock, "pos": pos})


func _add_colored_box(
	parent: Node3D,
	pos: Vector3,
	size: Vector3,
	col: Color
) -> MeshInstance3D:
	var inst := MeshInstance3D.new()
	var box := BoxMesh.new()
	box.size = size
	inst.mesh = box
	inst.position = pos
	var mat := StandardMaterial3D.new()
	mat.albedo_color = col
	mat.roughness = 0.8
	inst.material_override = mat
	parent.add_child(inst)
	return inst


static func _emit_cable_seg(
	st: SurfaceTool,
	p0: Vector3,
	p1: Vector3,
	r: float,
	col: Color
) -> void:
	var fwd := (p1 - p0).normalized()
	var side := fwd.cross(Vector3.UP).normalized() * r
	var up := Vector3.UP * r
	st.set_color(col)
	for pair in [[p0 - side, p0 + side, p1 + side, p1 - side], [p0 - up, p0 + up, p1 + up, p1 - up]]:
		st.add_vertex(pair[0])
		st.add_vertex(pair[1])
		st.add_vertex(pair[2])
		st.add_vertex(pair[0])
		st.add_vertex(pair[2])
		st.add_vertex(pair[3])


static func _gaussian_hill(
	x: float,
	z: float,
	cx: float,
	cz: float,
	radius: float,
	height: float
) -> float:
	var d2 := (x - cx) * (x - cx) + (z - cz) * (z - cz)
	return height * exp(-d2 / (2.0 * radius * radius))


static func _flatten_pad(
	x: float,
	z: float,
	current_h: float,
	pad_pos: Vector3,
	inner_r: float,
	outer_r: float
) -> float:
	var dist := Vector2(x - pad_pos.x, z - pad_pos.z).length()
	if dist <= inner_r:
		return pad_pos.y
	if dist >= outer_r:
		return current_h
	var t := _smoothstep(inner_r, outer_r, dist)
	return lerpf(pad_pos.y, current_h, t)


static func _smoothstep(e0: float, e1: float, x: float) -> float:
	var t := clampf((x - e0) / (e1 - e0), 0.0, 1.0)
	return t * t * (3.0 - 2.0 * t)
