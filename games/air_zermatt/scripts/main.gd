class_name AirZermattMain
extends Node3D
## Main entry scene supporting Stylized Zermatt Valley (M3) and Proving Ground (M1-M2).

signal world_switch_requested(active_world: String)

const PROVING_GROUND_SCENE := preload("res://scenes/proving_ground.tscn")
const H125_SCENE := preload("res://scenes/helicopters/h125.tscn")
const WORLD_STYLIZED := "stylized_zermatt"
const WORLD_PROVING_GROUND := "proving_ground"

@export var manifest_path: String = "res://assets/generated/manifest.json"
@export var verify_manifest_hashes: bool = false

var world_config: AzWorldConfig
var brand: BrandCatalog
var proving_ground: ProvingGroundBuilder
var stylized_world: StylizedWorldLoader
var heli: HeliBody
var camera_rig: CameraRig
var flight_hud: FlightHudOverlay
var instruments: CockpitInstruments
var kneeboard: KneeboardTablet
var pause_menu: PauseMenu
var audio_synth: HeliAudioSynth
var music_player: MusicPlayer
var intro_sequence: IntroSequence
var winch_controller: WinchController
var economy: CompanyEconomy
var fleet_manager: FleetManager
var staff_roster: StaffRoster
var shift_director: ShiftDirector
var shift_contract_board: ShiftContractBoard
var rescue_interrupt_controller: RescueInterruptController
var ai_fleet: AIFleetSpline
var hq_overlay: HqShiftOverlay
var m4_bridge: M4OpsBridge
var active_world_name: String = WORLD_PROVING_GROUND
var has_stylized_manifest: bool = false


func _enter_tree() -> void:
	SteamControllerMapper.install()


