class_name IntroSequence
extends CanvasLayer
## 4.5 s panoramic Matterhorn/Zermatt intro sweep with rotor spool-up & skip-on-input.

signal intro_finished

const INTRO_DURATION_S: float = 4.5
const START_OFFSET := Vector3(-34.0, 18.0, -38.0)
const START_RPM: float = 0.18
const END_RPM: float = 1.0
const START_FOV_DEG: float = 62.0
const BRAND_EMBLEM_PATH := "res://assets/ui/brand_emblem.png"
const TITLE_CARD_TEXT := (
	"AIR ZERMATT — Matterhorn Rescue & Flight Operations · "
	+ "Press any key or button to fly"
)

@export var duration_s: float = INTRO_DURATION_S

var target_heli: HeliBody
var camera_rig: CameraRig
var elapsed_s: float = 0.0
var is_active: bool = false
var was_skipped: bool = false

var _finished_emitted: bool = false
var _card_root: Control
var _card_panel: PanelContainer
var _headline_label: Label
var _subtitle_label: Label
var _progress_bar: ProgressBar


func _init() -> void:
	layer = 15
	process_mode = Node.PROCESS_MODE_ALWAYS


func _ready() -> void:
	layer = 15
	process_mode = Node.PROCESS_MODE_ALWAYS
	_build_ui()
	visible = false


func _process(delta: float) -> void:
	if not is_active:
		return
	step_intro(delta)


func _input(event: InputEvent) -> void:
	if not is_active:
		return
	var should_skip := false
	if event is InputEventKey:
		var kev := event as InputEventKey
		should_skip = kev.pressed and not kev.is_echo()
	elif event is InputEventMouseButton:
		var mb := event as InputEventMouseButton
		should_skip = mb.pressed
	elif event is InputEventJoypadButton:
		var jb := event as InputEventJoypadButton
		should_skip = jb.pressed and not SteamControllerMapper.is_ignored_device(jb.device)
	if should_skip:
		skip_intro()
		var vp := get_viewport()
		if vp != null:
			vp.set_input_as_handled()


func start_intro(
	heli: HeliBody,
	rig: CameraRig,
	force_interactive: bool = false,
) -> void:
	target_heli = heli
	camera_rig = rig
	elapsed_s = 0.0
	was_skipped = false
	_finished_emitted = false

	if not force_interactive and is_headless_or_gut():
		skip_intro()
		return

	if _card_root == null:
		_build_ui()
	is_active = true
	visible = true
	_apply_intro_frame(0.0)


func step_intro(delta: float) -> void:
	if not is_active:
		return
	elapsed_s += maxf(delta, 0.0)
	var t := clampf(elapsed_s / maxf(duration_s, 0.01), 0.0, 1.0)
	_apply_intro_frame(t)
	if t >= 1.0:
		_finish_intro(false)


func skip_intro() -> void:
	_finish_intro(true)


func get_subtitle_label() -> Label:
	return _subtitle_label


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


static func compute_intro_camera_transform(
	heli_pos: Vector3,
	t: float,
) -> Dictionary:
	var clamped_t := clampf(t, 0.0, 1.0)
	var ease_t := clamped_t * clamped_t * (3.0 - 2.0 * clamped_t)

	var end_yaw := 0.45
	var end_pitch := deg_to_rad(CameraRig.DIORAMA_PITCH_DEG)
	var end_dist := CameraRig.DIORAMA_DISTANCE_M

	var start_dist := START_OFFSET.length()
	var start_yaw := atan2(START_OFFSET.x, START_OFFSET.z)
	var start_pitch := asin(clampf(START_OFFSET.y / maxf(start_dist, 0.001), -1.0, 1.0))

	var yaw := start_yaw + wrapf(end_yaw - start_yaw, -PI, PI) * ease_t
	var pitch := lerpf(start_pitch, end_pitch, ease_t)
	var dist := lerpf(start_dist, end_dist, ease_t)

	var offset := Vector3(
		sin(yaw) * cos(pitch),
		sin(pitch),
		cos(yaw) * cos(pitch),
	) * dist
	var cam_pos := heli_pos + offset
	var look_target := heli_pos + Vector3(0.0, 1.3, 0.0)
	var dir := (look_target - cam_pos).normalized()
	var basis := Basis.looking_at(dir, Vector3.UP)
	var fov_deg := lerpf(START_FOV_DEG, CameraRig.DIORAMA_BASE_FOV, ease_t)
	return {
		"transform": Transform3D(basis, cam_pos),
		"fov_deg": fov_deg,
		"ease_t": ease_t,
	}


