class_name StatusList
extends Panel

## The status strip's open list (RFC 0018 H2, #1085, operator resolution R8): every
## state the body is in, one per line, most urgent first, "name, turns left" each,
## the opened entry adding its "what it does and what caused it" line under itself.
## An overlay inside the pool panel's own column, drawn over the skill row and the
## strip's rows while open, never past the docked battle bar or the viewport. With touch
## controls shown and no room above them in the column, `PoolPanel.list_slot` moves it to
## the free middle or a control-free run of the column (round 3), so it never draws over
## the stick, the D-pad or an action button.
##
## A view over data the strip pushes, not a scene: `StatusStrip` hands it the
## ordered entries and `PoolPanel` hands it its extent. It is its own clip and its own
## scroller. A touch drag never reaches a GUI node (`TouchControls` takes every
## touch), so `TouchStatusTap` drives `scroll_by`, and the wheel is handled in
## `_gui_input`. The root takes the mouse; its children ignore it, so one rect is the
## one hit test.

## A press on a line (its index), the header (`HEADER`) or blank space (`BLANK`).
signal selected(hit: int)

const HEADER := -2
const BLANK := -1
## One wheel notch, in panel pixels.
const WHEEL_STEP_PX := 28.0
const THUMB_WIDTH_PX := 3.0

var _ids: Array[String] = []
var _open_id := ""
var _scroll := 0.0
var _content_height := 0.0
var _header: Label = null
var _lines: Array[Label] = []
var _line_tops: Array[float] = []
var _detail: Label = null
var _thumb: ColorRect = null
var _inner: Control = null
var _entries: Array = []
## Whether the panel last handed the list a placement it fits in (round 3).
var _has_slot := true


func _init() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	clip_contents = true
	visible = false
	var ground := StyleBoxFlat.new()
	# Opaque (R2′): nothing under the open list, a summary line included, shows through.
	ground.bg_color = UITokens.GROUND_PANEL_SOLID
	ground.set_border_width_all(1)
	ground.border_color = UITokens.INK_MUTED
	add_theme_stylebox_override("panel", ground)
	size = Vector2(UITokens.PANEL_POOLS.x, 0.0)
	_inner = Control.new()
	_inner.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_inner)
	_header = _label(UITokens.INK_MUTED)
	_detail = _label(UITokens.INK_MUTED)
	_detail.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_detail.clip_text = false
	_detail.text_overrun_behavior = TextServer.OVERRUN_NO_TRIMMING
	_detail.max_lines_visible = UITokens.STATUS_DETAIL_LINES
	_detail.visible = false
	_thumb = ColorRect.new()
	_thumb.color = UITokens.INK_MUTED
	_thumb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_thumb.visible = false
	add_child(_thumb)


func _gui_input(event: InputEvent) -> void:
	if not event is InputEventMouseButton:
		return
	var press := event as InputEventMouseButton
	if not press.pressed:
		return
	if press.button_index == MOUSE_BUTTON_WHEEL_UP:
		scroll_by(-WHEEL_STEP_PX * _scale())
		accept_event()
	elif press.button_index == MOUSE_BUTTON_WHEEL_DOWN:
		scroll_by(WHEEL_STEP_PX * _scale())
		accept_event()
	elif press.button_index == MOUSE_BUTTON_LEFT:
		selected.emit(_hit_local(press.position))
		accept_event()


## Writes the lines: `ordered` is `StatusReadout.urgent`'s output and `open_id` the entry
## whose detail shows under its line ("" for none). Cheap when nothing changed.
func set_entries(ordered: Array, open_id: String) -> void:
	_entries = ordered
	var ids: Array[String] = []
	for entry: Dictionary in ordered:
		ids.append(str(entry["id"]))
	_ids = ids
	_open_id = open_id if ids.has(open_id) else ""
	_header.text = StatusReadout.list_header(ordered.size())
	while _lines.size() < ordered.size():
		_lines.append(_label(UITokens.INK))
	for index: int in _lines.size():
		var line := _lines[index]
		line.visible = index < ordered.size()
		if line.visible:
			var entry: Dictionary = ordered[index]
			line.text = StatusReadout.row_text(entry)
			line.add_theme_color_override("font_color", entry["hue"])
	_layout()


## Places the list, in the panel's own units: its corner at (`left_px`, `top_px`), its height
## the content, but at least `cover_px` (in the column, the panel's lower region, so no row
## peeks out beneath a short list; 0 for an overlay placement) and at most `room_px`. A room
## under one list line is no placement (round 3): an open list closes, and `open` refuses.
func set_extent(top_px: float, room_px: float, cover_px: float, left_px := 0.0) -> void:
	position = Vector2(left_px, top_px)
	_has_slot = room_px >= UITokens.STATUS_COMPACT_UNIT_PX
	var wanted := maxf(0.0, minf(room_px, maxf(_content_height, cover_px)))
	if not is_equal_approx(size.y, wanted):
		size = Vector2(UITokens.PANEL_POOLS.x, wanted)
	_layout()
	if visible and not _has_slot:
		selected.emit(BLANK)


