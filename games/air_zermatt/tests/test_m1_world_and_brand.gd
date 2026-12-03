extends GutTest


func test_world_config_reads_lv95_origin_and_precision() -> void:
	var cfg := AzWorldConfig.load_default()
	assert_not_null(cfg)
	assert_true(cfg.is_valid())
	assert_almost_eq(cfg.origin_e, 2623000.0, 0.001)
	assert_almost_eq(cfg.origin_n, 1096000.0, 0.001)

	# Precision trap check (brain.md H5): 64-bit subtraction preserves sub-centimetre decimal.
	var local := cfg.to_local(2623825.13, 1095412.27, 1620.55)
	assert_almost_eq(local.x, 825.13, 0.002)
	assert_almost_eq(local.y, 1620.55, 0.002)
	assert_almost_eq(local.z, 587.73, 0.002)

	var back := cfg.to_lv95(local)
	assert_almost_eq(back[0], 2623825.13, 0.01)
	assert_almost_eq(back[1], 1095412.27, 0.01)
	assert_almost_eq(back[2], 1620.55, 0.01)


func test_brand_catalog_isolation() -> void:
	var brand := BrandCatalog.load_default()
	assert_eq(brand.company_name, "Air Zermatt")
	assert_eq(brand.default_registration, "HB-ZAZ")
	assert_eq(brand.get_aircraft_name("lama"), "SA 315B Lama")
	assert_eq(brand.get_aircraft_name("h125"), "Airbus H125")
	assert_eq(brand.get_aircraft_name("h130"), "Airbus H130")
	assert_eq(brand.get_aircraft_name("bell429"), "Bell 429")
	assert_almost_eq(brand.primary_red.r, 0.8392, 0.01)
	assert_almost_eq(brand.secondary_white.r, 0.9568, 0.01)
	assert_almost_eq(brand.slate_dark.r, 0.1176, 0.01)


func test_helicopter_specs_load_valid_values() -> void:
	for id in ["h125", "lama", "h130", "bell429"]:
		var path := "res://data/helicopters/%s.tres" % id
		var spec := ResourceLoader.load(path) as HeliSpec
		assert_not_null(spec, "Failed to load %s" % path)
		assert_eq(spec.id, id)
		assert_gt(spec.mass_empty_kg, 500.0)
		assert_gt(spec.max_takeoff_weight_kg, spec.mass_empty_kg)
		assert_gt(spec.rotor_radius_m, 4.0)
		assert_gt(spec.fuel_capacity_kg, 200.0)


func test_input_map_has_all_required_actions() -> void:
	var required := [
		"cyclic_forward",
		"cyclic_back",
		"cyclic_left",
		"cyclic_right",
		"collective_up",
		"collective_down",
		"yaw_left",
		"yaw_right",
		"winch_up",
		"winch_down",
		"hook_action",
		"jettison_action",
		"cam_cycle",
		"kneeboard_hold",
		"sas_toggle",
		"world_switch",
		"reset_heli",
		"pause",
	]
	for action in required:
		assert_true(InputMap.has_action(action), "Missing InputMap action: %s" % action)
		assert_gt(InputMap.action_get_events(action).size(), 0, "No events on %s" % action)
