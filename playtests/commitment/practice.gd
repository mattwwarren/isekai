class_name Practice
extends RefCounted

## One private, offline fixture. The only differences are placed attributes.
const REVISION := "practice-1"
const SEED := 20270101
const HIT := "hit"
const EMPTY := "empty"
const SHORTFALL := "shortfall"
const WINDOW := 2 * TimelineClock.BASE_INTERVAL_TICKS
const PARAMS: VerbParams = preload("res://resources/defaults/verb_params.tres")
const BODY: BodyParams = preload("res://resources/defaults/body_params.tres")
const PLAYER := preload("res://scenes/player_actor.tscn")
const GRUNT := preload("res://scenes/enemy_square.tscn")
const POSITIONS := {
	"A": Vector2(-72, 0), "B": Vector2(0, -72), "C": Vector2(72, 0), "D": Vector2(0, 72)
}


static func snapshot(specialist := false, revision := 1) -> Dictionary:
	var player: Actor = PLAYER.instantiate()
	var grunt: Actor = GRUNT.instantiate()
	var state := {
		"revision": revision,
		"window": 0,
		"tick": 0,
		"actor": "you",
		"seed": SEED,
		"fixture": REVISION,
		"incoming": false,
		"reactions": false,
		"dex": ActorAttributes.NEUTRAL + (20.0 if specialist else 0.0),
		"str": ActorAttributes.NEUTRAL + (1.0 if specialist else 0.0),
		"body": BODY.max_body,
		"player_extent": player.half_extent(),
		"grunt_extent": grunt.half_extent(),
		"positions": POSITIONS.duplicate(),
		"hp": {"A": 10.0, "B": 10.0, "C": 10.0, "D": 10.0},
	}
	player.free()
	grunt.free()
	return state


static func chart(state: Dictionary, targets: Array) -> Dictionary:
	# Practice admits only comfortable, person-aimed strikes.
	return {
		"actor": state.actor,
		"window": state.window,
		"revision": state.revision,
		"targets": targets.duplicate()
	}
