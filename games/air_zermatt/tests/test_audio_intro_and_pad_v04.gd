extends GutTest
## v0.4.0 tests for CameraRig smoothing/crash/intro, SteamControllerBootstrap + lizard-mode,
## run_air_zermatt.sh, HeliAudioSynth H125 acoustic model + crash boom, MusicPlayer,
## PauseMenu audio sliders & High default, and IntroSequence.


func after_each() -> void:
	SteamControllerMapper.clear_test_lizard_overrides()


func test_project_v040_settings_and_steam_autoload() -> void:
	assert_eq(str(ProjectSettings.get_setting("application/config/version")), "0.4.0")
	assert_eq(int(ProjectSettings.get_setting("application/run/max_fps")), 0)
	assert_true(bool(ProjectSettings.get_setting("physics/common/physics_interpolation")))
	assert_eq(int(ProjectSettings.get_setting("rendering/anti_aliasing/quality/msaa_3d")), 2)
	assert_false(bool(ProjectSettings.get_setting("rendering/anti_aliasing/quality/use_taa")))
	assert_true(bool(ProjectSettings.get_setting("rendering/environment/ssao/half_size")))
	assert_true(bool(ProjectSettings.get_setting("rendering/environment/ssil/half_size")))

	var autoload := get_tree().root.get_node_or_null("SteamControllerBootstrap")
	assert_not_null(autoload, "SteamControllerBootstrap autoload must exist in SceneTree")
	assert_true(autoload is SteamControllerMapper)
	assert_true(SteamControllerMapper.is_installed())


func test_camera_rig_exp_smoothing_crash_focus_and_intro_override() -> void:
	assert_almost_eq(CameraRig.exp_smooth(10.5, 0.05), 1.0 - exp(-10.5 * 0.05), 0.0001)
	assert_almost_eq(
		CameraRig.exp_smooth(10.5, 0.25),
		CameraRig.exp_smooth(10.5, 0.05),
		0.0001,
		"exp_smooth must cap dt at 0.05 to prevent frame-spike rubber-banding",
	)

	var scene := ResourceLoader.load("res://scenes/helicopters/h125.tscn") as PackedScene
	var heli := scene.instantiate() as HeliBody
	heli.read_player_input = false
	heli.freeze = true
	heli.position = Vector3(10.0, 1625.0, -20.0)
	add_child_autofree(heli)

	var rig := CameraRig.new()
	rig.target_heli = heli
	add_child_autofree(rig)
	await get_tree().process_frame

	# Intro override locks transform and FOV cleanly.
	var custom_xf := Transform3D(Basis.IDENTITY, Vector3(-24.0, 1643.0, -58.0))
	rig.set_intro_override(true, custom_xf, 64.0)
	assert_true(rig.is_intro_override_active())
	rig._process(0.016)
	assert_almost_eq(rig.camera.global_position.distance_to(custom_xf.origin), 0.0, 0.01)
	assert_almost_eq(rig.camera.fov, 64.0, 0.05)

	rig.set_intro_override(false, Transform3D.IDENTITY, CameraRig.DIORAMA_BASE_FOV)
	assert_false(rig.is_intro_override_active())
	assert_almost_eq(rig.camera.fov, CameraRig.DIORAMA_BASE_FOV, 0.05)

	# Crash focus orbits wrecked helicopter at ~16 m.
	rig.set_crash_focus(true)
	assert_true(rig.is_crash_focus_active())
	for _i in 80:
		rig._process(0.04)
	var anchor := heli.global_position + Vector3(0.0, 1.2, 0.0)
	var dist := rig.camera.global_position.distance_to(anchor)
	assert_almost_eq(dist, 16.0, 0.4)
	var pos_before := rig.camera.global_position
	for _i in 20:
		rig._process(0.04)
	assert_gt(rig.camera.global_position.distance_to(pos_before), 0.3, "Crash focus must orbit")

	rig.set_crash_focus(false)
	assert_false(rig.is_crash_focus_active())


