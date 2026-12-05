class_name WinchController
extends Node3D
## Integrates Belly Longline, Side Rescue Hoist, MissionSpawner, CameraRig, and Kneeboard.

const TAP_MAX_DURATION_S: float = 0.40
const HOOK_PROXIMITY_M: float = 3.5

var heli: HeliBody = null
var camera_rig: CameraRig = null
var kneeboard: KneeboardTablet = null
var vhf_radio: VhfRadioComms = null
var radio_audio: RadioAudioSynth = null
var wind_field: WindField = null
var terrain_height_query: Callable = Callable()

var sling_rig: WinchRig = null
var hoist_rig: WinchRig = null
var active_rig: WinchRig = null
var mission_spawner: MissionSpawner = null
var input_locked: bool = false

var _sim_time: float = 0.0
var _prev_heli_vel: Vector3 = Vector3.ZERO
var _prev_agl_m: float = 0.0
var _touchdown_debounce_s: float = 0.0
var _hook_hold_s: float = 0.0
var _jettison_fired: bool = false
var _wheel_reel_pulse: float = 0.0
var _initialized: bool = false


func _ready() -> void:
	_ensure_children()


func set_input_locked(locked: bool) -> void:
	if input_locked == locked:
		return
	input_locked = locked
	if locked:
		_wheel_reel_pulse = 0.0
		_hook_hold_s = 0.0
		_jettison_fired = false
		if active_rig != null:
			active_rig.set_reel_input(0.0)
			active_rig.update_jettison_hold(0.0, false)


func setup(
	p_heli: HeliBody,
	p_cam: CameraRig,
	p_kneeboard: KneeboardTablet,
	p_wind: WindField,
	p_height_query: Callable = Callable()
) -> void:
	_ensure_children()
	heli = p_heli
	camera_rig = p_cam
	kneeboard = p_kneeboard
	wind_field = p_wind
	terrain_height_query = p_height_query

	sling_rig.heli_body = heli
	hoist_rig.heli_body = heli
	sling_rig.terrain_height_query = terrain_height_query
	hoist_rig.terrain_height_query = terrain_height_query
	mission_spawner.terrain_height_query = terrain_height_query
	mission_spawner.configure_proving_ground_defaults()

	if heli != null and not heli.heli_reset.is_connected(_on_heli_reset):
		heli.heli_reset.connect(_on_heli_reset)
	if (
		heli != null
		and heli.has_signal("heli_crashed")
		and not heli.heli_crashed.is_connected(_on_heli_crashed)
	):
		heli.heli_crashed.connect(_on_heli_crashed)
	if kneeboard != null and kneeboard.has_signal("job_dispatch_requested"):
		if not kneeboard.job_dispatch_requested.is_connected(dispatch_job):
			kneeboard.job_dispatch_requested.connect(dispatch_job)

	_prev_heli_vel = heli.linear_velocity if heli != null else Vector3.ZERO
	_prev_agl_m = heli.agl_m if heli != null else 0.0
	_initialized = true


func set_terrain_height_query(p_height_query: Callable) -> void:
	_ensure_children()
	terrain_height_query = p_height_query
	sling_rig.terrain_height_query = terrain_height_query
	hoist_rig.terrain_height_query = terrain_height_query
	mission_spawner.terrain_height_query = terrain_height_query


func reset_active_job() -> void:
	_ensure_children()
	_touchdown_debounce_s = 0.0
	sling_rig.unhook_load()
	hoist_rig.unhook_load()
	mission_spawner.reset_jobs()
	if camera_rig != null:
		camera_rig.set_winch_focus(false, 0.0, Vector3.ZERO)
	if heli != null:
		heli.set_cable_readout(0.0, 0.0)
	_sync_kneeboard_job()


func configure_from_landmarks(landmarks: Array, heliport_pos: Vector3) -> void:
	_ensure_children()
	mission_spawner.configure_from_landmarks(landmarks, heliport_pos)


