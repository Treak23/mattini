extends GutTest


func test_isa_density_decreases_across_alpine_elevations() -> void:
	var rho_0 := Aerodynamics.isa_air_density(0.0)
	var rho_1620 := Aerodynamics.isa_air_density(1620.0)
	var rho_3300 := Aerodynamics.isa_air_density(3300.0)
	var rho_4634 := Aerodynamics.isa_air_density(4634.0)

	assert_almost_eq(rho_0, 1.225, 0.001)
	assert_almost_eq(rho_1620, 1.046, 0.01)
	assert_almost_eq(rho_3300, 0.881, 0.01)
	assert_almost_eq(rho_4634, 0.766, 0.01)
	assert_gt(rho_1620, rho_3300)
	assert_gt(rho_3300, rho_4634)


func test_ige_boost_active_within_rotor_diameter() -> void:
	var d := 10.7
	var near_ground := Aerodynamics.ige_multiplier(0.5, d)
	var mid_ige := Aerodynamics.ige_multiplier(5.0, d)
	var out_of_ige := Aerodynamics.ige_multiplier(12.0, d)

	assert_gt(near_ground, mid_ige)
	assert_gt(mid_ige, 1.0)
	assert_almost_eq(out_of_ige, 1.0, 0.0001)


func test_etl_transition_25_to_45_kmh() -> void:
	var hover := Aerodynamics.etl_multiplier(2.0)
	var mid := Aerodynamics.etl_multiplier(35.0 / 3.6)
	var cruise := Aerodynamics.etl_multiplier(55.0 / 3.6)

	assert_almost_eq(hover, 1.0, 0.0001)
	assert_gt(mid, 1.04)
	assert_lt(mid, cruise)
	assert_almost_eq(cruise, 1.0 + Aerodynamics.ETL_MAX_BOOST, 0.001)


func test_soft_vrs_triggers_in_steep_low_speed_descent() -> void:
	assert_almost_eq(Aerodynamics.vrs_intensity(-2.0, 0.0), 0.0, 0.001)
	assert_almost_eq(Aerodynamics.vrs_intensity(-8.0, 22.0 / 3.6), 0.0, 0.001)

	var vrs := Aerodynamics.vrs_intensity(-8.5, 1.5)
	assert_gt(vrs, 0.35)
	assert_lt(Aerodynamics.vrs_lift_factor(vrs), 0.92)


func test_thrust_and_torque_curves() -> void:
	var spec := ResourceLoader.load("res://data/helicopters/h125.tres") as HeliSpec
	var t_valley := Aerodynamics.compute_thrust_n(spec, 1620.0, 0.65, 25.0, 0.0, 0.0)
	var t_ridge := Aerodynamics.compute_thrust_n(spec, 3300.0, 0.65, 25.0, 0.0, 0.0)
	assert_gt(t_valley, t_ridge)

	var trq_valley := Aerodynamics.compute_torque_pct(0.65, 1620.0, 1550.0, spec)
	var trq_ridge := Aerodynamics.compute_torque_pct(0.65, 3300.0, 1550.0, spec)
	assert_gt(trq_ridge, trq_valley)
	assert_true(trq_valley > 30.0 and trq_valley < 90.0)


func test_parasitic_drag_opposes_airflow() -> void:
	var spec := ResourceLoader.load("res://data/helicopters/h125.tres") as HeliSpec
	var drag := Aerodynamics.compute_parasitic_drag(Vector3(0.0, 0.0, -30.0), 1.04, spec)
	assert_gt(drag.z, 0.0)
	assert_almost_eq(drag.x, 0.0, 0.001)
