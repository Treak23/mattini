class_name FlightHudOverlay
extends CanvasLayer
## Strict per-camera 2D flight pill: hidden in Diorama & Cockpit, visible ONLY in Tail-Chase.

const RADAR_WARN_AMBER_M := 15.0
const RADAR_WARN_RED_M := 4.0

const COLOR_NORMAL := Color(0.88, 0.94, 0.98)
const COLOR_AMBER := Color(0.98, 0.72, 0.18)
const COLOR_RED := Color(0.96, 0.24, 0.22)
const COLOR_NAV := Color(0.66, 0.92, 0.98)

var target_heli: HeliBody
var camera_rig: CameraRig
var camera_mode: int = CameraRig.Mode.DIORAMA
var follow_cam_altimeter_enabled: bool = true
var terrain_height_query: Callable = Callable()

var _pill: PanelContainer
var _caution_label: Label
var _alt_label: Label
var _radar_label: Label
var _ias_label: Label
var _vsi_label: Label
var _nav_label: Label
var _passenger_label: Label

var _nav_active: bool = false
var _nav_target_pos: Vector3 = Vector3.ZERO
var _nav_site_name: String = ""
var _passenger_mode: String = ""
var _passenger_pct: float = 0.0
var _caution_message: String = ""
var _caution_remaining_s: float = 0.0
var _caution_critical: bool = false
var _last_telemetry: Dictionary = {}


func _init() -> void:
	layer = 4
	visible = false


func _ready() -> void:
	layer = 4
	_build_ui()
	_update_visibility()


func setup(heli: HeliBody, rig: CameraRig) -> void:
	target_heli = heli
	camera_rig = rig
	if camera_rig != null:
		if not camera_rig.camera_mode_changed.is_connected(set_camera_mode):
			camera_rig.camera_mode_changed.connect(set_camera_mode)
		set_camera_mode(camera_rig.current_mode)
	else:
		_update_visibility()


func set_camera_mode(new_mode: int) -> void:
	camera_mode = new_mode
	_update_visibility()


func set_follow_cam_altimeter_enabled(enabled: bool) -> void:
	follow_cam_altimeter_enabled = enabled
	_update_visibility()


func set_terrain_height_query(query: Callable) -> void:
	terrain_height_query = query


func set_navigation_target(
	active: bool,
	target_pos: Vector3 = Vector3.ZERO,
	site_name: String = "",
) -> void:
	_nav_active = active
	_nav_target_pos = target_pos
	_nav_site_name = site_name.strip_edges()
	_refresh_nav_layout()
	_update_nav_readout(_last_telemetry)


func is_navigation_target_active() -> bool:
	return _nav_active


func set_passenger_metric(mode: String, pct: float) -> void:
	_passenger_mode = mode.strip_edges().to_lower()
	_passenger_pct = clampf(pct, 0.0, 100.0)
	_refresh_passenger_readout()
	_refresh_nav_layout()


func get_passenger_metric_label() -> Label:
	return _passenger_label


func show_caution_banner(
	message: String,
	duration_s: float = 3.0,
	is_critical: bool = false,
) -> void:
	var clean_msg := message.strip_edges()
	if clean_msg.is_empty() or duration_s <= 0.0:
		_caution_message = ""
		_caution_remaining_s = 0.0
		_caution_critical = false
	else:
		_caution_message = clean_msg
		_caution_remaining_s = duration_s
		_caution_critical = is_critical or ("TORQUE" in clean_msg.to_upper())
	_refresh_caution_banner()
	_refresh_nav_layout()


func get_caution_banner_label() -> Label:
	return _caution_label


func is_caution_banner_active() -> bool:
	return _caution_remaining_s > 0.0 and not _caution_message.is_empty()


func _refresh_caution_banner() -> void:
	if _caution_label == null:
		return
	var active := is_caution_banner_active()
	_caution_label.visible = active
	_caution_label.text = _caution_message if active else ""
	if active:
		_caution_label.add_theme_color_override(
			"font_color",
			COLOR_RED if _caution_critical else COLOR_AMBER,
		)


func _refresh_passenger_readout() -> void:
	if _passenger_label == null:
		return
	if _passenger_mode.is_empty():
		_passenger_label.visible = false
		_passenger_label.text = ""
		return
	_passenger_label.visible = true
	var pct_i := roundi(_passenger_pct)
	if _passenger_mode == "vip_thrill" or _passenger_mode == "vip":
		_passenger_label.text = "VIP THRILL: %d%%" % pct_i
		var col := (
			Color(0.45, 0.96, 0.62) if pct_i >= 75
			else (Color(0.98, 0.84, 0.32) if pct_i >= 45 else Color(0.96, 0.64, 0.28))
		)
		_passenger_label.add_theme_color_override("font_color", col)
	else:
		_passenger_label.text = "PATIENT: %d%%" % pct_i
		var pcol := (
			Color(0.45, 0.96, 0.62) if pct_i >= 75
			else (Color(0.98, 0.74, 0.22) if pct_i >= 45 else Color(0.96, 0.28, 0.24))
		)
		_passenger_label.add_theme_color_override("font_color", pcol)


