extends GutTest
## M5 Slice 2 tests: RadioAudioSynth, VhfRadioComms, Smart Kneeboard Tap-Toggle & Photo Pause.


func _measure_pcm16_rms(
	wav: AudioStreamWAV,
	start_frac: float = 0.0,
	end_frac: float = 1.0,
) -> float:
	var total_samples := wav.data.size() / 2
	if total_samples <= 0:
		return 0.0
	var i_start := clampi(int(floor(float(total_samples) * start_frac)), 0, total_samples - 1)
	var i_end := clampi(int(ceil(float(total_samples) * end_frac)), i_start + 1, total_samples)
	var sum_sq := 0.0
	for i in range(i_start, i_end):
		var s := float(wav.data.decode_s16(i * 2)) / 32768.0
		sum_sq += s * s
	return sqrt(sum_sq / float(i_end - i_start))


func _estimate_zero_crossings_hz(
	wav: AudioStreamWAV,
	start_frac: float,
	end_frac: float,
) -> float:
	var total_samples := wav.data.size() / 2
	var i_start := clampi(int(floor(float(total_samples) * start_frac)), 1, total_samples - 1)
	var i_end := clampi(int(ceil(float(total_samples) * end_frac)), i_start + 2, total_samples)
	var crossings := 0
	var prev := wav.data.decode_s16((i_start - 1) * 2)
	for i in range(i_start, i_end):
		var cur := wav.data.decode_s16(i * 2)
		if (prev < 0 and cur >= 0) or (prev >= 0 and cur < 0):
			crossings += 1
		prev = cur
	var dur_s := float(i_end - i_start) / float(wav.mix_rate)
	return (float(crossings) * 0.5) / maxf(dur_s, 0.0001)


func test_radio_audio_synth_procedural_wavs_and_headless_guard() -> void:
	var synth := RadioAudioSynth.new()
	add_child_autofree(synth)
	await get_tree().process_frame

	assert_ne(AudioServer.get_bus_index(HeliAudioSynth.BUS_SFX), -1)

	# 1. PTT squelch WAVs (~45 ms, 44.1 kHz 16-bit mono, deterministic).
	var ptt_open := synth.play_ptt_squelch(true)
	var ptt_open_repeat := RadioAudioSynth.build_ptt_squelch_wav(true)
	var ptt_close := synth.play_ptt_squelch(false)

	assert_eq(ptt_open.format, AudioStreamWAV.FORMAT_16_BITS)
	assert_false(ptt_open.stereo)
	assert_eq(ptt_open.mix_rate, 44100)
	assert_almost_eq(float(ptt_open.data.size() / 2) / 44100.0, 0.045, 0.002)
	assert_eq(ptt_open.data, ptt_open_repeat.data, "PTT squelch synthesis must be deterministic")
	assert_ne(ptt_open.data, ptt_close.data, "Open vs close squelch must differ")
	assert_gt(_measure_pcm16_rms(ptt_open), 0.04)
	assert_gt(_measure_pcm16_rms(ptt_close), 0.03)

	# 2. Swiss alpine two-tone rescue pager alert (740 Hz -> 1120 Hz).
	var pager := synth.play_rescue_pager_alert()
	assert_eq(pager.format, AudioStreamWAV.FORMAT_16_BITS)
	assert_eq(pager.mix_rate, 44100)
	assert_gt(_measure_pcm16_rms(pager, 0.05, 0.40), 0.08)
	assert_gt(_measure_pcm16_rms(pager, 0.52, 0.92), 0.08)
	var f1 := _estimate_zero_crossings_hz(pager, 0.06, 0.40)
	var f2 := _estimate_zero_crossings_hz(pager, 0.52, 0.90)
	assert_almost_eq(f1, 740.0, 45.0)
	assert_almost_eq(f2, 1120.0, 55.0)

	# 3. Caution chimes: radar_alt, over_torque, hook_latch.
	for kind in ["radar_alt", "over_torque", "hook_latch"]:
		var chime := synth.play_caution_chime(kind)
		assert_eq(chime.format, AudioStreamWAV.FORMAT_16_BITS)
		assert_eq(chime.mix_rate, 44100)
		assert_gt(_measure_pcm16_rms(chime), 0.03, "%s chime must have energy" % kind)

	# Headless GUT must never spawn active AudioStreamPlayer nodes.
	assert_eq(synth.get_child_count(), 0)
	assert_eq(synth.get_play_count("ptt_open"), 1)
	assert_eq(synth.get_play_count("rescue_pager"), 1)
	assert_eq(synth.get_play_count("caution_hook_latch"), 1)

	# Muted state still returns valid WAV buffer cleanly without errors.
	synth.set_muted(true)
	assert_true(synth.is_muted())
	var muted_wav := synth.play_caution_chime("over_torque")
	assert_gt(muted_wav.data.size(), 0)