func test_steam_lizard_mode_detector_and_launch_script() -> void:
	# Reading the real sysfs path (or missing path) must never crash.
	var real_val := SteamControllerMapper.read_hid_steam_lizard_mode()
	assert_true(real_val is String)

	var autoload := get_tree().root.get_node_or_null(
		"SteamControllerBootstrap"
	) as SteamControllerMapper
	assert_not_null(autoload)
	watch_signals(autoload)

	SteamControllerMapper.set_test_lizard_overrides("Y", true, false)
	assert_true(SteamControllerMapper.needs_lizard_mode_switch_hint())
	var expected_hint := (
		"Steam Controller in Linux Desktop Mode: Hold Menu (≡) for 2 s until it buzzes "
		+ "to switch to Gamepad Mode!"
	)
	assert_eq(SteamControllerMapper.get_lizard_mode_hint_text(), expected_hint)
	assert_signal_emitted_with_parameters(
		autoload, "lizard_mode_hint_changed", [true, expected_hint]
	)

	# Small motion below deadzone (0.15) does not clear hint.
	var small_motion := InputEventJoypadMotion.new()
	small_motion.device = 0
	small_motion.axis = JOY_AXIS_LEFT_X
	small_motion.axis_value = 0.15
	autoload._input(small_motion)
	assert_true(SteamControllerMapper.needs_lizard_mode_switch_hint())

	# Real joypad button press clears hint and emits false.
	var btn_ev := InputEventJoypadButton.new()
	btn_ev.device = 0
	btn_ev.button_index = JOY_BUTTON_A
	btn_ev.pressed = true
	autoload._input(btn_ev)
	assert_true(SteamControllerMapper.has_received_joypad_input())
	assert_false(SteamControllerMapper.needs_lizard_mode_switch_hint())
	assert_eq(SteamControllerMapper.get_lizard_mode_hint_text(), "")
	assert_signal_emitted_with_parameters(autoload, "lizard_mode_hint_changed", [false, ""])

	# Verify temp lizard_mode file reader works too.
	var tmp_path := "user://test_lizard_mode_flag.txt"
	var wf := FileAccess.open(tmp_path, FileAccess.WRITE)
	wf.store_string("Y\n")
	wf.close()
	SteamControllerMapper.set_test_lizard_overrides(null, true, false, tmp_path)
	assert_true(SteamControllerMapper.needs_lizard_mode_switch_hint())
	DirAccess.remove_absolute(ProjectSettings.globalize_path(tmp_path))

	# Verify executable run_air_zermatt.sh with both Steam Controller GUIDs.
	var sh_res := "res://run_air_zermatt.sh"
	assert_true(FileAccess.file_exists(sh_res))
	var sh_text := FileAccess.get_file_as_string(sh_res)
	assert_true("SDL_GAMECONTROLLERCONFIG" in sh_text)
	assert_true("030095bade2800000413000011010000" in sh_text)
	assert_true("03000000de2800000413000011010000" in sh_text)
	assert_true("exec godot --path" in sh_text)
	var sh_abs := ProjectSettings.globalize_path(sh_res)
	var exit_code := OS.execute("test", ["-x", sh_abs])
	assert_eq(exit_code, 0, "run_air_zermatt.sh must be executable (+x)")


func test_heli_audio_synth_h125_model_buses_and_crash_explosion() -> void:
	HeliAudioSynth.ensure_audio_buses()
	var music_idx := AudioServer.get_bus_index("Music")
	var sfx_idx := AudioServer.get_bus_index("SFX")
	assert_gt(music_idx, 0)
	assert_gt(sfx_idx, 0)
	assert_eq(AudioServer.get_bus_send(music_idx), &"Master")
	assert_eq(AudioServer.get_bus_send(sfx_idx), &"Master")

	var synth_low := HeliAudioSynth.new()
	add_child_autofree(synth_low)
	var synth_load := HeliAudioSynth.new()
	add_child_autofree(synth_load)
	var synth_yaw := HeliAudioSynth.new()
	add_child_autofree(synth_yaw)

	var rms_low := _measure_synth_rms(synth_low, 0.25, 1.0, 0.0, 10.0, 30.0, 0.0, 1.0, 4410)
	var rms_load := _measure_synth_rms(synth_load, 0.85, 1.0, 0.65, 140.0, 90.0, 0.0, 1.8, 4410)
	var rms_yaw := _measure_synth_rms(synth_yaw, 0.25, 1.0, 0.0, 10.0, 30.0, 1.0, 1.0, 4410)

	assert_gt(rms_low, 0.01, "Rotor WOP-WOP must produce audible low-end output")
	assert_gt(rms_load, rms_low * 1.4, "Collective + G-load + VRS must raise rotor thump energy")
	assert_gt(rms_yaw, rms_low, "Yaw input must modulate tail rotor bark energy")

	var wav := synth_low.play_crash_explosion()
	assert_not_null(wav)
	assert_eq(wav.format, AudioStreamWAV.FORMAT_16_BITS)
	assert_eq(wav.mix_rate, 44100)
	var expected_bytes := int(round(44100.0 * 2.2)) * 2
	assert_eq(wav.data.size(), expected_bytes)

	# Early boom (first 0.15 s) has strong peak, late tail (last 0.2 s) decays smoothly.
	var early_peak := 0
	for i in range(0, 6615):
		early_peak = maxi(early_peak, absi(wav.data.decode_s16(i * 2)))
	var late_peak := 0
	for i in range(88200, 97020):
		late_peak = maxi(late_peak, absi(wav.data.decode_s16(i * 2)))
	assert_gt(early_peak, 12000, "Explosion boom must hit hard")
	assert_lt(late_peak, early_peak / 3, "Fire/debris tail must decay smoothly")