func dispatch_job(job_id: int) -> void:
	## Start one of the 6 proving job prototypes (1..6) and configure the matching rig.
	_ensure_children()
	if job_id < 1 or job_id > 6:
		return

	sling_rig.unhook_load()
	hoist_rig.unhook_load()

	var job_enum: ProvingJobs.JobType = job_id as ProvingJobs.JobType
	var cargo := mission_spawner.spawn_job(job_enum)
	if cargo != null and not cargo.impact_detected.is_connected(_on_cargo_impact):
		cargo.impact_detected.connect(_on_cargo_impact)

	match job_enum:
		ProvingJobs.JobType.VIP_SIGHTSEEING:
			active_rig = sling_rig
			active_rig.set_cable_length(0.0)
			if heli != null:
				heli.set_cable_readout(0.0, 0.0)
		ProvingJobs.JobType.HUT_SUPPLY:
			active_rig = sling_rig
			active_rig.configure_rig(WinchRig.RigType.BELLY_SLING)
			active_rig.set_cable_length(16.0)
		ProvingJobs.JobType.CONSTRUCTION_LONGLINE:
			active_rig = sling_rig
			active_rig.configure_rig(WinchRig.RigType.BELLY_SLING)
			active_rig.set_cable_length(25.0)
		ProvingJobs.JobType.SIDE_HOIST_RESCUE:
			active_rig = hoist_rig
			active_rig.configure_rig(WinchRig.RigType.SIDE_HOIST)
			active_rig.set_cable_length(WinchRig.HOIST_DOCK_STOWED_LEN_M)
			if cargo != null:
				if heli != null:
					cargo.global_basis = heli.global_basis
					cargo.global_position = (
						active_rig.get_mount_world_position()
						+ heli.global_basis * (
							Vector3(0.0, WinchRig.HOIST_DOCK_CLEARANCE_Y_M, 0.0)
							- cargo.get_hook_local_offset()
						)
					)
				active_rig.hook_load(cargo, WinchRig.HOIST_DOCK_STOWED_LEN_M)
		ProvingJobs.JobType.HELI_SKI_DROP:
			active_rig = sling_rig
			active_rig.set_cable_length(0.0)
			if heli != null:
				heli.set_cable_readout(0.0, 0.0)
		ProvingJobs.JobType.AVALANCHE_CONTROL:
			active_rig = sling_rig
			active_rig.configure_rig(WinchRig.RigType.BELLY_SLING)
			active_rig.set_cable_length(14.0)

	_sync_kneeboard_job()


func try_hook_or_unhook() -> bool:
	## Tap Space / South: unhook active cargo, or manually hook nearby cargo.
	if active_rig == null:
		return false
	if active_rig.has_load():
		var released := active_rig.unhook_load()
		if released != null and mission_spawner != null:
			mission_spawner.jobs.notify_load_unhooked(released.global_position)
		return true

	var cargo := mission_spawner.get_active_cargo() if mission_spawner != null else null
	if cargo != null and not cargo.is_attached:
		var hook_pt := active_rig.get_probe_world_position()
		var dist := hook_pt.distance_to(cargo.get_hook_global_position())
		if dist <= HOOK_PROXIMITY_M:
			active_rig.hook_load(cargo, active_rig.get_cable_length_m())
			mission_spawner.jobs.notify_load_hooked()
			return true
	return false


func _unhandled_input(event: InputEvent) -> void:
	if input_locked:
		return
	if event is InputEventMouseButton and event.pressed:
		var mb := event as InputEventMouseButton
		if mb.button_index == MOUSE_BUTTON_WHEEL_UP:
			_wheel_reel_pulse = -0.35
		elif mb.button_index == MOUSE_BUTTON_WHEEL_DOWN:
			_wheel_reel_pulse = 0.35
	if event is InputEventKey and event.pressed and not event.echo:
		var key := event as InputEventKey
		if key.keycode == KEY_1:
			dispatch_job(1)
		elif key.keycode == KEY_2:
			dispatch_job(2)
		elif key.keycode == KEY_3:
			dispatch_job(3)
		elif key.keycode == KEY_4:
			dispatch_job(4)
		elif key.keycode == KEY_5:
			dispatch_job(5)
		elif key.keycode == KEY_6:
			dispatch_job(6)


