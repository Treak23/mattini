class_name HeliAudioSynth
extends Node
## Authentic 44.1 kHz fleet-aware helicopter acoustic synthesizer, warnings & AudioServer buses.

const MIX_RATE_HZ: float = 44100.0
const BUFFER_LENGTH_S: float = 0.18
const BUS_MASTER := &"Master"
const BUS_MUSIC := &"Music"
const BUS_SFX := &"SFX"
const CRASH_DURATION_S: float = 2.2
const WARNING_COOLDOWN_S: float = 2.5
const RADAR_SINK_TRIGGER_AGL_M: float = 25.0
const RADAR_SINK_CLEAR_AGL_M: float = 32.0
const RADAR_SINK_TRIGGER_VSI_MPS: float = -4.0
const RADAR_SINK_CLEAR_VSI_MPS: float = -2.5
const OVER_TORQUE_TRIGGER_PCT: float = 100.0
const OVER_TORQUE_CLEAR_PCT: float = 94.0
const STEM_PATHS: Dictionary = {
	"rotor_hover": "res://assets/audio/sfx/h125_rotor_hover_loop.ogg",
	"turbine": "res://assets/audio/sfx/h125_turbine_loop.ogg",
	"blade_slap": "res://assets/audio/sfx/h125_blade_slap_loop.ogg",
}

@export var enabled: bool = true
@export var muted: bool = false
@export var master_volume_db: float = -16.5
@export var target_heli: HeliBody

var _aircraft_id: String = "h125"
var _blade_count: int = 3
var _rotor_rpm: float = 386.0

var _player: AudioStreamPlayer
var _crash_player: AudioStreamPlayer
var _crash_stream: AudioStreamWAV
var _crash_play_count: int = 0
var _playback: AudioStreamGeneratorPlayback
var _mix_rate: float = MIX_RATE_HZ
var _buffer_length: float = BUFFER_LENGTH_S
var _rotor_phase: float = 0.0
var _tail_phase: float = 0.0
var _engine_phase: float = 0.0
var _engine_phase_b: float = 0.0
var _whistle_phase: float = 0.0
var _warning_tone_phase: float = 0.0
var _noise_seed: int = 1234567
var _output_gain: float = 1.0

var _radar_sink_cooldown_s: float = 0.0
var _radar_sink_latched: bool = false
var _over_torque_cooldown_s: float = 0.0
var _over_torque_latched: bool = false
var _warning_tone_remaining_s: float = 0.0
var _warning_tone_freq_hz: float = 880.0

# 75 Hz & 145 Hz chesty thump biquad resonators (constant-0 dB-peak BPF).
var _res75_b0: float = 0.0
var _res75_b2: float = 0.0
var _res75_a1: float = 0.0
var _res75_a2: float = 0.0
var _res75_x1: float = 0.0
var _res75_x2: float = 0.0
var _res75_y1: float = 0.0
var _res75_y2: float = 0.0

var _res145_b0: float = 0.0
var _res145_b2: float = 0.0
var _res145_a1: float = 0.0
var _res145_a2: float = 0.0
var _res145_x1: float = 0.0
var _res145_x2: float = 0.0
var _res145_y1: float = 0.0
var _res145_y2: float = 0.0

# 280-440 Hz blade-slice swish band-pass state (2-pole LP rolloff).
var _swish_hp_prev_x: float = 0.0
var _swish_hp_prev_y: float = 0.0
var _swish_lp_y: float = 0.0
var _swish_lp_y2: float = 0.0

# 900-1650 Hz soft warm turbine breath band-pass state (2-pole LP rolloff).
var _breath_hp_prev_x: float = 0.0
var _breath_hp_prev_y: float = 0.0
var _breath_lp_y: float = 0.0
var _breath_lp_y2: float = 0.0

# Cascaded low-pass wind, tail bark smoothing & sub-thump states.
var _rotor_lp_155: float = 0.0
var _slap_lp_240: float = 0.0
var _tail_lp_y: float = 0.0
var _fenestron_lp_y: float = 0.0
var _wind_lp_420_a: float = 0.0
var _wind_lp_420_b: float = 0.0

