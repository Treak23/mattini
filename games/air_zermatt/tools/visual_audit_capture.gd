extends SceneTree
## Autonomous Forward+ RTX 4090 visual audit screenshot capture harness (Component 9).
## Run via: tools/capture_air_zermatt_shots.sh [output_dir]

const DEFAULT_OUT_DIR := "/tmp/air_zermatt_audit"
const MAIN_SCENE_PATH := "res://scenes/main.tscn"
const WORLD_STYLIZED := "stylized_zermatt"
const SEASON_SUMMER := "summer_autumn"
const SEASON_WINTER := "deep_winter"
const QUALITY_ULTRA_RTX := "Ultra RTX"
const TransitAnimatorScript := preload("res://scripts/world_map/transit_animator.gd")


func _initialize() -> void:
	call_deferred("_run_capture")


func _run_capture() -> void:
	var out_dir := _resolve_out_dir()
	var dir_err := DirAccess.make_dir_recursive_absolute(out_dir)
	if dir_err != OK:
		printerr("visual_audit_capture: failed to create output dir: %s (%d)" % [out_dir, dir_err])
		quit(2)
		return

	var main_scene := ResourceLoader.load(MAIN_SCENE_PATH) as PackedScene
	if main_scene == null:
		printerr("visual_audit_capture: failed to load %s" % MAIN_SCENE_PATH)
		quit(2)
		return

	var main := main_scene.instantiate() as Node3D
	if main == null:
		printerr("visual_audit_capture: main scene root is not Node3D")
		quit(2)
		return

	main.set("verify_manifest_hashes", false)
	main.set("force_interactive", false)
	get_root().add_child(main)

	await _await_frames(4)

	if str(main.get("active_world_name")) != WORLD_STYLIZED:
		if not bool(main.call("switch_to_world", WORLD_STYLIZED)):
			printerr("visual_audit_capture: StylizedZermattWorld failed to load")
			quit(3)
			return
		await _await_frames(4)

	_prepare_scene_for_capture(main)
	await _warmup_world(main)

	var sw: Node3D = main.get("stylized_world")
	var dnc: Node = sw.get("day_night_controller")
	var heli_pos: Vector3 = sw.get("heliport_position")
	var rig: Node = main.get("camera_rig")
	var cam: Camera3D = rig.get("camera") if rig != null else null
	var heli: Node3D = main.get("heli")
	if cam == null:
		printerr("visual_audit_capture: missing Camera3D on camera_rig")
		quit(3)
		return

	# 1. 08:00 Peak-Bounce valley lighting & apron, Summer
	_set_heli_night_lights(heli, false)
	main.call("set_season", SEASON_SUMMER)
	dnc.call("set_time_of_day_hours", 8.0)
	var hp_cam := heli_pos + Vector3(-15.0, 7.0, 19.0)
	var hp_look := heli_pos + Vector3(1.5, 1.8, -4.0)
	await _capture_exterior(
		sw, cam, hp_cam, hp_look, 54.0, out_dir.path_join("01_heliport_0800_summer.png")
	)

	# 2. 08:00 Peak-Bounce valley lighting & snow apron, Deep Winter
	main.call("set_season", SEASON_WINTER)
	dnc.call("set_time_of_day_hours", 8.0)
	await _capture_exterior(
		sw, cam, hp_cam, hp_look, 54.0, out_dir.path_join("02_heliport_0800_winter.png")
	)

	# 3. 22:00 night: toned-down green starboard tail light, white tail bulb, lit chalets, FATO
	dnc.call("set_time_of_day_hours", 22.0)
	_set_heli_night_lights(heli, true)
	var night_cam := heli_pos + Vector3(7.2, 3.6, 11.2)
	var night_look := heli_pos + Vector3(0.0, 1.5, 2.2)
	await _capture_exterior(
		sw, cam, night_cam, night_look, 52.0,
		out_dir.path_join("03_heliport_2200_night_tail_light.png"),
	)

	# 4. 12:30 Deep Winter over Täsch 1,424 m: chalets, conifers, valley floor & river in snow
	_set_heli_night_lights(heli, false)
	dnc.call("set_time_of_day_hours", 12.5)
	var taesch_cam := Vector3(3360.0, 1690.0, -5220.0)
	var taesch_look := Vector3(2940.0, 1435.0, -5820.0)
	await _capture_exterior(
		sw, cam, taesch_cam, taesch_look, 54.0,
		out_dir.path_join("04_taesch_deep_winter_1230.png"),
	)

	# 5. Deep Winter frozen white rivers & frozen glacial lake (Schwarzsee), zero green triangles
	var lake_cam := Vector3(-2540.0, 2750.0, 2960.0)
	var lake_look := Vector3(-1860.0, 2390.0, 2220.0)
	await _capture_exterior(
		sw, cam, lake_cam, lake_look, 56.0,
		out_dir.path_join("05_frozen_schwarzsee_and_rivers_winter.png"),
	)

	# 6. 17:45 Alpenglow: groomed corduroy pistes, Swiss poles, glacier crevasses, clouds
	dnc.call("set_time_of_day_hours", 17.75)
	var piste_cam := Vector3(1625.0, 2724.0, 3114.0)
	var piste_look := Vector3(-1800.0, 3080.0, 3750.0)
	await _capture_exterior(
		sw, cam, piste_cam, piste_look, 56.0,
		out_dir.path_join("06_ski_pistes_and_matterhorn_alpenglow_1745.png"),
	)

	# 7. Furi / Trockener Steg aerialways: small gondolas vs large Pendelbahn vs 3S vs chairlifts
	dnc.call("set_time_of_day_hours", 11.0)
	_position_transit_near_trockener_steg(sw.get("transit_animator"))
	var cable_cam := Vector3(-915.0, 2972.0, 4765.0)
	var cable_look := Vector3(-1055.0, 2942.0, 4915.0)
	await _capture_exterior(
		sw, cam, cable_cam, cable_look, 48.0,
		out_dir.path_join("07_gondolas_furi_small_vs_pendelbahn_vs_3s.png"),
	)

	# 8. Cockpit close-up facing 000° N: GTN 750Xi upward heli icon, compass rose, DTO ►, softkeys
	await _capture_cockpit_gtn750(
		main, cam, out_dir.path_join("08_cockpit_gtn750_zoom_and_dto.png")
	)

	# 9. Zermatt village in Summer: pure clay chalets on SWISSIMAGE meadows & narrow lanes
	main.call("set_season", SEASON_SUMMER)
	dnc.call("set_time_of_day_hours", 11.5)
	var zv_cam := Vector3(1320.0, 1810.0, -520.0)
	var zv_look := Vector3(920.0, 1612.0, -960.0)
	await _capture_exterior(
		sw, cam, zv_cam, zv_look, 50.0,
		out_dir.path_join("09_zermatt_village_summer_satellite.png"),
	)

	# 10. Alpine hut on natural rock/meadow in Summer (zero concrete slab!)
	var hut_pos := _find_landmark_pos(
		sw, "hut", "Trift", Vector3(-1119.9, 2335.7, -1648.2)
	)
	var hut_cam := hut_pos + Vector3(62.0, 32.0, 62.0)
	var hut_look := hut_pos + Vector3(0.0, 2.0, 0.0)
	await _capture_exterior(
		sw, cam, hut_cam, hut_look, 48.0,
		out_dir.path_join("10_alpine_hut_natural_ground_summer.png"),
	)

	# 11. Approaching Matterhorn with subtle ★ Matterhorn · 4,478 m · VIP VIEW popup
	main.call("set_season", SEASON_WINTER)
	dnc.call("set_time_of_day_hours", 10.5)
	var mh_pos := _find_landmark_pos(
		sw, "peak", "Matterhorn", Vector3(-5951.1, 4477.6, 4327.1)
	)
	var mh_cam := mh_pos + Vector3(3150.0, -680.0, -750.0)
	var mh_look := mh_pos + Vector3(0.0, -280.0, 0.0)
	await _capture_matterhorn_vip_popup(
		main, sw, cam, mh_pos, mh_cam, mh_look,
		out_dir.path_join("11_matterhorn_peak_popup_vip.png"),
	)

	# 12. Deep Winter steep cliff & valley in snow, frosted rock, and rime ice (zero green bands!)
	main.call("set_season", SEASON_WINTER)
	dnc.call("set_time_of_day_hours", 11.5)
	var cliff_cam := Vector3(650.0, 2050.0, -600.0)
	var cliff_look := Vector3(-900.0, 2480.0, -1100.0)
	await _capture_exterior(
		sw, cam, cliff_cam, cliff_look, 54.0,
		out_dir.path_join("12_winter_cliff_snow_and_ice.png"),
	)

	print("visual_audit_capture: completed 12 shots in %s" % out_dir)
	quit(0)