func _process(delta: float) -> void:
	if _caution_remaining_s > 0.0:
		_caution_remaining_s = maxf(_caution_remaining_s - maxf(delta, 0.0), 0.0)
		if _caution_remaining_s <= 0.0:
			_caution_message = ""
			_caution_critical = false
			_refresh_caution_banner()
			_refresh_nav_layout()
	if camera_rig != null and camera_rig.current_mode != camera_mode:
		set_camera_mode(camera_rig.current_mode)
	if visible and target_heli != null:
		var tel := target_heli.get_telemetry()
		if float(tel.get("agl_m", 0.0)) >= 299.5 and terrain_height_query.is_valid():
			var ground_y := float(terrain_height_query.call(target_heli.global_position))
			tel["agl_m"] = maxf(target_heli.global_position.y - ground_y, 0.0)
		update_telemetry(tel)


func update_telemetry(telemetry: Dictionary) -> void:
	_last_telemetry = telemetry
	if _alt_label == null:
		return
	var asl_m := float(telemetry.get("asl_m", 0.0))
	var agl_m := float(telemetry.get("agl_m", 0.0))
	var ias_kmh := float(telemetry.get("airspeed_kmh", 0.0))
	var vsi_mps := float(telemetry.get("vario_mps", 0.0))

	_alt_label.text = "ALT  %d m ASL" % roundi(asl_m)
	_radar_label.text = (
		"RADAR  %.1f m AGL" % agl_m
		if agl_m < RADAR_WARN_AMBER_M
		else "RADAR  %d m AGL" % roundi(agl_m)
	)
	_radar_label.add_theme_color_override("font_color", get_radar_cue_color(agl_m))
	_ias_label.text = "IAS  %d km/h" % roundi(ias_kmh)
	_vsi_label.text = "VSI  %+.1f m/s" % vsi_mps
	_update_nav_readout(telemetry)


static func get_radar_cue_color(agl_m: float) -> Color:
	if agl_m < RADAR_WARN_RED_M:
		return COLOR_RED
	if agl_m < RADAR_WARN_AMBER_M:
		return COLOR_AMBER
	return COLOR_NORMAL


func get_pill() -> PanelContainer:
	return _pill


func get_alt_label() -> Label:
	return _alt_label


func get_radar_label() -> Label:
	return _radar_label


func get_ias_label() -> Label:
	return _ias_label


func get_vsi_label() -> Label:
	return _vsi_label


func get_nav_target_label() -> Label:
	return _nav_label


static func compute_relative_bearing_deg(
	heli_pos: Vector3,
	heli_basis: Basis,
	target_pos: Vector3,
) -> float:
	var delta_xz := Vector2(target_pos.x - heli_pos.x, target_pos.z - heli_pos.z)
	if delta_xz.length_squared() < 1e-6:
		return 0.0
	var fwd := Vector2(-heli_basis.z.x, -heli_basis.z.z)
	if fwd.length_squared() < 1e-6:
		fwd = Vector2(-heli_basis.y.x, -heli_basis.y.z)
	if fwd.length_squared() < 1e-6:
		fwd = Vector2(0.0, -1.0)
	else:
		fwd = fwd.normalized()
	var right := Vector2(-fwd.y, fwd.x)
	var rel_rad := atan2(delta_xz.dot(right), delta_xz.dot(fwd))
	return fposmod(rad_to_deg(rel_rad), 360.0)


static func format_navigation_text(
	rel_bearing_deg: float,
	horiz_dist_m: float,
	site_name: String,
) -> String:
	var brg_int := posmod(roundi(rel_bearing_deg), 360)
	var dist_str := (
		"%.1f km" % (horiz_dist_m / 1000.0)
		if horiz_dist_m >= 1000.0
		else "%d m" % roundi(maxf(horiz_dist_m, 0.0))
	)
	var clean_site := site_name.strip_edges()
	if clean_site.is_empty():
		return "NAV  %03d° · %s" % [brg_int, dist_str]
	return "NAV  %03d° · %s · %s" % [brg_int, dist_str, clean_site]


