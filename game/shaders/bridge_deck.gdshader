// Bridge deck shader (FB-004, 1.0.0): top faces sample the shared aerial photo (single-grid or
// tiled Texture2DArray with continuous-derivative textureGrad) and optional capture-shadow lift,
// falling back to neutral weathered asphalt when no photo is loaded. Side and underside faces
// draw a labelled placeholder matte concrete/stone colour (aerial photography cannot see beneath
// a bridge deck).

shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, diffuse_burley, specular_schlick_ggx;

uniform bool has_photo = false;
uniform sampler2D photo : source_color, filter_linear_mipmap_anisotropic, repeat_disable;
uniform vec4 photo_rect = vec4(0.0, 0.0, 1.0, 1.0);

uniform bool tiled_enabled = false;
uniform sampler2DArray tiled_photo_valley : source_color, filter_linear_mipmap_anisotropic, repeat_disable;
uniform sampler2DArray tiled_photo_outer : source_color, filter_linear_mipmap_anisotropic, repeat_disable;
uniform sampler2D tiled_photo_index : hint_default_black, filter_nearest, repeat_disable;
uniform vec4 tiled_photo_grid = vec4(0.0, 0.0, 1.0, 0.0);

uniform sampler2D capture_shadow : hint_default_black, filter_linear_mipmap_anisotropic, repeat_disable;
uniform vec4 capture_shadow_rect = vec4(0.0, 0.0, 1.0, 1.0);
uniform sampler2DArray tiled_shadow_valley : hint_default_black, filter_linear_mipmap_anisotropic, repeat_disable;
uniform sampler2DArray tiled_shadow_outer : hint_default_black, filter_linear_mipmap_anisotropic, repeat_disable;
uniform sampler2D tiled_shadow_index : hint_default_black, filter_nearest, repeat_disable;
uniform vec4 tiled_shadow_grid = vec4(0.0, 0.0, 1.0, 0.0);
uniform float shadow_lift = 3.0;

// Fallback top colour without photo (weathered asphalt) and side/underside concrete (placeholder).
uniform vec3 deck_fallback_albedo : source_color = vec3(0.38, 0.38, 0.37);
uniform vec3 structure_albedo : source_color = vec3(0.55, 0.54, 0.52);

varying vec3 v_world_pos;
varying vec3 v_world_normal;

ivec2 tiled_lookup(sampler2D index_tex, vec4 tile_grid, vec2 xz, out vec2 tile_uv) {
	float tile_m = tile_grid.z;
	if (tile_m <= 0.0) {
		tile_uv = vec2(0.0);
		return ivec2(0, 0);
	}
	vec2 rel = xz - tile_grid.xy;
	vec2 f_tile = floor(rel / tile_m);
	ivec2 tc = ivec2(f_tile);
	tile_uv = (rel - f_tile * tile_m) / tile_m;
	ivec2 dims = textureSize(index_tex, 0);
	if (tc.x < 0 || tc.y < 0 || tc.x >= dims.x || tc.y >= dims.y) {
		return ivec2(0, 0);
	}
	vec4 idx = texelFetch(index_tex, tc, 0);
	int tier = int(round(idx.b * 255.0));
	int layer = int(round(idx.r * 255.0)) + int(round(idx.g * 255.0)) * 256;
	return ivec2(tier, layer);
}

bool sample_photo_top(vec2 xz, vec2 ddx_xz, vec2 ddy_xz, out vec3 rgb) {
	if (tiled_enabled) {
		vec2 tuv;
		ivec2 tl = tiled_lookup(tiled_photo_index, tiled_photo_grid, xz, tuv);
		vec2 dpdx = ddx_xz / max(tiled_photo_grid.z, 1e-6);
		vec2 dpdy = ddy_xz / max(tiled_photo_grid.z, 1e-6);
		if (tl.x == 1) {
			rgb = textureGrad(tiled_photo_valley, vec3(tuv, float(tl.y)), dpdx, dpdy).rgb;
			return true;
		}
		if (tl.x == 2) {
			rgb = textureGrad(tiled_photo_outer, vec3(tuv, float(tl.y)), dpdx, dpdy).rgb;
			return true;
		}
		rgb = deck_fallback_albedo;
		return false;
	}
	if (!has_photo) {
		rgb = deck_fallback_albedo;
		return false;
	}
	vec2 uv = (xz - photo_rect.xy) / photo_rect.zw;
	if (uv.x < 0.0 || uv.x > 1.0 || uv.y < 0.0 || uv.y > 1.0) {
		rgb = deck_fallback_albedo;
		return false;
	}
	rgb = texture(photo, uv).rgb;
	return true;
}

float sample_shadow_top(vec2 xz, vec2 ddx_xz, vec2 ddy_xz) {
	if (tiled_enabled) {
		vec2 tuv;
		ivec2 tl = tiled_lookup(tiled_shadow_index, tiled_shadow_grid, xz, tuv);
		vec2 dpdx = ddx_xz / max(tiled_shadow_grid.z, 1e-6);
		vec2 dpdy = ddy_xz / max(tiled_shadow_grid.z, 1e-6);
		if (tl.x == 1) {
			return textureGrad(tiled_shadow_valley, vec3(tuv, float(tl.y)), dpdx, dpdy).r;
		}
		if (tl.x == 2) {
			return textureGrad(tiled_shadow_outer, vec3(tuv, float(tl.y)), dpdx, dpdy).r;
		}
		return 0.0;
	}
	vec2 uv = (xz - capture_shadow_rect.xy) / capture_shadow_rect.zw;
	if (uv.x < 0.0 || uv.x > 1.0 || uv.y < 0.0 || uv.y > 1.0) {
		return 0.0;
	}
	return texture(capture_shadow, uv).r;
}

void vertex() {
	v_world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	v_world_normal = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
}

void fragment() {
	vec3 n = normalize(v_world_normal);
	if (n.y > 0.7) {
		vec2 xz = v_world_pos.xz;
		vec2 ddx_xz = dFdx(xz);
		vec2 ddy_xz = dFdy(xz);
		vec3 col;
		if (sample_photo_top(xz, ddx_xz, ddy_xz, col)) {
			float m = sample_shadow_top(xz, ddx_xz, ddy_xz);
			col = min(col * (1.0 + (shadow_lift - 1.0) * m), vec3(1.0));
		}
		ALBEDO = col;
		ROUGHNESS = 0.88;
	} else {
		ALBEDO = structure_albedo;
		ROUGHNESS = 0.92;
	}
	SPECULAR = 0.15;
}