## Shows the list, or returns false and does nothing while it has no placement.
func open() -> bool:
	if not _has_slot:
		return false
	if not visible:
		_scroll = 0.0
	visible = true
	_layout()
	return true


func close() -> void:
	visible = false
	_scroll = 0.0


func is_open() -> bool:
	return visible


## Scrolls by `screen_px` (viewport pixels, divided by the panel scale), clamped.
func scroll_by(screen_px: float) -> void:
	_scroll = clampf(_scroll + screen_px / _scale(), 0.0, scroll_max())
	_layout()


## How far the content can scroll, in panel pixels: zero when it all fits.
func scroll_max() -> float:
	return maxf(0.0, _content_height - size.y)


## Scrolls so line `index` (and its detail, when it is the open one) lies inside the list.
func reveal(index: int) -> void:
	if index < 0 or index >= _line_tops.size():
		return
	var top := _line_tops[index]
	var bottom := top + UITokens.STATUS_COMPACT_ROW_HEIGHT
	if _ids[index] == _open_id:
		bottom += UITokens.SPACE_1 + _detail_height()
	if top < _scroll:
		_scroll = top
	elif bottom > _scroll + size.y:
		_scroll = bottom - size.y
	_scroll = clampf(_scroll, 0.0, scroll_max())
	_layout()


## The ids of the entries, in line order.
func line_ids() -> Array:
	return _ids.duplicate()


## The ids whose whole line lies inside the list's rect right now.
func visible_line_ids() -> Array:
	var shown: Array = []
	var bounds := list_rect().grow(1.0)
	for index: int in _ids.size():
		if bounds.encloses(line_rect(index)):
			shown.append(_ids[index])
	return shown


## Line `index`'s rect in viewport space, scaled like `StatusStrip.entry_rect`.
func line_rect(index: int) -> Rect2:
	var line := _lines[index]
	return Rect2(line.global_position, line.size * line.get_global_transform().get_scale())


## The list's rect in viewport space, scaled.
func list_rect() -> Rect2:
	return Rect2(global_position, size * get_global_transform().get_scale())


## What `global_point` (viewport space) hits: `HEADER`, `BLANK`, or a line index.
func line_at(global_point: Vector2) -> int:
	var scale := _scale()
	return _hit_local((global_point - global_position) / scale)


func _hit_local(local: Vector2) -> int:
	var y := local.y + _scroll
	if y >= _header.position.y and y < _header.position.y + _header.size.y:
		return HEADER
	for index: int in _line_tops.size():
		if y >= _line_tops[index] and y < _line_tops[index] + UITokens.STATUS_COMPACT_ROW_HEIGHT:
			return index
	return BLANK


func _detail_height() -> float:
	return UITokens.STATUS_DETAIL_LINES * UITokens.STATUS_CAPTION_LINE_PX


func _layout() -> void:
	var width := UITokens.PANEL_POOLS.x - UITokens.SPACE_2 * 2.0
	var y := UITokens.SPACE_2
	_header.position = Vector2(UITokens.SPACE_2, y)
	_header.size = Vector2(width, UITokens.STATUS_COMPACT_ROW_HEIGHT)
	y += UITokens.STATUS_COMPACT_ROW_HEIGHT + UITokens.SPACE_1
	_line_tops.clear()
	_detail.visible = false
	for index: int in _ids.size():
		var line := _lines[index]
		line.position = Vector2(UITokens.SPACE_2, y)
		line.size = Vector2(width, UITokens.STATUS_COMPACT_ROW_HEIGHT)
		_line_tops.append(y)
		y += UITokens.STATUS_COMPACT_ROW_HEIGHT + UITokens.SPACE_1
		if _ids[index] == _open_id:
			_detail.visible = true
			_detail.text = str(_entries[index]["detail"])
			_detail.position = Vector2(UITokens.SPACE_2, y)
			_detail.size = Vector2(width, _detail_height())
			y += _detail_height() + UITokens.SPACE_1
	_content_height = y - UITokens.SPACE_1 + UITokens.SPACE_2
	_scroll = clampf(_scroll, 0.0, scroll_max())
	_inner.position = Vector2(0.0, -_scroll)
	_thumb.visible = scroll_max() > 0.0
	if _thumb.visible:
		var track := size.y
		var thumb_h := maxf(UITokens.STATUS_COMPACT_ROW_HEIGHT, track * track / _content_height)
		var travel := track - thumb_h
		_thumb.size = Vector2(THUMB_WIDTH_PX, thumb_h)
		_thumb.position = Vector2(size.x - THUMB_WIDTH_PX - 1.0, travel * _scroll / scroll_max())


func _scale() -> float:
	var scale := get_global_transform().get_scale().x
	return scale if scale > 0.0 else 1.0


func _label(color: Color) -> Label:
	var label := Label.new()
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	label.clip_text = true
	label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	label.add_theme_font_size_override("font_size", UITokens.FONT_CAPTION)
	label.add_theme_color_override("font_color", color)
	_inner.add_child(label)
	return label
