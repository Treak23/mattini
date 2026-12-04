extends GutTest
## Headless GUT tests for M4 HQ Shift Overlay and Kneeboard Dispatch Extension UI.


func _make_sample_morning_state() -> Dictionary:
	return {
		"day_index": 3,
		"balance_chf": 24500,
		"reputation": {
			"tourism": 62.0,
			"construction": 48.0,
			"rescue": 71.0,
		},
		"weather": {
			"wind_dir_deg": 245,
			"wind_speed_kmh": 22.0,
			"temp_c": 2.0,
			"visibility_km": 18.0,
			"summary": "Moderate SW ridge breeze.",
		},
		"selected_aircraft_id": "lama",
		"selected_rig_id": "belly_hook",
		"fuel_fraction": 0.50,
		"target_altitude_m": 3300.0,
		"payload_kg": 0.0,
		"fleet": {
			"lama": {
				"owned": true,
				"grounded_days_remaining": 0,
				"airworthy": true,
				"assigned_route": "none",
			},
			"h125": {
				"owned": true,
				"grounded_days_remaining": 0,
				"airworthy": true,
				"assigned_route": "tourism",
			},
			"h130": {
				"owned": false,
				"purchasable": true,
				"purchase_cost_chf": 26000,
			},
			"bell429": {
				"owned": true,
				"grounded_days_remaining": 2,
				"airworthy": false,
				"assigned_route": "none",
			},
		},
		"staff": {
			"pilots": 2,
			"winch_medics": 1,
			"mechanics": 1,
			"hire_costs": {
				"pilot": 1800,
				"winch_medic": 1400,
				"mechanic": 1200,
			},
		},
		"upgrades": {
			"hangar_bays": {"level": 1, "max_level": 3, "cost_chf": 8000},
			"fuel_depot": {"level": 2, "max_level": 3, "cost_chf": 12000},
			"workshop": {"level": 1, "max_level": 3, "cost_chf": 9000},
			"weather_station": {"level": 3, "max_level": 3, "cost_chf": 15000},
		},
	}


func test_hq_overlay_brand_isolation_and_morning_prep_render() -> void:
	var custom_brand := BrandCatalog.new()
	custom_brand.company_name = "Monte Rosa Heli AG"
	custom_brand.home_base_name = "Tasch Pad"
	custom_brand.attribution_text = "© swisstopo"
	custom_brand.aircraft_names = {
		"lama": "Alpine Classic L1",
		"h125": "Mountain Workhorse X2",
		"h130": "Scenic Cruiser X3",
		"bell429": "Twin Rescue R4",
	}
	custom_brand.aircraft_registrations = {
		"lama": "HB-TST1",
		"h125": "HB-TST2",
		"h130": "HB-TST3",
		"bell429": "HB-TST4",
	}

	var overlay := HqShiftOverlay.new()
	overlay.brand = custom_brand
	add_child_autofree(overlay)
	await get_tree().process_frame

	assert_eq(overlay.layer, 8)
	assert_eq(overlay.process_mode, Node.PROCESS_MODE_ALWAYS)
	assert_false(overlay.is_open())
	assert_eq(overlay.get_current_view(), "hidden")

	overlay.show_morning_prep(_make_sample_morning_state())
	assert_true(overlay.is_open())
	assert_eq(overlay.get_current_view(), "morning_prep")

	var title_lbl := overlay.find_child("HqTitleLabel", true, false) as Label
	var sub_lbl := overlay.find_child("HqSubtitleLabel", true, false) as Label
	assert_true("MONTE ROSA HELI AG" in title_lbl.text)
	assert_true("Tasch Pad" in sub_lbl.text)

	var day_lbl := overlay.find_child("DayHeaderLabel", true, false) as Label
	var bal_lbl := overlay.find_child("BalanceLabel", true, false) as Label
	var rep_lbl := overlay.find_child("ReputationLabel", true, false) as Label
	var weather_lbl := overlay.find_child("WeatherBriefLabel", true, false) as Label
	assert_true("DAY 3" in day_lbl.text)
	assert_true("CHF 24500" in bal_lbl.text)
	assert_true("Tourism 62" in rep_lbl.text)
	assert_true("Construction/Huts 48" in rep_lbl.text)
	assert_true("Alpine Rescue 71" in rep_lbl.text)
	assert_true("22 km/h" in weather_lbl.text)
	assert_true("2 °C" in weather_lbl.text)

	var lama_btn := overlay.find_child("FleetSelect_lama", true, false) as Button
	var h130_buy := overlay.find_child("FleetBuy_h130", true, false) as Button
	var bell_btn := overlay.find_child("FleetSelect_bell429", true, false) as Button
	var bell_status := overlay.find_child("FleetStatusLabel_bell429", true, false) as Label
	assert_true("Alpine Classic L1" in lama_btn.text)
	assert_false(lama_btn.disabled)
	assert_true(h130_buy.visible)
	assert_false(h130_buy.disabled)
	assert_true(bell_btn.disabled, "Grounded aircraft must not be selectable")
	assert_true("Workshop (2 d)" in bell_status.text)

	var start_btn := overlay.find_child("StartShiftButton", true, false) as Button
	assert_true(start_btn.has_focus(), "Primary Morning Prep button must grab focus")
	assert_eq(start_btn.focus_mode, Control.FOCUS_ALL)

	overlay.hide_overlay()
	assert_false(overlay.is_open())
	assert_eq(overlay.get_current_view(), "hidden")


