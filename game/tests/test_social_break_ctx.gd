extends GdUnitTestSuite

# C4: the Event that *breaks* a will says so, in `ctx.social_break`.
#
# `build_ctx()` snapshots before the verb applies, so `target_will_pct` on the
# breaking event is the pre-damage figure — nonzero — and soothe never touches
# will at all. Neither can name the break, which is why `resolve()` stamps the
# state it already knows onto the ctx it is about to emit.

var _player: PlayerActor
var _enemy: EnemySquare
var _arena: Arena


func before_test() -> void:
	EventSink.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_player = auto_free(TestSupport.make_player())
	_arena.actors.add_child(_player, true)
	_enemy = auto_free(TestSupport.make_enemy())
	_arena.actors.add_child(_enemy, true)
	_player.global_position = Vector2.ZERO
	_enemy.global_position = Vector2(60.0, 0.0)


func after_test() -> void:
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func test_persuade_reports_the_yield_it_produced() -> void:
	_prime_break()
	var event: Dictionary = _player.verb_controller.resolve("persuade", {"target": _enemy})

	assert_array(ContractLoader.validate("event", event)).is_empty()
	assert_str(str(event["ctx"]["social_break"])).is_equal(SocialParams.YIELD_STATE)


func test_intimidate_reports_the_flee_it_produced() -> void:
	_prime_break()
	_enemy.hp = _enemy.hp_max * 0.4
	_enemy.rumors.clear()
	var event: Dictionary = _player.verb_controller.resolve("intimidate", {"target": _enemy})

	assert_array(ContractLoader.validate("event", event)).is_empty()
	assert_str(str(event["ctx"]["social_break"])).is_equal(SocialParams.FLEE_STATE)


func test_intimidate_reports_the_extract_it_produced() -> void:
	_prime_break()
	_enemy.hp = _enemy.hp_max
	_enemy.rumors.assign([_rumor()])
	var event: Dictionary = _player.verb_controller.resolve("intimidate", {"target": _enemy})

	assert_array(ContractLoader.validate("event", event)).is_empty()
	assert_str(str(event["ctx"]["social_break"])).is_equal(SocialParams.EXTRACT_STATE)


func test_deceive_reports_the_betray_it_produced() -> void:
	auto_free(TestSupport.add_enemy_to_arena(_arena, "enemy:near", Vector2(90.0, 0.0)))
	_prime_break()
	var event: Dictionary = _player.verb_controller.resolve("deceive", {"target": _enemy})

	assert_array(ContractLoader.validate("event", event)).is_empty()
	assert_str(str(event["ctx"]["social_break"])).is_equal(SocialParams.BETRAY_STATE)


## Soothe is the case the ticket's original `target_will_pct == 0` rule could
## never have caught: it never spends will, so the bar it would have read is
## still full at the moment the square decides to come along.
func test_soothe_reports_the_follow_it_produced() -> void:
	var params: SocialParams = _player.verb_controller.social_params
	_enemy.will = _enemy.will_max
	_enemy.disposition = 0.0

	var event: Dictionary = {}
	var attempts := 0
	while _enemy.will_break_state != SocialParams.FOLLOW_STATE and attempts < 40:
		_player.stamina_component.reset()
		_player.cooldowns.clear()
		event = _player.verb_controller.resolve("soothe", {"target": _enemy})
		attempts += 1

	assert_float(_enemy.disposition).is_greater_equal(params.follow_disposition_threshold)
	assert_array(ContractLoader.validate("event", event)).is_empty()
	assert_str(str(event["ctx"]["social_break"])).is_equal(SocialParams.FOLLOW_STATE)
	(
		assert_float(float(event["ctx"]["target_will_pct"]))
		. override_failure_message("soothe never spends will, so the pre-verb bar is still full")
		. is_equal_approx(100.0, 0.001)
	)


## The discriminator for every case above: an ordinary social verb that moved
## the bar without emptying it names no break at all.
func test_a_verb_that_breaks_nothing_reports_no_social_break() -> void:
	_player.stamina_component.reset()
	_player.cooldowns.clear()
	_enemy.disposition = -0.5
	_enemy.will = _enemy.will_max

	var event: Dictionary = _player.verb_controller.resolve("persuade", {"target": _enemy})

	assert_array(ContractLoader.validate("event", event)).is_empty()
	assert_str(_enemy.will_break_state).is_empty()
	assert_bool(event["ctx"].get("social_break") == null).is_true()


func test_a_refused_verb_reports_no_social_break() -> void:
	_prime_break()
	_enemy.global_position = Vector2(4000.0, 0.0)

	var event: Dictionary = _player.verb_controller.resolve("persuade", {"target": _enemy})

	assert_str(str(event["outcome"])).is_equal("fail")
	assert_bool(event["ctx"].get("social_break") == null).is_true()


func test_a_non_social_verb_reports_no_social_break() -> void:
	_player.stamina_component.reset()
	_player.cooldowns.clear()

	var event: Dictionary = _player.verb_controller.resolve("dodge", {})

	assert_array(ContractLoader.validate("event", event)).is_empty()
	assert_bool(event["ctx"].get("social_break") == null).is_true()


## A second break inside the same still-running one must not re-stamp: the
## deadline is what `resolve()` diffs, so an unchanged deadline is no new break.
func test_a_verb_landing_inside_a_running_break_reports_no_new_break() -> void:
	_prime_break()
	_player.verb_controller.resolve("persuade", {"target": _enemy})
	_player.stamina_component.reset()
	_player.cooldowns.clear()

	var event: Dictionary = _player.verb_controller.resolve("persuade", {"target": _enemy})

	assert_bool(event["ctx"].get("social_break") == null).is_true()


func _rumor() -> Dictionary:
	return {
		"id": "rumor:0:0",
		"about": "floor",
		"subject": "0",
		"text": "the warden keeps the third key",
	}


func _prime_break() -> void:
	_player.stamina_component.reset()
	_player.cooldowns.clear()
	_enemy.disposition = -0.5
	_enemy.will = 1.0
	_enemy.will_break_state = ""
	_enemy.will_break_until_ms = 0
	_enemy.dialogue_affordance_open = false
