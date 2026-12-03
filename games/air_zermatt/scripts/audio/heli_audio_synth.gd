class_name HeliAudioSynth
extends Node
## Authentic 44.1 kHz H125 acoustic synthesizer, crash explosion SFX & AudioServer buses.

const MIX_RATE_HZ: float = 44100.0
const BUFFER_LENGTH_S: float = 0.18
const BUS_MASTER := &"Master"
const BUS_MUSIC := &"Music"
const BUS_SFX := &"SFX"
const CRASH_DURATION_S: float = 2.2
const STEM_PATHS: Dictionary = {
	"rotor_hover": "res://assets/audio/sfx/h125_rotor_hover_loop.ogg",
	"turbine": "res://assets/audio/sfx/h125_turbine_loop.ogg",
	"blade_slap": "res://assets/audio/sfx/h125_blade_slap_loop.ogg",
}

@export var enabled: bool = true
@export var muted: bool = false
@export var master_volume_db: float = -10.0
@export var target_heli: HeliBody

var _player: AudioStreamPlayer
var _crash_player: AudioStreamPlayer
var _crash_stream: AudioStreamWAV
var _crash_play_count: int = 0
var _playback: AudioStreamGeneratorPlayback
var _mix_rate: float = MIX_RATE_HZ
var _buffer_length: float = BUFFER_LENGTH_S
var _rotor_phase: float = 0.0
var _tail_phase: float = 0.0
var _noise_seed: int = 1234567
var _output_gain: float = 1.0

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

# 280-750 Hz blade-slice swish band-pass state.
var _swish_hp_prev_x: float = 0.0
var _swish_hp_prev_y: float = 0.0
var _swish_lp_y: float = 0.0

# 2.2-3.4 kHz soft airy turbine breath band-pass state.
var _breath_hp_prev_x: float = 0.0
var _breath_hp_prev_y: float = 0.0
var _breath_lp_y: float = 0.0

# Cascaded low-pass wind & sub-thump states.
var _rotor_lp_155: float = 0.0
var _slap_lp_240: float = 0.0
var _wind_lp_420_a: float = 0.0
var _wind_lp_420_b: float = 0.0

var _alpha_155: float = 0.0
var _alpha_240: float = 0.0
var _alpha_420: float = 0.0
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


func _process(delta: float) -> void:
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
		) * stem_duck * _output_gain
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
	var rotor_freq := 19.3 * safe_rpm
	var tail_freq := 69.5 * safe_rpm

	_rotor_phase = fmod(_rotor_phase + rotor_freq / _mix_rate, 1.0)
	_tail_phase = fmod(_tail_phase + tail_freq / _mix_rate, 1.0)

	var raw_rng := _next_rng()

	# 1) 3-Blade Main Rotor WOP-WOP-WOP (19.3 Hz * rpm):
	# Asymmetric aerodynamic blade-pass pulse exciting 75 Hz + 145 Hz chesty resonators
	# + 280-750 Hz blade-slice swish, scaled by collective, G-load turns & VRS descent.
	var blade_pulse := (
		pow(maxf(sin(_rotor_phase * TAU), 0.0), 4.0)
		* exp(-fmod(_rotor_phase, 1.0) * 3.2)
	)
	var g_excess := maxf(g_load - 1.0, 0.0)
	var load_scale := (
		0.58
		+ 0.65 * clampf(col, 0.0, 1.0)
		+ 0.48 * clampf(g_excess, 0.0, 2.0)
		+ 0.85 * clampf(vrs, 0.0, 1.0)
	)

	var excite := blade_pulse * (0.85 + 0.35 * raw_rng)
	var res75 := _step_res75(excite)
	var res145 := _step_res145(excite)
	_rotor_lp_155 = lerpf(_rotor_lp_155, blade_pulse * (0.4 + 0.6 * raw_rng), _alpha_155)
	var chesty_thump := (res75 * 1.15 + res145 * 0.70 + _rotor_lp_155 * 0.42) * load_scale

	# 280-750 Hz blade-slice air swish.
	var swish_hp := _alpha_swish_hp_280 * (_swish_hp_prev_y + raw_rng - _swish_hp_prev_x)
	_swish_hp_prev_x = raw_rng
	_swish_hp_prev_y = swish_hp
	_swish_lp_y = lerpf(_swish_lp_y, swish_hp, _alpha_swish_lp_750)
	var swish_env := 0.22 + 0.78 * blade_pulse
	var blade_swish := _swish_lp_y * swish_env * (0.09 + 0.14 * clampf(load_scale - 0.5, 0.0, 2.0))

	# VRS / high-speed blade-vortex slap accent.
	var slap_gain := clampf(
		vrs * 0.65 + clampf((speed_kmh - 155.0) / 130.0, 0.0, 0.25),
		0.0,
		0.80,
	)
	var slap_pulse := blade_pulse * slap_gain * 0.32
	_slap_lp_240 = lerpf(_slap_lp_240, slap_pulse, _alpha_240)

	# 2) 2-Blade Open Tail Rotor Bark (69.5 Hz * rpm):
	# Crisp odd harmonics (69.5 / 139 / 208 Hz) modulated by abs(yaw_input) & anti-torque load.
	var tp := _tail_phase * TAU
	var tail_wave := sin(tp) * 0.48 + sin(tp * 2.0) * 0.26 + sin(tp * 3.0) * 0.34
	var anti_torque := clampf(col * 0.65 + clampf(torque / 100.0, 0.0, 1.2) * 0.35, 0.0, 1.2)
	var tail_mod := (
		0.032 + 0.078 * clampf(absf(yaw_input), 0.0, 1.0) + 0.042 * anti_torque
	) * clampf(rpm, 0.15, 1.1)
	var tail_bark := tail_wave * tail_mod

	# 3) Soft Airy Turbine Breath (2.2-3.4 kHz band-passed noise, <= 0.018 gain, zero whistle).
	var breath_hp := _alpha_breath_hp_2200 * (_breath_hp_prev_y + raw_rng - _breath_hp_prev_x)
	_breath_hp_prev_x = raw_rng
	_breath_hp_prev_y = breath_hp
	_breath_lp_y = lerpf(_breath_lp_y, breath_hp, _alpha_breath_lp_3400)
	var breath_gain := minf(
		0.018,
		0.015 * clampf(0.45 + 0.55 * rpm, 0.2, 1.1) * (0.65 + 0.35 * clampf(col, 0.0, 1.0)),
	)
	var turbine_breath := _breath_lp_y * breath_gain

	# 4) Speed-gated (> 70 km/h) cascaded 420 Hz low-passed wind rush.
	var wind_gate := clampf((speed_kmh - 70.0) / 160.0, 0.0, 1.0)
	_wind_lp_420_a = lerpf(_wind_lp_420_a, raw_rng, _alpha_420)
	_wind_lp_420_b = lerpf(_wind_lp_420_b, _wind_lp_420_a, _alpha_420)
	var wind_rush := _wind_lp_420_b * wind_gate * 0.22

	var total := chesty_thump + blade_swish + _slap_lp_240 + tail_bark + turbine_breath + wind_rush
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
	_crash_player.volume_db = minf(master_volume_db + 6.0, 0.0)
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
	_alpha_swish_hp_280 = exp(-TAU * 280.0 / _mix_rate)
	_alpha_swish_lp_750 = 1.0 - exp(-TAU * 750.0 / _mix_rate)
	_alpha_breath_hp_2200 = exp(-TAU * 2200.0 / _mix_rate)
	_alpha_breath_lp_3400 = 1.0 - exp(-TAU * 3400.0 / _mix_rate)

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
