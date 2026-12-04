extends GutTest
## Headless GUT tests for Phase 1 M4 Economy, Fleet Progression, Staff, and Hover Ceiling.

const SAVE_TEST_PATH := "user://test_m4_economy_save.json"


func after_each() -> void:
	var abs_path := ProjectSettings.globalize_path(SAVE_TEST_PATH)
	if FileAccess.file_exists(SAVE_TEST_PATH):
		DirAccess.remove_absolute(abs_path)


func test_hover_ceiling_drops_with_payload_and_fuel_and_respects_ige_and_cap() -> void:
	var h125 := ResourceLoader.load("res://data/helicopters/h125.tres") as HeliSpec
	var h130 := ResourceLoader.load("res://data/helicopters/h130.tres") as HeliSpec
	assert_not_null(h125)
	assert_not_null(h130)

	var light_mass := HoverCeilingCalc.compute_total_mass_kg(h125, 120.0, 25.0, 0.0, 85.0)
	var heavy_mass := HoverCeilingCalc.compute_total_mass_kg(h125, 420.0, 55.0, 550.0, 85.0)
	assert_almost_eq(light_mass, h125.mass_empty_kg + 120.0 + 25.0 + 85.0, 0.01)
	assert_gt(heavy_mass, light_mass)

	var oge_light := HoverCeilingCalc.estimate_hover_ceiling_oge_m(h125, light_mass)
	var oge_heavy := HoverCeilingCalc.estimate_hover_ceiling_oge_m(h125, heavy_mass)
	var ige_heavy := HoverCeilingCalc.estimate_hover_ceiling_ige_m(h125, heavy_mass, 2.0)

	assert_gt(oge_light, oge_heavy)
	assert_gt(ige_heavy, oge_heavy)
	assert_lte(oge_light, h125.service_ceiling_m)
	assert_lte(ige_heavy, h125.service_ceiling_m)

	# Very light H130 is capped sensibly at its service ceiling.
	var ultra_light_h130 := HoverCeilingCalc.compute_total_mass_kg(h130, 30.0, 0.0, 0.0, 85.0)
	var h130_cap := HoverCeilingCalc.estimate_hover_ceiling_oge_m(h130, ultra_light_h130)
	assert_almost_eq(h130_cap, h130.service_ceiling_m, 1.0)


func test_mission_envelope_mtow_and_high_altitude_margin() -> void:
	var lama := ResourceLoader.load("res://data/helicopters/lama.tres") as HeliSpec
	assert_not_null(lama)

	# Valley pad at 1,620 m with moderate load is within MTOW and hovers OGE.
	var valley_env := HoverCeilingCalc.evaluate_mission_envelope(
		lama, 200.0, 25.0, 350.0, 1620.0
	)
	assert_false(bool(valley_env["over_mtow"]))
	assert_gt(float(valley_env["mtow_margin_kg"]), 0.0)
	assert_true(bool(valley_env["can_hover_oge"]))
	assert_true(bool(valley_env["can_hover_ige"]))
	assert_gt(float(valley_env["hover_margin_pct"]), 0.0)

	# High alpine 4,500 m at near-MTOW tests OGE hover limit while still allowing IGE.
	var high_heavy_env := HoverCeilingCalc.evaluate_mission_envelope(
		lama, 420.0, 55.0, 370.0, 4500.0
	)
	assert_false(bool(high_heavy_env["over_mtow"]))
	assert_false(bool(high_heavy_env["can_hover_oge"]))
	assert_lt(float(high_heavy_env["hover_margin_pct"]), 0.0)

	# Over MTOW payload (> 1,950 kg on Lama) fails envelope checks immediately.
	var over_env := HoverCeilingCalc.evaluate_mission_envelope(
		lama, 450.0, 55.0, 600.0, 1620.0
	)
	assert_true(bool(over_env["over_mtow"]))
	assert_lt(float(over_env["mtow_margin_kg"]), 0.0)
	assert_false(bool(over_env["can_hover_oge"]))
	assert_false(bool(over_env["can_hover_ige"]))


