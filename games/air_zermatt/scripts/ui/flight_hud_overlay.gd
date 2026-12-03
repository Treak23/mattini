class_name FlightHudOverlay
extends CanvasLayer
## Strict per-camera 2D flight pill: hidden in Diorama & Cockpit, visible ONLY in Tail-Chase.

const RADAR_WARN_AMBER_M := 15.0
const RADAR_WARN_RED_M := 4.0

const COLOR_NORMAL := Color(0.88, 0.94, 0.98)
const COLOR_AMBER := Color(0.98, 0.72, 0.18)
const COLOR_RED := Color(0.96, 0.24, 0.22)

var target_heli: HeliBody
var camera_rig: CameraRig
var camera_mode: int = CameraRig.Mode.DIORAMA
var follow_cam_altimeter_enabled: bool = true
var terrain_height_query: Callable = Callable()

var _pill: PanelContainer
var _alt_label: Label
var _radar_label: Label
var _ias_label: Label
var _vsi_label: Label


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


func _process(_delta: float) -> void:
	if camera_rig != null and camera_rig.current_mode != camera_mode:
		set_camera_mode(camera_rig.current_mode)
	if visible and target_heli != null:
		var tel := target_heli.get_telemetry()
		if float(tel.get("agl_m", 0.0)) >= 299.5 and terrain_height_query.is_valid():
			var ground_y := float(terrain_height_query.call(target_heli.global_position))
			tel["agl_m"] = maxf(target_heli.global_position.y - ground_y, 0.0)
		update_telemetry(tel)


func update_telemetry(telemetry: Dictionary) -> void:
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

	var grid := GridContainer.new()
	grid.name = "HudGrid"
	grid.columns = 2
	grid.add_theme_constant_override("h_separation", 18)
	grid.add_theme_constant_override("v_separation", 6)
	grid.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_pill.add_child(grid)

	_alt_label = _make_readout_label("AltLabel", "ALT  0 m ASL")
	_radar_label = _make_readout_label("RadarLabel", "RADAR  0 m AGL")
	_ias_label = _make_readout_label("IasLabel", "IAS  0 km/h")
	_vsi_label = _make_readout_label("VsiLabel", "VSI  +0.0 m/s")

	grid.add_child(_alt_label)
	grid.add_child(_radar_label)
	grid.add_child(_ias_label)
	grid.add_child(_vsi_label)


func _make_readout_label(lbl_name: String, default_text: String) -> Label:
	var lbl := Label.new()
	lbl.name = lbl_name
	lbl.text = default_text
	lbl.add_theme_font_size_override("font_size", 14)
	lbl.add_theme_color_override("font_color", COLOR_NORMAL)
	lbl.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return lbl
