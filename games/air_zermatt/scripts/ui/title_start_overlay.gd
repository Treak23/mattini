class_name TitleStartOverlay
extends CanvasLayer
## M5 Live-3D Panoramic Start Screen (left-aligned translucent alpine card).

signal continue_career_requested
signal new_career_requested
signal quick_free_flight_requested(aircraft_id: String, season_id: String)
signal settings_requested
signal quit_requested

const FLEET_ORDER: Array[String] = ["lama", "h125", "h130", "bell429"]
const SEASON_DEFS := [
	{"id": "summer_autumn", "label": "Summer / Autumn"},
	{"id": "early_winter", "label": "Early Winter"},
	{"id": "deep_winter", "label": "Deep Winter"},
]
const BRAND_EMBLEM_PATH := "res://assets/ui/brand_emblem.png"

var brand: BrandCatalog = null

var _has_save: bool = false
var _summary: Dictionary = {}
var _selected_aircraft_id: String = "h125"
var _selected_season_id: String = "summer_autumn"
var _is_open: bool = false

var _root: Control
var _panel: PanelContainer
var _company_label: Label
var _base_label: Label
var _career_summary_label: Label
var _continue_button: Button
var _new_career_button: Button
var _quick_flight_button: Button
var _settings_button: Button
var _quit_button: Button
var _aircraft_buttons: Dictionary = {}
var _season_buttons: Dictionary = {}


func _init() -> void:
	layer = 18
	process_mode = Node.PROCESS_MODE_ALWAYS


func _ready() -> void:
	layer = 18
	process_mode = Node.PROCESS_MODE_ALWAYS
	ControllerSettings.ensure_ui_joypad_navigation()
	if brand == null:
		brand = BrandCatalog.load_default()
	_build_ui()
	hide_title_screen()


func start_title_screen(
	has_save: bool,
	summary: Dictionary = {},
	force_interactive: bool = false
) -> void:
	_ensure_ui_ready()
	_has_save = has_save
	_summary = summary.duplicate(true)

	if not force_interactive and is_headless_or_gut():
		hide_title_screen()
		return

	_is_open = true
	if _root != null:
		_root.visible = true
	_refresh_branding()
	set_career_summary(_summary)
	_refresh_selector_buttons()
	if _continue_button != null:
		_continue_button.disabled = not _has_save
	if _can_manage_cursor():
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE

	var focus_target: Button = (
		_continue_button if _has_save and _continue_button != null else _new_career_button
	)
	if focus_target != null and focus_target.is_inside_tree() and not focus_target.disabled:
		focus_target.grab_focus()


func hide_title_screen() -> void:
	var was_open := _is_open
	_is_open = false
	if _root != null:
		_root.visible = false
	if was_open and _can_manage_cursor():
		if get_tree() == null or not get_tree().paused:
			Input.mouse_mode = Input.MOUSE_MODE_CAPTURED


func is_open() -> bool:
	return _is_open


func focus_settings_button() -> void:
	if (
		_is_open
		and _settings_button != null
		and _settings_button.is_inside_tree()
		and not _settings_button.disabled
	):
		_settings_button.grab_focus()


func set_career_summary(summary: Dictionary) -> void:
	_summary = summary.duplicate(true)
	if _career_summary_label == null:
		return
	if not _has_save or _summary.is_empty():
		_career_summary_label.text = "No career save on file — start a new career or free flight."
		return
	var day_num := int(_summary.get("day_index", _summary.get("day", 1)))
	var bal_chf := int(_summary.get("balance_chf", _summary.get("balance", 0)))
	var ac_count := int(
		_summary.get("aircraft_count", _summary.get("owned_count", _summary.get("fleet_count", 1)))
	)
	_career_summary_label.text = "Day %d · CHF %d · %d Aircraft" % [day_num, bal_chf, ac_count]


func select_aircraft(aircraft_id: String) -> void:
	if aircraft_id in FLEET_ORDER:
		_selected_aircraft_id = aircraft_id
		_refresh_selector_buttons()


func get_selected_aircraft_id() -> String:
	return _selected_aircraft_id


