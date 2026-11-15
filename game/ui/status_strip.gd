class_name StatusStrip
extends VBoxContainer

## The status strip (RFC 0018 H2, #1085): a row of the pool panel, local body
## only (D-SELF), with one entry per state the body is in. An entry shows its name
## and its remaining turns where it has them, and expands to what it does and what
## caused it. A short callout under the rows announces a state beginning and a
## streak ending.
##
## Expansion is by hover or the `status_menu` key on a desktop, and by a tap on a
## touch screen through `TouchStatusTap`, since `TouchControls` takes every touch
## first. A row's `pressed` is never connected: a desktop click also fires the
## polled strike action. Only one entry is open at a time: a hover wins over the
## pinned one while it lasts. An open entry's detail takes the callout's place
## until it closes, so the strip never grows past the docked battle bar's top on a
## desktop (`test_status_strip.gd`).
##
## Built in code, a fixed pool of `STATUS_MAX_ENTRIES` rows made once so their
## hover signals stay wired. Every row stylebox is empty, so a row's text always
## sits on the panel's `GROUND_PANEL`, the one ground the pool hues are
## contrast-pinned on; a regen row draws in its pool's hue, every other in ink.

## Emitted when a row, the detail, "+N more" or the callout shows or hides, so the
## panel can shrink its box back to the new minimum.
signal layout_changed

const ROW_FONT_COLORS := [
	"font_color",
	"font_hover_color",
	"font_pressed_color",
	"font_focus_color",
	"font_hover_pressed_color",
	"font_disabled_color",
]
const ROW_STYLEBOXES := ["normal", "hover", "pressed", "focus", "disabled", "hover_pressed"]

var _rows: Array[Button] = []
var _details: Array[Label] = []
var _more: Label = null
var _callout: Label = null
var _shown: Array[Dictionary] = []
var _hidden := 0
## The ids last refreshed, or null before the first refresh (the silent baseline).
var _prev_ids: Variant = null
var _callout_until_ms := 0
## Whether the callout's time is still running, whatever an open detail hides.
var _callout_live := false
## Each row's last drawn hue, so the theme is written only on a change.
var _row_hues: Array[Color] = []
## Entry ids: the one a tap or the key opened, and the one under the mouse.
var _pinned := ""
var _hover := ""


func _init() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_theme_constant_override("separation", UITokens.SPACE_1)
	visible = false
	for index: int in UITokens.STATUS_MAX_ENTRIES:
		_rows.append(_build_row(index))
		_row_hues.append(Color.TRANSPARENT)
		_details.append(_caption(UITokens.INK_MUTED, UITokens.STATUS_DETAIL_LINES))
	_more = _caption(UITokens.INK_MUTED, 1)
	_callout = _caption(UITokens.ACCENT, 2)


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("status_menu") and not _shown.is_empty():
		cycle()
		get_viewport().set_input_as_handled()


## Reads the body's entries through `StatusFeed.view_for` and writes the rows,
## then diffs the ids for a callout. `now_ms` is presentation wall-clock, passed in
## so a suite can step it.
func refresh(player: PlayerActor, now_ms: int) -> void:
	if player == null:
		return
	var all := StatusReadout.entries(player, StatusFeed.view_for(player))
	_shown = StatusReadout.shown(all)
	_hidden = all.size() - _shown.size()
	var ids: Array = []
	for entry: Dictionary in all:
		ids.append(entry["id"])
	var lines := StatusReadout.callouts(_prev_ids, all)
	_prev_ids = ids
	if not lines.is_empty():
		_callout.text = "\n".join(lines.slice(0, 2))
		_callout_until_ms = now_ms + UITokens.CALLOUT_MS
	if not _shown_ids().has(_pinned):
		_pinned = ""
	if not _shown_ids().has(_hover):
		_hover = ""
	var before := _layout_key()
	for index: int in _rows.size():
		var row := _rows[index]
		row.visible = index < _shown.size()
		if row.visible:
			var entry := _shown[index]
			row.text = StatusReadout.row_text(entry)
			var hue: Color = entry["hue"]
			if _row_hues[index] != hue:
				_row_hues[index] = hue
				for color: String in ROW_FONT_COLORS:
					row.add_theme_color_override(color, hue)
	_more.visible = _hidden > 0
	_more.text = StatusReadout.more_text(_hidden)
	_callout_live = now_ms < _callout_until_ms
	_apply_details()
	if _layout_key() != before:
		layout_changed.emit()


