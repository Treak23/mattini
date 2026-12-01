// Far terrain and alpine ring surface shader (brief v0.7.0-06; docs/SPEC.md §10, §13 row 60).
// Shades the 10 m alpine ring and 50 m outer surroundings with:
// - sRGB colour texture (albedo_texture),
// - capture-shadow lift: 1 + (shadow_lift - 1) * m inside capture_shadow_rect, clamped at 1,
// - Schlick-GGX roughness 0.95 base BRDF, and
// - triplanar Poly Haven rock_face_03 (CC0) on non-snow steep slopes between 35° and 55°.

shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, diffuse_burley, specular_schlick_ggx;

uniform sampler2D albedo_texture : source_color, filter_linear_mipmap_anisotropic, repeat_disable;

group_uniforms capture_shadow;
uniform sampler2D capture_shadow : hint_default_black, filter_linear_mipmap_anisotropic, repeat_disable;
uniform vec4 capture_shadow_rect = vec4(0.0, 0.0, 1.0, 1.0);
uniform float shadow_lift = 3.0;

group_uniforms rock;
uniform sampler2D rock_albedo : source_color, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D rock_normal : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D rock_roughness : hint_roughness_r, filter_linear_mipmap_anisotropic, repeat_enable;
uniform float rock_scale_m = 2.7;
group_uniforms;

const float BASE_ROUGHNESS = 0.95;

varying vec3 v_vertex;
varying vec3 w_normal;

float luminance(vec3 c) {
	return dot(c, vec3(0.2126, 0.7152, 0.0722));
}

float mean_luminance(sampler2D tex) {
	return max(luminance(textureLod(tex, vec2(0.5), 16.0).rgb), 1e-4);
}

vec3 unpack_normal(vec4 s) {
	vec2 xy = s.xy * 2.0 - 1.0;
	return vec3(xy.x, -xy.y, sqrt(max(0.0, 1.0 - dot(xy, xy))));
}

void rock_triplanar(
	vec3 p,
	vec3 n,
	vec3 dpdx,
	vec3 dpdy,
	out float relative,
	out float rough,
	out vec3 bump
) {
	vec3 bw = pow(abs(n), vec3(4.0));
	bw /= max(bw.x + bw.y + bw.z, 1e-6);
	vec3 q = p / rock_scale_m;
	vec3 qx = dpdx / rock_scale_m;
	vec3 qy = dpdy / rock_scale_m;
	vec2 ux = q.zy;
	vec2 uy = q.xz;
	vec2 uz = q.xy;
	float mean = mean_luminance(rock_albedo);
	relative = (
		luminance(textureGrad(rock_albedo, ux, qx.zy, qy.zy).rgb) * bw.x
		+ luminance(textureGrad(rock_albedo, uy, qx.xz, qy.xz).rgb) * bw.y
		+ luminance(textureGrad(rock_albedo, uz, qx.xy, qy.xy).rgb) * bw.z
	) / mean;
	rough = textureGrad(rock_roughness, ux, qx.zy, qy.zy).r * bw.x
		+ textureGrad(rock_roughness, uy, qx.xz, qy.xz).r * bw.y
		+ textureGrad(rock_roughness, uz, qx.xy, qy.xy).r * bw.z;
	vec3 tx = unpack_normal(textureGrad(rock_normal, ux, qx.zy, qy.zy));
	vec3 ty = unpack_normal(textureGrad(rock_normal, uy, qx.xz, qy.xz));
	vec3 tz = unpack_normal(textureGrad(rock_normal, uz, qx.xy, qy.xy));
	bump = vec3(0.0, tx.y, tx.x) * bw.x + vec3(ty.x, 0.0, ty.y) * bw.y + vec3(tz.x, tz.y, 0.0) * bw.z;
}

void vertex() {
	v_vertex = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	w_normal = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
}

void fragment() {
	vec3 n = normalize(w_normal);
	vec3 dpdx = dFdx(v_vertex);
	vec3 dpdy = dFdy(v_vertex);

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

	float roughness = BASE_ROUGHNESS;
	vec3 bump = vec3(0.0);
	float slope = acos(clamp(n.y, -1.0, 1.0));
	float snow = smoothstep(0.35, 0.55, luminance(albedo));
	float w_rock = (1.0 - snow) * smoothstep(radians(35.0), radians(55.0), slope);
	if (w_rock > 0.0) {
		float relative;
		float rough;
		vec3 rock_bump;
		rock_triplanar(v_vertex, n, dpdx, dpdy, relative, rough, rock_bump);
		albedo *= mix(1.0, relative, w_rock);
		roughness = mix(roughness, rough, w_rock);
		bump += rock_bump * w_rock;
	}

	NORMAL = normalize((VIEW_MATRIX * vec4(normalize(n + bump), 0.0)).xyz);
	ALBEDO = albedo;
	ROUGHNESS = roughness;
}
