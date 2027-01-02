class_name PracticeEditor
extends Control

signal changed(targets: Array)
signal committed(targets: Array)
signal retried
signal profile_changed(specialist: bool)

const INTER := preload("res://assets/fonts/Inter-Regular.ttf")
const SERIF := preload("res://assets/fonts/SourceSerif4-Regular.ttf")
const INK := Color("#121920")
const IVORY := Color("#f6efdc")
const BRASS := Color("#e9bc72")
const TEAL := Color("#79dacc")
const SOFT := Color("#b3c2cb")
const WARN := Color("#ffa68e")

var _targets: Array = []
var _locked := false
var _valid := false
var _outside := false
var _specialist := false
var _finished := false
var _cleared := false
var _column := VBoxContainer.new()
var _starter: Button
var _floor: Button
var _undo_button: Button
var _clear_button: Button
var _commit_button: Button
var _retry_button: Button
var _rows := VBoxContainer.new()
var _status: Label
var _heading: Label
var _empty: Label


func _ready() -> void:
	var background := Panel.new()
	background.add_theme_stylebox_override("panel", _style(INK, Color("#33414a")))
	add_child(background)
	background.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	add_child(_column)
	_column.set_anchors_and_offsets_preset(PRESET_FULL_RECT)
	var profiles := _bar()
	_starter = _button(profiles, "Starter", func(): profile_changed.emit(false))
	_floor = _button(profiles, "Floor five  +20 Dex +1 Str", func(): profile_changed.emit(true))
	_floor.name = "FloorFive"
	var title := _bar()
	_heading = _label(title, "Strike order", 23, IVORY)
	_heading.add_theme_font_override("font", SERIF)
	_undo_button = _button(title, "Undo", _undo)
	_clear_button = _button(title, "Clear", _clear)
	_empty = _label(
		_column, "Click a target to add a strike.\nChoose more in order, then commit.", 15, SOFT
	)
	_empty.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_empty.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_empty.size_flags_vertical = SIZE_EXPAND_FILL
	var scroll := ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.size_flags_vertical = SIZE_EXPAND_FILL
	_column.add_child(scroll)
	_rows.size_flags_horizontal = SIZE_EXPAND_FILL
	scroll.add_child(_rows)
	_status = _label(_column, "", 14, TEAL)
	_status.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	var actions := _bar()
	_retry_button = _button(actions, "Retry", func(): retried.emit())
	_commit_button = _button(actions, "Commit", _commit)
	_commit_button.size_flags_stretch_ratio = 2.5
	_commit_button.add_theme_font_size_override("font_size", 18)
	for state in ["normal", "hover", "pressed"]:
		var fill := BRASS.lightened(0.18) if state == "hover" else BRASS
		_commit_button.add_theme_stylebox_override(state, _style(fill, fill))
		if state != "normal":
			_commit_button.add_theme_color_override("font_%s_color" % state, INK)
	_commit_button.add_theme_color_override("font_color", INK)
	_commit_button.add_theme_color_override("font_focus_color", INK)
	resized.connect(_layout)
	_layout()
	reset(false)


func _layout() -> void:
	var compact := size.y < 460 or size.x < 340
	_column.set_anchors_and_offsets_preset(
		PRESET_FULL_RECT, PRESET_MODE_MINSIZE, 10 if compact else 18
	)
	_column.add_theme_constant_override("separation", 6 if compact else 16)
	_rows.add_theme_constant_override("separation", 4 if compact else 10)
	_commit_button.custom_minimum_size.y = 38 if compact else 50


func reset(specialist: bool) -> void:
	_specialist = specialist
	var selected := _floor if specialist else _starter
	var other := _starter if specialist else _floor
	selected.add_theme_stylebox_override("disabled", _style(Color("#203c3e"), TEAL))
	selected.add_theme_color_override("font_disabled_color", TEAL)
	other.add_theme_stylebox_override("disabled", _retry_button.get_theme_stylebox("disabled"))
	other.add_theme_color_override(
		"font_disabled_color", _retry_button.get_theme_color("font_disabled_color")
	)
	_targets.clear()
	_finished = false
	_cleared = false
	_locked = false
	show_preview({"marks": [], "valid": false, "reason": ""})


func select_target(id: String, quick: bool) -> void:
	if _locked or _cleared or _outside or (quick and not _targets.is_empty()):
		return
	_finished = false
	_targets.append(id)
	changed.emit(_targets.duplicate())
	if quick:
		_commit()


func show_preview(view: Dictionary) -> void:
	_valid = view.valid
	_outside = false
	_heading.text = "Strike order"
	for row in _rows.get_children():
		_rows.remove_child(row)
		row.queue_free()
	for i in view.marks.size():
		_outside = _outside or view.marks[i].outside
		_add_row(i, view.marks[i])
	_empty.visible = _targets.is_empty()
	_rows.get_parent().visible = not _empty.visible
	if _empty.visible:
		_message("Right-click a target to strike once.", SOFT)
	elif _valid:
		_message("Ready to commit.", TEAL)
	else:
		_message(view.reason, WARN)
	set_locked(_locked)