func test_vhf_radio_comms_strip_roles_history_and_actionable_log() -> void:
	var synth := RadioAudioSynth.new()
	add_child_autofree(synth)

	var comms := VhfRadioComms.new()
	comms.radio_audio = synth
	comms.current_clock_hours = 9.5
	add_child_autofree(comms)
	await get_tree().process_frame
	watch_signals(comms)

	assert_eq(comms.layer, 6)
	assert_false(comms.is_strip_visible(), "Transceiver strip must stay hidden while idle")

	# Normal ops transmission.
	var target_a := Vector3(1200.0, 2880.0, -450.0)
	var entry1 := comms.transmit(
		"Sling hook clear, climb two meters.",
		2.0,
		{
			"sender": "MARSHALLER",
			"target_pos": target_a,
			"target_label": "Gorner Ridge",
			"action_id": "ack_marshall",
			"action_label": "Copy",
		},
	)
	assert_eq(entry1["freq_label"], VhfRadioComms.FREQ_OPS)
	assert_eq(entry1["sender"], "MARSHALLER")
	assert_eq(entry1["time_hhmm"], "09:30")
	assert_true(bool(entry1["has_target"]))
	assert_eq(entry1["target_pos"], target_a)
	assert_eq(entry1["action_id"], "ack_marshall")
	assert_true(comms.is_strip_visible())
	assert_eq(synth.get_play_count("ptt_open"), 1)
	assert_signal_emitted(comms, "message_transmitted")

	var freq_lbl := comms.find_child("FreqLabel", true, false) as Label
	var role_lbl := comms.find_child("SenderRoleLabel", true, false) as Label
	var txt_lbl := comms.find_child("TransceiverTextLabel", true, false) as Label
	assert_eq(freq_lbl.text, VhfRadioComms.FREQ_OPS)
	assert_eq(role_lbl.text, "MARSHALLER")
	assert_eq(txt_lbl.text, "Sling hook clear, climb two meters.")

	# Modulation meter has 5 animated bars while active.
	var bars := comms.get_modulation_bars()
	assert_eq(bars.size(), 5)
	comms.step_display(0.15)
	var h_t1 := bars[0].custom_minimum_size.y
	comms.step_display(0.22)
	var h_t2 := bars[0].custom_minimum_size.y
	assert_ne(h_t1, h_t2, "Voice modulation bars must animate while transmitting")

	# Auto-fades and hides after duration + fade window.
	comms.step_display(1.8)
	assert_true(comms.is_strip_visible())
	comms.step_display(0.6)
	assert_false(comms.is_strip_visible(), "Transceiver strip must auto-hide when idle")

	# Emergency call switches to GUARD frequency and fires rescue pager tone.
	var entry2 := comms.transmit(
		"Emergency rescue beacon at glacier crevasse!",
		3.0,
		{"sender": "MEDIC", "priority": "emergency", "action_id": "divert_rescue"},
	)
	assert_eq(entry2["freq_label"], VhfRadioComms.FREQ_GUARD)
	assert_eq(entry2["sender"], "MEDIC")
	assert_eq(synth.get_play_count("rescue_pager"), 1)

	# Embedded actionable log panel with unread counter, Pin to Nav, Respond, and Clear Log.
	var host := VBoxContainer.new()
	add_child_autofree(host)
	var log_panel := comms.create_log_panel()
	host.add_child(log_panel)
	await get_tree().process_frame

	var unread_lbl := log_panel.find_child("RadioUnreadLabel", true, false) as Label
	assert_true("2 unread" in unread_lbl.text)

	var pin_btn := log_panel.find_child("PinNavBtn_%d" % int(entry1["id"]), true, false) as Button
	var resp_btn := log_panel.find_child(
		"RespondBtn_%d" % int(entry1["id"]), true, false
	) as Button
	assert_not_null(pin_btn)
	assert_not_null(resp_btn)
	assert_null(
		log_panel.find_child("PinNavBtn_%d" % int(entry2["id"]), true, false),
		"Entries without target_pos must not show Pin to Nav",
	)

	pin_btn.pressed.emit()
	assert_signal_emitted_with_parameters(comms, "nav_pin_requested", [target_a, "Gorner Ridge"])
	resp_btn.pressed.emit()
	assert_signal_emitted(comms, "radio_action_requested")

	# History cap at MAX_LOG_ENTRIES (30).
	for i in range(35):
		comms.transmit("Routine meteo check %d" % i, 1.0, {"sender": "METEO"})
	assert_eq(comms.get_log_entries().size(), VhfRadioComms.MAX_LOG_ENTRIES)

	var clear_btn := log_panel.find_child("ClearRadioLogButton", true, false) as Button
	clear_btn.pressed.emit()
	assert_eq(comms.get_log_entries().size(), 0)
	assert_eq(comms.get_unread_count(), 0)
	await get_tree().process_frame


