class_name DayNightController
extends Node3D
## Dynamic alpine day/night cycle, physical sky, starfield, and RTX quality manager.

signal time_changed(hours: float, night_factor: float)
signal graphics_quality_changed(quality_name: String)

const SKY_SHADER_PATH := "res://shaders/sky_physical.gdshader"
const ZERMATT_LATITUDE_DEG := 46.0207
const SOLAR_DECLINATION_DEG := 11.5
const SOLAR_NOON_HOURS := 13.0

const DEFAULT_TIME_HOURS := 9.5
const DEFAULT_TIME_SCALE := 60.0
const TIME_SCALES := [1.0, 60.0, 240.0]

const QUALITY_ULTRA_RTX := "Ultra RTX"
const QUALITY_HIGH := "High"
const QUALITY_PERFORMANCE := "Performance"

const PRESETS := {
	"dawn": 6.25,
	"morning": 9.5,
	"noon": 13.0,
	"alpenglow": 19.75,
	"night": 23.0,
}

const SUN_LOW_COLOR := Color(1.0, 0.58, 0.34)
const SUN_DAY_COLOR := Color(1.0, 0.97, 0.92)
const MOON_COLOR := Color(0.78, 0.85, 1.0)
const MOON_ENERGY := 0.065

const TWILIGHT_AT_0 := Vector3(1.00, 0.48, 0.26)
const TWILIGHT_AT_MINUS_6 := Vector3(0.38, 0.28, 0.54)
const TWILIGHT_AT_MINUS_12 := Vector3(0.05, 0.06, 0.12)

const EXPOSURE_DAY := 0.72
const EXPOSURE_NIGHT := 3.6
const STAR_TEX_WIDTH := 2048
const STAR_TEX_HEIGHT := 1024

const SHADOW_MAX_DISTANCE_M := 16000.0
const SHADOW_SPLIT_1 := 0.03
const SHADOW_SPLIT_2 := 0.12
const SHADOW_SPLIT_3 := 0.35

const AMBIENT_SKY_CONTRIBUTION := 0.86
const AMBIENT_LIGHT_COLOR := Color(0.22, 0.28, 0.38)
const AMBIENT_LIGHT_ENERGY := 1.05
const VALLEY_MIST_HEIGHT_M := 1850.0
const PEAK_BOUNCE_SOURCE_DIR := Vector3(-0.62, 0.42, 0.66)

@export_range(0.0, 24.0, 0.05) var time_of_day_hours: float = DEFAULT_TIME_HOURS
@export var time_passing: bool = true
@export var time_scale: float = DEFAULT_TIME_SCALE
@export var graphics_quality: String = QUALITY_HIGH

var night_factor: float = 0.0
var sun_elevation_deg: float = 34.0
var sidereal_deg: float = 210.0

var world_environment: WorldEnvironment = null
var environment: Environment = null
var sun_light: DirectionalLight3D = null
var moon_light: DirectionalLight3D = null
var peak_bounce_light: DirectionalLight3D = null
var sky_material: ShaderMaterial = null
var star_texture: ImageTexture = null

var _registered_materials: Array[ShaderMaterial] = []
var _initialized: bool = false
var _last_sky_sun_elevation_deg: float = NAN
var _winter_amount: float = 0.0
var _needs_sky_bake: bool = true


func _ready() -> void:
	ensure_initialized()
	set_process(true)
	set_process_unhandled_input(true)
	_apply_cycle(true)
	_bake_sky_once()


func _process(delta: float) -> void:
	if not _initialized:
		ensure_initialized()
	if time_passing and time_scale > 0.0 and delta > 0.0:
		var delta_hours := (delta * time_scale) / 3600.0
		time_of_day_hours = fposmod(time_of_day_hours + delta_hours, 24.0)
		_apply_cycle(false)


