extends SceneTree
## Autonomous Forward+ RTX 4090 live-input flight and visual playtest harness.
## Run via: tools/run_live_playtest.sh [output_dir]

const DEFAULT_OUT_DIR := "/tmp/air_zermatt_playtest"
const MAIN_SCENE_PATH := "res://scenes/main.tscn"
const WORLD_STYLIZED := "stylized_zermatt"
const QUALITY_ULTRA_RTX := "Ultra RTX"
const CAREER_PNG := "01_career_lama_climb_over_zermatt.png"
const FREE_FLIGHT_PNG := "02_free_flight_h125_cruise_over_buildings.png"
const REPORT_JSON := "playtest_report.json"

const FLIGHT_ACTIONS := [
	"collective_up",
	"collective_down",
	"cyclic_forward",
	"cyclic_back",
	"cyclic_left",
	"cyclic_right",
	"yaw_left",
	"yaw_right",
	"hover_toggle",
]


func _initialize() -> void:
	call_deferred("_run_playtest")


func _run_playtest() -> void:
	var out_dir := _resolve_out_dir()
	var dir_err := DirAccess.make_dir_recursive_absolute(out_dir)
	if dir_err != OK:
		printerr("live_input_playtest: failed to create output dir %s (%d)" % [out_dir, dir_err])
		quit(2)
		return

	var main_scene := ResourceLoader.load(MAIN_SCENE_PATH) as PackedScene
	if main_scene == null:
		printerr("live_input_playtest: failed to load %s" % MAIN_SCENE_PATH)
		quit(2)
		return

	var main := main_scene.instantiate() as Node3D
	if main == null:
		printerr("live_input_playtest: main scene root is not Node3D")
		quit(2)
		return

	main.set("verify_manifest_hashes", false)
	main.set("force_interactive", true)
	main.set("career_save_path", out_dir.path_join("playtest_career.json"))
	get_root().add_child(main)

	await _await_process_frames(6)

	if str(main.get("active_world_name")) != WORLD_STYLIZED:
		if bool(main.call("switch_to_world", WORLD_STYLIZED)):
			await _await_process_frames(6)

	var has_stylized := bool(main.get("has_stylized_manifest"))
	var failures: Array[String] = []
	if not has_stylized or str(main.get("active_world_name")) != WORLD_STYLIZED:
		failures.append(
			"Stylized Zermatt world failed to load (has_stylized=%s)" % str(has_stylized)
		)

	_configure_visual_quality(main, 11.5)
	await _await_process_frames(6)

	var career_result := await _run_career_lama_scenario(main, out_dir, failures)
	var free_result := await _run_free_flight_h125_scenario(main, out_dir, failures)

	_release_all_flight_inputs()

	var all_passed := failures.is_empty()
	var report := {
		"passed": all_passed,
		"failures": failures,
		"display": OS.get_environment("DISPLAY"),
		"renderer_adapter": RenderingServer.get_video_adapter_name(),
		"renderer_vendor": RenderingServer.get_video_adapter_vendor(),
		"active_world": str(main.get("active_world_name")),
		"has_stylized_manifest": has_stylized,
		"career_lama": career_result,
		"free_flight_h125": free_result,
		"screenshots":
		[
			out_dir.path_join(CAREER_PNG),
			out_dir.path_join(FREE_FLIGHT_PNG),
		],
	}
	_write_report(out_dir.path_join(REPORT_JSON), report)

	if all_passed:
		print("live_input_playtest: ALL PASSED -> %s" % out_dir)
		quit(0)
	else:
		printerr(
			"live_input_playtest: FAILED (%d assertions): %s" % [failures.size(), str(failures)]
		)
		quit(1)