var _alpha_155: float = 0.0
var _alpha_240: float = 0.0
var _alpha_420: float = 0.0
var _alpha_fenestron_lp: float = 0.0
var _alpha_wind_lp_210: float = 0.0
var _alpha_swish_hp_280: float = 0.0
var _alpha_swish_lp_750: float = 0.0
var _alpha_breath_hp_2200: float = 0.0
var _alpha_breath_lp_3400: float = 0.0

var _stem_players: Dictionary = {}


static func ensure_audio_buses() -> void:
	if AudioServer.get_bus_index(BUS_MUSIC) == -1:
		var music_idx := AudioServer.bus_count
		AudioServer.add_bus(music_idx)
		AudioServer.set_bus_name(music_idx, BUS_MUSIC)
		AudioServer.set_bus_send(music_idx, BUS_MASTER)
	if AudioServer.get_bus_index(BUS_SFX) == -1:
		var sfx_idx := AudioServer.bus_count
		AudioServer.add_bus(sfx_idx)
		AudioServer.set_bus_name(sfx_idx, BUS_SFX)
		AudioServer.set_bus_send(sfx_idx, BUS_MASTER)


func _init() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	ensure_audio_buses()
	_recompute_filter_alphas()


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	ensure_audio_buses()
	_recompute_filter_alphas()
	if not enabled or DisplayServer.get_name() == "headless":
		return
	_load_optional_ogg_stems()
	_player = AudioStreamPlayer.new()
	_player.name = "SynthPlayer"
	_player.bus = BUS_SFX
	_player.volume_db = master_volume_db
	var stream := AudioStreamGenerator.new()
	stream.mix_rate = _mix_rate
	stream.buffer_length = _buffer_length
	_player.stream = stream
	add_child(_player)
	_player.play()
	_playback = _player.get_stream_playback() as AudioStreamGeneratorPlayback


func set_aircraft_profile_from_spec(spec: HeliSpec) -> void:
	if spec == null:
		set_aircraft_profile("h125", 3, 386.0)
		return
	set_aircraft_profile(spec.id, spec.blade_count, spec.main_rotor_rpm)


func set_aircraft_profile(
	aircraft_id: String,
	blade_count: int = 3,
	rotor_rpm: float = 386.0,
) -> void:
	var norm_id := aircraft_id.strip_edges().to_lower()
	if norm_id.is_empty():
		norm_id = "h125"
	_aircraft_id = norm_id
	_blade_count = maxi(blade_count, 1)
	_rotor_rpm = maxf(rotor_rpm, 60.0)


func get_aircraft_profile_id() -> String:
	return _aircraft_id


func get_blade_count() -> int:
	return _blade_count


func get_rotor_rpm() -> float:
	return _rotor_rpm


func reset_warning_state() -> void:
	_radar_sink_cooldown_s = 0.0
	_radar_sink_latched = false
	_over_torque_cooldown_s = 0.0
	_over_torque_latched = false
	_warning_tone_remaining_s = 0.0


func step_cockpit_warnings(
	delta: float,
	agl_m: float,
	vsi_mps: float,
	torque_pct: float,
) -> String:
	var dt := maxf(delta, 0.0)
	_radar_sink_cooldown_s = maxf(_radar_sink_cooldown_s - dt, 0.0)
	_over_torque_cooldown_s = maxf(_over_torque_cooldown_s - dt, 0.0)

	if agl_m > RADAR_SINK_CLEAR_AGL_M or vsi_mps > RADAR_SINK_CLEAR_VSI_MPS:
		_radar_sink_latched = false
	if torque_pct < OVER_TORQUE_CLEAR_PCT:
		_over_torque_latched = false

	var sink_cond := agl_m >= 0.0 and agl_m <= RADAR_SINK_TRIGGER_AGL_M and (
		vsi_mps <= RADAR_SINK_TRIGGER_VSI_MPS
	)
	var torque_cond := torque_pct >= OVER_TORQUE_TRIGGER_PCT

	if sink_cond and _radar_sink_cooldown_s <= 0.0:
		_radar_sink_cooldown_s = WARNING_COOLDOWN_S
		_radar_sink_latched = true
		_warning_tone_remaining_s = 0.24
		_warning_tone_freq_hz = 880.0
		return "radar_sink"

	if torque_cond and _over_torque_cooldown_s <= 0.0:
		_over_torque_cooldown_s = WARNING_COOLDOWN_S
		_over_torque_latched = true
		_warning_tone_remaining_s = 0.24
		_warning_tone_freq_hz = 1240.0
		return "over_torque"

	return ""