func _update_nav_readout(telemetry: Dictionary) -> void:
	if _nav_label == null:
		return
	if not _nav_active:
		_nav_label.visible = false
		_nav_label.text = ""
		return
	_nav_label.visible = true

	var heli_pos := Vector3.ZERO
	var pos_val: Variant = telemetry.get("position", null)
	if pos_val is Vector3:
		heli_pos = pos_val as Vector3
	elif target_heli != null and is_instance_valid(target_heli):
		heli_pos = target_heli.global_position

	var heli_basis := Basis.IDENTITY
	if target_heli != null and is_instance_valid(target_heli):
		heli_basis = target_heli.global_basis
	elif telemetry.has("heading_deg"):
		var hdg_rad := deg_to_rad(float(telemetry.get("heading_deg", 0.0)))
		heli_basis = Basis(Vector3.UP, -hdg_rad)

	var rel_brg := compute_relative_bearing_deg(heli_pos, heli_basis, _nav_target_pos)
	var horiz_dist := Vector2(
		_nav_target_pos.x - heli_pos.x,
		_nav_target_pos.z - heli_pos.z,
	).length()
	_nav_label.text = format_navigation_text(rel_brg, horiz_dist, _nav_site_name)


func _refresh_nav_layout() -> void:
	if _pill == null:
		return
	var has_pax := not _passenger_mode.is_empty()
	var has_caution := is_caution_banner_active()
	_pill.offset_left = -356.0 if (_nav_active or has_caution) else -316.0
	var top_h := 92.0
	if _nav_active:
		top_h += 26.0
	if has_pax:
		top_h += 26.0
	if has_caution:
		top_h += 24.0
	_pill.offset_top = -top_h
	_pill.offset_right = -20.0
	_pill.offset_bottom = -20.0
	if _nav_label != null:
		_nav_label.visible = _nav_active
	if _passenger_label != null:
		_passenger_label.visible = has_pax
	if _caution_label != null:
		_caution_label.visible = has_caution


func _update_visibility() -> void:
	var should_show := (
		camera_mode == CameraRig.Mode.TAIL_CHASE and follow_cam_altimeter_enabled
	)
	visible = should_show
	if _pill != null:
		_pill.visible = should_show


func _build_ui() -> void:
	if _pill != null:
		return
	_pill = PanelContainer.new()
	_pill.name = "HudPill"
	_pill.anchor_left = 1.0
	_pill.anchor_right = 1.0
	_pill.anchor_top = 1.0
	_pill.anchor_bottom = 1.0
	_pill.offset_left = -316.0
	_pill.offset_right = -20.0
	_pill.offset_top = -92.0
	_pill.offset_bottom = -20.0
	_pill.mouse_filter = Control.MOUSE_FILTER_IGNORE

	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.06, 0.08, 0.12, 0.72)
	style.border_color = Color(0.75, 0.84, 0.94, 0.28)
	style.set_border_width_all(1)
	style.set_corner_radius_all(12)
	style.set_content_margin_all(12)
	_pill.add_theme_stylebox_override("panel", style)
	add_child(_pill)

	var vbox := VBoxContainer.new()
	vbox.name = "HudVBox"
	vbox.add_theme_constant_override("separation", 6)
	vbox.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_pill.add_child(vbox)

	_caution_label = _make_readout_label("CautionBannerLabel", "")
	_caution_label.add_theme_font_size_override("font_size", 12)
	_caution_label.add_theme_color_override("font_color", COLOR_AMBER)
	_caution_label.visible = false
	vbox.add_child(_caution_label)

	var grid := GridContainer.new()
	grid.name = "HudGrid"
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", 18)
	grid.add_theme_constant_override("v_separation", 6)
	grid.mouse_filter = Control.MOUSE_FILTER_IGNORE
	vbox.add_child(grid)

	_alt_label = _make_readout_label("AltLabel", "ALT  0 m ASL")
	_radar_label = _make_readout_label("RadarLabel", "RADAR  0 m AGL")
	_ias_label = _make_readout_label("IasLabel", "IAS  0 km/h")
	_vsi_label = _make_readout_label("VsiLabel", "VSI  +0.0 m/s")

	grid.add_child(_alt_label)
	grid.add_child(_radar_label)
	grid.add_child(_ias_label)
	grid.add_child(_vsi_label)

	_nav_label = _make_readout_label("NavTargetLabel", "")
	_nav_label.add_theme_font_size_override("font_size", 13)
	_nav_label.add_theme_color_override("font_color", COLOR_NAV)
	_nav_label.visible = false
	vbox.add_child(_nav_label)

	_passenger_label = _make_readout_label("PassengerMetricLabel", "")
	_passenger_label.add_theme_font_size_override("font_size", 13)
	_passenger_label.visible = false
	vbox.add_child(_passenger_label)

	_refresh_caution_banner()
	_refresh_passenger_readout()
	_refresh_nav_layout()
	_update_nav_readout(_last_telemetry)


func _make_readout_label(lbl_name: String, default_text: String) -> Label:
	var lbl := Label.new()
	lbl.name = lbl_name
	lbl.text = default_text
	lbl.add_theme_font_size_override("font_size", 14)
	lbl.add_theme_color_override("font_color", COLOR_NORMAL)
	lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return lbl
