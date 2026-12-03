class_name CockpitInstruments
extends Node3D
## 3D H125 T-pedestal glass avionics (G500H TXi, VEMD, GTN 750Xi),
## SwitchPanel3D physical toggles, and convex Belly Cargo Mirror.

signal switch_toggled(switch_id: String, new_state: bool)

const SWITCH_SPECS := [
	{"id": "sas", "label": "SAS", "col": Color(0.20, 0.90, 0.42), "guarded": false},
	{"id": "searchlight", "label": "LDG LIGHT", "col": Color(0.95, 0.92, 0.55), "guarded": false},
	{"id": "strobes", "label": "STROBE", "col": Color(0.98, 0.35, 0.22), "guarded": false},
	{"id": "hoist", "label": "HOIST", "col": Color(0.32, 0.85, 0.98), "guarded": false},
	{"id": "nvg", "label": "NVG", "col": Color(0.25, 0.98, 0.45), "guarded": false},
	{"id": "jettison", "label": "JETTISON", "col": Color(0.98, 0.18, 0.16), "guarded": true},
]

var _heli: HeliBody
var _pedestal_root: Node3D
var _glare_shield: MeshInstance3D

var _g500_vp: SubViewport
var _g500_canvas: _G500HCanvas
var _g500_mesh: MeshInstance3D
var _vemd_vp: SubViewport
var _vemd_canvas: _VEMDCanvas
var _vemd_mesh: MeshInstance3D
var _gtn_vp: SubViewport
var _gtn_canvas: _GTN750Canvas
var _gtn_mesh: MeshInstance3D
var _switch_panel: Node3D
var _switches: Dictionary = {}
var _mirror_viewport: SubViewport
var _mirror_cam: Camera3D
var _mirror_mesh: MeshInstance3D

var _telemetry: Dictionary = {}
var _landmarks: Array = []
var _active_target_pos: Vector3 = Vector3.ZERO
var _active_target_name: String = ""
var _has_active_target: bool = false
var _local_time_hours: float = 9.5
var _jettison_flash_timer: float = 0.0


func setup_on_helicopter(heli: HeliBody) -> void:
	_heli = heli
	var inst_socket := heli.get_node_or_null("CockpitInstrumentsSocket") as Node3D
	if inst_socket != null and get_parent() != inst_socket:
		if get_parent() != null:
			get_parent().remove_child(self)
		inst_socket.add_child(self)
	_build_pedestal_and_screens()
	_build_switch_panel()
	_build_belly_mirror(heli)
	if not heli.systems_changed.is_connected(_sync_switches_from_heli):
		heli.systems_changed.connect(_sync_switches_from_heli)
	_sync_switches_from_heli()


func update_telemetry(telemetry: Dictionary) -> void:
	_telemetry = telemetry
	if telemetry.has("local_time_hours"):
		_local_time_hours = float(telemetry["local_time_hours"])
	if _landmarks.is_empty():
		_try_auto_discover_landmarks()
	if _g500_canvas != null:
		_g500_canvas.telemetry = telemetry
		_g500_canvas.queue_redraw()
	if _vemd_canvas != null:
		_vemd_canvas.telemetry = telemetry
		_vemd_canvas.queue_redraw()
	if _gtn_canvas != null:
		_gtn_canvas.telemetry = telemetry
		_gtn_canvas.landmarks = _landmarks
		_gtn_canvas.active_target_pos = _active_target_pos
		_gtn_canvas.active_target_name = _active_target_name
		_gtn_canvas.has_active_target = _has_active_target
		_gtn_canvas.local_time_hours = _local_time_hours
		_gtn_canvas.queue_redraw()
	_sync_switches_from_heli()


func set_landmarks(landmarks_list: Array) -> void:
	_landmarks = landmarks_list.duplicate()
	if _gtn_canvas != null:
		_gtn_canvas.landmarks = _landmarks
		_gtn_canvas.queue_redraw()


func set_active_target(target_pos: Vector3, target_name: String = "") -> void:
	_active_target_pos = target_pos
	_active_target_name = target_name
	_has_active_target = true


func clear_active_target() -> void:
	_has_active_target = false
	_active_target_name = ""


func set_local_time_hours(hours: float) -> void:
	_local_time_hours = fposmod(hours, 24.0)


func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		if mb.pressed and mb.button_index == MOUSE_BUTTON_LEFT:
			var alt_held := Input.is_key_pressed(KEY_ALT) or (
				InputMap.has_action("cockpit_interact")
				and Input.is_action_pressed("cockpit_interact")
			)
			if alt_held:
				var vp := get_viewport()
				var cam := vp.get_camera_3d() if vp != null else null
				if cam != null and not try_raycast_toggle(cam, mb.position).is_empty():
					vp.set_input_as_handled()


func _process(delta: float) -> void:
	if _jettison_flash_timer > 0.0:
		_jettison_flash_timer = maxf(_jettison_flash_timer - delta, 0.0)
	_animate_switches(delta)
	_update_belly_mirror_camera()


func handle_cockpit_raycast_hit(hit: Dictionary) -> String:
	var col_obj := hit.get("collider") as Node
	if col_obj != null and col_obj.has_meta("switch_id"):
		var sid := str(col_obj.get_meta("switch_id"))
		if toggle_switch_by_name(sid):
			return sid
	return ""


