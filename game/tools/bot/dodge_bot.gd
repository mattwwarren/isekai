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
## Deliberately plays *well* rather than panic-rolling. A roll costs 22 stamina
## against a 100 bar that refills at 18/s after a 0.6s pause, so a bot that
## spammed the roll would spend the run refused by the stamina gate and dead
## from the swings it failed to cover. One roll, timed at the swing, then the
## strike — which is both the surviving line and the one that reads as play.
##
## The decision (`choose_action`) is kept apart from the `Input` presses that
## carry it out, the same split `EnemySquare.tick()` and
## `PlayerActor.update_social_aim()` use, so a headless suite can drive the bot
## a frame at a time without a multiplayer peer or a real 900ms tell.

## Sixty seconds at the project's 60Hz tick. A square's cycle is about three
## seconds and `dodge_then_strike`'s threshold is twelve, so this leaves room
## for the approach and for the tells that open on somebody else.
const DEFAULT_FRAMES := 3600
const DEFAULT_SEED := 1
const PHYSICS_FPS := 60.0
## Every action `_press` can put down. The one shared source of truth for the
## bot's pressable vocabulary, so a test that force-releases them (guarding
## against the cross-suite `Input`-leak this bot's own suite once shipped)
## cannot silently fall out of sync with a verb added here.
const PRESSABLE_ACTIONS: Array[String] = [
	"dodge",
	"strike",
	"move_left",
	"move_right",
	"move_up",
	"move_down",
]
## How far the bot looks for something to fight. Wider than any verb's reach and
## wider than the square's own 320px aggro radius, so the bot commits to closing
## before the square has noticed it.
const PERCEPTION_PX := 900.0
## How close to the swing the roll goes in. Dodge's i-frame window is 260ms, so
## a roll started this near the resolve still covers the blow — which is the
## read the game asks a player for, and the reason the bot lives long enough to
## earn anything. It is also what puts the following strike inside
## `dodge_then_strike`'s 500ms gap: a roll at the top of the tell would leave
## most of a second between the two and the pattern would never match.
const DODGE_LEAD_MS := 150.0
## A press has to survive into the next physics tick to be seen as
## `is_action_just_pressed`, so it is held for two frames — the same spacing
## `play_driver.gd`'s schedule uses between a press and its release.
const HOLD_FRAMES := 2
## How near the two axes have to be before the seeded generator breaks the tie.
## Below this the bot simply closes on the wider gap, which is not a choice.
const AXIS_TIE_PX := 8.0
## Where the bot takes its body before the sparring square arrives. The floor
## puts the entry room's personas at that room's centre and puts the player
## there too, and a square picks the nearest opponent of *any* kind — so a
## partner spawned on top of that crowd spends the run killing NPCs. Both
## offsets stay well inside the 6x6-tile entry room's 96px half-extent (see the
## oracle's `floors/layout.ENTRY_SIZE`).
const SPARRING_CLEARANCE := Vector2(-64.0, 0.0)
## Where the sparring square is put, in pixels from the body it is there to
## fight. Inside strike range, so the first tell arrives without an approach.
const SPARRING_OFFSET := Vector2(0.0, 48.0)
const SPARRING_ACTOR_ID := "enemy:sparring"
## A killed square is not removed from the arena — it stays at zero hp, and the
## floor only remembers that it died — so the bot both skips corpses when it
## looks for something to fight and waits this long before standing a fresh
## partner up, rather than spawning one on the frame the last blow landed.
const RESPAWN_DELAY_FRAMES := 60

var actor: Actor = null
## Optional. With one, the bot spawns itself a sparring square once the floor is
## up; without one — every unit test — it only reads what is already there.
var arena: Arena = null
var frame_count := DEFAULT_FRAMES
var seed_value := DEFAULT_SEED

var _rng := RandomNumberGenerator.new()
var _frame := 0
var _held := ""
var _release_frame := 0
var _ready_frame: Dictionary[String, int] = {}
var _sparring_count := 0
var _next_spawn_frame := 0


func _ready() -> void:
	_rng.seed = seed_value


func _process(_delta: float) -> void:
	step()
	if _frame >= frame_count:
		print(EventSink.play_events_line())
		get_tree().quit()


## One frame of play: releases whatever was held, then presses at most one
## action. Returns what it pressed, or "" — which is what makes a seeded run's
## whole sequence assertable.
func step() -> String:
	_frame += 1
	_release_expired()
	_ensure_sparring_partner()
	if actor == null or _held != "":
		return ""
	var verb := choose_action()
	if verb != "":
		_press(verb, HOLD_FRAMES)
		_ready_frame[verb] = _frame + cooldown_frames(verb)
		return verb
	# One frame's worth: a movement press is re-decided every frame, and the
	# release at the top of the next `step()` lands before any physics tick
	# reads the action, so a sustained walk reads as held rather than as tapping.
	var move := choose_move()
	if move != "":
		_press(move, 1)
	return move