func _process(delta: float) -> void:
	_sync_profile_from_target_heli()
	var is_paused := get_tree() != null and get_tree().paused
	var should_silence := muted or is_paused or not enabled
	var target_gain := 0.0 if should_silence else 1.0
	_output_gain = move_toward(_output_gain, target_gain, clampf(delta * 10.0, 0.02, 1.0))

	if _player != null:
		_player.volume_db = master_volume_db if _output_gain > 0.001 else -80.0
	_update_stem_players(should_silence)

	if _playback == null or target_heli == null:
		return
	var frames := _playback.get_frames_available()
	if frames <= 0:
		return

	var col := target_heli.collective
	var rpm := target_heli.rotor_rpm_pct
	var vrs := target_heli.vrs_intensity
	var speed := target_heli.airspeed_kmh
	var torque := target_heli.torque_pct
	var yaw_in := target_heli.yaw_input
	var g_load := _estimate_heli_g_load()

	# Duck procedural synth gently if external rotor/turbine .ogg stems are driving audio.
	var stem_duck := 0.30 if _stem_players.has("rotor_hover") else 1.0

	for _i in frames:
		var sample := synthesize_frame(
			col, rpm, vrs, speed, torque, yaw_in, g_load
		) * stem_duck
		if _warning_tone_remaining_s > 0.0:
			_warning_tone_phase = fmod(_warning_tone_phase + _warning_tone_freq_hz / _mix_rate, 1.0)
			var env := clampf(_warning_tone_remaining_s / 0.04, 0.0, 1.0)
			sample += sin(_warning_tone_phase * TAU) * 0.08 * env
			_warning_tone_remaining_s = maxf(_warning_tone_remaining_s - 1.0 / _mix_rate, 0.0)
		sample = clampf(sample * _output_gain, -0.85, 0.85)
		_playback.push_frame(Vector2(sample, sample))


