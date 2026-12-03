// Unified infrastructure shader (1.1.0): vertex colour (sRGB -> linear when !OUTPUT_IS_SRGB)
// and material kind encoded in UV.x:
//   0: matte mineral / concrete / ballast
//   1: weathered steel
//   2: warm tungsten station / amber heliport night beacon
//   3: green heliport perimeter night beacon

shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, diffuse_burley, specular_schlick_ggx;

global uniform float night_factor;

varying vec3 v_col;
varying float v_kind;


void vertex() {
	vec3 col = COLOR.rgb;
	if (!OUTPUT_IS_SRGB) {
		col = mix(
			pow((col + 0.055) / 1.055, vec3(2.4)),
			col / 12.92,
			lessThanEqual(col, vec3(0.04045))
		);
	}
	v_col = col;
	v_kind = UV.x;
}


void fragment() {
	ALBEDO = v_col;
	SPECULAR = 0.25;
	if (v_kind < 0.5) {
		ROUGHNESS = 0.90;
		METALLIC = 0.0;
	} else if (v_kind < 1.5) {
		ROUGHNESS = 0.45;
		METALLIC = 0.65;
	} else if (v_kind < 2.5) {
		ALBEDO = vec3(0.18, 0.16, 0.14);
		ROUGHNESS = 0.4;
		EMISSION = v_col * 3.5 * night_factor;
	} else {
		ALBEDO = vec3(0.12, 0.18, 0.14);
		ROUGHNESS = 0.4;
		EMISSION = v_col * 3.0 * night_factor;
	}
}