func _apply_intro_frame(t: float) -> void:
	var ease_t := t * t * (3.0 - 2.0 * t)
	var rpm := lerpf(START_RPM, END_RPM, ease_t)
	if target_heli != null:
		if target_heli.has_method("set_intro_spool"):
			target_heli.call("set_intro_spool", true, rpm)
		else:
			target_heli.rotor_rpm_pct = rpm
		if camera_rig != null:
			var cam_data := compute_intro_camera_transform(target_heli.global_position, t)
			camera_rig.set_intro_override(
				true,
				cam_data["transform"] as Transform3D,
				float(cam_data["fov_deg"]),
			)
	_update_card_animation(t)


func _finish_intro(skipped: bool) -> void:
	is_active = false
	was_skipped = skipped
	visible = false
	if target_heli != null:
		if target_heli.has_method("set_intro_spool"):
			target_heli.call("set_intro_spool", false, END_RPM)
		else:
			target_heli.rotor_rpm_pct = END_RPM
	if camera_rig != null:
		camera_rig.set_intro_override(false, Transform3D.IDENTITY, camera_rig.get_external_fov())
	if not _finished_emitted:
		_finished_emitted = true
		intro_finished.emit()


func _update_card_animation(t: float) -> void:
	if _card_root == null:
		return
	var fade_in := clampf(t / 0.14, 0.0, 1.0)
	var fade_out := 1.0 - clampf((t - 0.88) / 0.12, 0.0, 1.0)
	_card_root.modulate.a = fade_in * fade_out
	if _progress_bar != null:
		_progress_bar.value = t * 100.0


func _build_ui() -> void:
	if _card_root != null:
		return
	_card_root = Control.new()
	_card_root.name = "IntroCardRoot"
	_card_root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_card_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_card_root)

	var anchor := VBoxContainer.new()
	anchor.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_WIDE)
	anchor.offset_left = 120.0
	anchor.offset_right = -120.0
	anchor.offset_top = -170.0
	anchor.offset_bottom = -36.0
	anchor.alignment = BoxContainer.ALIGNMENT_END
	anchor.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_card_root.add_child(anchor)

	_card_panel = PanelContainer.new()
	_card_panel.name = "IntroTitlePanel"
	_card_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.06, 0.08, 0.12, 0.86)
	style.border_color = Color(0.8392, 0.1216, 0.1529)
	style.set_border_width_all(2)
	style.set_corner_radius_all(8)
	style.set_content_margin_all(16)
	_card_panel.add_theme_stylebox_override("panel", style)
	anchor.add_child(_card_panel)

	var vbox := VBoxContainer.new()
	vbox.add_theme_constant_override("separation", 6)
	_card_panel.add_child(vbox)

	var row := HBoxContainer.new()
	row.add_theme_constant_override("separation", 12)
	vbox.add_child(row)

	if ResourceLoader.exists(BRAND_EMBLEM_PATH):
		var tex := ResourceLoader.load(BRAND_EMBLEM_PATH) as Texture2D
		if tex != null:
			var emblem := TextureRect.new()
			emblem.name = "IntroEmblem"
			emblem.texture = tex
			emblem.custom_minimum_size = Vector2(36, 36)
			emblem.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
			emblem.stretch_mode = TextureRect.STRETCH_KEEP_ASPECT_CENTERED
			row.add_child(emblem)

	var text_col := VBoxContainer.new()
	text_col.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	text_col.add_theme_constant_override("separation", 2)
	row.add_child(text_col)

	_headline_label = Label.new()
	_headline_label.name = "IntroHeadlineLabel"
	_headline_label.text = "AIR ZERMATT  ·  HB-ZAZ  ·  ZERMATT HELIPORT"
	_headline_label.add_theme_font_size_override("font_size", 18)
	_headline_label.add_theme_color_override("font_color", Color(0.98, 0.98, 1.0))
	text_col.add_child(_headline_label)

	_subtitle_label = Label.new()
	_subtitle_label.name = "IntroSubtitleLabel"
	_subtitle_label.text = TITLE_CARD_TEXT
	_subtitle_label.add_theme_font_size_override("font_size", 14)
	_subtitle_label.add_theme_color_override("font_color", Color(0.84, 0.89, 0.95))
	_subtitle_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	text_col.add_child(_subtitle_label)

	_progress_bar = ProgressBar.new()
	_progress_bar.name = "IntroSpoolProgress"
	_progress_bar.min_value = 0.0
	_progress_bar.max_value = 100.0
	_progress_bar.value = 0.0
	_progress_bar.show_percentage = false
	_progress_bar.custom_minimum_size = Vector2(0, 6)
	vbox.add_child(_progress_bar)