func test_fleet_progression_brand_isolation_rigs_and_sandbox() -> void:
	var brand := BrandCatalog.load_default()
	var fleet := FleetManager.new(brand)

	assert_eq(fleet.get_owned_aircraft_ids(), ["lama"])
	assert_true(fleet.is_owned("lama"))
	assert_true(fleet.is_airworthy("lama"))
	assert_true(fleet.is_purchasable("h125"))
	assert_false(fleet.is_purchasable("h130"))
	assert_false(fleet.is_purchasable("bell429"))

	# BrandCatalog isolation: display names and registrations come strictly from BrandCatalog.
	for id in FleetManager.ROSTER_ORDER:
		var ship := fleet.get_aircraft(id)
		assert_eq(String(ship["display_name"]), brand.get_aircraft_name(id))
		assert_eq(String(ship["registration"]), brand.get_registration(id))

	# Cannot skip progression tier (trying to buy h130 before h125 fails).
	var skip_res := fleet.purchase_aircraft("h130", 500000, 4)
	assert_false(bool(skip_res["ok"]))

	# Insufficient funds blocks h125 purchase.
	var broke_res := fleet.purchase_aircraft("h125", 1000, 4)
	assert_false(bool(broke_res["ok"]))

	# Sequential purchases succeed when funded and hangar bays allow.
	var buy_h125 := fleet.purchase_aircraft("h125", 100000, 2)
	assert_true(bool(buy_h125["ok"]))
	assert_true(fleet.is_owned("h125"))
	assert_true(fleet.is_purchasable("h130"))

	# Hangar capacity limit (2 slots full) blocks h130 until expanded.
	var cap_res := fleet.purchase_aircraft("h130", 300000, 2)
	assert_false(bool(cap_res["ok"]))

	# Expand hangar capacity and purchase h130 -> bell429.
	assert_true(bool(fleet.purchase_aircraft("h130", 300000, 4)["ok"]))
	assert_true(bool(fleet.purchase_aircraft("bell429", 300000, 4)["ok"]))
	assert_eq(fleet.get_owned_aircraft_ids(), ["lama", "h125", "h130", "bell429"])

	# Rig & refuel helpers.
	assert_true(fleet.set_assigned_rig("h125", "belly_longline"))
	assert_eq(String(fleet.get_aircraft("h125")["assigned_rig"]), "belly_longline")
	assert_false(fleet.set_assigned_rig("h125", "invalid_rig"))
	var refuel := fleet.refuel_aircraft("h125", 1.0, 2.4)
	assert_gt(float(refuel["added_kg"]), 0.0)
	assert_gt(int(refuel["cost_chf"]), 0)

	# Sandbox helper unlocks all ships airworthy.
	var sandbox_fleet := FleetManager.new(brand)
	sandbox_fleet.unlock_all_for_sandbox()
	assert_eq(sandbox_fleet.get_airworthy_aircraft_ids(), ["lama", "h125", "h130", "bell429"])


