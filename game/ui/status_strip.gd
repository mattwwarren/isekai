class_name StatusStrip
extends VBoxContainer

## The status strip (RFC 0018 H2, #1085): a row of the pool panel, local body
## only (D-SELF), with one entry per state the body is in. An entry shows its name
## and its remaining turns where it has them, and expands to what it does and what
## caused it. A short callout under the rows announces a state beginning and a
## streak ending.
##
## It takes the room the panel hands it (`set_room`) and never rescales the panel
## (R-FIT). Three forms, chosen by `StatusReadout.fit`: the FULL form (four 30 px
## rows, each opening an inline detail), the COMPACT form (single-line 24 px rows, as
## many as fit, and a "+N more" line) and the SUMMARY form (one line, the most urgent
## name and "+N more", when even one row and that line do not fit). "+N more", the
## summary line, and a tap or the key on a compact row open the `StatusList`, an
## overlay that lists every entry.
##
## Expansion is by hover or the `status_menu` key on a desktop, and by a tap on a
## touch screen through `TouchStatusTap`, since `TouchControls` takes every touch
## first. An entry row's `pressed` is never connected: a desktop click also fires the
## polled strike action. The `More` and `Summary` buttons are the exception, made safe
## by `swallows_press`. Only one thing is open at a time: an inline detail or the list.
## An open detail or list takes the callout's place until it closes.
##
## Built in code, a fixed pool of `STATUS_MAX_ENTRIES` rows made once so their hover
## signals stay wired. Every row stylebox is empty, so a row's text always sits on the
## panel's `GROUND_PANEL`, the one ground the pool hues are contrast-pinned on; a regen
## row draws in its pool's hue, every other in ink.

## Emitted when a row, the detail, "+N more" or the callout shows or hides, so the
## panel can shrink its box back to the new minimum.
signal layout_changed

const FORM_FULL := 0
const FORM_COMPACT := 1
const FORM_SUMMARY := 2
## `target_at` results other than an entry index.
const TARGET_NONE := -1
const TARGET_MORE := -2
const TARGET_LIST := -3
## What `pinned_key` reads while the list is open with no entry open.
const MORE_KEY := "more"
const MORE_NAME := "More"
const SUMMARY_NAME := "Summary"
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
var _more: Button = null
var _summary: Button = null
var _callout: Label = null
var _list: StatusList = null
var _room := UITokens.STATUS_STRIP_MAX_HEIGHT
var _form := FORM_FULL
## Every entry in strip order, the ones with a row, and how many have none.
var _all: Array[Dictionary] = []
var _shown: Array[Dictionary] = []
var _hidden := 0
## Entry id -> the counter value when the strip first saw it (the "newest" in `urgent`).
var _seen: Dictionary = {}
var _seen_counter := 0
## The ids last refreshed, or null before the first refresh (the silent baseline).
var _prev_ids: Variant = null
var _callout_until_ms := 0
## Whether the callout's time is still running, whatever an open detail hides.
var _callout_live := false
var _callout_lines := ""
## Each row's last drawn hue, so the theme is written only on a change.
var _row_hues: Array[Color] = []
## Entry ids: the one a tap or the key opened inline, and the one under the mouse.
var _pinned := ""
var _hover := ""
## The list: whether it is open, the entry open inside it ("" for none), and whether a
## pointer press opened it (only then does the pointer leaving close it).
var _list_open := false
var _list_entry := ""
var _list_by_pointer := false


func _init() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_theme_constant_override("separation", UITokens.SPACE_1)
	visible = false
	for index: int in UITokens.STATUS_MAX_ENTRIES:
		_rows.append(_build_row(index))
		_row_hues.append(Color.TRANSPARENT)
		_details.append(_caption(UITokens.INK_MUTED, UITokens.STATUS_DETAIL_LINES))
	_more = _build_line(MORE_NAME)
	_summary = _build_line(SUMMARY_NAME)
	_callout = _caption(UITokens.ACCENT, UITokens.STATUS_DETAIL_LINES)


func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("status_menu") and not _all.is_empty():
		cycle()
		get_viewport().set_input_as_handled()
	elif _list_open and event is InputEventKey:
		var key := event as InputEventKey
		if key.pressed and key.keycode == KEY_ESCAPE:
			_close_list()
			get_viewport().set_input_as_handled()


## True only for the `More` button, the `Summary` button or a `StatusList` as `hovered`,
## while a mouse-button event bound to `action` is held. A keyboard-bound press never
## counts. It repeats the loop of `SkillRow.swallows_press`, which is not edited here.
static func swallows_press(action: StringName, hovered: Control) -> bool:
	if hovered == null:
		return false
	var is_line := (
		hovered is Button
		and hovered.get_parent() is StatusStrip
		and (hovered.name == MORE_NAME or hovered.name == SUMMARY_NAME)
	)
	if not is_line and not hovered is StatusList:
		return false
	for event: InputEvent in InputMap.action_get_events(action):
		if event is InputEventMouseButton:
			if Input.is_mouse_button_pressed((event as InputEventMouseButton).button_index):
				return true
	return false


