class_name RunEventScreen
extends ModalFrame

## The small decision screen for a generated room. It is local-only like the
## warp and decay screens: a solo build choice should never pause somebody
## else's simulation.

const PANEL_SIZE := Vector2(700.0, 360.0)
const BACKDROP := Color(0.02, 0.02, 0.04, 0.78)
const PANEL_COLOR := Color(0.12, 0.13, 0.17, 0.98)

var arena: Arena = null
var player: PlayerActor = null
var _event: Dictionary = {}
var _buttons: Dictionary = {}
var _status_label: Label = null
var _status_override := ""
var _awaiting_result := false


func open_event(event: Dictionary, choices: Array, owner: PlayerActor) -> void:
	_event = event.duplicate(true)
	player = owner
	_status_override = ""
	_awaiting_result = false
	visible = true
	_rebuild(choices)


func _reset_state() -> void:
	_event = {}
	_buttons.clear()
	_status_label = null
	_status_override = ""
	_awaiting_result = false


func cancel_event(event_id: String = "") -> void:
	if not visible:
		return
	if not event_id.is_empty() and String(_event.get("id", "")) != event_id:
		return
	close()


func current_event() -> Dictionary:
	return _event.duplicate(true)


func choices() -> Array:
	var out: Array = []
	for button: Button in _buttons.values():
		out.append(button.text)
	return out


func choose(choice_id: String) -> bool:
	if not visible or arena == null or player == null or _awaiting_result:
		return false
	if not _buttons.has(choice_id):
		return false
	if arena.is_multiplayer_authority():
		if not arena.complete_run_event(_event, choice_id, player):
			return false
		close()
		return true
	if not player._has_active_multiplayer_peer():
		_status_override = "The multiplayer connection is not active."
		if _status_label != null:
			_status_label.text = _status_text()
		return false
	_awaiting_result = true
	_set_buttons_disabled(true)
	arena.run_state._request_run_event_choice.rpc_id(
		1, player.actor_id, String(_event.get("id", "")), choice_id
	)
	return true


func resolve_choice(event_id: String, accepted: bool, message: String = "") -> void:
	if not visible:
		return
	if String(_event.get("id", "")) != event_id:
		return
	if accepted:
		close()
		return
	_awaiting_result = false
	_set_buttons_disabled(false)
	_status_override = message
	if _status_label != null:
		_status_label.text = _status_text()


func _unhandled_input(input: InputEvent) -> void:
	if not visible or not input is InputEventKey or not (input as InputEventKey).pressed:
		return
	var key := (input as InputEventKey).physical_keycode
	if key < KEY_1 or key > KEY_9:
		return
	var index := key - KEY_1
	var ids: Array = _buttons.keys()
	if index >= 0 and index < ids.size():
		choose(String(ids[index]))
		get_viewport().set_input_as_handled()


func _panel_size() -> Vector2:
	return PANEL_SIZE


## #920: on a short phone the width scale must not push the panel off screen.
func _clamps_to_viewport_height() -> bool:
	return true


func _backdrop_color() -> Color:
	return BACKDROP


func _panel_color() -> Color:
	return PANEL_COLOR


func _rebuild(choices: Array) -> void:
	_buttons.clear()
	_panel = _rebuild_frame()

	var title := _label(String(_event.get("title", "A strange room")), 28)
	title.position = Vector2(28.0, 20.0)
	title.size = Vector2(PANEL_SIZE.x - 56.0, 40.0)
	_panel.add_child(title)

	var text := _label(String(_event.get("text", "The room waits.")), 16)
	text.position = Vector2(28.0, 66.0)
	text.size = Vector2(PANEL_SIZE.x - 56.0, 52.0)
	text.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_panel.add_child(text)

	_status_label = _label(_status_text(), 14)
	_status_label.position = Vector2(28.0, 122.0)
	_status_label.size = Vector2(PANEL_SIZE.x - 56.0, 28.0)
	_panel.add_child(_status_label)

	var y := 162.0
	for choice: Dictionary in choices:
		var id := String(choice.get("id", ""))
		var button := Button.new()
		button.name = "Choice_%s" % id
		button.text = "%s  —  %s" % [choice.get("name", id), choice.get("description", "")]
		button.position = Vector2(28.0, y)
		button.size = Vector2(PANEL_SIZE.x - 56.0, 42.0)
		button.pressed.connect(choose.bind(id))
		_panel.add_child(button)
		_buttons[id] = button
		y += 48.0

	var hint := _label("Press 1–%d or click. B opens your build." % max(1, choices.size()), 13)
	hint.position = Vector2(28.0, PANEL_SIZE.y - 34.0)
	hint.size = Vector2(PANEL_SIZE.x - 56.0, 22.0)
	_panel.add_child(hint)


func _status_text() -> String:
	if not _status_override.is_empty():
		return _status_override
	if arena == null:
		return ""
	var floor := FloorState.with_name(
		"Floor %d" % arena.floor_index, arena.floor_state.floor_name()
	)
	return (
		"%s   •   %d upgrade point(s)   •   %d ember(s)"
		% [
			floor,
			arena.run_state.upgrade_points,
			arena.run_state.embers,
		]
	)


func _set_buttons_disabled(disabled: bool) -> void:
	for button: Button in _buttons.values():
		button.disabled = disabled


func _label(text: String, font_size: int) -> Label:
	var label := Label.new()
	label.text = text
	label.add_theme_font_size_override("font_size", font_size)
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	return label
