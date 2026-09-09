class_name TouchControls
extends Control

## The mobile input adapter. It draws a lower-corner control surface, translates
## touch gestures into the existing InputMap actions, and keeps the world
## simulation unaware of whether those actions came from keys or a thumb.
##
## This is a Control under a CanvasLayer rather than a second verb controller:
## `PlayerActor` still polls the same actions and asks the same authority RPC to
## resolve them. The only state that does not fit an Input action is the current
## strike aim, which the player reads when it updates its replicated facing.

const STICK_RADIUS_PX := 92.0
const STICK_DEAD_ZONE_PX := 18.0
## A thumb held this far out is an intentional sprint rather than a walk.
const STICK_SPRINT_THRESHOLD := 0.78
const STICK_EDGE_MARGIN_PX := 32.0

const BUTTON_RADIUS_PX := 32.0
const BUTTON_HIT_MARGIN_PX := 10.0
const BUTTON_GAP_PX := 14.0
const BUTTON_EDGE_MARGIN_PX := 32.0
const BUTTON_BOTTOM_MARGIN_PX := 28.0
const BUTTON_COLUMNS := 4
const LABEL_FONT_SIZE := 11

const BUTTON_ACTIONS := [
	"observe",
	"jump",
	"social_menu",
	"dodge",
	"crouch",
	"sneak",
	"block",
	"strike",
]
const BUTTON_LABELS := {
	"observe": "observe",
	"jump": "jump",
	"social_menu": "talk",
	"dodge": "dodge",
	"crouch": "crouch",
	"sneak": "sneak",
	"block": "block",
	"strike": "strike",
}
const STICK_ACTIONS := ["move_up", "move_down", "move_left", "move_right", "sprint"]
const TOGGLE_ACTIONS := ["crouch", "sneak"]

const STICK_BASE_COLOR := Color(0.12, 0.15, 0.2, 0.72)
const STICK_RING_COLOR := Color(0.72, 0.78, 0.9, 0.9)
const STICK_KNOB_COLOR := Color(0.78, 0.84, 0.96, 0.92)
const BUTTON_COLOR := Color(0.12, 0.15, 0.2, 0.78)
const BUTTON_ACTIVE_COLOR := Color(0.35, 0.55, 0.82, 0.96)
const BUTTON_RING_COLOR := Color(0.72, 0.78, 0.9, 0.9)
const BUTTON_TEXT_COLOR := Color(0.92, 0.94, 1.0, 0.98)

var player: PlayerActor = null

var _stick_index := -1
var _stick_vector := Vector2.ZERO
var _last_stick_direction := Vector2.ZERO
var _button_touches: Dictionary = {}
var _toggle_states := {"crouch": false, "sneak": false}
var _aim_pointers: Dictionary = {}
var _aim_pointer_index := -1


## The desktop override is deliberately a user argument, not an editor or
## project setting, so a normal desktop launch remains unchanged.
static func should_show(touchscreen_available: bool, args: PackedStringArray) -> bool:
	return touchscreen_available or args.has("--touch")


func _ready() -> void:
	visible = true
	mouse_filter = Control.MOUSE_FILTER_STOP
	_fit_viewport()
	var viewport := get_viewport()
	if viewport != null:
		viewport.size_changed.connect(_fit_viewport)
	queue_redraw()


func _process(_delta: float) -> void:
	queue_redraw()


func _fit_viewport() -> void:
	var viewport := get_viewport()
	if viewport == null:
		return
	position = Vector2.ZERO
	size = viewport.get_visible_rect().size
	queue_redraw()


func stick_center() -> Vector2:
	return Vector2(
		STICK_EDGE_MARGIN_PX + STICK_RADIUS_PX, size.y - STICK_EDGE_MARGIN_PX - STICK_RADIUS_PX
	)


func button_actions() -> Array[String]:
	var actions: Array[String] = []
	for action: String in BUTTON_ACTIONS:
		actions.append(action)
	return actions


