class_name RadioAudioSynth
extends Node
## Procedural 44.1 kHz VHF radio squelch, rescue pager & cockpit caution synth.

const MIX_RATE_HZ: float = 44100.0
const PTT_SQUELCH_DURATION_S: float = 0.045
const PAGER_ALERT_DURATION_S: float = 0.42
const CAUTION_RADAR_ALT_DURATION_S: float = 0.28
const CAUTION_OVER_TORQUE_DURATION_S: float = 0.34
const CAUTION_HOOK_LATCH_DURATION_S: float = 0.14
const CAUTION_DEFAULT_DURATION_S: float = 0.18

@export var enabled: bool = true
@export var muted: bool = false
@export var volume_db: float = -6.0

var _ptt_open_wav: AudioStreamWAV
var _ptt_close_wav: AudioStreamWAV
var _pager_wav: AudioStreamWAV
var _caution_wavs: Dictionary = {}
var _players: Dictionary = {}
var _play_counts: Dictionary = {}
var _last_played_kind: String = ""


func _init() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	HeliAudioSynth.ensure_audio_buses()


func _ready() -> void:
	process_mode = Node.PROCESS_MODE_ALWAYS
	HeliAudioSynth.ensure_audio_buses()


func set_muted(is_muted: bool) -> void:
	muted = is_muted


func is_muted() -> bool:
	return muted


func get_play_count(kind: String) -> int:
	return int(_play_counts.get(kind, 0))


func get_last_played_kind() -> String:
	return _last_played_kind


func play_ptt_squelch(is_open: bool = true) -> AudioStreamWAV:
	HeliAudioSynth.ensure_audio_buses()
	var wav: AudioStreamWAV
	if is_open:
		if _ptt_open_wav == null:
			_ptt_open_wav = build_ptt_squelch_wav(true, MIX_RATE_HZ, PTT_SQUELCH_DURATION_S)
		wav = _ptt_open_wav
	else:
		if _ptt_close_wav == null:
			_ptt_close_wav = build_ptt_squelch_wav(false, MIX_RATE_HZ, PTT_SQUELCH_DURATION_S)
		wav = _ptt_close_wav
	var key := "ptt_open" if is_open else "ptt_close"
	return _trigger_wav(key, wav)


func play_rescue_pager_alert() -> AudioStreamWAV:
	HeliAudioSynth.ensure_audio_buses()
	if _pager_wav == null:
		_pager_wav = build_rescue_pager_alert_wav(MIX_RATE_HZ, PAGER_ALERT_DURATION_S)
	return _trigger_wav("rescue_pager", _pager_wav)


func play_caution_chime(kind: String) -> AudioStreamWAV:
	HeliAudioSynth.ensure_audio_buses()
	var norm_kind := kind.strip_edges().to_lower()
	if not _caution_wavs.has(norm_kind):
		_caution_wavs[norm_kind] = build_caution_chime_wav(norm_kind, MIX_RATE_HZ)
	var wav: AudioStreamWAV = _caution_wavs[norm_kind]
	return _trigger_wav("caution_%s" % norm_kind, wav)


static func build_ptt_squelch_wav(
	is_open: bool = true,
	mix_rate: float = MIX_RATE_HZ,
	duration_s: float = PTT_SQUELCH_DURATION_S,
) -> AudioStreamWAV:
	var total_samples := maxi(int(round(mix_rate * duration_s)), 1)
	var pcm := PackedByteArray()
	pcm.resize(total_samples * 2)

	var seed_val: int = 135792468 if is_open else 246813579
	var hp_alpha := exp(-TAU * 1200.0 / mix_rate)
	var lp_alpha := 1.0 - exp(-TAU * 2800.0 / mix_rate)
	var hp_prev_x: float = 0.0
	var hp_prev_y: float = 0.0
	var lp_y1: float = 0.0
	var lp_y2: float = 0.0
	var click_phase: float = 0.0

	for i in total_samples:
		var t := float(i) / mix_rate
		var norm_t := clampf(t / maxf(duration_s, 0.001), 0.0, 1.0)
		seed_val = (seed_val * 1664525 + 1013904223) & 0x7fffffff
		var rng := (float(seed_val) / float(0x3fffffff)) - 1.0

		# Band-pass 1.2 - 2.8 kHz VHF static burst.
		var hp_y := hp_alpha * (hp_prev_y + rng - hp_prev_x)
		hp_prev_x = rng
		hp_prev_y = hp_y
		lp_y1 = lerpf(lp_y1, hp_y, lp_alpha)
		lp_y2 = lerpf(lp_y2, lp_y1, lp_alpha)

		var static_env := (
			clampf(t / 0.003, 0.0, 1.0) * clampf((duration_s - t) / 0.008, 0.0, 1.0)
		)
		var burst := lp_y2 * static_env * (0.68 if is_open else 0.56)

		# Subtle 1050 Hz mic click near start (open) or tail (close).
		click_phase = fmod(click_phase + 1050.0 / mix_rate, 1.0)
		var click_center := 0.005 if is_open else maxf(duration_s - 0.010, 0.010)
		var click_dist := absf(t - click_center)
		var click_env := exp(-click_dist * 340.0)
		var mic_click := sin(click_phase * TAU) * click_env * 0.24

		var edge_fade := clampf((1.0 - norm_t) * 16.0, 0.0, 1.0)
		var sample := clampf((burst + mic_click) * edge_fade, -0.95, 0.95)
		var s16 := clampi(int(round(sample * 32767.0)), -32768, 32767)
		pcm.encode_s16(i * 2, s16)

	return _make_wav_stream(pcm, mix_rate)


