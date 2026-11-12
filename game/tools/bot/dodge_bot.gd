class_name DodgeBot
extends Node

## The scripted player the first-loop demo runs (RFC 0001 C6). It rolls through
## the swing and punishes the opening the roll bought — the pattern the shipped
## `dodge_then_strike` motif names, played over and over until the oracle names
## it back as a skill.
##
## Reactive rather than frame-scheduled, unlike `tools/play/play_driver.gd`: a
## fixed schedule can only produce dodges that happen to land on a wind-up, and
## the whole claim this loop tests is that the oracle notices a *pattern*, not a
## count.
##
## Deliberately plays *well* rather than panic-rolling. A roll costs 22 body
## against a 150 pool that refills only out of combat (D-MANA, D-BODYCOST), so a bot that
## spammed the roll would spend the run in the red and dead
## from the swings it failed to cover. One roll, timed at the swing, then the
## strike — which is both the surviving line and the one that reads as play.
##
## The decision (`choose_action`, `choose_move`) is kept apart from the requests
## that carry it out, the same split `EnemySquare.tick()` and
## `PlayerSocialAim.update_aim()` use, so a headless suite can drive the bot a
## frame at a time without a multiplayer peer. The requests are the ones the
## action panel and the touch D-pad make (D-INPUT), asked only on this body's
## own turn (D-TURN): a held key is one edge to the turn clock, so it would buy
## exactly one step (#346).

## Sixty seconds at the project's 60Hz tick. A square's cycle is about three
## seconds and `dodge_then_strike`'s threshold is twelve, so this leaves room
## for the approach and for the tells that open on somebody else.
const DEFAULT_FRAMES := 3600
const DEFAULT_SEED := 1
## How far the bot looks for something to fight. Wider than any verb's reach and
## wider than the square's own 320px aggro radius, so the bot commits to closing
## before the square has noticed it.
const PERCEPTION_PX := 900.0
## How near the two axes have to be before the seeded generator breaks the tie.
## Below this the bot simply closes on the wider gap, which is not a choice.
const AXIS_TIE_PX := 8.0
var actor: PlayerActor = null
var frame_count := DEFAULT_FRAMES
var seed_value := DEFAULT_SEED

var _rng := RandomNumberGenerator.new()
var _frame := 0
## The last decision this bot made, so the turn after a roll is the strike that
## answers it rather than a second roll at the next tell.
var _last_decision := ""


func _ready() -> void:
	_rng.seed = seed_value


func _process(_delta: float) -> void:
	step()
	if _frame >= frame_count:
		print(EventSink.play_events_line())
		get_tree().quit()


## One frame of play: at most one decision, and only on this body's own turn.
## Returns what it chose, or "" — which is what makes a seeded run's whole
## sequence assertable.
func step() -> String:
	_frame += 1
	if actor == null:
		return ""
	var arena := Arena.containing(actor)
	if arena != null and not arena.turn_controller.is_player_turn(actor):
		return ""
	# Read the floor's already-dispatched enemy once. Both decisions below use
	# this snapshot so one frame does not scan every actor three times.
	var enemy := nearest_enemy()
	var verb := choose_action(enemy)
	if verb != "":
		actor.request_battle_action(verb)
		_last_decision = verb
		return verb
	var move := choose_move(enemy)
	if move != "" and arena != null:
		arena.turn_controller.request_player_move_step(
			actor, TurnBasedCombat.TURN_MOVE_DIRECTIONS[move]
		)
	_last_decision = move
	return move


