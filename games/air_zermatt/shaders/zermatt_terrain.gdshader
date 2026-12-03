shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, diffuse_burley, specular_schlick_ggx;

uniform sampler2D albedo_tex : source_color, filter_linear_mipmap, repeat_disable;
uniform bool has_albedo_tex = false;
uniform vec4 albedo_rect = vec4(0.0, 0.0, 5000.0, 5000.0);
uniform vec4 albedo_tint : source_color = vec4(1.0, 1.0, 1.0, 1.0);
uniform float matte_roughness = 0.90;
uniform float snow_roughness = 0.34;
uniform float water_roughness = 0.16;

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
	float rock_mask = smoothstep(0.28, 0.56, slope);
	if (rock_mask > 0.001) {
		float strata_warp = value_noise(v_world_pos.xz * 0.06) * 2.4;
		float strata_coord = v_world_pos.y * 0.65 + v_world_pos.x * 0.11 - v_world_pos.z * 0.08;
		float strata = sin(strata_coord * 1.8 + strata_warp);
		base_albedo *= (1.0 + rock_mask * strata * 0.065);
	}

	ALBEDO = clamp(base_albedo, vec3(0.01), vec3(1.0));
	SPECULAR = 0.25;
	METALLIC = 0.0;
	if (v_mat_kind > 0.5 && v_mat_kind < 1.5) {
		ROUGHNESS = snow_roughness;
		SPECULAR = 0.45;
	} else if (v_mat_kind >= 1.5 && v_mat_kind < 2.5) {
		ROUGHNESS = water_roughness;
		SPECULAR = 0.55;
	} else if (v_mat_kind >= 2.5) {
		ROUGHNESS = 0.78;
	} else {
		ROUGHNESS = matte_roughness;
	}
}
