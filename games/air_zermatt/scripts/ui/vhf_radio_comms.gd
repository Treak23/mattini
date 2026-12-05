class_name VhfRadioComms
extends CanvasLayer
## Diegetic top-left VHF aviation transceiver strip & persistent actionable comms log (SPEC §8).

signal message_transmitted(entry: Dictionary)
signal nav_pin_requested(target_pos: Vector3, label: String)
signal radio_action_requested(action_id: String, entry: Dictionary)
signal log_cleared
signal unread_count_changed(unread_count: int)

const MAX_LOG_ENTRIES := 30
const FREQ_OPS := "122.85 MHz · ZERMATT OPS"
const FREQ_GUARD := "123.10 MHz · GUARD"
const FADE_OUT_DURATION_S := 0.45
const MOD_BAR_COUNT := 5
const VALID_ROLES := [
	"DISPATCH",
	"MARSHALLER",
	"MEDIC",
	"PAD CREW",
	"AVALANCHE",
	"METEO",
]

var radio_audio: RadioAudioSynth = null
var current_clock_hours: float = 8.0

var _strip_panel: PanelContainer
var _freq_label: Label
var _sender_badge: PanelContainer
var _sender_label: Label
var _mod_bars: Array[ColorRect] = []
var _tx_text_label: Label

var _log_entries: Array[Dictionary] = []
var _next_entry_id: int = 1
var _unread_count: int = 0
var _active_timer: float = 0.0
var _fade_timer: float = 0.0
var _anim_phase: float = 0.0
var _embedded_panels: Array[Dictionary] = []


func _init() -> void:
	layer = 6


func _ready() -> void:
	layer = 6
	_ensure_strip_ui()
	_strip_panel.visible = false
	_strip_panel.modulate.a = 0.0


func _process(delta: float) -> void:
	step_display(delta)


func step_display(delta: float) -> void:
	_ensure_strip_ui()
	if _active_timer > 0.0:
		_active_timer -= maxf(delta, 0.0)
		_anim_phase += maxf(delta, 0.0) * 14.0
		_strip_panel.visible = true
		_strip_panel.modulate.a = 1.0
		_update_modulation_bars(true)
		if _active_timer <= 0.0:
			_active_timer = 0.0
			_fade_timer = FADE_OUT_DURATION_S
		return

	if _fade_timer > 0.0:
		_fade_timer = maxf(_fade_timer - maxf(delta, 0.0), 0.0)
		_update_modulation_bars(false)
		var alpha := clampf(_fade_timer / FADE_OUT_DURATION_S, 0.0, 1.0)
		_strip_panel.modulate.a = alpha
		if _fade_timer <= 0.0:
			_strip_panel.visible = false


func transmit(
	text: String,
	duration_s: float = 4.5,
	meta: Dictionary = {},
) -> Dictionary:
	_ensure_strip_ui()
	var clean_text := text.strip_edges()
	if clean_text.is_empty():
		hide_strip()
		return {}

	var entry := _build_entry(clean_text, meta)
	_log_entries.append(entry)
	while _log_entries.size() > MAX_LOG_ENTRIES:
		_log_entries.pop_front()

	_unread_count += 1
	unread_count_changed.emit(_unread_count)

	if radio_audio != null:
		var is_pager := (
			str(entry["priority"]) == "emergency"
			or bool(meta.get("pager_alert", false))
		)
		if is_pager:
			radio_audio.play_rescue_pager_alert()
		else:
			radio_audio.play_ptt_squelch(true)

	_apply_entry_to_strip(entry, duration_s)
	_refresh_embedded_panels()
	message_transmitted.emit(entry.duplicate(true))
	return entry.duplicate(true)


func hide_strip() -> void:
	_active_timer = 0.0
	_fade_timer = 0.0
	if _strip_panel != null:
		_strip_panel.visible = false
		_strip_panel.modulate.a = 0.0
	_update_modulation_bars(false)


func is_strip_visible() -> bool:
	return _strip_panel != null and _strip_panel.visible


func get_strip_panel() -> PanelContainer:
	_ensure_strip_ui()
	return _strip_panel


func get_modulation_bars() -> Array[ColorRect]:
	_ensure_strip_ui()
	return _mod_bars


func get_log_entries() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for item in _log_entries:
		out.append(item.duplicate(true))
	return out


func get_unread_count() -> int:
	return _unread_count


func mark_all_read() -> void:
	if _unread_count == 0:
		return
	_unread_count = 0
	_refresh_embedded_panels()
	unread_count_changed.emit(0)