func _ready() -> void:
	brand = BrandCatalog.load_default()
	world_config = AzWorldConfig.load_default()

	heli = get_node_or_null("AirbusH125") as HeliBody
	if heli == null:
		heli = H125_SCENE.instantiate() as HeliBody
		heli.name = "AirbusH125"
		add_child(heli)

	instruments = CockpitInstruments.new()
	instruments.name = "CockpitInstruments"
	instruments.setup_on_helicopter(heli)

	camera_rig = get_node_or_null("CameraRig") as CameraRig
	if camera_rig == null:
		camera_rig = CameraRig.new()
		camera_rig.name = "CameraRig"
		add_child(camera_rig)
	camera_rig.target_heli = heli
	if not camera_rig.cockpit_interact_hit.is_connected(_on_cockpit_interact_hit):
		camera_rig.cockpit_interact_hit.connect(_on_cockpit_interact_hit)

	flight_hud = get_node_or_null("FlightHudOverlay") as FlightHudOverlay
	if flight_hud == null:
		flight_hud = FlightHudOverlay.new()
		flight_hud.name = "FlightHudOverlay"
		add_child(flight_hud)
	flight_hud.setup(heli, camera_rig)

	kneeboard = get_node_or_null("KneeboardTablet") as KneeboardTablet
	if kneeboard == null:
		kneeboard = KneeboardTablet.new()
		kneeboard.name = "KneeboardTablet"
		kneeboard.brand = brand
		add_child(kneeboard)
	kneeboard.target_heli = heli
	if not kneeboard.world_switch_requested.is_connected(toggle_world):
		kneeboard.world_switch_requested.connect(toggle_world)

	HeliAudioSynth.ensure_audio_buses()
	audio_synth = get_node_or_null("HeliAudioSynth") as HeliAudioSynth
	if audio_synth == null:
		audio_synth = HeliAudioSynth.new()
		audio_synth.name = "HeliAudioSynth"
		add_child(audio_synth)
	audio_synth.target_heli = heli

	music_player = get_node_or_null("MusicPlayer") as MusicPlayer
	if music_player == null:
		music_player = MusicPlayer.new()
		music_player.name = "MusicPlayer"
		add_child(music_player)

	winch_controller = get_node_or_null("WinchController") as WinchController
	if winch_controller == null:
		winch_controller = WinchController.new()
		winch_controller.name = "WinchController"
		add_child(winch_controller)
	winch_controller.setup(heli, camera_rig, kneeboard, WindField.new(), Callable())
	if kneeboard.job_dispatch_requested.is_connected(winch_controller.dispatch_job):
		kneeboard.job_dispatch_requested.disconnect(winch_controller.dispatch_job)
	if not kneeboard.job_dispatch_requested.is_connected(_on_kneeboard_job_dispatch_requested):
		kneeboard.job_dispatch_requested.connect(_on_kneeboard_job_dispatch_requested)

	_init_m4_systems()

	heli.sas_changed.connect(_on_sas_changed)
	heli.searchlight_changed.connect(_on_searchlight_changed)
	heli.strobes_changed.connect(_on_strobes_changed)
	heli.hoist_power_changed.connect(_on_hoist_power_changed)
	heli.nvg_changed.connect(_on_nvg_changed)
	heli.jettison_triggered.connect(_on_jettison_triggered)
	heli.heli_crashed.connect(_on_heli_crashed)
	heli.heli_reset.connect(_on_heli_reset)

	pause_menu = get_node_or_null("PauseMenu") as PauseMenu
	if pause_menu == null:
		pause_menu = PauseMenu.new()
		pause_menu.name = "PauseMenu"
		add_child(pause_menu)
	_wire_pause_menu()

	has_stylized_manifest = _try_init_stylized_world()
	if has_stylized_manifest:
		switch_to_world(WORLD_STYLIZED)
	else:
		switch_to_world(WORLD_PROVING_GROUND)

	var steam_mapper := SteamControllerMapper.get_instance()
	if steam_mapper != null and not steam_mapper.lizard_mode_hint_changed.is_connected(
		_on_lizard_mode_hint_changed
	):
		steam_mapper.lizard_mode_hint_changed.connect(_on_lizard_mode_hint_changed)
	_sync_lizard_mode_callout()

	intro_sequence = get_node_or_null("IntroSequence") as IntroSequence
	if intro_sequence == null:
		intro_sequence = IntroSequence.new()
		intro_sequence.name = "IntroSequence"
		add_child(intro_sequence)
	if not intro_sequence.intro_finished.is_connected(_on_intro_finished):
		intro_sequence.intro_finished.connect(_on_intro_finished)
	intro_sequence.start_intro(heli, camera_rig)

	_update_cursor_capture()


func _exit_tree() -> void:
	var steam_mapper := SteamControllerMapper.get_instance()
	if steam_mapper != null and steam_mapper.lizard_mode_hint_changed.is_connected(
		_on_lizard_mode_hint_changed
	):
		steam_mapper.lizard_mode_hint_changed.disconnect(_on_lizard_mode_hint_changed)
	if stylized_world != null and is_instance_valid(stylized_world):
		if stylized_world.get_parent() == null:
			stylized_world.free()
	if proving_ground != null and is_instance_valid(proving_ground):
		if proving_ground.get_parent() == null:
			proving_ground.free()


func _process(_delta: float) -> void:
	if instruments != null and heli != null:
		var tel := heli.get_telemetry()
		if active_world_name == WORLD_STYLIZED and stylized_world != null:
			if stylized_world.day_night_controller != null:
				tel["local_time_hours"] = stylized_world.day_night_controller.time_of_day_hours
			if float(tel.get("agl_m", 0.0)) >= 299.5:
				var ground_y := stylized_world.sample_height_at_pos(heli.global_position)
				tel["agl_m"] = maxf(heli.global_position.y - ground_y, 0.0)
		elif active_world_name == WORLD_PROVING_GROUND and float(tel.get("agl_m", 0.0)) >= 299.5:
			var pg_y := ProvingGroundBuilder.sample_height_at(
				heli.global_position.x, heli.global_position.z
			)
			tel["agl_m"] = maxf(heli.global_position.y - pg_y, 0.0)
		_sync_instruments_target()
		instruments.update_telemetry(tel)
	if (
		pause_menu != null
		and not pause_menu.is_open()
		and active_world_name == WORLD_STYLIZED
		and stylized_world != null
		and stylized_world.day_night_controller != null
	):
		var dnc := stylized_world.day_night_controller
		if not is_equal_approx(pause_menu.time_scale_value, dnc.time_scale):
			pause_menu.set_time_scale(dnc.time_scale)
		if pause_menu.time_passing_enabled != dnc.time_passing:
			pause_menu.set_time_passing(dnc.time_passing)
	_step_m4_shift(_delta)
	_update_cursor_capture()


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("world_switch"):
		toggle_world()


