shader_type spatial;
render_mode blend_mix, depth_draw_always, cull_disabled, diffuse_burley, specular_schlick_ggx;

uniform float night_factor : hint_range(0.0, 1.0) = 0.0;
uniform float flow_speed : hint_range(0.0, 6.0) = 1.65;
uniform float ripple_scale : hint_range(0.1, 4.0) = 0.55;
uniform float ripple_strength : hint_range(0.0, 0.35) = 0.085;
uniform vec3 deep_color = vec3(0.038, 0.078, 0.092);
uniform vec3 glacial_color = vec3(0.095, 0.155, 0.168);
uniform vec4 sky_reflection_day : source_color = vec4(0.52, 0.74, 0.96, 1.0);
uniform vec4 sky_reflection_night : source_color = vec4(0.05, 0.09, 0.18, 1.0);

varying vec2 v_uv;
varying float v_rapids;
varying float v_water_kind;
varying vec3 v_world_pos;

void vertex() {
	v_uv = UV;
	v_rapids = COLOR.r;
	v_water_kind = COLOR.a * 255.0;
	v_world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	float u_bank = v_uv.x;
	float v_flow_m = v_uv.y;
	bool is_lake = (v_water_kind > 3.5);
	float eff_flow = is_lake ? 0.0 : flow_speed;

	// Advect dual-scale normal ripples strictly downstream (flow_speed == 0.0 for lakes)
	vec2 flow_uv = vec2(u_bank * 2.5, v_flow_m * 0.35 - TIME * eff_flow);
	vec2 p1 = flow_uv * 2.2 * ripple_scale;
	vec2 p2 = flow_uv * 5.4 * ripple_scale;

	float w1 = sin(p1.x * 2.1 + p1.y * 3.4);
	float w2 = cos(p1.x * 3.7 - p1.y * 2.6);
	float w3 = sin((p2.x + p2.y) * 2.9);

	float dx = (2.1 * cos(p1.x * 2.1 + p1.y * 3.4)
		- 3.7 * sin(p1.x * 3.7 - p1.y * 2.6)) * 2.2 * ripple_scale
		+ (2.9 * cos((p2.x + p2.y) * 2.9)) * 5.4 * ripple_scale;
	float dz = (3.4 * cos(p1.x * 2.1 + p1.y * 3.4)
		+ 2.6 * sin(p1.x * 3.7 - p1.y * 2.6)) * 2.2 * ripple_scale
		+ (2.9 * cos((p2.x + p2.y) * 2.9)) * 5.4 * ripple_scale;

	if (is_lake) {
		vec2 lp = v_world_pos.xz * 0.38 * ripple_scale + vec2(TIME * 0.22, -TIME * 0.16);
		w1 = sin(lp.x * 2.3 + lp.y * 1.7) * 0.45;
		w2 = cos(lp.x * 3.1 - lp.y * 2.9) * 0.45;
		w3 = sin((lp.x - lp.y) * 4.4) * 0.35;
		dx = (2.3 * cos(lp.x * 2.3 + lp.y * 1.7) - 3.1 * sin(lp.x * 3.1 - lp.y * 2.9)) * 0.25;
		dz = (1.7 * cos(lp.x * 2.3 + lp.y * 1.7) + 2.9 * sin(lp.x * 3.1 - lp.y * 2.9)) * 0.25;
	}

	vec3 world_n = normalize((INV_VIEW_MATRIX * vec4(NORMAL, 0.0)).xyz);
	vec3 ripple_n = normalize(world_n + vec3(-dx * ripple_strength * 0.18, 0.0, -dz * ripple_strength * 0.18));
	NORMAL = normalize((VIEW_MATRIX * vec4(ripple_n, 0.0)).xyz);

	float ndotv = clamp(dot(NORMAL, VIEW), 0.0, 1.0);
	float fresnel = pow(1.0 - ndotv, 4.0);
	float crest = clamp((w1 + w2 + w3) * 0.16 + 0.5, 0.0, 1.0);

	// Zermatt glacial mineral meltwater palette (linear)
	vec3 base_water = mix(deep_color, glacial_color, clamp(crest * 0.48 + 0.32 + v_rapids * 0.25, 0.0, 1.0));

	// Subtle whitewater foam ONLY where rapids > 0.25 or river bank riffles
	float rapids_mask = smoothstep(0.25, 0.70, v_rapids);
	float bank_riffle = (1.0 - float(is_lake))
		* smoothstep(0.58, 0.88, abs(u_bank))
		* smoothstep(0.98, 0.72, abs(u_bank))
		* 0.42;
	float foam_amt = clamp(
		(rapids_mask * smoothstep(0.38, 0.82, crest)
			+ bank_riffle * smoothstep(0.46, 0.86, crest))
			* (1.0 - night_factor * 0.78),
		0.0,
		0.76
	);

	vec3 foam_col = vec3(0.76, 0.81, 0.83);
	vec3 water_col = mix(base_water, foam_col, foam_amt);
	vec3 sky_refl = mix(sky_reflection_day.rgb, sky_reflection_night.rgb, night_factor);
	float refl_mix = clamp(fresnel * 0.72, 0.0, 0.78) * (1.0 - foam_amt * 0.7);

	ALBEDO = mix(water_col, sky_refl, refl_mix);
	ALPHA = smoothstep(1.0, 0.68, abs(u_bank));
	ROUGHNESS = mix(is_lake ? 0.05 : 0.10, 0.52, foam_amt);
	SPECULAR = mix(0.86, 0.25, foam_amt);
	METALLIC = 0.08;
}
