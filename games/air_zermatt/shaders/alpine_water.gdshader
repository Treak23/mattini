shader_type spatial;
render_mode blend_mix, depth_draw_always, cull_disabled, diffuse_burley, specular_schlick_ggx;

uniform float night_factor : hint_range(0.0, 1.0) = 0.0;
uniform float snowline_elevation_m = 2950.0;
uniform float winter_amount : hint_range(0.0, 1.0) = 0.0;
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

float hash21(vec2 p) {
	vec3 p3 = fract(vec3(p.xyx) * 0.1031);
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.x + p3.y) * p3.z);
}

float value_noise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	vec2 u = f * f * (3.0 - 2.0 * f);
	float a = hash21(i);
	float b = hash21(i + vec2(1.0, 0.0));
	float c = hash21(i + vec2(0.0, 1.0));
	float d = hash21(i + vec2(1.0, 1.0));
	return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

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

	float freeze_t = 0.0;
	if (winter_amount > 0.001) {
		float freeze_warp = (value_noise(v_world_pos.xz * 0.014) - 0.5) * 65.0;
		float freeze_elev = smoothstep(
			snowline_elevation_m - 40.0,
			snowline_elevation_m + 50.0,
			v_world_pos.y + freeze_warp
		);
		freeze_t = clamp(freeze_elev * winter_amount, 0.0, 1.0);
	}
	float wave_active = 1.0 - smoothstep(0.20, 0.72, freeze_t);
	float eff_flow = is_lake ? 0.0 : flow_speed * wave_active;

	// Advect dual-scale normal ripples strictly downstream (halted when frozen)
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
		float lake_t = TIME * wave_active;
		vec2 lp = v_world_pos.xz * 0.38 * ripple_scale + vec2(lake_t * 0.22, -lake_t * 0.16);
		w1 = sin(lp.x * 2.3 + lp.y * 1.7) * 0.45;
		w2 = cos(lp.x * 3.1 - lp.y * 2.9) * 0.45;
		w3 = sin((lp.x - lp.y) * 4.4) * 0.35;
		dx = (2.3 * cos(lp.x * 2.3 + lp.y * 1.7) - 3.1 * sin(lp.x * 3.1 - lp.y * 2.9)) * 0.25;
		dz = (1.7 * cos(lp.x * 2.3 + lp.y * 1.7) + 2.9 * sin(lp.x * 3.1 - lp.y * 2.9)) * 0.25;
	}

	float ice_crack = 0.0;
	float ice_drift = 0.0;
	vec2 crack_grad = vec2(0.0);
	if (freeze_t > 0.001) {
		float n_coarse = value_noise(v_world_pos.xz * 0.045);
		float n_fine = value_noise(v_world_pos.xz * 0.19);
		ice_drift = clamp(n_coarse * 0.7 + n_fine * 0.3, 0.0, 1.0);
		if (is_lake) {
			float c1 = abs(sin(v_world_pos.x * 0.065 + v_world_pos.z * 0.048 + n_coarse * 3.2));
			float c2 = abs(cos(v_world_pos.x * 0.042 - v_world_pos.z * 0.071 + n_fine * 2.1));
			float ridge = 1.0 - min(c1, c2);
			ice_crack = smoothstep(0.86, 0.99, ridge);
			crack_grad = vec2(cos(v_world_pos.x * 0.065), sin(v_world_pos.z * 0.071)) * ice_crack * 0.32;
		}
	}

	vec3 world_n = normalize((INV_VIEW_MATRIX * vec4(NORMAL, 0.0)).xyz);
	float eff_ripple = ripple_strength * wave_active;
	vec3 ripple_n = normalize(world_n + vec3(
		-dx * eff_ripple * 0.18 + crack_grad.x,
		0.0,
		-dz * eff_ripple * 0.18 + crack_grad.y
	));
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
			* (1.0 - night_factor * 0.78) * wave_active,
		0.0,
		0.76
	);

	vec3 foam_col = vec3(0.76, 0.81, 0.83);
	vec3 water_col = mix(base_water, foam_col, foam_amt);
	vec3 sky_refl = mix(sky_reflection_day.rgb, sky_reflection_night.rgb, night_factor);
	float refl_mix = clamp(fresnel * 0.72, 0.0, 0.78) * (1.0 - foam_amt * 0.7) * wave_active;
	vec3 liquid_albedo = mix(water_col, sky_refl, refl_mix);

	vec3 frozen_albedo = liquid_albedo;
	float frozen_rough = 0.45;
	float frozen_spec = 0.48;
	if (freeze_t > 0.001) {
		if (is_lake) {
			float drift_mask = smoothstep(0.36, 0.74, ice_drift);
			vec3 lake_ice = vec3(0.73, 0.85, 0.95);
			vec3 lake_snow = vec3(0.89, 0.94, 0.99);
			frozen_albedo = mix(lake_ice, lake_snow, drift_mask);
			frozen_albedo = mix(frozen_albedo, vec3(0.54, 0.70, 0.84), ice_crack * 0.55);
			frozen_albedo = mix(frozen_albedo, sky_refl, fresnel * 0.25 * (1.0 - drift_mask));
			frozen_rough = mix(0.22, 0.52, drift_mask);
			frozen_spec = mix(0.68, 0.40, drift_mask);
		} else {
			float center_ice = (1.0 - smoothstep(0.18, 0.62, abs(u_bank)))
				* smoothstep(0.32, 0.72, ice_drift);
			vec3 river_snow = vec3(0.92, 0.95, 0.99);
			vec3 river_ice = vec3(0.82, 0.90, 0.97);
			frozen_albedo = mix(river_snow, river_ice, center_ice * 0.78);
			frozen_rough = mix(0.46, 0.24, center_ice * 0.78);
			frozen_spec = mix(0.38, 0.62, center_ice * 0.78);
		}
	}

	ALBEDO = mix(liquid_albedo, frozen_albedo, freeze_t);
	float liquid_alpha = smoothstep(1.0, 0.68, abs(u_bank));
	float frozen_alpha = smoothstep(1.0, 0.82, abs(u_bank));
	ALPHA = mix(liquid_alpha, frozen_alpha, freeze_t);
	float liquid_rough = mix(is_lake ? 0.05 : 0.10, 0.52, foam_amt);
	float liquid_spec = mix(0.86, 0.25, foam_amt);
	ROUGHNESS = mix(liquid_rough, frozen_rough, freeze_t);
	SPECULAR = mix(liquid_spec, frozen_spec, freeze_t);
	METALLIC = mix(0.08, 0.02, freeze_t);
}
