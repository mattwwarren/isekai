class_name TestSupport
extends RefCounted

## Shared construction for the B1 suites. Not a test suite itself — gdUnit4
## only collects `GdUnitTestSuite` subclasses.

const PLAYER_SCENE := "res://scenes/player_actor.tscn"
const ENEMY_SCENE := "res://scenes/enemy_square.tscn"
const ARENA_SCENE := "res://scenes/arena.tscn"


static func make_player(actor_id: String = "player:test") -> PlayerActor:
	var player: PlayerActor = load(PLAYER_SCENE).instantiate()
	player.actor_id = actor_id
	return player


static func make_enemy(actor_id: String = "enemy:test") -> EnemySquare:
	var enemy: EnemySquare = load(ENEMY_SCENE).instantiate()
	enemy.actor_id = actor_id
	enemy.disposition = -1.0
	return enemy


static func make_arena() -> Arena:
	return load(ARENA_SCENE).instantiate()


static func make_movement_component() -> MovementComponent:
	var component := MovementComponent.new()
	component.movement_params = MovementParams.new()
	return component


static func make_stamina_component() -> StaminaComponent:
	var component := StaminaComponent.new()
	component.stamina_params = StaminaParams.new()
	component.reset()
	return component


## The minimal ctx the contract accepts, so a suite only states the fields it
## is actually asserting on.
static func make_ctx(overrides: Dictionary = {}) -> Dictionary:
	var ctx := {
		"hp_pct": 100.0,
		"stamina_pct": 100.0,
		"target_kind": "none",
		"target_will_pct": null,
		"distance": 0.0,
		"enemies_in_range": 0,
		"ms_since_last_verb": 0,
		"last_verbs": [null, null, null],
		"telegraph_tier": 0,
		"floor": 0,
	}
	for key in overrides:
		ctx[key] = overrides[key]
	return ctx


static func make_event(overrides: Dictionary = {}) -> Dictionary:
	var event := {
		"id": "test-event",
		"t_ms": 0,
		"actor": "player:test",
		"verb": "observe",
		"outcome": "success",
		"target": null,
		"observers": [],
		"ctx": make_ctx(),
	}
	for key in overrides:
		event[key] = overrides[key]
	return event