func _unhandled_input(event: InputEvent) -> void:
	if _matches_action_or_key(event, "time_earlier", KEY_COMMA):
		set_time_of_day_hours(time_of_day_hours - 0.5)
	elif _matches_action_or_key(event, "time_later", KEY_PERIOD):
		set_time_of_day_hours(time_of_day_hours + 0.5)
	elif _matches_action_or_key(event, "time_speed", KEY_T):
		cycle_time_scale()


## Initializes or adopts environment, physical sky, starfield, and Sun/Moon lights.
func setup(
	target_env: Environment = null,
	target_world_env: WorldEnvironment = null,
	target_sun: DirectionalLight3D = null,
	target_moon: DirectionalLight3D = null,
) -> void:
	if target_world_env != null:
		world_environment = target_world_env
	if target_env != null:
		environment = target_env
	if target_sun != null:
		sun_light = target_sun
	if target_moon != null:
		moon_light = target_moon
	ensure_initialized()
	_apply_cycle(true)
	_bake_sky_once()


## Ensures WorldEnvironment, physical sky material, starfield, Sun, Moon, and PeakBounceLight exist.
func ensure_initialized() -> void:
	if world_environment == null or not is_instance_valid(world_environment):
		world_environment = get_node_or_null("AlpineEnvironment") as WorldEnvironment
		if world_environment == null:
			world_environment = WorldEnvironment.new()
			world_environment.name = "AlpineEnvironment"
			add_child(world_environment)

	if environment == null:
		environment = world_environment.environment
	if environment == null:
		environment = create_ultra_rtx_environment()
	world_environment.environment = environment

	if sky_material == null:
		sky_material = _build_sky_material()
	var sky := environment.sky
	if sky == null:
		sky = Sky.new()
	sky.process_mode = Sky.PROCESS_MODE_REALTIME
	sky.sky_material = sky_material
	environment.sky = sky
	environment.background_mode = Environment.BG_SKY
	environment.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	environment.ambient_light_sky_contribution = AMBIENT_SKY_CONTRIBUTION
	environment.ambient_light_color = AMBIENT_LIGHT_COLOR
	environment.ambient_light_energy = AMBIENT_LIGHT_ENERGY
	_needs_sky_bake = true

	if sun_light == null or not is_instance_valid(sun_light):
		sun_light = get_node_or_null("AlpineSun") as DirectionalLight3D
		if sun_light == null:
			sun_light = DirectionalLight3D.new()
			sun_light.name = "AlpineSun"
			add_child(sun_light)
	_configure_directional_light(sun_light, false)

	if moon_light == null or not is_instance_valid(moon_light):
		moon_light = get_node_or_null("AlpineMoon") as DirectionalLight3D
		if moon_light == null:
			moon_light = DirectionalLight3D.new()
			moon_light.name = "AlpineMoon"
			add_child(moon_light)
	_configure_directional_light(moon_light, true)

	if peak_bounce_light == null or not is_instance_valid(peak_bounce_light):
		peak_bounce_light = get_node_or_null("PeakBounceLight") as DirectionalLight3D
		if peak_bounce_light == null:
			peak_bounce_light = DirectionalLight3D.new()
			peak_bounce_light.name = "PeakBounceLight"
			add_child(peak_bounce_light)
	peak_bounce_light.shadow_enabled = false
	peak_bounce_light.sky_mode = DirectionalLight3D.SKY_MODE_LIGHT_ONLY
	_point_light(peak_bounce_light, PEAK_BOUNCE_SOURCE_DIR.normalized())

	_initialized = true
	apply_graphics_quality(environment, graphics_quality, sun_light, moon_light)


func _bake_sky_once() -> void:
	if environment == null or environment.sky == null:
		return
	if is_inside_tree() and _needs_sky_bake:
		environment.sky.process_mode = Sky.PROCESS_MODE_REALTIME
		if DisplayServer.get_name() != "headless":
			RenderingServer.force_draw(false)
		_needs_sky_bake = false
	environment.sky.process_mode = Sky.PROCESS_MODE_INCREMENTAL