func _physics_process(delta: float) -> void:
	if not _initialized or heli == null or delta <= 0.0:
		return
	_sim_time += delta

	_handle_winch_inputs(delta)

	var rig := active_rig if active_rig != null else sling_rig
	var job := mission_spawner.jobs
	var use_winch := (
		job.status == ProvingJobs.JobStatus.ACTIVE
		and not (job.active_job in [
			ProvingJobs.JobType.VIP_SIGHTSEEING,
			ProvingJobs.JobType.HELI_SKI_DROP,
		])
	) or rig.has_load()

	var tension_n := 0.0
	var cable_len := 0.0
	var probe_pos := rig.get_mount_world_position()
	var probe_vel := heli.linear_velocity

	if use_winch:
		var wind := Vector3.ZERO
		if wind_field != null:
			wind = wind_field.sample_wind(rig.get_probe_world_position(), _sim_time)
		var res := rig.step_rig(delta, wind)
		tension_n = float(res.get("tension_n", 0.0))
		cable_len = float(res.get("cable_length_m", 0.0))
		probe_pos = rig.get_probe_world_position()
		probe_vel = rig.get_probe_world_velocity()
	else:
		rig.cable.clear_mesh()

	heli.set_cable_readout(cable_len, tension_n)

	if camera_rig != null:
		var focus_on := (
			use_winch and (rig.has_load() or cable_len > 1.0) and not rig.is_hoist_docked
		)
		camera_rig.set_winch_focus(focus_on, cable_len, probe_pos, rig)

	# Compute G-load, bank rate, and forgiving skid landing impact delta-V
	if _touchdown_debounce_s > 0.0:
		_touchdown_debounce_s = maxf(_touchdown_debounce_s - delta, 0.0)
	var accel := (heli.linear_velocity - _prev_heli_vel) / delta
	var g_load := (accel + Vector3(0.0, 9.81, 0.0)).length() / 9.81
	if _prev_agl_m > 0.16 and heli.agl_m <= 0.16 and _touchdown_debounce_s <= 0.0:
		var impact_vy := absf(_prev_heli_vel.y)
		if impact_vy > 3.8:
			var horiz_spd := Vector2(_prev_heli_vel.x, _prev_heli_vel.z).length()
			job.damage_tracker.record_skid_impact(impact_vy, horiz_spd)
			_touchdown_debounce_s = 1.2
	_prev_heli_vel = heli.linear_velocity
	_prev_agl_m = heli.agl_m

	var local_ang := heli.global_basis.inverse() * heli.angular_velocity
	var bank_rate_deg_s := rad_to_deg(absf(local_ang.z))

	if job.status == ProvingJobs.JobStatus.ACTIVE:
		job.update_job(delta, {
			"heli_pos": heli.global_position,
			"heli_vel": heli.linear_velocity,
			"heli_basis": heli.global_basis,
			"agl_m": heli.agl_m,
			"g_load": g_load,
			"bank_rate_deg_s": bank_rate_deg_s,
			"probe_pos": probe_pos,
			"probe_vel": probe_vel,
			"cable_len_m": cable_len,
		})
	_sync_kneeboard_job()


func _handle_winch_inputs(delta: float) -> void:
	if active_rig == null:
		return
	if input_locked:
		_wheel_reel_pulse = 0.0
		_hook_hold_s = 0.0
		_jettison_fired = false
		active_rig.set_reel_input(0.0)
		active_rig.update_jettison_hold(delta, false)
		return

	var reel_axis := 0.0
	if Input.is_action_pressed("winch_up"):
		reel_axis -= 1.0
	if Input.is_action_pressed("winch_down"):
		reel_axis += 1.0
	if absf(_wheel_reel_pulse) > 0.01:
		reel_axis += signf(_wheel_reel_pulse)
		_wheel_reel_pulse = move_toward(_wheel_reel_pulse, 0.0, delta)
	if heli != null and active_rig == hoist_rig and not heli.hoist_enabled:
		reel_axis = 0.0
	active_rig.set_reel_input(reel_axis)

	var jettison_held := Input.is_action_pressed("jettison_action")
	if active_rig.update_jettison_hold(delta, jettison_held):
		_jettison_fired = true

	if Input.is_action_pressed("hook_action"):
		_hook_hold_s += delta
	elif Input.is_action_just_released("hook_action"):
		if not _jettison_fired and _hook_hold_s < TAP_MAX_DURATION_S:
			try_hook_or_unhook()
		_hook_hold_s = 0.0
		_jettison_fired = false
	else:
		_hook_hold_s = 0.0
		if not jettison_held:
			_jettison_fired = false


