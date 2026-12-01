// Far terrain and alpine ring skirt shader (brief v0.7.0-06): double-sided cut-edge skirt
// matching capture-shadow lift and 0.95 Schlick-GGX roughness, biased along the view ray
// in vertex() so screen projection stays exact while avoiding Z-fighting at the ring seam.

shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_disabled, diffuse_burley, specular_schlick_ggx;

uniform sampler2D albedo_texture : source_color, filter_linear_mipmap_anisotropic, repeat_disable;

group_uniforms capture_shadow;
uniform sampler2D capture_shadow : hint_default_black, filter_linear_mipmap_anisotropic, repeat_disable;
uniform vec4 capture_shadow_rect = vec4(0.0, 0.0, 1.0, 1.0);
uniform float shadow_lift = 3.0;
group_uniforms;

const float BASE_ROUGHNESS = 0.95;

varying vec3 v_vertex;

void vertex() {
	vec3 world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	v_vertex = world_pos;
	vec3 cam_pos = (INV_VIEW_MATRIX * vec4(0.0, 0.0, 0.0, 1.0)).xyz;
	vec3 to_vert = world_pos - cam_pos;
	float dist = length(to_vert);
	if (dist > 0.1) {
		vec3 world_bias = (to_vert / dist) * clamp(dist * 1e-4, 0.005, 0.5);
		VERTEX += (inverse(MODEL_MATRIX) * vec4(world_bias, 0.0)).xyz;
	}
}

void fragment() {
	vec3 albedo = texture(albedo_texture, UV).rgb;
	vec2 muv = (v_vertex.xz - capture_shadow_rect.xy) / max(capture_shadow_rect.zw, vec2(1e-6));
	float m = texture(capture_shadow, muv).r;
	if (
		capture_shadow_rect.z <= 0.0
		|| capture_shadow_rect.w <= 0.0
		|| any(lessThan(muv, vec2(0.0)))
		|| any(greaterThan(muv, vec2(1.0)))
	) {
		m = 0.0;
	}
	albedo = min(albedo * (1.0 + (shadow_lift - 1.0) * m), vec3(1.0));
	ALBEDO = albedo;
	ROUGHNESS = BASE_ROUGHNESS;
}
