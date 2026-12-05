class_name CockpitInstruments
extends Node3D
## 3D H125 T-pedestal glass avionics (G500H TXi, VEMD, GTN 750Xi),
## SwitchPanel3D physical toggles, and convex Belly Cargo Mirror.

signal switch_toggled(switch_id: String, new_state: bool)
signal map_pin_requested(world_pos: Vector3, label: String)

const GTN_SCREEN_QUAD_SIZE := Vector2(0.195, 0.170)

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
var _rail_polylines: Array = []
var _river_polylines: Array = []
var _piste_polylines: Array = []
var _world_features_discovered: bool = false
var _active_target_pos: Vector3 = Vector3.ZERO
var _active_target_name: String = ""
var _has_active_target: bool = false
var _local_time_hours: float = 9.5
var _jettison_flash_timer: float = 0.0
var _gtn_dragging: bool = false
var _gtn_drag_moved: bool = false


func _ready() -> void:
	_build_pedestal_and_screens()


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
	if _landmarks.is_empty() or not _world_features_discovered:
		_try_auto_discover_landmarks()
	if _g500_canvas != null:
		_g500_canvas.telemetry = telemetry
		_g500_canvas.queue_redraw()
	if _vemd_canvas != null:
		_vemd_canvas.telemetry = telemetry
		_vemd_canvas.queue_redraw()
	if _gtn_canvas != null:
		_gtn_canvas.telemetry = telemetry
		var valid_heli := _heli != null and is_instance_valid(_heli)
		_gtn_canvas.heli_velocity = _heli.linear_velocity if valid_heli else Vector3.ZERO
		_gtn_canvas.landmarks = _landmarks
		_gtn_canvas.rail_polylines = _rail_polylines
		_gtn_canvas.river_polylines = _river_polylines
		_gtn_canvas.piste_polylines = _piste_polylines
		_gtn_canvas.winter_active = _is_winter_active()
		_gtn_canvas.active_target_pos = _active_target_pos
		_gtn_canvas.active_target_name = _active_target_name
		_gtn_canvas.has_active_target = _has_active_target
		_gtn_canvas.local_time_hours = _local_time_hours
		_gtn_canvas._redraw_all()
	_sync_switches_from_heli()


func set_landmarks(landmarks_list: Array) -> void:
	_landmarks = landmarks_list.duplicate()
	_world_features_discovered = false
	if _gtn_canvas != null:
		_gtn_canvas.landmarks = _landmarks
		_gtn_canvas._redraw_all()


func set_active_target(target_pos: Vector3, target_name: String = "") -> void:
	_active_target_pos = target_pos
	_active_target_name = target_name
	_has_active_target = true


func clear_active_target() -> void:
	_has_active_target = false
	_active_target_name = ""


func set_local_time_hours(hours: float) -> void:
	_local_time_hours = fposmod(hours, 24.0)


func get_gtn_canvas() -> AlpineMovingMapControl:
	return _gtn_canvas


func gtn_zoom_in() -> bool:
	return _gtn_canvas != null and _gtn_canvas.zoom_in()


func gtn_zoom_out() -> bool:
	return _gtn_canvas != null and _gtn_canvas.zoom_out()


func gtn_cycle_range() -> float:
	return _gtn_canvas.cycle_range() if _gtn_canvas != null else 0.0


func gtn_toggle_orientation() -> bool:
	return _gtn_canvas != null and _gtn_canvas.toggle_orientation()


func gtn_recenter() -> void:
	if _gtn_canvas != null:
		_gtn_canvas.recenter_pan()


func _is_gtn_input_allowed() -> bool:
	if get_tree() != null and get_tree().paused:
		return false
	if _heli != null and is_instance_valid(_heli) and bool(_heli.get("pad_parked")):
		return false
	return true


func _is_alt_or_interact_held() -> bool:
	var has_act := InputMap.has_action("cockpit_interact")
	return Input.is_key_pressed(KEY_ALT) or (has_act and Input.is_action_pressed("cockpit_interact"))


func _unhandled_input(event: InputEvent) -> void:
	var vp := get_viewport()
	if _handle_gtn_mouse_input(event, vp):
		return
	if _is_gtn_input_allowed():
		_handle_gtn_key_or_joy_input(event, vp)


