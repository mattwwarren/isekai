class_name Meditation
extends Node

## The only refill in the game (D-MEDITATE): on neutral ground, out of combat,
## a player's hp, mana, and ceiling spent on the downed panel come back, and
## the red's residue clears to whatever depth calm allows.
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

## The exhaustion a meditation clears with no calm bonus (D-CALM). The oracle's
## `calm_bonus` is additive over this and its cap is sized so a fully-grown
## body always reaches a full clear regardless of what this base is — see
## `CALM_BONUS_CAP` in `oracle/isekai_oracle/domain/vitals.py`. This constant
## is the game's own half of that split and has no oracle twin. Tune at
## hardening.
const BASE_DEPTH := 40.0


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
	# D-DOWNED's temporary ceiling reduction is what this restores (D-MEDITATE,
	# RFC 0007 B1). The scar's cut (`RunState.apply_to_player`) and the vitals
	# bonus (`PlayerActor.apply_vitals`) are `hp_max`'s other independent
	# writers and are never touched here.
	player.hp_max += player._downed_ceiling_spent
	player._downed_ceiling_spent = 0.0
	player.hp = player.hp_max
	player.mana_component.reset()
	# The second of D-EXHAUST's two clears; `GameOverFlow._respawn_player_after_death`
	# is the first, and stays a full `reset()` — a dead body carries nothing
	# forward. A meditating body is different: it is still descending, so what
	# clears is bounded by how deep it has learned to meditate (D-CALM), and
	# what does not clear is residue carried to the next floor on purpose
	# (D-MEDITATE).
	var exhaustion_before := player.exhaustion_component.percent()
	player.exhaustion_component.clear_to_depth(BASE_DEPTH + player.calm_bonus)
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