## Registers a ShaderMaterial to receive `night_factor` updates each cycle step.
func register_night_material(mat: ShaderMaterial) -> void:
	if mat == null:
		return
	if not _registered_materials.has(mat):
		_registered_materials.append(mat)
	mat.set_shader_parameter("night_factor", night_factor)


## Unregisters a previously registered ShaderMaterial.
func unregister_night_material(mat: ShaderMaterial) -> void:
	_registered_materials.erase(mat)


## Sets the current simulation clock in hours [0, 24) and updates lights/sky immediately.
func set_time_of_day_hours(hours: float) -> void:
	time_of_day_hours = fposmod(hours, 24.0)
	if not _initialized:
		ensure_initialized()
	_apply_cycle(true)


## Jumps to a named time preset (`dawn`, `morning`, `noon`, `alpenglow`, `night`).
func set_preset(preset_name: String) -> bool:
	var key := preset_name.strip_edges().to_lower()
	if not PRESETS.has(key):
		return false
	set_time_of_day_hours(float(PRESETS[key]))
	return true


## Enables or pauses continuous time-of-day progression.
func set_time_passing(enabled: bool) -> void:
	time_passing = enabled


## Pauses or resumes continuous time-of-day progression.
func set_time_paused(paused: bool) -> void:
	var target_passing := not paused
	if time_passing == target_passing:
		return
	set_time_passing(target_passing)


## Sets the winter snowline intensity (`0.0..1.0`) for PeakBounceLight scaling.
func set_winter_amount(amount: float) -> void:
	_winter_amount = clampf(amount, 0.0, 1.0)
	if _initialized:
		_apply_cycle(false)


## Returns the current winter snowline intensity (`0.0..1.0`).
func get_winter_amount() -> float:
	return _winter_amount


## Sets the simulation time scale multiplier (e.g. `1.0`, `60.0`, `240.0`).
func set_time_scale(scale: float) -> void:
	time_scale = maxf(scale, 0.0)


## Cycles time scale across `1x -> 60x -> 240x -> 1x`.
func cycle_time_scale() -> float:
	var next_scale := float(TIME_SCALES[0])
	for i in TIME_SCALES.size():
		if absf(time_scale - float(TIME_SCALES[i])) < 0.5:
			next_scale = float(TIME_SCALES[(i + 1) % TIME_SCALES.size()])
			break
	set_time_scale(next_scale)
	return time_scale


## Applies `"Ultra RTX"`, `"High"`, or `"Performance"` to the active environment & lights.
func set_graphics_quality(quality: String) -> void:
	if not _initialized:
		ensure_initialized()
	graphics_quality = apply_graphics_quality(environment, quality, sun_light, moon_light)
	graphics_quality_changed.emit(graphics_quality)


## Returns the normalized active graphics quality name.
func get_graphics_quality() -> String:
	return graphics_quality


## Returns a snapshot dictionary of the current day/night and quality state.
func get_state() -> Dictionary:
	return {
		"time_of_day_hours": time_of_day_hours,
		"time_passing": time_passing,
		"time_scale": time_scale,
		"night_factor": night_factor,
		"sun_elevation_deg": sun_elevation_deg,
		"graphics_quality": graphics_quality,
		"winter_amount": _winter_amount,
	}


## Creates an Environment configured with the full Ultra RTX rendering stack.
static func create_ultra_rtx_environment() -> Environment:
	var env := Environment.new()
	env.background_mode = Environment.BG_SKY
	env.ambient_light_source = Environment.AMBIENT_SOURCE_SKY
	env.ambient_light_sky_contribution = AMBIENT_SKY_CONTRIBUTION
	env.ambient_light_color = AMBIENT_LIGHT_COLOR
	env.ambient_light_energy = AMBIENT_LIGHT_ENERGY
	env.tonemap_mode = Environment.TONE_MAPPER_AGX
	env.tonemap_exposure = EXPOSURE_DAY
	env.tonemap_white = 6.0

	env.fog_enabled = true
	env.fog_mode = Environment.FOG_MODE_EXPONENTIAL
	env.fog_density = 0.000018
	env.fog_light_color = Color(0.72, 0.83, 0.94)
	env.fog_sun_scatter = 0.10
	env.fog_aerial_perspective = 0.45
	env.fog_sky_affect = 0.0
	env.fog_height = VALLEY_MIST_HEIGHT_M
	env.fog_height_density = 0.00028

	apply_graphics_quality(env, QUALITY_ULTRA_RTX)
	return env