func button_center(action: String) -> Vector2:
	var index := BUTTON_ACTIONS.find(action)
	if index < 0:
		return Vector2(-INF, -INF)
	var column := index % BUTTON_COLUMNS
	var row := index / BUTTON_COLUMNS
	var step := BUTTON_RADIUS_PX * 2.0 + BUTTON_GAP_PX
	return Vector2(
		(
			size.x
			- BUTTON_EDGE_MARGIN_PX
			- BUTTON_RADIUS_PX
			- float(BUTTON_COLUMNS - 1 - column) * step
		),
		size.y - BUTTON_BOTTOM_MARGIN_PX - BUTTON_RADIUS_PX - float(row) * step
	)


## The last meaningful thumb direction survives lifting the stick, which lets a
## later strike keep the direction a player was already facing.
func last_stick_direction() -> Vector2:
	return _last_stick_direction


## A free world touch is an aim pointer. Button and stick touches remain input
## controls, so tapping Strike does not accidentally aim at the button itself.
## If no world pointer is down, the stick's last non-zero direction is used.
func strike_aim_direction() -> Vector2:
	if _aim_pointer_index >= 0 and _aim_pointers.has(_aim_pointer_index):
		var pointer: Vector2 = _aim_pointers[_aim_pointer_index]
		var direction := pointer - _player_screen_position()
		if not direction.is_zero_approx():
			return direction.normalized()
	return _last_stick_direction


func has_active_pointer() -> bool:
	return _aim_pointer_index >= 0 and _aim_pointers.has(_aim_pointer_index)


func _player_screen_position() -> Vector2:
	if player == null or not is_instance_valid(player):
		return size * 0.5
	return player.get_global_transform_with_canvas().origin


func _input(event: InputEvent) -> void:
	if not visible:
		return
	if event is InputEventScreenTouch:
		var touch := event as InputEventScreenTouch
		if touch.pressed:
			_begin_touch(touch.index, touch.position)
		else:
			_end_touch(touch.index)
	elif event is InputEventScreenDrag:
		var drag := event as InputEventScreenDrag
		_drag_touch(drag.index, drag.position)
	else:
		return
	get_viewport().set_input_as_handled()


func _begin_touch(index: int, at: Vector2) -> void:
	if _stick_index == index or _button_touches.has(index) or _aim_pointers.has(index):
		_end_touch(index)
	if (
		_stick_index == -1
		and at.distance_to(stick_center()) <= STICK_RADIUS_PX + BUTTON_HIT_MARGIN_PX
	):
		_stick_index = index
		_update_stick(at)
		return
	var button := _button_at(at)
	if not button.is_empty():
		_press_button(index, button)
		return
	_aim_pointers[index] = at
	_aim_pointer_index = index


func _drag_touch(index: int, at: Vector2) -> void:
	if index == _stick_index:
		_update_stick(at)
	elif _aim_pointers.has(index):
		_aim_pointers[index] = at
		_aim_pointer_index = index


func _end_touch(index: int) -> void:
	if index == _stick_index:
		_stick_index = -1
		_stick_vector = Vector2.ZERO
		_release_stick_actions()
	if _button_touches.has(index):
		var action: String = _button_touches[index]
		_button_touches.erase(index)
		if not _button_touches.values().has(action):
			Input.action_release(action)
	if _aim_pointers.has(index):
		_aim_pointers.erase(index)
		_select_latest_pointer()
	queue_redraw()


func _select_latest_pointer() -> void:
	var indexes := _aim_pointers.keys()
	if indexes.is_empty():
		_aim_pointer_index = -1
		return
	_aim_pointer_index = int(indexes[indexes.size() - 1])