func select_season(season_id: String) -> void:
	for sdef in SEASON_DEFS:
		if str(sdef["id"]) == season_id:
			_selected_season_id = season_id
			_refresh_selector_buttons()
			return


func get_selected_season_id() -> String:
	return _selected_season_id


static func is_headless_or_gut() -> bool:
	if DisplayServer.get_name() == "headless":
		return true
	var main_loop := Engine.get_main_loop()
	if main_loop is SceneTree:
		var tree := main_loop as SceneTree
		if tree.root != null and tree.root.get_node_or_null("GutRunner") != null:
			return true
	for arg in OS.get_cmdline_args():
		if "gut" in arg.to_lower():
			return true
	return false


func _ensure_ui_ready() -> void:
	if brand == null:
		brand = BrandCatalog.load_default()
	if _root == null:
		_build_ui()


func _can_manage_cursor() -> bool:
	return not is_headless_or_gut()


func _build_ui() -> void:
	if _root != null:
		return
	_root = Control.new()
	_root.name = "TitleStartRoot"
	_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_root.process_mode = Node.PROCESS_MODE_ALWAYS
	add_child(_root)

	# Left-aligned translucent alpine card leaving right ~65% open to live 3D vista.
	_panel = PanelContainer.new()
	_panel.name = "TitleStartCard"
	_panel.anchor_left = 0.0
	_panel.anchor_right = 0.0
	_panel.anchor_top = 0.0
	_panel.anchor_bottom = 1.0
	_panel.offset_left = 28.0
	_panel.offset_right = 508.0
	_panel.offset_top = 28.0
	_panel.offset_bottom = -28.0
	_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.06, 0.09, 0.13, 0.84)
	style.border_color = brand.primary_red
	style.set_border_width_all(2)
	style.set_corner_radius_all(12)
	style.set_content_margin_all(20)
	_panel.add_theme_stylebox_override("panel", style)
	_root.add_child(_panel)

	var scroll := ScrollContainer.new()
	scroll.name = "TitleScrollContainer"
	scroll.follow_focus = true
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	_panel.add_child(scroll)

	var vbox := VBoxContainer.new()
	vbox.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	vbox.add_theme_constant_override("separation", 10)
	scroll.add_child(vbox)

	_build_brand_header(vbox)
	_build_career_section(vbox)
	_build_quick_flight_section(vbox)
	_build_footer_buttons(vbox)

	_refresh_branding()
	_refresh_selector_buttons()


func _build_brand_header(parent: VBoxContainer) -> void:
	var header_row := HBoxContainer.new()
	header_row.add_theme_constant_override("separation", 12)
	parent.add_child(header_row)

	if ResourceLoader.exists(BRAND_EMBLEM_PATH):
		var tex := ResourceLoader.load(BRAND_EMBLEM_PATH) as Texture2D
		if tex != null:
			var emblem := TextureRect.new()
			emblem.name = "TitleEmblem"
			emblem.texture = tex
			emblem.custom_minimum_size = Vector2(44, 44)
			emblem.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			emblem.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			header_row.add_child(emblem)

	var title_col := VBoxContainer.new()
	title_col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	title_col.add_theme_constant_override("separation", 2)
	header_row.add_child(title_col)

	_company_label = Label.new()
	_company_label.name = "TitleCompanyLabel"
	_company_label.add_theme_font_size_override("font_size", 26)
	_company_label.add_theme_color_override("font_color", brand.secondary_white)
	title_col.add_child(_company_label)

	_base_label = Label.new()
	_base_label.name = "TitleBaseLabel"
	_base_label.add_theme_font_size_override("font_size", 14)
	_base_label.add_theme_color_override("font_color", Color(0.75, 0.84, 0.92))
	title_col.add_child(_base_label)

	var sep := HSeparator.new()
	parent.add_child(sep)


