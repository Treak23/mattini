class_name SeasonController
extends Node
## Controls seasonal alpine snowline, shader uniforms, and wind gust scaling (M5).

signal season_changed(season_id: String, snowline_m: float, winter_amount: float)

const SEASON_SUMMER_AUTUMN := "summer_autumn"
const SEASON_EARLY_WINTER := "early_winter"
const SEASON_DEEP_WINTER := "deep_winter"
const MODE_AUTO_CAREER := "auto_career"

const PERMANENT_SNOWLINE_M := 2950.0

const PRESETS := {
	SEASON_SUMMER_AUTUMN: {
		"snowline_elevation_m": 2950.0,
		"winter_amount": 0.0,
		"wind_gust_mult": 1.0,
	},
	SEASON_EARLY_WINTER: {
		"snowline_elevation_m": 2200.0,
		"winter_amount": 0.55,
		"wind_gust_mult": 1.15,
	},
	SEASON_DEEP_WINTER: {
		"snowline_elevation_m": 1520.0,
		"winter_amount": 1.0,
		"wind_gust_mult": 1.30,
	},
}

var season_mode: String = SEASON_SUMMER_AUTUMN
var active_season_id: String = SEASON_SUMMER_AUTUMN
var snowline_elevation_m: float = 2950.0
var winter_amount: float = 0.0
var wind_gust_mult: float = 1.0
var career_day_index: int = 1


## Resolves the active seasonal preset ID for a given 1-based career day index.
static func resolve_season_for_career_day(day_index: int) -> String:
	if day_index <= 2:
		return SEASON_SUMMER_AUTUMN
	if day_index <= 4:
		return SEASON_EARLY_WINTER
	return SEASON_DEEP_WINTER


## Returns a duplicate of the preset dictionary for [param season_id].
static func get_preset(season_id: String) -> Dictionary:
	if PRESETS.has(season_id):
		return (PRESETS[season_id] as Dictionary).duplicate(true)
	return (PRESETS[SEASON_SUMMER_AUTUMN] as Dictionary).duplicate(true)


## Returns all selectable season mode IDs including `"auto_career"`.
static func get_available_modes() -> PackedStringArray:
	return PackedStringArray([
		SEASON_SUMMER_AUTUMN,
		SEASON_EARLY_WINTER,
		SEASON_DEEP_WINTER,
		MODE_AUTO_CAREER,
	])


## Sets the active season preset or `"auto_career"` mode and emits `season_changed`.
func set_season(mode_or_id: String, day_index: int = -1) -> String:
	if day_index >= 1:
		career_day_index = day_index

	if mode_or_id == MODE_AUTO_CAREER:
		season_mode = MODE_AUTO_CAREER
		active_season_id = resolve_season_for_career_day(career_day_index)
	elif PRESETS.has(mode_or_id):
		season_mode = mode_or_id
		active_season_id = mode_or_id
	else:
		season_mode = SEASON_SUMMER_AUTUMN
		active_season_id = SEASON_SUMMER_AUTUMN

	var preset: Dictionary = PRESETS[active_season_id]
	snowline_elevation_m = float(preset["snowline_elevation_m"])
	winter_amount = float(preset["winter_amount"])
	wind_gust_mult = float(preset["wind_gust_mult"])

	season_changed.emit(active_season_id, snowline_elevation_m, winter_amount)
	return active_season_id


## Updates the career day index and refreshes `"auto_career"` if active.
func set_career_day(day_index: int) -> String:
	career_day_index = maxi(day_index, 1)
	if season_mode == MODE_AUTO_CAREER:
		return set_season(MODE_AUTO_CAREER, career_day_index)
	return active_season_id


## Pushes active snowline and winter uniforms onto both world loaders if valid.
func apply_to_world(
	stylized_loader: StylizedWorldLoader = null,
	proving_ground: ProvingGroundBuilder = null
) -> void:
	if stylized_loader != null and is_instance_valid(stylized_loader):
		stylized_loader.set_season_snowline(snowline_elevation_m, winter_amount)
	if proving_ground != null and is_instance_valid(proving_ground):
		proving_ground.set_season_snowline(snowline_elevation_m, winter_amount)


## Returns true if ground at [param world_pos] is snow-covered under active season settings.
func is_snow_surface_at(world_pos: Vector3) -> bool:
	if winter_amount > 0.001:
		return world_pos.y >= snowline_elevation_m
	return world_pos.y >= PERMANENT_SNOWLINE_M