## Applies `Ultra RTX`, `High`, or `Performance` safely on both Forward+ and gl_compatibility.
static func apply_graphics_quality(
	env: Environment,
	quality: String,
	sun: DirectionalLight3D = null,
	moon: DirectionalLight3D = null,
) -> String:
	var normalized := _normalize_quality(quality)
	if env == null:
		return normalized

	var is_compat := RenderingServer.get_current_rendering_method() == "gl_compatibility"
	var use_ultra := (normalized == QUALITY_ULTRA_RTX) and not is_compat
	var use_high := (normalized == QUALITY_HIGH) and not is_compat

	env.tonemap_mode = Environment.TONE_MAPPER_AGX
	env.tonemap_white = 6.0

	if is_compat:
		env.sdfgi_enabled = false
		env.ssao_enabled = false
		env.ssil_enabled = false
		env.ssr_enabled = false
		env.volumetric_fog_enabled = false
		env.glow_enabled = false
	elif use_ultra:
		env.sdfgi_enabled = false

		env.ssao_enabled = true
		env.ssao_radius = 2.5
		env.ssao_intensity = 1.4

		env.ssil_enabled = true
		env.ssil_radius = 5.0
		env.ssil_intensity = 0.85

		env.ssr_enabled = true
		env.ssr_max_steps = 48
		env.ssr_fade_in = 0.15
		env.ssr_fade_out = 2.0
		env.ssr_depth_tolerance = 0.2

		env.volumetric_fog_enabled = true
		env.volumetric_fog_density = 0.00008
		env.volumetric_fog_albedo = Color(0.84, 0.90, 0.96)
		env.volumetric_fog_gi_inject = 0.55
		env.volumetric_fog_anisotropy = 0.35
		env.volumetric_fog_length = 2800.0
		env.volumetric_fog_sky_affect = 0.08

		env.glow_enabled = true
		env.glow_intensity = 0.35
		env.glow_strength = 0.85
		env.glow_bloom = 0.14
		env.glow_hdr_threshold = 1.1
	elif use_high:
		env.sdfgi_enabled = false
		env.ssao_enabled = true
		env.ssao_radius = 2.5
		env.ssao_intensity = 1.3
		env.ssil_enabled = false
		env.ssr_enabled = true
		env.ssr_max_steps = 32
		env.volumetric_fog_enabled = false
		env.glow_enabled = true
		env.glow_intensity = 0.30
		env.glow_bloom = 0.12
		env.glow_hdr_threshold = 1.1
	else:
		env.sdfgi_enabled = false
		env.ssao_enabled = false
		env.ssil_enabled = false
		env.ssr_enabled = false
		env.volumetric_fog_enabled = false
		env.glow_enabled = false

	var shadow_size := 2048
	var shadow_mode := DirectionalLight3D.SHADOW_PARALLEL_2_SPLITS
	if normalized == QUALITY_ULTRA_RTX:
		shadow_size = 8192
		shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS
	elif normalized == QUALITY_HIGH:
		shadow_size = 4096
		shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS

	if DisplayServer.get_name() != "headless":
		RenderingServer.directional_shadow_atlas_set_size(shadow_size, true)

	for light in [sun, moon]:
		if light != null and is_instance_valid(light):
			light.directional_shadow_mode = shadow_mode
			light.shadow_enabled = true

	return normalized