func _handle_gtn_mouse_input(event: InputEvent, vp: Viewport) -> bool:
	if event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		var alt_held := mb.alt_pressed or _is_alt_or_interact_held()
		if mb.button_index == MOUSE_BUTTON_LEFT:
			if mb.pressed and alt_held:
				var cam := vp.get_camera_3d() if vp != null else null
				if cam != null:
					var gtn_hit := _raycast_gtn_hit(cam, mb.position)
					if not gtn_hit.is_empty():
						_gtn_dragging = true
						_gtn_drag_moved = false
						handle_gtn_hit_world_pos(gtn_hit["position"] as Vector3)
						if vp != null:
							vp.set_input_as_handled()
						return true
					if not try_raycast_toggle(cam, mb.position).is_empty():
						if vp != null:
							vp.set_input_as_handled()
						return true
			elif not mb.pressed and _gtn_dragging:
				_gtn_dragging = false
				_gtn_drag_moved = false
				return true
		elif (
			(mb.button_index == MOUSE_BUTTON_WHEEL_UP or mb.button_index == MOUSE_BUTTON_WHEEL_DOWN)
			and mb.pressed and alt_held
		):
			var cam := vp.get_camera_3d() if vp != null else null
			if cam != null and (not _raycast_gtn_hit(cam, mb.position).is_empty() or _gtn_dragging):
				if mb.button_index == MOUSE_BUTTON_WHEEL_UP:
					gtn_zoom_in()
				else:
					gtn_zoom_out()
				if vp != null:
					vp.set_input_as_handled()
				return true
	elif event is InputEventMouseMotion and _gtn_dragging:
		var mm := event as InputEventMouseMotion
		if Input.is_mouse_button_pressed(MOUSE_BUTTON_LEFT) and _is_alt_or_interact_held():
			if mm.relative.length() > 0.5 and _gtn_canvas != null:
				_gtn_drag_moved = true
				_gtn_canvas.pan_by_screen_delta(-mm.relative * 1.5)
				if vp != null:
					vp.set_input_as_handled()
			return true
		_gtn_dragging = false
		_gtn_drag_moved = false
	return false


func _handle_gtn_key_or_joy_input(event: InputEvent, vp: Viewport) -> void:
	var has_cycle := InputMap.has_action("gtn_range_cycle")
	if has_cycle and event.is_action_pressed("gtn_range_cycle") and not event.is_echo():
		gtn_cycle_range()
		if vp != null:
			vp.set_input_as_handled()
		return
	if not (event is InputEventKey and event.pressed and not event.is_echo()):
		return
	var ke := event as InputEventKey
	var handled := false
	match ke.keycode:
		KEY_BRACKETLEFT, KEY_MINUS:
			gtn_zoom_out()
			handled = true
		KEY_BRACKETRIGHT, KEY_EQUAL:
			gtn_zoom_in()
			handled = true
		KEY_N:
			gtn_toggle_orientation()
			handled = true
		KEY_HOME:
			gtn_recenter()
			handled = true
		KEY_LEFT, KEY_RIGHT, KEY_UP, KEY_DOWN:
			if ke.alt_pressed and _gtn_canvas != null:
				var pdir := Vector2(
					float(int(ke.keycode == KEY_RIGHT) - int(ke.keycode == KEY_LEFT)),
					float(int(ke.keycode == KEY_DOWN) - int(ke.keycode == KEY_UP)),
				)
				_gtn_canvas.pan_by_screen_delta(pdir * 32.0)
				handled = true
	if handled and vp != null:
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
	if col_obj != null and col_obj.has_meta("gtn_screen") and hit.has("position"):
		_gtn_dragging = true
		_gtn_drag_moved = false
		return handle_gtn_hit_world_pos(hit["position"] as Vector3)
	return ""


func try_raycast_gtn(camera: Camera3D, screen_pos: Vector2) -> String:
	var hit := _raycast_gtn_hit(camera, screen_pos)
	if hit.is_empty():
		return ""
	return handle_gtn_hit_world_pos(hit["position"] as Vector3)


func handle_gtn_hit_world_pos(world_pos: Vector3) -> String:
	if _gtn_mesh == null or _gtn_canvas == null:
		return ""
	var local_hit := _gtn_mesh.to_local(world_pos)
	var u := clampf((local_hit.x / GTN_SCREEN_QUAD_SIZE.x) + 0.5, 0.0, 1.0)
	var v := clampf(0.5 - (local_hit.y / GTN_SCREEN_QUAD_SIZE.y), 0.0, 1.0)
	var canvas_px := Vector2(u * _gtn_canvas.size.x, v * _gtn_canvas.size.y)
	return _gtn_canvas.handle_tap_at_local_pos(canvas_px)


