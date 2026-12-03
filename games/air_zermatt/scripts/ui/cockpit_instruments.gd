class_name CockpitInstruments
extends Node3D
## 3D diegetic glare-shield instruments & convex Belly Cargo Mirror (SPEC §4 & §8).

var _viewport: SubViewport
var _canvas: _InstrumentsCanvas
var _screen_mesh: MeshInstance3D
var _mirror_viewport: SubViewport
var _mirror_cam: Camera3D
var _mirror_mesh: MeshInstance3D
var _telemetry: Dictionary = {}


func setup_on_helicopter(heli: HeliBody) -> void:
	var inst_socket := heli.get_node_or_null("CockpitInstrumentsSocket") as Node3D
	if inst_socket != null and get_parent() != inst_socket:
		if get_parent() != null:
			get_parent().remove_child(self)
		inst_socket.add_child(self)
	_build_instrument_panel()
	_build_belly_mirror(heli)


func update_telemetry(telemetry: Dictionary) -> void:
	_telemetry = telemetry
	if _canvas != null:
		_canvas.telemetry = telemetry
		_canvas.queue_redraw()


func _process(_delta: float) -> void:
	if _mirror_cam != null and get_parent() != null:
		var heli := get_parent().get_parent() as Node3D
		if heli != null:
			var belly := heli.get_node_or_null("BellyHookSocket") as Node3D
			var origin := belly.global_position if belly != null else heli.global_position
			_mirror_cam.global_position = origin + Vector3(0.0, -0.15, 0.0)
			var down_target := _mirror_cam.global_position + Vector3(0.0, -10.0, -0.3)
			var up_hint := -heli.global_basis.z
			if up_hint.length_squared() < 0.01:
				up_hint = Vector3.FORWARD
			_mirror_cam.look_at(down_target, up_hint)


func _build_instrument_panel() -> void:
	if _screen_mesh != null:
		return
	_viewport = SubViewport.new()
	_viewport.name = "InstrumentsViewport"
	_viewport.size = Vector2i(768, 288)
	_viewport.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	_viewport.transparent_bg = false
	add_child(_viewport)

	_canvas = _InstrumentsCanvas.new()
	_canvas.size = Vector2(768, 288)
	_viewport.add_child(_canvas)

	_screen_mesh = MeshInstance3D.new()
	_screen_mesh.name = "GlareShieldScreen"
	var quad := QuadMesh.new()
	quad.size = Vector2(0.54, 0.21)
	_screen_mesh.mesh = quad
	_screen_mesh.rotation = Vector3(deg_to_rad(-25.0), 0.0, 0.0)

	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.albedo_texture = _viewport.get_texture()
	_screen_mesh.material_override = mat
	add_child(_screen_mesh)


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
	_mirror_cam.fov = 72.0
	_mirror_cam.far = 4000.0
	_mirror_viewport.add_child(_mirror_cam)

	var frame := MeshInstance3D.new()
	frame.name = "BellyMirrorFrame"
	var frame_box := BoxMesh.new()
	frame_box.size = Vector3(0.22, 0.15, 0.025)
	frame.mesh = frame_box
	var frame_mat := StandardMaterial3D.new()
	frame_mat.albedo_color = Color(0.12, 0.14, 0.17, 1.0)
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