func clear_log() -> void:
	_log_entries.clear()
	_unread_count = 0
	_refresh_embedded_panels()
	unread_count_changed.emit(0)
	log_cleared.emit()


func create_log_panel() -> VBoxContainer:
	var root := VBoxContainer.new()
	root.name = "VhfRadioLogPanel"
	root.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	root.size_flags_vertical = Control.SIZE_EXPAND_FILL
	root.add_theme_constant_override("separation", 8)

	var top_bar := HBoxContainer.new()
	top_bar.name = "RadioLogHeaderRow"
	top_bar.add_theme_constant_override("separation", 8)
	root.add_child(top_bar)

	var unread_lbl := Label.new()
	unread_lbl.name = "RadioUnreadLabel"
	unread_lbl.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	unread_lbl.add_theme_font_size_override("font_size", 13)
	unread_lbl.add_theme_color_override("font_color", Color(0.84, 0.92, 0.98))
	top_bar.add_child(unread_lbl)

	var clear_btn := Button.new()
	clear_btn.name = "ClearRadioLogButton"
	clear_btn.text = "[Clear Log]"
	clear_btn.focus_mode = Control.FOCUS_ALL
	clear_btn.custom_minimum_size = Vector2(96, 28)
	clear_btn.pressed.connect(clear_log)
	top_bar.add_child(clear_btn)

	var scroll := ScrollContainer.new()
	scroll.name = "RadioLogScroll"
	scroll.follow_focus = true
	scroll.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	scroll.custom_minimum_size = Vector2(0, 220)
	root.add_child(scroll)

	var list_box := VBoxContainer.new()
	list_box.name = "RadioLogEntriesBox"
	list_box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	list_box.add_theme_constant_override("separation", 6)
	scroll.add_child(list_box)

	var panel_rec := {
		"root": root,
		"unread_label": unread_lbl,
		"entries_box": list_box,
		"clear_button": clear_btn,
	}
	_embedded_panels.append(panel_rec)
	_populate_log_panel(panel_rec)
	return root


func _build_entry(text: String, meta: Dictionary) -> Dictionary:
	var priority := str(meta.get("priority", "")).strip_edges().to_lower()
	var is_emergency := (
		priority == "emergency"
		or priority == "guard"
		or bool(meta.get("emergency", false))
		or bool(meta.get("guard", false))
	)
	if priority.is_empty():
		var low := text.to_lower()
		if (
			"emergency" in low
			or "mayday" in low
			or "pager" in low
			or "guard" in low
			or "pan-pan" in low
		):
			priority = "emergency"
			is_emergency = true
		elif "caution" in low or "warning" in low or "over-torque" in low:
			priority = "caution"
		else:
			priority = "normal"

	var freq_label := str(meta.get("freq_label", ""))
	if freq_label.is_empty():
		freq_label = FREQ_GUARD if is_emergency else FREQ_OPS

	var sender := str(meta.get("sender", "")).strip_edges().to_upper()
	if sender.is_empty():
		sender = _infer_sender_role(text)

	var time_hhmm := str(meta.get("time_hhmm", "")).strip_edges()
	if time_hhmm.is_empty():
		var hrs := float(meta.get("clock_hours", current_clock_hours))
		time_hhmm = _format_clock_hhmm(hrs)

	var raw_pos: Variant = meta.get("target_pos", Vector3.ZERO)
	var target_pos := raw_pos as Vector3 if raw_pos is Vector3 else Vector3.ZERO
	var has_target := bool(meta.get("has_target", meta.has("target_pos")))
	var target_label := str(meta.get("target_label", meta.get("site_name", sender)))
	var action_id := str(meta.get("action_id", "")).strip_edges()
	var action_label := str(meta.get("action_label", "Respond")).strip_edges()

	var entry_id := _next_entry_id
	_next_entry_id += 1
	return {
		"id": entry_id,
		"time_hhmm": time_hhmm,
		"freq_label": freq_label,
		"sender": sender,
		"text": text,
		"priority": priority,
		"has_target": has_target,
		"target_pos": target_pos,
		"target_label": target_label,
		"action_id": action_id,
		"action_label": action_label,
	}


func _infer_sender_role(text: String) -> String:
	var low := text.to_lower()
	if "medic" in low or "hoist" in low or "patient" in low or "stretcher" in low:
		return "MEDIC"
	if "marshall" in low or "hook" in low or "sling" in low or "steady" in low:
		return "MARSHALLER"
	if "pad" in low or "apron" in low or "refuel" in low or "rig" in low:
		return "PAD CREW"
	if "avalanche" in low or "snowpack" in low or "charge" in low or "blasting" in low:
		return "AVALANCHE"
	if "meteo" in low or "wind" in low or "weather" in low or "visibility" in low:
		return "METEO"
	return "DISPATCH"