func _raycast_gtn_hit(camera: Camera3D, screen_pos: Vector2) -> Dictionary:
	if camera == null or not is_inside_tree():
		return {}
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
			if col_obj != null and col_obj.has_meta("gtn_screen") and hit.has("position"):
				return hit
	return {}


func _on_gtn_map_pin_requested(world_pos: Vector3, label: String) -> void:
	set_active_target(world_pos, label)
	map_pin_requested.emit(world_pos, label)
	if _heli != null and is_instance_valid(_heli):
		var parent := _heli.get_parent()
		if parent != null and parent.has_method("_on_vhf_nav_pin_requested"):
			parent.call("_on_vhf_nav_pin_requested", world_pos, label)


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
	_gtn_canvas.interactive = false
	_gtn_canvas.header_title = "GARMIN GTN 750Xi"
	_gtn_canvas.size = Vector2(480, 420)
	_gtn_canvas.map_pin_requested.connect(_on_gtn_map_pin_requested)
	_gtn_vp.add_child(_gtn_canvas)
	_gtn_mesh = _make_screen_quad(
		_pedestal_root, "GTN750Screen", GTN_SCREEN_QUAD_SIZE,
		Vector3(-0.048, -0.125, 0.002), _gtn_vp
	)
	var gtn_area := Area3D.new()
	gtn_area.name = "GTN750TouchArea"
	gtn_area.collision_layer = 1 << 7
	gtn_area.collision_mask = 0
	gtn_area.monitoring = false
	gtn_area.monitorable = false
	gtn_area.set_meta("gtn_screen", true)
	var gtn_shape := CollisionShape3D.new()
	var gtn_box := BoxShape3D.new()
	gtn_box.size = Vector3(GTN_SCREEN_QUAD_SIZE.x, GTN_SCREEN_QUAD_SIZE.y, 0.016)
	gtn_shape.shape = gtn_box
	gtn_area.add_child(gtn_shape)
	_gtn_mesh.add_child(gtn_area)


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
		var sd: Dictionary = SWITCH_SPECS[idx]
		var sid := str(sd["id"])
		var pivot := Node3D.new()
		pivot.name = "Switch_%s" % sid
		pivot.position = Vector3(-0.044 + float(idx % 3) * 0.044, 0.032 - float(idx / 3) * 0.064, 0.002)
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
		lmat.emission = sd["col"] as Color
		lmat.emission_energy_multiplier = 0.0
		led.material_override = lmat
		pivot.add_child(led)
		var lbl := Label3D.new()
		lbl.name = "Legend"
		lbl.text = str(sd["label"])
		lbl.position = Vector3(0.0, -0.020, 0.002)
		lbl.pixel_size = 0.00045
		lbl.font_size = 20
		lbl.modulate = Color(0.88, 0.91, 0.95)
		pivot.add_child(lbl)
		if bool(sd["guarded"]):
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
			"pivot": pivot, "lever": lever_pivot, "led_mat": lmat,
			"color": sd["col"], "active": false, "target_angle": deg_to_rad(-24.0),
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
	var sw := parent.get_node_or_null("StylizedZermattWorld")
	if sw != null:
		_world_features_discovered = true
		if _landmarks.is_empty() and sw.has_method("get_landmarks"):
			_landmarks = sw.get_landmarks()
		_discover_stylized_polylines(sw)
		return
	var pg := parent.get_node_or_null("ProvingGround")
	if pg != null:
		_world_features_discovered = true
		if _landmarks.is_empty() and pg.has_method("get_landmarks"):
			_landmarks = pg.get_landmarks()
		_rail_polylines.clear()
		_piste_polylines.clear()
		var pg_river: Array = []
		for z_step in range(-1200, 1201, 100):
			var zf := float(z_step)
			pg_river.append(Vector3(sin(zf * 0.012) * 28.0, 1620.0, zf))
		_river_polylines = [pg_river]


