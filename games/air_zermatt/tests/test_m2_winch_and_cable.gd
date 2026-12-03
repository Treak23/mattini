extends GutTest
## Unit tests for Side Hoist lateral torque, VerletCable, CargoLoad, and WinchRig jettison.


func test_side_hoist_produces_asymmetric_lateral_roll_torque() -> void:
	var solver := CoupledPendulum.new()
	solver.min_length_m = 0.0
	solver.max_length_m = 50.0
	solver.set_target_length(15.0)

	var heli_params := {
		"pos": Vector3(0.0, 2800.0, 0.0),
		"vel": Vector3.ZERO,
		"basis": Basis.IDENTITY,
		"ang_vel": Vector3.ZERO,
		"attach_local": Vector3(1.1, 0.35, 0.0),
		"mass_kg": 1600.0,
		"inertia_local": Vector3(3500.0, 5000.0, 4200.0),
	}
	var load_params := {
		"pos": Vector3(1.1, 2785.35, 0.0),
		"vel": Vector3.ZERO,
		"basis": Basis.IDENTITY,
		"ang_vel": Vector3.ZERO,
		"attach_local": Vector3.ZERO,
		"mass_kg": 220.0,
		"inertia_local": Vector3(80.0, 80.0, 80.0),
	}

	var res := solver.solve_for_rigid_bodies(1.0 / 60.0, heli_params, load_params)
	var torque: Vector3 = res["heli_torque_nm"]
	# Force pulls -Y at +X offset -> r x F = (+X) x (-Y) = -Z (right roll)
	assert_lt(torque.z, -1800.0)
	assert_gt(float(res["tension_n"]), 1650.0)

	# Heavier suspended load produces proportionally stronger lateral roll moment
	var heavy_params := load_params.duplicate()
	heavy_params["mass_kg"] = 440.0
	var heavy_res := solver.solve_for_rigid_bodies(1.0 / 60.0, heli_params, heavy_params)
	var heavy_torque: Vector3 = heavy_res["heli_torque_nm"]
	assert_lt(heavy_torque.z, torque.z * 1.5)


func test_verlet_cable_slack_sag_taut_and_terrain_clamp() -> void:
	var cable := VerletCable.new()
	add_child_autofree(cable)

	var ground_y := 1620.0
	cable.terrain_height_query = func(_p: Vector3) -> float: return ground_y

	var top := Vector3(0.0, 1630.0, 0.0)
	var bottom := Vector3(0.0, 1620.2, 0.0)
	cable.reset_line(top, bottom)

	# Slack 20 m cable over 9.8 m vertical gap should sag and clamp above ground_y
	for _i in range(40):
		cable.step_cable(1.0 / 60.0, top, bottom, 20.0, false)

	assert_eq(cable.get_node_count(), 20)
	var nodes := cable.get_nodes()
	for node in nodes:
		assert_gte(node.y, ground_y + cable.ground_clearance_m - 1e-4)

	# Taut cable pulls straight along chord
	var taut_bottom := Vector3(0.0, 1610.0, 0.0)
	cable.step_cable(1.0 / 60.0, top, taut_bottom, 20.0, true)
	assert_almost_eq(cable.get_total_curve_length(), 20.0, 0.05)
	assert_gt(cable.get_mesh_instance().mesh.get_surface_count(), 0)


func test_cargo_load_specs_and_ground_shadow() -> void:
	var expected_masses := {
		LoadMeshBuilder.LoadType.SUPPLY_NET: 350.0,
		LoadMeshBuilder.LoadType.CONCRETE_BUCKET: 650.0,
		LoadMeshBuilder.LoadType.STEEL_LIFT_TOWER: 800.0,
		LoadMeshBuilder.LoadType.RESCUE_MEDIC_STRETCHER: 180.0,
	}
	for load_type in expected_masses:
		var load_node := CargoLoad.create(load_type)
		add_child_autofree(load_node)
		assert_almost_eq(load_node.mass, float(expected_masses[load_type]), 0.01)
		load_node.position = Vector3(0.0, 1640.0, 0.0)
		load_node.update_ground_shadow(func(_p: Vector3) -> float: return 1620.0)
		assert_true(load_node.get_shadow_disc().visible)
		assert_almost_eq(load_node.last_agl_m, 20.0, 0.1)


func test_winch_rig_emergency_jettison_requires_one_second_hold() -> void:
	var rig := WinchRig.new()
	rig.rig_type = WinchRig.RigType.BELLY_SLING
	add_child_autofree(rig)

	var cargo := CargoLoad.create(LoadMeshBuilder.LoadType.CONCRETE_BUCKET)
	add_child_autofree(cargo)
	cargo.position = Vector3(0.0, 1620.0, 0.0)
	rig.hook_load(cargo, 15.0)
	assert_true(rig.has_load())

	# Holding 0.6 s then releasing cancels jettison
	for _i in range(6):
		assert_false(rig.update_jettison_hold(0.1, true))
	assert_true(rig.has_load())
	assert_false(rig.update_jettison_hold(0.1, false))
	assert_true(rig.has_load())

	# Holding continuously for >= 1.0 s triggers jettison
	var triggered := false
	for _i in range(11):
		if rig.update_jettison_hold(0.1, true):
			triggered = true
	assert_true(triggered)
	assert_false(rig.has_load())
	assert_false(cargo.is_attached)
