extends GdUnitTestSuite

# Acceptance 1 of RFC 0015 B1 (proposal D-BODYCOST): in combat, a verb's cost is
# paid from the body pool, and mana pays only a fired skill's own `costs.mana`.
# The red roll that a short body buys is `test_body_red.gd`'s.

var _arena: Arena
var _player: PlayerActor
var _enemy: EnemySquare


func before_test() -> void:
	EventSink.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	var fight := TestSupport.make_combat_arena(_arena)
	_player = auto_free(fight["player"])
	_enemy = auto_free(fight["enemy"])


func after_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func _cost(verb: String) -> float:
	return _player.verb_controller.modified_spec(verb).cost


func test_a_strike_in_combat_lowers_body_by_its_cost_and_leaves_mana_untouched() -> void:
	var cost := _cost(VerbParams.STRIKE)
	_player.verb_controller.resolve(VerbParams.STRIKE, {"target": _enemy})
	assert_float(_player.body_component.current).is_equal_approx(
		_player.body_component.body_params.max_body - cost, 0.001
	)
	assert_float(_player.mana_component.current).is_equal_approx(
		_player.mana_component.mana_params.max_mana, 0.001
	)


func test_an_intimidate_in_combat_lowers_body_by_its_cost_and_leaves_mana_untouched() -> void:
	var cost := _cost(VerbParams.INTIMIDATE)
	_player.verb_controller.resolve(VerbParams.INTIMIDATE, {"target": _enemy})
	assert_float(_player.body_component.current).is_equal_approx(
		_player.body_component.body_params.max_body - cost, 0.001
	)
	assert_float(_player.mana_component.current).is_equal_approx(
		_player.mana_component.mana_params.max_mana, 0.001
	)


func test_a_firing_skill_lowers_mana_by_its_costs_mana_and_body_by_the_verb_only() -> void:
	var skill := TestSupport.make_effect_skill(
		[TestSupport.make_shape_effect()], {"id": "skill:test", "costs": {"mana": 10.0}}
	)
	SkillLedger.apply_grant(_player.actor_id, skill)
	TestSupport.prime_dodge_burst(_player)

	var event := TestSupport.resolve_dodge(_player)

	assert_array(event["skills_fired"]).contains_exactly(["skill:test"])
	assert_float(_player.mana_component.current).is_equal_approx(
		_player.mana_component.mana_params.max_mana - 10.0, 0.5
	)
	assert_float(_player.body_component.current).is_equal_approx(
		_player.body_component.body_params.max_body - _cost(VerbParams.DODGE), 0.5
	)


func test_a_skill_with_no_mana_cost_leaves_mana_untouched() -> void:
	var skill := TestSupport.make_effect_skill(
		[TestSupport.make_shape_effect()], {"id": "skill:free"}
	)
	SkillLedger.apply_grant(_player.actor_id, skill)
	TestSupport.prime_dodge_burst(_player)

	TestSupport.resolve_dodge(_player)

	assert_float(_player.mana_component.current).is_equal_approx(
		_player.mana_component.mana_params.max_mana, 0.001
	)


func test_an_unaffordable_skill_is_skipped_on_mana_alone() -> void:
	# 120 is more than the 100-point mana pool, whatever the body holds.
	var skill := TestSupport.make_effect_skill(
		[TestSupport.make_shape_effect()], {"id": "skill:dear", "costs": {"mana": 120.0}}
	)
	SkillLedger.apply_grant(_player.actor_id, skill)
	TestSupport.prime_dodge_burst(_player)

	var event := TestSupport.resolve_dodge(_player)

	assert_array(event["skills_fired"]).is_empty()
	assert_float(_player.body_component.current).is_equal_approx(
		_player.body_component.body_params.max_body - _cost(VerbParams.DODGE), 0.5
	)


func test_a_free_skill_fires_while_body_is_in_the_red() -> void:
	var skill := TestSupport.make_effect_skill(
		[TestSupport.make_shape_effect()], {"id": "skill:free"}
	)
	SkillLedger.apply_grant(_player.actor_id, skill)
	TestSupport.prime_dodge_burst(_player)
	_player.cooldowns.clear()
	_player.body_component.current = -10.0
	_player.mana_component.reset()
	assert_bool(TestSupport.pin_failed_red_roll(_arena, _player)).is_true()

	var event := _player.verb_controller.resolve("dodge", {})

	assert_array(event["skills_fired"]).contains_exactly(["skill:free"])


func test_a_free_skill_fires_while_mana_is_in_the_red() -> void:
	var skill := TestSupport.make_effect_skill(
		[TestSupport.make_shape_effect()], {"id": "skill:free"}
	)
	SkillLedger.apply_grant(_player.actor_id, skill)
	TestSupport.prime_dodge_burst(_player)
	_player.cooldowns.clear()
	_player.mana_component.current = -10.0
	_player.body_component.reset()

	var event := _player.verb_controller.resolve("dodge", {})

	assert_array(event["skills_fired"]).contains_exactly(["skill:free"])