func test_hq_overlay_morning_signals_and_hover_ceiling_warnings() -> void:
	var overlay := HqShiftOverlay.new()
	add_child_autofree(overlay)
	await get_tree().process_frame
	watch_signals(overlay)

	overlay.show_morning_prep(_make_sample_morning_state())

	var h125_btn := overlay.find_child("FleetSelect_h125", true, false) as Button
	h125_btn.pressed.emit()
	assert_signal_emitted_with_parameters(overlay, "aircraft_selected", ["h125"])

	var h130_buy := overlay.find_child("FleetBuy_h130", true, false) as Button
	h130_buy.pressed.emit()
	assert_signal_emitted_with_parameters(overlay, "aircraft_purchase_requested", ["h130"])

	var longline_btn := overlay.find_child("RigButton_belly_longline", true, false) as Button
	longline_btn.pressed.emit()
	assert_signal_emitted_with_parameters(overlay, "rig_selected", ["belly_longline"])

	var fuel_slider := overlay.find_child("FuelSlider", true, false) as HSlider
	fuel_slider.value = 20.0
	assert_signal_emitted_with_parameters(overlay, "fuel_fraction_changed", [0.20])
	var light_eval: Dictionary = overlay.get_current_config()["hover_eval"]

	fuel_slider.value = 100.0
	assert_signal_emitted_with_parameters(overlay, "fuel_fraction_changed", [1.0])
	var heavy_eval: Dictionary = overlay.get_current_config()["hover_eval"]

	assert_gt(
		float(heavy_eval["total_mass_kg"]),
		float(light_eval["total_mass_kg"]),
		"100% fuel must increase total mass"
	)
	assert_lt(
		float(heavy_eval["oge_ceiling_m"]),
		float(light_eval["oge_ceiling_m"]),
		"Higher fuel load must lower OGE hover ceiling"
	)

	# Trigger high-altitude + heavy-payload hover warning.
	overlay.set_target_altitude_m(4478.0)
	overlay.set_preview_payload_kg(900.0)
	var warn_lbl := overlay.find_child("HoverWarningLabel", true, false) as Label
	assert_true(
		"WARNING" in warn_lbl.text or "CAUTION" in warn_lbl.text,
		"Heavy load at 4478 m must show hover margin warning: %s" % warn_lbl.text
	)

	var hire_btn := overlay.find_child("HireButton_mechanic", true, false) as Button
	hire_btn.pressed.emit()
	assert_signal_emitted_with_parameters(overlay, "staff_hire_requested", ["mechanic"])

	var ai_lama_btn := overlay.find_child("AiRouteButton_lama", true, false) as Button
	ai_lama_btn.pressed.emit()
	assert_signal_emitted_with_parameters(overlay, "ai_route_assigned", ["lama", "tourism"])

	var upg_btn := overlay.find_child("UpgradeButton_workshop", true, false) as Button
	upg_btn.pressed.emit()
	assert_signal_emitted_with_parameters(overlay, "upgrade_requested", ["workshop"])

	var start_btn := overlay.find_child("StartShiftButton", true, false) as Button
	start_btn.pressed.emit()
	assert_signal_emitted(overlay, "start_shift_requested")
	var emitted_cfg: Dictionary = get_signal_parameters(overlay, "start_shift_requested", 0)[0]
	assert_eq(emitted_cfg["aircraft_id"], "h125")
	assert_eq(emitted_cfg["rig_id"], "belly_longline")
	assert_almost_eq(float(emitted_cfg["fuel_fraction"]), 1.0, 0.001)

	var free_btn := overlay.find_child("FreeFlightButton", true, false) as Button
	free_btn.pressed.emit()
	assert_signal_emitted(overlay, "free_flight_requested")


