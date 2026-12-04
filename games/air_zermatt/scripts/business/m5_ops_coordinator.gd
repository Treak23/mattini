class_name M5OpsCoordinator
extends RefCounted
## Static helpers for M5 career save/load, rush repair, heliport stage sync, and VFX/warnings.


static func build_fleet_stage_dict(fleet_manager: FleetManager) -> Dictionary:
	var out := {}
	if fleet_manager == null:
		return out
	for ac_id in FleetManager.ROSTER_ORDER:
		var item := fleet_manager.get_aircraft(ac_id)
		out[ac_id] = {
			"owned": bool(item.get("owned", false)),
			"grounded_days_remaining": int(item.get("grounded_days_remaining", 0)),
			"airworthy": fleet_manager.is_airworthy(ac_id),
			"purchasable": fleet_manager.is_purchasable(ac_id),
			"purchase_cost_chf": int(item.get("purchase_price_chf", 0)),
			"wear_hours": float(item.get("wear_hours", 0.0)),
			"assigned_rig": String(item.get("assigned_rig", "belly_hook")),
		}
	return out


static func rush_repair_aircraft(
	economy: CompanyEconomy,
	fleet_manager: FleetManager,
	aircraft_id: String,
	cost_per_day_chf: int = HqShiftOverlay.RUSH_REPAIR_DAY_COST_CHF,
) -> Dictionary:
	if economy == null or fleet_manager == null:
		return {"ok": false, "reason": "Economy or fleet manager unavailable."}
	var ship := fleet_manager.get_aircraft(aircraft_id)
	if ship.is_empty() or not bool(ship.get("owned", false)):
		return {"ok": false, "reason": "Aircraft is not owned."}
	var grounded := int(ship.get("grounded_days_remaining", 0))
	if grounded <= 0:
		return {"ok": false, "reason": "Aircraft is already airworthy."}
	var cost_chf := grounded * maxi(cost_per_day_chf, 0)
	if economy.balance_chf < cost_chf:
		return {
			"ok": false,
			"reason": "Insufficient funds for rush repair (CHF %d required)." % cost_chf,
			"cost_chf": cost_chf,
		}
	economy.balance_chf -= cost_chf
	ship["grounded_days_remaining"] = 0
	ship["repair_progress_days"] = 0.0
	ship["skids_integrity"] = 100.0
	ship["airframe_integrity"] = 100.0
	ship["rotor_integrity"] = 100.0
	ship["wear_hours"] = 0.0
	return {
		"ok": true,
		"aircraft_id": aircraft_id,
		"cost_chf": cost_chf,
		"days_cleared": grounded,
	}


static func get_career_save_summary(path: String) -> Dictionary:
	if path.is_empty() or not FileAccess.file_exists(path):
		return {"has_save": false}
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return {"has_save": false}
	var text := file.get_as_text()
	file.close()
	var parsed: Variant = JSON.parse_string(text)
	if not (parsed is Dictionary):
		return {"has_save": false}
	var data := parsed as Dictionary
	var owned_count := 0
	var fleet_raw: Variant = data.get("fleet", {})
	if fleet_raw is Dictionary:
		var ships_raw: Variant = (fleet_raw as Dictionary).get("ships", {})
		if ships_raw is Dictionary:
			for ship_val in (ships_raw as Dictionary).values():
				if ship_val is Dictionary and bool((ship_val as Dictionary).get("owned", false)):
					owned_count += 1
	return {
		"has_save": true,
		"day_index": maxi(int(data.get("day_index", 1)), 1),
		"balance_chf": int(data.get("balance_chf", 0)),
		"owned_count": maxi(owned_count, 1),
		"aircraft_count": maxi(owned_count, 1),
	}


