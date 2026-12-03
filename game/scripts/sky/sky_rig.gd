class_name SkyRig
extends RefCounted
## The sky rig (brief v0.4.0-05; M4-05 decisions 1 to 5; m4-design §6; SPEC §13 rows 51, 52)
## sets the sun light, a moon light, the exposure and the physical sky
## (res://shaders/sky_physical.gdshader) of an Environment.
##
## The rig reads no world config and no clock: it is given a frame (the scene's local east,
## north and up as the columns of a Basis) and the directions, and measures every elevation
## against that frame's up, never the scene's y. The stars are brief v0.4.0-06's (M4-05 section S
## on the Hipparcos Catalogue, SPEC §13 row 51): [method star_image] draws the star table
## res://sky/stars.csv and [method apply] sets the celestial basis the sky shader samples it by.
## The table's positions are ICRS at epoch J1991.25, used as given: not precessed to the date, so
## the stars stand 0.13 to 0.35 degrees from their mean places of 2023-09-06 (measured by the pin
## author; one texel of the image is 0.088 degrees).
## The haze (brief v0.5.0-07) is set by [method create] on the same environment: a light aerial
## perspective, see [constant HAZE_DENSITY].

const SHADER_PATH := "res://shaders/sky_physical.gdshader"

## Clear alpine sky scattering parameters (FB-013; 1.0.0, SPEC §13 row 64): low alpine turbidity
## and deeper azure Rayleigh scattering, scaled in the daytime branch only via SKY_DAY_EXPOSURE so
## night sky, stars, and twilight keep their calibrated brightness.
const SKY_RAYLEIGH := 2.0
const SKY_RAYLEIGH_COLOUR := Color(0.18, 0.38, 0.72)
const SKY_MIE := 0.003
const SKY_MIE_COLOUR := Color(0.78, 0.84, 0.94)
const SKY_TURBIDITY := 2.2
const SKY_DAY_EXPOSURE := 2.8

## Below-horizon alpine stone/valley bounce (FB-013; 1.0.0, amending SPEC §13 row 52): replaces
## 0.4.0's 2.6x olive-yellow overdrive (2.946, 3.032, 1.999). With daytime upper-hemisphere sky
## radiance ~3x brighter and ground_color blended strictly below the horizon (-0.25..-0.02),
## neutral-cool bounce preserves shaded vertical wall ambient fill without tinting the valley
## horizon or aerial-perspective valley haze olive.
const GROUND_COLOUR := Color(0.45, 0.48, 0.52)

## The sun's colour at an elevation of 0 degrees and below (white from 10 degrees up).
const SUN_LOW := Color(1.0, 0.72, 0.50)
## The moon light's colour.
const MOON_COLOUR := Color(0.80, 0.85, 1.0)
## The twilight's colour at a sun elevation of 0 degrees and above, at -6 and at -12 and below
## (design's rulings of 2026-10-17).
const TWILIGHT_AT_0 := Vector3(1.00, 0.55, 0.30)
const TWILIGHT_AT_MINUS_6 := Vector3(0.35, 0.30, 0.55)
const TWILIGHT_AT_MINUS_12 := Vector3(0.05, 0.06, 0.12)
## The exposure by day (a sun elevation of 10 degrees and above) and at night (-12 and below).
const EXPOSURE_DAY := 0.70
const EXPOSURE_NIGHT := 4.0
## The moon light's energy at full phase and height.
const MOON_ENERGY := 0.03
## The haze's density, per metre (exponential fog; brief v0.5.0-07, lowered in v0.7.0-02):
## design data (~3.5 % fogged at 2 km, ~13.9 % at 8.3 km).
const HAZE_DENSITY := 1.8e-5
## Directional shadow cascade reach, split fractions, biases, and pancake size
## shared by sun and moon.
const SHADOW_MAX_DISTANCE_M := 30000.0
const SHADOW_SPLIT_1 := 0.015
const SHADOW_SPLIT_2 := 0.06
const SHADOW_SPLIT_3 := 0.25
const SHADOW_NORMAL_BIAS := 0.75
const SHADOW_BIAS := 0.04
const SHADOW_PANCAKE_SIZE := 20.0

## The star image's size: an equirectangular image in celestial coordinates.
const STAR_WIDTH := 4096
const STAR_HEIGHT := 2048

## The sky's material, a ShaderMaterial of res://shaders/sky_physical.gdshader.
var sky_material: ShaderMaterial
## The latitude in degrees, from [method create]; [method apply] builds the celestial basis from it.
var latitude_deg := 0.0
## The most recent night factor passed to RenderingServer global shader parameter "night_factor".
var night_factor := 0.0

