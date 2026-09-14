extends GdUnitTestSuite

# "Floor clear is every hostile dead or non-hostile" (D-SOCIAL) — which is the
# whole reason thirteen verbs are beatable without a strike. Driven through the
# public `evaluate_floor_clear()` rather than real physics frames, the same
# split `EnemySquare.tick()` already uses so a suite can decide the timing.

var _arena: Arena
var _player: PlayerActor
var _fired := 0


func before_test() -> void:
	EventSink.clear()
	_fired = 0
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena.floor_clear.connect(_on_floor_clear)
	_player = auto_free(TestSupport.make_player())
	_arena.actors.add_child(_player, true)
	_player.global_position = Vector2.ZERO
	# The evaluator now refuses to clear the empty pre-load arena. Load the real
	# opening floor, then remove its fixture actors so these tests still control
	# the exact hostile set they are asserting on.
	_arena.floor_loader.load_floor(0)
	for child in _arena.actors.get_children():
		if child is not PlayerActor:
			_arena.actors.remove_child(child)
			child.free()


func after_test() -> void:
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func test_floor_clear_signal_fires_once_when_every_hostile_is_dead_or_non_hostile() -> void:
	var dead: EnemySquare = auto_free(
		TestSupport.add_enemy_to_arena(_arena, "enemy:dead", Vector2(200.0, 0.0))
	)
	var yielded: EnemySquare = auto_free(
		TestSupport.add_enemy_to_arena(_arena, "enemy:yielded", Vector2(60.0, 0.0))
	)
	dead.hp = 0.0
	yielded.disposition = 0.0
	yielded.enter_break_state("yield", 30000)

	assert_bool(_arena.evaluate_floor_clear()).is_true()
	assert_int(_fired).is_equal(1)

	_arena.evaluate_floor_clear()
	(
		assert_int(_fired)
		. override_failure_message("floor_clear is a one-shot, not a per-tick heartbeat")
		. is_equal(1)
	)


func test_floor_clear_does_not_fire_while_a_hostile_still_stands() -> void:
	auto_free(TestSupport.add_enemy_to_arena(_arena, "enemy:alive", Vector2(200.0, 0.0)))
	assert_bool(_arena.evaluate_floor_clear()).is_false()
	assert_int(_fired).is_equal(0)


## Fleeing and betraying take a square out of *your* fight, not off the floor —
## it is still hostile and still there. Only yield and follow clear it.
func test_floor_clear_does_not_fire_while_a_flee_or_betray_actor_remains_hostile() -> void:
	var fleeing: EnemySquare = auto_free(
		TestSupport.add_enemy_to_arena(_arena, "enemy:fleeing", Vector2(200.0, 0.0))
	)
	var betraying: EnemySquare = auto_free(
		TestSupport.add_enemy_to_arena(_arena, "enemy:betraying", Vector2(240.0, 0.0))
	)
	fleeing.enter_break_state("flee", 12000)
	betraying.enter_break_state("betray", 15000)

	(
		assert_bool(_arena.evaluate_floor_clear())
		. override_failure_message("a fleeing or betraying square is still a hostile on the floor")
		. is_false()
	)
	assert_int(_fired).is_equal(0)

	fleeing.disposition = 0.0
	betraying.disposition = 0.0
	assert_bool(_arena.evaluate_floor_clear()).is_true()
	assert_int(_fired).is_equal(1)


## The literal acceptance criterion: a floor cleared by talking, and a ring
## buffer with no strike anywhere in it.
func test_clearing_a_floor_with_observe_then_persuade_only_emits_zero_strikes() -> void:
	var enemy: EnemySquare = auto_free(
		TestSupport.add_enemy_to_arena(_arena, "enemy:talkable", Vector2(60.0, 0.0))
	)
	enemy.disposition = -0.4

	_player.verb_controller.resolve("observe", {"target": enemy})
	var attempts := 0
	while not enemy.is_will_broken() and attempts < 200:
		_player.stamina_component.reset()
		_player.cooldowns.clear()
		_player.verb_controller.resolve("persuade", {"target": enemy})
		attempts += 1

	assert_str(enemy.will_break_state).is_equal("yield")
	assert_bool(_arena.evaluate_floor_clear()).is_true()
	assert_int(_fired).is_equal(1)
	for event: Dictionary in EventSink.events():
		(
			assert_str(event["verb"])
			. override_failure_message("a floor cleared by talking must contain no strike")
			. is_not_equal("strike")
		)


func _on_floor_clear() -> void:
	_fired += 1