func toggle_world() -> void:
	if active_world_name == WORLD_STYLIZED:
		switch_to_world(WORLD_PROVING_GROUND)
	elif has_stylized_manifest:
		switch_to_world(WORLD_STYLIZED)
	elif kneeboard != null:
		kneeboard.show_radio_callout(
			"Stylized Zermatt manifest not found; Proving Ground active.", 3.0
		)


func switch_to_world(target_world: String) -> bool:
	if target_world == WORLD_STYLIZED:
		if not has_stylized_manifest and not _try_init_stylized_world():
			return false
		has_stylized_manifest = true
		if proving_ground != null and proving_ground.get_parent() == self:
			remove_child(proving_ground)
		if stylized_world.get_parent() != self:
			add_child(stylized_world)
			move_child(stylized_world, 0)
		active_world_name = WORLD_STYLIZED
		stylized_world.focus_target = heli
		stylized_world.update_streaming(stylized_world.heliport_position)

		var pad_xf := Transform3D(
			Basis.IDENTITY, stylized_world.heliport_position + Vector3(0.0, 0.12, 0.0)
		)
		heli.set_wind_field(stylized_world.wind_field)
		heli.set_spawn_pad(pad_xf)
		heli.reset_to_pad()

		winch_controller.reset_active_job()
		winch_controller.wind_field = stylized_world.wind_field
		winch_controller.set_terrain_height_query(
			Callable(stylized_world, "sample_height_at_pos")
		)
		winch_controller.configure_from_landmarks(
			stylized_world.get_landmarks(), stylized_world.heliport_position
		)

		var formatted_landmarks := _format_stylized_landmarks(stylized_world.get_landmarks())
		kneeboard.landmarks = formatted_landmarks
		kneeboard.set_world_switch_state(WORLD_STYLIZED, has_stylized_manifest)
		if instruments != null:
			instruments.set_landmarks(formatted_landmarks)
		if flight_hud != null:
			flight_hud.set_terrain_height_query(Callable(stylized_world, "sample_height_at_pos"))
		if pause_menu != null:
			pause_menu.set_world_name(WORLD_STYLIZED)
		_sync_pause_menu_world_nodes()
		_configure_m4_world_context(
			stylized_world.heliport_position,
			stylized_world.get_landmarks(),
			func(x: float, z: float) -> float:
				return stylized_world.sample_height_at_pos(Vector3(x, 0.0, z))
		)
		var reg := brand.get_registration(heli.spec.id)
		kneeboard.show_radio_callout(
			"%s Dispatch: %s cleared at %s (1,620 m)."
			% [brand.company_name, reg, brand.home_base_name],
			5.0
		)
		world_switch_requested.emit(active_world_name)
		return true

	_ensure_proving_ground()
	if stylized_world != null and stylized_world.get_parent() == self:
		remove_child(stylized_world)
	if proving_ground.get_parent() != self:
		add_child(proving_ground)
		move_child(proving_ground, 0)
	active_world_name = WORLD_PROVING_GROUND

	var pads := proving_ground.get_pads()
	var valley_xf: Transform3D = pads.get(
		"valley_heliport", Transform3D(Basis.IDENTITY, Vector3(0.0, 1620.12, 0.0))
	)
	heli.set_wind_field(proving_ground.wind_field)
	heli.set_spawn_pad(valley_xf)
	heli.reset_to_pad()

	winch_controller.reset_active_job()
	winch_controller.wind_field = proving_ground.wind_field
	winch_controller.set_terrain_height_query(
		func(pos: Vector3) -> float: return ProvingGroundBuilder.sample_height_at(pos.x, pos.z)
	)
	winch_controller.mission_spawner.configure_proving_ground_defaults()

	var pg_landmarks := proving_ground.get_landmarks()
	kneeboard.landmarks = pg_landmarks
	kneeboard.set_world_switch_state(WORLD_PROVING_GROUND, has_stylized_manifest)
	if instruments != null:
		instruments.set_landmarks(pg_landmarks)
	if flight_hud != null:
		flight_hud.set_terrain_height_query(
			func(pos: Vector3) -> float: return ProvingGroundBuilder.sample_height_at(pos.x, pos.z)
		)
	if pause_menu != null:
		pause_menu.set_world_name(WORLD_PROVING_GROUND)
	_sync_pause_menu_world_nodes()
	_configure_m4_world_context(
		valley_xf.origin,
		pg_landmarks,
		Callable(ProvingGroundBuilder, "sample_height_at")
	)
	var reg_pg := brand.get_registration(heli.spec.id)
	kneeboard.show_radio_callout(
		"%s Dispatch: %s cleared at Alpine Proving Ground (1,620 m)."
		% [brand.company_name, reg_pg],
		5.0
	)
	world_switch_requested.emit(active_world_name)
	return true