## Hands the strip the panel's `StatusList` (the strip does not own it).
func attach_list(list: StatusList) -> void:
	_list = list
	_list.selected.connect(_on_list_selected)
	_list.mouse_exited.connect(_on_list_exited)


func list() -> StatusList:
	return _list


## The room, in panel pixels, the panel measured for the strip. Re-applies the layout.
func set_room(room: float) -> void:
	if is_equal_approx(room, _room):
		return
	_room = room
	_layout_forms()


func form() -> int:
	return _form


## Reads the body's entries through `StatusFeed.view_for` and writes the rows,
## then diffs the ids for a callout. `now_ms` is presentation wall-clock, passed in
## so a suite can step it.
func refresh(player: PlayerActor, now_ms: int) -> void:
	if player == null:
		return
	_all = StatusReadout.entries(player, StatusFeed.view_for(player))
	var ids: Array = []
	for entry: Dictionary in _all:
		ids.append(entry["id"])
	_stamp_seen(ids)
	var lines := StatusReadout.callouts(_prev_ids, _all)
	_prev_ids = ids
	if not lines.is_empty():
		_callout_lines = "\n".join(lines.slice(0, 2))
		_callout_until_ms = now_ms + UITokens.CALLOUT_MS
	_callout_live = now_ms < _callout_until_ms
	if not ids.has(_pinned):
		_pinned = ""
	if not ids.has(_hover):
		_hover = ""
	if not ids.has(_list_entry):
		_list_entry = ""
	if _all.is_empty() and _list_open:
		_close_list()
	_layout_forms()


func entry_keys() -> Array[String]:
	var keys: Array[String] = []
	for entry: Dictionary in _shown:
		keys.append(str(entry["key"]))
	return keys


func entry_text(index: int) -> String:
	return _rows[index].text if index < _shown.size() else ""


## The inline detail under entry `index`, or "" while it is collapsed.
func detail_text(index: int) -> String:
	var label := _details[index]
	return label.text if index < _shown.size() and label.visible else ""


func entry_color(index: int) -> Color:
	return _rows[index].get_theme_color("font_color")


## "+N more" while it shows, else "".
func more_text() -> String:
	return _more.text if _more.visible else ""


func callout_text() -> String:
	if _summary.visible and _callout_showing():
		return _callout_lines
	return _callout.text if _callout.visible else ""


## The key of the entry a tap or the key opened, `MORE_KEY` while the list is open with
## no entry open, or "".
func pinned_key() -> String:
	if _list_open:
		for entry: Dictionary in _all:
			if entry["id"] == _list_entry:
				return str(entry["key"])
		return MORE_KEY
	for entry: Dictionary in _shown:
		if entry["id"] == _pinned:
			return str(entry["key"])
	return ""


## Opens entry `index`, or closes it when it is the open one.
func toggle(index: int) -> void:
	if index < 0 or index >= _shown.size():
		return
	_close_list()
	var id := str(_shown[index]["id"])
	_pinned = "" if _pinned == id else id
	_layout_forms()


## The key's step. Full form: opens the first entry, then each next, then the list when
## entries are hidden, then collapses. Compact and summary forms: opens the list at the
## most urgent entry, steps down its order, and closes after the last.
func cycle() -> void:
	if _all.is_empty():
		_pinned = ""
		_close_list()
		return
	if _form == FORM_FULL and not _list_open:
		var at := _shown_ids().find(_pinned)
		if at + 1 < _shown.size():
			_pinned = str(_shown[at + 1]["id"])
		elif _hidden > 0 and not _pinned.is_empty():
			_pinned = ""
			_open_list("", false)
		else:
			_pinned = ""
		_layout_forms()
		return
	var order := _urgent_ids()
	if not _list_open:
		_open_list(order[0], false)
		return
	var next := order.find(_list_entry) + 1
	if _list_entry.is_empty() and _form == FORM_FULL:
		_close_list()
	elif next >= order.size():
		_close_list()
	else:
		_list_entry = order[next]
		_layout_forms()
		_list.reveal(next)


## The visible entry row under `global_point`, or -1.
func entry_at(global_point: Vector2) -> int:
	if not is_visible_in_tree():
		return -1
	for index: int in _shown.size():
		if _rows[index].visible and entry_rect(index).has_point(global_point):
			return index
	return -1