func try_raycast_toggle(camera: Camera3D, screen_pos: Vector2) -> String:
	if camera == null or not is_inside_tree():
		return ""
	var origin := camera.project_ray_origin(screen_pos)
	var dir := camera.project_ray_normal(screen_pos)
	var world := get_world_3d()
	if world != null and world.direct_space_state != null:
		var query := PhysicsRayQueryParameters3D.create(origin, origin + dir * 4.0)
		query.collide_with_areas = true
		query.collide_with_bodies = false
		var hit := world.direct_space_state.intersect_ray(query)
		if not hit.is_empty():
			var col_obj := hit.get("collider") as Node
			if col_obj != null and col_obj.has_meta("switch_id"):
				var sid := str(col_obj.get_meta("switch_id"))
				if toggle_switch_by_name(sid):
					return sid

	# Geometric ray-sphere fallback for direct screen-space clicks & isolated unit tests.
	var best_id := ""
	var best_dist := 0.065
	for sid in _switches.keys():
		var sw: Dictionary = _switches[sid]
		var pivot := sw["pivot"] as Node3D
		if pivot == null:
			continue
		var sw_pos := pivot.global_position
		var to_sw := sw_pos - origin
		var proj := to_sw.dot(dir)
		if proj <= 0.0 or proj > 3.5:
			continue
		var perp_dist := (origin + dir * proj).distance_to(sw_pos)
		if perp_dist < best_dist:
			best_dist = perp_dist
			best_id = str(sid)
	if not best_id.is_empty() and toggle_switch_by_name(best_id):
		return best_id
	return ""


func toggle_switch_by_name(switch_id: String) -> bool:
	if _heli == null or not _switches.has(switch_id):
		return false
	match switch_id:
		"sas":
			_heli.toggle_sas()
			switch_toggled.emit("sas", _heli.sas_enabled)
		"searchlight":
			_heli.toggle_searchlight()
			switch_toggled.emit("searchlight", _heli.searchlight_enabled)
		"strobes":
			_heli.toggle_strobes()
			switch_toggled.emit("strobes", _heli.strobes_enabled)
		"hoist":
			_heli.toggle_hoist_power()
			switch_toggled.emit("hoist", _heli.hoist_enabled)
		"nvg":
			_heli.toggle_nvg()
			switch_toggled.emit("nvg", _heli.nvg_enabled)
		"jettison":
			_jettison_flash_timer = 1.2
			_heli.trigger_jettison()
			switch_toggled.emit("jettison", true)
		_:
			return false
	_sync_switches_from_heli()
	return true


func get_switch_state(switch_id: String) -> bool:
	if not _switches.has(switch_id):
		return false
	return bool((_switches[switch_id] as Dictionary).get("active", false))


func get_switch_lever_angle_deg(switch_id: String) -> float:
	if not _switches.has(switch_id):
		return 0.0
	var lever := (_switches[switch_id] as Dictionary).get("lever") as Node3D
	if lever == null:
		return 0.0
	return rad_to_deg(lever.rotation.x)


func _update_belly_mirror_camera() -> void:
	if _mirror_cam == null or _heli == null or not is_instance_valid(_heli):
		return
	var belly := _heli.get_node_or_null("BellyHookSocket") as Node3D
	var heli_xf := (
		_heli.get_global_transform_interpolated() if _heli.is_inside_tree()
		else _heli.global_transform
	)
	var origin := heli_xf.origin
	if belly != null:
		origin = (
			belly.get_global_transform_interpolated().origin if belly.is_inside_tree()
			else belly.global_position
		)
	_mirror_cam.global_position = origin + Vector3(0.0, -0.15, 0.0)
	var down_target := _mirror_cam.global_position + Vector3(0.0, -10.0, -0.3)
	var up_hint := -heli_xf.basis.z
	if up_hint.length_squared() < 0.01:
		up_hint = Vector3.FORWARD
	_mirror_cam.look_at(down_target, up_hint)


func _build_pedestal_and_screens() -> void:
	if _pedestal_root != null:
		return
	_pedestal_root = Node3D.new()
	_pedestal_root.name = "TPedestal"
	_pedestal_root.rotation = Vector3(deg_to_rad(-24.0), 0.0, 0.0)
	add_child(_pedestal_root)

	# GlareShieldScreen node preserved directly on CockpitInstruments for compatibility.
	_glare_shield = MeshInstance3D.new()
	_glare_shield.name = "GlareShieldScreen"
	var bezel := BoxMesh.new()
	bezel.size = Vector3(0.47, 0.21, 0.025)
	_glare_shield.mesh = bezel
	_glare_shield.position = Vector3(-0.045, 0.052, -0.042)
	_glare_shield.rotation = _pedestal_root.rotation
	var bmat := StandardMaterial3D.new()
	bmat.albedo_color = Color(0.10, 0.12, 0.15, 1.0)
	bmat.roughness = 0.65
	_glare_shield.material_override = bmat
	add_child(_glare_shield)

	# 1. GARMIN G500H TXi (PFD) - upper right, directly in front of PIC seat.
	_g500_vp = _make_screen_viewport("G500HViewport", Vector2i(512, 400))
	_g500_canvas = _G500HCanvas.new()
	_g500_canvas.size = Vector2(512, 400)
	_g500_vp.add_child(_g500_canvas)
	_g500_mesh = _make_screen_quad(
		_pedestal_root, "G500HScreen", Vector2(0.22, 0.172),
		Vector3(0.068, 0.058, 0.002), _g500_vp
	)

	# 2. AIRBUS VEMD (Engine / FLI) - upper left of T-pedestal.
	_vemd_vp = _make_screen_viewport("VEMDViewport", Vector2i(480, 400))
	_vemd_canvas = _VEMDCanvas.new()
	_vemd_canvas.size = Vector2(480, 400)
	_vemd_vp.add_child(_vemd_canvas)
	_vemd_mesh = _make_screen_quad(
		_pedestal_root, "VEMDScreen", Vector2(0.185, 0.155),
		Vector3(-0.148, 0.055, 0.002), _vemd_vp
	)

	# 3. GARMIN GTN 750Xi (Moving Map) - center stem of T-pedestal.
	_gtn_vp = _make_screen_viewport("GTN750Viewport", Vector2i(480, 420))
	_gtn_canvas = _GTN750Canvas.new()
	_gtn_canvas.size = Vector2(480, 420)
	_gtn_vp.add_child(_gtn_canvas)
	_gtn_mesh = _make_screen_quad(
		_pedestal_root, "GTN750Screen", Vector2(0.195, 0.170),
		Vector3(-0.048, -0.125, 0.002), _gtn_vp
	)


