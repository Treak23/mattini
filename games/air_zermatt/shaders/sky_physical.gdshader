// Physical alpine sky shader for Air Zermatt v0.3.0.
// Adapted cleanly from game/shaders/sky_physical.gdshader (Godot 4.6 PhysicalSkyMaterial +
// Rayleigh/Mie scattering, celestial-basis Hipparcos starfield, twilight glow, solar disk).

shader_type sky;
render_mode use_debanding;

uniform float rayleigh : hint_range(0, 64) = 2.0;
uniform vec4 rayleigh_color : source_color = vec4(0.18, 0.38, 0.72, 1.0);
uniform float mie : hint_range(0, 1) = 0.003;
uniform float mie_eccentricity : hint_range(-1, 1) = 0.8;
uniform vec4 mie_color : source_color = vec4(0.78, 0.84, 0.94, 1.0);

uniform float turbidity : hint_range(0, 1000) = 2.2;
uniform float sun_disk_scale : hint_range(0, 360) = 1.0;
uniform vec4 ground_color : source_color = vec4(0.45, 0.48, 0.52, 1.0);
uniform float exposure : hint_range(0, 128) = 1.0;

uniform sampler2D night_sky : filter_linear, source_color, hint_default_black, repeat_enable;
uniform float stars_strength : hint_range(0, 1) = 0.0;
uniform mat3 celestial_basis = mat3(1.0);
uniform vec3 sun_direction = vec3(0.0, 1.0, 0.0);
uniform vec3 twilight_colour = vec3(0.0);
uniform float twilight_energy : hint_range(0, 16) = 0.38;
uniform vec3 skyglow = vec3(0.004, 0.005, 0.010);
uniform float sun_disk_deg : hint_range(0, 5) = 0.53;
uniform float day_exposure : hint_range(0, 16) = 2.6;

const vec3 UP = vec3(0.0, 1.0, 0.0);
const float rayleigh_zenith_size = 8.4e3;
const float mie_zenith_size = 1.25e3;

float hash21(vec2 p) {
	vec3 p3 = fract(vec3(p.xyx) * 0.1031);
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.x + p3.y) * p3.z);
}

float cloud_noise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	vec2 u = f * f * (3.0 - 2.0 * f);
	float a = hash21(i);
	float b = hash21(i + vec2(1.0, 0.0));
	float c = hash21(i + vec2(0.0, 1.0));
	float d = hash21(i + vec2(1.0, 1.0));
	return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

float cloud_fbm(vec2 p) {
	float v = 0.0;
	float a = 0.5;
	mat2 rot = mat2(vec2(0.86, -0.51), vec2(0.51, 0.86));
	for (int i = 0; i < 4; i++) {
		v += a * cloud_noise(p);
		p = rot * p * 2.07 + vec2(13.7, 7.3);
		a *= 0.5;
	}
	return v;
}

vec3 alpine_cirrus_and_lenticular(vec3 dir, vec3 sun_tint, float day_fade) {
	if (dir.y <= 0.015) {
		return vec3(0.0);
	}
	float horizon_mask = smoothstep(0.015, 0.16, dir.y) * smoothstep(0.96, 0.28, dir.y);
	// Project onto high-altitude cirrus plane (~9 km)
	vec2 sky_uv = dir.xz / max(dir.y + 0.08, 0.08);
	vec2 wind_uv = vec2(sky_uv.x * 0.42 + sky_uv.y * 0.16, sky_uv.y * 1.45 - sky_uv.x * 0.35);
	float warp = cloud_fbm(wind_uv * 1.2 + vec2(TIME * 0.002, 0.0));
	float streaks = cloud_fbm(wind_uv * vec2(2.6, 5.8) + vec2(warp * 1.15, -warp * 0.45));
	float cirrus = smoothstep(0.53, 0.84, streaks) * 0.42 * horizon_mask;

	// Subtle Matterhorn lenticular cap wisps toward WSW azimuth (-0.78, 0.26, 0.63)
	vec3 matterhorn_dir = normalize(vec3(-0.78, 0.25, 0.63));
	vec3 delta = dir - matterhorn_dir;
	float cap_dist = length(vec3(delta.x * 2.2, delta.y * 6.5, delta.z * 2.2));
	float cap_shape = exp(-cap_dist * cap_dist * 3.8);
	float cap_detail = cloud_fbm(sky_uv * vec2(4.2, 8.4) + vec2(3.1, 1.9));
	float lenticular = cap_shape * smoothstep(0.36, 0.72, cap_detail) * 0.55;

	float cloud_alpha = clamp(cirrus + lenticular, 0.0, 0.65);
	vec3 cloud_col = mix(vec3(0.86, 0.91, 0.98), sun_tint, 0.55) * (0.28 + 0.72 * day_fade);
	cloud_col += twilight_colour * (twilight_energy * 0.85);
	return cloud_col * cloud_alpha * (1.0 - stars_strength * 0.92);
}

