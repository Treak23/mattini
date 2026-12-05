shader_type spatial;
render_mode blend_mix, depth_draw_never, cull_disabled, diffuse_burley, specular_schlick_ggx;

uniform float snowline_elevation_m = 2950.0;
uniform float winter_amount : hint_range(0.0, 1.0) = 0.0;

varying vec2 v_uv;
varying vec3 v_world_pos;

void vertex() {
	v_uv = UV;
	v_world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	if (winter_amount <= 0.05) {
		discard;
	}

	float elev_fade = smoothstep(
		snowline_elevation_m - 35.0,
		snowline_elevation_m + 35.0,
		v_world_pos.y
	);
	float edge_feather = smoothstep(1.0, 0.72, abs(v_uv.x));
	float alpha = clamp(elev_fade * edge_feather * winter_amount, 0.0, 1.0);
	if (alpha < 0.02) {
		discard;
	}

	// Longitudinal snowcat corduroy grooves running along v_dist_m (varying across u_edge)
	float cord_phase = v_uv.x * 46.0 + sin(v_uv.y * 0.05) * 0.45;
	float cord = sin(cord_phase * PI);
	float cord_d = cos(cord_phase * PI);

	// Derive across-piste world direction from screen-space gradient of u_edge
	vec3 dpdx = dFdx(v_world_pos);
	vec3 dpdy = dFdy(v_world_pos);
	float dudx = dFdx(v_uv.x);
	float dudy = dFdy(v_uv.x);
	vec3 across_dir = dpdx * dudx + dpdy * dudy;
	vec3 world_n = normalize((INV_VIEW_MATRIX * vec4(NORMAL, 0.0)).xyz);
	if (length(across_dir) > 1e-6) {
		across_dir = normalize(across_dir);
		world_n = normalize(world_n + across_dir * (cord_d * 0.16));
		NORMAL = normalize((VIEW_MATRIX * vec4(world_n, 0.0)).xyz);
	}

	vec3 ridge_col = vec3(0.96, 0.98, 1.0);
	vec3 trough_col = vec3(0.89, 0.94, 0.99);
	float cord_t = clamp(0.5 + 0.5 * cord, 0.0, 1.0);
	ALBEDO = mix(trough_col, ridge_col, cord_t);
	ALPHA = alpha;
	ROUGHNESS = mix(0.36, 0.22, cord_t);
	SPECULAR = 0.62;
	METALLIC = 0.0;
}