func _make_screen_viewport(vp_name: String, vp_size: Vector2i) -> SubViewport:
	var vp := SubViewport.new()
	vp.name = vp_name
	vp.size = vp_size
	vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	vp.transparent_bg = false
	add_child(vp)
	return vp


func _make_screen_quad(
	parent: Node3D,
	mesh_name: String,
	quad_size: Vector2,
	pos: Vector3,
	vp: SubViewport
) -> MeshInstance3D:
	var frame := MeshInstance3D.new()
	frame.name = "%sBezel" % mesh_name
	var fbox := BoxMesh.new()
	fbox.size = Vector3(quad_size.x + 0.014, quad_size.y + 0.014, 0.014)
	frame.mesh = fbox
	frame.position = pos + Vector3(0.0, 0.0, -0.008)
	var fmat := StandardMaterial3D.new()
	fmat.albedo_color = Color(0.08, 0.09, 0.11, 1.0)
	frame.material_override = fmat
	parent.add_child(frame)

	var screen := MeshInstance3D.new()
	screen.name = mesh_name
	var quad := QuadMesh.new()
	quad.size = quad_size
	screen.mesh = quad
	screen.position = pos
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.albedo_texture = vp.get_texture()
	screen.material_override = mat
	parent.add_child(screen)
	return screen


func _build_switch_panel() -> void:
	if _switch_panel != null:
		return
	_switch_panel = Node3D.new()
	_switch_panel.name = "SwitchPanel3D"
	_switch_panel.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
	_switch_panel.position = Vector3(0.135, -0.115, 0.004)
	_pedestal_root.add_child(_switch_panel)

	var plate := MeshInstance3D.new()
	plate.name = "SwitchPanelPlate"
	var pbox := BoxMesh.new()
	pbox.size = Vector3(0.145, 0.145, 0.016)
	plate.mesh = pbox
	plate.position = Vector3(0.0, 0.0, -0.008)
	var pmat := StandardMaterial3D.new()
	pmat.albedo_color = Color(0.13, 0.15, 0.18, 1.0)
	pmat.roughness = 0.55
	plate.material_override = pmat
	_switch_panel.add_child(plate)

	var metal_mat := StandardMaterial3D.new()
	metal_mat.albedo_color = Color(0.76, 0.78, 0.82, 1.0)
	metal_mat.metallic = 0.85
	metal_mat.roughness = 0.25

	for idx in SWITCH_SPECS.size():
		var spec_dict: Dictionary = SWITCH_SPECS[idx]
		var sid := str(spec_dict["id"])
		var row := idx / 3
		var col_idx := idx % 3
		var sx := -0.044 + float(col_idx) * 0.044
		var sy := 0.032 - float(row) * 0.064

		var pivot := Node3D.new()
		pivot.name = "Switch_%s" % sid
		pivot.position = Vector3(sx, sy, 0.002)
		_switch_panel.add_child(pivot)

		var lever_pivot := Node3D.new()
		lever_pivot.name = "LeverPivot"
		pivot.add_child(lever_pivot)

		var lever := MeshInstance3D.new()
		lever.name = "Lever"
		var cyl := CylinderMesh.new()
		cyl.top_radius = 0.004
		cyl.bottom_radius = 0.003
		cyl.height = 0.024
		lever.mesh = cyl
		lever.rotation = Vector3(deg_to_rad(90.0), 0.0, 0.0)
		lever.position = Vector3(0.0, 0.0, 0.012)
		lever.material_override = metal_mat
		lever_pivot.add_child(lever)

		var led := MeshInstance3D.new()
		led.name = "LED"
		var sph := SphereMesh.new()
		sph.radius = 0.0045
		sph.height = 0.009
		led.mesh = sph
		led.position = Vector3(0.0, 0.019, 0.002)
		var lmat := StandardMaterial3D.new()
		lmat.albedo_color = Color(0.15, 0.16, 0.18, 1.0)
		lmat.emission_enabled = true
		lmat.emission = spec_dict["col"] as Color
		lmat.emission_energy_multiplier = 0.0
		led.material_override = lmat
		pivot.add_child(led)

		var lbl := Label3D.new()
		lbl.name = "Legend"
		lbl.text = str(spec_dict["label"])
		lbl.position = Vector3(0.0, -0.020, 0.002)
		lbl.pixel_size = 0.00045
		lbl.font_size = 20
		lbl.modulate = Color(0.88, 0.91, 0.95)
		pivot.add_child(lbl)

		if bool(spec_dict["guarded"]):
			var guard := MeshInstance3D.new()
			guard.name = "SafetyGuard"
			var gbox := BoxMesh.new()
			gbox.size = Vector3(0.022, 0.024, 0.018)
			guard.mesh = gbox
			guard.position = Vector3(0.0, 0.004, 0.010)
			var gmat := StandardMaterial3D.new()
			gmat.albedo_color = Color(0.86, 0.14, 0.12, 0.52)
			gmat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
			guard.material_override = gmat
			pivot.add_child(guard)

		var col_area := Area3D.new()
		col_area.name = "HitArea"
		col_area.collision_layer = 1 << 7
		col_area.collision_mask = 0
		col_area.monitoring = false
		col_area.monitorable = false
		col_area.set_meta("switch_id", sid)
		var cshape := CollisionShape3D.new()
		var cbox := BoxShape3D.new()
		cbox.size = Vector3(0.036, 0.044, 0.032)
		cshape.shape = cbox
		col_area.add_child(cshape)
		pivot.add_child(col_area)

		_switches[sid] = {
			"pivot": pivot,
			"lever": lever_pivot,
			"led_mat": lmat,
			"color": spec_dict["col"],
			"active": false,
			"target_angle": deg_to_rad(-24.0),
		}