func _wire_pause_menu() -> void:
	pause_menu.set_sas_enabled(heli.sas_enabled)
	if not pause_menu.resume_requested.is_connected(_update_cursor_capture):
		pause_menu.resume_requested.connect(_update_cursor_capture)
	if not pause_menu.reset_requested.is_connected(heli.reset_to_pad):
		pause_menu.reset_requested.connect(heli.reset_to_pad)
	if not pause_menu.world_switch_requested.is_connected(toggle_world):
		pause_menu.world_switch_requested.connect(toggle_world)
	if not pause_menu.hq_operations_requested.is_connected(open_hq_operations):
		pause_menu.hq_operations_requested.connect(open_hq_operations)
	if not pause_menu.sas_toggle_requested.is_connected(heli.toggle_sas):
		pause_menu.sas_toggle_requested.connect(heli.toggle_sas)
	if not pause_menu.audio_muted_changed.is_connected(_on_pause_audio_muted_changed):
		pause_menu.audio_muted_changed.connect(_on_pause_audio_muted_changed)
	if not pause_menu.music_enabled_changed.is_connected(_on_pause_music_enabled_changed):
		pause_menu.music_enabled_changed.connect(_on_pause_music_enabled_changed)
	if not pause_menu.music_volume_changed.is_connected(_on_pause_music_volume_changed):
		pause_menu.music_volume_changed.connect(_on_pause_music_volume_changed)
	if not pause_menu.sfx_enabled_changed.is_connected(_on_pause_sfx_enabled_changed):
		pause_menu.sfx_enabled_changed.connect(_on_pause_sfx_enabled_changed)
	if not pause_menu.sfx_volume_changed.is_connected(_on_pause_sfx_volume_changed):
		pause_menu.sfx_volume_changed.connect(_on_pause_sfx_volume_changed)
	if music_player != null:
		pause_menu.sync_audio_settings(
			music_player.music_enabled,
			music_player.music_volume,
			music_player.sfx_enabled,
			music_player.sfx_volume,
		)
		if audio_synth != null:
			audio_synth.muted = not music_player.sfx_enabled
	if not pause_menu.quit_requested.is_connected(_on_quit_requested):
		pause_menu.quit_requested.connect(_on_quit_requested)
	if not pause_menu.external_fov_changed.is_connected(camera_rig.set_external_fov):
		pause_menu.external_fov_changed.connect(camera_rig.set_external_fov)
	if not pause_menu.follow_cam_altimeter_changed.is_connected(
		flight_hud.set_follow_cam_altimeter_enabled
	):
		pause_menu.follow_cam_altimeter_changed.connect(
			flight_hud.set_follow_cam_altimeter_enabled
		)