func synthesize_frame(
	col: float,
	rpm: float,
	vrs: float,
	speed_kmh: float,
	torque: float,
	yaw_input: float = 0.0,
	g_load: float = 1.0,
) -> float:
	var safe_rpm := maxf(rpm, 0.08)
	var col_clamped := clampf(col, 0.0, 1.0)
	var blade_pass_hz := (_rotor_rpm * float(_blade_count)) / 60.0
	var rotor_freq := blade_pass_hz * safe_rpm
	var is_fenestron := _aircraft_id == "h130"
	var is_twin := _aircraft_id == "bell429"
	var is_lama := _aircraft_id == "lama"
	var tail_freq := (310.0 if is_fenestron else 69.5) * safe_rpm
	var engine_freq := (94.0 + 24.0 * col_clamped) * safe_rpm

	_rotor_phase = fmod(_rotor_phase + rotor_freq / _mix_rate, 1.0)
	_tail_phase = fmod(_tail_phase + tail_freq / _mix_rate, 1.0)
	_engine_phase = fmod(_engine_phase + engine_freq / _mix_rate, 1.0)
	_engine_phase_b = fmod(_engine_phase_b + (engine_freq * 1.014) / _mix_rate, 1.0)
	var whistle_freq := (1920.0 + 60.0 * col_clamped) * safe_rpm
	_whistle_phase = fmod(_whistle_phase + whistle_freq / _mix_rate, 1.0)

	var raw_rng := _next_rng()

	# 1) Minimal Warm Engine & Continuous Rotor Hum (smooth, non-flapping baseline):
	var soft_undulation := 0.88 + 0.12 * sin(_rotor_phase * TAU)
	var rotor_hum := (
		sin(_rotor_phase * TAU * 3.0) * 0.55 + sin(_rotor_phase * TAU * 6.0) * 0.18
	)
	if _blade_count >= 4:
		rotor_hum = (
			sin(_rotor_phase * TAU) * 0.42
			+ sin(_rotor_phase * TAU * 2.0) * 0.28
			+ sin(_rotor_phase * TAU * 4.0) * 0.14
		)
	var ep := _engine_phase * TAU
	var engine_purr := sin(ep) * 0.42 + sin(ep * 2.0) * 0.14
	if is_twin:
		var ep_b := _engine_phase_b * TAU
		var purr_b := sin(ep_b) * 0.42 + sin(ep_b * 2.0) * 0.14
		engine_purr = (engine_purr + purr_b) * 0.56
	var base_scale := (0.036 + 0.024 * col_clamped) * clampf(rpm, 0.15, 1.05)
	var steady_hum := (rotor_hum * soft_undulation + engine_purr * 0.55) * base_scale

	# 2) Subtle Maneuver Rotor Thump (minimal in cruise; swells only on climb, high-G turns & VRS):
	var g_excess := maxf(g_load - 1.0, 0.0)
	var maneuver_load := (
		0.04
		+ 0.30 * clampf(col - 0.45, 0.0, 0.55)
		+ 0.46 * clampf(g_excess, 0.0, 2.0)
		+ 0.72 * clampf(vrs, 0.0, 1.0)
	)
	var smooth_pulse := 0.5 - 0.5 * cos(_rotor_phase * TAU)
	var pulse_amp := 0.68 if is_lama else (0.42 if _blade_count >= 4 else 0.55)
	var pulse_pow := 2.5 if _blade_count >= 4 else 3.0
	var blade_pulse := pow(maxf(sin(_rotor_phase * TAU), 0.0), pulse_pow) * pulse_amp
	var excite := (smooth_pulse * 0.35 + blade_pulse * 0.65) * (0.95 + 0.05 * raw_rng)
	var res75 := _step_res75(excite)
	var res145 := _step_res145(excite)
	_rotor_lp_155 = lerpf(_rotor_lp_155, smooth_pulse * 0.65, _alpha_155)
	var thump_scale := 1.12 if is_lama else (0.85 if _blade_count >= 4 else 1.0)
	var chesty_thump := (
		(res75 * 1.10 + res145 * 0.55 + _rotor_lp_155 * 0.35) * maneuver_load * thump_scale
	)

	# Steady, ultra-subtle 2-pole (-12 dB/oct) air whisper without rhythmic blade chop.
	var swish_hp := _alpha_swish_hp_280 * (_swish_hp_prev_y + raw_rng - _swish_hp_prev_x)
	_swish_hp_prev_x = raw_rng
	_swish_hp_prev_y = swish_hp
	_swish_lp_y = lerpf(_swish_lp_y, swish_hp, _alpha_swish_lp_750)
	_swish_lp_y2 = lerpf(_swish_lp_y2, _swish_lp_y, _alpha_swish_lp_750)
	var swish_env := 0.90 + 0.10 * smooth_pulse
	var blade_swish := _swish_lp_y2 * swish_env * (0.006 + 0.012 * clampf(maneuver_load, 0.0, 1.5))

	# Minimal VRS / high-speed vortex slap accent (>185 km/h or VRS descent).
	var slap_gain := clampf(
		vrs * 0.45 + clampf((speed_kmh - 185.0) / 140.0, 0.0, 0.12),
		0.0,
		0.55,
	)
	_slap_lp_240 = lerpf(_slap_lp_240, blade_pulse * slap_gain * 0.24, _alpha_240)

	# 3) Tail Rotor / Shrouded Fenestron Tone:
	var tp := _tail_phase * TAU
	var anti_torque := clampf(col_clamped * 0.5 + clampf(torque / 100.0, 0.0, 1.2) * 0.25, 0.0, 1.0)
	var tail_bark := 0.0
	if is_fenestron:
		var fen_wave := sin(tp) * 0.72 + sin(tp * 2.0) * 0.14
		_fenestron_lp_y = lerpf(_fenestron_lp_y, fen_wave, _alpha_fenestron_lp)
		var fen_mod := (
			0.012 + 0.042 * clampf(absf(yaw_input), 0.0, 1.0) + 0.010 * anti_torque
		) * clampf(rpm, 0.15, 1.1)
		tail_bark = _fenestron_lp_y * fen_mod
	else:
		var tail_wave := sin(tp) * 0.65 + sin(tp * 2.0) * 0.22
		_tail_lp_y = lerpf(_tail_lp_y, tail_wave, _alpha_240)
		var tail_mod := (
			0.008 + 0.052 * clampf(absf(yaw_input), 0.0, 1.0) + 0.010 * anti_torque
		) * clampf(rpm, 0.15, 1.1)
		tail_bark = _tail_lp_y * tail_mod

	# 4) Turbine Whistle / Breath & High-Speed Wind:
	var turbine_whistle := 0.0
	if is_lama:
		var wp := _whistle_phase * TAU
		var whistle_gain := (0.022 + 0.016 * col_clamped) * clampf(rpm, 0.2, 1.1)
		turbine_whistle = (sin(wp) * 0.85 + sin(wp * 2.0) * 0.15) * whistle_gain

	var breath_hp := _alpha_breath_hp_2200 * (_breath_hp_prev_y + raw_rng - _breath_hp_prev_x)
	_breath_hp_prev_x = raw_rng
	_breath_hp_prev_y = breath_hp
	_breath_lp_y = lerpf(_breath_lp_y, breath_hp, _alpha_breath_lp_3400)
	_breath_lp_y2 = lerpf(_breath_lp_y2, _breath_lp_y, _alpha_breath_lp_3400)
	var breath_gain := minf(0.0018, 0.0015 * clampf(0.45 + 0.55 * rpm, 0.2, 1.1))
	var turbine_breath := _breath_lp_y2 * breath_gain

	var wind_gate := clampf((speed_kmh - 95.0) / 180.0, 0.0, 1.0)
	_wind_lp_420_a = lerpf(_wind_lp_420_a, raw_rng, _alpha_wind_lp_210)
	_wind_lp_420_b = lerpf(_wind_lp_420_b, _wind_lp_420_a, _alpha_wind_lp_210)
	var wind_rush := _wind_lp_420_b * wind_gate * 0.030

	var total := (
		steady_hum
		+ chesty_thump
		+ blade_swish
		+ _slap_lp_240
		+ tail_bark
		+ turbine_whistle
		+ turbine_breath
		+ wind_rush
	)
	return clampf(total, -0.85, 0.85)