func _sync_switches_from_heli() -> void:
	if _heli == null or _switches.is_empty():
		return
	var states := {
		"sas": _heli.sas_enabled,
		"searchlight": _heli.searchlight_enabled,
		"strobes": _heli.strobes_enabled,
		"hoist": _heli.hoist_enabled,
		"nvg": _heli.nvg_enabled,
		"jettison": _jettison_flash_timer > 0.0,
	}
	for sid in states.keys():
		if not _switches.has(sid):
			continue
		var sw: Dictionary = _switches[sid]
		var on := bool(states[sid])
		sw["active"] = on
		sw["target_angle"] = deg_to_rad(24.0 if on else -24.0)
		var lmat := sw["led_mat"] as StandardMaterial3D
		if lmat != null:
			var base_col := sw["color"] as Color
			lmat.albedo_color = base_col if on else Color(0.14, 0.16, 0.19)
			lmat.emission_energy_multiplier = 3.2 if on else 0.05


func _animate_switches(delta: float) -> void:
	if _switches.is_empty():
		return
	var t := clampf(delta * 16.0, 0.0, 1.0)
	for sid in _switches.keys():
		var sw: Dictionary = _switches[sid]
		var lever := sw["lever"] as Node3D
		if lever != null:
			var target_ang := float(sw["target_angle"])
			lever.rotation.x = lerpf(lever.rotation.x, target_ang, t)


func _build_belly_mirror(heli: HeliBody) -> void:
	var mirror_socket := heli.get_node_or_null("BellyMirrorSocket") as Node3D
	if mirror_socket == null or _mirror_mesh != null:
		return

	_mirror_viewport = SubViewport.new()
	_mirror_viewport.name = "BellyMirrorViewport"
	_mirror_viewport.size = Vector2i(320, 320)
	_mirror_viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	mirror_socket.add_child(_mirror_viewport)

	_mirror_cam = Camera3D.new()
	_mirror_cam.name = "BellyMirrorCamera"
	_mirror_cam.physics_interpolation_mode = Node.PHYSICS_INTERPOLATION_MODE_OFF
	_mirror_cam.fov = 74.0
	_mirror_cam.far = 4000.0
	_mirror_viewport.add_child(_mirror_cam)

	var frame := MeshInstance3D.new()
	frame.name = "BellyMirrorFrame"
	var frame_box := BoxMesh.new()
	frame_box.size = Vector3(0.22, 0.15, 0.025)
	frame.mesh = frame_box
	var frame_mat := StandardMaterial3D.new()
	frame_mat.albedo_color = Color(0.12, 0.14, 0.17, 1.0)
	frame_mat.metallic = 0.35
	frame.material_override = frame_mat
	mirror_socket.add_child(frame)

	_mirror_mesh = MeshInstance3D.new()
	_mirror_mesh.name = "BellyMirrorGlass"
	var mquad := QuadMesh.new()
	mquad.size = Vector2(0.19, 0.125)
	_mirror_mesh.mesh = mquad
	_mirror_mesh.position = Vector3(0.0, 0.0, 0.015)

	var mmat := StandardMaterial3D.new()
	mmat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mmat.albedo_texture = _mirror_viewport.get_texture()
	_mirror_mesh.material_override = mmat
	mirror_socket.add_child(_mirror_mesh)
	mirror_socket.rotation = Vector3(deg_to_rad(-16.0), deg_to_rad(-24.0), 0.0)


func _try_auto_discover_landmarks() -> void:
	if _heli == null or not is_instance_valid(_heli):
		return
	var parent := _heli.get_parent()
	if parent == null:
		return
	var pg := parent.get_node_or_null("ProvingGround")
	if pg != null and pg.has_method("get_landmarks"):
		_landmarks = pg.get_landmarks()
		return
	var sw := parent.get_node_or_null("StylizedZermattWorld")
	if sw != null and sw.has_method("get_landmarks"):
		_landmarks = sw.get_landmarks()