static func save_career(
	path: String,
	economy: CompanyEconomy,
	season_controller: SeasonController,
) -> bool:
	if path.is_empty() or economy == null:
		return false
	var dir_path := path.get_base_dir()
	if not dir_path.is_empty():
		DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(dir_path))
	var payload := economy.to_dict()
	if season_controller != null:
		payload["season_mode"] = season_controller.season_mode
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		push_error("M5OpsCoordinator: failed to open %s for writing" % path)
		return false
	file.store_string(JSON.stringify(payload, "\t"))
	file.close()
	return true


static func load_career(
	path: String,
	economy: CompanyEconomy,
	m4_bridge: M4OpsBridge,
	main: AirZermattMain,
) -> bool:
	if economy == null or path.is_empty() or not FileAccess.file_exists(path):
		return false
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return false
	var text := file.get_as_text()
	file.close()
	var parsed: Variant = JSON.parse_string(text)
	if not (parsed is Dictionary):
		return false
	var data := parsed as Dictionary
	if not economy.from_dict(data):
		return false
	var saved_season := String(data.get("season_mode", SeasonController.MODE_AUTO_CAREER))
	if m4_bridge != null:
		m4_bridge.sync_after_career_load()
	if main != null:
		main.set_season(saved_season)
	return true


static func sync_stage_fleet(main: AirZermattMain, active_override: String = "") -> void:
	if main == null or main.heliport_ops_stage == null or main.fleet_manager == null:
		return
	var active_id := active_override
	if active_id.is_empty():
		if main.heli != null and main.heli.spec != null and not main.heli.spec.id.is_empty():
			active_id = main.heli.spec.id
		else:
			active_id = main.fleet_manager.active_aircraft_id
	main.heliport_ops_stage.update_parked_fleet(
		build_fleet_stage_dict(main.fleet_manager),
		active_id,
	)


static func apply_stage_camera(main: AirZermattMain, view_id: String) -> void:
	if main == null or main.camera_rig == null or main.heliport_ops_stage == null:
		return
	var cam_data := main.heliport_ops_stage.get_stage_camera_transform(view_id)
	var xf: Transform3D = cam_data.get("transform", Transform3D.IDENTITY)
	var fov: float = float(cam_data.get("fov", 58.0))
	main.camera_rig.set_stage_override(true, xf, fov)


static func release_stage_camera_if_idle(main: AirZermattMain) -> void:
	if main == null or main.camera_rig == null:
		return
	var title_open := main.title_overlay != null and main.title_overlay.is_open()
	var hq_open := main.hq_overlay != null and main.hq_overlay.is_open()
	if not title_open and not hq_open:
		main.camera_rig.set_stage_override(false)


static func step_cockpit_warnings(main: AirZermattMain, delta: float, tel: Dictionary) -> void:
	if (
		main == null
		or main.heli == null
		or main.heli.is_crashed
		or main.audio_synth == null
		or main.radio_audio_synth == null
		or tel.is_empty()
	):
		return
	if main.get_tree() != null and main.get_tree().paused:
		return
	var warn_id := main.audio_synth.step_cockpit_warnings(
		delta,
		float(tel.get("agl_m", 0.0)),
		float(tel.get("vario_mps", 0.0)),
		float(tel.get("torque_pct", 0.0)),
	)
	if warn_id == "radar_sink":
		main.radio_audio_synth.play_caution_chime("radar_alt")
	elif warn_id == "over_torque":
		main.radio_audio_synth.play_caution_chime("over_torque")


