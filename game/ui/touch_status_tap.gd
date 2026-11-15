class_name TouchStatusTap
extends Node

## A tap on a status strip entry (RFC 0018 H2, #1085). `TouchControls` takes
## every touch, and the pool panel is attached before it, so a tap would never
## reach the strip. This node is attached after the touch layer, so its `_input`
## runs first (Godot sends `_input` from the last node in the tree back to the
## first), and `touch_controls.gd` stays untouched.
##
## It takes a press only when it lands on a visible entry, no modal is up, and no
## touch control claims the point: the stick's core and the area around its
## centre, the D-pad's discs and the visible action buttons keep their input
## (operator resolution R3). The matching release is consumed too, so it never
## reaches `TouchControls` as a stray end. Every other touch passes through.

const LAYER_NAME := "TouchStatusTapLayer"
const NODE_NAME := "TouchStatusTap"
## How far around the stick's centre a tap yields to the stick. `TouchControls`
## starts the stick anywhere within `STICK_RADIUS_PX + BUTTON_HIT_MARGIN_PX`, but
## yielding that whole disc would cover the panel on a phone.
const STICK_CLEAR_PX := TouchControls.STICK_RADIUS_PX * 0.5

var player: PlayerActor = null
var strip: StatusStrip = null

## Touch indexes whose press this node took, so their release is taken too.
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


## True when a touch control owns `at`: the stick core, a D-pad disc, or a
## visible action button. Reads only public `TouchControls` accessors.
static func claimed(controls: TouchControls, at: Vector2) -> bool:
	if controls == null:
		return false
	if at.distance_to(controls.stick_center()) <= STICK_CLEAR_PX:
		return true
	var pad_reach := TouchControls.TURN_MOVE_BUTTON_RADIUS_PX + TouchControls.BUTTON_HIT_MARGIN_PX
	for action: String in controls.turn_move_actions():
		if at.distance_to(controls.turn_move_button_center(action)) <= pad_reach:
			return true
	var button_reach := TouchControls.BUTTON_RADIUS_PX + TouchControls.BUTTON_HIT_MARGIN_PX
	for action: String in controls.visible_button_actions():
		if at.distance_to(controls.button_center(action)) <= button_reach:
			return true
	return false


func _input(event: InputEvent) -> void:
	if not event is InputEventScreenTouch:
		return
	var touch := event as InputEventScreenTouch
	if not touch.pressed:
		if _taken.has(touch.index):
			_taken.erase(touch.index)
			get_viewport().set_input_as_handled()
		return
	var index := _entry_for(touch.position)
	if index < 0:
		return
	strip.toggle(index)
	_taken[touch.index] = true
	get_viewport().set_input_as_handled()


## The entry a press at `at` opens, or -1 when the press is not the strip's.
func _entry_for(at: Vector2) -> int:
	if player == null or strip == null or not is_instance_valid(player):
		return -1
	if player.screens != null and player.screens.active_touch_surface() != null:
		return -1
	var index := strip.entry_at(at)
	if index < 0 or claimed(_controls(), at):
		return -1
	return index


func _controls() -> TouchControls:
	return player.get_node_or_null("TouchControlsLayer/TouchControls") as TouchControls