## Generates a deterministic crisp alpine starfield image (`FORMAT_RGBE9995`).
static func build_alpine_star_image(
	width: int = STAR_TEX_WIDTH, height: int = STAR_TEX_HEIGHT
) -> Image:
	var img := Image.create(width, height, false, Image.FORMAT_RGBE9995)
	var rng := RandomNumberGenerator.new()
	rng.seed = 460207

	var star_count := 2600
	for i in star_count:
		var ra_deg := rng.randf_range(0.0, 359.999)
		var u_sin := rng.randf_range(-0.999, 0.999)
		var dec_deg := rad_to_deg(asin(u_sin))
		var vmag := 0.2 + pow(rng.randf(), 1.8) * 5.6
		if i < 36:
			vmag = rng.randf_range(-0.4, 1.3)
		var flux := pow(10.0, -0.4 * vmag) * 1.4

		var temp := rng.randf()
		var tint := Color(1.0, 1.0, 1.0)
		if temp < 0.25:
			tint = Color(0.78, 0.88, 1.0)
		elif temp > 0.78:
			tint = Color(1.0, 0.88, 0.72)

		var col := int(floor(ra_deg / 360.0 * float(width))) % width
		var row := clampi(int(floor((90.0 - dec_deg) / 180.0 * float(height))), 0, height - 1)
		var c := Color(flux * tint.r, flux * tint.g, flux * tint.b)
		img.set_pixel(col, row, c)
		if vmag < 1.2:
			var halo := Color(c.r * 0.32, c.g * 0.32, c.b * 0.32)
			for dc in [-1, 1]:
				img.set_pixel(posmod(col + dc, width), row, halo)
			if row > 0:
				img.set_pixel(col, row - 1, halo)
			if row + 1 < height:
				img.set_pixel(col, row + 1, halo)

	return img


func _build_sky_material() -> ShaderMaterial:
	var mat := ShaderMaterial.new()
	var shader := ResourceLoader.load(SKY_SHADER_PATH) as Shader
	mat.shader = shader
	mat.set_shader_parameter("rayleigh", 2.0)
	mat.set_shader_parameter("rayleigh_color", Color(0.18, 0.38, 0.72))
	mat.set_shader_parameter("mie", 0.003)
	mat.set_shader_parameter("mie_color", Color(0.78, 0.84, 0.94))
	mat.set_shader_parameter("turbidity", 2.2)
	mat.set_shader_parameter("day_exposure", 2.6)
	mat.set_shader_parameter("exposure", 1.0)
	mat.set_shader_parameter("ground_color", Color(0.45, 0.48, 0.52))
	if star_texture == null:
		var img := build_alpine_star_image()
		star_texture = ImageTexture.create_from_image(img)
	mat.set_shader_parameter("night_sky", star_texture)
	return mat


func _configure_directional_light(light: DirectionalLight3D, is_moon: bool) -> void:
	light.shadow_enabled = true
	light.shadow_bias = 0.04
	light.shadow_normal_bias = 0.75
	light.directional_shadow_mode = DirectionalLight3D.SHADOW_PARALLEL_4_SPLITS
	light.directional_shadow_max_distance = SHADOW_MAX_DISTANCE_M
	light.directional_shadow_split_1 = SHADOW_SPLIT_1
	light.directional_shadow_split_2 = SHADOW_SPLIT_2
	light.directional_shadow_split_3 = SHADOW_SPLIT_3
	light.directional_shadow_blend_splits = true
	light.directional_shadow_pancake_size = 20.0
	if is_moon:
		light.sky_mode = DirectionalLight3D.SKY_MODE_LIGHT_ONLY
		light.light_color = MOON_COLOR
		light.light_angular_distance = 0.5
	else:
		light.sky_mode = DirectionalLight3D.SKY_MODE_LIGHT_AND_SKY
		light.light_angular_distance = 0.0