static func step_rotor_wash_and_beacon(main: AirZermattMain, sim_time_s: float) -> void:
	if main == null:
		return
	if main.rotor_wash_vfx != null and main.season_controller != null:
		main.rotor_wash_vfx.set_snowline_elevation(main.season_controller.snowline_elevation_m)
		if main.heli != null:
			var ground_y := main.heli.global_position.y - maxf(main.heli.agl_m, 0.0)
			main.rotor_wash_vfx.is_snow = (
				main.season_controller.winter_amount > 0.001
				and ground_y >= main.season_controller.snowline_elevation_m
			)
	if main.site_approach_beacon == null:
		return
	var jobs := (
		main.winch_controller.mission_spawner.jobs
		if main.winch_controller != null and main.winch_controller.mission_spawner != null
		else null
	)
	var active_pos := Vector3.ZERO
	var show_beacon := false
	if jobs != null and jobs.status == ProvingJobs.JobStatus.ACTIVE:
		show_beacon = true
		match jobs.active_job:
			ProvingJobs.JobType.HUT_SUPPLY:
				active_pos = jobs.hut_pad_pos
			ProvingJobs.JobType.CONSTRUCTION_LONGLINE:
				active_pos = jobs.construction_collar_pos
			ProvingJobs.JobType.SIDE_HOIST_RESCUE:
				active_pos = jobs.rescue_cliff_pos
			ProvingJobs.JobType.HELI_SKI_DROP:
				active_pos = jobs.heli_ski_drop_pos
			ProvingJobs.JobType.AVALANCHE_CONTROL:
				active_pos = jobs.avalanche_blast_pos
			_:
				active_pos = jobs.get_active_target_position()
	elif (
		main.rescue_interrupt_controller != null
		and main.rescue_interrupt_controller.has_active_interrupt()
	):
		show_beacon = true
		var irq := main.rescue_interrupt_controller.get_active_interrupt()
		active_pos = irq.get("target_pos", ProvingGroundBuilder.CLIFF_LEDGE_POS)

	main.site_approach_beacon.set_beacon_active(show_beacon)
	if show_beacon:
		main.site_approach_beacon.global_position = active_pos
		var wf: WindField = null
		if main.active_world_name == AirZermattMain.WORLD_STYLIZED and main.stylized_world != null:
			wf = main.stylized_world.wind_field
		elif main.proving_ground != null:
			wf = main.proving_ground.wind_field
		if wf != null:
			var gust_mult := (
				main.season_controller.wind_gust_mult
				if main.season_controller != null
				else 1.0
			)
			main.site_approach_beacon.set_wind_vector(
				wf.sample_wind(active_pos, sim_time_s) * gust_mult
			)


static func reset_career_state(bridge: M4OpsBridge, main: AirZermattMain) -> void:
	if bridge != null:
		bridge.ai_routes.clear()
		bridge.active_ai_sorties.clear()
		bridge.fuel_fraction_pref = 0.65
		bridge.selected_initial_contract_id = ""
		bridge.last_shift_ledger.clear()
		bridge.last_evening_ui_ledger.clear()
	if main == null:
		return
	if main.ai_fleet != null:
		main.ai_fleet.clear_all_sorties()
	if main.economy != null:
		main.economy.reset_career()
	if main.winch_controller != null:
		main.winch_controller.reset_active_job()
	if main.fleet_manager != null and bridge != null:
		bridge._switch_active_helicopter(
			main.fleet_manager.active_aircraft_id,
			FleetManager.DEFAULT_FUEL_FRACTION,
		)
	sync_stage_fleet(main)
	if bridge != null:
		bridge.sync_kneeboard_m4()


static func sync_after_career_load(bridge: M4OpsBridge, main: AirZermattMain) -> void:
	if bridge != null:
		bridge.ai_routes.clear()
		bridge.active_ai_sorties.clear()
		bridge.selected_initial_contract_id = ""
		bridge.last_shift_ledger.clear()
		bridge.last_evening_ui_ledger.clear()
	if main == null:
		return
	if main.ai_fleet != null:
		main.ai_fleet.clear_all_sorties()
	if main.fleet_manager != null and bridge != null:
		var ac_id := main.fleet_manager.active_aircraft_id
		if not main.fleet_manager.is_airworthy(ac_id):
			var fallback := bridge._first_airworthy_aircraft_id()
			if not fallback.is_empty():
				main.fleet_manager.select_aircraft(fallback)
				ac_id = fallback
		var ship := main.fleet_manager.get_aircraft(ac_id)
		var spec := main.fleet_manager.get_spec(ac_id)
		var cap := spec.fuel_capacity_kg if spec != null else 426.0
		var frac := clampf(float(ship.get("fuel_kg", cap * 0.65)) / maxf(cap, 1.0), 0.15, 1.0)
		bridge.fuel_fraction_pref = frac
		bridge._switch_active_helicopter(ac_id, frac)
	sync_stage_fleet(main)
	if bridge != null:
		bridge.sync_kneeboard_m4()