func _sync_pause_menu_world_nodes() -> void:
	if pause_menu == null:
		return
	var active_world: Node = (
		stylized_world if active_world_name == WORLD_STYLIZED else proving_ground
	)
	var dn_node: Node = get_node_or_null("DayNightController")
	if dn_node == null and active_world != null:
		dn_node = active_world.find_child("DayNightController", true, false)
	pause_menu.set_world_nodes(dn_node, active_world)
	if dn_node is DayNightController:
		var dnc := dn_node as DayNightController
		pause_menu.set_time_passing(dnc.time_passing)
		pause_menu.set_time_scale(dnc.time_scale)
		pause_menu.set_graphics_quality(dnc.get_graphics_quality())
		if instruments != null:
			instruments.set_local_time_hours(dnc.time_of_day_hours)


func _sync_instruments_target() -> void:
	if instruments == null or winch_controller == null or winch_controller.mission_spawner == null:
		return
	var jobs := winch_controller.mission_spawner.jobs
	if jobs != null and jobs.status == ProvingJobs.JobStatus.ACTIVE:
		instruments.set_active_target(
			jobs.get_active_target_position(), jobs.get_job_title(jobs.active_job)
		)
	else:
		instruments.clear_active_target()


func _on_cockpit_interact_hit(hit: Dictionary) -> void:
	if instruments != null and instruments.has_method("handle_cockpit_raycast_hit"):
		instruments.call("handle_cockpit_raycast_hit", hit)


func _try_init_stylized_world() -> bool:
	if stylized_world != null and is_instance_valid(stylized_world):
		return true
	if manifest_path.is_empty() or not FileAccess.file_exists(manifest_path):
		return false
	var loader := StylizedWorldLoader.new()
	loader.name = "StylizedZermattWorld"
	if not loader.load_world(manifest_path, verify_manifest_hashes):
		loader.free()
		return false
	_attach_stylized_sky_and_sun(loader)
	stylized_world = loader
	return true


func _ensure_proving_ground() -> void:
	if proving_ground == null or not is_instance_valid(proving_ground):
		proving_ground = get_node_or_null("ProvingGround") as ProvingGroundBuilder
		if proving_ground == null:
			proving_ground = PROVING_GROUND_SCENE.instantiate() as ProvingGroundBuilder
			proving_ground.name = "ProvingGround"


func _attach_stylized_sky_and_sun(loader: StylizedWorldLoader) -> void:
	var dnc := loader.setup_rtx_day_night()
	if dnc != null:
		if not dnc.time_changed.is_connected(_on_day_night_time_changed):
			dnc.time_changed.connect(_on_day_night_time_changed)
		if not dnc.graphics_quality_changed.is_connected(_on_day_night_quality_changed):
			dnc.graphics_quality_changed.connect(_on_day_night_quality_changed)


func _format_stylized_landmarks(raw_landmarks: Array) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for lm in raw_landmarks:
		if not (lm is Dictionary):
			continue
		var kind := str(lm.get("kind", ""))
		if kind in ["heliport", "hut", "peak", "pass"]:
			var loc: Variant = lm.get("local", Vector3.ZERO)
			if loc is Vector3:
				out.append({
					"name": str(lm.get("name", "Site")),
					"pos": loc as Vector3,
					"alt_m": float(lm.get("elevation_m", (loc as Vector3).y)),
					"kind": kind,
				})
	return out


