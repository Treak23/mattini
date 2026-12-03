class_name HeliAudioSynth
extends Node
## Procedural AudioStreamGenerator synthesizer for rotor, turbine, blade-slap & wind (SPEC §8).

@export var enabled: bool = true
@export var target_heli: HeliBody

var _player: AudioStreamPlayer
var _playback: AudioStreamGeneratorPlayback
var _mix_rate: float = 22050.0
var _rotor_phase: float = 0.0
var _turbine_phase: float = 0.0
var _slap_phase: float = 0.0
var _noise_seed: int = 1234567


func _ready() -> void:
	if not enabled or DisplayServer.get_name() == "headless":
		return
	_player = AudioStreamPlayer.new()
	_player.name = "SynthPlayer"
	_player.volume_db = -10.0
	var stream := AudioStreamGenerator.new()
	stream.mix_rate = _mix_rate
	stream.buffer_length = 0.1
	_player.stream = stream
	add_child(_player)
	_player.play()
	_playback = _player.get_stream_playback() as AudioStreamGeneratorPlayback


func _process(_delta: float) -> void:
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

	var rotor_freq := 19.3 * maxf(rpm, 0.25)
	var turbine_freq := 420.0 + 180.0 * col + clampf(torque - 85.0, 0.0, 30.0) * 4.5
	var slap_gain := clampf(vrs * 0.55 + clampf((speed - 140.0) / 140.0, 0.0, 0.25), 0.0, 0.65)
	var wind_gain := clampf(speed / 240.0, 0.02, 0.30)

	for _i in frames:
		_rotor_phase = fmod(_rotor_phase + rotor_freq / _mix_rate, 1.0)
		_turbine_phase = fmod(_turbine_phase + turbine_freq / _mix_rate, 1.0)
		_slap_phase = fmod(_slap_phase + (rotor_freq * 3.0) / _mix_rate, 1.0)

		var rotor_pulse := sin(_rotor_phase * TAU) * (0.25 + 0.35 * col)
		var turbine := sin(_turbine_phase * TAU) * (0.07 + 0.05 * col)
		var slap := pow(maxf(sin(_slap_phase * TAU), 0.0), 6.0) * slap_gain
		var white := _next_noise() * wind_gain
		var warn := 0.0
		if torque > 94.0 and fmod(_turbine_phase * 0.02, 1.0) < 0.5:
			warn = sin(_turbine_phase * TAU * 2.1) * 0.08
		var sample := clampf(rotor_pulse + turbine + slap + white + warn, -0.85, 0.85)
		_playback.push_frame(Vector2(sample, sample))


func _next_noise() -> float:
	_noise_seed = (_noise_seed * 1664525 + 1013904223) & 0x7fffffff
	return (float(_noise_seed) / float(0x3fffffff)) - 1.0
