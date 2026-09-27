extends GdUnitTestSuite

## D-CLOCK and D-SPEED as RFC 0009 B1 builds them: one authority-owned integer
## clock, a `speed` and a `next_at` on every body, and the beat — the player's
## decision resolves first, then every hostile action due before that player's
## next decision lands in clock order. At uniform speed it must read exactly as
## the one-action-per-rotation turn it replaced.

const _SEED := 20260927

var _arena: Arena
var _player: PlayerActor


func before_test() -> void:
	EventSink.clear()
	DamageNumbers.clear()
	_arena = _make_fight_arena()
	_player = _add_player(_arena)


func after_test() -> void:
	EventSink.clear()
	DamageNumbers.clear()
	TestSupport.assert_input_flag_clear(self)


## Captured against the pre-clock `TurnBasedCombat` before it changed: a scripted
## four-decision fight against two hostiles, every speed at 1.0. Verb and outcome
## only, since which of two equally-due hostiles lands first is the seeded
## tie-break's to decide, not tree order's; each beat's hostile events are checked
## separately to come from both hostiles once.
func test_uniform_speed_resolves_the_pre_clock_event_sequence() -> void:
	_add_enemy(_arena, "enemy:left", Vector2(-40.0, 0.0))
	var right := _add_enemy(_arena, "enemy:right", Vector2(40.0, 0.0))
	var turns := _arena.turn_controller
	turns.begin_battle(_player)
	assert_int(turns.pending_attack_count(_player)).is_equal(2)

	var beats: Array = []
	_player.verb_controller.resolve("observe", {"target": right})
	beats.append(_take_events())
	_player.verb_controller.resolve("dodge", {})
	beats.append(_take_events())
	_player.verb_controller.resolve("strike", {"target": right})
	beats.append(_take_events())
	_player.verb_controller.resolve("block", {})
	beats.append(_take_events())

	var expected := [
		[["observe", "success"], ["strike", "success"], ["strike", "success"]],
		[["dodge", "success"], ["strike", "fail"], ["strike", "fail"]],
		[["strike", "success"], ["strike", "fail"], ["strike", "fail"]],
		[["block", "success"], ["strike", "fail"], ["strike", "fail"]],
	]
	assert_int(beats.size()).is_equal(expected.size())
	for beat: int in beats.size():
		var events: Array = beats[beat]
		var shape: Array = []
		var hostiles: Array = []
		for event: Array in events:
			shape.append([event[1], event[2]])
		for event: Array in events.slice(1):
			hostiles.append(event[0])
		hostiles.sort()
		assert_array(shape).override_failure_message("beat %d: %s" % [beat + 1, events]).is_equal(
			expected[beat]
		)
		assert_str(str(events[0][0])).is_equal(_player.actor_id)
		assert_array(hostiles).is_equal(["enemy:left", "enemy:right"])
	assert_int(turns.turn_index).is_equal(5)


func _take_events() -> Array:
	var taken: Array = []
	for event: Dictionary in EventSink.events():
		taken.append([str(event["actor"]), str(event["verb"]), str(event["outcome"])])
	EventSink.clear()
	return taken


func _make_fight_arena() -> Arena:
	var arena: Arena = auto_free(TestSupport.make_arena())
	add_child(arena)
	arena.turn_controller.enabled = true
	arena.run_state.run_seed = _SEED
	return arena


func _add_player(arena: Arena) -> PlayerActor:
	var player: PlayerActor = auto_free(TestSupport.make_player())
	arena.actors.add_child(player, true)
	player.global_position = Vector2.ZERO
	return player


func _add_enemy(arena: Arena, actor_id: String, at: Vector2) -> EnemySquare:
	return auto_free(TestSupport.add_enemy_to_arena(arena, actor_id, at))
