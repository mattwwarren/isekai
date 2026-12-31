class_name FullRunPress
extends RefCounted

## The full-run bot's battle presses (#1318). A backlash (D-BACKLASH) can turn a
## press into a verb that spends no turn, and then it never runs out, so a press
## that leaves the turn open is not repeated on that turn: the bot takes a board
## step toward the nearest hostile instead, and gives up after a bounded number of
## steps that spend nothing. It learns this from what happened, never from the
## hidden mapping. It reads no clock and no RNG (D-WALL).

const REASON := "stuck-free-action"
const STALL_DECISIONS := 20

## The `turns_taken` the two below belong to.
var _turn := -1
## The verbs pressed on this turn that spent nothing.
var _free: Dictionary = {}
var _stalls := 0


## Presses `verb`, or steps if it already came out free this turn. "" or the failure reason.
func press(arena: Arena, body: PlayerActor, verb: String, target: Actor) -> String:
	var turns := arena.turn_controller
	var turn := body.turns_taken
	if turn != _turn:
		_turn = turn
		_free.clear()
		_stalls = 0
	if not _free.has(verb):
		var mode := body.movement_component.mode
		var layer := body.height_layer
		body.request_battle_action(verb, target)
		if body.turns_taken == turn and turns.is_combat_for(body) and turns.is_player_turn(body):
			_free[verb] = true
			# Let go of a stance this press put on: the bot holds no key.
			if body.movement_component.mode != mode:
				body.verb_controller.release_stance(VerbParams.SNEAK)
			if body.height_layer != layer:
				body.verb_controller.release_stance(VerbParams.CROUCH)
		return ""
	if not turns.is_player_turn(body):
		return ""
	var hostile := FullRunTargets.nearest_hostile(arena, body)
	var delta := Vector2.ZERO if hostile == null else hostile.global_position - body.global_position
	turns.request_player_move_step(
		body, FullRunPolicy.step_direction(delta, FullRunBot.STEP_ALIGN_PX)
	)
	if body.turns_taken != turn:
		return ""
	_stalls += 1
	return "%s:%s" % [REASON, verb] if _stalls >= STALL_DECISIONS else ""