func _build_career_section(parent: VBoxContainer) -> void:
	parent.add_child(_make_section_label("FLIGHT OPERATIONS CAREER"))

	_career_summary_label = Label.new()
	_career_summary_label.name = "CareerSummaryLabel"
	_career_summary_label.add_theme_font_size_override("font_size", 14)
	_career_summary_label.add_theme_color_override("font_color", Color(0.95, 0.85, 0.45))
	_career_summary_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	parent.add_child(_career_summary_label)

	_continue_button = _make_button("ContinueCareerButton", "Continue Career", 40)
	_continue_button.pressed.connect(func() -> void: continue_career_requested.emit())
	parent.add_child(_continue_button)

	_new_career_button = _make_button("NewCareerButton", "New Career", 38)
	_new_career_button.pressed.connect(func() -> void: new_career_requested.emit())
	parent.add_child(_new_career_button)

	parent.add_child(HSeparator.new())


func _build_quick_flight_section(parent: VBoxContainer) -> void:
	parent.add_child(_make_section_label("QUICK FREE FLIGHT"))

	var ac_grid := GridContainer.new()
	ac_grid.columns = 2
	ac_grid.add_theme_constant_override("h_separation", 6)
	ac_grid.add_theme_constant_override("v_separation", 6)
	parent.add_child(ac_grid)

	for ac_id in FLEET_ORDER:
		var btn := _make_button("QuickAircraft_%s" % ac_id, ac_id, 32)
		btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		var chosen_ac := ac_id
		btn.pressed.connect(func() -> void: select_aircraft(chosen_ac))
		ac_grid.add_child(btn)
		_aircraft_buttons[ac_id] = btn

	parent.add_child(_make_section_label("ALPINE SEASON"))
	var season_row := HBoxContainer.new()
	season_row.add_theme_constant_override("separation", 6)
	parent.add_child(season_row)

	for sdef in SEASON_DEFS:
		var sid := str(sdef["id"])
		var sbtn := _make_button("QuickSeason_%s" % sid, str(sdef["label"]), 32)
		sbtn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		sbtn.pressed.connect(func() -> void: select_season(sid))
		season_row.add_child(sbtn)
		_season_buttons[sid] = sbtn

	_quick_flight_button = _make_button("QuickFreeFlightButton", "Quick Free Flight", 38)
	_quick_flight_button.pressed.connect(
		func() -> void:
			quick_free_flight_requested.emit(_selected_aircraft_id, _selected_season_id)
	)
	parent.add_child(_quick_flight_button)

	parent.add_child(HSeparator.new())


func _build_footer_buttons(parent: VBoxContainer) -> void:
	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 8)
	parent.add_child(row)

	_settings_button = _make_button("TitleSettingsButton", "Settings", 36)
	_settings_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_settings_button.pressed.connect(func() -> void: settings_requested.emit())
	row.add_child(_settings_button)

	_quit_button = _make_button("TitleQuitButton", "Quit", 36)
	_quit_button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_quit_button.pressed.connect(func() -> void: quit_requested.emit())
	row.add_child(_quit_button)


func _refresh_branding() -> void:
	if _company_label != null:
		_company_label.text = brand.company_name.to_upper()
	if _base_label != null:
		_base_label.text = "%s  ·  %s" % [brand.home_base_name, brand.attribution_text]


func _refresh_selector_buttons() -> void:
	for ac_id in FLEET_ORDER:
		var btn: Button = _aircraft_buttons.get(ac_id)
		if btn != null:
			var label := brand.get_aircraft_name(ac_id)
			btn.text = ("[%s]" % label) if ac_id == _selected_aircraft_id else label

	for sdef in SEASON_DEFS:
		var sid := str(sdef["id"])
		var sbtn: Button = _season_buttons.get(sid)
		if sbtn != null:
			var slabel := str(sdef["label"])
			sbtn.text = ("[%s]" % slabel) if sid == _selected_season_id else slabel


func _make_section_label(text_val: String) -> Label:
	var lbl := Label.new()
	lbl.text = text_val
	lbl.add_theme_font_size_override("font_size", 12)
	lbl.add_theme_color_override("font_color", Color(0.94, 0.45, 0.47))
	return lbl


func _make_button(btn_name: String, label_text: String, min_height: float = 34.0) -> Button:
	var btn := Button.new()
	btn.name = btn_name
	btn.text = label_text
	btn.focus_mode = Control.FOCUS_ALL
	btn.custom_minimum_size = Vector2(0, min_height)
	return btn