static func _format_clock_hhmm(hours_val: float) -> String:
	var wrapped := fposmod(hours_val, 24.0)
	var total_mins := roundi(wrapped * 60.0)
	var hh := (total_mins / 60) % 24
	var mm := total_mins % 60
	return "%02d:%02d" % [hh, mm]


func _apply_entry_to_strip(entry: Dictionary, duration_s: float) -> void:
	_ensure_strip_ui()
	var freq_str := str(entry.get("freq_label", FREQ_OPS))
	var sender_str := str(entry.get("sender", "DISPATCH"))
	var is_emerg := str(entry.get("priority", "normal")) == "emergency"

	_freq_label.text = freq_str
	_freq_label.add_theme_color_override(
		"font_color",
		Color(1.0, 0.44, 0.32) if is_emerg else Color(0.56, 0.90, 0.78),
	)
	_sender_label.text = sender_str
	_apply_sender_badge_style(sender_str, is_emerg)
	_tx_text_label.text = str(entry.get("text", ""))

	if duration_s > 0.0:
		_active_timer = duration_s
		_fade_timer = FADE_OUT_DURATION_S
		_strip_panel.visible = true
		_strip_panel.modulate.a = 1.0
		_update_modulation_bars(true)
	else:
		hide_strip()


func _apply_sender_badge_style(sender_str: String, is_emerg: bool) -> void:
	if _sender_badge == null:
		return
	var badge_color := Color(0.16, 0.34, 0.48, 0.95)
	if is_emerg:
		badge_color = Color(0.68, 0.14, 0.14, 0.96)
	else:
		match sender_str:
			"MARSHALLER":
				badge_color = Color(0.58, 0.38, 0.10, 0.95)
			"MEDIC":
				badge_color = Color(0.60, 0.16, 0.22, 0.95)
			"PAD CREW":
				badge_color = Color(0.18, 0.44, 0.28, 0.95)
			"AVALANCHE":
				badge_color = Color(0.52, 0.26, 0.12, 0.95)
			"METEO":
				badge_color = Color(0.18, 0.38, 0.52, 0.95)
			_:
				badge_color = Color(0.16, 0.30, 0.44, 0.95)

	var sb := StyleBoxFlat.new()
	sb.bg_color = badge_color
	sb.set_corner_radius_all(4)
	sb.set_content_margin_all(4)
	_sender_badge.add_theme_stylebox_override("panel", sb)


func _update_modulation_bars(active: bool) -> void:
	for idx in range(_mod_bars.size()):
		var bar := _mod_bars[idx]
		if bar == null or not is_instance_valid(bar):
			continue
		if not active:
			bar.custom_minimum_size = Vector2(4, 3)
			bar.color = Color(0.45, 0.52, 0.60, 0.45)
			continue
		var wave := 0.5 + 0.5 * sin(_anim_phase + float(idx) * 1.15)
		var sub_wave := 0.5 + 0.5 * cos(_anim_phase * 1.7 - float(idx) * 0.7)
		var level := clampf(0.25 + 0.75 * (wave * 0.65 + sub_wave * 0.35), 0.15, 1.0)
		bar.custom_minimum_size = Vector2(4, roundf(3.0 + level * 13.0))
		bar.color = (
			Color(0.98, 0.76, 0.26, 0.95)
			if level > 0.78
			else Color(0.36, 0.92, 0.64, 0.95)
		)


