class_name RebirthScreen
extends Control

## Offline death is a fork in the build, not a game-over. The player can spend
## a persistent ember, let an LLM skill fade, or take a scar that changes the
## rest of this run. Oracle-backed deaths keep using DecayScreen instead.

const PANEL_SIZE := Vector2(720.0, 420.0)
const BACKDROP := Color(0.02, 0.01, 0.03, 0.84)
const PANEL_COLOR := Color(0.14, 0.11, 0.15, 0.99)

var arena: Arena = null
var player: PlayerActor = null
var _buttons: Dictionary = {}
var _options_override: Array = []
var _status_label: Label = null
var _status_override := ""
var _awaiting_result := false


func _ready() -> void:
	visible = false
	mouse_filter = Control.MOUSE_FILTER_STOP
	_fit_viewport()
	var viewport := get_viewport()
	if viewport != null:
		viewport.size_changed.connect(_fit_viewport)


func open(owner: PlayerActor, offered_options: Array = []) -> void:
	player = owner
	_options_override = offered_options.duplicate(true)
	_status_override = ""
	_awaiting_result = false
	visible = true
	_rebuild()


func close() -> void:
	visible = false
	_buttons.clear()
	_options_override.clear()
	_status_label = null
	_status_override = ""
	_awaiting_result = false


func is_open() -> bool:
	return visible


func options() -> Array:
	if arena == null or player == null:
		return []
	if not _options_override.is_empty():
		return _options_override
	return arena.run_rebirth.rebirth_options(player)


func choose(option_id: String) -> bool:
	if not visible or arena == null or player == null or _awaiting_result:
		return false
	if not _buttons.has(option_id):
		return false
	if arena.is_multiplayer_authority():
		if not arena.game_over.complete_rebirth(player, option_id):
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
	arena.run_rebirth._request_rebirth_choice.rpc_id(1, player.actor_id, option_id)
	return true


func resolve_choice(accepted: bool, message: String = "") -> void:
	if not visible:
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
	var ids: Array = _buttons.keys()
	var index := key - KEY_1
	if index >= 0 and index < ids.size():
		choose(String(ids[index]))
		get_viewport().set_input_as_handled()


func _fit_viewport() -> void:
	position = Vector2.ZERO
	size = get_viewport_rect().size


func _rebuild() -> void:
	for child in get_children():
		remove_child(child)
		child.queue_free()
	_buttons.clear()

	var backdrop := ColorRect.new()
	backdrop.color = BACKDROP
	backdrop.size = size
	backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(backdrop)

	var panel := ColorRect.new()
	panel.color = PANEL_COLOR
	panel.size = PANEL_SIZE
	panel.position = (size - PANEL_SIZE) * 0.5
	panel.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(panel)

	var title := _label("The run continues", 30)
	title.position = Vector2(28.0, 20.0)
	title.size = Vector2(PANEL_SIZE.x - 56.0, 44.0)
	panel.add_child(title)

	var explanation := _label(
		"Death is a toll. Choose what changes before you wake at the last checkpoint.", 16
	)
	explanation.position = Vector2(28.0, 72.0)
	explanation.size = Vector2(PANEL_SIZE.x - 56.0, 36.0)
	panel.add_child(explanation)

	_status_label = _label(_status_text(), 13)
	_status_label.position = Vector2(28.0, 108.0)
	_status_label.size = Vector2(PANEL_SIZE.x - 56.0, 20.0)
	panel.add_child(_status_label)

	var y := 132.0
	for option: Dictionary in options():
		var id := String(option.get("id", ""))
		var button := Button.new()
		button.name = "Option_%s" % id.replace(":", "_")
		button.text = "%s  —  %s" % [option.get("name", id), option.get("description", "")]
		button.position = Vector2(28.0, y)
		button.size = Vector2(PANEL_SIZE.x - 56.0, 44.0)
		button.pressed.connect(choose.bind(id))
		panel.add_child(button)
		_buttons[id] = button
		y += 50.0

	var footer_text := "Press 1–%d or click. Your build is shown with B." % max(1, _buttons.size())
	var footer := _label(footer_text, 13)
	footer.position = Vector2(28.0, PANEL_SIZE.y - 36.0)
	footer.size = Vector2(PANEL_SIZE.x - 56.0, 22.0)
	panel.add_child(footer)


func _status_text() -> String:
	if not _status_override.is_empty():
		return _status_override
	if arena == null:
		return ""
	return (
		"Floor %d   •   %d point(s)   •   %d ember(s)"
		% [
			arena.floor_index,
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
