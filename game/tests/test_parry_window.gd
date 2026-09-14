extends GdUnitTestSuite

# Parry is block, timed. There is no parry input (D-VERBS keeps the verb set at
# thirteen); the classification happens on the authority when the attack
# resolves, against how recently block was pressed.

var _player: PlayerActor
var _enemy: EnemySquare


func before_test() -> void:
	EventSink.clear()
	_player = auto_free(TestSupport.make_player())
	add_child(_player)
	_enemy = auto_free(TestSupport.make_enemy())
	add_child(_enemy)
	_enemy.global_position = _player.global_position + Vector2(40.0, 0.0)


func after_test() -> void:
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func test_a_fresh_block_press_becomes_a_parry() -> void:
	_player.verb_controller.resolve("block", {})
	var before := _player.hp
	var event: Dictionary = _enemy.verb_controller.resolve(
		"strike", {"shape": "sweep", "target": _player}
	)
	(
		assert_str(event["outcome"])
		. override_failure_message("a parried strike must not connect")
		. is_equal("fail")
	)
	assert_float(_player.hp).is_equal_approx(before, 0.001)
	assert_array(_parry_events()).has_size(1)


func test_the_parry_event_is_the_defenders() -> void:
	_player.verb_controller.resolve("block", {})
	_enemy.verb_controller.resolve("strike", {"shape": "sweep", "target": _player})
	var parries := _parry_events()
	assert_array(parries).has_size(1)
	assert_str(parries[0]["actor"]).is_equal(_player.actor_id)
	assert_str(parries[0]["outcome"]).is_equal("success")
	assert_array(ContractLoader.validate("event", parries[0])).is_empty()


func test_a_parry_staggers_the_attacker() -> void:
	_player.verb_controller.resolve("block", {})
	_enemy.verb_controller.resolve("strike", {"shape": "sweep", "target": _player})
	var stagger_ms := _player.verb_controller.verb_params.parry_stagger_ms
	(
		assert_int(_enemy.stagger_remaining_ms())
		. override_failure_message("a parry should stagger the attacker for %dms" % stagger_ms)
		. is_between(stagger_ms - 50, stagger_ms)
	)


func test_a_parry_is_stamina_neutral() -> void:
	_player.verb_controller.resolve("block", {})
	# Deliberately below the ceiling: at a full pool `refund`'s clamp swallows
	# the whole cost, so a parry that only refunds reads as neutral and the
	# assertion below measures nothing.
	_player.stamina_component.current = 50.0
	var before_attack := _player.stamina_component.current
	_enemy.verb_controller.resolve("strike", {"shape": "sweep", "target": _player})
	(
		assert_array(_parry_events())
		. override_failure_message("the strike should have been parried")
		. has_size(1)
	)
	(
		assert_float(_player.stamina_component.current)
		. override_failure_message("a parry spends its cost and refunds it")
		. is_equal_approx(before_attack, 0.001)
	)


func test_a_stale_block_is_an_ordinary_block() -> void:
	_player.verb_controller.resolve("block", {})
	# Back-dating the press beats waiting on a real clock: the predicate under
	# test is "now - press <= window", and a headless CI frame is not a second.
	var window := _player.verb_controller.parry_window_ms()
	_player.block_press_time_ms = Time.get_ticks_msec() - (window + 200)
	var before := _player.hp
	var event: Dictionary = _enemy.verb_controller.resolve(
		"strike", {"shape": "sweep", "target": _player}
	)
	assert_str(event["outcome"]).is_equal("success")
	assert_array(_parry_events()).is_empty()
	var power := _enemy.verb_controller.verb_params.strike.power
	var multiplier := _player.verb_controller.verb_params.block.power
	(
		assert_float(before - _player.hp)
		. override_failure_message("a held block should scale damage by its power column")
		. is_equal_approx(power * multiplier, 0.001)
	)


func test_a_parry_does_not_trigger_when_stamina_is_short() -> void:
	_player.verb_controller.resolve("block", {})
	_player.stamina_component.current = 5.0
	var before_attack := _player.stamina_component.current
	var before_hp := _player.hp
	var event: Dictionary = _enemy.verb_controller.resolve(
		"strike", {"shape": "sweep", "target": _player}
	)
	(
		assert_str(event["outcome"])
		. override_failure_message("an unaffordable parry should fall through to an ordinary block")
		. is_equal("success")
	)
	assert_array(_parry_events()).is_empty()
	(
		assert_bool(_player.hp < before_hp)
		. override_failure_message("a defender who can't afford to parry still takes the hit")
		. is_true()
	)
	(
		assert_float(_player.stamina_component.current)
		. override_failure_message("a failed parry attempt must not raise stamina above pre-attack")
		. is_less_equal(before_attack)
	)


func test_an_unguarded_strike_takes_full_damage() -> void:
	var before := _player.hp
	_enemy.verb_controller.resolve("strike", {"shape": "sweep", "target": _player})
	var power := _enemy.verb_controller.verb_params.strike.power
	assert_float(before - _player.hp).is_equal_approx(power, 0.001)


func _parry_events() -> Array:
	var parries: Array = []
	for event in EventSink.events():
		if event["verb"] == "parry":
			parries.append(event)
	return parries
