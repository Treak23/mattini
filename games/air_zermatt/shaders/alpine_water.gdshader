shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, diffuse_burley, specular_schlick_ggx;

uniform float night_factor : hint_range(0.0, 1.0) = 0.0;
uniform float flow_speed : hint_range(0.0, 6.0) = 1.65;
uniform float ripple_scale : hint_range(0.1, 4.0) = 0.55;
uniform float ripple_strength : hint_range(0.0, 0.35) = 0.11;
uniform vec4 shallow_color : source_color = vec4(0.16, 0.52, 0.58, 1.0);
uniform vec4 deep_color : source_color = vec4(0.06, 0.26, 0.36, 1.0);
uniform vec4 sky_reflection_day : source_color = vec4(0.52, 0.74, 0.96, 1.0);
uniform vec4 sky_reflection_night : source_color = vec4(0.05, 0.09, 0.18, 1.0);

varying flat vec3 v_col;
varying vec3 v_world_pos;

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
	v_world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	// Mattervispa flows northward (-Z in Godot local coordinates)
	float t = TIME * flow_speed;
	vec2 p = v_world_pos.xz * ripple_scale;

	float w1 = sin(p.x * 2.1 + p.y * 3.4 + t * 2.4);
	float w2 = cos(p.x * 3.7 - p.y * 2.6 + t * 1.9);
	float w3 = sin((p.x + p.y) * 5.3 + t * 3.2);

	float dx = (2.1 * cos(p.x * 2.1 + p.y * 3.4 + t * 2.4)
		- 3.7 * sin(p.x * 3.7 - p.y * 2.6 + t * 1.9)
		+ 5.3 * cos((p.x + p.y) * 5.3 + t * 3.2)) * ripple_strength;
	float dz = (3.4 * cos(p.x * 2.1 + p.y * 3.4 + t * 2.4)
		+ 2.6 * sin(p.x * 3.7 - p.y * 2.6 + t * 1.9)
		+ 5.3 * cos((p.x + p.y) * 5.3 + t * 3.2)) * ripple_strength;

	vec3 world_ripple_n = normalize(vec3(-dx, 1.0, -dz));
	vec3 view_ripple_n = normalize((VIEW_MATRIX * vec4(world_ripple_n, 0.0)).xyz);
	NORMAL = view_ripple_n;

	float ndotv = clamp(dot(NORMAL, VIEW), 0.0, 1.0);
	float fresnel = pow(1.0 - ndotv, 4.0);
	float crest = clamp((w1 + w2 + w3) * 0.16 + 0.5, 0.0, 1.0);

	vec3 base_water = mix(deep_color.rgb, shallow_color.rgb, crest * 0.55 + 0.25);
	base_water = mix(base_water, v_col, 0.35);
	vec3 foam = vec3(0.84, 0.92, 0.96) * smoothstep(0.78, 0.96, crest) * 0.35 * (1.0 - night_factor * 0.75);
	vec3 sky_refl = mix(sky_reflection_day.rgb, sky_reflection_night.rgb, night_factor);

	ALBEDO = mix(base_water + foam, sky_refl, clamp(fresnel * 0.72, 0.0, 0.78));
	ROUGHNESS = mix(0.08, 0.16, crest);
	SPECULAR = 0.88;
	METALLIC = 0.12;
}