func _run_career_lama_scenario(
	main: Node3D,
	out_dir: String,
	failures: Array[String],
) -> Dictionary:
	main.call("_on_title_new_career")
	await _await_process_frames(4)

	var started := bool(
		(
			main
			. call(
				"start_live_shift_from_config",
				{
					"aircraft_id": "lama",
					"rig_id": "belly_hook",
					"fuel_fraction": 0.55,
					"season_id": "summer_autumn",
				},
			)
		)
	)
	if not started:
		failures.append("career_lama: start_live_shift_from_config returned false")

	_configure_visual_quality(main, 11.5)
	_prepare_flight_camera(main, 1)
	await _await_physics_frames(6)

	var heli: Node3D = main.get("heli")
	if heli == null:
		failures.append("career_lama: missing heli node")
		return {"error": "missing heli"}

	var start_pos := heli.global_position
	var start_tel := _read_telemetry(main, heli)
	var start_heading := float(start_tel.get("heading_deg", 0.0))
	var metrics := _new_metrics()

	# Phase 1: Collective takeoff and climb (Shift / collective_up).
	Input.action_press("collective_up")
	for _i in range(150):
		await physics_frame
		_sample_metrics(main, heli, start_pos, start_heading, metrics)

	# Phase 2: Forward cyclic cruise while continuing climb above valley ridges.
	Input.action_press("cyclic_forward")
	for _i in range(180):
		await physics_frame
		_sample_metrics(main, heli, start_pos, start_heading, metrics)

	# Phase 3: Yaw right turn while leveling forward cyclic and maintaining height.
	Input.action_release("cyclic_forward")
	Input.action_press("yaw_right")
	for i in range(90):
		if i == 30:
			Input.action_release("collective_up")
		await physics_frame
		_sample_metrics(main, heli, start_pos, start_heading, metrics)

	await _await_process_frames(2)
	var shot_path := out_dir.path_join(CAREER_PNG)
	_save_viewport_png(shot_path)

	# Phase 4: Release controls / toggle auto-hover and verify settle.
	Input.action_release("collective_up")
	Input.action_release("cyclic_forward")
	Input.action_release("yaw_right")
	if InputMap.has_action("hover_toggle"):
		Input.action_press("hover_toggle")
		await _await_physics_frames(2)
		Input.action_release("hover_toggle")

	for _i in range(90):
		await physics_frame
		_sample_metrics(main, heli, start_pos, start_heading, metrics)

	var end_tel := _read_telemetry(main, heli)
	var crashed := bool(end_tel.get("is_crashed", false))
	if crashed:
		failures.append("career_lama.not_crashed: helicopter crashed during playtest")
	var spec: Resource = heli.get("spec")
	var ac_id := str(spec.get("id")) if spec != null else ""

	var assertions := {
		"not_crashed": {"passed": not crashed, "actual": crashed, "expected": false},
	}
	_check_gt(assertions, failures, "career_lama", "agl_m", metrics["peak_agl_m"], 8.0)
	_check_gt(assertions, failures, "career_lama", "vario_mps", metrics["peak_vario_mps"], 3.0)
	_check_gt(
		assertions,
		failures,
		"career_lama",
		"travel_distance_m",
		metrics["max_travel_m"],
		55.0,
	)
	_check_gt(
		assertions,
		failures,
		"career_lama",
		"airspeed_kmh",
		metrics["peak_airspeed_kmh"],
		60.0,
	)
	_check_gt(
		assertions,
		failures,
		"career_lama",
		"heading_delta_deg",
		metrics["max_heading_delta_deg"],
		20.0,
	)

	return {
		"aircraft_id": ac_id,
		"shift_started": started,
		"is_crashed": crashed,
		"peak_agl_m": metrics["peak_agl_m"],
		"final_agl_m": float(end_tel.get("agl_m", 0.0)),
		"peak_vario_mps": metrics["peak_vario_mps"],
		"hover_vario_mps": float(end_tel.get("vario_mps", 0.0)),
		"travel_distance_m": metrics["max_travel_m"],
		"peak_airspeed_kmh": metrics["peak_airspeed_kmh"],
		"final_airspeed_kmh": float(end_tel.get("airspeed_kmh", 0.0)),
		"start_heading_deg": start_heading,
		"end_heading_deg": float(end_tel.get("heading_deg", 0.0)),
		"max_heading_delta_deg": metrics["max_heading_delta_deg"],
		"assertions": assertions,
		"screenshot": shot_path,
	}