float henyey_greenstein(float cos_theta, float g) {
	const float k = 0.0795774715459;
	return k * (1.0 - g * g) / (pow(1.0 + g * g - 2.0 * g * cos_theta, 1.5));
}

vec3 twilight_and_glow(vec3 dir) {
	vec2 eye_h = dir.xz;
	vec2 sun_h = sun_direction.xz;
	float facing = 0.0;
	if (length(eye_h) > 1e-5 && length(sun_h) > 1e-5) {
		facing = max(0.0, dot(normalize(eye_h), normalize(sun_h)));
	}
	float eye_elevation = degrees(asin(clamp(dir.y, -1.0, 1.0)));
	float shape = (0.3 + 0.7 * pow(facing, 3.0)) * exp(-max(0.0, eye_elevation) / 14.0);
	return twilight_colour * twilight_energy * shape + skyglow;
}

vec2 celestial_uv(vec3 dir) {
	vec3 c = celestial_basis * dir;
	return vec2(fract(atan(c.y, c.x) / TAU), acos(clamp(c.z, -1.0, 1.0)) / PI);
}

void sky() {
	if (LIGHT0_ENABLED) {
		float zenith_angle = clamp(dot(UP, normalize(LIGHT0_DIRECTION)), -1.0, 1.0);
		float sun_el_deg = degrees(asin(clamp(LIGHT0_DIRECTION.y, -1.0, 1.0)));
		float dawn_floor = 0.18 * smoothstep(-1.0, 0.0, sun_el_deg);
		float sun_energy = max(dawn_floor, 0.757 * zenith_angle * LIGHT0_ENERGY);
		float sun_fade = 1.0 - clamp(1.0 - exp(LIGHT0_DIRECTION.y), 0.0, 1.0);

		float rayleigh_coefficient = rayleigh - (1.0 * (1.0 - sun_fade));
		vec3 rayleigh_beta = rayleigh_coefficient * rayleigh_color.rgb * 0.0001;
		vec3 mie_beta = turbidity * mie * mie_color.rgb * 0.000434;

		float zenith = max(0.0, dot(UP, EYEDIR));
		float optical_mass = 1.0 / (zenith + 0.15 * pow(3.885 + 54.5 * zenith, -1.253));
		float rayleigh_scatter = rayleigh_zenith_size * optical_mass;
		float mie_scatter = mie_zenith_size * optical_mass;

		vec3 extinction = exp(-(rayleigh_beta * rayleigh_scatter + mie_beta * mie_scatter));
		float cos_theta = dot(EYEDIR, normalize(LIGHT0_DIRECTION));

		float rayleigh_phase = (3.0 / (16.0 * PI)) * (1.0 + pow(cos_theta * 0.5 + 0.5, 2.0));
		vec3 betaRTheta = rayleigh_beta * rayleigh_phase;

		float mie_phase = henyey_greenstein(cos_theta, mie_eccentricity);
		vec3 betaMTheta = mie_beta * mie_phase;

		vec3 Lin = pow(
			sun_energy * ((betaRTheta + betaMTheta) / (rayleigh_beta + mie_beta)) * (1.0 - extinction),
			vec3(1.5)
		);
		Lin *= mix(
			vec3(1.0),
			pow(sun_energy * ((betaRTheta + betaMTheta) / (rayleigh_beta + mie_beta)) * extinction, vec3(0.5)),
			clamp(pow(1.0 - zenith_angle, 5.0), 0.0, 1.0)
		);

		Lin *= mix(ground_color.rgb, vec3(1.0), smoothstep(-0.25, -0.02, dot(UP, EYEDIR)));

		float sun_ang_cos = cos(radians(sun_disk_deg) * sun_disk_scale);
		float sun_ang_cos2 = cos(radians(sun_disk_deg) * sun_disk_scale * 0.5);
		float sundisk = smoothstep(
			sun_ang_cos,
			sun_ang_cos2,
			dot(EYEDIR, normalize(sun_direction))
		);
		vec3 L0 = (sun_energy * extinction) * sundisk * LIGHT0_COLOR;
		L0 += texture(night_sky, celestial_uv(EYEDIR)).xyz * extinction * stars_strength;

		vec3 color = Lin + L0;
		COLOR = pow(color, vec3(1.0 / (1.2 + (1.2 * sun_fade)))) * day_exposure;
		COLOR += twilight_and_glow(EYEDIR);
		COLOR += alpine_cirrus_and_lenticular(EYEDIR, LIGHT0_COLOR, sun_fade);
		COLOR *= exposure;
	} else {
		COLOR = texture(night_sky, celestial_uv(EYEDIR)).xyz * stars_strength;
		COLOR += twilight_and_glow(EYEDIR);
		COLOR += alpine_cirrus_and_lenticular(EYEDIR, vec3(0.45, 0.48, 0.62), 0.15);
		COLOR *= exposure;
	}
}