func test_kneeboard_smart_tap_toggle_hold_cancel_dispatch_and_tabs() -> void:
	var comms := VhfRadioComms.new()
	add_child_autofree(comms)
	await get_tree().process_frame

	var kb := KneeboardTablet.new()
	add_child_autofree(kb)
	await get_tree().process_frame
	kb.attach_radio_comms(comms)
	watch_signals(kb)

	assert_false(kb.is_open())
	assert_false(kb.is_toggled_open())

	# 1. Quick tap (<= 0.32 s) latches _toggled_open so releasing M/Tab/Y keeps tablet open!
	assert_true(kb.step_input_state(0.016, true))
	assert_true(kb.step_input_state(0.12, true))
	assert_true(kb.step_input_state(0.016, false), "Tap release must stay open")
	assert_true(kb.is_toggled_open())
	assert_true(kb.is_open())
	assert_true(kb.step_input_state(0.50, false), "Toggled tablet must stay open across frames")

	# 2. Pressing kneeboard_hold again while toggled open closes it.
	assert_false(kb.step_input_state(0.016, true), "Second press must close toggled tablet")
	assert_false(kb.step_input_state(0.016, false))
	assert_false(kb.is_toggled_open())
	assert_false(kb.is_open())

	# 3. Holding longer than 0.32 s acts as hold-to-peek and closes on release.
	assert_true(kb.step_input_state(0.016, true))
	assert_true(kb.step_input_state(0.40, true))
	assert_false(kb.step_input_state(0.016, false), "Hold > 0.32 s must close on release")
	assert_false(kb.is_toggled_open())
	assert_false(kb.is_open())

	# 4. ui_cancel closes _toggled_open when unpaused, and ignores when paused.
	kb.step_input_state(0.016, true)
	kb.step_input_state(0.05, false)
	assert_true(kb.is_toggled_open())
	get_tree().paused = true
	var cancel_ev := InputEventAction.new()
	cancel_ev.action = "ui_cancel"
	cancel_ev.pressed = true
	kb._unhandled_input(cancel_ev)
	assert_true(kb.is_toggled_open(), "ui_cancel must not close kneeboard while game is paused")
	get_tree().paused = false
	kb._unhandled_input(cancel_ev)
	assert_false(kb.is_toggled_open(), "ui_cancel must close kneeboard when unpaused")
	assert_false(kb.is_open())

	# 5. Dispatching a job closes _toggled_open.
	kb.step_input_state(0.016, true)
	kb.step_input_state(0.05, false)
	assert_true(kb.is_toggled_open())
	var dispatch_btns := kb.get_dispatch_buttons()
	assert_eq(dispatch_btns.size(), 4)
	dispatch_btns[0].pressed.emit()
	assert_signal_emitted_with_parameters(kb, "job_dispatch_requested", [1])
	assert_false(kb.is_toggled_open())
	assert_false(kb.is_open())

	# 6. Top tab buttons switch sections while keeping all existing controls discoverable.
	var tab_dispatch := kb.find_child("TabBtn_dispatch", true, false) as Button
	var tab_radio := kb.find_child("TabBtn_radio", true, false) as Button
	var tab_nav := kb.find_child("TabBtn_nav", true, false) as Button
	var sec_dispatch := kb.find_child("DispatchSection", true, false) as Control
	var sec_radio := kb.find_child("RadioSection", true, false) as Control
	var sec_nav := kb.find_child("NavSection", true, false) as Control
	assert_not_null(tab_dispatch)
	assert_not_null(tab_radio)
	assert_not_null(tab_nav)
	assert_true(sec_dispatch.visible)
	assert_false(sec_radio.visible)
	assert_false(sec_nav.visible)

	comms.transmit("Pad refuel ready on Apron 1.", 2.0, {"sender": "PAD CREW"})
	assert_eq(comms.get_unread_count(), 1)
	assert_true("(1)" in tab_radio.text)

	tab_radio.pressed.emit()
	assert_eq(kb.get_active_tab(), "radio")
	assert_false(sec_dispatch.visible)
	assert_true(sec_radio.visible)
	assert_eq(comms.get_unread_count(), 0, "Opening VHF Radio Log tab clears unread count")
	assert_not_null(kb.find_child("VhfRadioLogPanel", true, false))

	tab_nav.pressed.emit()
	assert_eq(kb.get_active_tab(), "nav")
	assert_true(sec_nav.visible)
	assert_not_null(kb.find_child("ControlsHelpLabel", true, false))
	assert_not_null(kb.get_world_switch_button())
	assert_not_null(kb.get_m4_extension())
	kb.show_radio_callout("Test callout", 1.5)
	var sub_lbl := kb.find_child("RadioSubtitle", true, false) as Label
	assert_eq(sub_lbl.text, "Test callout")
	await get_tree().process_frame