func entry_keys() -> Array[String]:
	var keys: Array[String] = []
	for entry: Dictionary in _shown:
		keys.append(str(entry["key"]))
	return keys


func entry_text(index: int) -> String:
	return _rows[index].text if index < _shown.size() else ""


## The detail line under entry `index`, or "" while it is collapsed.
func detail_text(index: int) -> String:
	var label := _details[index]
	return label.text if index < _shown.size() and label.visible else ""


func entry_color(index: int) -> Color:
	return _rows[index].get_theme_color("font_color")


func more_text() -> String:
	return _more.text if _more.visible else ""


func callout_text() -> String:
	return _callout.text if _callout.visible else ""


## The key of the entry a tap or the key opened, or "".
func pinned_key() -> String:
	for entry: Dictionary in _shown:
		if entry["id"] == _pinned:
			return str(entry["key"])
	return ""


## Opens entry `index`, or closes it when it is the open one.
func toggle(index: int) -> void:
	if index < 0 or index >= _shown.size():
		return
	var id := str(_shown[index]["id"])
	_pinned = "" if _pinned == id else id
	_apply_details()


## The key's step: opens the first entry, then each next, then collapses.
func cycle() -> void:
	if _shown.is_empty():
		_pinned = ""
		return
	var at := _shown_ids().find(_pinned)
	_pinned = "" if at + 1 >= _shown.size() else str(_shown[at + 1]["id"])
	_apply_details()


## The visible entry under `global_point`, or -1.
func entry_at(global_point: Vector2) -> int:
	if not is_visible_in_tree():
		return -1
	for index: int in _shown.size():
		if entry_rect(index).has_point(global_point):
			return index
	return -1


## Row `index`'s rect in viewport space, scaled: `get_global_rect` leaves the size
## unscaled, and the panel scales up to 2.0 on a phone (`PoolPanel.panel_rect`).
func entry_rect(index: int) -> Rect2:
	var row := _rows[index]
	return Rect2(row.global_position, row.size * row.get_global_transform().get_scale())


func _apply_details() -> void:
	var before := _layout_key()
	var open := _hover if not _hover.is_empty() else _pinned
	for index: int in _details.size():
		var label := _details[index]
		var shows: bool = index < _shown.size() and _shown[index]["id"] == open
		label.visible = shows
		if shows:
			label.text = str(_shown[index]["detail"])
	_callout.visible = _callout_live and open.is_empty()
	visible = not _shown.is_empty() or _callout.visible
	if _layout_key() != before:
		layout_changed.emit()


func _shown_ids() -> Array:
	var ids: Array = []
	for entry: Dictionary in _shown:
		ids.append(entry["id"])
	return ids


func _layout_key() -> Array:
	var key: Array = [visible, _more.visible, _callout.visible, _callout.text]
	for index: int in _rows.size():
		key.append(_rows[index].visible)
		key.append(_details[index].visible)
	return key


func _on_hover(index: int, entered: bool) -> void:
	if index >= _shown.size():
		return
	var id := str(_shown[index]["id"])
	if entered:
		_hover = id
	elif _hover == id:
		_hover = ""
	_apply_details()


func _build_row(index: int) -> Button:
	var row := Button.new()
	row.name = "Entry%d" % index
	row.flat = true
	row.focus_mode = Control.FOCUS_NONE
	row.mouse_filter = Control.MOUSE_FILTER_PASS
	row.clip_text = true
	row.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	row.alignment = HORIZONTAL_ALIGNMENT_LEFT
	row.custom_minimum_size = Vector2(_inner_width(), UITokens.STATUS_ROW_HEIGHT)
	row.add_theme_font_size_override("font_size", UITokens.FONT_CAPTION)
	var empty := StyleBoxEmpty.new()
	for style: String in ROW_STYLEBOXES:
		row.add_theme_stylebox_override(style, empty)
	row.visible = false
	row.mouse_entered.connect(_on_hover.bind(index, true))
	row.mouse_exited.connect(_on_hover.bind(index, false))
	add_child(row)
	return row


func _caption(color: Color, lines: int) -> Label:
	var label := Label.new()
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.max_lines_visible = lines
	label.custom_minimum_size.x = _inner_width()
	label.add_theme_font_size_override("font_size", UITokens.FONT_CAPTION)
	label.add_theme_color_override("font_color", color)
	label.visible = false
	add_child(label)
	return label


func _inner_width() -> float:
	return UITokens.PANEL_POOLS.x - UITokens.SPACE_2 * 2.0
