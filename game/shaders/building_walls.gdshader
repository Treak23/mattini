// Building walls shader (v1.1.0): neutral plaster placeholder with subtle ground-contact and
// under-eave shading by day, and deterministic procedural warm tungsten windows at night driven
// by global night_factor. UV.x is horizontal distance along the wall face in metres, UV.y is
// normalized wall height [0, 1] from base to eave, UV2.x is wall height in metres, and UV2.y
// is a per-building seed.

shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, diffuse_burley, specular_schlick_ggx;

uniform vec4 albedo_color : source_color = vec4(0.78, 0.76, 0.72, 1.0);
uniform float roughness = 0.9;
global uniform float night_factor;

varying vec2 v_uv;
varying float v_height;
varying float v_seed;
varying vec3 v_world_normal;

void vertex() {
	v_uv = UV;
	v_height = UV2.x;
	v_seed = UV2.y;
	v_world_normal = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
}

void fragment() {
	ALBEDO = albedo_color.rgb
		* mix(0.88, 1.0, smoothstep(0.0, 0.18, v_uv.y))
		* mix(1.0, 0.93, smoothstep(0.82, 1.0, v_uv.y));
	ROUGHNESS = roughness;
	SPECULAR = 0.25;
	METALLIC = 0.0;

	vec3 emission = vec3(0.0);
	float y_m = v_uv.y * v_height;
	if (night_factor > 0.0 && v_height >= 3.0 && y_m >= 1.5 && abs(v_world_normal.y) < 0.5) {
		float floor_h = 2.8;
		float bay_w = 2.4;
		float top_margin = step(y_m, v_height - 0.5);
		vec2 cell_coord = vec2(v_uv.x / bay_w, (y_m - 1.5) / floor_h);
		vec2 cell_id = floor(cell_coord);
		vec2 cell_uv = fract(cell_coord);
		float wx = smoothstep(0.24, 0.28, cell_uv.x) * (1.0 - smoothstep(0.72, 0.76, cell_uv.x));
		float wy = smoothstep(0.20, 0.24, cell_uv.y) * (1.0 - smoothstep(0.66, 0.70, cell_uv.y));
		float window_mask = wx * wy * top_margin;
		if (window_mask > 0.0) {
			vec2 wall_dir = round(v_world_normal.xz * 4.0);
			vec2 key = cell_id + vec2(v_seed * 7.13 + wall_dir.x * 19.7, v_seed * 13.37 + wall_dir.y * 23.1);
			float h1 = fract(sin(dot(key, vec2(127.1, 311.7))) * 43758.5453);
			float h2 = fract(sin(dot(key, vec2(269.5, 183.3))) * 24634.6345);
			if (h1 < 0.35) {
				vec3 warm = mix(vec3(1.0, 0.72, 0.36), vec3(1.0, 0.86, 0.58), h2);
				float intensity = mix(1.4, 2.4, fract(h1 * 13.7));
				emission = warm * intensity * window_mask * night_factor;
			}
		}
	}
	EMISSION = emission;
}