func test_hq_overlay_evening_ledger_rendering_and_advance_day() -> void:
	var overlay := HqShiftOverlay.new()
	add_child_autofree(overlay)
	await get_tree().process_frame
	watch_signals(overlay)

	var ledger := {
		"day_index": 3,
		"player_contracts_chf": 7200,
		"ai_sorties_chf": 2400,
		"fuel_cost_chf": 950,
		"maintenance_cost_chf": 620,
		"crash_deductible_chf": 0,
		"staff_salaries_chf": 1100,
		"upkeep_chf": 450,
		"net_chf": 6480,
		"ending_balance_chf": 30980,
		"reputation_deltas": {
			"tourism": 4.5,
			"construction": 2.0,
			"rescue": 6.0,
		},
		"repairs_completed": ["bell429"],
		"grounded_ships": {"h130": 1},
	}

	overlay.show_evening_ledger(ledger)
	assert_true(overlay.is_open())
	assert_eq(overlay.get_current_view(), "evening_ledger")

	var morning_view := overlay.find_child("MorningPrepView", true, false) as Control
	var evening_view := overlay.find_child("EveningLedgerView", true, false) as Control
	assert_false(morning_view.visible)
	assert_true(evening_view.visible)

	var rev_lbl := overlay.find_child("LedgerRevenueLabel", true, false) as Label
	var exp_lbl := overlay.find_child("LedgerExpensesLabel", true, false) as Label
	var net_lbl := overlay.find_child("LedgerNetLabel", true, false) as Label
	var rep_lbl := overlay.find_child("LedgerRepLabel", true, false) as Label
	var work_lbl := overlay.find_child("LedgerWorkshopLabel", true, false) as Label

	assert_true("+CHF 7200" in rev_lbl.text)
	assert_true("+CHF 2400" in rev_lbl.text)
	assert_true("-CHF 950" in exp_lbl.text)
	assert_true("-CHF 1100" in exp_lbl.text)
	assert_true("+CHF 6480" in net_lbl.text)
	assert_true("CHF 30980" in net_lbl.text)
	assert_true("+4.5" in rep_lbl.text)
	assert_true("+6.0" in rep_lbl.text)
	var brand := BrandCatalog.load_default()
	assert_true(brand.get_aircraft_name("bell429") in work_lbl.text)
	assert_true("1 repair day(s) remaining" in work_lbl.text)

	var adv_btn := overlay.find_child("AdvanceDayButton", true, false) as Button
	assert_true(adv_btn.has_focus(), "AdvanceDayButton must grab focus on evening ledger")
	adv_btn.pressed.emit()
	assert_signal_emitted(overlay, "advance_day_requested")