func set_locked(value: bool) -> void:
	_locked = value
	_starter.disabled = value or not _specialist
	_floor.disabled = value or _specialist
	_retry_button.disabled = value
	_undo_button.disabled = value or _targets.is_empty()
	_clear_button.disabled = _undo_button.disabled
	_commit_button.disabled = _undo_button.disabled or not _valid
	for button: Button in _rows.find_children("*", "Button", true, false):
		button.disabled = value or _finished
	if value:
		_message("Playing strikes…", BRASS)


func finish(cleared: bool) -> void:
	_targets.clear()
	_finished = true
	_cleared = cleared
	set_locked(false)
	_heading.text = "Last strikes"
	_message(
		"Room clear. Retry to play again." if cleared else "Pick a target for the next window.",
		TEAL
	)


func _input(event: InputEvent) -> void:
	if not is_visible_in_tree() or not event is InputEventKey or not event.pressed:
		return
	# Take Enter before a button with mouse focus can consume ui_accept.
	if event.keycode not in [KEY_BACKSPACE, KEY_ENTER, KEY_KP_ENTER, KEY_R]:
		return
	get_viewport().set_input_as_handled()
	if _locked or event.echo:
		return
	match event.keycode:
		KEY_BACKSPACE:
			_undo()
		KEY_ENTER, KEY_KP_ENTER:
			_commit()
		KEY_R:
			retried.emit()


func _commit() -> void:
	if not _commit_button.disabled:
		committed.emit(_targets.duplicate())


func _undo() -> void:
	if not _undo_button.disabled:
		_remove(_targets.size() - 1)


func _remove(index: int) -> void:
	_targets.remove_at(index)
	changed.emit(_targets.duplicate())


func _clear() -> void:
	_targets.clear()
	changed.emit([])


func _earlier(index: int) -> void:
	var target: String = _targets.pop_at(index)
	_targets.insert(index - 1, target)
	changed.emit(_targets.duplicate())


func _add_row(index: int, mark: Dictionary) -> void:
	var row := HBoxContainer.new()
	_rows.add_child(row)
	row.name = "Strike%d" % (index + 1)
	var color := WARN if mark.outside else TEAL
	var number := _label(row, "%02d" % (index + 1), 14, color)
	number.size_flags_horizontal = SIZE_SHRINK_BEGIN
	var target := _label(row, "Strike %s" % mark.target, 16, IVORY)
	target.tooltip_text = (
		"Start %d   ·   Impact %d   ·   End %d" % [mark.start, mark.impact, mark.end]
	)
	target.mouse_filter = MOUSE_FILTER_STOP
	if mark.outside:
		_label(row, "Outside", 13, color)
	if index > 0:
		var earlier := _button(row, "↑", _earlier.bind(index))
		earlier.name = "Earlier"
		earlier.tooltip_text = "Move strike earlier"
		earlier.size_flags_horizontal = SIZE_SHRINK_END
	var remove := _button(row, "×", _remove.bind(index))
	remove.name = "Remove"
	remove.size_flags_horizontal = SIZE_SHRINK_END
	remove.tooltip_text = "Remove strike"


func _message(message: String, color: Color) -> void:
	_status.text = message
	_status.add_theme_color_override("font_color", color)


func _bar() -> HBoxContainer:
	var bar := HBoxContainer.new()
	bar.add_theme_constant_override("separation", 6)
	_column.add_child(bar)
	return bar


func _label(parent: Control, caption: String, points: int, color: Color) -> Label:
	var label := Label.new()
	label.text = caption
	label.add_theme_font_override("font", INTER)
	label.add_theme_font_size_override("font_size", points)
	label.add_theme_color_override("font_color", color)
	label.size_flags_horizontal = SIZE_EXPAND_FILL
	parent.add_child(label)
	return label


func _button(parent: Control, caption: String, action: Callable) -> Button:
	var button := Button.new()
	button.name = caption
	button.text = caption
	button.custom_minimum_size = Vector2(34, 30 if parent.get_parent() == _rows else 34)
	button.size_flags_horizontal = SIZE_EXPAND_FILL
	button.add_theme_font_override("font", INTER)
	button.add_theme_font_size_override("font_size", 14)
	button.add_theme_color_override("font_color", IVORY)
	button.add_theme_color_override("font_disabled_color", Color("#8fa0ad"))
	button.add_theme_stylebox_override("normal", _style(Color("#202b34"), Color("#455661")))
	button.add_theme_stylebox_override("hover", _style(Color("#31404a"), TEAL))
	button.add_theme_stylebox_override("disabled", _style(Color("#192129"), Color("#2a353e")))
	button.add_theme_stylebox_override("pressed", _style(INK, BRASS))
	button.pressed.connect(action)
	parent.add_child(button)
	return button


func _style(fill: Color, line: Color) -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = fill
	style.border_color = line
	style.set_border_width_all(1)
	style.set_corner_radius_all(4)
	style.content_margin_left = 8
	style.content_margin_right = 8
	return style
