shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, diffuse_burley, specular_schlick_ggx;

uniform sampler2D albedo_tex : source_color, filter_linear_mipmap, repeat_disable;
uniform bool has_albedo_tex = false;
uniform vec4 albedo_rect = vec4(0.0, 0.0, 5000.0, 5000.0);
uniform vec4 albedo_tint : source_color = vec4(1.0, 1.0, 1.0, 1.0);
uniform float matte_roughness = 0.90;
uniform float snow_roughness = 0.34;
uniform float water_roughness = 0.16;
uniform float snowline_elevation_m = 2950.0;
uniform float winter_amount : hint_range(0.0, 1.0) = 0.0;

varying flat vec3 v_col;
varying flat float v_mat_kind;
varying vec3 v_world_pos;

vec3 srgb_to_linear(vec3 c) {
	return mix(
		pow((c + 0.055) / 1.055, vec3(2.4)),
		c / 12.92,
		lessThanEqual(c, vec3(0.04045))
	);
}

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
	vec3 c = COLOR.rgb * albedo_tint.rgb;
	if (!OUTPUT_IS_SRGB) {
		c = srgb_to_linear(c);
	}
	v_col = c;
	v_mat_kind = UV.x;
	v_world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	vec3 smooth_n = normalize(NORMAL);
	vec3 face_n = cross(dFdx(VERTEX), dFdy(VERTEX));
	float n_len = length(face_n);
	if (n_len > 1e-6) {
		face_n /= n_len;
		if (dot(face_n, smooth_n) < 0.0) {
			face_n = -face_n;
		}
		NORMAL = normalize(mix(smooth_n, face_n, 0.60));
	}

	vec3 world_n = normalize((INV_VIEW_MATRIX * vec4(NORMAL, 0.0)).xyz);

	vec3 base_albedo = v_col;
	if (has_albedo_tex) {
		vec2 tex_uv = clamp(
			(v_world_pos.xz - albedo_rect.xy) / max(albedo_rect.zw, vec2(1.0)),
			vec2(0.0),
			vec2(1.0)
		);
		base_albedo = texture(albedo_tex, tex_uv).rgb * albedo_tint.rgb;
	}

	// Subtle 0.9 m meadow/gravel micro-grain + steep rock strata
	float g_fine = value_noise(v_world_pos.xz / 0.9);
	float g_med = value_noise(v_world_pos.xz / 2.7);
	float micro_grain = (g_fine * 0.65 + g_med * 0.35) - 0.5;
	base_albedo *= (1.0 + micro_grain * 0.085);

	float slope = 1.0 - clamp(world_n.y, 0.0, 1.0);
	vec3 relief_world_n = world_n;
	float rock_mask = smoothstep(0.28, 0.56, slope);
	if (rock_mask > 0.001) {
		float strata_warp = value_noise(v_world_pos.xz * 0.06) * 2.4;
		float strata_coord = v_world_pos.y * 0.65 + v_world_pos.x * 0.11 - v_world_pos.z * 0.08;
		float strata_phase = strata_coord * 1.8 + strata_warp;
		float strata = sin(strata_phase);
		float strata_d = cos(strata_phase);
		float fissure = value_noise(v_world_pos.xz * 0.24 + vec2(v_world_pos.y * 0.15, 0.0)) - 0.5;
		base_albedo *= (1.0 + rock_mask * (strata * 0.075 + fissure * 0.09));
		vec3 strata_grad = vec3(0.11, -0.58, -0.08) * strata_d + vec3(fissure * 0.35, 0.0, -fissure * 0.35);
		relief_world_n = normalize(relief_world_n + strata_grad * rock_mask * 0.32);
	}

	bool is_glacier = (v_mat_kind > 0.5 && v_mat_kind < 1.5);
	bool is_waterbed = (v_mat_kind >= 1.5 && v_mat_kind < 2.5);
	if (is_glacier && slope < 0.48) {
		float crev_warp = value_noise(v_world_pos.xz * 0.018) * 2.2;
		float crev_u = v_world_pos.x * 0.052 + v_world_pos.z * 0.039 + crev_warp;
		float crev_wave = sin(crev_u * PI);
		float crev_slot = smoothstep(0.76, 0.98, abs(crev_wave));
		float crev_d = cos(crev_u * PI) * sign(crev_wave);
		float glacier_flat = 1.0 - smoothstep(0.18, 0.48, slope);
		base_albedo = mix(base_albedo, vec3(0.56, 0.77, 0.94), crev_slot * 0.42 * glacier_flat);
		relief_world_n = normalize(
			relief_world_n + vec3(0.52, 0.0, 0.39) * crev_d * crev_slot * glacier_flat * 0.45
		);
	}

	float winter_snow_mask = 0.0;
	float rime_mask = 0.0;
	float ice_glaze_mask = 0.0;
	if (winter_amount > 0.001) {
		float snow_warp = (value_noise(v_world_pos.xz * 0.015) - 0.5) * 90.0
			+ (value_noise(v_world_pos.xz * 0.07) - 0.5) * 26.0;
		float elev_mask = smoothstep(
			snowline_elevation_m - 45.0,
			snowline_elevation_m + 65.0,
			v_world_pos.y + snow_warp
		);
		float winter_elev = clamp(elev_mask * winter_amount, 0.0, 1.0);

		// Desaturate exposed steep terrain greens into cold winter gneiss/granite.
		float green_excess = max(base_albedo.g - max(base_albedo.r, base_albedo.b), 0.0);
		float steep_rock = smoothstep(0.24, 0.52, slope);
		float green_kill = clamp(green_excess * 6.5 * winter_elev, 0.0, 1.0);
		float cliff_desat = max(green_kill * steep_rock, steep_rock * 0.48 * winter_elev);
		float rock_luma = dot(base_albedo, vec3(0.299, 0.587, 0.114));
		vec3 winter_gneiss = vec3(0.42, 0.46, 0.52) * clamp(0.68 + rock_luma * 0.70, 0.55, 1.20);
		base_albedo = mix(base_albedo, winter_gneiss, cliff_desat);

		// Pale blue-white rime ice streaks in vertical gullies and fissures.
		float gully_noise = value_noise(
			vec2(v_world_pos.x * 0.14 + v_world_pos.z * 0.14, v_world_pos.y * 0.035)
		);
		float fissure_streak = value_noise(
			vec2(v_world_pos.x * 0.32 - v_world_pos.z * 0.28, v_world_pos.y * 0.08)
		);
		float rime_streaks = smoothstep(0.44, 0.76, gully_noise * 0.65 + fissure_streak * 0.35);
		rime_mask = clamp(steep_rock * rime_streaks * winter_elev * 0.85, 0.0, 0.85);
		base_albedo = mix(base_albedo, vec3(0.76, 0.85, 0.96), rime_mask);

		// Glazed winter ice over waterbeds, glaciers, and frozen pockets.
		float frozen_surface = (is_waterbed || is_glacier)
			? 1.0
			: smoothstep(0.55, 0.85, gully_noise) * (1.0 - smoothstep(0.22, 0.48, slope)) * 0.35;
		float glaze_weight = is_waterbed ? 0.90 : (is_glacier ? 0.55 : 0.45);
		ice_glaze_mask = clamp(frozen_surface * winter_elev * glaze_weight, 0.0, 0.92);
		base_albedo = mix(base_albedo, vec3(0.82, 0.90, 0.98), ice_glaze_mask);

		// Shed snow off steep granite cliff faces (slope > 0.56).
		float slope_shed = 1.0 - smoothstep(0.36, 0.56, slope);
		float snow_cover = clamp(elev_mask * slope_shed * winter_amount, 0.0, 1.0);
		winter_snow_mask = is_waterbed ? snow_cover * 0.30 : snow_cover;
		vec3 alpine_snow = vec3(0.93, 0.96, 1.0) * (1.0 + micro_grain * 0.035);
		base_albedo = mix(base_albedo, alpine_snow, winter_snow_mask);
	}

	float snow_coverage = clamp(winter_snow_mask + (is_glacier ? 0.65 : 0.0), 0.0, 1.0);
	float sparkle = 0.0;
	if (snow_coverage > 0.2 && relief_world_n.y > 0.50) {
		float sp_cell = hash21(floor(v_world_pos.xz * 7.5));
		sparkle = smoothstep(0.935, 0.995, sp_cell) * snow_coverage;
		base_albedo += vec3(0.14, 0.16, 0.20) * sparkle;
	}

	NORMAL = normalize((VIEW_MATRIX * vec4(relief_world_n, 0.0)).xyz);
	ALBEDO = clamp(base_albedo, vec3(0.01), vec3(1.0));
	float base_spec = 0.25;
	float base_rough = matte_roughness;
	METALLIC = 0.0;
	if (is_glacier) {
		base_rough = snow_roughness;
		base_spec = 0.45;
	} else if (is_waterbed) {
		base_rough = water_roughness;
		base_spec = 0.55;
	} else if (v_mat_kind >= 2.5) {
		base_rough = 0.78;
	}
	float final_rough = mix(base_rough, snow_roughness, winter_snow_mask);
	final_rough = mix(final_rough, 0.22, rime_mask);
	final_rough = mix(final_rough, 0.14, ice_glaze_mask);
	ROUGHNESS = mix(final_rough, 0.08, sparkle);
	float final_spec = mix(base_spec, 0.45, winter_snow_mask);
	final_spec = mix(final_spec, 0.58, rime_mask);
	final_spec = mix(final_spec, 0.72, ice_glaze_mask);
	SPECULAR = mix(final_spec, 0.95, sparkle);
}