func _apply_cycle(force_sky_update: bool = false) -> void:
	if not _initialized:
		return

	var sun_dir := _solar_direction(time_of_day_hours, SOLAR_DECLINATION_DEG)
	var moon_hours := fposmod(time_of_day_hours + 10.5, 24.0)
	var moon_dir := _solar_direction(moon_hours, -8.0)

	sun_elevation_deg = rad_to_deg(asin(clampf(sun_dir.y, -1.0, 1.0)))
	var moon_el := rad_to_deg(asin(clampf(moon_dir.y, -1.0, 1.0)))

	_point_light(sun_light, sun_dir)
	sun_light.visible = sun_elevation_deg >= -1.0
	var sun_t := _smoothstep(-1.0, 12.0, sun_elevation_deg)
	sun_light.light_energy = sun_t * 1.38
	sun_light.light_color = SUN_LOW_COLOR.lerp(
		SUN_DAY_COLOR, clampf(sun_elevation_deg / 14.0, 0.0, 1.0)
	)

	_point_light(moon_light, moon_dir)
	moon_light.visible = moon_el >= 0.0
	moon_light.light_energy = MOON_ENERGY * 0.85 * _smoothstep(0.0, 6.0, moon_el)

	if peak_bounce_light != null and is_instance_valid(peak_bounce_light):
		_point_light(peak_bounce_light, PEAK_BOUNCE_SOURCE_DIR.normalized())
		var peaks_lit := _smoothstep(-3.5, 16.0, sun_elevation_deg)
		var in_ridge_shadow := 1.0 - _smoothstep(18.0, 25.0, sun_elevation_deg)
		var winter_boost := lerpf(1.0, 1.38, _winter_amount)
		var bounce_energy := peaks_lit * (0.28 + 0.55 * in_ridge_shadow) * winter_boost
		peak_bounce_light.light_energy = bounce_energy
		peak_bounce_light.visible = bounce_energy > 0.001
		var rose_col := Color(1.0, 0.68, 0.62)
		var mid_col := Color(0.95, 0.89, 0.90)
		var sky_white_col := Color(0.86, 0.92, 1.0)
		var early_t := _smoothstep(-2.0, 6.0, sun_elevation_deg)
		var late_t := _smoothstep(6.0, 22.0, sun_elevation_deg)
		peak_bounce_light.light_color = rose_col.lerp(mid_col, early_t).lerp(
			sky_white_col, late_t
		)

	var night_t := clampf((4.0 - sun_elevation_deg) / 8.0, 0.0, 1.0)
	night_factor = night_t * night_t * (3.0 - 2.0 * night_t)

	var exp_t := clampf((10.0 - sun_elevation_deg) / 22.0, 0.0, 1.0)
	environment.tonemap_exposure = exp(lerpf(log(EXPOSURE_DAY), log(EXPOSURE_NIGHT), exp_t))
	environment.fog_light_color = Color(0.72, 0.83, 0.94).lerp(
		Color(0.06, 0.09, 0.17), night_factor
	)
	var mist_t := _smoothstep(-2.0, 8.0, sun_elevation_deg) * (
		1.0 - _smoothstep(22.0, 38.0, sun_elevation_deg)
	)
	environment.fog_height = VALLEY_MIST_HEIGHT_M
	environment.fog_height_density = lerpf(0.00018, 0.00042, mist_t) * (1.0 - night_factor * 0.4)
	environment.volumetric_fog_albedo = Color(0.84, 0.90, 0.96).lerp(
		Color(0.14, 0.19, 0.30), night_factor
	)

	var stars_strength := 1.0 - _smoothstep(-12.0, -4.0, sun_elevation_deg)
	sidereal_deg = fposmod(210.0 + time_of_day_hours * 15.04107, 360.0)
	var sky_needs_update := (
		force_sky_update
		or not is_finite(_last_sky_sun_elevation_deg)
		or absf(sun_elevation_deg - _last_sky_sun_elevation_deg) >= 0.03
	)
	if sky_needs_update:
		sky_material.set_shader_parameter("stars_strength", stars_strength)
		sky_material.set_shader_parameter("sun_direction", sun_dir)
		sky_material.set_shader_parameter("twilight_colour", _twilight_color(sun_elevation_deg))
		sky_material.set_shader_parameter("celestial_basis", _celestial_basis(sidereal_deg))
		_last_sky_sun_elevation_deg = sun_elevation_deg

	for i in range(_registered_materials.size() - 1, -1, -1):
		var mat := _registered_materials[i]
		if mat == null or not is_instance_valid(mat):
			_registered_materials.remove_at(i)
		else:
			mat.set_shader_parameter("night_factor", night_factor)

	time_changed.emit(time_of_day_hours, night_factor)


