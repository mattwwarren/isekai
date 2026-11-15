class_name WarpMenu
extends Control

## Tab, and one button per checkpoint the player has actually stood on. Attached
## at runtime under the local player only — never baked into a replicated scene
## — the same way `Camera2D` and `AttentionLine` are, and for the same reason: a
## menu that rode every replicated copy would show every player where every
## *other* player had been.

const ROW_HEIGHT_PX := 28.0
const MENU_WIDTH_PX := 220.0
const MENU_MARGIN_PX := 16.0

var arena: Arena = null
## Whose menu this is. Set at attach time rather than walked to through
## `get_parent()`: `warp_to` runs on the server, where every connected body is
## in reach, so the one player a warp is allowed to move has to travel with the
## request instead of being inferred at the far end.
var player: PlayerActor = null

var _rows: VBoxContainer = null
var _keys: Array[String] = []


func _ready() -> void:
	visible = false
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	position = Vector2(MENU_MARGIN_PX, MENU_MARGIN_PX)
	size = Vector2(MENU_WIDTH_PX, ROW_HEIGHT_PX)
	_rows = VBoxContainer.new()
	_rows.name = "Rows"
	add_child(_rows)


func _unhandled_input(event: InputEvent) -> void:
	if not event.is_action_pressed("warp_menu"):
		return
	toggle()
	get_viewport().set_input_as_handled()


func toggle() -> void:
	visible = not visible
	if visible:
		refresh()


## Rebuilds the list off the arena's own record. Reading it rather than keeping
## a copy means a checkpoint the server never watched the player reach can never
## appear here, which is the whole point of recording it on the authority.
func refresh() -> void:
	_keys = []
	for child in _rows.get_children():
		_rows.remove_child(child)
		child.queue_free()
	if arena == null:
		return
	var keys: Array = arena.floor_state.visited_checkpoints.keys()
	keys.sort_custom(_before)
	for key: String in keys:
		_keys.append(key)
		var button := Button.new()
		button.text = label_for(key)
		button.pressed.connect(select.bind(key))
		_rows.add_child(button)
	size = Vector2(MENU_WIDTH_PX, ROW_HEIGHT_PX * maxf(1.0, float(_keys.size())))


## What a checkpoint button says: the floor it returns to, named as the rest of
## the game names floors ("Floor 2"). One checkpoint per floor (A2), so the floor
## alone is unambiguous. A key with no floor reads "Checkpoint".
static func label_for(key: String) -> String:
	var floor_number := Arena.floor_from_checkpoint_key(key)
	return "Floor %d" % floor_number if floor_number >= 0 else "Checkpoint"


## Shallowest floor first, then by room. A plain `sort()` compares
## `"<floor>:<room>"` as text, which puts floor 10 above floor 2 — inert while
## every cross-floor warp was refused outright, a mis-aimed list now that they
## are not.
static func _before(left: String, right: String) -> bool:
	var left_floor := Arena.floor_from_checkpoint_key(left)
	var right_floor := Arena.floor_from_checkpoint_key(right)
	if left_floor != right_floor:
		return left_floor < right_floor
	return left < right


## What the menu is currently offering, in the order it draws them.
func entries() -> Array[String]:
	return _keys


func select(key: String) -> bool:
	if arena == null or player == null:
		return false
	var warped := arena.warp_to(key, player)
	if warped:
		visible = false
	return warped