func _run_free_flight_h125_scenario(
	main: Node3D,
	out_dir: String,
	failures: Array[String],
) -> Dictionary:
	_release_all_flight_inputs()
	main.call("_on_pause_main_menu_requested")
	await _await_process_frames(4)

	main.call("_on_title_quick_free_flight", "h125", "deep_winter")
	await _await_process_frames(4)

	_configure_visual_quality(main, 12.25)
	_prepare_flight_camera(main, 0)
	await _await_physics_frames(6)

	var heli: Node3D = main.get("heli")
	if heli == null:
		failures.append("free_flight_h125: missing heli node")
		return {"error": "missing heli"}

	var start_pos := heli.global_position
	var start_tel := _read_telemetry(main, heli)
	var start_heading := float(start_tel.get("heading_deg", 0.0))
	var metrics := _new_metrics()

	var col_bind := _resolve_joypad_axis("collective_up", JOY_AXIS_TRIGGER_RIGHT, 1.0)
	var cyc_bind := _resolve_joypad_axis("cyclic_forward", JOY_AXIS_LEFT_Y, -1.0)
	var col_axis := int(col_bind["axis"])
	var col_sign := float(col_bind["sign"])
	var cyc_axis := int(cyc_bind["axis"])
	var cyc_sign := float(cyc_bind["sign"])

	# Phase 1: Joypad collective climb.
	for _i in range(180):
		_emit_joypad_motion(0, col_axis, col_sign * 1.0)
		await physics_frame
		_sample_metrics(main, heli, start_pos, start_heading, metrics)

	# Phase 2: Joypad collective + forward cyclic cruise.
	for i in range(270):
		var col_val := 0.85 if i < 120 else 0.15
		_emit_joypad_motion(0, col_axis, col_sign * col_val)
		_emit_joypad_motion(0, cyc_axis, cyc_sign * 1.0)
		await physics_frame
		_sample_metrics(main, heli, start_pos, start_heading, metrics)

	await _await_process_frames(2)
	var shot_path := out_dir.path_join(FREE_FLIGHT_PNG)
	_save_viewport_png(shot_path)

	# Reset joypad axes cleanly back to 0.0.
	_emit_joypad_motion(0, col_axis, 0.0)
	_emit_joypad_motion(0, cyc_axis, 0.0)
	_release_all_flight_inputs()
	await _await_physics_frames(4)

	var end_tel := _read_telemetry(main, heli)
	var crashed := bool(end_tel.get("is_crashed", false))
	if crashed:
		failures.append("free_flight_h125.not_crashed: helicopter crashed during playtest")
	var spec: Resource = heli.get("spec")
	var ac_id := str(spec.get("id")) if spec != null else ""

	var assertions := {
		"not_crashed": {"passed": not crashed, "actual": crashed, "expected": false},
	}
	_check_gt(assertions, failures, "free_flight_h125", "agl_m", metrics["peak_agl_m"], 18.0)
	_check_gt(
		assertions,
		failures,
		"free_flight_h125",
		"vario_mps",
		metrics["peak_vario_mps"],
		5.0,
	)
	_check_gt(
		assertions,
		failures,
		"free_flight_h125",
		"airspeed_kmh",
		metrics["peak_airspeed_kmh"],
		70.0,
	)

	return {
		"aircraft_id": ac_id,
		"season_id": "deep_winter",
		"is_crashed": crashed,
		"joypad_collective_axis": col_axis,
		"joypad_cyclic_axis": cyc_axis,
		"peak_agl_m": metrics["peak_agl_m"],
		"final_agl_m": float(end_tel.get("agl_m", 0.0)),
		"peak_vario_mps": metrics["peak_vario_mps"],
		"travel_distance_m": metrics["max_travel_m"],
		"peak_airspeed_kmh": metrics["peak_airspeed_kmh"],
		"final_airspeed_kmh": float(end_tel.get("airspeed_kmh", 0.0)),
		"assertions": assertions,
		"screenshot": shot_path,
	}


func _resolve_out_dir() -> String:
	for arg in OS.get_cmdline_user_args():
		var trimmed := arg.strip_edges()
		if not trimmed.is_empty() and not trimmed.begins_with("-"):
			return trimmed
	return DEFAULT_OUT_DIR


func _configure_visual_quality(main: Node3D, hour_of_day: float) -> void:
	var sw: Node = main.get("stylized_world")
	var dnc: Node = sw.get("day_night_controller") if sw != null else null
	if dnc != null:
		dnc.call("set_graphics_quality", QUALITY_ULTRA_RTX)
		dnc.call("set_time_passing", false)
		dnc.call("set_time_of_day_hours", hour_of_day)
		var env: Environment = dnc.get("environment")
		if env != null and env.sky != null:
			env.sky.process_mode = Sky.PROCESS_MODE_REALTIME


func _prepare_flight_camera(main: Node3D, cam_mode: int = 0) -> void:
	var intro: Node = main.get("intro_sequence")
	if intro != null:
		intro.set("was_skipped", true)
		intro.set_process(false)
	var kb: Node = main.get("kneeboard")
	if kb != null:
		kb.call("set_forced_open", false)
		kb.set("visible", false)
	var rig: Node = main.get("camera_rig")
	if rig != null:
		rig.call("set_stage_override", false)
		rig.call("set_intro_override", false)
		rig.call("set_photo_orbit_mode", false)
		rig.call("set_crash_focus", false)
		rig.call("recenter_look")
		rig.call("set_mode", cam_mode)
		var cam: Camera3D = rig.get("camera")
		if cam != null:
			cam.current = true
			cam.far = 90000.0