func test_crash_grounding_workshop_and_day_tick_down() -> void:
	var fleet := FleetManager.new()
	fleet.unlock_all_for_sandbox()

	var dmg := DamageTracker.new()
	dmg.record_skid_impact(13.2, 0.0)
	dmg.record_rotor_strike("main_rotor", 7.0)
	var summary := dmg.get_summary()

	# Level 1 workshop grounds rotor strike + crash for multiple days with repair + deductible bill.
	var bill_lvl1 := fleet.apply_damage_summary("lama", summary, 1, 0.0)
	assert_true(bool(bill_lvl1["grounded"]))
	var days_lvl1 := int(bill_lvl1["grounded_days_remaining"])
	assert_gte(days_lvl1, 2)
	assert_gt(int(bill_lvl1["repair_cost_chf"]), 0)
	assert_eq(int(bill_lvl1["insurance_deductible_chf"]), DamageTracker.DEDUCTIBLE_CHF)
	assert_false(fleet.is_airworthy("lama"))

	# Higher workshop level + mechanic bonus reduces repair days and repair bill, minimum 1 day.
	var bill_lvl3 := fleet.apply_damage_summary("h125", summary, 3, 1.0)
	assert_true(bool(bill_lvl3["grounded"]))
	assert_gte(int(bill_lvl3["grounded_days_remaining"]), 1)
	assert_lt(int(bill_lvl3["grounded_days_remaining"]), days_lvl1)
	assert_lt(int(bill_lvl3["repair_cost_chf"]), int(bill_lvl1["repair_cost_chf"]))

	# Advance days until lama becomes airworthy again and integrity returns to 100%.
	var restored_all: Array[String] = []
	for _day in range(days_lvl1):
		var newly := fleet.advance_day(0.0)
		for id in newly:
			restored_all.append(id)

	assert_true(restored_all.has("lama"))
	assert_true(fleet.is_airworthy("lama"))
	var lama_ship := fleet.get_aircraft("lama")
	assert_eq(int(lama_ship["grounded_days_remaining"]), 0)
	assert_almost_eq(float(lama_ship["skids_integrity"]), 100.0, 0.01)
	assert_almost_eq(float(lama_ship["airframe_integrity"]), 100.0, 0.01)
	assert_almost_eq(float(lama_ship["rotor_integrity"]), 100.0, 0.01)


func test_staff_roster_and_company_economy_ledger_settlement() -> void:
	var econ := CompanyEconomy.new()
	assert_eq(econ.day_index, 1)
	assert_eq(econ.balance_chf, CompanyEconomy.STARTING_BALANCE_CHF)

	# Upgrade hangar & purchase H125 so AI pilot can fly H125 while player flies Lama.
	econ.balance_chf = 150000
	econ._reset_shift_accumulators()
	assert_true(bool(econ.purchase_aircraft("h125")["ok"]))
	var starting_cash := econ.balance_chf

	var pilot := econ.staff.hire_staff("pilot", "", 0.85)
	var medic := econ.staff.hire_staff("winch_medic", "", 0.80)
	var mech := econ.staff.hire_staff("mechanic", "", 0.90)
	assert_false(pilot.is_empty())
	assert_gt(econ.staff.get_total_daily_salary_chf(), 0)
	assert_gt(econ.staff.get_mechanic_bonus_days(), 0.3)

	assert_true(econ.staff.assign_to_aircraft(String(pilot["id"]), "h125", econ.fleet))
	assert_true(econ.staff.set_standby_rescue(String(medic["id"]), true, econ.fleet))
	assert_eq(econ.staff.get_standby_rescue_crew().size(), 1)
	assert_false(econ.staff.assign_to_aircraft(String(mech["id"]), "h125", econ.fleet))

	# Contract payout, reputation clamp, fuel purchase, and damage bill.
	econ.record_contract_revenue(4200, "construction", 12.0)
	econ.adjust_reputation("tourism", 150.0)
	assert_almost_eq(float(econ.reputation["tourism"]), 100.0, 0.001)
	econ.adjust_reputation("rescue", -80.0)
	assert_almost_eq(float(econ.reputation["rescue"]), 0.0, 0.001)

	var fuel_cost := econ.record_fuel_cost(100.0)
	assert_gt(fuel_cost, 0)

	var dmg := DamageTracker.new()
	dmg.record_skid_impact(5.5, 0.0)
	var dmg_bill := econ.apply_flight_damage("lama", dmg.get_summary())
	assert_false(bool(dmg_bill["grounded"]))

	# Fuel depot upgrade discounts fuel price.
	var base_fuel_price := econ.get_fuel_price_per_kg_chf()
	assert_true(bool(econ.purchase_upgrade("fuel_depot")["ok"]))
	assert_lt(econ.get_fuel_price_per_kg_chf(), base_fuel_price)

	var ledger := econ.settle_evening_ledger()
	assert_eq(int(ledger["day_index"]), 1)
	assert_eq(int(ledger["next_day_index"]), 2)
	assert_eq(econ.day_index, 2)
	assert_eq(int(ledger["contract_revenue_chf"]), 4200)
	assert_gt(int(ledger["ai_sortie_revenue_chf"]), 0)
	assert_eq(int(ledger["staff_salary_chf"]), econ.staff.get_total_daily_salary_chf())
	assert_eq(int(ledger["loan_upkeep_chf"]), econ.daily_loan_upkeep_chf)
	var expected_net := (
		int(ledger["total_revenue_chf"]) - int(ledger["total_expenses_chf"])
	)
	assert_eq(int(ledger["net_change_chf"]), expected_net)

	# Dismissing pilot clears aircraft assignment cleanly.
	assert_true(econ.staff.dismiss_staff(String(pilot["id"]), econ.fleet))
	assert_eq(String(econ.fleet.get_aircraft("h125")["assigned_ai_crew_id"]), "")
	assert_ne(econ.balance_chf, starting_cash)