func _ensure_children() -> void:
	if sling_rig == null:
		sling_rig = WinchRig.new()
		sling_rig.name = "BellySlingRig"
		sling_rig.rig_type = WinchRig.RigType.BELLY_SLING
		add_child(sling_rig)
		sling_rig.load_hooked.connect(_on_rig_hooked)
		sling_rig.load_unhooked.connect(_on_rig_unhooked)
		sling_rig.load_jettisoned.connect(_on_rig_jettisoned)

	if hoist_rig == null:
		hoist_rig = WinchRig.new()
		hoist_rig.name = "SideHoistRig"
		hoist_rig.rig_type = WinchRig.RigType.SIDE_HOIST
		add_child(hoist_rig)
		hoist_rig.load_hooked.connect(_on_rig_hooked)
		hoist_rig.load_unhooked.connect(_on_rig_unhooked)
		hoist_rig.load_jettisoned.connect(_on_rig_jettisoned)

	if active_rig == null:
		active_rig = sling_rig

	if mission_spawner == null:
		mission_spawner = MissionSpawner.new()
		mission_spawner.name = "MissionSpawner"
		add_child(mission_spawner)
		mission_spawner.jobs.radio_message.connect(_on_radio_message)
		mission_spawner.jobs.damage_tracker.damage_event.connect(_on_damage_event)
		mission_spawner.pickup_zone.radio_callout.connect(_on_radio_message)
		mission_spawner.drop_zone.radio_callout.connect(_on_radio_message)
		mission_spawner.pickup_zone.zone_completed.connect(_on_pickup_zone_completed)


func _on_pickup_zone_completed(_zone_id: String) -> void:
	var cargo := mission_spawner.get_active_cargo()
	if cargo != null and active_rig != null and not active_rig.has_load():
		active_rig.hook_load(cargo, active_rig.get_cable_length_m())


func _on_rig_hooked(load_body: CargoLoad, _rig_name: String) -> void:
	if radio_audio != null:
		radio_audio.play_caution_chime("hook_latch")
	if load_body != null:
		_emit_radio_callout(
			"Hooked: %s (%.0f kg)." % [load_body.load_name, load_body.mass],
			3.0,
			{"sender": "MARSHALLER"},
		)


func _on_rig_unhooked(load_body: CargoLoad, _rig_name: String) -> void:
	if radio_audio != null:
		radio_audio.play_caution_chime("hook_latch")
	if load_body != null:
		_emit_radio_callout("Released: %s." % load_body.load_name, 3.0, {"sender": "MARSHALLER"})


func _on_rig_jettisoned(load_body: CargoLoad, _rig_name: String) -> void:
	if mission_spawner != null:
		mission_spawner.jobs.notify_load_jettisoned()
	if load_body != null:
		_emit_radio_callout(
			"EMERGENCY JETTISON: %s dropped!" % load_body.load_name,
			4.0,
			{"sender": "DISPATCH", "priority": "emergency"},
		)


func _on_cargo_impact(speed_mps: float, _load_name: String) -> void:
	if mission_spawner != null and mission_spawner.jobs.status == ProvingJobs.JobStatus.ACTIVE:
		mission_spawner.jobs.damage_tracker.record_cargo_impact(speed_mps)


func _on_radio_message(msg: String) -> void:
	_emit_radio_callout(msg, 4.5)


func _on_damage_event(_sub: String, _sev: String, msg: String) -> void:
	_emit_radio_callout(msg, 3.5, {"priority": "caution"})


func _emit_radio_callout(text: String, duration_s: float, meta: Dictionary = {}) -> void:
	if kneeboard != null:
		kneeboard.show_radio_callout(text, duration_s)
	if vhf_radio != null and not text.strip_edges().is_empty():
		var tx_meta := meta.duplicate(true)
		if (
			not tx_meta.has("target_pos")
			and mission_spawner != null
			and mission_spawner.jobs != null
			and mission_spawner.jobs.status == ProvingJobs.JobStatus.ACTIVE
		):
			tx_meta["target_pos"] = mission_spawner.jobs.get_active_target_position()
			tx_meta["target_label"] = mission_spawner.jobs.get_job_title(
				mission_spawner.jobs.active_job
			)
		vhf_radio.transmit(text, duration_s, tx_meta)


func _on_heli_reset() -> void:
	_prev_heli_vel = heli.linear_velocity if heli != null else Vector3.ZERO
	_prev_agl_m = heli.agl_m if heli != null else 0.0
	_touchdown_debounce_s = 0.0
	if sling_rig != null:
		sling_rig.unhook_load()
	if hoist_rig != null:
		hoist_rig.unhook_load()
	if camera_rig != null:
		camera_rig.set_winch_focus(false, 0.0, Vector3.ZERO)


func _on_heli_crashed(_world_pos: Vector3, _reason: String) -> void:
	if mission_spawner != null and mission_spawner.jobs.status == ProvingJobs.JobStatus.ACTIVE:
		var dt := mission_spawner.jobs.damage_tracker
		if not dt.crashed:
			dt.record_airframe_impact(14.0)


func _sync_kneeboard_job() -> void:
	if kneeboard != null and kneeboard.has_method("set_job_state"):
		kneeboard.set_job_state(mission_spawner.jobs.get_state())