func _on_sas_changed(enabled: bool) -> void:
	if pause_menu != null:
		pause_menu.set_sas_enabled(enabled)
	if kneeboard != null:
		var msg := "SAS Assisted Mode ON" if enabled else "SAS OFF — Pro Mode"
		kneeboard.show_radio_callout(msg, 2.5)


func _on_searchlight_changed(enabled: bool) -> void:
	if kneeboard != null:
		kneeboard.show_radio_callout(
			"Searchlight ON" if enabled else "Searchlight OFF", 1.8
		)


func _on_strobes_changed(enabled: bool) -> void:
	if kneeboard != null:
		kneeboard.show_radio_callout(
			"Strobes & Nav Lights ON" if enabled else "Strobes & Nav Lights OFF", 1.8
		)


func _on_hoist_power_changed(enabled: bool) -> void:
	if kneeboard != null:
		kneeboard.show_radio_callout(
			"Rescue Hoist Armed" if enabled else "Rescue Hoist Disarmed", 1.8
		)


func _on_nvg_changed(enabled: bool) -> void:
	if kneeboard != null:
		kneeboard.show_radio_callout(
			"NVG Cockpits & HUD ON" if enabled else "NVG Mode OFF", 1.8
		)


func _on_jettison_triggered() -> void:
	if winch_controller != null and winch_controller.active_rig != null:
		if winch_controller.active_rig.has_load():
			winch_controller.active_rig.jettison_load()
	if kneeboard != null:
		kneeboard.show_radio_callout("EMERGENCY JETTISON ACTIVATED", 2.5)


func _on_day_night_time_changed(hours: float, _night_factor: float) -> void:
	if instruments != null:
		instruments.set_local_time_hours(hours)


func _on_day_night_quality_changed(quality_name: String) -> void:
	if pause_menu != null:
		pause_menu.set_graphics_quality(quality_name)


func _on_heli_crashed(_world_pos: Vector3, _reason: String) -> void:
	if audio_synth != null:
		audio_synth.play_crash_explosion()
	if camera_rig != null:
		camera_rig.set_crash_focus(true)
	if shift_director != null and shift_director.phase == ShiftDirector.Phase.LIVE_SHIFT:
		if m4_bridge != null:
			m4_bridge.handle_live_shift_crash()
		return
	if shift_director != null:
		shift_director.on_helicopter_crashed({})
	if kneeboard != null:
		kneeboard.show_radio_callout(
			"HELICOPTER DESTROYED — Press R / Reset to Respawn at Helipad", 10.0
		)


func _on_heli_reset() -> void:
	if camera_rig != null:
		camera_rig.set_crash_focus(false)
		camera_rig.recenter_look()
	if m4_bridge != null:
		m4_bridge.on_heli_reset()
	if kneeboard != null:
		kneeboard.show_radio_callout("Aircraft reset to active helipad.", 2.5)


func _on_pause_audio_muted_changed(is_muted: bool) -> void:
	if audio_synth != null:
		audio_synth.muted = is_muted


func _on_pause_music_enabled_changed(enabled: bool) -> void:
	if music_player != null:
		music_player.set_music_enabled(enabled)


func _on_pause_music_volume_changed(linear: float) -> void:
	if music_player != null:
		music_player.set_music_volume(linear)


func _on_pause_sfx_enabled_changed(enabled: bool) -> void:
	if music_player != null:
		music_player.set_sfx_enabled(enabled)
	if audio_synth != null:
		audio_synth.muted = not enabled


func _on_pause_sfx_volume_changed(linear: float) -> void:
	if music_player != null:
		music_player.set_sfx_volume(linear)


func _on_intro_finished() -> void:
	_sync_lizard_mode_callout()


func _sync_lizard_mode_callout() -> void:
	if SteamControllerMapper.needs_lizard_mode_switch_hint():
		_on_lizard_mode_hint_changed(true, SteamControllerMapper.get_lizard_mode_hint_text())