func _discover_stylized_polylines(sw: Node) -> void:
	_river_polylines = [AlpineMovingMapControl.DEFAULT_MATTERTAL_RIVER]
	_rail_polylines.clear()
	_piste_polylines.clear()
	var man_v: Variant = sw.get("manifest")
	if man_v == null or not (man_v is Object):
		return
	var man := man_v as Object
	var transit_v: Variant = man.get("transit")
	if transit_v is Dictionary:
		var rails: Variant = (transit_v as Dictionary).get("rail_routes", [])
		if rails is Array:
			_rail_polylines = (rails as Array).duplicate()
	var pistes_v: Variant = man.get("pistes")
	if pistes_v is Dictionary:
		var mp: Variant = (pistes_v as Dictionary).get("map_polylines", [])
		if mp is Array:
			_piste_polylines = (mp as Array).duplicate()
	elif man.get("base_dir") is String:
		var mpath := "%s/manifest.json" % String(man.get("base_dir"))
		if FileAccess.file_exists(mpath):
			var txt := FileAccess.get_file_as_string(mpath)
			var parsed: Variant = JSON.parse_string(txt)
			if parsed is Dictionary and (parsed as Dictionary).get("pistes") is Dictionary:
				var mp2: Variant = (parsed["pistes"] as Dictionary).get("map_polylines", [])
				if mp2 is Array:
					_piste_polylines = (mp2 as Array).duplicate()


func _is_winter_active() -> bool:
	if _heli == null or not is_instance_valid(_heli) or _heli.get_parent() == null:
		return false
	var parent := _heli.get_parent()
	var sc := parent.get_node_or_null("SeasonController")
	var wv: Variant = sc.get("winter_amount") if sc != null else null
	if wv != null and float(wv) > 0.05:
		return true
	var sw := parent.get_node_or_null("StylizedZermattWorld")
	var sw_w: Variant = sw.get("_winter_amount") if sw != null else null
	return sw_w != null and float(sw_w) > 0.05