func test_every_costed_verb_charges_body_and_never_mana() -> void:
	# Block and sprint are held stances and drain per second, so they are covered
	# by their own cases below. The five social and observe verbs are named here
	# because they are the ones the old mana gate most often refused (D-BODYCOST).
	var verbs := [
		VerbParams.STRIKE,
		VerbParams.OBSERVE,
		VerbParams.PERSUADE,
		VerbParams.INTIMIDATE,
		VerbParams.DECEIVE,
		VerbParams.SOOTHE,
		VerbParams.DODGE,
	]
	for verb: String in verbs:
		_player.cooldowns.clear()
		_player.body_component.reset()
		_player.mana_component.reset()
		var cost := _cost(verb)
		if cost <= 0.0:
			continue
		_player.verb_controller.resolve(verb, {"target": _enemy})
		(
			assert_float(_player.body_component.current)
			. override_failure_message("%s should charge body by its cost" % verb)
			. is_less(_player.body_component.body_params.max_body)
		)
		(
			assert_float(_player.mana_component.current)
			. override_failure_message("%s must not touch mana" % verb)
			. is_equal_approx(_player.mana_component.mana_params.max_mana, 0.001)
		)


func test_block_drains_body_per_second_in_combat_and_not_mana() -> void:
	_player.blocking = true
	var before := _player.body_component.current
	_player.verb_controller._physics_process(0.5)
	var drained := before - _player.body_component.current
	assert_float(drained).is_equal_approx(_cost(VerbParams.BLOCK) * 0.5, 0.001)
	assert_float(_player.mana_component.current).is_equal_approx(
		_player.mana_component.mana_params.max_mana, 0.001
	)


func test_a_held_block_out_of_combat_drains_nothing() -> void:
	var lone_arena: Arena = auto_free(TestSupport.make_arena())
	add_child(lone_arena)
	var lone: PlayerActor = auto_free(TestSupport.make_player("player:lone"))
	lone_arena.actors.add_child(lone, true)
	lone.blocking = true
	var before := lone.body_component.current
	lone.verb_controller._physics_process(0.5)
	assert_float(lone.body_component.current).is_equal_approx(before, 0.001)


func test_a_held_block_force_releases_at_minus_one_full_body_pool() -> void:
	_player.body_component.current = -_player.body_component.body_params.max_body + 0.01
	_player.blocking = true
	_player.verb_controller._physics_process(1.0)
	assert_bool(_player.blocking).is_false()


func test_can_afford_parry_reads_body_not_mana() -> void:
	_player.body_component.current = 0.0
	_player.mana_component.reset()
	assert_bool(_player.verb_controller.can_afford_parry()).is_false()
	assert_dict(_player.verb_controller.resolve_parry(_enemy)).is_empty()


func test_out_of_combat_nothing_is_charged_and_the_event_is_still_emitted() -> void:
	var lone_arena: Arena = auto_free(TestSupport.make_arena())
	add_child(lone_arena)
	var lone: PlayerActor = auto_free(TestSupport.make_player("player:lone"))
	lone_arena.actors.add_child(lone, true)
	var event := lone.verb_controller.resolve("dodge", {})
	assert_dict(event).is_not_empty()
	assert_float(lone.body_component.current).is_equal_approx(
		lone.body_component.body_params.max_body, 0.001
	)
	assert_float(lone.mana_component.current).is_equal_approx(
		lone.mana_component.mana_params.max_mana, 0.001
	)


func test_the_event_body_pct_reads_the_pool_at_the_attempt() -> void:
	_player.body_component.current = 75.0
	var event := _player.verb_controller.resolve("dodge", {})
	assert_float(event["ctx"]["body_pct"]).is_equal_approx(50.0, 0.001)
	assert_float(event["ctx"]["mana_pct"]).is_equal_approx(100.0, 0.001)
	assert_array(ContractLoader.validate("event", event)).is_empty()


func test_a_hostile_pays_its_own_body() -> void:
	_enemy.body_component.reset()
	_enemy.mana_component.reset()
	var cost := _enemy.verb_controller.modified_spec(VerbParams.STRIKE).cost
	_enemy.verb_controller.resolve(VerbParams.STRIKE, {"target": _player})
	assert_float(_enemy.body_component.current).is_equal_approx(
		_enemy.body_component.body_params.max_body - cost, 0.001
	)
	assert_float(_enemy.mana_component.current).is_equal_approx(
		_enemy.mana_component.mana_params.max_mana, 0.001
	)
