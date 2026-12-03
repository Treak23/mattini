class_name BrandCatalog
extends Resource
## Centralized branding and livery definitions (SPEC §10).
##
## Isolates company names, aircraft display names, registrations, and livery
## colors in res://data/brand_catalog.tres so scripts and shaders never
## hardcode trademarked strings or colors.

const DEFAULT_PATH := "res://data/brand_catalog.tres"

@export var company_name: String = ""
@export var home_base_name: String = ""
@export var default_registration: String = ""
@export var registration_secondary: String = "HB-ZVS"
@export var primary_red: Color = Color(0.839, 0.122, 0.149, 1.0)
@export var secondary_white: Color = Color(0.957, 0.965, 0.973, 1.0)
@export var slate_dark: Color = Color(0.118, 0.141, 0.169, 1.0)
@export var canopy_tint: Color = Color(0.15, 0.24, 0.32, 0.22)
@export var attribution_text: String = "© swisstopo"
@export var aircraft_names: Dictionary = {}
@export var aircraft_registrations: Dictionary = {}
@export var livery_markings: Dictionary = {
	"company_upper": "AIR ZERMATT",
	"aircraft_model": "AIRBUS H125",
	"engine_brand": "SAFRAN",
	"hoist_brand": "GOODRICH",
	"h125_alt_reg": "HB-ZVS",
}


static func load_default() -> BrandCatalog:
	var res := ResourceLoader.load(DEFAULT_PATH) as BrandCatalog
	if res == null:
		push_error("BrandCatalog: failed to load %s" % DEFAULT_PATH)
		return BrandCatalog.new()
	return res


func get_aircraft_name(aircraft_id: String) -> String:
	return String(aircraft_names.get(aircraft_id, aircraft_id))


func get_registration(aircraft_id: String) -> String:
	return String(aircraft_registrations.get(aircraft_id, default_registration))


func get_h125_registration() -> String:
	if not registration_secondary.is_empty():
		return registration_secondary
	return get_registration("h125")


func get_marking(key: String, fallback: String = "") -> String:
	return String(livery_markings.get(key, fallback))
