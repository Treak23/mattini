class_name LandmarkLabels
extends Control
## Screen-space overlay projecting named peaks, passes, huts, stations, and heliports in front
## of the active Camera3D with distance culling and pill collision avoidance (1.1.0).
##
## Starts hidden (`visible = false`); `toggle()` switches visibility (`L` key in main.gd).

const PEAK_PASS_MAX_DIST_M := 25000.0
const LOCAL_MAX_DIST_M := 8000.0
const PILL_PADDING := Vector2(8.0, 3.0)
const COLLISION_MARGIN := 4.0
const LABEL_OFFSET_Y := 10.0
const FONT_SIZE := 13
const OUTLINE_SIZE := 3

## Landmark dictionaries: [{"elevation_m": int, "kind": String, "local": Vector3, "name": String}].
var landmarks: Array = []
## Optional explicit Camera3D; falls back to the viewport's active Camera3D when null.
var camera: Camera3D = null
## Labels placed during the most recent update (read-only inspection for tests).
var placed_labels: Array = []

var _pill_style: StyleBoxFlat


func _init() -> void:
	visible = false
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_pill_style = StyleBoxFlat.new()
	_pill_style.bg_color = Color(0.07, 0.08, 0.11, 0.72)
	_pill_style.border_color = Color(0.95, 0.96, 0.98, 0.35)
	_pill_style.set_border_width_all(1)
	_pill_style.set_corner_radius_all(8)


func _ready() -> void:
	set_anchors_preset(Control.PRESET_FULL_RECT)


func _process(_delta: float) -> void:
	if visible:
		update_labels()


## Toggles overlay visibility and refreshes projected labels when shown.
func toggle() -> void:
	visible = not visible
	if visible:
		update_labels()
	else:
		placed_labels.clear()
		queue_redraw()


## Sets [member landmarks] and refreshes if visible.
func set_landmarks(items: Array) -> void:
	landmarks = items
	if visible:
		update_labels()


## Maximum display distance in metres for a landmark [param kind].
static func max_distance_for_kind(kind: String) -> float:
	if kind == "peak" or kind == "pass":
		return PEAK_PASS_MAX_DIST_M
	return LOCAL_MAX_DIST_M


## Formats a landmark dictionary as "Name · 4478 m".
static func format_label(landmark: Dictionary) -> String:
	return "%s · %d m" % [landmark["name"], int(landmark["elevation_m"])]


## Recomputes visible, distance-culled, collision-avoided screen labels from the active camera.
func update_labels() -> void:
	placed_labels.clear()
	if not visible or landmarks.is_empty():
		queue_redraw()
		return
	var cam := _resolve_camera()
	if cam == null:
		queue_redraw()
		return
	var vp_size := _viewport_size()
	if vp_size.x <= 0.0 or vp_size.y <= 0.0:
		queue_redraw()
		return
	var font := _label_font()
	var candidates := _collect_candidates(cam, vp_size, font)
	candidates.sort_custom(_compare_candidates)
	var occupied: Array[Rect2] = []
	for item: Dictionary in candidates:
		var padded: Rect2 = item["rect"].grow(COLLISION_MARGIN)
		var overlaps := false
		for existing: Rect2 in occupied:
			if padded.intersects(existing):
				overlaps = true
				break
		if not overlaps:
			occupied.append(padded)
			placed_labels.append(item)
	queue_redraw()


func _collect_candidates(cam: Camera3D, vp_size: Vector2, font: Font) -> Array:
	var candidates := []
	var cam_pos := cam.global_position
	for lm: Dictionary in landmarks:
		var world_pos: Vector3 = lm["local"]
		if cam.is_position_behind(world_pos):
			continue
		var dist := cam_pos.distance_to(world_pos)
		var kind: String = lm["kind"]
		if dist > max_distance_for_kind(kind):
			continue
		var screen_pos := cam.unproject_position(world_pos)
		var text := format_label(lm)
		var text_size := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, FONT_SIZE)
		var box_size := text_size + PILL_PADDING * 2.0
		var top_left := Vector2(
			screen_pos.x - box_size.x * 0.5,
			screen_pos.y - box_size.y - LABEL_OFFSET_Y,
		)
		var rect := Rect2(top_left, box_size)
		if (
			rect.position.x < 2.0
			or rect.end.x > vp_size.x - 2.0
			or rect.position.y < 2.0
			or rect.end.y > vp_size.y - 2.0
		):
			continue
		(
			candidates
			. append(
				{
					"name": lm["name"],
					"kind": kind,
					"elevation_m": int(lm["elevation_m"]),
					"text": text,
					"screen_pos": screen_pos,
					"rect": rect,
					"distance_m": dist,
				}
			)
		)
	return candidates


static func _compare_candidates(a: Dictionary, b: Dictionary) -> bool:
	var da: float = a["distance_m"]
	var db: float = b["distance_m"]
	if not is_equal_approx(da, db):
		return da < db
	var ea: int = a["elevation_m"]
	var eb: int = b["elevation_m"]
	if ea != eb:
		return ea > eb
	return String(a["name"]) < String(b["name"])


func _draw() -> void:
	if not visible or placed_labels.is_empty():
		return
	var font := _label_font()
	var ascent := font.get_ascent(FONT_SIZE)
	for item: Dictionary in placed_labels:
		var rect: Rect2 = item["rect"]
		var anchor: Vector2 = item["screen_pos"]
		draw_line(
			anchor,
			Vector2(anchor.x, rect.end.y),
			Color(1.0, 1.0, 1.0, 0.55),
			1.0,
		)
		draw_circle(anchor, 2.5, Color(1.0, 1.0, 1.0, 0.9))
		draw_style_box(_pill_style, rect)
		var text_pos := Vector2(
			rect.position.x + PILL_PADDING.x,
			rect.position.y + PILL_PADDING.y + ascent,
		)
		draw_string_outline(
			font,
			text_pos,
			item["text"],
			HORIZONTAL_ALIGNMENT_LEFT,
			-1,
			FONT_SIZE,
			OUTLINE_SIZE,
			Color(0.0, 0.0, 0.0, 0.9),
		)
		draw_string(
			font,
			text_pos,
			item["text"],
			HORIZONTAL_ALIGNMENT_LEFT,
			-1,
			FONT_SIZE,
			Color(1.0, 1.0, 1.0, 0.96),
		)


func _resolve_camera() -> Camera3D:
	if camera != null:
		return camera
	var vp := get_viewport()
	return vp.get_camera_3d() if vp != null else null


func _viewport_size() -> Vector2:
	var vp := get_viewport()
	if vp != null:
		var visible_size := vp.get_visible_rect().size
		if visible_size.x > 0.0 and visible_size.y > 0.0:
			return visible_size
	return size


func _label_font() -> Font:
	var font := get_theme_default_font()
	return font if font != null else ThemeDB.fallback_font