func _ensure_strip_ui() -> void:
	if _strip_panel != null and is_instance_valid(_strip_panel):
		return

	_strip_panel = PanelContainer.new()
	_strip_panel.name = "TransceiverStrip"
	_strip_panel.anchor_left = 0.0
	_strip_panel.anchor_top = 0.0
	_strip_panel.offset_left = 18.0
	_strip_panel.offset_top = 18.0
	_strip_panel.custom_minimum_size = Vector2(360, 0)
	_strip_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE

	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.05, 0.08, 0.11, 0.88)
	style.border_color = Color(0.30, 0.64, 0.56, 0.85)
	style.set_border_width_all(2)
	style.set_corner_radius_all(6)
	style.set_content_margin_all(10)
	_strip_panel.add_theme_stylebox_override("panel", style)
	add_child(_strip_panel)

	var vbox := VBoxContainer.new()
	vbox.mouse_filter = Control.MOUSE_FILTER_IGNORE
	vbox.add_theme_constant_override("separation", 6)
	_strip_panel.add_child(vbox)

	var header := HBoxContainer.new()
	header.mouse_filter = Control.MOUSE_FILTER_IGNORE
	header.add_theme_constant_override("separation", 8)
	vbox.add_child(header)

	_freq_label = Label.new()
	_freq_label.name = "FreqLabel"
	_freq_label.text = FREQ_OPS
	_freq_label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	_freq_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_freq_label.add_theme_font_size_override("font_size", 12)
	_freq_label.add_theme_color_override("font_color", Color(0.56, 0.90, 0.78))
	header.add_child(_freq_label)

	_sender_badge = PanelContainer.new()
	_sender_badge.name = "SenderRoleBadge"
	_sender_badge.mouse_filter = Control.MOUSE_FILTER_IGNORE
	header.add_child(_sender_badge)

	_sender_label = Label.new()
	_sender_label.name = "SenderRoleLabel"
	_sender_label.text = "DISPATCH"
	_sender_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_sender_label.add_theme_font_size_override("font_size", 11)
	_sender_label.add_theme_color_override("font_color", Color(0.98, 0.98, 0.98))
	_sender_badge.add_child(_sender_label)

	var meter_box := HBoxContainer.new()
	meter_box.name = "ModulationMeter"
	meter_box.custom_minimum_size = Vector2(32, 16)
	meter_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	meter_box.add_theme_constant_override("separation", 2)
	header.add_child(meter_box)

	_mod_bars.clear()
	for i in range(MOD_BAR_COUNT):
		var bar := ColorRect.new()
		bar.name = "ModBar_%d" % i
		bar.custom_minimum_size = Vector2(4, 4)
		bar.size_flags_vertical = Control.SIZE_SHRINK_END
		bar.color = Color(0.36, 0.92, 0.64, 0.95)
		bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
		meter_box.add_child(bar)
		_mod_bars.append(bar)

	_tx_text_label = Label.new()
	_tx_text_label.name = "TransceiverTextLabel"
	_tx_text_label.custom_minimum_size = Vector2(340, 0)
	_tx_text_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_tx_text_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_tx_text_label.add_theme_font_size_override("font_size", 14)
	_tx_text_label.add_theme_color_override("font_color", Color(0.94, 0.97, 0.99))
	vbox.add_child(_tx_text_label)


func _refresh_embedded_panels() -> void:
	var valid_panels: Array[Dictionary] = []
	for rec in _embedded_panels:
		var root_v: Variant = rec.get("root")
		if root_v is Node and is_instance_valid(root_v as Node):
			_populate_log_panel(rec)
			valid_panels.append(rec)
	_embedded_panels = valid_panels


func _populate_log_panel(rec: Dictionary) -> void:
	var unread_lbl := rec.get("unread_label") as Label
	if unread_lbl != null and is_instance_valid(unread_lbl):
		unread_lbl.text = "VHF RADIO LOG (%d unread · %d total)" % [
			_unread_count, _log_entries.size()
		]

	var box := rec.get("entries_box") as VBoxContainer
	if box == null or not is_instance_valid(box):
		return
	var vp := box.get_viewport()
	var focus_owner := vp.gui_get_focus_owner() if vp != null else null
	var had_focus := focus_owner != null and box.is_ancestor_of(focus_owner)
	var saved_name: String = str(focus_owner.name) if had_focus else ""
	var saved_entry_id := int(focus_owner.get_meta("entry_id", -1)) if had_focus else -1

	for child in box.get_children():
		box.remove_child(child)
		child.queue_free()

	if _log_entries.is_empty():
		var empty_lbl := Label.new()
		empty_lbl.name = "RadioEmptyLabel"
		empty_lbl.text = "No VHF transmissions logged this shift."
		empty_lbl.add_theme_font_size_override("font_size", 12)
		empty_lbl.add_theme_color_override("font_color", Color(0.64, 0.70, 0.78))
		box.add_child(empty_lbl)
		if had_focus:
			var clear_btn := rec.get("clear_button") as Button
			if clear_btn != null and is_instance_valid(clear_btn) and clear_btn.is_inside_tree():
				clear_btn.grab_focus()
		return

	# Newest entries first so urgent calls and action buttons are immediately accessible.
	for i in range(_log_entries.size() - 1, -1, -1):
		var entry := _log_entries[i]
		box.add_child(_build_log_entry_row(entry))

	if had_focus:
		_restore_log_panel_focus(box, rec.get("clear_button") as Button, saved_name, saved_entry_id)