class _G500HCanvas:
	extends Control
	var telemetry: Dictionary = {}

	func _draw() -> void:
		draw_rect(Rect2(Vector2.ZERO, size), Color(0.04, 0.06, 0.09))
		var font := ThemeDB.fallback_font
		var ias := float(telemetry.get("airspeed_kmh", 0.0))
		var asl := float(telemetry.get("asl_m", 0.0))
		var agl := float(telemetry.get("agl_m", 0.0))
		var vario := float(telemetry.get("vario_mps", 0.0))
		var hdg := float(telemetry.get("heading_deg", 0.0))
		var pitch := float(telemetry.get("pitch_rad", 0.0))
		var roll := float(telemetry.get("roll_rad", 0.0))
		var slip := float(telemetry.get("sideslip_mps", 0.0))
		var sas := bool(telemetry.get("sas_enabled", true))
		var nvg := bool(telemetry.get("nvg_enabled", false))

		# Artificial horizon center area.
		var adi_rect := Rect2(86, 36, 336, 268)
		_draw_attitude_sphere(adi_rect, pitch, roll, slip, font)
		_draw_ias_tape(Rect2(6, 36, 76, 268), ias, font)
		_draw_alt_vsi_tape(Rect2(426, 36, 80, 268), asl, agl, vario, font)
		_draw_heading_tape(Rect2(86, 312, 336, 78), hdg, font)

		# Top avionics header bar.
		draw_rect(Rect2(0, 0, size.x, 32), Color(0.08, 0.11, 0.15))
		draw_string(
			font, Vector2(12, 22), "GARMIN G500H TXi",
			HORIZONTAL_ALIGNMENT_LEFT, 220, 15, Color(0.84, 0.92, 1.0)
		)
		var sas_col := Color(0.24, 0.92, 0.45) if sas else Color(0.96, 0.68, 0.18)
		draw_string(
			font, Vector2(260, 22), "SAS" if sas else "PRO",
			HORIZONTAL_ALIGNMENT_LEFT, 60, 15, sas_col
		)
		if nvg:
			draw_string(
				font, Vector2(330, 22), "NVG",
				HORIZONTAL_ALIGNMENT_LEFT, 60, 15, Color(0.30, 1.0, 0.42)
			)
		var rad_col := (
			Color(0.96, 0.24, 0.20) if agl < 4.0
			else (Color(0.98, 0.74, 0.18) if agl < 15.0 else Color(0.32, 0.94, 0.56))
		)
		draw_string(
			font, Vector2(390, 22), "RAD %dm" % roundi(agl),
			HORIZONTAL_ALIGNMENT_RIGHT, 112, 15, rad_col
		)

	func _draw_attitude_sphere(
		rect: Rect2, pitch_rad: float, roll_rad: float, slip_mps: float, font: Font
	) -> void:
		var c := rect.get_center()
		var sky := Color(0.14, 0.40, 0.72)
		var ground := Color(0.42, 0.28, 0.16)
		draw_rect(rect, sky)
		var up_vec := Vector2(sin(-roll_rad), -cos(-roll_rad))
		var right_vec := Vector2(cos(-roll_rad), sin(-roll_rad))
		var pitch_px := clampf(rad_to_deg(pitch_rad) * 4.2, -110.0, 110.0)
		var h_center := c + up_vec * (-pitch_px)
		var g_poly := PackedVector2Array([
			h_center - right_vec * 260.0,
			h_center + right_vec * 260.0,
			h_center + right_vec * 260.0 - up_vec * 260.0,
			h_center - right_vec * 260.0 - up_vec * 260.0,
		])
		draw_colored_polygon(g_poly, ground)
		draw_line(
			h_center - right_vec * 160.0, h_center + right_vec * 160.0, Color.WHITE, 2.5
		)
		for deg in [-20, -10, 10, 20]:
			var lc := h_center + up_vec * (float(deg) * 4.2)
			if rect.has_point(lc):
				draw_line(lc - right_vec * 34.0, lc + right_vec * 34.0, Color.WHITE, 1.8)
				draw_string(
					font, lc + right_vec * 40.0 + Vector2(0, 5), "%d" % absf(deg),
					HORIZONTAL_ALIGNMENT_LEFT, 28, 12, Color.WHITE
				)
		# Fixed aircraft symbol & slip/skid ball.
		draw_line(c + Vector2(-36, 0), c + Vector2(-12, 0), Color(0.98, 0.85, 0.15), 3.5)
		draw_line(c + Vector2(12, 0), c + Vector2(36, 0), Color(0.98, 0.85, 0.15), 3.5)
		draw_line(c + Vector2(-12, 0), c, Color(0.98, 0.85, 0.15), 3.5)
		draw_line(c + Vector2(12, 0), c, Color(0.98, 0.85, 0.15), 3.5)

		var ball_y := rect.end.y - 16.0
		draw_rect(Rect2(c.x - 42.0, ball_y - 7.0, 84.0, 14.0), Color(0.10, 0.12, 0.16))
		draw_line(Vector2(c.x - 10, ball_y - 7), Vector2(c.x - 10, ball_y + 7), Color.WHITE, 1.5)
		draw_line(Vector2(c.x + 10, ball_y - 7), Vector2(c.x + 10, ball_y + 7), Color.WHITE, 1.5)
		var ball_x := clampf(c.x + slip_mps * 3.5, c.x - 34.0, c.x + 34.0)
		draw_circle(Vector2(ball_x, ball_y), 5.5, Color(0.95, 0.97, 1.0))
		draw_rect(rect, Color(0.24, 0.30, 0.38), false, 2.0)

	func _draw_ias_tape(rect: Rect2, ias: float, font: Font) -> void:
		draw_rect(rect, Color(0.08, 0.10, 0.14))
		draw_rect(rect, Color(0.24, 0.30, 0.38), false, 1.5)
		var cy := rect.get_center().y
		var base_step := floori(ias / 20.0) * 20
		for k in range(-4, 5):
			var spd := base_step + k * 20
			if spd < 0:
				continue
			var ty := cy - (float(spd) - ias) * 2.1
			if ty >= rect.position.y + 8.0 and ty <= rect.end.y - 8.0:
				draw_line(Vector2(rect.end.x - 10, ty), Vector2(rect.end.x, ty), Color.WHITE, 1.5)
				draw_string(
					font, Vector2(rect.position.x + 6, ty + 5), "%d" % spd,
					HORIZONTAL_ALIGNMENT_LEFT, 48, 13, Color(0.84, 0.90, 0.96)
				)
		draw_rect(Rect2(rect.position.x + 2, cy - 16, rect.size.x - 4, 32), Color(0.04, 0.06, 0.08))
		draw_rect(
			Rect2(rect.position.x + 2, cy - 16, rect.size.x - 4, 32),
			Color(0.28, 0.85, 0.96), false, 2.0
		)
		draw_string(
			font, Vector2(rect.position.x + 4, cy + 5), "%d" % roundi(ias),
			HORIZONTAL_ALIGNMENT_CENTER, rect.size.x - 8, 17, Color.WHITE
		)
		draw_string(
			font, Vector2(rect.position.x + 4, rect.end.y - 6), "km/h",
			HORIZONTAL_ALIGNMENT_CENTER, rect.size.x - 8, 11, Color(0.55, 0.82, 0.95)
		)

	func _draw_alt_vsi_tape(
		rect: Rect2, asl: float, agl: float, vario: float, font: Font
	) -> void:
		draw_rect(rect, Color(0.08, 0.10, 0.14))
		draw_rect(rect, Color(0.24, 0.30, 0.38), false, 1.5)
		var cy := rect.get_center().y
		var base_alt := floori(asl / 100.0) * 100
		for k in range(-4, 5):
			var alt := base_alt + k * 100
			var ty := cy - (float(alt) - asl) * 0.48
			if ty >= rect.position.y + 8.0 and ty <= rect.end.y - 26.0:
				draw_line(
					Vector2(rect.position.x, ty), Vector2(rect.position.x + 8, ty), Color.WHITE, 1.5
				)
				draw_string(
					font, Vector2(rect.position.x + 12, ty + 5), "%d" % alt,
					HORIZONTAL_ALIGNMENT_LEFT, 54, 12, Color(0.84, 0.90, 0.96)
				)
		draw_rect(Rect2(rect.position.x + 2, cy - 16, rect.size.x - 14, 32), Color(0.04, 0.06, 0.08))
		draw_rect(
			Rect2(rect.position.x + 2, cy - 16, rect.size.x - 14, 32),
			Color(0.32, 0.94, 0.56), false, 2.0
		)
		draw_string(
			font, Vector2(rect.position.x + 3, cy + 5), "%d" % roundi(asl),
			HORIZONTAL_ALIGNMENT_CENTER, rect.size.x - 18, 15, Color.WHITE
		)
		# VSI bar on far right edge.
		var vx := rect.end.x - 6.0
		var v_bg := Color(0.2, 0.25, 0.3)
		draw_line(Vector2(vx, rect.position.y + 18), Vector2(vx, rect.end.y - 34), v_bg, 5.0)
		var vy := clampf(-vario / 10.0, -1.0, 1.0) * 85.0
		var vcol := Color(0.96, 0.36, 0.28) if vario < -4.5 else Color(0.34, 0.92, 0.62)
		draw_line(Vector2(vx, cy), Vector2(vx, cy + vy), vcol, 5.0)
		draw_string(
			font, Vector2(rect.position.x + 2, rect.end.y - 6),
			"V%+.1f A%d" % [vario, roundi(agl)],
			HORIZONTAL_ALIGNMENT_CENTER, rect.size.x - 4, 11, Color(0.75, 0.88, 0.95)
		)

	func _draw_heading_tape(rect: Rect2, hdg_deg: float, font: Font) -> void:
		draw_rect(rect, Color(0.08, 0.10, 0.14))
		draw_rect(rect, Color(0.24, 0.30, 0.38), false, 1.5)
		var cx := rect.get_center().x
		var base_hdg := floori(hdg_deg / 15.0) * 15
		for k in range(-6, 7):
			var h := base_hdg + k * 15
			var diff := wrapf(float(h) - hdg_deg, -180.0, 180.0)
			var tx := cx + diff * 2.4
			if tx >= rect.position.x + 12.0 and tx <= rect.end.x - 12.0:
				var tick_x := Vector2(tx, rect.position.y + 24)
				draw_line(tick_x, tick_x + Vector2(0, 10), Color.WHITE, 1.5)
				var h_mod := posmod(h, 360)
				var txt := "%03d" % h_mod
				if h_mod == 0:
					txt = "N"
				elif h_mod == 90:
					txt = "E"
				elif h_mod == 180:
					txt = "S"
				elif h_mod == 270:
					txt = "W"
				draw_string(
					font, Vector2(tx - 16, rect.position.y + 52), txt,
					HORIZONTAL_ALIGNMENT_CENTER, 32, 13, Color(0.86, 0.92, 0.98)
				)
		draw_rect(Rect2(cx - 32, rect.position.y + 3, 64, 24), Color(0.04, 0.06, 0.08))
		draw_rect(Rect2(cx - 32, rect.position.y + 3, 64, 24), Color(0.95, 0.80, 0.22), false, 1.5)
		draw_string(
			font, Vector2(cx - 30, rect.position.y + 21), "%03d°" % roundi(hdg_deg),
			HORIZONTAL_ALIGNMENT_CENTER, 60, 15, Color.WHITE
		)