static func build_rescue_pager_alert_wav(
	mix_rate: float = MIX_RATE_HZ,
	duration_s: float = PAGER_ALERT_DURATION_S,
) -> AudioStreamWAV:
	var total_samples := maxi(int(round(mix_rate * duration_s)), 1)
	var pcm := PackedByteArray()
	pcm.resize(total_samples * 2)

	var phase: float = 0.0
	var tone1_end := duration_s * 0.45
	var tone2_start := duration_s * 0.48

	for i in total_samples:
		var t := float(i) / mix_rate
		var sample := 0.0
		if t < tone1_end:
			var env1 := clampf(t / 0.006, 0.0, 1.0) * exp(-maxf(t - 0.02, 0.0) * 5.2)
			var tail1 := clampf((tone1_end - t) / 0.012, 0.0, 1.0)
			phase = fmod(phase + 740.0 / mix_rate, 1.0)
			var tone1 := sin(phase * TAU) + 0.14 * sin(phase * TAU * 2.0)
			sample = tone1 * env1 * tail1 * 0.48
		elif t >= tone2_start:
			var t2 := t - tone2_start
			var env2 := clampf(t2 / 0.006, 0.0, 1.0) * exp(-maxf(t2 - 0.02, 0.0) * 4.4)
			var tail2 := clampf((duration_s - t) / 0.018, 0.0, 1.0)
			phase = fmod(phase + 1120.0 / mix_rate, 1.0)
			var tone2 := sin(phase * TAU) + 0.14 * sin(phase * TAU * 2.0)
			sample = tone2 * env2 * tail2 * 0.52

		var clamped := clampf(sample, -0.95, 0.95)
		var s16 := clampi(int(round(clamped * 32767.0)), -32768, 32767)
		pcm.encode_s16(i * 2, s16)

	return _make_wav_stream(pcm, mix_rate)


static func build_caution_chime_wav(
	kind: String,
	mix_rate: float = MIX_RATE_HZ,
) -> AudioStreamWAV:
	var norm_kind := kind.strip_edges().to_lower()
	match norm_kind:
		"radar_alt":
			return _build_radar_alt_wav(mix_rate)
		"over_torque":
			return _build_over_torque_wav(mix_rate)
		"hook_latch":
			return _build_hook_latch_wav(mix_rate)
		_:
			return _build_generic_caution_wav(mix_rate)


static func _build_radar_alt_wav(mix_rate: float) -> AudioStreamWAV:
	var duration_s := CAUTION_RADAR_ALT_DURATION_S
	var total_samples := maxi(int(round(mix_rate * duration_s)), 1)
	var pcm := PackedByteArray()
	pcm.resize(total_samples * 2)
	var phase: float = 0.0

	for i in total_samples:
		var t := float(i) / mix_rate
		var pulse_idx := 0 if t < duration_s * 0.5 else 1
		var local_t := t if pulse_idx == 0 else t - duration_s * 0.5
		var pulse_len := duration_s * 0.5
		var active := local_t < pulse_len * 0.84
		var sample := 0.0
		if active:
			var freq := lerpf(920.0, 620.0, clampf(local_t / (pulse_len * 0.84), 0.0, 1.0))
			phase = fmod(phase + freq / mix_rate, 1.0)
			var env := clampf(local_t / 0.004, 0.0, 1.0)
			env *= clampf((pulse_len * 0.84 - local_t) / 0.012, 0.0, 1.0)
			sample = (sin(phase * TAU) * 0.85 + sin(phase * TAU * 2.0) * 0.15) * env * 0.50

		var s16 := clampi(int(round(clampf(sample, -0.95, 0.95) * 32767.0)), -32768, 32767)
		pcm.encode_s16(i * 2, s16)

	return _make_wav_stream(pcm, mix_rate)


static func _build_over_torque_wav(mix_rate: float) -> AudioStreamWAV:
	var duration_s := CAUTION_OVER_TORQUE_DURATION_S
	var total_samples := maxi(int(round(mix_rate * duration_s)), 1)
	var pcm := PackedByteArray()
	pcm.resize(total_samples * 2)
	var phase_a: float = 0.0
	var phase_b: float = 0.0
	var step_len := duration_s / 3.0

	for i in total_samples:
		var t := float(i) / mix_rate
		var local_t := fmod(t, step_len)
		var sample := 0.0
		if local_t < step_len * 0.68:
			phase_a = fmod(phase_a + 1380.0 / mix_rate, 1.0)
			phase_b = fmod(phase_b + 1760.0 / mix_rate, 1.0)
			var env := clampf(local_t / 0.003, 0.0, 1.0)
			env *= clampf((step_len * 0.68 - local_t) / 0.008, 0.0, 1.0)
			sample = (sin(phase_a * TAU) * 0.55 + sin(phase_b * TAU) * 0.45) * env * 0.52

		var s16 := clampi(int(round(clampf(sample, -0.95, 0.95) * 32767.0)), -32768, 32767)
		pcm.encode_s16(i * 2, s16)

	return _make_wav_stream(pcm, mix_rate)


