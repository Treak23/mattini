class_name M5OpsCoordinator
extends RefCounted
## Static helpers for M5 career save/load, rush repair, heliport stage sync, and VFX/warnings.

const CAUTION_AUDIO_COOLDOWN_S := 8.0
const CAUTION_COOLDOWN_META := "_caution_audio_cooldowns"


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
	economy: CompanyEconomy, fleet_manager: FleetManager, aircraft_id: String,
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
			"ok": false, "cost_chf": cost_chf,
			"reason": "Insufficient funds for rush repair (CHF %d required)." % cost_chf,
		}
	economy.balance_chf -= cost_chf
	ship["grounded_days_remaining"] = 0
	ship["repair_progress_days"] = 0.0
	ship["skids_integrity"] = 100.0
	ship["airframe_integrity"] = 100.0
	ship["rotor_integrity"] = 100.0
	ship["wear_hours"] = 0.0
	return {"ok": true, "aircraft_id": aircraft_id, "cost_chf": cost_chf, "days_cleared": grounded}


static func get_career_save_summary(path: String) -> Dictionary:
	if path.is_empty() or not FileAccess.file_exists(path):
		return {"has_save": false}
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return {"has_save": false}
	var parsed: Variant = JSON.parse_string(file.get_as_text())
	file.close()
	if not (parsed is Dictionary):
		return {"has_save": false}
	var data := parsed as Dictionary
	var owned_count := 0
	var fleet_raw: Variant = data.get("fleet", {})
	var ships_raw: Variant = {}
	if fleet_raw is Dictionary:
		ships_raw = (fleet_raw as Dictionary).get("ships", {})
	if ships_raw is Dictionary:
		for ship_val in (ships_raw as Dictionary).values():
			if ship_val is Dictionary and bool((ship_val as Dictionary).get("owned", false)):
				owned_count += 1
	return {
		"has_save": true, "day_index": maxi(int(data.get("day_index", 1)), 1),
		"balance_chf": int(data.get("balance_chf", 0)),
		"owned_count": maxi(owned_count, 1), "aircraft_count": maxi(owned_count, 1),
	}


static func save_career(
	path: String, economy: CompanyEconomy, season_controller: SeasonController,
	tutorial_director: CareerTutorialDirector = null,
) -> bool:
	if path.is_empty() or economy == null:
		return false
	var dir_path := path.get_base_dir()
	if not dir_path.is_empty():
		DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(dir_path))
	var payload := economy.to_dict()
	if season_controller != null:
		payload["season_mode"] = season_controller.season_mode
	if tutorial_director != null:
		payload["tutorial"] = tutorial_director.to_dict()
	var file := FileAccess.open(path, FileAccess.WRITE)
	if file == null:
		push_error("M5OpsCoordinator: failed to open %s for writing" % path)
		return false
	file.store_string(JSON.stringify(payload, "\t"))
	file.close()
	return true


static func load_career(
	path: String, economy: CompanyEconomy, m4_bridge: M4OpsBridge, main: AirZermattMain,
) -> bool:
	if economy == null or path.is_empty() or not FileAccess.file_exists(path):
		return false
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return false
	var parsed: Variant = JSON.parse_string(file.get_as_text())
	file.close()
	if not (parsed is Dictionary) or not economy.from_dict(parsed as Dictionary):
		return false
	var data := parsed as Dictionary
	var saved_season := String(data.get("season_mode", SeasonController.MODE_AUTO_CAREER))
	if main != null and main.tutorial_director != null:
		var tut_raw: Variant = data.get("tutorial", {})
		if tut_raw is Dictionary and not (tut_raw as Dictionary).is_empty():
			main.tutorial_director.from_dict(tut_raw as Dictionary)
		else:
			main.tutorial_director.reset_guides()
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


static func reset_cockpit_warning_cooldowns(main: AirZermattMain) -> void:
	if main != null:
		main.set_meta(CAUTION_COOLDOWN_META, {"radar_sink": 0.0, "over_torque": 0.0})


static func _get_caution_cooldowns(main: AirZermattMain) -> Dictionary:
	if main == null:
		return {"radar_sink": 0.0, "over_torque": 0.0}
	if main.has_meta(CAUTION_COOLDOWN_META):
		var raw: Variant = main.get_meta(CAUTION_COOLDOWN_META)
		if raw is Dictionary:
			return raw as Dictionary
	var d := {"radar_sink": 0.0, "over_torque": 0.0}
	main.set_meta(CAUTION_COOLDOWN_META, d)
	return d