func _update_stick(at: Vector2) -> void:
	var offset := at - stick_center()
	var distance := minf(offset.length(), STICK_RADIUS_PX)
	if distance > 0.0:
		offset = offset.normalized() * distance
	else:
		offset = Vector2.ZERO
	_stick_vector = offset / STICK_RADIUS_PX
	var direction := Vector2.ZERO if distance <= 0.0 else offset.normalized()
	if distance >= STICK_DEAD_ZONE_PX:
		_last_stick_direction = direction
	var strength := 0.0
	if distance >= STICK_DEAD_ZONE_PX:
		strength = (distance - STICK_DEAD_ZONE_PX) / (STICK_RADIUS_PX - STICK_DEAD_ZONE_PX)
	var input_vector := direction * clampf(strength, 0.0, 1.0)
	_set_axis_action("move_left", -input_vector.x)
	_set_axis_action("move_right", input_vector.x)
	_set_axis_action("move_up", -input_vector.y)
	_set_axis_action("move_down", input_vector.y)
	var sprint_strength := distance / STICK_RADIUS_PX
	if sprint_strength >= STICK_SPRINT_THRESHOLD:
		Input.action_press("sprint", sprint_strength)
	else:
		Input.action_release("sprint")
	queue_redraw()


func _set_axis_action(action: String, strength: float) -> void:
	if strength <= 0.0:
		Input.action_release(action)
		return
	Input.action_press(action, clampf(strength, 0.0, 1.0))


func _release_stick_actions() -> void:
	for action: String in STICK_ACTIONS:
		Input.action_release(action)


func _button_at(at: Vector2) -> String:
	for action: String in BUTTON_ACTIONS:
		if at.distance_to(button_center(action)) <= BUTTON_RADIUS_PX + BUTTON_HIT_MARGIN_PX:
			return action
	return ""


func _press_button(index: int, action: String) -> void:
	if action in TOGGLE_ACTIONS:
		var on: bool = _toggle_states[action]
		_toggle_states[action] = not on
		if on:
			Input.action_release(action)
		else:
			Input.action_press(action)
		queue_redraw()
		return
	var already_held := _button_touches.values().has(action)
	_button_touches[index] = action
	if not already_held:
		Input.action_press(action)
	queue_redraw()


func reset_inputs() -> void:
	_release_stick_actions()
	for action: String in BUTTON_ACTIONS:
		Input.action_release(action)
	for action: String in TOGGLE_ACTIONS:
		_toggle_states[action] = false
	_stick_index = -1
	_stick_vector = Vector2.ZERO
	_last_stick_direction = Vector2.ZERO
	_button_touches.clear()
	_aim_pointers.clear()
	_aim_pointer_index = -1
	queue_redraw()


func _exit_tree() -> void:
	reset_inputs()


func _draw() -> void:
	var center := stick_center()
	draw_circle(center, STICK_RADIUS_PX, STICK_BASE_COLOR)
	draw_arc(center, STICK_RADIUS_PX, 0.0, TAU, 48, STICK_RING_COLOR, 2.0)
	draw_circle(center + _stick_vector * STICK_RADIUS_PX, BUTTON_RADIUS_PX, STICK_KNOB_COLOR)

	var font := ThemeDB.fallback_font
	for action: String in BUTTON_ACTIONS:
		var button := button_center(action)
		var color := BUTTON_ACTIVE_COLOR if _button_is_active(action) else BUTTON_COLOR
		draw_circle(button, BUTTON_RADIUS_PX, color)
		draw_arc(button, BUTTON_RADIUS_PX, 0.0, TAU, 32, BUTTON_RING_COLOR, 2.0)
		_draw_label(font, button, String(BUTTON_LABELS[action]))


func _button_is_active(action: String) -> bool:
	if action in TOGGLE_ACTIONS:
		return bool(_toggle_states[action])
	return _button_touches.values().has(action)


func _draw_label(font: Font, center: Vector2, label: String) -> void:
	var text_size := font.get_string_size(label, HORIZONTAL_ALIGNMENT_LEFT, -1.0, LABEL_FONT_SIZE)
	var at := center - Vector2(text_size.x * 0.5, -font.get_ascent(LABEL_FONT_SIZE) * 0.5)
	draw_string(
		font, at, label, HORIZONTAL_ALIGNMENT_LEFT, -1.0, LABEL_FONT_SIZE, BUTTON_TEXT_COLOR
	)
