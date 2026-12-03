extends GutTest
## Unit tests for CoupledPendulum 8-substep two-body constraint solver.


func test_substeps_constant_is_eight() -> void:
	assert_eq(CoupledPendulum.SUBSTEPS, 8)


func test_zero_gravity_momentum_conservation() -> void:
	var solver := CoupledPendulum.new()
	solver.gravity_mps2 = 0.0
	solver.swing_damping = 0.0
	solver.load_drag_coeff = 0.0
	solver.set_target_length(10.0)

	var heli := CoupledPendulum.BodyState.new()
	heli.mass_kg = 1800.0
	heli.pos = Vector3(0.0, 20.0, 0.0)
	heli.vel = Vector3(2.0, 0.0, 0.0)

	var load_state := CoupledPendulum.BodyState.new()
	load_state.mass_kg = 600.0
	load_state.pos = Vector3(0.0, 10.0, 0.0)
	load_state.vel = Vector3(-3.0, -4.0, 1.5)

	var initial_momentum := heli.vel * heli.mass_kg + load_state.vel * load_state.mass_kg
	for _i in range(60):
		solver.step_states(1.0 / 60.0, heli, load_state, Vector3.ZERO, false, false)

	var final_momentum := heli.vel * heli.mass_kg + load_state.vel * load_state.mass_kg
	assert_almost_eq(final_momentum.x, initial_momentum.x, 1e-2)
	assert_almost_eq(final_momentum.y, initial_momentum.y, 1e-2)
	assert_almost_eq(final_momentum.z, initial_momentum.z, 1e-2)


func test_thousand_kg_load_and_slack_to_taut_snap_stability() -> void:
	var solver := CoupledPendulum.new()
	solver.min_length_m = 10.0
	solver.max_length_m = 40.0
	solver.set_target_length(25.0)

	var heli := CoupledPendulum.BodyState.new()
	heli.mass_kg = 1750.0
	heli.pos = Vector3(0.0, 1650.0, 0.0)
	heli.attach_local = Vector3(0.0, -1.0, 0.0)

	# Drop 1,000 kg load from 8 m above taut point (slack -> fast snap)
	var load_state := CoupledPendulum.BodyState.new()
	load_state.mass_kg = 1000.0
	load_state.pos = Vector3(0.5, 1632.0, 0.0)
	load_state.vel = Vector3(1.5, -6.0, 0.0)
	load_state.attach_local = Vector3(0.0, 1.0, 0.0)

	var max_stretch := 0.0
	var max_tension := 0.0
	for _i in range(300):
		var res := solver.step_states(1.0 / 60.0, heli, load_state, Vector3(6.0, 0.0, 0.0))
		assert_true(heli.pos.is_finite())
		assert_true(load_state.pos.is_finite())
		assert_true(load_state.vel.is_finite())
		assert_true(is_finite(float(res["tension_n"])))
		max_stretch = maxf(max_stretch, float(res["stretch_m"]))
		max_tension = maxf(max_tension, float(res["tension_n"]))

	assert_gt(max_tension, 5000.0)
	assert_lt(max_stretch, 0.45)
	var final_dist := heli.attach_world().distance_to(load_state.attach_world())
	assert_almost_eq(final_dist, 25.0, 0.35)


func test_motorized_reel_in_lifts_load_and_clamps_bounds() -> void:
	var solver := CoupledPendulum.new()
	solver.min_length_m = 0.0
	solver.max_length_m = 50.0
	solver.set_target_length(20.0)
	solver.reel_rate_mps = -4.0

	var heli := CoupledPendulum.BodyState.new()
	heli.mass_kg = 1600.0
	heli.pos = Vector3(0.0, 2850.0, 0.0)

	var load_state := CoupledPendulum.BodyState.new()
	load_state.mass_kg = 180.0
	load_state.pos = Vector3(0.0, 2830.0, 0.0)

	for _i in range(180):
		solver.step_states(1.0 / 60.0, heli, load_state, Vector3.ZERO, false, true)

	assert_almost_eq(solver.target_length_m, 8.0, 0.1)
	assert_almost_eq(heli.pos.y - load_state.pos.y, 8.0, 0.35)


func test_aerodynamic_drag_deflects_load_downwind() -> void:
	var solver := CoupledPendulum.new()
	solver.set_target_length(20.0)
	solver.load_drag_area_m2 = 2.4
	solver.load_drag_coeff = 1.2

	var heli := CoupledPendulum.BodyState.new()
	heli.mass_kg = 1600.0
	heli.pos = Vector3(0.0, 3330.0, 0.0)

	var load_state := CoupledPendulum.BodyState.new()
	load_state.mass_kg = 350.0
	load_state.pos = Vector3(0.0, 3310.0, 0.0)

	var crosswind := Vector3(18.0, 0.0, 0.0)
	for _i in range(90):
		solver.step_states(1.0 / 60.0, heli, load_state, crosswind, false, true)

	assert_gt(load_state.pos.x, 0.25)