static func _extract_groundspeed_mps(main: AirZermattMain, tel: Dictionary) -> float:
	if tel.has("groundspeed_mps"):
		return maxf(float(tel.get("groundspeed_mps", 0.0)), 0.0)
	if tel.has("linear_velocity") and tel.get("linear_velocity") is Vector3:
		var lv := tel.get("linear_velocity") as Vector3
		return Vector2(lv.x, lv.z).length()
	if tel.has("heli_vel") and tel.get("heli_vel") is Vector3:
		var hv := tel.get("heli_vel") as Vector3
		return Vector2(hv.x, hv.z).length()
	if main != null and main.heli != null:
		return Vector2(main.heli.linear_velocity.x, main.heli.linear_velocity.z).length()
	return 0.0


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
	if bool(main.heli.get("pad_parked")):
		return
	if main.title_overlay != null and main.title_overlay.is_open():
		return
	if main.hq_overlay != null and main.hq_overlay.is_open():
		return
	if main.pause_menu != null and main.pause_menu.is_open():
		return
	if main.intro_sequence != null and main.intro_sequence.is_active:
		return

	var dt := maxf(delta, 0.0)
	var cds := _get_caution_cooldowns(main)
	cds["radar_sink"] = maxf(float(cds.get("radar_sink", 0.0)) - dt, 0.0)
	cds["over_torque"] = maxf(float(cds.get("over_torque", 0.0)) - dt, 0.0)

	var agl_m := float(tel.get("agl_m", 0.0))
	if agl_m < 1.5:
		return

	var vsi_mps := float(tel.get("vario_mps", 0.0))
	var torque_pct := float(tel.get("torque_pct", 0.0))
	var groundspeed_mps := _extract_groundspeed_mps(main, tel)

	var suppress_radar := (
		(groundspeed_mps > 9.0 and agl_m > 9.0)
		or vsi_mps > -5.5
		or agl_m > 15.0
	)
	var allow_radar := not suppress_radar and float(cds["radar_sink"]) <= 0.0
	var allow_torque := float(cds["over_torque"]) <= 0.0

	var warn_id := main.audio_synth.step_cockpit_warnings(
		dt,
		agl_m if allow_radar else 100.0,
		vsi_mps if allow_radar else 0.0,
		torque_pct if allow_torque else 0.0,
	)
	if warn_id == "radar_sink" and allow_radar:
		cds["radar_sink"] = CAUTION_AUDIO_COOLDOWN_S
		main.radio_audio_synth.play_caution_chime("radar_alt")
		if main.flight_hud != null:
			main.flight_hud.show_caution_banner("CAUTION: SINK RATE / LOW AGL", 3.0)
	elif warn_id == "over_torque" and allow_torque:
		cds["over_torque"] = CAUTION_AUDIO_COOLDOWN_S
		main.radio_audio_synth.play_caution_chime("over_torque")
		if main.flight_hud != null:
			main.flight_hud.show_caution_banner(
				"WARNING: OVER-TORQUE — REDUCE COLLECTIVE", 3.0
			)


static func step_mountain_name_overlay(main: AirZermattMain, delta: float) -> void:
	if main == null or main.mountain_name_overlay == null:
		return
	var jobs := (
		main.winch_controller.mission_spawner.jobs
		if main.winch_controller != null and main.winch_controller.mission_spawner != null
		else null
	)
	var vip_active := (
		jobs != null
		and jobs.status == ProvingJobs.JobStatus.ACTIVE
		and jobs.active_job == ProvingJobs.JobType.VIP_SIGHTSEEING
	)
	var vip_vps: Array = jobs.vip_viewpoints if vip_active else []
	var vip_idx: int = jobs.current_waypoint_idx if vip_active else 0
	main.mountain_name_overlay.set_vip_target_peaks(vip_vps, vip_idx, vip_active)

	var title_open := main.title_overlay != null and main.title_overlay.is_open()
	var hq_open := main.hq_overlay != null and main.hq_overlay.is_open()
	var pause_open := main.pause_menu != null and main.pause_menu.is_open()
	var photo_active := main.pause_menu != null and main.pause_menu.is_photo_mode
	var kb_open := main.kneeboard != null and main.kneeboard.is_open()
	var intro_active := main.intro_sequence != null and main.intro_sequence.is_active
	var modal_blocked := (
		title_open or hq_open or (pause_open and not photo_active) or kb_open or intro_active
	)
	var cam: Camera3D = main.camera_rig.camera if main.camera_rig != null else null
	if cam == null and main.get_viewport() != null:
		cam = main.get_viewport().get_camera_3d()
	var heli_pos: Vector3 = (
		main.heli.global_position
		if main.heli != null
		else (cam.global_position if cam != null else Vector3.ZERO)
	)
	main.mountain_name_overlay.update_view(delta, cam, heli_pos, modal_blocked)