func _resolve_out_dir() -> String:
	var user_args := OS.get_cmdline_user_args()
	for arg in user_args:
		var trimmed := arg.strip_edges()
		if not trimmed.is_empty() and not trimmed.begins_with("-"):
			return trimmed
	return DEFAULT_OUT_DIR


func _prepare_scene_for_capture(main: Node3D) -> void:
	var intro: Node = main.get("intro_sequence")
	if intro != null:
		intro.set("was_skipped", true)
		intro.set_process(false)
	var title_ov: Node = main.get("title_overlay")
	if title_ov != null:
		title_ov.call("hide_title_screen")
		title_ov.set("visible", false)
	var hq_ov: Node = main.get("hq_overlay")
	if hq_ov != null:
		if hq_ov.has_method("close_overlay"):
			hq_ov.call("close_overlay")
		hq_ov.set("visible", false)
	var pause_ov: Node = main.get("pause_menu")
	if pause_ov != null:
		pause_ov.call("set_paused", false)
		pause_ov.set("visible", false)
	var kb: Node = main.get("kneeboard")
	if kb != null:
		kb.call("set_forced_open", false)
		kb.call("show_radio_callout", "", 0.0)
		if kb.has_method("set_modal_blocked"):
			kb.call("set_modal_blocked", true)
		kb.set("visible", false)
	var vhf: Node = main.get("vhf_radio")
	if vhf != null:
		vhf.call("hide_strip")
		vhf.set("visible", false)
	var hud: Node = main.get("flight_hud")
	if hud != null:
		hud.set("visible", false)

	var heli: Node = main.get("heli")
	if heli != null:
		if heli.has_method("set_pad_parked"):
			heli.call("set_pad_parked", true)
		heli.set("freeze", true)
		heli.set_process(false)
		heli.set_physics_process(false)

	var winch_ctrl: Node = main.get("winch_controller")
	if winch_ctrl != null and winch_ctrl.has_method("set_input_locked"):
		winch_ctrl.call("set_input_locked", true)

	var rig: Node = main.get("camera_rig")
	if rig != null:
		rig.call("set_stage_override", false)
		rig.call("set_intro_override", false)
		rig.call("set_photo_orbit_mode", false)
		rig.call("set_crash_focus", false)
		rig.set_process(false)
		rig.set_process_unhandled_input(false)
		var cam: Camera3D = rig.get("camera")
		if cam != null:
			cam.current = true
			cam.far = 90000.0

	var sw: Node = main.get("stylized_world")
	var dnc: Node = sw.get("day_night_controller") if sw != null else null
	if dnc != null:
		dnc.call("set_graphics_quality", QUALITY_ULTRA_RTX)
		dnc.call("set_time_passing", false)
		var env: Environment = dnc.get("environment")
		if env != null and env.sky != null:
			env.sky.process_mode = Sky.PROCESS_MODE_REALTIME


