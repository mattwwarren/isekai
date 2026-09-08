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


func _ready() -> void:
	visible = false
	mouse_filter = Control.MOUSE_FILTER_STOP
	_fit_viewport()
	var viewport := get_viewport()
	if viewport != null:
		viewport.size_changed.connect(_fit_viewport)


func open(owner: PlayerActor) -> void:
	player = owner
	visible = true
	_rebuild()


func close() -> void:
	visible = false
	_buttons.clear()


func is_open() -> bool:
	return visible


func options() -> Array:
	if arena == null or player == null:
		return []
	return arena.run_state.rebirth_options(player)


func choose(option_id: String) -> bool:
	if not visible or arena == null or player == null:
		return false
	if not arena.complete_rebirth(player, option_id):
		return false
	close()
	return true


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

	var y := 126.0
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


func _label(text: String, font_size: int) -> Label:
	var label := Label.new()
	label.text = text
	label.add_theme_font_size_override("font_size", font_size)
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	return label