func test_pause_menu_photo_orbit_main_menu_and_season_controls() -> void:
	var menu := PauseMenu.new()
	add_child_autofree(menu)
	await get_tree().process_frame
	watch_signals(menu)

	var photo_btn := menu.find_child("PhotoModeButton", true, false) as Button
	var main_btn := menu.find_child("MainMenuButton", true, false) as Button
	var summer_btn := menu.find_child("SeasonSummerButton", true, false) as Button
	var autumn_btn := menu.find_child("SeasonAutumnButton", true, false) as Button
	var winter_btn := menu.find_child("SeasonWinterButton", true, false) as Button
	assert_not_null(photo_btn)
	assert_not_null(main_btn)
	assert_not_null(summer_btn)
	assert_not_null(autumn_btn)
	assert_not_null(winter_btn)
	assert_eq(photo_btn.text, "Photo Orbit Mode (Hide Menu)")
	assert_eq(main_btn.text, "Return to Start Screen")

	menu.set_paused(true)
	await get_tree().process_frame
	var panel := menu.find_child("PausePanel", true, false) as Control
	var backdrop := menu.find_child("PauseBackdrop", true, false) as ColorRect
	assert_true(panel.visible)
	assert_gt(backdrop.color.a, 0.5)

	# Enter Photo Orbit Mode -> hides panel & makes backdrop transparent while staying paused.
	photo_btn.pressed.emit()
	assert_true(menu.is_photo_mode)
	assert_true(menu.is_paused)
	assert_true(get_tree().paused)
	assert_false(panel.visible)
	assert_almost_eq(backdrop.color.a, 0.0, 0.001)
	assert_signal_emitted_with_parameters(menu, "photo_mode_changed", [true])

	# First pause press exits Photo Mode back to Pause Menu without unpausing!
	var pause_ev := InputEventAction.new()
	pause_ev.action = "pause"
	pause_ev.pressed = true
	menu.get_viewport().push_input(pause_ev)
	await get_tree().process_frame
	assert_false(menu.is_photo_mode)
	assert_true(menu.is_paused, "First pause press in Photo Mode must keep game paused")
	assert_true(get_tree().paused)
	assert_true(panel.visible)
	assert_gt(backdrop.color.a, 0.5)
	assert_signal_emitted_with_parameters(menu, "photo_mode_changed", [false])

	# Re-enter Photo Mode and exit via ui_cancel without unpausing.
	photo_btn.pressed.emit()
	assert_true(menu.is_photo_mode)
	var cancel_ev := InputEventAction.new()
	cancel_ev.action = "ui_cancel"
	cancel_ev.pressed = true
	menu.get_viewport().push_input(cancel_ev)
	await get_tree().process_frame
	assert_false(menu.is_photo_mode)
	assert_true(menu.is_paused, "First ui_cancel press in Photo Mode must restore Pause Menu")
	assert_true(panel.visible)

	# Season selector buttons + set_season_id.
	autumn_btn.pressed.emit()
	assert_signal_emitted_with_parameters(menu, "season_selected", ["autumn"])
	assert_eq(autumn_btn.text, "[Autumn]")
	winter_btn.pressed.emit()
	assert_signal_emitted_with_parameters(menu, "season_selected", ["winter"])
	assert_eq(winter_btn.text, "[Winter]")
	menu.set_season_id("summer")
	assert_eq(menu.season_id, "summer")
	assert_eq(summer_btn.text, "[Summer]")

	# MainMenuButton unpauses and emits main_menu_requested.
	main_btn.pressed.emit()
	assert_signal_emitted(menu, "main_menu_requested")
	assert_false(menu.is_paused)
	assert_false(get_tree().paused)
