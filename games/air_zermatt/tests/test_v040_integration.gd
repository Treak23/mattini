extends GutTest
## Cross-component v0.4.0 integration tests for AirZermattMain.


func after_each() -> void:
	SteamControllerMapper.clear_test_lizard_overrides()


func test_main_v040_high_default_intro_skipped_and_audio_sliders_wired() -> void:
	var main := AirZermattMain.new()
	add_child_autofree(main)
	await get_tree().process_frame

	assert_eq(main.active_world_name, AirZermattMain.WORLD_STYLIZED)
	assert_not_null(main.stylized_world)
	assert_eq(main.stylized_world.get_graphics_quality(), DayNightController.QUALITY_HIGH)
	assert_eq(main.pause_menu.graphics_quality, DayNightController.QUALITY_HIGH)

	# IntroSequence auto-skips in headless/GUT leaving heli & camera free to fly.
	assert_not_null(main.intro_sequence)
	assert_false(main.intro_sequence.is_active)
	assert_true(main.intro_sequence.was_skipped)
	assert_false(main.camera_rig.is_intro_override_active())
	assert_false(
		main.camera_rig.is_physics_interpolated(),
		"CameraRig must disable physics interpolation when driven in _process()",
	)
	assert_false(
		main.camera_rig.camera.is_physics_interpolated(),
		"Camera3D must disable physics interpolation to avoid 60 Hz sawtooth jitter",
	)
	assert_not_null(main.stylized_world.transit_animator)
	assert_false(
		main.stylized_world.transit_animator.is_physics_interpolated(),
		"TransitAnimator must disable physics interpolation when driven in _process()",
	)

	# MusicPlayer + PauseMenu Music/SFX toggles & sliders + HeliAudioSynth SFX bus.
	assert_not_null(main.music_player)
	assert_gt(AudioServer.get_bus_index(HeliAudioSynth.BUS_MUSIC), 0)
	assert_gt(AudioServer.get_bus_index(HeliAudioSynth.BUS_SFX), 0)
	if not main.music_player.get_tracks().is_empty():
		assert_ne(main.music_player.get_current_track_path(), "")
		assert_not_null(main.music_player.get_player().stream)

	main.pause_menu.set_paused(true)
	var music_slider := main.pause_menu.find_child("MusicVolumeSlider", true, false) as HSlider
	var sfx_slider := main.pause_menu.find_child("SfxVolumeSlider", true, false) as HSlider
	var music_btn := main.pause_menu.find_child("MusicToggleButton", true, false) as Button
	var sfx_btn := main.pause_menu.find_child("SfxToggleButton", true, false) as Button
	assert_not_null(music_slider)
	assert_not_null(sfx_slider)
	assert_not_null(music_btn)
	assert_not_null(sfx_btn)

	music_slider.value = 45.0
	sfx_slider.value = 60.0
	assert_almost_eq(main.music_player.music_volume, 0.45, 0.02)
	assert_almost_eq(main.music_player.sfx_volume, 0.60, 0.02)

	music_btn.pressed.emit()
	assert_false(main.music_player.music_enabled)
	assert_true(AudioServer.is_bus_mute(AudioServer.get_bus_index(HeliAudioSynth.BUS_MUSIC)))

	sfx_btn.pressed.emit()
	assert_false(main.music_player.sfx_enabled)
	assert_true(main.audio_synth.muted)
	assert_true(AudioServer.is_bus_mute(AudioServer.get_bus_index(HeliAudioSynth.BUS_SFX)))

	# Restore defaults so user://audio_settings.cfg remains clean.
	music_btn.pressed.emit()
	sfx_btn.pressed.emit()
	music_slider.value = 70.0
	sfx_slider.value = 85.0
	main.pause_menu.set_paused(false)


func test_main_v040_crash_explosion_camera_callout_and_reset() -> void:
	var main := AirZermattMain.new()
	add_child_autofree(main)
	await get_tree().process_frame

	var before_crashes := main.audio_synth.get_crash_play_count()
	main.heli.trigger_crash("Integration crash test")

	assert_true(main.heli.is_crashed)
	assert_eq(main.audio_synth.get_crash_play_count(), before_crashes + 1)
	assert_true(main.camera_rig.is_crash_focus_active())
	var sub_lbl := main.kneeboard.get("_subtitle_label") as Label
	assert_not_null(sub_lbl)
	assert_eq(sub_lbl.text, "HELICOPTER DESTROYED — Press R / Reset to Respawn at Helipad")
	assert_true(sub_lbl.visible)

	main.heli.reset_to_pad()
	await get_tree().process_frame
	assert_false(main.heli.is_crashed)
	assert_false(main.camera_rig.is_crash_focus_active())


func test_main_v040_steam_lizard_mode_kneeboard_callout() -> void:
	var main := AirZermattMain.new()
	add_child_autofree(main)
	await get_tree().process_frame

	SteamControllerMapper.set_test_lizard_overrides("Y", true, false)
	var sub_lbl := main.kneeboard.get("_subtitle_label") as Label
	assert_not_null(sub_lbl)
	assert_eq(sub_lbl.text, SteamControllerMapper.LIZARD_MODE_HINT_TEXT)
	assert_true(sub_lbl.visible)

	var mapper := SteamControllerMapper.get_instance()
	assert_not_null(mapper)
	var btn_ev := InputEventJoypadButton.new()
	btn_ev.device = 0
	btn_ev.button_index = JOY_BUTTON_A
	btn_ev.pressed = true
	mapper._input(btn_ev)

	assert_false(SteamControllerMapper.needs_lizard_mode_switch_hint())
	assert_false(sub_lbl.visible)