var _sun: DirectionalLight3D
var _moon: DirectionalLight3D
var _environment: Environment
var _up := Vector3.UP
var _east := Vector3.RIGHT
var _north := Vector3.FORWARD


## Makes a rig for [param sun], [param moon] and [param environment]. [param frame]'s columns are
## the scene's local east, north and up. Sets what never changes: the sun's shadows on with 4-split
## blended cascades out to [constant SHADOW_MAX_DISTANCE_M] and [code]light_angular_distance[/code]
## 0 (sharp shadows: the sky draws the sun's disk from its own uniform); the moon's shadows on with
## the same 4-split blended cascades, its sky mode light only (so the sun stays the sky's LIGHT0)
## and its colour; the environment's background the sky, whose material is a ShaderMaterial of the
## physical sky (property [member sky_material]) with alpine scattering constants and
## [constant GROUND_COLOUR] as its below-horizon bounce,
## ambient light from the sky with contribution 0.25 and Filmic tonemapping, and the haze (brief
## v0.5.0-07, calibrated in v0.7.0-02): exponential fog of density [constant HAZE_DENSITY], aerial
## perspective 1.0 (its colour is the sky's radiance in that direction, so it follows the sun and
## goes dark at night), the sky itself not fogged (fog_sky_affect 0.0); every other fog property
## keeps Godot's default (no height fog, no sun scatter, no volumetric fog). Set once here;
## [method apply] touches no fog property. With [param stars], an ImageTexture of it is the
## material's night_sky.
static func create(
	sun: DirectionalLight3D,
	moon: DirectionalLight3D,
	environment: Environment,
	frame: Basis,
	latitude_deg: float,
	stars: Image = null
) -> SkyRig:
	var rig := SkyRig.new()
	rig._sun = sun
	rig._moon = moon
	rig._environment = environment
	rig._up = frame.z.normalized()
	rig._east = frame.x.normalized()
	rig._north = frame.y.normalized()
	rig.latitude_deg = latitude_deg

	_configure_shadows(sun)
	sun.light_angular_distance = 0.0
	_configure_shadows(moon)
	moon.sky_mode = DirectionalLight3D.SKY_MODE_LIGHT_ONLY
	moon.light_color = MOON_COLOUR

	var material := ShaderMaterial.new()
	material.shader = load(SHADER_PATH)
	material.set_shader_parameter("rayleigh", SKY_RAYLEIGH)
	material.set_shader_parameter("rayleigh_color", SKY_RAYLEIGH_COLOUR)
	material.set_shader_parameter("mie", SKY_MIE)
	material.set_shader_parameter("mie_color", SKY_MIE_COLOUR)
	material.set_shader_parameter("turbidity", SKY_TURBIDITY)
	material.set_shader_parameter("day_exposure", SKY_DAY_EXPOSURE)
	material.set_shader_parameter("ground_color", GROUND_COLOUR)
	if stars != null:
		material.set_shader_parameter("night_sky", ImageTexture.create_from_image(stars))
	rig.sky_material = material
	var sky := Sky.new()
	sky.sky_material = material
	environment.background_mode = Environment.BG_SKY
	environment.sky = sky
	environment.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	environment.ambient_light_sky_contribution = 0.25
	environment.tonemap_mode = Environment.TONE_MAPPER_FILMIC
	environment.ssr_enabled = true
	environment.ssr_max_steps = 48
	environment.ssr_fade_in = 0.15
	environment.ssr_fade_out = 2.0
	environment.ssr_depth_tolerance = 0.2
	environment.ssao_enabled = true
	environment.ssao_radius = 2.5
	environment.ssao_intensity = 1.2
	environment.ssao_power = 1.5
	environment.ssao_detail = 0.5
	environment.fog_enabled = true
	environment.fog_mode = Environment.FOG_MODE_EXPONENTIAL
	environment.fog_density = HAZE_DENSITY
	environment.fog_aerial_perspective = 1.0
	environment.fog_sky_affect = 0.0
	return rig


## Configures 4-split blended directional shadow cascades out to [constant SHADOW_MAX_DISTANCE_M].
static func _configure_shadows(light: DirectionalLight3D) -> void:
	light.shadow_enabled = true
	light.shadow_bias = SHADOW_BIAS
	light.shadow_normal_bias = SHADOW_NORMAL_BIAS
	light.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS
	light.directional_shadow_max_distance = SHADOW_MAX_DISTANCE_M
	light.directional_shadow_split_1 = SHADOW_SPLIT_1
	light.directional_shadow_split_2 = SHADOW_SPLIT_2
	light.directional_shadow_split_3 = SHADOW_SPLIT_3
	light.directional_shadow_blend_splits = true
	light.directional_shadow_pancake_size = SHADOW_PANCAKE_SIZE


