class_name Meditation
extends Node

## The only refill in the game (D-MEDITATE): on neutral ground, out of combat,
## a player's hp and mana come back and the red's residue is wiped.
##
## It replaces #143's checkpoint rest, and the difference that matters is what
## it no longer does. A rest paid for its refill by rebuilding the floor's
## hostile roster on the spot. Meditation pays for nothing and rebuilds nothing:
## standing a roster back up is the leave timer's job now (D-ASCENT,
## `FloorState._restand_hostile_roster`), and it costs the floor its clear flag
## when it happens. Splitting the two is the whole of the B5 change here.
##
## A plain child of `arena.tscn` reached as `arena.meditation`, the same shape
## `GameOverFlow` and `FloorState` use. `Checkpoint.touch` decides *where* —
## its own room is the only trigger — and this decides *whether* and *what*.


func _arena() -> Arena:
	return get_parent() as Arena


## Attempts one meditation, and reports whether it landed. The player is named
## rather than swept for, exactly as `Arena.warp_to`'s mover is and for the same
## reason: this runs on the authority, where every connected body is in reach,
## so one player's meditation must not refill the session.
##
## The floor's clear flag, the run state and carried currency are deliberately
## untouched: a meditation is not a floor ending.
func try_meditate(player: PlayerActor) -> bool:
	var arena := _arena()
	if arena == null or not arena.is_multiplayer_authority():
		return false
	if player == null or player.is_dead or player.is_game_over:
		return false
	if not arena.is_neutral_ground(player):
		return false
	# The predicate mana is already spent under (D-MANA/D-RED), not a second
	# reading of it: a refill mid-swing would be the one way out of the pressure
	# the curve exists to apply.
	if player.verb_controller.is_in_combat():
		return false
	player.hp = player.hp_max
	player.mana_component.reset()
	# The second of D-EXHAUST's two clears; `GameOverFlow._respawn_player_after_death`
	# is the first. A body that meditated and stood up still carrying the spiral
	# would be walking back in already losing.
	var exhaustion_before := player.exhaustion_component.percent()
	player.exhaustion_component.reset()
	var exhaustion_after := player.exhaustion_component.percent()
	player.last_rest_at_ms = Time.get_ticks_msec()
	(
		EventSink
		. submit_meditate(
			{
				"actor": player.actor_id,
				"floor": arena.floor_index,
				"t_ms": Time.get_ticks_msec(),
				# Read around the clear rather than assumed from it, so the
				# frame stays true whatever depth the clear goes to (RFC 0006 A3).
				"exhaustion_cleared": exhaustion_before - exhaustion_after,
				"exhaustion_residue": exhaustion_after,
			}
		)
	)
	return true