func test_music_player_scanning_persistence_and_pause_menu_audio_sliders() -> void:
	var tmp_dir := "user://test_music_scan_dir"
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(tmp_dir))
	for fname in [
		"01_alps.mp3",
		"02_glacier.ogg",
		"03_pad.wav",
		"04_exported.mp3.import",
		"05_unsupported.m4a",
	]:
		var f := FileAccess.open("%s/%s" % [tmp_dir, fname], FileAccess.WRITE)
		f.store_string("stub")
		f.close()

	var scanned := MusicPlayer.scan_music_tracks(tmp_dir)
	assert_eq(scanned.size(), 4, "Should include .mp3/.ogg/.wav and strip .import, skip .m4a")
	assert_has(scanned, "%s/01_alps.mp3" % tmp_dir)
	assert_has(scanned, "%s/02_glacier.ogg" % tmp_dir)
	assert_has(scanned, "%s/03_pad.wav" % tmp_dir)
	assert_has(scanned, "%s/04_exported.mp3" % tmp_dir)
	for s in scanned:
		assert_false(s.ends_with(".m4a"))
		assert_false(s.ends_with(".import"))

	var cfg_path := "user://test_audio_settings_v04.cfg"
	if FileAccess.file_exists(cfg_path):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(cfg_path))

	var mp := MusicPlayer.new()
	mp.music_directory = tmp_dir
	mp.settings_path = cfg_path
	mp.auto_start = false
	add_child_autofree(mp)
	await get_tree().process_frame

	assert_eq(mp.process_mode, Node.PROCESS_MODE_ALWAYS)
	assert_true(mp.music_enabled)
	assert_almost_eq(mp.music_volume, 0.70, 0.001)
	assert_true(mp.sfx_enabled)
	assert_almost_eq(mp.sfx_volume, 0.85, 0.001)

	mp.apply_audio_settings(false, 0.42, true, 0.91)
	var music_idx := AudioServer.get_bus_index("Music")
	var sfx_idx := AudioServer.get_bus_index("SFX")
	assert_true(AudioServer.is_bus_mute(music_idx))
	assert_false(AudioServer.is_bus_mute(sfx_idx))
	assert_almost_eq(db_to_linear(AudioServer.get_bus_volume_db(music_idx)), 0.42, 0.02)
	assert_almost_eq(db_to_linear(AudioServer.get_bus_volume_db(sfx_idx)), 0.91, 0.02)

	var mp2 := MusicPlayer.new()
	mp2.music_directory = tmp_dir
	mp2.settings_path = cfg_path
	mp2.auto_start = false
	add_child_autofree(mp2)
	await get_tree().process_frame
	assert_false(mp2.music_enabled)
	assert_almost_eq(mp2.music_volume, 0.42, 0.001)
	assert_true(mp2.sfx_enabled)
	assert_almost_eq(mp2.sfx_volume, 0.91, 0.001)

	# Cleanup temp files and restore default buses.
	DirAccess.remove_absolute(ProjectSettings.globalize_path(cfg_path))
	for fname in [
		"01_alps.mp3",
		"02_glacier.ogg",
		"03_pad.wav",
		"04_exported.mp3.import",
		"05_unsupported.m4a",
	]:
		DirAccess.remove_absolute(ProjectSettings.globalize_path("%s/%s" % [tmp_dir, fname]))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(tmp_dir))
	mp2.apply_audio_settings(true, 0.70, true, 0.85)

	# Verify README.md exists and documents .mp3 & .m4a warning.
	assert_true(FileAccess.file_exists("res://assets/audio/music/README.md"))
	var readme := FileAccess.get_file_as_string("res://assets/audio/music/README.md")
	assert_true(".mp3" in readme and ".m4a" in readme)

	# Verify runtime fallback loads raw unimported audio files without .import sidecars.
	var raw_dir := "user://test_unimported_music_v04"
	var wav_path := "%s/raw_tone.wav" % raw_dir
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(raw_dir))
	var wf := FileAccess.open(wav_path, FileAccess.WRITE)
	wf.store_buffer(_make_minimal_wav_bytes(22050, 2205))
	wf.close()

	var decoded := MusicPlayer.load_audio_stream_any(wav_path)
	assert_not_null(decoded, "Unimported WAV without .import sidecar must load via buffer fallback")
	var mp_raw := MusicPlayer.new()
	mp_raw.music_directory = raw_dir
	mp_raw.settings_path = cfg_path
	mp_raw.auto_start = true
	add_child_autofree(mp_raw)
	await get_tree().process_frame
	assert_eq(mp_raw.get_current_track_path(), wav_path)
	assert_not_null(mp_raw.get_player().stream)

	DirAccess.remove_absolute(ProjectSettings.globalize_path(wav_path))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(raw_dir))
	if FileAccess.file_exists(cfg_path):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(cfg_path))

	# Verify PauseMenu High default and Music/SFX sliders.
	var menu := PauseMenu.new()
	add_child_autofree(menu)
	await get_tree().process_frame
	assert_eq(menu.graphics_quality, "High")
	assert_not_null(menu.find_child("MusicToggleButton", true, false))
	assert_not_null(menu.find_child("MusicVolumeSlider", true, false))
	assert_not_null(menu.find_child("SfxToggleButton", true, false))
	assert_not_null(menu.find_child("SfxVolumeSlider", true, false))