func _warmup_world(main: Node3D) -> void:
	var sw: Node = main.get("stylized_world")
	var anim: Node = sw.get("transit_animator") if sw != null else null
	if anim != null:
		anim.call("advance", 30.0)
	await _await_frames(8)


func _set_heli_night_lights(heli: Node3D, enabled: bool) -> void:
	if heli == null:
		return
	if bool(heli.get("strobes_enabled")) != enabled:
		heli.call("toggle_strobes")
	if bool(heli.get("searchlight_enabled")) != enabled:
		heli.call("toggle_searchlight")


func _position_transit_near_trockener_steg(anim: Node) -> void:
	if anim == null:
		return
	var target := Vector3(-1015.0, 2935.0, 4870.0)
	var pendel_mmi := anim.call("get_pendelbahn_multimesh") as MultiMeshInstance3D
	if pendel_mmi == null or pendel_mmi.multimesh == null:
		anim.call("advance", 45.0)
		return
	var best_step := 0
	var best_dist := INF
	var count: int = pendel_mmi.multimesh.instance_count
	for step in range(120):
		for idx in range(count):
			var p: Vector3 = TransitAnimatorScript.get_buffered_position(pendel_mmi, idx)
			var d: float = p.distance_to(target)
			if d < best_dist:
				best_dist = d
				best_step = step
		if best_dist >= 35.0 and best_dist <= 130.0:
			break
		anim.call("advance", 4.0)
	if (best_dist < 35.0 or best_dist > 130.0) and best_step > 0:
		anim.call("advance", float(best_step) * 4.0)