func play_crash_explosion() -> AudioStreamWAV:
	ensure_audio_buses()
	if _crash_stream == null:
		_crash_stream = build_crash_explosion_wav(_mix_rate, CRASH_DURATION_S)
	_crash_play_count += 1
	if muted or not enabled or DisplayServer.get_name() == "headless":
		return _crash_stream
	if not is_inside_tree():
		return _crash_stream
	if _crash_player == null:
		_crash_player = AudioStreamPlayer.new()
		_crash_player.name = "CrashExplosionPlayer"
		_crash_player.bus = BUS_SFX
		_crash_player.process_mode = Node.PROCESS_MODE_ALWAYS
		add_child(_crash_player)
	_crash_player.bus = BUS_SFX
	_crash_player.stream = _crash_stream
	_crash_player.volume_db = minf(master_volume_db + 12.5, 0.0)
	_crash_player.play()
	return _crash_stream


func get_crash_play_count() -> int:
	return _crash_play_count


static func build_crash_explosion_wav(
	mix_rate: float = MIX_RATE_HZ,
	duration_s: float = CRASH_DURATION_S,
) -> AudioStreamWAV:
	var total_samples := maxi(int(round(mix_rate * duration_s)), 1)
	var pcm := PackedByteArray()
	pcm.resize(total_samples * 2)

	var seed_val: int = 987654321
	var boom_phase: float = 0.0
	var rumble_lp: float = 0.0
	var crunch_lp: float = 0.0
	var fire_hp_prev_x: float = 0.0
	var fire_hp_prev_y: float = 0.0
	var fire_lp_y: float = 0.0

	var alpha_rumble := 1.0 - exp(-TAU * 165.0 / mix_rate)
	var alpha_crunch := 1.0 - exp(-TAU * 1100.0 / mix_rate)
	var alpha_fire_hp := exp(-TAU * 1400.0 / mix_rate)
	var alpha_fire_lp := 1.0 - exp(-TAU * 3800.0 / mix_rate)

	for i in total_samples:
		var t := float(i) / mix_rate
		seed_val = (seed_val * 1664525 + 1013904223) & 0x7fffffff
		var rng := (float(seed_val) / float(0x3fffffff)) - 1.0

		# Punchy sub-boom pitch sweep (115 Hz -> 32 Hz) with fast 3 ms attack.
		var attack := clampf(t / 0.003, 0.0, 1.0)
		var boom_freq := lerpf(115.0, 32.0, clampf(t / 0.35, 0.0, 1.0))
		boom_phase = fmod(boom_phase + boom_freq / mix_rate, 1.0)
		var boom_env := attack * exp(-t * 3.6)
		var boom := sin(boom_phase * TAU) * boom_env * 0.72

		# Deep rolling low-end explosion rumble.
		rumble_lp = lerpf(rumble_lp, rng, alpha_rumble)
		var rumble := rumble_lp * attack * exp(-t * 1.9) * 1.15

		# Metallic airframe crunch burst in first 0.55 s.
		crunch_lp = lerpf(crunch_lp, rng, alpha_crunch)
		var crunch_env := attack * exp(-t * 6.5)
		var crunch := crunch_lp * crunch_env * 0.55

		# Crackling fire & debris decay tail across full 2.2 s.
		var fire_hp := alpha_fire_hp * (fire_hp_prev_y + rng - fire_hp_prev_x)
		fire_hp_prev_x = rng
		fire_hp_prev_y = fire_hp
		fire_lp_y = lerpf(fire_lp_y, fire_hp, alpha_fire_lp)
		var crackle_pop := 1.0 if absf(rng) > 0.96 else 0.18
		var fire_env := clampf(1.0 - t / duration_s, 0.0, 1.0) * exp(-t * 0.85)
		var fire := fire_lp_y * crackle_pop * fire_env * 0.42

		var sample := clampf(boom + rumble + crunch + fire, -0.98, 0.98)
		var s16 := clampi(int(round(sample * 32767.0)), -32768, 32767)
		pcm.encode_s16(i * 2, s16)

	var wav := AudioStreamWAV.new()
	wav.format = AudioStreamWAV.FORMAT_16_BITS
	wav.stereo = false
	wav.mix_rate = int(mix_rate)
	wav.loop_mode = AudioStreamWAV.LOOP_DISABLED
	wav.data = pcm
	return wav


