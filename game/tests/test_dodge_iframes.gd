extends GdUnitTestSuite

# D-WINDOW: a dodge has no window in milliseconds. It answers every attack that
# lands after it until the dodging body's own next decision, the rule D-TURN's
# beat already had — the decision resolves, then the attacks waiting on it land.
# Read when the attack *resolves*, so an attack after the body has moved on
# meets no dodge at all.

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


func test_dodge_opens_i_frames_until_the_bodys_next_decision() -> void:
	var event: Dictionary = _player.verb_controller.resolve("dodge", {})

	assert_str(event["outcome"]).is_equal("success")
	assert_bool(_player.is_iframe_active()).is_true()


func test_an_attack_after_the_dodge_is_negated() -> void:
	_player.verb_controller.resolve("dodge", {})
	var before := _player.hp
	var event: Dictionary = _enemy.verb_controller.resolve(
		"strike", {"shape": "sweep", "target": _player}
	)
	(
		assert_str(event["outcome"])
		. override_failure_message("a strike into i-frames must not connect")
		. is_equal("fail")
	)
	assert_float(_player.hp).is_equal_approx(before, 0.001)


## Every attack landing before the dodging body decides again is answered, not
## only the first: a beat can carry more than one blow.
func test_every_attack_before_the_next_decision_is_negated() -> void:
	_player.verb_controller.resolve("dodge", {})
	var before := _player.hp
	var second: EnemySquare = auto_free(TestSupport.make_enemy("enemy:second"))
	add_child(second)
	second.global_position = _player.global_position + Vector2(-40.0, 0.0)

	var first_event: Dictionary = _enemy.verb_controller.resolve(
		"strike", {"shape": "sweep", "target": _player}
	)
	var second_event: Dictionary = second.verb_controller.resolve(
		"strike", {"shape": "sweep", "target": _player}
	)

	assert_str(first_event["outcome"]).is_equal("fail")
	assert_str(second_event["outcome"]).is_equal("fail")
	assert_float(_player.hp).is_equal_approx(before, 0.001)


func test_i_frames_ignore_the_height_layer_and_the_block_state() -> void:
	_player.height_layer = HeightLayer.GROUND
	_player.verb_controller.resolve("dodge", {})
	var before := _player.hp
	var event: Dictionary = _enemy.verb_controller.resolve(
		"strike", {"shape": "swing", "target": _player}
	)
	assert_str(event["outcome"]).is_equal("fail")
	assert_float(_player.hp).is_equal_approx(before, 0.001)


## The body's own next decision spends the dodge, whatever that decision was.
## Observe is the witness because it neither guards nor dodges against a sweep.
func test_an_attack_after_an_intervening_own_action_connects() -> void:
	_player.verb_controller.resolve("dodge", {})
	_player.verb_controller.resolve("observe", {"target": _enemy})
	var before := _player.hp

	var event: Dictionary = _enemy.verb_controller.resolve(
		"strike", {"shape": "sweep", "target": _player}
	)

	(
		assert_str(event["outcome"])
		. override_failure_message(
			"a dodge the body has moved on from must not still be protecting"
		)
		. is_equal("success")
	)
	assert_bool(_player.hp < before).is_true()
	assert_bool(_player.is_iframe_active()).is_false()


## Turn-based play: the dodge answers the tell already on screen, and a board
## step on the next turn is a decision too, so the tell after it connects.
func test_a_turn_dodge_answers_its_own_beat_and_not_the_next() -> void:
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
	var before := player.hp

	player.verb_controller.resolve("dodge", {})

	(
		assert_float(player.hp)
		. override_failure_message("the dodge answers the strike already telegraphed")
		. is_equal_approx(before, 0.001)
	)
	assert_bool(player.is_iframe_active()).is_false()

	arena.turn_controller.player_move_resolved(player)

	(
		assert_bool(player.hp < before)
		. override_failure_message("a step is a decision; the dodge before it is spent")
		. is_true()
	)