func _capture_exterior(
	sw: Node3D,
	cam: Camera3D,
	cam_pos: Vector3,
	look_target: Vector3,
	fov_deg: float,
	out_path: String,
) -> void:
	sw.set("focus_target", null)
	sw.call("update_streaming", look_target)
	var forward := (look_target - cam_pos).normalized()
	cam.global_transform = Transform3D(Basis.looking_at(forward, Vector3.UP), cam_pos)
	cam.fov = fov_deg
	cam.current = true
	await _await_frames(6)
	_save_viewport_png(out_path)


func _capture_cockpit_gtn750(
	main: Node3D,
	cam: Camera3D,
	out_path: String,
) -> void:
	var sw: Node3D = main.get("stylized_world")
	var heli: Node3D = main.get("heli")
	var dnc: Node = sw.get("day_night_controller")
	_set_heli_night_lights(heli, false)
	dnc.call("set_time_of_day_hours", 11.0)
	main.call("set_season", SEASON_WINTER)

	var heliport_pos: Vector3 = sw.get("heliport_position")
	var hover_pos := heliport_pos + Vector3(0.0, 220.0, 0.0)
	if heli.has_method("set_pad_parked"):
		heli.call("set_pad_parked", false)
	heli.set("gravity_scale", 0.0)
	heli.set("linear_velocity", Vector3.ZERO)
	heli.set("angular_velocity", Vector3.ZERO)
	heli.set("freeze", true)
	heli.global_transform = Transform3D(Basis.IDENTITY, hover_pos)
	heli.call("reset_physics_interpolation")
	sw.set("focus_target", heli)
	sw.call("update_streaming", hover_pos)

	var target_pos := Vector3(2994.7, 1440.8, -5805.8)
	main.set("_vhf_nav_pin_active", true)
	main.set("_vhf_nav_pin_pos", target_pos)
	main.set("_vhf_nav_pin_label", "Täsch")

	var inst: Node = main.get("instruments")
	if inst != null:
		inst.call("set_active_target", target_pos, "Täsch")
		if inst.has_method("get_gtn_canvas"):
			var gtn: Control = inst.call("get_gtn_canvas")
			if gtn != null and gtn.has_method("set_range_index"):
				gtn.call("set_range_index", 3)
				gtn.set("winter_active", true)

	var tel: Dictionary = heli.call("get_telemetry")
	tel["heading_deg"] = 0.0
	tel["ground_track_deg"] = 12.0
	tel["airspeed_kmh"] = 96.0
	tel["ground_speed_mps"] = 26.7
	tel["agl_m"] = 220.0
	tel["asl_m"] = hover_pos.y
	tel["local_time_hours"] = 11.0
	if inst != null:
		inst.call("update_telemetry", tel)

	await _await_frames(6)
	heli.global_transform = Transform3D(Basis.IDENTITY, hover_pos)
	heli.set("linear_velocity", Vector3.ZERO)
	heli.call("reset_physics_interpolation")
	if inst != null:
		inst.call("update_telemetry", tel)
	var gtn_mesh := inst.get("_gtn_mesh") as Node3D if inst != null else null
	var eye_pos := heli.to_global(Vector3(0.23, 1.18, -1.07))
	var look_pt := heli.to_global(Vector3(0.23, 1.03, -1.56))
	var up_dir := Vector3.UP
	if gtn_mesh != null:
		look_pt = gtn_mesh.global_position
		eye_pos = look_pt + gtn_mesh.global_basis.z.normalized() * 0.44
		up_dir = gtn_mesh.global_basis.y.normalized()
	var forward := (look_pt - eye_pos).normalized()
	cam.global_transform = Transform3D(Basis.looking_at(forward, up_dir), eye_pos)
	cam.fov = 48.0
	cam.current = true
	await _await_frames(3)
	_save_viewport_png(out_path)
	heli.set("gravity_scale", 1.0)
	if heli.has_method("set_pad_parked"):
		heli.call("set_pad_parked", true)