func set_muted(is_muted: bool) -> void:
	muted = is_muted


func is_muted() -> bool:
	return muted


func get_mix_rate() -> float:
	return _mix_rate


func get_buffer_length() -> float:
	return _buffer_length


func get_output_gain() -> float:
	return _output_gain


func get_active_stem_names() -> Array[String]:
	var names: Array[String] = []
	for key in _stem_players:
		names.append(str(key))
	return names


func _sync_profile_from_target_heli() -> void:
	if target_heli == null or target_heli.spec == null:
		return
	var spec := target_heli.spec
	var norm_id := spec.id.strip_edges().to_lower()
	if norm_id.is_empty():
		norm_id = "h125"
	var bcount := maxi(spec.blade_count, 1)
	var rpm := maxf(spec.main_rotor_rpm, 60.0)
	if (
		norm_id != _aircraft_id
		or bcount != _blade_count
		or not is_equal_approx(rpm, _rotor_rpm)
	):
		set_aircraft_profile(norm_id, bcount, rpm)


func _estimate_heli_g_load() -> float:
	if target_heli == null:
		return 1.0
	var custom_g: Variant = target_heli.get("g_load")
	if custom_g is float or custom_g is int:
		return maxf(float(custom_g), 0.2)
	var up_y := clampf(target_heli.global_basis.y.y, 0.25, 1.0)
	var bank_g := 1.0 / up_y
	var ang_g := target_heli.angular_velocity.length() * 0.35
	return clampf(bank_g + ang_g, 0.5, 3.0)


func _step_res75(x: float) -> float:
	var y := _res75_b0 * x + _res75_b2 * _res75_x2 - _res75_a1 * _res75_y1 - _res75_a2 * _res75_y2
	_res75_x2 = _res75_x1
	_res75_x1 = x
	_res75_y2 = _res75_y1
	_res75_y1 = y
	return y


func _step_res145(x: float) -> float:
	var y := (
		_res145_b0 * x
		+ _res145_b2 * _res145_x2
		- _res145_a1 * _res145_y1
		- _res145_a2 * _res145_y2
	)
	_res145_x2 = _res145_x1
	_res145_x1 = x
	_res145_y2 = _res145_y1
	_res145_y1 = y
	return y