static func step_rotor_wash_and_beacon(main: AirZermattMain, sim_time_s: float) -> void:
	if main == null:
		return
	_sync_passenger_metric(main)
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
	if main.tutorial_director != null:
		main.tutorial_director.reset_guides()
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


static func prepare_heli_for_flight(main: AirZermattMain, reset_winch: bool = true) -> void:
	if main == null:
		return
	reset_cockpit_warning_cooldowns(main)
	if main.camera_rig != null:
		main.camera_rig.set_crash_focus(false)
	if reset_winch and main.winch_controller != null:
		main.winch_controller.reset_active_job()
	if main.heli != null:
		if main.heli.has_method("set_pad_parked"):
			main.heli.call("set_pad_parked", false)
		var displaced := (
			main.heli.global_position.distance_to(main.heli.spawn_transform.origin) > 3.0
		)
		if main.heli.is_crashed or displaced:
			main.heli.reset_to_pad()
	if main.has_method("sync_modal_input_locks"):
		main.call("sync_modal_input_locks")


static func handle_quick_free_flight(
	main: AirZermattMain, aircraft_id: String, season_id: String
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
	prepare_heli_for_flight(main, true)
	if main.heli != null:
		HeliAirframeSwitcher.switch_heli_airframe(
			main.heli, aircraft_id, main.brand, FleetManager.DEFAULT_FUEL_FRACTION
		)
		if main.heli.has_method("set_rig_mass_kg"):
			main.heli.call("set_rig_mass_kg", 0.0)
		if main.heli.has_method("set_cabin_payload_mass_kg"):
			main.heli.call("set_cabin_payload_mass_kg", 0.0)
		main.heli.reset_to_pad()
		if main.audio_synth != null and main.heli.spec != null:
			main.audio_synth.set_aircraft_profile_from_spec(main.heli.spec)
	main.set_season(season_id)
	sync_stage_fleet(main, aircraft_id)
	release_stage_camera_if_idle(main)
	if main.has_method("sync_modal_input_locks"):
		main.call("sync_modal_input_locks")
	if main.m4_bridge != null:
		main.m4_bridge.sync_kneeboard_m4()
	main.transmit_radio_callout(
		"Free Flight cleared: %s (%s)." % [
			main.brand.get_aircraft_name(aircraft_id), main.get_active_season_id(),
		], 4.0, {"sender": "DISPATCH"},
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
		if main.heli.has_method("set_rig_mass_kg"):
			main.heli.call("set_rig_mass_kg", 0.0)
		if main.heli.has_method("set_cabin_payload_mass_kg"):
			main.heli.call("set_cabin_payload_mass_kg", 0.0)
		main.heli.reset_to_pad()
	main.show_title_start_screen(true)
	if main.has_method("sync_modal_input_locks"):
		main.call("sync_modal_input_locks")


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


static func sync_modal_input_locks(main: AirZermattMain) -> void:
	if main == null:
		return
	var title_open := main.title_overlay != null and main.title_overlay.is_open()
	var hq_open := main.hq_overlay != null and main.hq_overlay.is_open()
	var pause_open := main.pause_menu != null and main.pause_menu.is_open()
	var photo_active := main.pause_menu != null and main.pause_menu.is_photo_mode
	var title_or_hq_open := title_open or hq_open
	var any_modal_open := title_or_hq_open or (pause_open and not photo_active)

	if main.heli != null and main.heli.has_method("set_pad_parked"):
		var cur_parked := bool(main.heli.get("pad_parked"))
		var cur_freeze := bool(main.heli.get("freeze"))
		if cur_parked != title_or_hq_open or cur_freeze != title_or_hq_open:
			main.heli.call("set_pad_parked", title_or_hq_open)
	if main.winch_controller != null and main.winch_controller.has_method("set_input_locked"):
		if bool(main.winch_controller.get("input_locked")) != any_modal_open:
			main.winch_controller.call("set_input_locked", any_modal_open)
	if main.kneeboard != null and main.kneeboard.has_method("set_modal_blocked"):
		var cur_blocked := (
			bool(main.kneeboard.call("is_modal_blocked"))
			if main.kneeboard.has_method("is_modal_blocked") else false
		)
		if cur_blocked != title_or_hq_open:
			main.kneeboard.call("set_modal_blocked", title_or_hq_open)

	var dnc := main._get_active_day_night_controller()
	if dnc != null:
		if dnc.has_method("set_time_paused"):
			if bool(dnc.get("time_passing")) == any_modal_open:
				dnc.call("set_time_paused", any_modal_open)
		elif any_modal_open and not pause_open and not main._modal_paused_dnc:
			main._dnc_time_passing_before_modal = bool(dnc.get("time_passing"))
			dnc.set("time_passing", false)
			main._modal_paused_dnc = true
		elif (not any_modal_open or pause_open) and main._modal_paused_dnc:
			dnc.set("time_passing", main._dnc_time_passing_before_modal)
			main._modal_paused_dnc = false


static func _sync_passenger_metric(main: AirZermattMain) -> void:
	if main == null:
		return
	var mode_str := ""
	var score_pct := 0.0
	var jobs := (
		main.winch_controller.mission_spawner.jobs
		if main.winch_controller != null and main.winch_controller.mission_spawner != null
		else null
	)
	if jobs != null and jobs.status == ProvingJobs.JobStatus.ACTIVE:
		if jobs.active_job == ProvingJobs.JobType.VIP_SIGHTSEEING:
			mode_str = "vip_thrill"; score_pct = jobs.vip_thrill_score
		elif (
			jobs.active_job == ProvingJobs.JobType.SIDE_HOIST_RESCUE
			and jobs.stage in ["HOIST_PATIENT", "TRANSIT_TO_HOSPITAL"]
		):
			mode_str = "patient"; score_pct = jobs.comfort_score
	if main.flight_hud != null and main.flight_hud.has_method("set_passenger_metric"):
		main.flight_hud.call("set_passenger_metric", mode_str, score_pct)
	if main.kneeboard != null and main.kneeboard.has_method("set_passenger_metric"):
		main.kneeboard.call("set_passenger_metric", mode_str, score_pct)


static func sync_rig_and_contract_mass(
	main: AirZermattMain, rig_id: String, contract: Dictionary = {}
) -> void:
	if main == null or main.heli == null:
		return
	var rig_kg := HoverCeilingCalc.get_rig_mass_kg(rig_id)
	var cabin_payload_kg := _compute_cabin_payload_for_contract(contract)
	if main.heli.has_method("set_rig_mass_kg"):
		main.heli.call("set_rig_mass_kg", rig_kg)
	if main.heli.has_method("set_cabin_payload_mass_kg"):
		main.heli.call("set_cabin_payload_mass_kg", maxf(cabin_payload_kg, 0.0))


static func _is_rescue_capable(main: AirZermattMain, ai_routes: Dictionary) -> bool:
	if _is_side_hoist_owned(main):
		return true
	if main != null and main.fleet_manager != null and main.staff_roster != null:
		return M4PayloadBuilder.has_standby_rescue_capacity(
			main.fleet_manager, main.staff_roster, ai_routes
		)
	return false


static func _is_side_hoist_owned(main: AirZermattMain) -> bool:
	if main == null or main.fleet_manager == null:
		return false
	if main.fleet_manager.is_owned("bell429"):
		return true
	if main.shift_director != null and (
		main.shift_director.side_hoist_owned
		or main.shift_director.active_rig_id == ShiftContractBoard.RIG_SIDE_HOIST
	):
		return true
	for ac_id in main.fleet_manager.get_owned_aircraft_ids():
		var ship := main.fleet_manager.get_aircraft(ac_id)
		if String(ship.get("assigned_rig", "")) == ShiftContractBoard.RIG_SIDE_HOIST:
			return true
	var tut := main.tutorial_director
	if tut != null and tut.is_guide_completed("equip_side_hoist"):
		return true
	return false


static func _compute_cabin_payload_for_contract(contract: Dictionary) -> float:
	if contract.is_empty():
		return 0.0
	var job_type := int(contract.get("job_type", 0))
	if job_type in [ProvingJobs.JobType.VIP_SIGHTSEEING, ProvingJobs.JobType.HELI_SKI_DROP]:
		return float(contract.get("payload_kg", 0.0))
	return 0.0


static func start_night_emergency_scramble(
	bridge: M4OpsBridge,
	main: AirZermattMain,
	hour_of_day: float = 21.75
) -> Dictionary:
	if bridge == null or main == null or main.shift_director == null or main.fleet_manager == null:
		return {"ok": false, "reason": "Shift director unavailable."}
	if not _is_rescue_capable(main, bridge.ai_routes):
		return {"ok": false, "reason": "Night scramble requires Side Hoist or standby rescue crew."}
	var ac_id := main.fleet_manager.active_aircraft_id
	if not main.fleet_manager.is_airworthy(ac_id):
		ac_id = bridge._first_airworthy_aircraft_id()
	if ac_id.is_empty():
		return {"ok": false, "reason": "No airworthy aircraft available."}
	if main.hq_overlay != null and main.hq_overlay.is_open():
		main.hq_overlay.hide_overlay()
	if bridge.has_method("_disarm_helipad_auto_open"):
		bridge.call("_disarm_helipad_auto_open")
	bridge.release_stage_camera_if_idle()
	prepare_heli_for_flight(main, true)
	main.fleet_manager.select_aircraft(ac_id)
	main.fleet_manager.set_assigned_rig(ac_id, ShiftContractBoard.RIG_SIDE_HOIST)
	var ship := main.fleet_manager.get_aircraft(ac_id)
	var spec := main.fleet_manager.get_spec(ac_id)
	var fuel_cap := spec.fuel_capacity_kg if spec != null else 426.0
	var fuel_frac := clampf(
		float(ship.get("fuel_kg", fuel_cap * bridge.fuel_fraction_pref)) / maxf(fuel_cap, 1.0), 0.35, 1.0
	)
	bridge._switch_active_helicopter(ac_id, fuel_frac)
	M4PayloadBuilder.apply_rig_to_winch(main.winch_controller, ShiftContractBoard.RIG_SIDE_HOIST)
	if main.heli != null:
		main.heli.searchlight_enabled = true
		main.heli.strobes_enabled = true
	sync_rig_and_contract_mass(main, ShiftContractBoard.RIG_SIDE_HOIST)
	var res := main.shift_director.start_night_emergency_scramble(hour_of_day, {
		"day_index": main.economy.day_index, "aircraft_id": ac_id,
		"fuel_capacity_kg": fuel_cap, "fuel_kg": fuel_cap * fuel_frac,
		"airworthy_ship_count": main.fleet_manager.get_airworthy_aircraft_ids().size(),
		"standby_rescue_crew": M4PayloadBuilder.has_standby_rescue_capacity(
			main.fleet_manager, main.staff_roster, bridge.ai_routes
		),
		"reputations": main.economy.reputation, "heliport_pos": bridge._get_current_heliport_pos(),
		"landmarks": bridge._get_current_landmarks(), "heli_body": main.heli,
	})
	if bool(res.get("ok", false)):
		bridge._on_shift_clock_updated(float(res.get("clock_hours", hour_of_day)))
		if main.tutorial_director != null:
			main.tutorial_director.complete_welcome_hq_tour()
		main.sync_modal_input_locks()
		bridge.sync_kneeboard_m4()
		main.autosave_career()
	return res


static func open_mid_shift_turnaround(bridge: M4OpsBridge, main: AirZermattMain) -> void:
	if bridge == null or main == null or main.shift_director == null or main.hq_overlay == null:
		return
	bridge._disarm_helipad_auto_open()
	if not main.fleet_manager.is_airworthy(main.fleet_manager.active_aircraft_id):
		var fallback := bridge._first_airworthy_aircraft_id()
		if not fallback.is_empty():
			main.fleet_manager.select_aircraft(fallback)
	if main.heli != null and main.heli.spec != null:
		var cap := maxf(main.heli.spec.fuel_capacity_kg, 1.0)
		bridge.fuel_fraction_pref = clampf(main.heli.fuel_kg / cap, 0.15, 1.0)
		main.fleet_manager.set_fuel_kg(main.fleet_manager.active_aircraft_id, main.heli.fuel_kg)
	var board := main.shift_contract_board
	if board != null and board.get_available_contracts().is_empty():
		var seed_off := int(round(main.shift_director.shift_clock_hours * 100.0)) + 1
		board.generate_daily_manifest(
			main.economy.day_index, bridge._get_current_landmarks(), main.economy.reputation,
			bridge._get_current_heliport_pos(), 6, seed_off, main.get_active_season_id(),
		)
	bridge.sync_heliport_stage_fleet()
	var state := _build_hq_morning_state(bridge, main)
	state["is_mid_shift"] = true
	state["shift_clock_hours"] = main.shift_director.shift_clock_hours
	main.hq_overlay.show_morning_prep(state)
	bridge.apply_stage_camera_view(main.hq_overlay.get_active_tab())
	main.sync_modal_input_locks()
	bridge.sync_kneeboard_m4()


static func resume_live_shift_from_turnaround(
	bridge: M4OpsBridge, main: AirZermattMain, config: Dictionary,
) -> bool:
	if (
		bridge == null or main == null or main.shift_director == null
		or main.fleet_manager == null or main.shift_director.phase != ShiftDirector.Phase.LIVE_SHIFT
	):
		return false
	bridge._disarm_helipad_auto_open()
	if config.has("season_id") and not String(config.get("season_id", "")).is_empty():
		main.set_season(String(config["season_id"]))
	var prev_ac := main.fleet_manager.active_aircraft_id
	var ac_id := String(config.get("aircraft_id", prev_ac))
	if not main.fleet_manager.is_airworthy(ac_id):
		ac_id = bridge._first_airworthy_aircraft_id()
	if ac_id.is_empty():
		return false
	main.fleet_manager.select_aircraft(ac_id)
	main.shift_director.active_aircraft_id = ac_id
	var rig_id := String(config.get("rig_id", main.shift_director.active_rig_id))
	main.fleet_manager.set_assigned_rig(ac_id, rig_id)
	main.shift_director.active_rig_id = rig_id
	if rig_id == ShiftContractBoard.RIG_SIDE_HOIST:
		main.shift_director.side_hoist_owned = true
	var fuel_frac := clampf(float(config.get("fuel_fraction", bridge.fuel_fraction_pref)), 0.15, 1.0)
	bridge.fuel_fraction_pref = fuel_frac
	var spec := main.fleet_manager.get_spec(ac_id)
	var fuel_cap := spec.fuel_capacity_kg if spec != null else 426.0
	var fuel_kg := fuel_cap * fuel_frac
	main.fleet_manager.set_fuel_kg(ac_id, fuel_kg)
	main.shift_director.active_fuel_capacity_kg = fuel_cap
	main.shift_director.active_fuel_kg = fuel_kg
	var cfg_routes: Variant = config.get("ai_routes", {})
	if cfg_routes is Dictionary:
		for key in (cfg_routes as Dictionary).keys():
			bridge.ai_routes[String(key)] = String((cfg_routes as Dictionary)[key])
	bridge.ai_routes[ac_id] = "none"
	main.shift_director.standby_rescue_crew = M4PayloadBuilder.has_standby_rescue_capacity(
		main.fleet_manager, main.staff_roster, bridge.ai_routes
	)
	main.shift_director.standby_crew_label = M4PayloadBuilder.get_standby_crew_label(
		main.fleet_manager, main.staff_roster, bridge.ai_routes, main.brand
	)
	var current_active := main.shift_director.get_active_contract()
	var current_cid := String(current_active.get("contract_id", ""))
	var req_cid := String(config.get("selected_contract_id", bridge.selected_initial_contract_id))
	var keeping := not current_cid.is_empty() and (req_cid.is_empty() or req_cid == current_cid)
	prepare_heli_for_flight(main, not keeping)
	var cur_id := main.heli.spec.id if (main.heli != null and main.heli.spec != null) else ""
	if main.heli != null and (ac_id != prev_ac or cur_id != ac_id):
		bridge._switch_active_helicopter(ac_id, fuel_frac)
	elif main.heli != null and main.heli.spec != null:
		main.heli.fuel_kg = fuel_kg
		main.heli.mass = main.heli.spec.get_default_payload_mass_kg(fuel_frac)
	M4PayloadBuilder.apply_rig_to_winch(main.winch_controller, rig_id)
	var next_c := _pick_turnaround_contract(
		bridge, main, keeping, current_active, current_cid, req_cid, rig_id
	)
	if main.hq_overlay != null and main.hq_overlay.is_open():
		main.hq_overlay.hide_overlay()
	bridge.release_stage_camera_if_idle()
	bridge.selected_initial_contract_id = ""
	sync_rig_and_contract_mass(main, rig_id, next_c)
	bridge.sync_heliport_stage_fleet()
	bridge._launch_configured_ai_sorties()
	bridge.sync_kneeboard_m4()
	main.sync_modal_input_locks()
	main.autosave_career()
	return true


static func _pick_turnaround_contract(
	bridge: M4OpsBridge, main: AirZermattMain, keeping_current: bool,
	current_active: Dictionary, current_cid: String, req_cid: String, rig_id: String,
) -> Dictionary:
	if keeping_current:
		return current_active
	var cand: Dictionary = {}
	if not req_cid.is_empty() and main.shift_contract_board != null:
		var found := main.shift_contract_board.get_contract_by_id(req_cid)
		var found_st := String(found.get("status", ShiftContractBoard.STATUS_AVAILABLE))
		if not found.is_empty() and found_st == ShiftContractBoard.STATUS_AVAILABLE:
			cand = found
	if cand.is_empty():
		cand = bridge._pick_initial_contract_for_rig(rig_id)
	if cand.is_empty():
		return current_active
	if not current_cid.is_empty() and main.shift_contract_board != null:
		main.shift_contract_board.mark_contract_status(current_cid, ShiftContractBoard.STATUS_AVAILABLE)
	return main.shift_director.activate_contract(cand)


static func step_helipad_auto_open(
	bridge: M4OpsBridge,
	main: AirZermattMain,
	dt: float,
	telemetry: Dictionary = {},
) -> void:
	if bridge == null or main == null or main.shift_director == null or main.heli == null:
		if bridge != null:
			bridge._disarm_helipad_auto_open()
		return
	var modal_blocked := (
		main.shift_director.phase != ShiftDirector.Phase.LIVE_SHIFT
		or (main.title_overlay != null and main.title_overlay.is_open())
		or (main.hq_overlay != null and main.hq_overlay.is_open())
		or (main.pause_menu != null and main.pause_menu.is_open())
		or (main.intro_sequence != null and main.intro_sequence.is_active)
	)
	var crashed := bool(telemetry.get("is_crashed", main.heli.is_crashed))
	if modal_blocked or crashed:
		bridge._disarm_helipad_auto_open()
		return
	if main.kneeboard != null and main.kneeboard.is_open():
		bridge._helipad_settled_s = 0.0
		return

	var heli_pos := main.heli.global_position
	var pos_val: Variant = telemetry.get("position", telemetry.get("heli_pos", null))
	if pos_val is Vector3:
		heli_pos = pos_val as Vector3
	var pad_pos := bridge._get_current_heliport_pos()
	var horiz := Vector2(heli_pos.x - pad_pos.x, heli_pos.z - pad_pos.z).length()

	if horiz > 140.0:
		bridge._helipad_auto_open_armed = true
		bridge._helipad_settled_s = 0.0
		return
	if not bridge._helipad_auto_open_armed:
		bridge._helipad_settled_s = 0.0
		return

	var agl_m := float(telemetry.get("agl_m", main.heli.agl_m))
	var vsi_mps := float(telemetry.get("vario_mps", telemetry.get("vsi_mps", main.heli.vario_mps)))
	var groundspeed_mps := _extract_groundspeed_mps(main, telemetry)
	var has_cargo := _is_cargo_hooked(main, telemetry)
	var settled := (
		horiz <= 24.0
		and agl_m <= 0.85
		and groundspeed_mps <= 0.9
		and absf(vsi_mps) <= 0.7
		and not has_cargo
	)
	if settled:
		bridge._helipad_settled_s += maxf(dt, 0.0)
		if bridge._helipad_settled_s >= 0.65:
			bridge._disarm_helipad_auto_open()
			bridge.open_hq_operations()
	else:
		bridge._helipad_settled_s = 0.0


static func _is_cargo_hooked(main: AirZermattMain, telemetry: Dictionary) -> bool:
	if bool(telemetry.get("load_hooked", false)):
		return true
	if main == null or main.winch_controller == null:
		return false
	if main.winch_controller.active_rig != null and main.winch_controller.active_rig.has_load():
		return true
	if (
		main.winch_controller.mission_spawner != null
		and main.winch_controller.mission_spawner.jobs != null
		and main.winch_controller.mission_spawner.jobs.status == ProvingJobs.JobStatus.ACTIVE
		and main.winch_controller.mission_spawner.jobs.load_hooked
	):
		return true
	return false


static func _build_hq_morning_state(bridge: M4OpsBridge, main: AirZermattMain) -> Dictionary:
	var wf := (
		main.stylized_world.wind_field
		if main.active_world_name == AirZermattMain.WORLD_STYLIZED and main.stylized_world != null
		else (main.proving_ground.wind_field if main.proving_ground != null else WindField.new())
	)
	var pad_pos := bridge._get_current_heliport_pos()
	var wind_vec := wf.sample_wind(pad_pos, 0.0) if wf != null else Vector3.ZERO
	var contracts: Array = []
	var is_live_shift := (
		main.shift_director != null
		and main.shift_director.phase == ShiftDirector.Phase.LIVE_SHIFT
	)
	if main.shift_contract_board != null:
		if is_live_shift:
			for c in main.shift_contract_board.get_contracts():
				var st := String(c.get("status", ShiftContractBoard.STATUS_AVAILABLE))
				if st in [ShiftContractBoard.STATUS_AVAILABLE, ShiftContractBoard.STATUS_ACTIVE]:
					contracts.append(c)
		else:
			contracts = main.shift_contract_board.get_contracts()
	var season_mode := (
		main.season_controller.season_mode
		if main.season_controller != null
		else SeasonController.MODE_AUTO_CAREER
	)
	var state := M4PayloadBuilder.build_hq_morning_state(
		main.economy,
		main.fleet_manager,
		main.staff_roster,
		bridge.ai_routes,
		bridge.fuel_fraction_pref,
		wind_vec,
		contracts,
		season_mode,
	)
	if is_live_shift:
		state["is_mid_shift"] = true
		state["shift_clock_hours"] = main.shift_director.shift_clock_hours
		state["selected_rig_id"] = main.shift_director.active_rig_id
		if main.shift_director.has_active_contract():
			var act := main.shift_director.get_active_contract()
			state["selected_contract_id"] = String(act.get("contract_id", ""))
	state["rescue_capable"] = _is_rescue_capable(main, bridge.ai_routes)
	if main.tutorial_director != null:
		state["tutorial_completed"] = main.tutorial_director.completed_guides.duplicate(true)
	return state


static func _handle_live_shift_crash(bridge: M4OpsBridge, main: AirZermattMain) -> void:
	var dmg_summary := M4PayloadBuilder.collect_crash_damage_summary(main.winch_controller)
	var active_ac := main.fleet_manager.active_aircraft_id
	var fleet_dmg := main.economy.apply_flight_damage(active_ac, dmg_summary)
	var crash_res := main.shift_director.on_helicopter_crashed(dmg_summary)
	if String(crash_res.get("recovery_action", "")) == "end_shift_no_airworthy_ship":
		bridge.sync_heliport_stage_fleet()
		main.transmit_radio_callout(
			"AIRCRAFT GROUNDED — No airworthy ships left; Evening Ledger opened.",
			6.0, {"sender": "DISPATCH", "priority": "emergency"},
		)
		return
	var next_ac := bridge._first_airworthy_aircraft_id()
	if not next_ac.is_empty():
		main.fleet_manager.select_aircraft(next_ac)
		bridge.ai_routes[next_ac] = "none"
		if bridge.active_ai_sorties.has(next_ac) and main.ai_fleet != null:
			main.ai_fleet.cancel_sortie(String(bridge.active_ai_sorties[next_ac]))
			bridge.active_ai_sorties.erase(next_ac)
		var ship := main.fleet_manager.get_aircraft(next_ac)
		var spec := main.fleet_manager.get_spec(next_ac)
		var cap := spec.fuel_capacity_kg if spec != null else 426.0
		var frac := clampf(float(ship.get("fuel_kg", cap * 0.65)) / cap, 0.15, 1.0)
		bridge._switch_active_helicopter(next_ac, frac)
		main.shift_director.active_aircraft_id = next_ac
		main.transmit_radio_callout(
			"AIRCRAFT GROUNDED (%d d) — Press R / Reset to fly %s." % [
				int(fleet_dmg.get("grounded_days_remaining", 2)), main.brand.get_registration(next_ac),
			], 8.0, {"sender": "DISPATCH", "priority": "caution"},
		)
	bridge.sync_heliport_stage_fleet()
	bridge.sync_kneeboard_m4()


static func _on_rescue_pager_triggered(
	main: AirZermattMain, interrupt: Dictionary, ai_routes: Dictionary
) -> void:
	if main.kneeboard == null:
		return
	var ui_irq := interrupt.duplicate(true)
	ui_irq["has_standby_crew"] = M4PayloadBuilder.has_standby_rescue_capacity(
		main.fleet_manager, main.staff_roster, ai_routes
	)
	ui_irq["seconds_remaining"] = float(interrupt.get("remaining_s", 90.0))
	if main.kneeboard.m4_extension != null:
		main.kneeboard.m4_extension.set_rescue_interrupt(ui_irq)
	main.transmit_radio_callout(
		"EMERGENCY PAGER: %s — Open Kneeboard to Divert or Dispatch AI!"
		% String(interrupt.get("site_name", "Alpine Sector")), 6.0,
		{
			"sender": "DISPATCH", "priority": "emergency", "pager_alert": true,
			"target_pos": interrupt.get("target_pos", Vector3.ZERO),
			"target_label": String(interrupt.get("site_name", "Rescue Site")),
			"action_id": "rescue_divert", "action_label": "Divert",
		},
	)


static func sync_vhf_clock(main: AirZermattMain) -> void:
	if main == null or main.vhf_radio == null:
		return
	if main.shift_director != null and main.shift_director.phase == ShiftDirector.Phase.LIVE_SHIFT:
		main.vhf_radio.current_clock_hours = main.shift_director.shift_clock_hours
	elif (
		main.active_world_name == AirZermattMain.WORLD_STYLIZED
		and main.stylized_world != null and main.stylized_world.day_night_controller != null
	):
		main.vhf_radio.current_clock_hours = main.stylized_world.day_night_controller.time_of_day_hours