static func _solar_direction(hours: float, decl_deg: float) -> Vector3:
	var lat := deg_to_rad(ZERMATT_LATITUDE_DEG)
	var dec := deg_to_rad(decl_deg)
	var hour_angle := deg_to_rad((hours - SOLAR_NOON_HOURS) * 15.0)

	var east := -cos(dec) * sin(hour_angle)
	var north := cos(lat) * sin(dec) - sin(lat) * cos(dec) * cos(hour_angle)
	var up := sin(lat) * sin(dec) + cos(lat) * cos(dec) * cos(hour_angle)
	return Vector3(east, up, -north).normalized()


func _celestial_basis(lst_deg: float) -> Basis:
	var phi := deg_to_rad(ZERMATT_LATITUDE_DEG)
	var theta := deg_to_rad(lst_deg)
	var up := Vector3.UP
	var east := Vector3.RIGHT
	var north := Vector3.FORWARD
	var pole := north * cos(phi) + up * sin(phi)
	var meridian := up * cos(phi) - north * sin(phi)
	var x_axis := meridian * cos(theta) - east * sin(theta)
	var y_axis := meridian * sin(theta) + east * cos(theta)
	return Basis(x_axis, y_axis, pole).transposed()


static func _point_light(light: DirectionalLight3D, direction: Vector3) -> void:
	var up := Vector3.UP
	if absf(direction.dot(up)) > 0.9999:
		up = Vector3.RIGHT
	var b := Basis.looking_at(-direction, up)
	if light.is_inside_tree():
		light.global_basis = b
	else:
		light.basis = b


static func _twilight_color(sun_el: float) -> Vector3:
	var t := _smoothstep(-12.0, -4.0, sun_el) * (1.0 - _smoothstep(0.0, 7.0, sun_el))
	var col := TWILIGHT_AT_0
	if sun_el < -6.0:
		col = TWILIGHT_AT_MINUS_12.lerp(
			TWILIGHT_AT_MINUS_6, clampf((sun_el + 12.0) / 6.0, 0.0, 1.0)
		)
	elif sun_el < 0.0:
		col = TWILIGHT_AT_MINUS_6.lerp(TWILIGHT_AT_0, (sun_el + 6.0) / 6.0)
	return col * t


static func _smoothstep(e0: float, e1: float, x: float) -> float:
	var t := clampf((x - e0) / (e1 - e0), 0.0, 1.0)
	return t * t * (3.0 - 2.0 * t)


static func _normalize_quality(quality: String) -> String:
	var q := quality.strip_edges().to_lower()
	if q in ["performance", "perf", "low"]:
		return QUALITY_PERFORMANCE
	if q in ["ultra rtx", "ultra", "rtx"]:
		return QUALITY_ULTRA_RTX
	return QUALITY_HIGH


static func _matches_action_or_key(event: InputEvent, action: String, keycode: Key) -> bool:
	if InputMap.has_action(action) and event.is_action_pressed(action) and not event.is_echo():
		return true
	if event is InputEventKey:
		var kev := event as InputEventKey
		return kev.pressed and not kev.echo and (
			kev.keycode == keycode or kev.physical_keycode == keycode
		)
	return false