## What `global_point` (viewport space) hits: an entry index, `TARGET_MORE` (the "+N more"
## or summary line), `TARGET_LIST` (inside the open list, which covers the rows under it)
## or `TARGET_NONE`.
func target_at(global_point: Vector2) -> int:
	if _list_open and _list != null and _list.list_rect().has_point(global_point):
		return TARGET_LIST
	var index := entry_at(global_point)
	if index >= 0:
		return index
	if more_rect().has_point(global_point):
		return TARGET_MORE
	return TARGET_NONE


## Acts on a `target_at` result. An entry index toggles its inline detail (full form) or
## opens the list at that entry (compact); `TARGET_MORE` toggles the list; `TARGET_LIST`
## hands `at` to the list's line hit test (the header and blank space close it, a line
## toggles its detail).
func activate(target: int, at := Vector2.ZERO) -> void:
	if target >= 0:
		if _form == FORM_FULL:
			toggle(target)
		elif target < _shown.size():
			_open_list(str(_shown[target]["id"]), false)
	elif target == TARGET_MORE:
		_toggle_list(false)
	elif target == TARGET_LIST and _list != null:
		_on_list_selected(_list.line_at(at))


## Row `index`'s rect in viewport space, scaled: `get_global_rect` leaves the size
## unscaled, and the panel scales up to 2.0 on a phone (`PoolPanel.panel_rect`).
func entry_rect(index: int) -> Rect2:
	var row := _rows[index]
	return Rect2(row.global_position, row.size * row.get_global_transform().get_scale())


## The visible "+N more" or summary line's rect in viewport space, scaled, or an empty rect.
func more_rect() -> Rect2:
	var line := _summary if _summary.visible else _more
	if not line.is_visible_in_tree():
		return Rect2()
	return Rect2(line.global_position, line.size * line.get_global_transform().get_scale())


func _stamp_seen(ids: Array) -> void:
	for id: Variant in ids:
		if not _seen.has(id):
			_seen_counter += 1
			_seen[id] = _seen_counter
	for id: Variant in _seen.keys():
		if not ids.has(id):
			_seen.erase(id)


func _urgent() -> Array[Dictionary]:
	return StatusReadout.urgent(_all, _seen)


func _urgent_ids() -> Array:
	var ids: Array = []
	for entry: Dictionary in _urgent():
		ids.append(entry["id"])
	return ids


func _shown_ids() -> Array:
	var ids: Array = []
	for entry: Dictionary in _shown:
		ids.append(entry["id"])
	return ids


func _open_list(entry_id: String, by_pointer: bool) -> void:
	# No placement clear of the touch controls (round 3): the list stays shut, the strip as is.
	if _list != null and not _list.open():
		return
	_pinned = ""
	_hover = ""
	_list_open = true
	_list_entry = entry_id
	_list_by_pointer = by_pointer
	_layout_forms()
	if _list != null:
		_list.reveal(_urgent_ids().find(entry_id))


func _close_list() -> void:
	var was_open := _list_open
	_list_open = false
	_list_entry = ""
	_list_by_pointer = false
	if _list != null:
		_list.close()
	if was_open:
		_layout_forms()


func _toggle_list(by_pointer: bool) -> void:
	if _list_open:
		_close_list()
	else:
		_open_list("", by_pointer)


func _on_list_selected(hit: int) -> void:
	if hit < 0:
		_close_list()
		return
	var order := _urgent_ids()
	if hit >= order.size():
		return
	var id := str(order[hit])
	_list_entry = "" if _list_entry == id else id
	_layout_forms()
	_list.reveal(hit)


func _on_list_exited() -> void:
	if _list_open and _list_by_pointer:
		_close_list()


func _callout_showing() -> bool:
	return _callout_live and not _open_thing()


## Whether an inline detail or the list is open: the callout yields to it.
func _open_thing() -> bool:
	return _list_open or not _hover.is_empty() or not _pinned.is_empty()