class _G500HCanvas:
	extends Control
	const BG := Color(0.08, 0.10, 0.14)
	const BD := Color(0.24, 0.30, 0.38)
	const TX := Color(0.84, 0.90, 0.96)
	var telemetry: Dictionary = {}

	func _ds(pos: Vector2, txt: String, al: int, w: float, sz: int, col: Color) -> void:
		draw_string(ThemeDB.fallback_font, pos, txt, al as HorizontalAlignment, w, sz, col)

	func _draw() -> void:
		draw_rect(Rect2(Vector2.ZERO, size), Color(0.04, 0.06, 0.09))
		var agl := float(telemetry.get("agl_m", 0.0))
		var sas := bool(telemetry.get("sas_enabled", true))
		_draw_attitude_sphere(
			Rect2(86, 36, 336, 268), float(telemetry.get("pitch_rad", 0.0)),
			float(telemetry.get("roll_rad", 0.0)), float(telemetry.get("sideslip_mps", 0.0))
		)
		_draw_ias_tape(Rect2(6, 36, 76, 268), float(telemetry.get("airspeed_kmh", 0.0)))
		_draw_alt_vsi_tape(
			Rect2(426, 36, 80, 268), float(telemetry.get("asl_m", 0.0)),
			agl, float(telemetry.get("vario_mps", 0.0))
		)
		_draw_heading_tape(Rect2(86, 312, 336, 78), float(telemetry.get("heading_deg", 0.0)))
		draw_rect(Rect2(0, 0, size.x, 32), Color(0.08, 0.11, 0.15))
		_ds(Vector2(12, 22), "GARMIN G500H TXi", 0, 220, 15, Color(0.84, 0.92, 1.0))
		var sc := Color(0.24, 0.92, 0.45) if sas else Color(0.96, 0.68, 0.18)
		_ds(Vector2(260, 22), "SAS" if sas else "PRO", 0, 60, 15, sc)
		if bool(telemetry.get("nvg_enabled", false)):
			_ds(Vector2(330, 22), "NVG", 0, 60, 15, Color(0.30, 1.0, 0.42))
		var rc := Color(0.96, 0.24, 0.20) if agl < 4.0 else (
			Color(0.98, 0.74, 0.18) if agl < 15.0 else Color(0.32, 0.94, 0.56))
		_ds(Vector2(390, 22), "RAD %dm" % roundi(agl), 2, 112, 15, rc)

	func _draw_attitude_sphere(rect: Rect2, pitch_r: float, roll_r: float, slip: float) -> void:
		var c := rect.get_center()
		draw_rect(rect, Color(0.14, 0.40, 0.72))
		var up := Vector2(sin(-roll_r), -cos(-roll_r))
		var rt := Vector2(cos(-roll_r), sin(-roll_r))
		var hc := c + up * (-clampf(rad_to_deg(pitch_r) * 4.2, -110.0, 110.0))
		var gp := PackedVector2Array([
			hc - rt * 260, hc + rt * 260, hc + rt * 260 - up * 260, hc - rt * 260 - up * 260,
		])
		draw_colored_polygon(gp, Color(0.42, 0.28, 0.16))
		draw_line(hc - rt * 160.0, hc + rt * 160.0, Color.WHITE, 2.5)
		for deg in [-20, -10, 10, 20]:
			var lc := hc + up * (float(deg) * 4.2)
			if rect.has_point(lc):
				draw_line(lc - rt * 34.0, lc + rt * 34.0, Color.WHITE, 1.8)
				_ds(lc + rt * 40.0 + Vector2(0, 5), "%d" % absf(deg), 0, 28, 12, Color.WHITE)
		var sc := Color(0.98, 0.85, 0.15)
		draw_line(c + Vector2(-36, 0), c + Vector2(-12, 0), sc, 3.5)
		draw_line(c + Vector2(12, 0), c + Vector2(36, 0), sc, 3.5)
		draw_line(c + Vector2(-12, 0), c, sc, 3.5)
		draw_line(c + Vector2(12, 0), c, sc, 3.5)
		var by := rect.end.y - 16.0
		draw_rect(Rect2(c.x - 42.0, by - 7.0, 84.0, 14.0), Color(0.10, 0.12, 0.16))
		draw_line(Vector2(c.x - 10, by - 7), Vector2(c.x - 10, by + 7), Color.WHITE, 1.5)
		draw_line(Vector2(c.x + 10, by - 7), Vector2(c.x + 10, by + 7), Color.WHITE, 1.5)
		var bx := clampf(c.x + slip * 3.5, c.x - 34.0, c.x + 34.0)
		draw_circle(Vector2(bx, by), 5.5, Color(0.95, 0.97, 1.0))
		draw_rect(rect, BD, false, 2.0)

	func _draw_ias_tape(rect: Rect2, ias: float) -> void:
		draw_rect(rect, BG)
		draw_rect(rect, BD, false, 1.5)
		var cy := rect.get_center().y
		var base_step := floori(ias / 20.0) * 20
		for k in range(-4, 5):
			var spd := base_step + k * 20
			if spd < 0:
				continue
			var ty := cy - (float(spd) - ias) * 2.1
			if ty >= rect.position.y + 8.0 and ty <= rect.end.y - 8.0:
				var p1 := Vector2(rect.end.x - 10, ty)
				draw_line(p1, Vector2(rect.end.x, ty), Color.WHITE, 1.5)
				_ds(Vector2(rect.position.x + 6, ty + 5), "%d" % spd, 0, 48, 13, TX)
		var box := Rect2(rect.position.x + 2, cy - 16, rect.size.x - 4, 32)
		draw_rect(box, Color(0.04, 0.06, 0.08))
		draw_rect(box, Color(0.28, 0.85, 0.96), false, 2.0)
		var rw := rect.size.x - 8.0
		_ds(Vector2(rect.position.x + 4, cy + 5), "%d" % roundi(ias), 1, rw, 17, Color.WHITE)
		var uc := Color(0.55, 0.82, 0.95)
		_ds(Vector2(rect.position.x + 4, rect.end.y - 6), "km/h", 1, rw, 11, uc)

	func _draw_alt_vsi_tape(rect: Rect2, asl: float, agl: float, vario: float) -> void:
		draw_rect(rect, BG)
		draw_rect(rect, BD, false, 1.5)
		var cy := rect.get_center().y
		var base_alt := floori(asl / 100.0) * 100
		for k in range(-4, 5):
			var alt := base_alt + k * 100
			var ty := cy - (float(alt) - asl) * 0.48
			if ty >= rect.position.y + 8.0 and ty <= rect.end.y - 26.0:
				var p0 := Vector2(rect.position.x, ty)
				draw_line(p0, Vector2(rect.position.x + 8, ty), Color.WHITE, 1.5)
				_ds(Vector2(rect.position.x + 12, ty + 5), "%d" % alt, 0, 54, 12, TX)
		var abox := Rect2(rect.position.x + 2, cy - 16, rect.size.x - 14, 32)
		draw_rect(abox, Color(0.04, 0.06, 0.08))
		draw_rect(abox, Color(0.32, 0.94, 0.56), false, 2.0)
		var ap := Vector2(rect.position.x + 3, cy + 5)
		_ds(ap, "%d" % roundi(asl), 1, rect.size.x - 18, 15, Color.WHITE)
		var vx := rect.end.x - 6.0
		var vtop := Vector2(vx, rect.position.y + 18)
		draw_line(vtop, Vector2(vx, rect.end.y - 34), Color(0.2, 0.25, 0.3), 5)
		var vy := clampf(-vario / 10.0, -1.0, 1.0) * 85.0
		var vc := Color(0.96, 0.36, 0.28) if vario < -4.5 else Color(0.34, 0.92, 0.62)
		draw_line(Vector2(vx, cy), Vector2(vx, cy + vy), vc, 5.0)
		var vs := "V%+.1f A%d" % [vario, roundi(agl)]
		var vp := Vector2(rect.position.x + 2, rect.end.y - 6)
		_ds(vp, vs, 1, rect.size.x - 4, 11, Color(0.75, 0.88, 0.95))

	func _draw_heading_tape(rect: Rect2, hdg_deg: float) -> void:
		draw_rect(rect, BG)
		draw_rect(rect, BD, false, 1.5)
		var cx := rect.get_center().x
		var base_hdg := floori(hdg_deg / 15.0) * 15
		for k in range(-6, 7):
			var h := base_hdg + k * 15
			var tx := cx + wrapf(float(h) - hdg_deg, -180.0, 180.0) * 2.4
			if tx >= rect.position.x + 12.0 and tx <= rect.end.x - 12.0:
				var tp0 := Vector2(tx, rect.position.y + 24)
				draw_line(tp0, Vector2(tx, rect.position.y + 34), Color.WHITE, 1.5)
				var hm := posmod(h, 360)
				var txt: String = str({0: "N", 90: "E", 180: "S", 270: "W"}.get(hm, "%03d" % hm))
				_ds(Vector2(tx - 16, rect.position.y + 52), txt, 1, 32, 13, Color(0.86, 0.92, 0.98))
		var hbox := Rect2(cx - 32, rect.position.y + 3, 64, 24)
		draw_rect(hbox, Color(0.04, 0.06, 0.08))
		draw_rect(hbox, Color(0.95, 0.80, 0.22), false, 1.5)
		_ds(Vector2(cx - 30, rect.position.y + 21), "%03d°" % roundi(hdg_deg), 1, 60, 15, Color.WHITE)