static func _build_hook_latch_wav(mix_rate: float) -> AudioStreamWAV:
	var duration_s := CAUTION_HOOK_LATCH_DURATION_S
	var total_samples := maxi(int(round(mix_rate * duration_s)), 1)
	var pcm := PackedByteArray()
	pcm.resize(total_samples * 2)
	var thud_phase: float = 0.0
	var ping_phase: float = 0.0
	var seed_val: int = 55667788
	var lp_y: float = 0.0
	var lp_alpha := 1.0 - exp(-TAU * 1500.0 / mix_rate)

	for i in total_samples:
		var t := float(i) / mix_rate
		seed_val = (seed_val * 1664525 + 1013904223) & 0x7fffffff
		var rng := (float(seed_val) / float(0x3fffffff)) - 1.0
		lp_y = lerpf(lp_y, rng, lp_alpha)

		var thud_freq := lerpf(150.0, 56.0, clampf(t / 0.06, 0.0, 1.0))
		thud_phase = fmod(thud_phase + thud_freq / mix_rate, 1.0)
		var thud_env := clampf(t / 0.002, 0.0, 1.0) * exp(-t * 28.0)
		var thud := sin(thud_phase * TAU) * thud_env * 0.65

		ping_phase = fmod(ping_phase + 840.0 / mix_rate, 1.0)
		var ping_env := clampf(t / 0.001, 0.0, 1.0) * exp(-t * 48.0)
		var ping := sin(ping_phase * TAU) * ping_env * 0.34

		var clack := lp_y * exp(-t * 36.0) * 0.35
		var sample := clampf(thud + ping + clack, -0.95, 0.95)
		var s16 := clampi(int(round(sample * 32767.0)), -32768, 32767)
		pcm.encode_s16(i * 2, s16)

	return _make_wav_stream(pcm, mix_rate)


static func _build_generic_caution_wav(mix_rate: float) -> AudioStreamWAV:
	var duration_s := CAUTION_DEFAULT_DURATION_S
	var total_samples := maxi(int(round(mix_rate * duration_s)), 1)
	var pcm := PackedByteArray()
	pcm.resize(total_samples * 2)
	var phase: float = 0.0

	for i in total_samples:
		var t := float(i) / mix_rate
		phase = fmod(phase + 880.0 / mix_rate, 1.0)
		var env := clampf(t / 0.005, 0.0, 1.0) * exp(-t * 10.0)
		var sample := clampf(sin(phase * TAU) * env * 0.45, -0.95, 0.95)
		var s16 := clampi(int(round(sample * 32767.0)), -32768, 32767)
		pcm.encode_s16(i * 2, s16)

	return _make_wav_stream(pcm, mix_rate)


static func _make_wav_stream(pcm: PackedByteArray, mix_rate: float) -> AudioStreamWAV:
	var wav := AudioStreamWAV.new()
	wav.format = AudioStreamWAV.FORMAT_16_BITS
	wav.stereo = false
	wav.mix_rate = int(mix_rate)
	wav.loop_mode = AudioStreamWAV.LOOP_DISABLED
	wav.data = pcm
	return wav


func _trigger_wav(kind_key: String, wav: AudioStreamWAV) -> AudioStreamWAV:
	_last_played_kind = kind_key
	_play_counts[kind_key] = int(_play_counts.get(kind_key, 0)) + 1
	if _is_audio_output_blocked():
		return wav
	if not is_inside_tree():
		return wav

	var player: AudioStreamPlayer = _players.get(kind_key)
	if player == null or not is_instance_valid(player):
		player = AudioStreamPlayer.new()
		player.name = "RadioSynth_%s" % kind_key
		player.bus = HeliAudioSynth.BUS_SFX
		player.process_mode = Node.PROCESS_MODE_ALWAYS
		add_child(player)
		_players[kind_key] = player

	player.bus = HeliAudioSynth.BUS_SFX
	player.volume_db = volume_db
	player.stream = wav
	player.play()
	return wav


func _is_audio_output_blocked() -> bool:
	if muted or not enabled:
		return true
	if DisplayServer.get_name() == "headless":
		return true
	var sfx_idx := AudioServer.get_bus_index(HeliAudioSynth.BUS_SFX)
	if sfx_idx != -1 and AudioServer.is_bus_mute(sfx_idx):
		return true
	if AudioServer.bus_count > 0 and AudioServer.is_bus_mute(0):
		return true
	return false