## The verb this frame asks for, or "". Pure: reads state and decides, presses
## nothing, so a suite can assert the read without owning the input stack.
func choose_action() -> String:
	var enemy := nearest_enemy()
	if enemy == null:
		return ""
	if _swing_is_imminent(enemy) and _off_cooldown("dodge") and _can_afford("dodge"):
		return "dodge"
	# A strike is only taken with a roll still in the tank. Without the reserve
	# the bot spends the bar between tells and then eats the swing on an empty
	# one, which is a run full of refused dodges rather than dodge-heavy play.
	if (
		actor.edge_distance_to(enemy) <= _reach("strike")
		and _off_cooldown("strike")
		and _can_afford("strike", _cost("dodge"))
	):
		return "strike"
	return ""


## The move action that closes on the square, or "" when there is nothing to
## close on or the bot is already in reach.
func choose_move() -> String:
	var enemy := nearest_enemy()
	if enemy == null or actor.edge_distance_to(enemy) <= _reach("strike"):
		return ""
	var toward := enemy.global_position - actor.global_position
	if _axes_are_tied(toward):
		return _horizontal(toward) if _rng.randi() % 2 == 0 else _vertical(toward)
	return _horizontal(toward) if absf(toward.x) > absf(toward.y) else _vertical(toward)


## Whether the square's blow is about to land on this body, which is the one
## moment a roll is worth its 22 stamina.
func swing_is_imminent() -> bool:
	var enemy := nearest_enemy()
	return enemy != null and _swing_is_imminent(enemy)


## The nearest living hostile square the bot can see. Squares only: an NPC is
## somebody to talk to, and a second player is not a sparring partner.
func nearest_enemy() -> EnemySquare:
	if actor == null:
		return null
	return actor.nearest_peer_in_range(PERCEPTION_PX, _is_not_a_live_square) as EnemySquare


## A verb's own cooldown, in frames. Read off the verb table rather than tuned
## here, so the bot plays at the rhythm the game allows instead of hammering a
## key the gate will refuse.
func cooldown_frames(verb: String) -> int:
	var spec: VerbSpec = actor.verb_controller.verb_params.get_spec(verb)
	if spec == null:
		return 1
	return int(ceil(spec.cooldown_ms / 1000.0 * PHYSICS_FPS))


## Floor generation puts hostiles in chambers and the player in the entry room
## (see the oracle's `floors/roster.generate_roster`), so a bot that only ever
## read the floor would have nothing to dodge without solving pathfinding
## first. One square beside the player is the fight this loop is about, stood
## back up whenever the last one falls: twelve crossings of `dodge_then_strike`
## is more play than one square's hp bar survives.
func _ensure_sparring_partner() -> void:
	if arena == null or actor == null or _frame < _next_spawn_frame:
		return
	if arena.floor_state.floor_doc.is_empty() or nearest_enemy() != null:
		return
	if _sparring_count == 0:
		actor.global_position += SPARRING_CLEARANCE
	_sparring_count += 1
	_next_spawn_frame = _frame + RESPAWN_DELAY_FRAMES
	arena.spawn_enemy(
		actor.global_position + SPARRING_OFFSET, 0, "%s:%d" % [SPARRING_ACTOR_ID, _sparring_count]
	)


## `nearest_peer_in_range`'s `exclude`: true means skip this one. Corpses are
## skipped along with everything that is not a square, because a killed body
## stays in the arena and would otherwise read as a fight still in progress.
func _is_not_a_live_square(peer: Actor) -> bool:
	return not (peer is EnemySquare) or peer.hp <= 0.0


func _swing_is_imminent(enemy: EnemySquare) -> bool:
	if not enemy.is_telegraphing_at(actor):
		return false
	var span := float(enemy.telegraph_params.ms_for_tier(enemy.current_tier))
	return span * (1.0 - enemy.telegraph_progress()) <= DODGE_LEAD_MS


func _off_cooldown(verb: String) -> bool:
	return _frame >= int(_ready_frame.get(verb, 0))


func _reach(verb: String) -> float:
	var spec: VerbSpec = actor.verb_controller.verb_params.get_spec(verb)
	return 0.0 if spec == null else spec.range


func _cost(verb: String) -> float:
	var spec: VerbSpec = actor.verb_controller.verb_params.get_spec(verb)
	return 0.0 if spec == null else spec.cost


## `reserve` is stamina the bot refuses to spend on this verb — what it is
## keeping back for another one.
func _can_afford(verb: String, reserve: float = 0.0) -> bool:
	return actor.stamina_component.can_spend(_cost(verb) + reserve)


func _axes_are_tied(toward: Vector2) -> bool:
	return absf(absf(toward.x) - absf(toward.y)) <= AXIS_TIE_PX


func _horizontal(toward: Vector2) -> String:
	return "move_right" if toward.x >= 0.0 else "move_left"


## Screen space, so a square below the player is reached by pressing *down*.
func _vertical(toward: Vector2) -> String:
	return "move_down" if toward.y >= 0.0 else "move_up"


func _press(action: String, hold_frames: int) -> void:
	Input.action_press(action)
	_held = action
	_release_frame = _frame + hold_frames


func _release_expired() -> void:
	if _held == "" or _frame < _release_frame:
		return
	Input.action_release(_held)
	_held = ""