## The star image (brief v0.4.0-06; M4-05 decision 8) of the table at [param path] (lines
## starting with "# " and the line "ra_deg,dec_deg,vmag" draw nothing; every other line is
## "ra_deg,dec_deg,vmag" as three numbers): 4096 x 2048, FORMAT_RGBE9995 (a first-magnitude star
## and a sixth-magnitude one fit one texel), no mipmaps, equirectangular in celestial
## coordinates: u = right ascension / 360, v = (90 - declination) / 180. A star adds
## 10^(-0.4 V) to red, green and blue (the stars are white) of the row
## min(floor((90 - dec) / 180 * 2048), 2047), at the columns c - h to c + h, wrapped, with
## c = floor(ra / 360 * 4096) mod 4096 and h = floor(0.5 / cos(dec)): the run keeps a star about
## one texel high wide at any declination, where one texel would be 0.001 degrees wide at
## Polaris and show nothing. A file that cannot be read, a line that is not three numbers, a
## right ascension not in [0, 360) degrees or a declination not strictly between -90 and 90 is an
## error (push_error, naming the file and the line) and null (brief v0.5.0-11). The declination
## guard is not optional: at exactly 90 the run is about 8e15 texels and the loop never returns,
## and beyond 90 the run is negative and the star vanished without a word; a right ascension
## out of range is refused by name, not silently wrapped to the equivalent column. NaN and the
## infinities fail both checks. The positions are not precessed: see the class comment.
static func star_image(path: String) -> Image:
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		push_error("SkyRig: %s: cannot be read (error %d)" % [path, FileAccess.get_open_error()])
		return null
	var light := {}
	var number := 0
	while not file.eof_reached():
		var line := file.get_line().strip_edges()
		number += 1
		if line.is_empty() or line.begins_with("# ") or line == "ra_deg,dec_deg,vmag":
			continue
		var fields := line.split(",")
		if (
			fields.size() != 3
			or not fields[0].is_valid_float()
			or not fields[1].is_valid_float()
			or not fields[2].is_valid_float()
		):
			push_error("SkyRig: %s line %d: not three numbers: %s" % [path, number, line])
			return null
		var ra := fields[0].to_float()
		var dec := fields[1].to_float()
		if not (ra >= 0.0 and ra < 360.0):
			push_error(
				(
					"SkyRig: %s line %d: right ascension %s is not in [0, 360) degrees: %s"
					% [path, number, fields[0], line]
				)
			)
			return null
		if not (dec > -90.0 and dec < 90.0):
			push_error(
				(
					"SkyRig: %s line %d: declination %s is not between -90 and 90 degrees: %s"
					% [path, number, fields[1], line]
				)
			)
			return null
		var flux := pow(10.0, -0.4 * fields[2].to_float())
		var col := int(floor(ra / 360.0 * STAR_WIDTH)) % STAR_WIDTH
		var row := mini(int(floor((90.0 - dec) / 180.0 * STAR_HEIGHT)), STAR_HEIGHT - 1)
		var cos_dec := cos(deg_to_rad(dec))
		if 0.5 / cos_dec >= float(STAR_WIDTH) * 0.5:
			for c in range(STAR_WIDTH):
				var key := row * STAR_WIDTH + c
				light[key] = light.get(key, 0.0) + flux
		else:
			var half := int(floor(0.5 / cos_dec))
			for c in range(col - half, col + half + 1):
				var key := row * STAR_WIDTH + posmod(c, STAR_WIDTH)
				light[key] = light.get(key, 0.0) + flux
	var image := Image.create(STAR_WIDTH, STAR_HEIGHT, false, Image.FORMAT_RGBE9995)
	for key: int in light:
		var value: float = light[key]
		image.set_pixel(key % STAR_WIDTH, key / STAR_WIDTH, Color(value, value, value))
	return image