func _restore_log_panel_focus(
	box: VBoxContainer,
	clear_btn: Button,
	saved_name: String,
	saved_entry_id: int,
) -> void:
	var exact := box.find_child(saved_name, true, false) as Control
	if exact != null and exact.is_inside_tree() and exact.focus_mode != Control.FOCUS_NONE:
		exact.grab_focus()
		return
	var first_btn: Button = null
	var same_entry_btn: Button = null
	var stack: Array[Node] = [box]
	while not stack.is_empty():
		var cur := stack.pop_back() as Node
		if cur is Button:
			var btn := cur as Button
			if btn.visible and not btn.disabled and btn.focus_mode != Control.FOCUS_NONE:
				if first_btn == null:
					first_btn = btn
				if saved_entry_id >= 0 and int(btn.get_meta("entry_id", -1)) == saved_entry_id:
					same_entry_btn = btn
					break
		for ch in cur.get_children():
			stack.append(ch)
	var target: Control = same_entry_btn if same_entry_btn != null else first_btn
	if target == null:
		target = clear_btn
	if target != null and is_instance_valid(target) and target.is_inside_tree():
		target.grab_focus()


func _build_log_entry_row(entry: Dictionary) -> PanelContainer:
	var entry_id := int(entry.get("id", 0))
	var row_panel := PanelContainer.new()
	row_panel.name = "RadioEntry_%d" % entry_id
	var is_emerg := str(entry.get("priority", "normal")) == "emergency"

	var sb := StyleBoxFlat.new()
	sb.bg_color = (
		Color(0.20, 0.08, 0.08, 0.90) if is_emerg else Color(0.08, 0.12, 0.16, 0.88)
	)
	sb.border_color = (
		Color(0.95, 0.36, 0.24, 0.85) if is_emerg else Color(0.28, 0.42, 0.52, 0.70)
	)
	sb.set_border_width_all(1)
	sb.set_corner_radius_all(5)
	sb.set_content_margin_all(7)
	row_panel.add_theme_stylebox_override("panel", sb)

	var vbox := VBoxContainer.new()
	vbox.add_theme_constant_override("separation", 4)
	row_panel.add_child(vbox)

	var meta_lbl := Label.new()
	meta_lbl.name = "RadioMeta_%d" % entry_id
	meta_lbl.text = "[%s] %s · %s" % [
		str(entry.get("time_hhmm", "00:00")),
		str(entry.get("sender", "DISPATCH")),
		str(entry.get("freq_label", FREQ_OPS)),
	]
	meta_lbl.add_theme_font_size_override("font_size", 11)
	meta_lbl.add_theme_color_override(
		"font_color",
		Color(1.0, 0.62, 0.46) if is_emerg else Color(0.62, 0.86, 0.80),
	)
	vbox.add_child(meta_lbl)

	var body_lbl := Label.new()
	body_lbl.name = "RadioText_%d" % entry_id
	body_lbl.text = str(entry.get("text", ""))
	body_lbl.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	body_lbl.add_theme_font_size_override("font_size", 13)
	body_lbl.add_theme_color_override("font_color", Color(0.92, 0.95, 0.98))
	vbox.add_child(body_lbl)

	var has_target := bool(entry.get("has_target", false))
	var action_id := str(entry.get("action_id", ""))
	if has_target or not action_id.is_empty():
		var action_row := HBoxContainer.new()
		action_row.add_theme_constant_override("separation", 6)
		vbox.add_child(action_row)

		if has_target:
			var pin_btn := Button.new()
			pin_btn.name = "PinNavBtn_%d" % entry_id
			pin_btn.text = "[Pin to Nav]"
			pin_btn.focus_mode = Control.FOCUS_ALL
			pin_btn.set_meta("entry_id", entry_id)
			var tpos: Vector3 = entry.get("target_pos", Vector3.ZERO)
			var tlabel := str(entry.get("target_label", entry.get("sender", "Radio Site")))
			pin_btn.pressed.connect(func() -> void: nav_pin_requested.emit(tpos, tlabel))
			action_row.add_child(pin_btn)

		if not action_id.is_empty():
			var resp_btn := Button.new()
			resp_btn.name = "RespondBtn_%d" % entry_id
			var act_lbl := str(entry.get("action_label", "Respond"))
			resp_btn.text = "[%s]" % act_lbl
			resp_btn.focus_mode = Control.FOCUS_ALL
			resp_btn.set_meta("entry_id", entry_id)
			var entry_copy := entry.duplicate(true)
			resp_btn.pressed.connect(
				func() -> void: radio_action_requested.emit(action_id, entry_copy)
			)
			action_row.add_child(resp_btn)

	return row_panel
