extends GdUnitTestSuite

## Authority behaviour of a held press (RFC 0016 B3, proposal D-HOLD). A held press fires
## no armed skill, pays no skill mana, and leaves the Event shape unchanged apart from
## `skills_fired == []` (R3: no Event field). Scaffolding follows `test_armed_fire.gd`.

const ACTOR := "player:hold"
const A := "skill:a"
const B := "skill:b"
const DEAR := 60.0
const CHEAP := 10.0

var _arena: Arena
var _player: PlayerActor


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_player = TestSupport.add_player_to_arena(self, _arena, ACTOR)
	_player.global_position = Vector2.ZERO


func after_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


## Primes dodge and grants two costed range skills, armed at level 6, with full pools.
func _armed_pair() -> void:
	assert_bool(EffectSupport.prime_and_seed(_arena, _player, 6)).is_true()
	(
		assert_bool(EffectSupport.grant_costed(_player, A, [EffectSupport.range_effect(1.0)], DEAR))
		. is_true()
	)
	(
		assert_bool(
			EffectSupport.grant_costed(_player, B, [EffectSupport.range_effect(2.0)], CHEAP)
		)
		. is_true()
	)
	TestSupport.set_pools(_player, 100.0, 100.0)


func test_a_held_press_fires_nothing_and_an_unheld_press_fires_the_hand() -> void:
	_armed_pair()
	var mana_before := _player.mana_component.current
	var held := _player.verb_controller.resolve(VerbParams.DODGE, {"hold": true})
	assert_array(held[ContractVocabulary.EVENT_SKILLS_FIRED_FIELD]).is_equal([])
	assert_float(_player.mana_component.current).is_equal(mana_before)
	assert_str(_player.last_skill_mana_gate_fail_id).is_empty()

	TestSupport.set_pools(_player, 100.0, 100.0)
	var unheld := _player.verb_controller.resolve(VerbParams.DODGE, {})
	assert_array(unheld[ContractVocabulary.EVENT_SKILLS_FIRED_FIELD]).is_equal([A, B])


func test_a_held_read_has_no_fired_ids_and_no_skill_mana() -> void:
	_armed_pair()
	var read := EffectInterpreter.effective_spec(
		_player,
		VerbParams.DODGE,
		_player.verb_controller.verb_params.get_spec(VerbParams.DODGE),
		TestSupport.make_ctx(),
		{},
		true
	)
	assert_array(read["fired_skill_ids"]).is_equal([])
	assert_float(float(read["skill_mana_cost"])).is_equal(0.0)


func test_a_held_press_keeps_the_event_key_set_of_an_unheld_one() -> void:
	_armed_pair()
	var held := _player.verb_controller.resolve(VerbParams.DODGE, {"hold": true})
	TestSupport.set_pools(_player, 100.0, 100.0)
	var unheld := _player.verb_controller.resolve(VerbParams.DODGE, {})
	assert_array(held.keys()).is_equal(unheld.keys())
	assert_array((held[ContractVocabulary.EVENT_CTX_FIELD] as Dictionary).keys()).is_equal(
		(unheld[ContractVocabulary.EVENT_CTX_FIELD] as Dictionary).keys()
	)


func test_malformed_holds_resolve_as_unheld_presses() -> void:
	_armed_pair()
	for aim: Dictionary in [{"hold": 1}, {"hold": "true"}, {"hold": [true]}]:
		TestSupport.set_pools(_player, 100.0, 100.0)
		var event := _player.verb_controller.resolve(VerbParams.DODGE, aim)
		assert_array(event[ContractVocabulary.EVENT_SKILLS_FIRED_FIELD]).is_equal([A, B])


func test_a_held_press_does_not_change_the_skill_fire_breadcrumb() -> void:
	_armed_pair()
	var seq_before := _player.skill_fire_seq
	_player.verb_controller.resolve(VerbParams.DODGE, {"hold": true})
	assert_int(_player.skill_fire_seq).is_equal(seq_before)
	assert_int(_player.recent_skill_fires.size()).is_equal(0)


func test_a_held_press_is_not_a_turn_action() -> void:
	assert_bool(TurnBasedCombat.TURN_ACTIONS.has("hold")).is_false()


func test_select_fired_is_pure_and_effective_spec_still_stamps_the_gate() -> void:
	# A pool that cannot carry B: the gate stamps B on the authority path only.
	assert_bool(EffectSupport.prime_and_seed(_arena, _player, 6)).is_true()
	(
		assert_bool(EffectSupport.grant_costed(_player, A, [EffectSupport.range_effect(1.0)], DEAR))
		. is_true()
	)
	(
		assert_bool(EffectSupport.grant_costed(_player, B, [EffectSupport.range_effect(2.0)], DEAR))
		. is_true()
	)
	TestSupport.set_pools(_player, DEAR + 1.0, 100.0)

	var selection := EffectInterpreter.select_fired(_player)
	assert_str(str(selection["gate_failed_id"])).is_equal(B)
	assert_str(_player.last_skill_mana_gate_fail_id).is_empty()

	EffectInterpreter.effective_spec(
		_player,
		VerbParams.DODGE,
		_player.verb_controller.verb_params.get_spec(VerbParams.DODGE),
		TestSupport.make_ctx()
	)
	assert_str(_player.last_skill_mana_gate_fail_id).is_equal(B)
