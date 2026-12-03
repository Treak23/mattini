class_name KneeboardTablet
extends CanvasLayer
## Holdable diegetic kneeboard tablet + optional 1-line radio callout subtitle (SPEC §8).

var target_heli: HeliBody
var brand: BrandCatalog
var world_label_text: String = "Alpine Proving Ground"
var landmarks: Array[Dictionary] = []

var _tablet_panel: PanelContainer
var _header_label: Label
var _flight_label: Label
var _nav_label: Label
var _controls_label: Label
var _subtitle_label: Label
var _subtitle_timer: float = 0.0
var _forced_open: bool = false


func _ready() -> void:
	layer = 5
	if brand == null:
		brand = BrandCatalog.load_default()
	_build_ui()
	_tablet_panel.visible = false
	_subtitle_label.visible = false


func _process(delta: float) -> void:
	var held := Input.is_action_pressed("kneeboard_hold") or _forced_open
	_tablet_panel.visible = held
	if held:
		_refresh_tablet()
	if _subtitle_timer > 0.0:
		_subtitle_timer -= delta
		if _subtitle_timer <= 0.0:
			_subtitle_label.visible = false


func show_radio_callout(text: String, duration_s: float = 4.5) -> void:
	if _subtitle_label == null:
		return
	_subtitle_label.text = text
	_subtitle_label.visible = not text.is_empty()
	_subtitle_timer = duration_s


func set_forced_open(open_state: bool) -> void:
	_forced_open = open_state
	if _tablet_panel != null:
		_tablet_panel.visible = open_state


func _refresh_tablet() -> void:
	if target_heli == null:
		return
	var ac_name := brand.get_aircraft_name(target_heli.spec.id)
	var reg := brand.get_registration(target_heli.spec.id)
	_header_label.text = "%s  |  %s (%s)  |  %s" % [
		brand.company_name, ac_name, reg, world_label_text
	]
	var tel := target_heli.get_telemetry()
	var sas_txt := "ASSISTED (SAS ON)" if bool(tel["sas_enabled"]) else "PRO MODE (SAS OFF)"
	_flight_label.text = (
		"ASL: %d m   AGL: %d m   IAS: %d km/h   VSI: %+.1f m/s\n"
		+ "Torque: %d%%   Fuel: %.0f kg (%.0f%%)   Mode: %s\n"
		+ "Mass: %.0f / %.0f kg   Service Ceiling: %.0f m   %s"
	) % [
		roundi(float(tel["asl_m"])),
		roundi(float(tel["agl_m"])),
		roundi(float(tel["airspeed_kmh"])),
		float(tel["vario_mps"]),
		roundi(float(tel["torque_pct"])),
		float(tel["fuel_kg"]),
		float(tel["fuel_pct"]),
		sas_txt,
		target_heli.mass,
		target_heli.spec.max_takeoff_weight_kg,
		target_heli.spec.service_ceiling_m,
		brand.attribution_text,
	]

	var nav_lines := PackedStringArray(["LANDMARKS & PADS:"])
	var hpos := target_heli.global_position
	for lm in landmarks:
		var lpos: Vector3 = lm["pos"]
		var dist_m := Vector2(lpos.x - hpos.x, lpos.z - hpos.z).length()
		var brg := rad_to_deg(atan2(lpos.x - hpos.x, -(lpos.z - hpos.z)))
		if brg < 0.0:
			brg += 360.0
		nav_lines.append(
			"- %s (%dm): %.1f km @ %03d deg"
			% [lm["name"], roundi(float(lm["alt_m"])), dist_m / 1000.0, roundi(brg)]
		)
	_nav_label.text = "\n".join(nav_lines)


func _build_ui() -> void:
	_tablet_panel = PanelContainer.new()
	_tablet_panel.name = "KneeboardPanel"
	_tablet_panel.anchor_left = 0.04
	_tablet_panel.anchor_top = 0.08
	_tablet_panel.anchor_right = 0.44
	_tablet_panel.anchor_bottom = 0.72

	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.08, 0.10, 0.13, 0.92)
	style.border_color = brand.primary_red
	style.set_border_width_all(3)
	style.set_corner_radius_all(8)
	style.set_content_margin_all(16)
	_tablet_panel.add_theme_stylebox_override("panel", style)
	add_child(_tablet_panel)

	var vbox := VBoxContainer.new()
	vbox.add_theme_constant_override("separation", 10)
	_tablet_panel.add_child(vbox)

	_header_label = Label.new()
	_header_label.add_theme_font_size_override("font_size", 18)
	_header_label.add_theme_color_override("font_color", brand.secondary_white)
	vbox.add_child(_header_label)

	_flight_label = Label.new()
	_flight_label.add_theme_font_size_override("font_size", 14)
	_flight_label.add_theme_color_override("font_color", Color(0.82, 0.88, 0.94))
	vbox.add_child(_flight_label)

	_nav_label = Label.new()
	_nav_label.add_theme_font_size_override("font_size", 14)
	_nav_label.add_theme_color_override("font_color", Color(0.74, 0.88, 0.78))
	vbox.add_child(_nav_label)

	_controls_label = Label.new()
	_controls_label.add_theme_font_size_override("font_size", 13)
	_controls_label.add_theme_color_override("font_color", Color(0.68, 0.73, 0.80))
	_controls_label.text = (
		"CONTROLS: W/S/A/D Cyclic | Shift/Ctrl Collective | Q/E Yaw\n"
		+ "C Camera (Diorama/Chase/Cockpit) | Z SAS | R Reset | F2 World | Tab Kneeboard"
	)
	vbox.add_child(_controls_label)

	# Optional single-line bottom radio callout subtitle.
	_subtitle_label = Label.new()
	_subtitle_label.name = "RadioSubtitle"
	_subtitle_label.anchor_left = 0.15
	_subtitle_label.anchor_right = 0.85
	_subtitle_label.anchor_top = 0.93
	_subtitle_label.anchor_bottom = 0.98
	_subtitle_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_subtitle_label.add_theme_font_size_override("font_size", 16)
	_subtitle_label.add_theme_color_override("font_color", Color(0.96, 0.96, 0.92))
	add_child(_subtitle_label)