func test_intro_sequence_auto_skip_spool_sweep_and_input_skip() -> void:
	var scene := ResourceLoader.load("res://scenes/helicopters/h125.tscn") as PackedScene
	var heli := scene.instantiate() as HeliBody
	heli.read_player_input = false
	heli.freeze = true
	heli.position = Vector3(0.0, 1620.0, 0.0)
	add_child_autofree(heli)

	var rig := CameraRig.new()
	rig.target_heli = heli
	add_child_autofree(rig)

	var intro := IntroSequence.new()
	add_child_autofree(intro)
	await get_tree().process_frame
	watch_signals(intro)

	# In headless/GUT default start_intro auto-skips cleanly.
	intro.start_intro(heli, rig)
	assert_false(intro.is_active)
	assert_true(intro.was_skipped)
	assert_signal_emitted(intro, "intro_finished")

	# Interactive mode: spools 0.18 -> 1.0 over 4.5 s and sweeps camera from (-34, 18, -38).
	intro.start_intro(heli, rig, true)
	assert_true(intro.is_active)
	assert_true(intro.visible)
	assert_almost_eq(heli.rotor_rpm_pct, 0.18, 0.01)
	assert_true(rig.is_intro_override_active())
	var expected_start := heli.global_position + Vector3(-34.0, 18.0, -38.0)
	assert_almost_eq(rig.camera.global_position.distance_to(expected_start), 0.0, 0.15)
	assert_true("Matterhorn Rescue" in intro.get_subtitle_label().text)

	intro.step_intro(2.25)
	assert_gt(heli.rotor_rpm_pct, 0.5)
	assert_lt(heli.rotor_rpm_pct, 0.7)
	assert_true(intro.is_active)

	intro.step_intro(2.30)
	assert_false(intro.is_active)
	assert_false(intro.was_skipped)
	assert_almost_eq(heli.rotor_rpm_pct, 1.0, 0.01)
	assert_false(rig.is_intro_override_active())

	# Pressing any key/button during active intro skips immediately.
	intro.start_intro(heli, rig, true)
	assert_true(intro.is_active)
	var key_ev := InputEventKey.new()
	key_ev.physical_keycode = KEY_SPACE
	key_ev.pressed = true
	intro._input(key_ev)
	assert_false(intro.is_active)
	assert_true(intro.was_skipped)
	assert_false(rig.is_intro_override_active())
	assert_almost_eq(heli.rotor_rpm_pct, 1.0, 0.01)


func _measure_synth_rms(
	synth: HeliAudioSynth,
	col: float,
	rpm: float,
	vrs: float,
	speed_kmh: float,
	torque: float,
	yaw_in: float,
	g_load: float,
	samples: int,
) -> float:
	var sum_sq := 0.0
	for _i in samples:
		var s := synth.synthesize_frame(col, rpm, vrs, speed_kmh, torque, yaw_in, g_load)
		sum_sq += s * s
	return sqrt(sum_sq / float(samples))


static func _make_minimal_wav_bytes(sample_rate: int, num_samples: int) -> PackedByteArray:
	var data_size := num_samples * 2
	var buf := PackedByteArray()
	buf.resize(44 + data_size)
	buf.encode_u32(0, 0x46464952)  # "RIFF"
	buf.encode_u32(4, 36 + data_size)
	buf.encode_u32(8, 0x45564157)  # "WAVE"
	buf.encode_u32(12, 0x20746D66)  # "fmt "
	buf.encode_u32(16, 16)
	buf.encode_u16(20, 1)  # PCM
	buf.encode_u16(22, 1)  # mono
	buf.encode_u32(24, sample_rate)
	buf.encode_u32(28, sample_rate * 2)
	buf.encode_u16(32, 2)
	buf.encode_u16(34, 16)
	buf.encode_u32(36, 0x61746164)  # "data"
	buf.encode_u32(40, data_size)
	return buf