func _on_lizard_mode_hint_changed(needs_hint: bool, hint_text: String) -> void:
	if kneeboard == null:
		return
	if needs_hint and not hint_text.is_empty():
		kneeboard.show_radio_callout(hint_text, 10.0)
	else:
		var lbl: Variant = kneeboard.get("_subtitle_label")
		if lbl is Label and (lbl as Label).text == SteamControllerMapper.LIZARD_MODE_HINT_TEXT:
			kneeboard.show_radio_callout("", 0.0)


func _on_quit_requested() -> void:
	if _is_headless_or_gut():
		return
	if get_tree() != null:
		get_tree().quit()


func _update_cursor_capture() -> void:
	if _is_headless_or_gut():
		return
	var pause_open := pause_menu != null and pause_menu.is_open()
	var hq_open := hq_overlay != null and hq_overlay.is_open()
	var kb_open := kneeboard != null and kneeboard.is_open()
	var cockpit_click := camera_rig != null and camera_rig.is_cockpit_interact_active()
	var desired := (
		Input.MOUSE_MODE_VISIBLE
		if (pause_open or hq_open or kb_open or cockpit_click)
		else Input.MOUSE_MODE_CAPTURED
	)
	if Input.mouse_mode != desired:
		Input.mouse_mode = desired


func _is_headless_or_gut() -> bool:
	if DisplayServer.get_name() == "headless":
		return true
	var tree := get_tree()
	if tree != null and tree.root != null and tree.root.get_node_or_null("GutRunner") != null:
		return true
	for arg in OS.get_cmdline_args():
		if "gut" in arg.to_lower():
			return true
	return false


func _init_m4_systems() -> void:
	m4_bridge = get_node_or_null("M4OpsBridge") as M4OpsBridge
	if m4_bridge == null:
		m4_bridge = M4OpsBridge.new()
		m4_bridge.name = "M4OpsBridge"
		add_child(m4_bridge)
	m4_bridge.setup(self)


func _configure_m4_world_context(
	heliport_pos: Vector3,
	landmarks: Array,
	height_query: Callable
) -> void:
	if m4_bridge != null:
		m4_bridge.configure_world_context(heliport_pos, landmarks, height_query)


func _step_m4_shift(delta: float) -> void:
	if m4_bridge != null:
		m4_bridge.step_shift(delta)


func _on_kneeboard_job_dispatch_requested(job_id: int) -> void:
	if m4_bridge != null:
		m4_bridge.on_kneeboard_job_dispatch_requested(job_id)
	elif winch_controller != null:
		winch_controller.dispatch_job(job_id)


func open_hq_operations() -> void:
	if m4_bridge != null:
		m4_bridge.open_hq_operations()


func open_morning_hq_prep() -> void:
	if m4_bridge != null:
		m4_bridge.open_morning_hq_prep()


func start_live_shift_from_config(config: Dictionary) -> bool:
	return m4_bridge != null and m4_bridge.start_live_shift_from_config(config)


func request_pad_refuel() -> Dictionary:
	if m4_bridge != null:
		return m4_bridge.request_pad_refuel()
	return {"ok": false, "reason": "M4 bridge unavailable."}


func request_pad_rig_swap(rig_id: String) -> Dictionary:
	if m4_bridge != null:
		return m4_bridge.request_pad_rig_swap(rig_id)
	return {"ok": false, "reason": "M4 bridge unavailable."}


func accept_rescue_divert() -> Dictionary:
	if m4_bridge != null:
		return m4_bridge.accept_rescue_divert()
	return {"ok": false, "reason": "M4 bridge unavailable."}


func dispatch_rescue_ai() -> Dictionary:
	if m4_bridge != null:
		return m4_bridge.dispatch_rescue_ai()
	return {"ok": false, "reason": "M4 bridge unavailable."}


func decline_rescue_interrupt() -> Dictionary:
	if m4_bridge != null:
		return m4_bridge.decline_rescue_interrupt()
	return {"ok": false, "reason": "M4 bridge unavailable."}
