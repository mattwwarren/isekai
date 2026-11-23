class_name TouchStatusTap
extends Node

## A tap on a status strip target (RFC 0018 H2, #1085). `TouchControls` takes
## every touch, and the pool panel is attached before it, so a tap would never
## reach the strip. This node is attached after the touch layer, so its `_input`
## runs first (Godot sends `_input` from the last node in the tree back to the
## first), and `touch_controls.gd` stays untouched.
##
## It takes a press only when it lands on a strip target (an entry row, the "+N more"
## or summary line, or a point inside the open list), no modal is up, and no touch
## control claims the point: the stick's core and the area around its centre, the
## D-pad's discs, the visible action buttons and a downed body's keep circles keep
## their input (operator resolutions R3 and R8, also inside the open list's bounds).
## The matching release is consumed too, so it never reaches `TouchControls` as a
## stray end. A press in the list is a tap or a scroll: a drag past `SLOP_PX`
## scrolls the list and its release is not a tap. Every other touch passes through.
##
## No yield for the docked battle bar: this node exists only with touch controls,
## which hide the bar, and the strip and the list end above the bar whenever it shows.

const LAYER_NAME := "TouchStatusTapLayer"
const NODE_NAME := "TouchStatusTap"
## How far around the stick's centre a tap yields to the stick. `TouchControls`
## starts the stick anywhere within `STICK_RADIUS_PX + BUTTON_HIT_MARGIN_PX`, but
## yielding that whole disc would cover the panel on a phone. Full size: `claimed` scales it
## with the cluster (#1166).
const STICK_CLEAR_PX := TouchControls.STICK_RADIUS_PX * 0.5
## How far a press in the list may move and still be a tap, in viewport pixels.
const SLOP_PX := 8.0

var player: PlayerActor = null
var strip: StatusStrip = null

## Touch index -> {start, moved, list} for each press this node took, so its drags and its
## release are taken too.
var _taken: Dictionary = {}


## Builds the tap layer for `player`'s `strip` and adds it as `player`'s last
## child. The one place the order lives: `PlayerLocalSurfaces` and the suite both
## call it.
static func attach(owner_player: PlayerActor, status: StatusStrip) -> CanvasLayer:
	var layer := CanvasLayer.new()
	layer.name = LAYER_NAME
	var tap := TouchStatusTap.new()
	tap.name = NODE_NAME
	tap.player = owner_player
	tap.strip = status
	layer.add_child(tap)
	owner_player.add_child(layer)
	return layer


## True when a touch control owns `at`: the stick core, a D-pad disc, a visible action
## button, or a downed body's keep circle. Reads only public `TouchControls` accessors
## and the public `TouchKeepLayout.entry_at`, the hit rule `_begin_touch` applies.
static func claimed(controls: TouchControls, at: Vector2) -> bool:
	if controls == null:
		return false
	if at.distance_to(controls.stick_center()) <= STICK_CLEAR_PX * TouchLayout.scale_of(controls):
		return true
	var pad_reach := TouchLayout.dpad_button_radius(controls) + TouchControls.BUTTON_HIT_MARGIN_PX
	for action: String in controls.turn_move_actions():
		if at.distance_to(controls.turn_move_button_center(action)) <= pad_reach:
			return true
	var button_reach := TouchLayout.button_radius(controls) + TouchControls.BUTTON_HIT_MARGIN_PX
	for action: String in controls.visible_button_actions():
		if at.distance_to(controls.button_center(action)) <= button_reach:
			return true
	if TouchBottomRow.claims(controls, at):
		return true
	var keep := TouchKeepLayout.entry_at(
		at,
		controls.downed_keep_actions(),
		controls.size,
		TouchKeepLayout.with_bottom_margin(controls.safe_insets(), controls.safe_bottom_margin())
	)
	return not keep.is_empty()


func _input(event: InputEvent) -> void:
	if event is InputEventScreenTouch:
		var touch := event as InputEventScreenTouch
		if touch.pressed:
			_press(touch.index, touch.position)
		else:
			_release(touch.index)
	elif event is InputEventScreenDrag:
		var drag := event as InputEventScreenDrag
		_drag(drag.index, drag.relative)


func _press(index: int, at: Vector2) -> void:
	var target := _target_for(at)
	if target == StatusStrip.TARGET_NONE:
		return
	var in_list := target == StatusStrip.TARGET_LIST
	_taken[index] = {"start": at, "moved": 0.0, "list": in_list}
	if not in_list:
		strip.activate(target)
	get_viewport().set_input_as_handled()


func _drag(index: int, relative: Vector2) -> void:
	if not _taken.has(index):
		return
	var held: Dictionary = _taken[index]
	if held["list"]:
		held["moved"] = float(held["moved"]) + relative.length()
		strip.list().scroll_by(-relative.y)
	get_viewport().set_input_as_handled()


func _release(index: int) -> void:
	if not _taken.has(index):
		return
	var held: Dictionary = _taken[index]
	_taken.erase(index)
	if held["list"] and float(held["moved"]) < SLOP_PX:
		strip.activate(StatusStrip.TARGET_LIST, held["start"])
	get_viewport().set_input_as_handled()


## The strip target a press at `at` takes, or `TARGET_NONE` when the press is not the strip's.
func _target_for(at: Vector2) -> int:
	if player == null or strip == null or not is_instance_valid(player):
		return StatusStrip.TARGET_NONE
	if player.screens != null and player.screens.active_touch_surface() != null:
		return StatusStrip.TARGET_NONE
	if claimed(_controls(), at):
		return StatusStrip.TARGET_NONE
	return strip.target_at(at)


func _controls() -> TouchControls:
	return player.get_node_or_null("TouchControlsLayer/TouchControls") as TouchControls
