extends GutTest
## Unit tests for HoverZone target radius, swing velocity gating, and radio callouts.


func test_hover_zone_emits_relative_guidance_then_holds_and_hooks() -> void:
	var zone := HoverZone.new()
	zone.zone_id = "supply_pickup"
	add_child_autofree(zone)
	zone.global_position = Vector3(10.0, 1620.0, 0.0)

	var callouts: Array[String] = []
	zone.radio_callout.connect(func(msg: String) -> void: callouts.append(msg))
	var completed_ids: Array[String] = []
	zone.zone_completed.connect(func(zid: String) -> void: completed_ids.append(zid))

	# Heli facing -Z: +X is right, -X is left; probe at x=13, y=1622 -> target is 3 left, down 2
	var approach := zone.update_probe(
		0.1,
		Vector3(13.0, 1622.0, 0.0),
		Vector3.ZERO,
		Basis.IDENTITY
	)
	assert_false(bool(approach["in_zone"]))
	assert_eq(callouts.size(), 1)
	assert_true(callouts[0].contains("Three left"))
	assert_true(callouts[0].contains("down two"))

	# Too fast inside 2.0 m radius -> rejects stabilization
	var fast_state := zone.update_probe(
		0.2,
		Vector3(10.5, 1620.2, 0.0),
		Vector3(2.1, 0.0, 0.0),
		Basis.IDENTITY
	)
	assert_true(bool(fast_state["in_zone"]))
	assert_almost_eq(float(fast_state["progress"]), 0.0, 0.01)
	assert_true(zone.last_callout.contains("too fast"))

	# Steady (< 1.5 m/s) inside 2.0 m radius for 1.5 s -> Hooked!
	for _i in range(16):
		zone.update_probe(
			0.1,
			Vector3(10.6, 1620.1, 0.2),
			Vector3(0.4, 0.0, 0.3),
			Basis.IDENTITY
		)

	assert_true(zone.completed)
	assert_eq(completed_ids, ["supply_pickup"])
	assert_eq(zone.last_callout, "Hooked!")
