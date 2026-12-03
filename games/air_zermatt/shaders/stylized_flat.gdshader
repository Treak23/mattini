shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, diffuse_burley, specular_schlick_ggx;

uniform float base_roughness : hint_range(0.0, 1.0) = 0.88;
uniform float base_specular : hint_range(0.0, 1.0) = 0.22;
uniform float facet_contrast : hint_range(0.0, 0.3) = 0.06;

varying flat vec3 v_col;

vec3 srgb_to_linear(vec3 c) {
	vec3 lo = c / 12.92;
	vec3 hi = pow((c + vec3(0.055)) / 1.055, vec3(2.4));
	return mix(lo, hi, step(vec3(0.04045), c));
}

void vertex() {
	vec3 col = COLOR.rgb;
	if (!OUTPUT_IS_SRGB) {
		col = srgb_to_linear(col);
	}
	v_col = col;
}

void fragment() {
	vec3 flat_n = normalize(cross(dFdy(VERTEX), dFdx(VERTEX)));
	if (dot(flat_n, NORMAL) < 0.0) {
		flat_n = -flat_n;
	}
	NORMAL = flat_n;

	// Subtle facet shading cue based on world/view slope contrast without washing colors.
	float facet_shade = 1.0 + facet_contrast * (flat_n.y - 0.5);
	ALBEDO = clamp(v_col * facet_shade, vec3(0.0), vec3(1.0));
	ROUGHNESS = base_roughness;
	SPECULAR = base_specular;
	METALLIC = 0.0;
}