class _VEMDCanvas:
	extends Control
	const BG := Color(0.08, 0.11, 0.15)
	const BD := Color(0.24, 0.30, 0.38)
	var telemetry: Dictionary = {}

	func _ds(pos: Vector2, txt: String, al: int, w: float, sz: int, col: Color) -> void:
		draw_string(ThemeDB.fallback_font, pos, txt, al as HorizontalAlignment, w, sz, col)

	func _draw() -> void:
		draw_rect(Rect2(Vector2.ZERO, size), Color(0.04, 0.06, 0.09))
		var trq := float(telemetry.get("torque_pct", 0.0))
		var col := float(telemetry.get("collective", 0.0))
		var fpct := float(telemetry.get("fuel_pct", 65.0))
		var fkg := float(telemetry.get("fuel_kg", 276.0))
		draw_rect(Rect2(0, 0, size.x, 32), BG)
		_ds(Vector2(12, 22), "AIRBUS VEMD / FLI", 0, 260, 15, Color(0.84, 0.92, 1.0))
		if bool(telemetry.get("vrs_active", false)):
			_ds(Vector2(330, 22), "VRS WARN", 2, 140, 15, Color(0.98, 0.22, 0.18))
		_draw_fli_arc(Vector2(142, 165), 96.0, trq)
		_draw_engine_box(Rect2(268, 46, 198, 178), trq, 415.0 + trq * 4.45, 68.0 + col * 31.5)
		var em := fkg / maxf(2.6 * (0.35 + 0.65 * col), 0.4)
		_draw_fuel_box(Rect2(14, 276, 220, 110), fpct, fkg, int(em / 60.0), int(em) % 60)
		_draw_hoist_box(
			Rect2(246, 276, 220, 110), float(telemetry.get("cable_length_m", 0.0)),
			float(telemetry.get("cable_tension_n", 0.0)), bool(telemetry.get("hoist_enabled", true))
		)

	func _draw_fli_arc(c: Vector2, rad: float, trq: float) -> void:
		draw_circle(c, rad, BG)
		var a0 := deg_to_rad(140.0)
		var r := rad - 10.0
		draw_arc(c, r, a0, a0 + deg_to_rad(195.0), 22, Color(0.20, 0.82, 0.40), 9.0)
		draw_arc(c, r, a0 + deg_to_rad(195.0), a0 + deg_to_rad(238.0), 10, Color(0.96, 0.78, 0.15), 9)
		draw_arc(c, r, a0 + deg_to_rad(238.0), a0 + deg_to_rad(260.0), 8, Color(0.94, 0.18, 0.18), 9)
		var ang := a0 + deg_to_rad(260.0) * clampf(trq / 108.0, 0.0, 1.05)
		draw_line(c, c + Vector2(cos(ang), sin(ang)) * (rad - 16.0), Color.WHITE, 3.5)
		_ds(c + Vector2(-36, -24), "FLI", 1, 72, 16, Color(0.70, 0.82, 0.94))
		_ds(c + Vector2(-46, 48), "%.1f" % (trq * 0.1), 1, 92, 22, Color.WHITE)

	func _draw_engine_box(rect: Rect2, trq: float, tot_c: float, ng_pct: float) -> void:
		draw_rect(rect, BG)
		draw_rect(rect, BD, false, 1.5)
		var rows := [
			["TRQ", "%d%%" % roundi(trq), trq > 92.0],
			["TOT", "%d C" % roundi(tot_c), tot_c > 840.0],
			["Ng", "%.1f%%" % ng_pct, ng_pct > 99.0],
		]
		for i in rows.size():
			var y := rect.position.y + 42.0 + float(i) * 52.0
			_ds(Vector2(rect.position.x + 12, y), rows[i][0], 0, 64, 17, Color(0.68, 0.80, 0.92))
			var vc := Color(0.96, 0.65, 0.18) if rows[i][2] else Color(0.32, 0.94, 0.56)
			_ds(Vector2(rect.position.x + 80, y), rows[i][1], 2, 104, 19, vc)

	func _draw_fuel_box(rect: Rect2, fpct: float, fkg: float, eh: int, em: int) -> void:
		draw_rect(rect, BG)
		draw_rect(rect, BD, false, 1.5)
		var ft := "FUEL %d%% (%d kg)" % [roundi(fpct), roundi(fkg)]
		_ds(rect.position + Vector2(12, 26), ft, 0, 200, 15, Color(0.86, 0.92, 0.98))
		var bar := Rect2(rect.position + Vector2(12, 38), Vector2(196, 18))
		draw_rect(bar, Color(0.16, 0.20, 0.25))
		var fc := Color(0.94, 0.24, 0.20) if fpct < 20.0 else Color(0.26, 0.84, 0.46)
		draw_rect(Rect2(bar.position, Vector2(bar.size.x * clampf(fpct / 100.0, 0.0, 1.0), 18)), fc)
		var et := "ENDUR %02dh:%02dm" % [eh, em]
		_ds(rect.position + Vector2(12, 84), et, 0, 196, 16, Color(0.70, 0.86, 0.96))

	func _draw_hoist_box(rect: Rect2, cbl: float, tns: float, hoist_on: bool) -> void:
		draw_rect(rect, BG)
		draw_rect(rect, BD, false, 1.5)
		var tns_kn := tns / 1000.0
		var st_col := Color(0.32, 0.90, 0.98) if hoist_on else Color(0.55, 0.60, 0.65)
		_ds(rect.position + Vector2(12, 24), "HOIST ON" if hoist_on else "HOIST OFF", 0, 180, 14, st_col)
		_ds(rect.position + Vector2(12, 54), "CBL %.1f m" % cbl, 0, 196, 17, Color.WHITE)
		var tc := Color(0.96, 0.65, 0.18) if tns_kn > 7.5 else Color(0.76, 0.94, 0.80)
		_ds(rect.position + Vector2(12, 84), "TNS %.2f kN" % tns_kn, 0, 196, 17, tc)


class _GTN750Canvas:
	extends AlpineMovingMapControl
