class_name Stairs
extends FloorTrigger

## The way down, and the only one. Built in code by `Arena._place_triggers` at
## the boss room's centre; the trigger scaffolding itself is `FloorTrigger`'s.

## Descent is the authority's call like every other floor-state decision
## (D-AUTH) — a client that decided it had descended would be announcing a floor
## the server has not built.
##
## Returns whether the touch actually descended: while anything hostile still
## stands the stairs are inert, because the floor's ending is the fight, not the
## walk to the door.
var _descended := false


func _ready() -> void:
	super()
	_build_stair_marker("STAIRS DOWN", "CLEAR FLOOR FIRST", Color(0.25, 0.86, 0.96, 1.0), true)


## The clear decision belongs to the server. The label is updated from that
## decision (and not from a client's local actor list), so a remote player does
## not mistake an incomplete replica for a live hostile.
func set_floor_clear(cleared: bool) -> void:
	var subtitle := get_node_or_null(SUBTITLE_NAME) as Label
	if subtitle == null:
		return
	subtitle.text = "STEP HERE TO DESCEND" if cleared else "CLEAR FLOOR FIRST"
	subtitle.add_theme_color_override(
		"font_color", Color(0.35, 1.0, 0.65, 1.0) if cleared else Color(0.25, 0.86, 0.96, 1.0)
	)


## A player can arrive before the last hostile falls. Polling the overlap after
## the clear keeps the stairs usable without requiring the player to step away
## and back into the one-tile trigger, and gives headless gameplay drivers the
## same interaction a human gets by standing on the exit.
func _physics_process(_delta: float) -> void:
	if _descended or not is_inside_tree() or not is_multiplayer_authority():
		return
	var arena := Arena.containing(self)
	if arena == null or not arena.is_floor_cleared():
		return
	for body: Node2D in get_overlapping_bodies():
		if touch(body):
			_descended = true
			return


func touch(body: Node2D) -> bool:
	if _descended or not is_inside_tree() or not is_multiplayer_authority():
		return false
	if not body is PlayerActor:
		return false
	var arena := Arena.containing(self)
	if arena == null or not arena.is_floor_cleared():
		return false
	# The false bottom (D-BOTTOM): on floor ten, only a body that went on.
	if not arena.run_bottom.gate_stairs(body as PlayerActor):
		return false
	_descended = true
	arena.floor_loader.load_floor(arena.floor_index + 1)
	return true