## Writes the form, the rows, the lines, the callout and the list from the held state.
func _layout_forms() -> void:
	var before := _layout_key()
	var fit := StatusReadout.fit(_all.size(), _room)
	if _all.is_empty():
		_form = FORM_FULL
	elif fit["summary"]:
		_form = FORM_SUMMARY
	elif fit["compact"]:
		_form = FORM_COMPACT
	else:
		_form = FORM_FULL
	if _form != FORM_FULL:
		_hover = ""
		_pinned = ""
	_shown = _all.slice(0, int(fit["shown"]))
	_hidden = int(fit["hidden"])
	if not _shown_ids().has(_pinned):
		_pinned = ""
	if not _shown_ids().has(_hover):
		_hover = ""
	var compact := _form != FORM_FULL
	var in_callout := compact and _callout_showing() and _form == FORM_COMPACT
	var row_height := UITokens.STATUS_COMPACT_ROW_HEIGHT if compact else UITokens.STATUS_ROW_HEIGHT
	for index: int in _rows.size():
		var row := _rows[index]
		row.visible = index < _shown.size() and not in_callout
		row.custom_minimum_size.y = row_height
		if index < _shown.size():
			var entry := _shown[index]
			row.text = StatusReadout.row_text(entry)
			var hue: Color = entry["hue"]
			if _row_hues[index] != hue:
				_row_hues[index] = hue
				for color: String in ROW_FONT_COLORS:
					row.add_theme_color_override(color, hue)
	_more.visible = _hidden > 0 and _form != FORM_SUMMARY
	_more.text = StatusReadout.more_text(_hidden)
	_more.custom_minimum_size.y = (
		UITokens.STATUS_COMPACT_ROW_HEIGHT if compact else UITokens.STATUS_CAPTION_LINE_PX
	)
	_summary.visible = _form == FORM_SUMMARY
	_summary.custom_minimum_size.y = clampf(
		_room - UITokens.SPACE_1,
		UITokens.STATUS_CAPTION_LINE_PX,
		UITokens.STATUS_COMPACT_ROW_HEIGHT
	)
	_summary.text = (
		_callout_lines.replace("\n", ", ")
		if _callout_showing()
		else StatusReadout.summary_text(_urgent(), _all.size())
	)
	_apply_callout(compact)
	_apply_details()
	_apply_list()
	visible = not _all.is_empty()
	if _layout_key() != before:
		layout_changed.emit()


func _apply_callout(compact: bool) -> void:
	var more_room := UITokens.STATUS_COMPACT_UNIT_PX if _more.visible else 0.0
	var lines := (
		mini(UITokens.STATUS_DETAIL_LINES, StatusReadout.slot_lines(_room - more_room))
		if compact
		else UITokens.STATUS_DETAIL_LINES
	)
	_callout.max_lines_visible = lines
	_callout.text = _callout_lines
	_callout.visible = _callout_showing() and _form != FORM_SUMMARY
	# In the compact form the callout takes the rows' place, above the "+N more" line.
	move_child(_callout, 0 if compact else get_child_count() - 1)


func _apply_details() -> void:
	var open := _hover if not _hover.is_empty() else _pinned
	for index: int in _details.size():
		var label := _details[index]
		var shows: bool = (
			_form == FORM_FULL
			and not _list_open
			and index < _shown.size()
			and _shown[index]["id"] == open
		)
		label.visible = shows
		if shows:
			label.text = str(_shown[index]["detail"])


func _apply_list() -> void:
	if _list == null:
		return
	_list.set_entries(_urgent(), _list_entry)


func _layout_key() -> Array:
	var key: Array = [
		visible,
		_form,
		_more.visible,
		_more.custom_minimum_size.y,
		_summary.visible,
		_summary.custom_minimum_size.y,
		_callout.visible,
		_callout.text,
		_callout.max_lines_visible,
	]
	for index: int in _rows.size():
		key.append(_rows[index].visible)
		key.append(_rows[index].custom_minimum_size.y)
		key.append(_details[index].visible)
	return key


func _on_hover(index: int, entered: bool) -> void:
	if index >= _shown.size() or _list_open:
		return
	var id := str(_shown[index]["id"])
	if entered:
		_hover = id
	elif _hover == id:
		_hover = ""
	_layout_forms()


func _on_line_pressed() -> void:
	_toggle_list(true)


func _build_row(index: int) -> Button:
	var row := Button.new()
	row.name = "Entry%d" % index
	_style_line(row, UITokens.STATUS_ROW_HEIGHT)
	row.visible = false
	row.mouse_entered.connect(_on_hover.bind(index, true))
	row.mouse_exited.connect(_on_hover.bind(index, false))
	add_child(row)
	return row


## The "+N more" and summary lines: the same flat button as a row, in muted ink, and the
## only strip controls whose `pressed` is connected (the click is made safe by
## `swallows_press`).
func _build_line(line_name: String) -> Button:
	var line := Button.new()
	line.name = line_name
	_style_line(line, UITokens.STATUS_CAPTION_LINE_PX)
	for color: String in ROW_FONT_COLORS:
		line.add_theme_color_override(color, UITokens.INK_MUTED)
	line.visible = false
	line.pressed.connect(_on_line_pressed)
	add_child(line)
	return line


func _style_line(button: Button, height: float) -> void:
	button.flat = true
	button.focus_mode = Control.FOCUS_NONE
	button.mouse_filter = Control.MOUSE_FILTER_PASS
	button.clip_text = true
	button.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	button.alignment = HORIZONTAL_ALIGNMENT_LEFT
	button.custom_minimum_size = Vector2(_inner_width(), height)
	button.add_theme_font_size_override("font_size", UITokens.FONT_CAPTION)
	var empty := StyleBoxEmpty.new()
	for style: String in ROW_STYLEBOXES:
		button.add_theme_stylebox_override(style, empty)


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