func test_kneeboard_m4_extension_pad_service_and_rescue_pager() -> void:
	var host := VBoxContainer.new()
	add_child_autofree(host)

	var ext := KneeboardM4Extension.new()
	host.add_child(ext)
	await get_tree().process_frame
	watch_signals(ext)

	assert_false(ext.is_pad_service_visible())
	assert_false(ext.is_rescue_pager_visible())

	var brand := BrandCatalog.load_default()
	ext.update_shift_state({
		"phase": "LIVE_SHIFT",
		"in_live_shift": true,
		"shift_hours": 9.5,
		"balance_chf": 18200,
		"reputation": {"tourism": 55.0, "construction": 60.0, "rescue": 68.0},
		"active_rig_id": "belly_hook",
		"fuel_kg": 280.0,
		"fuel_pct": 66.0,
		"pad_service_available": true,
		"pad_name": brand.home_base_name,
		"hover_eval": {
			"oge_ceiling_m": 3840.0,
			"ige_ceiling_m": 4620.0,
			"total_mass_kg": 1540.0,
			"mtow_kg": 2250.0,
		},
		"ai_fleet": [
			{"aircraft_id": "h125", "route_label": "Tourism"},
			{"aircraft_id": "bell429", "route_label": "Rescue Standby"},
		],
	})

	var status_lbl := ext.find_child("ShiftStatusLabel", true, false) as Label
	var hover_lbl := ext.find_child("HoverCeilingSummaryLabel", true, false) as Label
	var ai_lbl := ext.find_child("AiFleetSummaryLabel", true, false) as Label
	assert_true("09:30" in status_lbl.text)
	assert_true("CHF 18200" in status_lbl.text)
	assert_true("Belly Hook" in status_lbl.text)
	assert_true("OGE 3840 m" in hover_lbl.text)
	assert_true("IGE 4620 m" in hover_lbl.text)
	assert_true(brand.get_registration("h125") in ai_lbl.text)
	assert_true(brand.get_registration("bell429") in ai_lbl.text)

	assert_true(ext.is_pad_service_visible())
	var refuel_btn := ext.find_child("PadRefuelButton", true, false) as Button
	refuel_btn.pressed.emit()
	assert_signal_emitted(ext, "pad_refuel_requested")

	for rig_id in ["vip", "belly_hook", "belly_longline", "side_hoist"]:
		var rbtn := ext.find_child("PadRigButton_%s" % rig_id, true, false) as Button
		assert_not_null(rbtn)
		assert_eq(rbtn.focus_mode, Control.FOCUS_ALL)
		rbtn.pressed.emit()
		assert_signal_emitted_with_parameters(ext, "pad_rig_swap_requested", [rig_id])

	# Leaving pad hides live pad service bar.
	ext.set_pad_service_available(false)
	assert_false(ext.is_pad_service_visible())

	# Emergency rescue pager flow.
	ext.set_rescue_interrupt({
		"active": true,
		"site_name": "Crevasse Sector Nord",
		"target_alt_m": 3260.0,
		"seconds_remaining": 105.0,
		"has_standby_crew": true,
		"summary": "Injured mountaineer on glacier",
	})
	assert_true(ext.is_rescue_pager_visible())
	var irq_info := ext.find_child("RescuePagerInfoLabel", true, false) as Label
	var irq_timer := ext.find_child("RescuePagerTimerLabel", true, false) as Label
	assert_true("Crevasse Sector Nord" in irq_info.text)
	assert_true("3260 m" in irq_info.text)
	assert_true("01:45" in irq_timer.text)

	ext.update_rescue_countdown(42.0)
	assert_true("00:42" in irq_timer.text)

	var divert_btn := ext.find_child("RescueDivertButton", true, false) as Button
	var ai_disp_btn := ext.find_child("RescueDispatchAiButton", true, false) as Button
	var decline_btn := ext.find_child("RescueDeclineButton", true, false) as Button
	assert_eq(ext.get_primary_focus_control(), divert_btn)

	divert_btn.pressed.emit()
	assert_signal_emitted(ext, "rescue_divert_requested")
	ai_disp_btn.pressed.emit()
	assert_signal_emitted(ext, "rescue_dispatch_ai_requested")
	decline_btn.pressed.emit()
	assert_signal_emitted(ext, "rescue_decline_requested")

	ext.clear_rescue_interrupt()
	assert_false(ext.is_rescue_pager_visible())

	var hq_btn := ext.find_child("OpenHqPrepButton", true, false) as Button
	hq_btn.pressed.emit()
	assert_signal_emitted(ext, "open_hq_prep_requested")