## Sets the lights, the exposure and the sky for the unit vectors [param to_sun] and
## [param to_moon] (local, in the frame given to [method create]) and the moon's illuminated
## fraction [param moon_fraction]. Called every frame. Each elevation is measured against the
## frame's up. Sets the sky material's stars_strength, sun_direction (every frame, also while the
## sun light is hidden), twilight_colour and celestial_basis; it does not touch ground_color.
## [param sidereal_deg] is the local sidereal time in degrees.
##
## The celestial basis (brief v0.4.0-06; M4-05 decision 9) turns a scene direction into celestial
## coordinates (x towards RA 0 on the equator, y towards RA 90, z the north celestial pole). With
## the frame's east E, north N and up U, the latitude phi ([member latitude_deg]) and the local
## sidereal time theta: the pole P = N cos(phi) + U sin(phi), the equator's meridian point
## Q = U cos(phi) - N sin(phi), X = Q cos(theta) - E sin(theta), Y = Q sin(theta) + E cos(theta);
## the basis whose rows are X, Y, P. Measured in software Forward+ (brief v0.4.0-06 gate P2): the
## shader's mat3 uniform reaches it as GDScript multiplies it, neither mirrored nor transposed.
func apply(to_sun: Vector3, to_moon: Vector3, moon_fraction: float, sidereal_deg: float) -> void:
	var sun_dir := to_sun.normalized()
	var moon_dir := to_moon.normalized()
	var sun_el := _elevation(sun_dir)
	var moon_el := _elevation(moon_dir)

	_point(_sun, sun_dir)
	_sun.visible = sun_el >= -1.0
	_sun.light_energy = smoothstep(-1.0, 10.0, sun_el)
	_sun.light_color = SUN_LOW.lerp(Color.WHITE, clampf(sun_el / 10.0, 0.0, 1.0))

	_point(_moon, moon_dir)
	_moon.visible = moon_el >= 0.0
	_moon.light_energy = MOON_ENERGY * moon_fraction * smoothstep(0.0, 5.0, moon_el)

	_environment.tonemap_exposure = _exposure(sun_el)
	var night_t := clampf(-sun_el / 6.0, 0.0, 1.0)
	night_factor = night_t * night_t * (3.0 - 2.0 * night_t)
	RenderingServer.global_shader_parameter_set("night_factor", night_factor)
	sky_material.set_shader_parameter("stars_strength", 1.0 - smoothstep(-12.0, -6.0, sun_el))
	sky_material.set_shader_parameter("sun_direction", sun_dir)
	sky_material.set_shader_parameter("twilight_colour", _twilight(sun_el))
	sky_material.set_shader_parameter("celestial_basis", _celestial_basis(sidereal_deg))


## The basis of [method apply]'s comment for the local sidereal time [param sidereal_deg].
func _celestial_basis(sidereal_deg: float) -> Basis:
	var phi := deg_to_rad(latitude_deg)
	var theta := deg_to_rad(sidereal_deg)
	var pole := _north * cos(phi) + _up * sin(phi)
	var meridian := _up * cos(phi) - _north * sin(phi)
	var x_axis := meridian * cos(theta) - _east * sin(theta)
	var y_axis := meridian * sin(theta) + _east * cos(theta)
	return Basis(x_axis, y_axis, pole).transposed()


## The elevation in degrees of the unit vector [param direction] above the frame's horizon.
func _elevation(direction: Vector3) -> float:
	return rad_to_deg(asin(clampf(direction.dot(_up), -1.0, 1.0)))


## Turns [param light] to shine along its -z from [param direction] (as M3's sun).
func _point(light: DirectionalLight3D, direction: Vector3) -> void:
	# looking_at needs a target that is not parallel to its up: at the zenith, take another.
	var up := _up
	if absf(direction.dot(_up)) > 0.9999:
		up = _up.cross(Vector3.RIGHT) if absf(_up.x) < 0.9 else _up.cross(Vector3.FORWARD)
	var basis := Basis.looking_at(-direction, up)
	if light.is_inside_tree():
		light.global_basis = basis
	else:
		light.basis = basis


## The exposure at a sun elevation: 0.70 from 10 degrees up, 4.0 from -12 down, interpolated in
## log space between.
func _exposure(sun_el: float) -> float:
	var t := clampf((10.0 - sun_el) / 22.0, 0.0, 1.0)
	return exp(lerpf(log(EXPOSURE_DAY), log(EXPOSURE_NIGHT), t))


## The twilight's colour at a sun elevation, t(e) times colour(e) (design's rulings of
## 2026-10-17).
func _twilight(sun_el: float) -> Vector3:
	var t := smoothstep(-12.0, -4.0, sun_el) * (1.0 - smoothstep(0.0, 6.0, sun_el))
	var colour := TWILIGHT_AT_0
	if sun_el < -6.0:
		colour = TWILIGHT_AT_MINUS_12.lerp(
			TWILIGHT_AT_MINUS_6, clampf((sun_el + 12.0) / 6.0, 0.0, 1.0)
		)
	elif sun_el < 0.0:
		colour = TWILIGHT_AT_MINUS_6.lerp(TWILIGHT_AT_0, (sun_el + 6.0) / 6.0)
	return colour * t