func _resolve_joypad_axis(
	action_name: String,
	fallback_axis: int,
	fallback_sign: float,
) -> Dictionary:
	var ev := ControllerSettings.get_primary_joypad_event(action_name)
	if ev is InputEventJoypadMotion:
		var jm := ev as InputEventJoypadMotion
		return {
			"axis": int(jm.axis),
			"sign": -1.0 if jm.axis_value < 0.0 else 1.0,
		}
	return {"axis": fallback_axis, "sign": fallback_sign}


func _emit_joypad_motion(device_id: int, axis_idx: int, value: float) -> void:
	var ev := InputEventJoypadMotion.new()
	ev.device = device_id
	ev.axis = axis_idx as JoyAxis
	ev.axis_value = value
	Input.parse_input_event(ev)


func _release_all_flight_inputs() -> void:
	for action_name in FLIGHT_ACTIONS:
		if InputMap.has_action(action_name):
			Input.action_release(action_name)
	_emit_joypad_motion(0, JOY_AXIS_TRIGGER_RIGHT, 0.0)
	_emit_joypad_motion(0, JOY_AXIS_TRIGGER_LEFT, 0.0)
	_emit_joypad_motion(0, JOY_AXIS_LEFT_X, 0.0)
	_emit_joypad_motion(0, JOY_AXIS_LEFT_Y, 0.0)


func _read_telemetry(main: Node3D, heli: Node3D) -> Dictionary:
	var tel: Dictionary = heli.call("get_telemetry")
	var sw: Node = main.get("stylized_world")
	if sw != null and float(tel.get("agl_m", 0.0)) >= 299.5:
		var ground_y := float(sw.call("sample_height_at_pos", heli.global_position))
		tel["agl_m"] = maxf(heli.global_position.y - ground_y, 0.0)
	return tel


func _new_metrics() -> Dictionary:
	return {
		"peak_agl_m": 0.0,
		"peak_vario_mps": -999.0,
		"peak_airspeed_kmh": 0.0,
		"max_travel_m": 0.0,
		"max_heading_delta_deg": 0.0,
	}


func _sample_metrics(
	main: Node3D,
	heli: Node3D,
	start_pos: Vector3,
	start_heading: float,
	metrics: Dictionary,
) -> void:
	var tel := _read_telemetry(main, heli)
	metrics["peak_agl_m"] = maxf(float(metrics["peak_agl_m"]), float(tel.get("agl_m", 0.0)))
	metrics["peak_vario_mps"] = maxf(
		float(metrics["peak_vario_mps"]),
		float(tel.get("vario_mps", -999.0)),
	)
	metrics["peak_airspeed_kmh"] = maxf(
		float(metrics["peak_airspeed_kmh"]),
		float(tel.get("airspeed_kmh", 0.0)),
	)
	var dist := heli.global_position.distance_to(start_pos)
	metrics["max_travel_m"] = maxf(float(metrics["max_travel_m"]), dist)
	var hdg := float(tel.get("heading_deg", start_heading))
	var delta := absf(wrapf(hdg - start_heading, -180.0, 180.0))
	metrics["max_heading_delta_deg"] = maxf(float(metrics["max_heading_delta_deg"]), delta)


func _check_gt(
	assertions: Dictionary,
	failures: Array[String],
	scenario: String,
	metric_name: String,
	actual: float,
	threshold: float,
) -> void:
	var ok := actual > threshold
	assertions[metric_name] = {
		"passed": ok,
		"actual": actual,
		"threshold_gt": threshold,
	}
	if not ok:
		failures.append("%s.%s: %.2f <= %.2f" % [scenario, metric_name, actual, threshold])


func _await_process_frames(count: int) -> void:
	for _i in range(count):
		await process_frame


func _await_physics_frames(count: int) -> void:
	for _i in range(count):
		await physics_frame


func _save_viewport_png(out_path: String) -> void:
	var vp := get_root().get_viewport()
	if vp == null:
		printerr("live_input_playtest: missing root viewport")
		return
	var tex := vp.get_texture()
	if tex == null:
		printerr("live_input_playtest: missing viewport texture")
		return
	var img := tex.get_image()
	if img == null or img.is_empty():
		printerr("live_input_playtest: empty viewport image for %s" % out_path)
		return
	var err := img.save_png(out_path)
	if err != OK:
		printerr("live_input_playtest: failed to save %s (%d)" % [out_path, err])
	else:
		print(
			"live_input_playtest: saved %s (%dx%d)" % [out_path, img.get_width(), img.get_height()]
		)


func _write_report(out_path: String, report: Dictionary) -> void:
	var f := FileAccess.open(out_path, FileAccess.WRITE)
	if f == null:
		printerr("live_input_playtest: failed to write report %s" % out_path)
		return
	f.store_string(JSON.stringify(report, "\t"))
	f.close()
	print("live_input_playtest: wrote report %s" % out_path)
