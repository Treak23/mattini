extends GutTest


func test_proving_ground_landmarks_and_features() -> void:
	var pg_scene := ResourceLoader.load("res://scenes/proving_ground.tscn") as PackedScene
	var pg := pg_scene.instantiate() as ProvingGroundBuilder
	add_child_autofree(pg)
	await get_tree().process_frame

	assert_not_null(pg.get_node_or_null("TerrainBody"))
	assert_not_null(pg.get_node_or_null("ValleyHelipad"))
	assert_not_null(pg.get_node_or_null("ValleyWindsock"))
	assert_not_null(pg.get_node_or_null("CliffRescueSite/RescueSmoke"))
	assert_not_null(pg.get_node_or_null("CliffRescueSite/RescueStrobe"))
	assert_not_null(pg.get_node_or_null("RidgeHelipad"))
	assert_not_null(pg.get_node_or_null("RidgeWindsock"))
	assert_not_null(pg.get_node_or_null("CableHazardSpan"))
	assert_not_null(pg.get_node_or_null("AlpineTrees"))

	var pads := pg.get_pads()
	assert_almost_eq(pads["valley_heliport"].origin.y, 1620.12, 0.1)
	assert_almost_eq(pads["cliff_ledge"].origin.y, 2800.12, 0.1)
	assert_almost_eq(pads["ridge_hut"].origin.y, 3300.12, 0.1)


func test_main_scene_boots_cleanly_with_diegetic_ui() -> void:
	var main_scene := ResourceLoader.load("res://scenes/main.tscn") as PackedScene
	var main := main_scene.instantiate() as AirZermattMain
	add_child_autofree(main)
	await get_tree().process_frame

	assert_not_null(main.heli)
	assert_not_null(main.camera_rig)
	assert_not_null(main.instruments)
	assert_not_null(main.kneeboard)
	assert_not_null(main.audio_synth)

	var panel := main.kneeboard.get_node("KneeboardPanel") as Control
	assert_false(panel.visible, "Kneeboard must stay hidden until held")
	main.kneeboard.set_forced_open(true)
	await get_tree().process_frame
	assert_true(panel.visible)