class _InstrumentsCanvas:
	extends Control
	var telemetry: Dictionary = {}

	func _draw() -> void:
		draw_rect(Rect2(Vector2.ZERO, size), Color(0.06, 0.08, 0.11, 1.0))
		draw_rect(Rect2(Vector2(4, 4), size - Vector2(8, 8)), Color(0.16, 0.21, 0.27, 1.0), false, 2.0)

		var font := ThemeDB.fallback_font
		var ias := float(telemetry.get("airspeed_kmh", 0.0))
		var asl := float(telemetry.get("asl_m", 0.0))
		var agl := float(telemetry.get("agl_m", 0.0))
		var vario := float(telemetry.get("vario_mps", 0.0))
		var torque := float(telemetry.get("torque_pct", 0.0))
		var fuel := float(telemetry.get("fuel_pct", 0.0))
		var sas := bool(telemetry.get("sas_enabled", true))
		var vrs := bool(telemetry.get("vrs_active", false))
		var cable := float(telemetry.get("cable_length_m", 0.0))
		var tension := float(telemetry.get("cable_tension_n", 0.0))

		# 1. Airspeed Dial (left).
		_draw_dial(
			Vector2(105, 130),
			74.0,
			clampf(ias / 280.0, 0.0, 1.0),
			"IAS",
			"%d km/h" % roundi(ias),
			Color(0.28, 0.85, 0.95),
			font
		)
		# 2. First-Limit Torque Arc (center-left).
		_draw_torque_arc(Vector2(290, 132), 76.0, torque, font)
		# 3. Altimeter & Variometer (center-right).
		_draw_alt_vario(Vector2(485, 130), asl, agl, vario, font)
		# 4. Fuel, SAS, VRS & Cable column (far right).
		_draw_status_column(Vector2(600, 34), fuel, sas, vrs, cable, tension, font)

	func _draw_dial(
		center: Vector2,
		radius: float,
		norm: float,
		label: String,
		val_text: String,
		col: Color,
		font: Font
	) -> void:
		draw_circle(center, radius, Color(0.09, 0.12, 0.16, 1.0))
		draw_arc(center, radius, 0.0, TAU, 36, Color(0.32, 0.40, 0.50, 1.0), 2.5)
		var start_a := deg_to_rad(135.0)
		var end_a := start_a + deg_to_rad(270.0) * norm
		draw_arc(center, radius - 8.0, start_a, end_a, 24, col, 6.0)
		var needle := center + Vector2(cos(end_a), sin(end_a)) * (radius - 14.0)
		draw_line(center, needle, Color(0.98, 0.98, 0.99), 3.0)
		var lbl_col := Color(0.7, 0.8, 0.9)
		draw_string(font, center + Vector2(-22, -26), label, HORIZONTAL_ALIGNMENT_CENTER, 44, 15, lbl_col)
		draw_string(
			font, center + Vector2(-50, 42), val_text, HORIZONTAL_ALIGNMENT_CENTER, 100, 16, Color.WHITE
		)

	func _draw_torque_arc(center: Vector2, radius: float, torque: float, font: Font) -> void:
		draw_circle(center, radius, Color(0.09, 0.12, 0.16, 1.0))
		var a0 := deg_to_rad(135.0)
		var r_arc := radius - 8.0
		draw_arc(center, r_arc, a0, a0 + deg_to_rad(216.0), 20, Color(0.20, 0.78, 0.38), 7.0)
		draw_arc(
			center, r_arc, a0 + deg_to_rad(216.0), a0 + deg_to_rad(256.0), 8,
			Color(0.96, 0.78, 0.15), 7.0
		)
		draw_arc(
			center, r_arc, a0 + deg_to_rad(256.0), a0 + deg_to_rad(270.0), 6,
			Color(0.92, 0.18, 0.18), 7.0
		)
		var norm := clampf(torque / 100.0, 0.0, 1.15)
		var ang := a0 + deg_to_rad(270.0) * clampf(norm, 0.0, 1.05)
		var tip := center + Vector2(cos(ang), sin(ang)) * (radius - 14.0)
		draw_line(center, tip, Color.WHITE, 3.0)
		var warn_col := Color(0.95, 0.15, 0.15) if torque > 92.0 else Color(0.22, 0.25, 0.28)
		draw_circle(center + Vector2(46, -54), 9.0, warn_col)
		var lbl_col := Color(0.7, 0.8, 0.9)
		draw_string(font, center + Vector2(-28, -26), "TRQ", HORIZONTAL_ALIGNMENT_CENTER, 56, 15, lbl_col)
		var trq_txt := "%d%%" % roundi(torque)
		draw_string(
			font, center + Vector2(-45, 42), trq_txt, HORIZONTAL_ALIGNMENT_CENTER, 90, 18, Color.WHITE
		)

	func _draw_alt_vario(
		center: Vector2, asl: float, agl: float, vario: float, font: Font
	) -> void:
		var box := Rect2(center - Vector2(82, 74), Vector2(164, 148))
		draw_rect(box, Color(0.09, 0.12, 0.16, 1.0))
		draw_rect(box, Color(0.32, 0.40, 0.50, 1.0), false, 2.0)
		var asl_txt := "ASL %dm" % roundi(asl)
		var rad_txt := "RAD %dm" % roundi(agl)
		var vsi_txt := "VSI %+.1fm/s" % vario
		draw_string(
			font, center + Vector2(-72, -46), asl_txt, HORIZONTAL_ALIGNMENT_LEFT, 144, 17,
			Color(0.94, 0.96, 1.0)
		)
		draw_string(
			font, center + Vector2(-72, -16), rad_txt, HORIZONTAL_ALIGNMENT_LEFT, 144, 17,
			Color(0.35, 0.92, 0.58)
		)
		var v_col := Color(0.95, 0.42, 0.35) if vario < -4.5 else Color(0.85, 0.90, 0.98)
		draw_string(font, center + Vector2(-72, 18), vsi_txt, HORIZONTAL_ALIGNMENT_LEFT, 144, 16, v_col)
		# Variometer vertical bar.
		var bar_x := center.x + 64.0
		var bar_col := Color(0.28, 0.34, 0.42)
		draw_line(Vector2(bar_x, center.y - 45.0), Vector2(bar_x, center.y + 55.0), bar_col, 6.0)
		var v_y := clampf(-vario / 10.0, -1.0, 1.0) * 45.0
		draw_line(Vector2(bar_x, center.y + 5.0), Vector2(bar_x, center.y + 5.0 + v_y), v_col, 6.0)

	func _draw_status_column(
		origin: Vector2,
		fuel: float,
		sas: bool,
		vrs: bool,
		cable: float,
		tension: float,
		font: Font
	) -> void:
		var fuel_txt := "FUEL %d%%" % roundi(fuel)
		draw_string(
			font, origin + Vector2(0, 16), fuel_txt, HORIZONTAL_ALIGNMENT_LEFT, 130, 15,
			Color(0.85, 0.9, 0.95)
		)
		draw_rect(Rect2(origin + Vector2(0, 24), Vector2(130, 14)), Color(0.18, 0.22, 0.27))
		var f_col := Color(0.92, 0.22, 0.20) if fuel < 20.0 else Color(0.26, 0.80, 0.45)
		var f_w := 130.0 * clampf(fuel / 100.0, 0.0, 1.0)
		draw_rect(Rect2(origin + Vector2(0, 24), Vector2(f_w, 14)), f_col)

		var sas_col := Color(0.22, 0.85, 0.42) if sas else Color(0.95, 0.65, 0.16)
		draw_rect(Rect2(origin + Vector2(0, 54), Vector2(130, 34)), sas_col)
		var sas_lbl := "SAS ON" if sas else "PRO MODE"
		draw_string(
			font, origin + Vector2(12, 77), sas_lbl, HORIZONTAL_ALIGNMENT_LEFT, 116, 16,
			Color(0.05, 0.06, 0.08)
		)

		var vrs_col := Color(0.92, 0.18, 0.16) if vrs else Color(0.14, 0.17, 0.22)
		draw_rect(Rect2(origin + Vector2(0, 100), Vector2(130, 30)), vrs_col)
		var vrs_txt_col := Color.WHITE if vrs else Color(0.4, 0.45, 0.5)
		draw_string(
			font, origin + Vector2(16, 121), "VRS WARN", HORIZONTAL_ALIGNMENT_LEFT, 110, 15, vrs_txt_col
		)

		var cable_txt := "WINCH --" if cable <= 0.05 else "CBL %.1fm" % cable
		var tns_kn := tension / 1000.0
		var tns_txt := "TNS %.1fkN" % tns_kn
		draw_rect(Rect2(origin + Vector2(0, 140), Vector2(130, 56)), Color(0.11, 0.15, 0.20))
		draw_string(
			font, origin + Vector2(8, 160), cable_txt, HORIZONTAL_ALIGNMENT_LEFT, 120, 15,
			Color(0.35, 0.88, 0.98)
		)
		var tns_col := Color(0.95, 0.68, 0.16) if tns_kn > 7.5 else Color(0.75, 0.90, 0.78)
		draw_string(
			font, origin + Vector2(8, 180), tns_txt, HORIZONTAL_ALIGNMENT_LEFT, 120, 14, tns_col
		)
		var tns_w := 114.0 * clampf(tns_kn / 10.0, 0.0, 1.0)
		draw_rect(Rect2(origin + Vector2(8, 186), Vector2(114, 5)), Color(0.2, 0.24, 0.28))
		draw_rect(Rect2(origin + Vector2(8, 186), Vector2(tns_w, 5)), tns_col)
