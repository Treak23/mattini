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
uniform float exposure : hint_range(0, 128) = 0.72;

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
		float sun_energy = max(0.0, 0.757 * zenith_angle) * LIGHT0_ENERGY;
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
		COLOR *= exposure;
	} else {
		COLOR = texture(night_sky, celestial_uv(EYEDIR)).xyz * stars_strength;
		COLOR += twilight_and_glow(EYEDIR);
		COLOR *= exposure;
	}
}
