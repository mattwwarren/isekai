extends GdUnitTestSuite

# Parry is block, answered in its own beat. There is no parry input (D-VERBS
# keeps the verb set at thirteen); the classification happens on the authority
# when the attack resolves. D-WINDOW makes it a turn rule rather than a window in
# milliseconds: a block converts every attack that lands before the blocking
# body's own next decision, which is what turn-based play already yields for a
# block pressed against a telegraphed attack.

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
		. override_failure_message("a parry should stagger the attacker for %d ticks" % stagger_ms)
		. is_equal(stagger_ms)
	)


func test_a_parry_is_mana_neutral() -> void:
	_player.verb_controller.resolve("block", {})
	# Deliberately below the ceiling: at a full pool `refund`'s clamp swallows
	# the whole cost, so a parry that only refunds reads as neutral and the
	# assertion below measures nothing.
	_player.body_component.current = 50.0
	var before_attack := _player.body_component.current
	_enemy.verb_controller.resolve("strike", {"shape": "sweep", "target": _player})
	(
		assert_array(_parry_events())
		. override_failure_message("the strike should have been parried")
		. has_size(1)
	)
	(
		assert_float(_player.body_component.current)
		. override_failure_message("a parry spends its cost and refunds it")
		. is_equal_approx(before_attack, 0.001)
	)


## The block is still held, but the body has decided something else since it
## pressed it, so the press is no longer this beat's answer.
func test_a_block_followed_by_another_own_action_is_an_ordinary_block() -> void:
	_player.verb_controller.resolve("block", {})
	_player.verb_controller.resolve("observe", {"target": _enemy})
	assert_bool(_player.is_blocking()).is_true()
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


func test_a_parry_does_not_trigger_when_mana_is_short() -> void:
	_player.verb_controller.resolve("block", {})
	_player.body_component.current = 5.0
	var before_attack := _player.body_component.current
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
		assert_float(_player.body_component.current)
		. override_failure_message("a failed parry attempt must not raise mana above pre-attack")
		. is_less_equal(before_attack)
	)


func test_an_unguarded_strike_takes_full_damage() -> void:
	var before := _player.hp
	_enemy.verb_controller.resolve("strike", {"shape": "sweep", "target": _player})
	var power := _enemy.verb_controller.verb_params.strike.power
	assert_float(before - _player.hp).is_equal_approx(power, 0.001)


## B2's acceptance: what today's turn-based play yields for a block answering a
## telegraphed attack is a parry, and that is the rule this suite pins above.
func test_a_turn_block_answering_a_telegraphed_attack_parries() -> void:
	var arena: Arena = auto_free(TestSupport.make_arena())
	add_child(arena)
	arena.turn_controller.enabled = true
	var player: PlayerActor = auto_free(TestSupport.make_player("player:turn"))
	arena.actors.add_child(player, true)
	var enemy: EnemySquare = auto_free(TestSupport.make_enemy("enemy:turn"))
	arena.actors.add_child(enemy, true)
	player.global_position = Vector2.ZERO
	enemy.global_position = Vector2(40.0, 0.0)
	arena.turn_controller.begin_battle(player)
	assert_int(arena.turn_controller.pending_attack_count(player)).is_equal(1)
	var before := player.hp

	player.verb_controller.resolve("block", {})

	assert_array(_parry_events()).has_size(1)
	assert_float(player.hp).is_equal_approx(before, 0.001)
	(
		assert_bool(player.block_press_is_fresh)
		. override_failure_message("the beat has landed; the press has answered what it could")
		. is_false()
	)


func _parry_events() -> Array:
	var parries: Array = []
	for event in EventSink.events():
		if event["verb"] == "parry":
			parries.append(event)
	return parries
