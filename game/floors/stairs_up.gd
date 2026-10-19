class_name StairsUp
extends FloorTrigger

## The way back (D-ASCENT), and the reason neutral ground is reachable at all:
## every floor past the first has one in its entry room, landing the player at
## the previous floor's stairs down. Built in code by `Arena._place_triggers`;
## the trigger scaffolding itself is `FloorTrigger`'s.
##
## Unlike `Stairs` this needs no clear flag and no overlap polling. Going back up
## is never gated on ending the floor — a player who cannot win the fight in
## front of them is exactly who the stairs up are for — so a `body_entered` is
## the whole of the interaction.

var _ascending := false


func _ready() -> void:
	super()
	_build_stair_marker("STAIRS UP", "RETURN TO PREVIOUS FLOOR", Color(1.0, 0.76, 0.3, 1.0), false)


func touch(body: Node2D) -> bool:
	if _ascending or not is_inside_tree() or not is_multiplayer_authority():
		return false
	if not body is PlayerActor:
		return false
	var arena := Arena.containing(self)
	if arena == null:
		return false
	var player := body as PlayerActor
	print(
		FloorTransitions.ascent_log_line(
			FloorTransitions.ASCENT_STAGE_TOUCH,
			arena.floor_index,
			FloorTransitions.ascent_target(arena.floor_index),
			player.actor_id
		)
	)
	_ascending = true
	if arena.floor_transitions.ascend(player):
		return true
	_ascending = false
	return false