class _VEMDCanvas:
	extends Control
	var telemetry: Dictionary = {}

	func _draw() -> void:
		draw_rect(Rect2(Vector2.ZERO, size), Color(0.04, 0.06, 0.09))
		var font := ThemeDB.fallback_font
		var torque := float(telemetry.get("torque_pct", 0.0))
		var col := float(telemetry.get("collective", 0.0))
		var fuel_pct := float(telemetry.get("fuel_pct", 65.0))
		var fuel_kg := float(telemetry.get("fuel_kg", 276.0))
		var cable := float(telemetry.get("cable_length_m", 0.0))
		var tension := float(telemetry.get("cable_tension_n", 0.0))
		var vrs := bool(telemetry.get("vrs_active", false))
		var hoist_on := bool(telemetry.get("hoist_enabled", true))

		var tot_c := 415.0 + torque * 4.45
		var ng_pct := 68.0 + col * 31.5

		draw_rect(Rect2(0, 0, size.x, 32), Color(0.08, 0.11, 0.15))
		draw_string(
			font, Vector2(12, 22), "AIRBUS VEMD / FLI",
			HORIZONTAL_ALIGNMENT_LEFT, 260, 15, Color(0.84, 0.92, 1.0)
		)
		if vrs:
			draw_string(
				font, Vector2(330, 22), "VRS WARN",
				HORIZONTAL_ALIGNMENT_RIGHT, 140, 15, Color(0.98, 0.22, 0.18)
			)

		# First Limit Indicator (FLI) arc.
		_draw_fli_arc(Vector2(142, 165), 96.0, torque, font)

		# Engine numeric column (TRQ / TOT / Ng).
		_draw_engine_box(Rect2(268, 46, 198, 178), torque, tot_c, ng_pct, font)

		# Fuel & Endurance box.
		var burn_kg_min := 2.6 * (0.35 + 0.65 * col)
		var endur_min := fuel_kg / maxf(burn_kg_min, 0.4)
		var endur_h := int(endur_min / 60.0)
		var endur_m := int(endur_min) % 60
		_draw_fuel_box(Rect2(14, 276, 220, 110), fuel_pct, fuel_kg, endur_h, endur_m, font)

		# Hoist Cable & Tension box.
		_draw_hoist_box(Rect2(246, 276, 220, 110), cable, tension, hoist_on, font)

	func _draw_fli_arc(center: Vector2, radius: float, torque: float, font: Font) -> void:
		draw_circle(center, radius, Color(0.08, 0.11, 0.15))
		var a0 := deg_to_rad(140.0)
		var r := radius - 10.0
		draw_arc(center, r, a0, a0 + deg_to_rad(195.0), 22, Color(0.20, 0.82, 0.40), 9.0)
		draw_arc(
			center, r, a0 + deg_to_rad(195.0), a0 + deg_to_rad(238.0), 10,
			Color(0.96, 0.78, 0.15), 9.0
		)
		draw_arc(
			center, r, a0 + deg_to_rad(238.0), a0 + deg_to_rad(260.0), 8,
			Color(0.94, 0.18, 0.18), 9.0
		)
		var norm := clampf(torque / 108.0, 0.0, 1.05)
		var ang := a0 + deg_to_rad(260.0) * norm
		draw_line(center, center + Vector2(cos(ang), sin(ang)) * (radius - 16.0), Color.WHITE, 3.5)
		draw_string(
			font, center + Vector2(-36, -24), "FLI",
			HORIZONTAL_ALIGNMENT_CENTER, 72, 16, Color(0.70, 0.82, 0.94)
		)
		draw_string(
			font, center + Vector2(-46, 48), "%.1f" % (torque * 0.1),
			HORIZONTAL_ALIGNMENT_CENTER, 92, 22, Color.WHITE
		)

	func _draw_engine_box(
		rect: Rect2, torque: float, tot_c: float, ng_pct: float, font: Font
	) -> void:
		draw_rect(rect, Color(0.08, 0.11, 0.15))
		draw_rect(rect, Color(0.24, 0.30, 0.38), false, 1.5)
		var rows := [
			{"lbl": "TRQ", "val": "%d%%" % roundi(torque), "warn": torque > 92.0},
			{"lbl": "TOT", "val": "%d C" % roundi(tot_c), "warn": tot_c > 840.0},
			{"lbl": "Ng", "val": "%.1f%%" % ng_pct, "warn": ng_pct > 99.0},
		]
		for i in rows.size():
			var row: Dictionary = rows[i]
			var y := rect.position.y + 42.0 + float(i) * 52.0
			draw_string(
				font, Vector2(rect.position.x + 12, y), str(row["lbl"]),
				HORIZONTAL_ALIGNMENT_LEFT, 64, 17, Color(0.68, 0.80, 0.92)
			)
			var vcol := Color(0.96, 0.65, 0.18) if bool(row["warn"]) else Color(0.32, 0.94, 0.56)
			draw_string(
				font, Vector2(rect.position.x + 80, y), str(row["val"]),
				HORIZONTAL_ALIGNMENT_RIGHT, 104, 19, vcol
			)

	func _draw_fuel_box(
		rect: Rect2, fuel_pct: float, fuel_kg: float, eh: int, em: int, font: Font
	) -> void:
		draw_rect(rect, Color(0.08, 0.11, 0.15))
		draw_rect(rect, Color(0.24, 0.30, 0.38), false, 1.5)
		draw_string(
			font, rect.position + Vector2(12, 26),
			"FUEL %d%% (%d kg)" % [roundi(fuel_pct), roundi(fuel_kg)],
			HORIZONTAL_ALIGNMENT_LEFT, 200, 15, Color(0.86, 0.92, 0.98)
		)
		var bar_rect := Rect2(rect.position + Vector2(12, 38), Vector2(196, 18))
		draw_rect(bar_rect, Color(0.16, 0.20, 0.25))
		var fcol := Color(0.94, 0.24, 0.20) if fuel_pct < 20.0 else Color(0.26, 0.84, 0.46)
		draw_rect(
			Rect2(bar_rect.position, Vector2(bar_rect.size.x * clampf(fuel_pct / 100.0, 0.0, 1.0), 18)),
			fcol
		)
		draw_string(
			font, rect.position + Vector2(12, 84),
			"ENDUR %02dh:%02dm" % [eh, em],
			HORIZONTAL_ALIGNMENT_LEFT, 196, 16, Color(0.70, 0.86, 0.96)
		)

	func _draw_hoist_box(
		rect: Rect2, cable: float, tension: float, hoist_on: bool, font: Font
	) -> void:
		draw_rect(rect, Color(0.08, 0.11, 0.15))
		draw_rect(rect, Color(0.24, 0.30, 0.38), false, 1.5)
		var tns_kn := tension / 1000.0
		var status_txt := "HOIST ON" if hoist_on else "HOIST OFF"
		draw_string(
			font, rect.position + Vector2(12, 24), status_txt,
			HORIZONTAL_ALIGNMENT_LEFT, 180, 14,
			Color(0.32, 0.90, 0.98) if hoist_on else Color(0.55, 0.60, 0.65)
		)
		draw_string(
			font, rect.position + Vector2(12, 54), "CBL %.1f m" % cable,
			HORIZONTAL_ALIGNMENT_LEFT, 196, 17, Color.WHITE
		)
		var tcol := Color(0.96, 0.65, 0.18) if tns_kn > 7.5 else Color(0.76, 0.94, 0.80)
		draw_string(
			font, rect.position + Vector2(12, 84), "TNS %.2f kN" % tns_kn,
			HORIZONTAL_ALIGNMENT_LEFT, 196, 17, tcol
		)


