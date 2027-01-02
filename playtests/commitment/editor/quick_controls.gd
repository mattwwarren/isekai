class_name QuickControls
extends RefCounted

## One physical owner, one expected landing. No queued input or time source.
const ARROWS := {
	KEY_UP: Vector2i.UP, KEY_DOWN: Vector2i.DOWN, KEY_LEFT: Vector2i.LEFT, KEY_RIGHT: Vector2i.RIGHT
}

var held := false
var reason := ""
var direction := Vector2i.ZERO
var _source := ""
var _index := -1
var _landing := Vector2.ZERO
var _arrived := false
var _buttons := {}
var _bars := []
var _stop: Button
var _pilots: HBoxContainer


func build(editor: PracticeEditor) -> void:
	var steps := editor._bar()
	_bars.append(steps)
	for axis: Vector2i in Practice.DIRECTIONS:
		_add(editor, steps, Practice.DIRECTIONS[axis], axis)
	_add(editor, steps, "Wait", "wait")
	for i in Practice.RANK.length():
		if i % 5 == 0:
			_bars.append(editor._bar())
		var id := Practice.RANK[i]
		_add(editor, _bars.back(), "Hit " + id, id)
	_stop = editor._button(_bars.back(), "Stop", stop.bind("Stop"))
	_stop.add_theme_font_size_override("font_size", 12)
	_pilots = editor._bar()
	for tactic in ["nearest", "intercept"]:
		var button := editor._button(
			_pilots, "Draft · " + tactic, editor.pilot_requested.emit.bind(tactic)
		)
		button.name = tactic.capitalize()


func _add(editor: PracticeEditor, bar: HBoxContainer, caption: String, intent: Variant) -> void:
	# Keyboard activation via focus is a single command. Pointer ownership
	# starts on press, before the GUI can turn a release into a second click.
	var button := editor._button(bar, caption, editor._quick.bind(intent))
	button.name = "Quick" + caption.trim_prefix("Hit ")
	button.add_theme_font_size_override("font_size", 12)
	_buttons[button] = intent


func display(open: bool, actions: bool, available: bool, people: Dictionary) -> void:
	for bar: HBoxContainer in _bars:
		bar.visible = open
	_bars[0].visible = open and actions
	for button: Button in _buttons:
		var intent: Variant = _buttons[button]
		var target: bool = intent is String and intent != "wait"
		button.visible = not target or people.get(intent, 0.0) > 0
		button.disabled = not available
	_stop.disabled = not held
	_pilots.visible = open
	for button: Button in _pilots.get_children():
		button.disabled = not available


func begin(source: String, index: int, axis: Vector2i, origin: Vector2) -> void:
	_source = source
	_index = index
	direction = axis
	held = true
	reason = ""
	expect(origin)


func expect(origin: Vector2) -> void:
	_arrived = false
	_landing = origin + Vector2(direction) * Practice.PITCH


func stop(why: String) -> void:
	if held:
		held = false
		reason = why
		if _stop:
			_stop.disabled = true


func observe(row: Dictionary) -> void:
	if not held:
		return
	if row.actor != "you":
		if row.phase != "wait":
			stop("Sight changed" if row.phase == "sight" else "Nearby " + row.phase)
	elif row.phase == "arrival":
		if row.outcome != "moved" or row.position != _landing:
			stop(row.reason if row.reason else "Unexpected landing")
		else:
			_arrived = true
	elif row.phase != "start" or row.kind != "step":
		stop(row.outcome)


func repeatable(state: Dictionary, empty: bool, terminal: bool) -> bool:
	if terminal:
		stop("Attempt ended")
	elif not empty or state.get("ready", state.tick) > state.tick:
		stop("Busy")
	elif not _arrived or state.get("player", Vector2.ZERO) != _landing:
		stop("Unexpected landing")
	return held


func handle(editor: PracticeEditor, event: InputEvent) -> bool:
	var source := ""
	var index := -1
	if event is InputEventKey:
		source = "key"
		index = event.keycode
	elif event is InputEventScreenTouch:
		source = "touch"
		index = event.index
	elif event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		source = "mouse"
		index = event.button_index
	else:
		return false
	if not event.is_pressed() or event.is_canceled():
		if held and _source == source and _index == index:
			stop("Canceled" if event.is_canceled() else "Released")
			return true
		return false
	if source == "key" and index == KEY_ESCAPE:
		stop("Stop")
		return true
	if editor._locked or editor._cleared:
		return false
	return _command(editor, event, source, index)


func _command(editor: PracticeEditor, event: InputEvent, source: String, index: int) -> bool:
	var intent: Variant = null
	var append := false
	if source == "key":
		if event.echo:
			return true
		append = event.shift_pressed
		if ARROWS.has(index) and editor._wave:
			intent = ARROWS[index]
			if editor._at_place:
				editor.cursor_moved.emit(intent)
				return true
		elif index == KEY_P and editor._at_place:
			editor.cursor_picked.emit()
			return true
		elif index >= KEY_A and index <= KEY_I:
			intent = Practice.RANK[index - KEY_A]
			if editor._people.get(intent, 0.0) <= 0:
				intent = null
		elif index == KEY_W and editor._wave:
			intent = "wait"
	else:
		for button: Button in _buttons:
			if button.is_visible_in_tree() and button.get_global_rect().has_point(event.position):
				if not button.disabled:
					intent = _buttons[button]
				break
	if intent == null:
		return false
	if not append and not editor._targets.is_empty():
		return true
	if intent is Vector2i and not append:
		begin(source, index, intent, editor.origin)
	editor._quick(intent, append)
	return true
