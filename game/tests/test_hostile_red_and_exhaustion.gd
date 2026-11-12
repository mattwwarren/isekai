extends GdUnitTestSuite

# D-MANA/D-RED/D-EXHAUST are symmetric: a hostile driven past empty rolls under
# the same code path a player does. There is no hostile branch to test — that is
# the claim — so what these cases pin is that the shared path actually reaches a
# hostile caller, which it did not before `Actor.is_opponent_of` existed.

var _arena: Arena
var _player: PlayerActor
var _enemy: EnemySquare


func before_test() -> void:
	EventSink.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_player = auto_free(TestSupport.make_player())
	_arena.actors.add_child(_player, true)
	_player.global_position = Vector2.ZERO
	_enemy = auto_free(TestSupport.add_enemy_to_arena(_arena, "enemy:near", Vector2(40.0, 0.0)))
	_arena.run_state.run_seed = 1


func after_test() -> void:
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func test_a_hostile_beside_a_player_is_in_combat_too() -> void:
	(
		assert_bool(_enemy.verb_controller._in_combat())
		. override_failure_message("the old hostile-only check asked the wrong question here")
		. is_true()
	)


func test_a_hostile_alone_with_other_hostiles_is_not_in_combat() -> void:
	var other: EnemySquare = auto_free(
		TestSupport.add_enemy_to_arena(_arena, "enemy:second", Vector2(80.0, 0.0))
	)
	_player.global_position = Vector2(5000.0, 0.0)
	(
		assert_bool(other.verb_controller._in_combat())
		. override_failure_message("two hostiles standing together are not a fight")
		. is_false()
	)


func test_a_hostile_past_empty_rolls_rather_than_being_refused() -> void:
	_enemy.body_component.current = 5.0
	TestSupport.drain_mana(_enemy)
	var before := _enemy.body_component.current
	var event: Dictionary = _enemy.verb_controller.resolve(
		"strike", {"target": _player, "shape": "swing"}
	)
	var red: Dictionary = event["ctx"]["red"]
	assert_float(red["deficit_pct"]).is_equal_approx(0.0, 0.0001)
	assert_bool(red["success"]).is_true()
	assert_str(event["outcome"]).is_equal("success")
	(
		assert_float(_enemy.body_component.current)
		. override_failure_message("a hostile's red success pays the same cost a player's does")
		. is_less(before)
	)
	assert_array(ContractLoader.validate("event", event)).is_empty()


func test_a_hostile_s_failed_roll_credits_its_own_exhaustion() -> void:
	var params := _enemy.exhaustion_component.exhaustion_params
	params.onset_ramp = 1.0
	params.steeper_odds_delta = -1.0
	params.steeper_odds_floor = 0.0
	_enemy.exhaustion_component.current = params.steeper_odds_at + 1.0
	_enemy.body_component.current = -20.0
	TestSupport.drain_mana(_enemy)
	var event: Dictionary = _enemy.verb_controller.resolve(
		"strike", {"target": _player, "shape": "swing"}
	)
	assert_str(event["outcome"]).is_equal("fail")
	(
		assert_float(_enemy.exhaustion_component.current)
		. override_failure_message("exhaustion is every actor's, not the player's alone")
		. is_equal_approx(params.steeper_odds_at + 1.0 + params.gain_per_failure, 0.0001)
	)


## RFC 0006 A2b, symmetric-actor coverage: a hostile's landed strike credits its
## target's exhaustion the same way a player's does.
func test_a_hostile_s_landed_strike_credits_its_target_s_exhaustion_too() -> void:
	_enemy.body_component.current = 5.0
	var power: float = _enemy.verb_controller.verb_params.strike.power
	var hp_max: float = _player.hp_max
	var params := _player.exhaustion_component.exhaustion_params
	var event: Dictionary = _enemy.verb_controller.resolve(
		"strike", {"target": _player, "shape": "swing"}
	)
	assert_str(event["outcome"]).is_equal("success")
	var expected: float = params.gain_per_damage_pct * (power / hp_max * 100.0)
	(
		assert_float(_player.exhaustion_component.current)
		. override_failure_message("a hostile's landed strike must credit the target it hit")
		. is_equal_approx(expected, 0.01)
	)


func test_a_hostile_s_event_reports_its_own_pools() -> void:
	_enemy.body_component.current = -50.0
	_enemy.exhaustion_component.current = 30.0
	var event: Dictionary = _enemy.verb_controller.resolve(
		"strike", {"target": _player, "shape": "swing"}
	)
	assert_float(event["ctx"]["body_pct"]).is_equal_approx(-50.0 / 150.0 * 100.0, 0.001)
	assert_float(event["ctx"]["exhaustion"]).is_equal_approx(30.0, 0.001)
	assert_array(ContractLoader.validate("event", event)).is_empty()