static func handle_quick_free_flight(
	main: AirZermattMain,
	aircraft_id: String,
	season_id: String,
) -> void:
	if main == null:
		return
	if main.title_overlay != null:
		main.title_overlay.hide_title_screen()
	if main.hq_overlay != null and main.hq_overlay.is_open():
		main.hq_overlay.hide_overlay()
	if main.ai_fleet != null:
		main.ai_fleet.clear_all_sorties()
	if main.m4_bridge != null:
		main.m4_bridge.active_ai_sorties.clear()
	if main.shift_director != null:
		main.shift_director.enter_free_flight()
	if main.winch_controller != null:
		main.winch_controller.reset_active_job()
	if main.heli != null:
		if main.heli.is_crashed:
			main.heli.reset_to_pad()
		HeliAirframeSwitcher.switch_heli_airframe(
			main.heli, aircraft_id, main.brand, FleetManager.DEFAULT_FUEL_FRACTION
		)
		main.heli.reset_to_pad()
		if main.audio_synth != null and main.heli.spec != null:
			main.audio_synth.set_aircraft_profile_from_spec(main.heli.spec)
	main.set_season(season_id)
	sync_stage_fleet(main, aircraft_id)
	release_stage_camera_if_idle(main)
	if main.m4_bridge != null:
		main.m4_bridge.sync_kneeboard_m4()
	main.transmit_radio_callout(
		"Free Flight cleared: %s (%s)." % [
			main.brand.get_aircraft_name(aircraft_id),
			main.get_active_season_id(),
		],
		4.0,
		{"sender": "DISPATCH"},
	)


static func handle_return_to_main_menu(main: AirZermattMain) -> void:
	if main == null:
		return
	if main.hq_overlay != null and main.hq_overlay.is_open():
		main.hq_overlay.hide_overlay()
	if main.kneeboard != null and main.kneeboard.is_open():
		main.kneeboard.close_tablet()
	if main.ai_fleet != null:
		main.ai_fleet.clear_all_sorties()
	if main.m4_bridge != null:
		main.m4_bridge.active_ai_sorties.clear()
	if main.winch_controller != null:
		main.winch_controller.reset_active_job()
	if main.shift_director != null:
		main.shift_director.enter_free_flight()
	if main.heli != null:
		main.heli.reset_to_pad()
	main.show_title_start_screen(true)


static func handle_start_career(main: AirZermattMain, load_existing: bool) -> void:
	if main == null:
		return
	if main.title_overlay != null:
		main.title_overlay.hide_title_screen()
	if not load_existing or not main.load_career():
		if main.m4_bridge != null:
			main.m4_bridge.reset_career_state()
		main.set_season(SeasonController.MODE_AUTO_CAREER)
	main.open_morning_hq_prep()


static func sync_vhf_clock(main: AirZermattMain) -> void:
	if main == null or main.vhf_radio == null:
		return
	if main.shift_director != null and main.shift_director.phase == ShiftDirector.Phase.LIVE_SHIFT:
		main.vhf_radio.current_clock_hours = main.shift_director.shift_clock_hours
	elif (
		main.active_world_name == AirZermattMain.WORLD_STYLIZED
		and main.stylized_world != null
		and main.stylized_world.day_night_controller != null
	):
		main.vhf_radio.current_clock_hours = main.stylized_world.day_night_controller.time_of_day_hours