func _recompute_filter_alphas() -> void:
	_alpha_155 = 1.0 - exp(-TAU * 155.0 / _mix_rate)
	_alpha_240 = 1.0 - exp(-TAU * 240.0 / _mix_rate)
	_alpha_420 = 1.0 - exp(-TAU * 420.0 / _mix_rate)
	_alpha_fenestron_lp = 1.0 - exp(-TAU * 1100.0 / _mix_rate)
	_alpha_wind_lp_210 = _alpha_240 * 0.88
	_alpha_swish_hp_280 = exp(-TAU * 280.0 / _mix_rate)
	_alpha_swish_lp_750 = 1.0 - exp(-TAU * 440.0 / _mix_rate)
	_alpha_breath_hp_2200 = exp(-TAU * 900.0 / _mix_rate)
	_alpha_breath_lp_3400 = 1.0 - exp(-TAU * 1650.0 / _mix_rate)

	# 75 Hz biquad BPF (Q = 2.6)
	var w75 := TAU * 75.0 / _mix_rate
	var alpha75 := sin(w75) / (2.0 * 2.6)
	var a0_75 := 1.0 + alpha75
	_res75_b0 = alpha75 / a0_75
	_res75_b2 = -alpha75 / a0_75
	_res75_a1 = (-2.0 * cos(w75)) / a0_75
	_res75_a2 = (1.0 - alpha75) / a0_75

	# 145 Hz biquad BPF (Q = 3.2)
	var w145 := TAU * 145.0 / _mix_rate
	var alpha145 := sin(w145) / (2.0 * 3.2)
	var a0_145 := 1.0 + alpha145
	_res145_b0 = alpha145 / a0_145
	_res145_b2 = -alpha145 / a0_145
	_res145_a1 = (-2.0 * cos(w145)) / a0_145
	_res145_a2 = (1.0 - alpha145) / a0_145


func _load_optional_ogg_stems() -> void:
	for stem_name in STEM_PATHS:
		var path: String = STEM_PATHS[stem_name]
		if not ResourceLoader.exists(path):
			continue
		var stream := ResourceLoader.load(path) as AudioStream
		if stream == null:
			continue
		if "loop" in stream:
			stream.set("loop", true)
		var p := AudioStreamPlayer.new()
		p.name = "Stem_%s" % stem_name
		p.bus = BUS_SFX
		p.stream = stream
		p.volume_db = master_volume_db
		add_child(p)
		p.play()
		_stem_players[stem_name] = p


func _update_stem_players(should_silence: bool) -> void:
	if _stem_players.is_empty():
		return
	var col := target_heli.collective if target_heli != null else 0.0
	var rpm := target_heli.rotor_rpm_pct if target_heli != null else 1.0
	var vrs := target_heli.vrs_intensity if target_heli != null else 0.0
	var speed := target_heli.airspeed_kmh if target_heli != null else 0.0

	for stem_name in _stem_players:
		var p := _stem_players[stem_name] as AudioStreamPlayer
		if p == null:
			continue
		if should_silence or _output_gain <= 0.005:
			p.volume_db = -80.0
			continue
		var gain_offset_db := linear_to_db(maxf(_output_gain, 0.001))
		match stem_name:
			"rotor_hover":
				p.pitch_scale = clampf(0.85 + 0.15 * rpm + 0.08 * col, 0.6, 1.35)
				p.volume_db = master_volume_db + linear_to_db(0.55 + 0.45 * col) + gain_offset_db
			"turbine":
				p.pitch_scale = clampf(0.90 + 0.22 * col, 0.7, 1.4)
				p.volume_db = master_volume_db - 4.0 + gain_offset_db
			"blade_slap":
				var slap := clampf(
					vrs * 0.8 + clampf((speed - 150.0) / 130.0, 0.0, 0.35),
					0.0,
					1.0,
				)
				p.volume_db = (
					-80.0
					if slap < 0.02
					else master_volume_db + linear_to_db(slap) + gain_offset_db
				)


func _next_rng() -> float:
	_noise_seed = (_noise_seed * 1664525 + 1013904223) & 0x7fffffff
	return (float(_noise_seed) / float(0x3fffffff)) - 1.0