func _find_landmark_pos(
	sw: Node3D, kind: String, name_substr: String, fallback: Vector3
) -> Vector3:
	if sw == null:
		return fallback
	var lms: Variant = sw.call("get_landmarks")
	if lms is Array:
		var k_low := kind.to_lower()
		var n_low := name_substr.to_lower()
		var partial := Vector3.INF
		for raw in lms as Array:
			if raw is Dictionary:
				var lm := raw as Dictionary
				if str(lm.get("kind", "")).to_lower() != k_low:
					continue
				var lm_name := str(lm.get("name", ""))
				var primary := lm_name.split("|")[0].strip_edges().to_lower()
				var p: Variant = lm.get("local", fallback)
				if not (p is Vector3):
					continue
				if primary == n_low:
					return p as Vector3
				if partial == Vector3.INF and n_low in lm_name.to_lower():
					partial = p as Vector3
		if partial != Vector3.INF:
			return partial
	return fallback


func _capture_matterhorn_vip_popup(
	main: Node3D,
	sw: Node3D,
	cam: Camera3D,
	mh_pos: Vector3,
	cam_pos: Vector3,
	look_target: Vector3,
	out_path: String,
) -> void:
	main.set_process(false)
	sw.set("focus_target", null)
	sw.call("update_streaming", look_target)
	var forward := (look_target - cam_pos).normalized()
	cam.global_transform = Transform3D(Basis.looking_at(forward, Vector3.UP), cam_pos)
	cam.fov = 52.0
	cam.current = true
	var mno: Node = main.get("mountain_name_overlay")
	if mno != null:
		mno.call(
			"set_vip_target_peaks",
			[{"name": "Matterhorn", "pos": mh_pos, "elevation_m": 4478.0}],
			0,
			true,
		)
	for _i in range(8):
		await process_frame
		if mno != null:
			mno.call("update_view", 0.25, cam, cam_pos, false)
	await _await_frames(2)
	_save_viewport_png(out_path)
	if mno != null:
		mno.call("set_vip_target_peaks", [], 0, false)
		mno.call("update_view", 1.0, cam, cam_pos, true)
	main.set_process(true)


func _await_frames(count: int) -> void:
	for _i in range(count):
		await process_frame


func _save_viewport_png(out_path: String) -> void:
	var vp := get_root().get_viewport()
	if vp == null:
		printerr("visual_audit_capture: missing root viewport")
		return
	var tex := vp.get_texture()
	if tex == null:
		printerr("visual_audit_capture: missing viewport texture")
		return
	var img := tex.get_image()
	if img == null or img.is_empty():
		printerr("visual_audit_capture: empty image for %s" % out_path)
		return
	var err := img.save_png(out_path)
	if err != OK:
		printerr("visual_audit_capture: failed to save %s (%d)" % [out_path, err])
	else:
		print("visual_audit_capture: saved %s (%dx%d)" % [
			out_path, img.get_width(), img.get_height()
		])
