extends GutTest


func test_h125_sockets_and_flat_srgb_meshes() -> void:
	var scene := ResourceLoader.load("res://scenes/helicopters/h125.tscn") as PackedScene
	var heli := scene.instantiate() as HeliBody
	add_child_autofree(heli)
	await get_tree().process_frame

	var required_sockets := [
		"MainRotorSocket",
		"TailRotorSocket",
		"BellyHookSocket",
		"SideHoistSocket",
		"CockpitCameraSocket",
		"CockpitInstrumentsSocket",
		"BellyMirrorSocket",
	]
	for sock in required_sockets:
		assert_not_null(heli.get_node_or_null(sock), "Missing socket: %s" % sock)

	var fuse := heli.get_node_or_null("FuselageMesh") as MeshInstance3D
	assert_not_null(fuse)
	assert_not_null(fuse.mesh)
	var fmat := fuse.mesh.surface_get_material(0) as StandardMaterial3D
	assert_not_null(fmat)
	assert_true(fmat.vertex_color_use_as_albedo)
	assert_true(fmat.vertex_color_is_srgb)

	var canopy := heli.get_node_or_null("CanopyMesh") as MeshInstance3D
	assert_not_null(canopy)
	var cmat := canopy.mesh.surface_get_material(0) as StandardMaterial3D
	assert_eq(cmat.transparency, BaseMaterial3D.TRANSPARENCY_ALPHA)


func test_cockpit_instruments_and_belly_mirror() -> void:
	var scene := ResourceLoader.load("res://scenes/helicopters/h125.tscn") as PackedScene
	var heli := scene.instantiate() as HeliBody
	add_child_autofree(heli)

	var inst := CockpitInstruments.new()
	inst.setup_on_helicopter(heli)
	await get_tree().process_frame

	inst.update_telemetry(heli.get_telemetry())
	assert_not_null(inst.get_node_or_null("GlareShieldScreen"))
	var mirror_sock := heli.get_node("BellyMirrorSocket")
	assert_not_null(mirror_sock.get_node_or_null("BellyMirrorViewport"))
	assert_not_null(mirror_sock.get_node_or_null("BellyMirrorGlass"))


func test_camera_rig_cycles_three_modes_and_winch_focus() -> void:
	var scene := ResourceLoader.load("res://scenes/helicopters/h125.tscn") as PackedScene
	var heli := scene.instantiate() as HeliBody
	heli.read_player_input = false
	heli.position = Vector3(0.0, 1620.0, 0.0)
	add_child_autofree(heli)

	var rig := CameraRig.new()
	rig.target_heli = heli
	add_child_autofree(rig)
	await get_tree().process_frame

	assert_eq(rig.current_mode, CameraRig.Mode.DIORAMA)
	assert_almost_eq(rig.camera.fov, 72.0, 0.1)

	assert_eq(rig.cycle_mode(), CameraRig.Mode.TAIL_CHASE)
	assert_almost_eq(rig.camera.fov, 78.0, 0.1)

	assert_eq(rig.cycle_mode(), CameraRig.Mode.COCKPIT)
	assert_almost_eq(rig.camera.fov, 74.0, 0.1)

	assert_eq(rig.cycle_mode(), CameraRig.Mode.DIORAMA)
	var pos_no_winch := rig.camera.global_position
	rig.set_winch_focus(true, 30.0, Vector3(0.0, 1590.0, 0.0))
	for _i in 30:
		await get_tree().process_frame
	assert_gt(rig.camera.global_position.distance_to(pos_no_winch), 1.0)
