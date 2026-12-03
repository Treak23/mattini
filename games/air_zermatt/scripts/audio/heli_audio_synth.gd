class_name HeliAudioSynth
extends Node
## Static-free 44.1 kHz helicopter synthesizer & .ogg stem loader (SPEC §8).

const MIX_RATE_HZ: float = 44100.0
const BUFFER_LENGTH_S: float = 0.18
const STEM_PATHS: Dictionary = {
	"rotor_hover": "res://assets/audio/sfx/h125_rotor_hover_loop.ogg",
	"turbine": "res://assets/audio/sfx/h125_turbine_loop.ogg",
	"blade_slap": "res://assets/audio/sfx/h125_blade_slap_loop.ogg",
	"music_valley": "res://assets/audio/music/summer_valley_01.ogg",
}

@export var enabled: bool = true
@export var muted: bool = false
@export var master_volume_db: float = -10.0
@export var target_heli: HeliBody

var _player: AudioStreamPlayer
var _playback: AudioStreamGeneratorPlayback
var _mix_rate: float = MIX_RATE_HZ
var _buffer_length: float = BUFFER_LENGTH_S
var _rotor_phase: float = 0.0
var _turbine_phase: float = 0.0
var _slap_phase: float = 0.0
var _noise_seed: int = 1234567
var _output_gain: float = 1.0

# Cascaded 1-pole low-pass filter states (eliminating harsh white-noise static).
var _rotor_lp_360: float = 0.0
var _rotor_lp_155: float = 0.0
var _slap_lp_240: float = 0.0
var _wind_lp_420_a: float = 0.0
var _wind_lp_420_b: float = 0.0

var _alpha_155: float = 0.0
var _alpha_240: float = 0.0
var _alpha_360: float = 0.0
var _alpha_420: float = 0.0

var _stem_players: Dictionary = {}


func _init() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	_recompute_filter_alphas()


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	_recompute_filter_alphas()
	if not enabled or DisplayServer.get_name() == "headless":
		return
	_load_optional_ogg_stems()
	_player = AudioStreamPlayer.new()
	_player.name = "SynthPlayer"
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

	# Duck procedural synth gently if external rotor/turbine .ogg stems are driving audio.
	var stem_duck := 0.30 if _stem_players.has("rotor_hover") else 1.0

	for _i in frames:
		var sample := synthesize_frame(col, rpm, vrs, speed, torque) * stem_duck * _output_gain
		_playback.push_frame(Vector2(sample, sample))


func synthesize_frame(
	col: float,
	rpm: float,
	vrs: float,
	speed_kmh: float,
	torque: float
) -> float:
	var rotor_freq := 19.3 * maxf(rpm, 0.25)
	var turbine_freq := 420.0 + 180.0 * col + clampf(torque - 85.0, 0.0, 30.0) * 4.5
	var slap_gain := clampf(vrs * 0.55 + clampf((speed_kmh - 155.0) / 130.0, 0.0, 0.22), 0.0, 0.65)
	var wind_gate := clampf((speed_kmh - 70.0) / 160.0, 0.0, 1.0)

	_rotor_phase = fmod(_rotor_phase + rotor_freq / _mix_rate, 1.0)
	_turbine_phase = fmod(_turbine_phase + turbine_freq / _mix_rate, 1.0)
	_slap_phase = fmod(_slap_phase + rotor_freq / _mix_rate, 1.0)

	var raw_rng := _next_rng()

	# Cascaded 1-pole LPF (360 Hz -> 155 Hz) shaping a warm 3-blade rotor air-thump.
	_rotor_lp_360 = lerpf(_rotor_lp_360, raw_rng, _alpha_360)
	_rotor_lp_155 = lerpf(_rotor_lp_155, _rotor_lp_360, _alpha_155)
	var blade_env := 0.45 + 0.55 * pow(maxf(sin(_rotor_phase * TAU), 0.0), 2.0)
	var rotor_thump := (
		sin(_rotor_phase * TAU) * (0.20 + 0.24 * col)
		+ sin(_rotor_phase * TAU * 2.0) * 0.06
		+ _rotor_lp_155 * blade_env * (1.15 + 0.95 * col)
	)

	# Subtle low-gain (0.025) smooth turbine harmonic.
	var turbine := (
		sin(_turbine_phase * TAU) + 0.22 * sin(_turbine_phase * TAU * 2.0)
	) * 0.025

	# Low-passed blade-vortex slap for steep descents/VRS.
	var slap_pulse := pow(maxf(sin(_slap_phase * TAU), 0.0), 5.0) * slap_gain * 0.35
	_slap_lp_240 = lerpf(_slap_lp_240, slap_pulse, _alpha_240)

	# Speed-gated (> 70 km/h) cascaded 420 Hz low-passed wind rush.
	_wind_lp_420_a = lerpf(_wind_lp_420_a, raw_rng, _alpha_420)
	_wind_lp_420_b = lerpf(_wind_lp_420_b, _wind_lp_420_a, _alpha_420)
	var wind_rush := _wind_lp_420_b * wind_gate * 0.30

	var warn := 0.0
	if torque > 96.0 and fmod(_turbine_phase * 0.02, 1.0) < 0.5:
		warn = sin(_turbine_phase * TAU * 2.1) * 0.04

	return clampf(rotor_thump + turbine + _slap_lp_240 + wind_rush + warn, -0.85, 0.85)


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


func _recompute_filter_alphas() -> void:
	_alpha_155 = 1.0 - exp(-TAU * 155.0 / _mix_rate)
	_alpha_240 = 1.0 - exp(-TAU * 240.0 / _mix_rate)
	_alpha_360 = 1.0 - exp(-TAU * 360.0 / _mix_rate)
	_alpha_420 = 1.0 - exp(-TAU * 420.0 / _mix_rate)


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
		p.stream = stream
		p.volume_db = master_volume_db if stem_name != "music_valley" else master_volume_db - 4.0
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
				var slap := clampf(vrs * 0.8 + clampf((speed - 150.0) / 130.0, 0.0, 0.35), 0.0, 1.0)
				p.volume_db = -80.0 if slap < 0.02 else master_volume_db + linear_to_db(slap) + gain_offset_db
			"music_valley":
				p.volume_db = master_volume_db - 5.0 + gain_offset_db


func _next_rng() -> float:
	_noise_seed = (_noise_seed * 1664525 + 1013904223) & 0x7fffffff
	return (float(_noise_seed) / float(0x3fffffff)) - 1.0
