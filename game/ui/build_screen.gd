class_name BuildScreen
extends Control

## A deliberately plain build readout. The game is about discovering a build
## through play, so this exposes the choices and the model-invented skills
## without pretending there is a traditional skill tree to click through.

const PANEL_SIZE := Vector2(560.0, 430.0)
const PANEL_COLOR := Color(0.08, 0.09, 0.12, 0.96)

var arena: Arena = null
var player: PlayerActor = null
var _content: Label = null


func _ready() -> void:
	visible = false
	mouse_filter = Control.MOUSE_FILTER_STOP
	_fit_viewport()
	var viewport := get_viewport()
	if viewport != null:
		viewport.size_changed.connect(_fit_viewport)
	_build()


func toggle() -> void:
	visible = not visible
	if visible:
		refresh()


func refresh() -> void:
	if _content == null or arena == null or player == null:
		return
	var floor := FloorState.with_name(
		"Floor %d" % arena.floor_index, arena.floor_state.floor_name()
	)
	var lines := [
		"BUILD",
		"",
		(
			"%s   •   Level %d   •   %d/%d XP   •   %d point(s)   •   %d ember(s)"
			% [
				floor,
				arena.run_state.level,
				arena.run_state.experience,
				arena.run_level_up.xp_to_next_level(),
				arena.run_state.upgrade_points,
				arena.run_state.embers,
			]
		),
		"",
	]
	for line in arena.run_state.build_summary(player):
		lines.append("• " + line)
	# The body's own slots only (D-BODY, RFC 0011 (proposed)); none before any
	# `slots` object has arrived.
	var slot_lines := RunSlots.build_lines(arena.run_state.body_slots, player.actor_id)
	if not slot_lines.is_empty():
		lines.append("")
		lines.append_array(slot_lines)
	_content.text = "\n".join(lines)


func _unhandled_input(input: InputEvent) -> void:
	if not input.is_action_pressed("build_menu"):
		return
	toggle()
	get_viewport().set_input_as_handled()


func _fit_viewport() -> void:
	position = Vector2.ZERO
	size = get_viewport_rect().size
	if _content != null and _content.get_parent() != null:
		_content.get_parent().position = (size - PANEL_SIZE) * 0.5


func _build() -> void:
	var panel := ColorRect.new()
	panel.name = "Panel"
	panel.color = PANEL_COLOR
	panel.size = PANEL_SIZE
	panel.position = (size - PANEL_SIZE) * 0.5
	panel.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(panel)
	_content = Label.new()
	_content.position = Vector2(28.0, 24.0)
	_content.size = PANEL_SIZE - Vector2(56.0, 72.0)
	_content.add_theme_font_size_override("font_size", 17)
	_content.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	panel.add_child(_content)
	var hint := Label.new()
	hint.text = "B or Close to return"
	hint.position = Vector2(28.0, PANEL_SIZE.y - 40.0)
	hint.size = Vector2(PANEL_SIZE.x - 210.0, 24.0)
	hint.add_theme_font_size_override("font_size", 13)
	panel.add_child(hint)
	var close := Button.new()
	close.name = "CloseButton"
	close.text = "Close"
	close.position = Vector2(PANEL_SIZE.x - 140.0, PANEL_SIZE.y - 52.0)
	close.size = Vector2(112.0, 34.0)
	close.pressed.connect(toggle)
	panel.add_child(close)


func open() -> void:
	if get_child_count() == 0:
		_build()
	visible = true
	refresh()