func test_json_save_and_load_round_trip() -> void:
	var econ := CompanyEconomy.new()
	econ.balance_chf = 120000
	econ._reset_shift_accumulators()
	assert_true(bool(econ.purchase_aircraft("h125")["ok"]))
	assert_true(bool(econ.purchase_upgrade("workshop")["ok"]))
	econ.fleet.set_assigned_rig("h125", "side_hoist")
	econ.fleet.set_fuel_kg("h125", 310.0)
	econ.record_contract_revenue(3200, "rescue", 15.0)
	var pilot := econ.staff.hire_staff("pilot", "Test Pilot", 0.9)
	assert_true(econ.staff.assign_to_aircraft(String(pilot["id"]), "h125", econ.fleet))

	var dmg := DamageTracker.new()
	dmg.record_rotor_strike("tail_rotor", 6.0)
	econ.apply_flight_damage("lama", dmg.get_summary())
	econ.settle_evening_ledger()

	assert_true(econ.save_to_path(SAVE_TEST_PATH))

	var loaded := CompanyEconomy.new()
	assert_true(loaded.load_from_path(SAVE_TEST_PATH))
	assert_eq(loaded.day_index, econ.day_index)
	assert_eq(loaded.balance_chf, econ.balance_chf)
	assert_almost_eq(float(loaded.reputation["rescue"]), float(econ.reputation["rescue"]), 0.01)
	assert_eq(int(loaded.upgrades["workshop"]), int(econ.upgrades["workshop"]))
	assert_true(loaded.fleet.is_owned("h125"))
	assert_eq(String(loaded.fleet.get_aircraft("h125")["assigned_rig"]), "side_hoist")
	assert_almost_eq(float(loaded.fleet.get_aircraft("h125")["fuel_kg"]), 310.0, 0.01)
	assert_eq(
		int(loaded.fleet.get_aircraft("lama")["grounded_days_remaining"]),
		int(econ.fleet.get_aircraft("lama")["grounded_days_remaining"])
	)
	assert_eq(loaded.staff.get_all_staff().size(), 1)
	assert_eq(loaded.ledger_history.size(), 1)


func test_no_hardcoded_brand_strings_in_business_scripts() -> void:
	var brand := BrandCatalog.load_default()
	var forbidden := [
		brand.company_name,
		brand.default_registration,
		brand.registration_secondary,
	]
	for id in FleetManager.ROSTER_ORDER:
		forbidden.append(brand.get_aircraft_name(id))
		forbidden.append(brand.get_registration(id))

	var files := [
		"res://scripts/business/hover_ceiling_calc.gd",
		"res://scripts/business/fleet_manager.gd",
		"res://scripts/business/staff_roster.gd",
		"res://scripts/business/company_economy.gd",
	]
	for path in files:
		var f := FileAccess.open(path, FileAccess.READ)
		assert_not_null(f, "Missing script: %s" % path)
		var text := f.get_as_text()
		f.close()
		for term in forbidden:
			assert_false(
				text.contains(term),
				"%s must not hardcode brand string '%s'" % [path, term]
			)