## The verb this frame asks for, or "". Pure: reads state and decides, requests
## nothing, so a suite can assert the read without owning the turn clock. A
## caller that already found the nearest enemy may pass it to avoid another
## actor scan.
func choose_action(enemy: EnemySquare = null) -> String:
	var target := enemy
	if target == null:
		target = nearest_enemy()
	if target == null:
		return ""
	# A square in reach tells on every turn, so rolling at every tell would never
	# leave a turn for the strike the roll bought.
	var answering_a_roll := _last_decision == "dodge"
	if (
		not answering_a_roll
		and _swing_is_imminent(target)
		and _off_cooldown("dodge")
		and _can_afford("dodge")
	):
		return "dodge"
	# A strike is only taken with a roll still in the tank. Without the reserve
	# the bot spends the bar between tells and then eats the swing on an empty
	# one, which is a run full of refused dodges rather than dodge-heavy play.
	# The strike that answers a roll is the exception: that roll is already paid.
	var reserve := 0.0 if answering_a_roll else _cost("dodge")
	if (
		actor.edge_distance_to(target) <= _reach("strike")
		and _off_cooldown("strike")
		and _can_afford("strike", reserve)
	):
		return "strike"
	return ""


## The move action that closes on the square, or "" when there is nothing to
## close on or the bot is already in reach. It accepts the same cached target as
## `choose_action` when called from `step`.
func choose_move(enemy: EnemySquare = null) -> String:
	var target := enemy
	if target == null:
		target = nearest_enemy()
	if target == null or actor.edge_distance_to(target) <= _reach("strike"):
		return ""
	var toward := target.global_position - actor.global_position
	if _axes_are_tied(toward):
		return _horizontal(toward) if _rng.randi() % 2 == 0 else _vertical(toward)
	return _horizontal(toward) if absf(toward.x) > absf(toward.y) else _vertical(toward)


## Whether the square's blow is about to land on this body, which is the one
## moment a roll is worth its 22 body.
func swing_is_imminent(enemy: EnemySquare = null) -> bool:
	var target := enemy
	if target == null:
		target = nearest_enemy()
	return target != null and _swing_is_imminent(target)


## The nearest living hostile square the bot can see. Squares only: an NPC is
## somebody to talk to, and a second player is not a sparring partner.
func nearest_enemy() -> EnemySquare:
	if actor == null:
		return null
	return actor.nearest_peer_in_range(PERCEPTION_PX, _is_not_a_live_square) as EnemySquare


## `nearest_peer_in_range`'s `exclude`: true means skip this one. Corpses are
## skipped along with everything that is not a square, because a killed body
## stays in the arena and would otherwise read as a fight still in progress.
func _is_not_a_live_square(peer: Actor) -> bool:
	return not (peer is EnemySquare) or peer.hp <= 0.0


## A tell's blow lands right after this body's next decision (D-TURN), and a
## dodge covers every blow that lands before the decision after it (D-WINDOW),
## so a pending attack aimed here is exactly when the roll pays — and the strike
## the bot takes on its following turn is what makes it `dodge_then_strike`.
func _swing_is_imminent(enemy: EnemySquare) -> bool:
	return enemy.is_telegraphing_at(actor) and enemy.has_pending_turn_attack()


## The gate's own reading, in the body's own turns (D-COOLDOWN), so the bot plays
## at the rhythm the game allows instead of hammering a key the gate will refuse.
func _off_cooldown(verb: String) -> bool:
	return actor.verb_controller.cooldown_remaining_turns(verb) <= 0


func _reach(verb: String) -> float:
	var spec: VerbSpec = actor.verb_controller.verb_params.get_spec(verb)
	return 0.0 if spec == null else spec.range


func _cost(verb: String) -> float:
	var spec: VerbSpec = actor.verb_controller.verb_params.get_spec(verb)
	return 0.0 if spec == null else spec.cost


## `reserve` is body the bot refuses to spend on this verb — what it is
## keeping back for another one.
func _can_afford(verb: String, reserve: float = 0.0) -> bool:
	return actor.body_component.can_spend(_cost(verb) + reserve)


func _axes_are_tied(toward: Vector2) -> bool:
	return absf(absf(toward.x) - absf(toward.y)) <= AXIS_TIE_PX


func _horizontal(toward: Vector2) -> String:
	return "move_right" if toward.x >= 0.0 else "move_left"


## Screen space, so a square below the player is reached by pressing *down*.
func _vertical(toward: Vector2) -> String:
	return "move_down" if toward.y >= 0.0 else "move_up"
