shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, diffuse_burley, specular_schlick_ggx;

uniform float night_factor : hint_range(0.0, 1.0) = 0.0;
uniform float window_emission_energy : hint_range(0.0, 8.0) = 3.2;

varying vec2 v_wall_uv;
varying flat vec3 v_col;
varying flat float v_archetype;
varying flat float v_bldg_seed;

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

void vertex() {
	vec3 c = COLOR.rgb;
	if (!OUTPUT_IS_SRGB) {
		c = srgb_to_linear(c);
	}
	v_col = c;
	// Archetype byte packed into COLOR.a (0=chalet, 1=grand hotel, 2=mazot, 10=roof)
	v_archetype = COLOR.a * 255.0;
	v_wall_uv = UV;
	vec3 wp = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	v_bldg_seed = hash21(floor(wp.xz * 0.07) + vec2(0.37, 1.13));
}

void fragment() {
	vec3 face_n = cross(dFdx(VERTEX), dFdy(VERTEX));
	float n_len = length(face_n);
	if (n_len > 1e-6) {
		face_n /= n_len;
		if (dot(face_n, NORMAL) < 0.0) {
			face_n = -face_n;
		}
		NORMAL = face_n;
	}

	vec3 world_n = normalize((INV_VIEW_MATRIX * vec4(NORMAL, 0.0)).xyz);
	float u_m = v_wall_uv.x;
	float h_rel = v_wall_uv.y;
	int arch = int(round(v_archetype));

	// Roof sentinel: h_rel_m < 0.0 or archetype == 10 (Steinplatten silver-quartzite roof)
	if (h_rel < -0.05 || arch == 10) {
		float slab_u = floor(u_m * 1.4);
		float slab_v = floor((u_m + h_rel) * 0.9);
		float slab_var = hash21(vec2(slab_u, slab_v)) * 0.10 - 0.05;
		vec3 quartzite = mix(v_col, vec3(0.24, 0.26, 0.29), 0.55) + vec3(slab_var);
		if (world_n.y < 0.25) {
			// Gable fascia / soffit trim slightly darker
			quartzite *= 0.80;
		}
		ALBEDO = clamp(quartzite, vec3(0.02), vec3(1.0));
		ROUGHNESS = 0.72;
		SPECULAR = 0.36;
		METALLIC = 0.06;
		EMISSION = vec3(0.0);
	} else if (arch == 1) {
		// Bahnhofstrasse Grand Hotel: Belle Epoque cream stucco, stone plinth, warm windows
		float floor_h = 3.2;
		float story_idx = floor(h_rel / floor_h);
		float story_y = mod(h_rel, floor_h);
		float bay_w = 2.4;
		float bay_idx = floor(u_m / bay_w);
		float bay_x = mod(u_m, bay_w);

		vec3 stucco = mix(v_col, vec3(0.76, 0.71, 0.61), 0.55);
		vec3 plinth_stone = mix(v_col, vec3(0.46, 0.44, 0.41), 0.65);
		vec3 albedo = (h_rel < 3.2) ? plinth_stone : stucco;
		float rough = (h_rel < 3.2) ? 0.88 : 0.80;
		float spec = 0.25;
		vec3 emit = vec3(0.0);

		// Horizontal stone cornice band at each story
		if (story_y < 0.28 || story_y > floor_h - 0.18) {
			albedo *= 0.86;
		}

		bool is_wall = abs(world_n.y) < 0.55;
		bool in_win = is_wall
			&& u_m > 0.55
			&& bay_x > 0.55
			&& bay_x < bay_w - 0.55
			&& story_y > 0.75
			&& story_y < 2.55;

		if (in_win) {
			float win_h = hash21(vec2(bay_idx + v_bldg_seed * 19.0, story_idx + 7.0));
			float lit = step(0.18, win_h) * night_factor;
			if (story_idx < 0.5) {
				lit = max(lit, 0.85 * night_factor);
			}
			vec3 glass_day = vec3(0.05, 0.07, 0.11);
			vec3 tungsten = mix(vec3(1.0, 0.68, 0.28), vec3(1.0, 0.56, 0.20), win_h);
			albedo = mix(glass_day, tungsten * 0.9, lit);
			rough = mix(0.14, 0.35, lit);
			spec = mix(0.85, 0.30, lit);
			emit = tungsten * lit * window_emission_energy;
		}

		ALBEDO = clamp(albedo, vec3(0.01), vec3(1.0));
		ROUGHNESS = rough;
		SPECULAR = spec;
		METALLIC = 0.0;
		EMISSION = emit;
	} else {
		// Walliser Timber Chalet (arch == 0) or Dark Hinterdorf Mazot (arch == 2)
		bool is_mazot = (arch == 2);
		float floor_h = 2.8;
		float story_idx = floor(h_rel / floor_h);
		float story_y = mod(h_rel, floor_h);
		float bay_w = is_mazot ? 2.6 : 2.2;
		float bay_idx = floor(u_m / bay_w);
		float bay_x = mod(u_m, bay_w);

		vec3 stone_plinth = mix(v_col, vec3(0.45, 0.43, 0.40), 0.58);
		float stone_mortar = step(0.92, fract(u_m * 0.9 + floor(h_rel * 2.2) * 0.45))
			+ step(0.90, fract(h_rel * 2.2));
		stone_plinth *= 1.0 - clamp(stone_mortar, 0.0, 1.0) * 0.18;

		vec3 larch_base = is_mazot ? vec3(0.13, 0.08, 0.05) : vec3(0.26, 0.16, 0.09);
		vec3 timber = mix(v_col, larch_base, is_mazot ? 0.68 : 0.55);
		float plank_seam = sin(h_rel * 24.0) * 0.04;
		timber = clamp(timber + vec3(plank_seam, plank_seam * 0.7, plank_seam * 0.4), vec3(0.02), vec3(1.0));

		float plinth_top = is_mazot ? 2.2 : 2.8;
		vec3 albedo = (h_rel < plinth_top) ? stone_plinth : timber;
		float rough = (h_rel < plinth_top) ? 0.90 : 0.84;
		float spec = 0.20;
		vec3 emit = vec3(0.0);

		bool is_wall = abs(world_n.y) < 0.55;

		// Balcony bands every 2.8 m on upper chalet stories with summer geranium flowerboxes
		if (is_wall && !is_mazot && h_rel >= floor_h) {
			if (story_y < 0.54) {
				albedo = vec3(0.17, 0.10, 0.055);
				rough = 0.86;
				if (story_y > 0.16 && story_y < 0.44) {
					float box_u = fract(u_m * 0.75);
					float box_hash = hash21(vec2(floor(u_m * 0.75), story_idx + v_bldg_seed * 11.0));
					if (box_u > 0.18 && box_u < 0.82 && box_hash > 0.25) {
						float blossom = hash21(vec2(floor(u_m * 5.0), floor(h_rel * 7.0)));
						vec3 geranium = vec3(0.76, 0.07, 0.10);
						vec3 foliage = vec3(0.10, 0.26, 0.08);
						albedo = (blossom > 0.34) ? geranium : foliage;
						rough = 0.78;
					}
				}
			}
		}

		// Warm tungsten windows at night, reflective alpine glass by day
		bool in_win = is_wall
			&& u_m > 0.48
			&& bay_x > 0.55
			&& bay_x < bay_w - 0.55
			&& story_y > (is_mazot ? 0.95 : 0.82)
			&& story_y < (is_mazot ? 1.85 : 2.10)
			&& (!is_mazot || h_rel >= 1.2);

		if (in_win) {
			float win_h = hash21(vec2(bay_idx + v_bldg_seed * 23.0, story_idx + 3.0));
			float occupancy = is_mazot ? 0.75 : 0.30;
			float lit = step(occupancy, win_h) * night_factor;
			if (!is_mazot && story_idx < 0.5) {
				// Ground floor cafe/chalet warmth
				lit = max(lit, step(0.25, win_h) * night_factor);
			}
			vec3 glass_day = vec3(0.04, 0.06, 0.09);
			vec3 tungsten = mix(vec3(1.0, 0.66, 0.25), vec3(1.0, 0.54, 0.18), win_h);
			albedo = mix(glass_day, tungsten * 0.92, lit);
			rough = mix(0.15, 0.35, lit);
			spec = mix(0.84, 0.28, lit);
			emit = tungsten * lit * window_emission_energy;
		} else if (is_wall && !is_mazot && h_rel >= plinth_top && story_y > 0.80 && story_y < 2.12) {
			// Subtle pale larch shutter trim flanking windows
			if ((bay_x > 0.32 && bay_x <= 0.55) || (bay_x >= bay_w - 0.55 && bay_x < bay_w - 0.32)) {
				if (u_m > 0.35) {
					albedo = mix(albedo, vec3(0.56, 0.48, 0.38), 0.65);
				}
			}
		}

		ALBEDO = clamp(albedo, vec3(0.01), vec3(1.0));
		ROUGHNESS = rough;
		SPECULAR = spec;
		METALLIC = 0.0;
		EMISSION = emit;
	}
}