class _GTN750Canvas:
	extends Control
	var telemetry: Dictionary = {}
	var landmarks: Array = []
	var active_target_pos: Vector3 = Vector3.ZERO
	var active_target_name: String = ""
	var has_active_target: bool = false
	var local_time_hours: float = 9.5

	func _draw() -> void:
		draw_rect(Rect2(Vector2.ZERO, size), Color(0.04, 0.06, 0.08))
		var font := ThemeDB.fallback_font
		var heli_pos := telemetry.get("position", Vector3.ZERO) as Vector3
		var hdg_deg := float(telemetry.get("heading_deg", 0.0))
		var hdg_rad := deg_to_rad(hdg_deg)

		# Header bar.
		draw_rect(Rect2(0, 0, size.x, 32), Color(0.08, 0.11, 0.15))
		draw_string(
			font, Vector2(12, 22), "GARMIN GTN 750Xi",
			HORIZONTAL_ALIGNMENT_LEFT, 220, 15, Color(0.84, 0.92, 1.0)
		)
		var hr := int(floor(local_time_hours)) % 24
		var mn := int(floor((local_time_hours - floor(local_time_hours)) * 60.0)) % 60
		draw_string(
			font, Vector2(360, 22), "%02d:%02d LT" % [hr, mn],
			HORIZONTAL_ALIGNMENT_RIGHT, 108, 15, Color(0.95, 0.86, 0.45)
		)

		var map_rect := Rect2(12, 38, size.x - 24, size.y - 84)
		draw_rect(map_rect, Color(0.05, 0.09, 0.08))
		var center := map_rect.get_center()
		var scale_px_per_m := 0.036

		# Range rings (1 km, 2 km, 3.5 km).
		for r_m in [1000.0, 2000.0, 3500.0]:
			draw_arc(
				center, r_m * scale_px_per_m, 0.0, TAU, 40,
				Color(0.18, 0.30, 0.28, 0.75), 1.2
			)

		# North pointer on rotating track-up map.
		var n_dir := Vector2(-sin(hdg_rad), -cos(hdg_rad))
		var n_pos := center + n_dir * 136.0
		draw_string(
			font, n_pos + Vector2(-8, 5), "N",
			HORIZONTAL_ALIGNMENT_CENTER, 16, 13, Color(0.95, 0.32, 0.28)
		)

		# Landmarks rotated into track-up view.
		var nearest_pos := Vector3.ZERO
		var nearest_name := ""
		var nearest_dist := 1e9
		for lm in landmarks:
			if not (lm is Dictionary):
				continue
			var pos_v: Variant = lm.get("pos", lm.get("local", Vector3.ZERO))
			if not (pos_v is Vector3):
				continue
			var lpos := pos_v as Vector3
			var lname := str(lm.get("name", "WPT"))
			var lkind := str(lm.get("kind", "peak"))
			var delta_xz := Vector2(lpos.x - heli_pos.x, lpos.z - heli_pos.z)
			var dist_m := delta_xz.length()
			if dist_m < nearest_dist and dist_m > 30.0:
				nearest_dist = dist_m
				nearest_pos = lpos
				nearest_name = lname
			var pt := _world_to_map(center, delta_xz, hdg_rad, scale_px_per_m)
			if map_rect.has_point(pt):
				var lcol := Color(0.30, 0.90, 0.98) if lkind == "heliport" else Color(0.96, 0.78, 0.35)
				draw_circle(pt, 4.5, lcol)
				draw_string(font, pt + Vector2(6, 4), lname.left(14), HORIZONTAL_ALIGNMENT_LEFT, 120, 11, lcol)

		# Active target bearing line.
		var trg_pos := active_target_pos if has_active_target else nearest_pos
		var trg_name := active_target_name if has_active_target else nearest_name
		var has_trg := has_active_target or nearest_dist < 1e8
		var trg_dist_m := 0.0
		var trg_brg_deg := 0.0
		if has_trg:
			var d_xz := Vector2(trg_pos.x - heli_pos.x, trg_pos.z - heli_pos.z)
			trg_dist_m = d_xz.length()
			trg_brg_deg = fposmod(rad_to_deg(atan2(d_xz.x, -d_xz.y)), 360.0)
			var t_pt := _world_to_map(center, d_xz, hdg_rad, scale_px_per_m)
			draw_line(center, t_pt, Color(0.96, 0.32, 0.88, 0.85), 2.0)
			if map_rect.has_point(t_pt):
				draw_circle(t_pt, 6.0, Color(0.98, 0.36, 0.92))

		# Ownship icon at map center.
		draw_line(center + Vector2(0, -10), center + Vector2(0, 10), Color.WHITE, 2.5)
		draw_line(center + Vector2(-8, 2), center + Vector2(8, 2), Color.WHITE, 2.5)
		draw_rect(map_rect, Color(0.24, 0.30, 0.38), false, 1.5)

		# Bottom active target strip.
		draw_rect(Rect2(12, size.y - 40, size.x - 24, 32), Color(0.08, 0.11, 0.15))
		var trg_txt := "HDG %03d°  MAP TRK-UP" % roundi(hdg_deg)
		if has_trg:
			trg_txt = "TRG %s  %.1f km  BRG %03d°" % [
				trg_name.left(14), trg_dist_m / 1000.0, roundi(trg_brg_deg)
			]
		draw_string(
			font, Vector2(20, size.y - 18), trg_txt,
			HORIZONTAL_ALIGNMENT_LEFT, size.x - 40, 14, Color(0.92, 0.62, 0.98)
		)

	func _world_to_map(
		center: Vector2, delta_xz: Vector2, hdg_rad: float, scale_px: float
	) -> Vector2:
		var c := cos(hdg_rad)
		var s := sin(hdg_rad)
		var mapped := Vector2(delta_xz.x * c + delta_xz.y * s, -delta_xz.x * s + delta_xz.y * c)
		return center + mapped * scale_px
