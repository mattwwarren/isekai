extends GdUnitTestSuite

# Typed strikes and resistance (RFC 0012 B4, D-TYPE, an RFC 0012 proposal not yet
# in ARCHITECTURE.md). A strike carries the type of the last typed effect on
# `verb.strike.power` among the skills that fired, and a landed blow's HP damage
# is multiplied by 1 minus the target's resistance to it. Everything here runs on
# the authority inside `VerbController.resolve` (D-AUTH), so the suite drives
# `resolve` directly; the strike event is the dictionary `resolve` returns.
#
# The typed skill's effect is a `mul` by 1.0, so the power fold is the identity
# and a typed strike differs from its untyped twin by resistance alone. Its
# trigger is `dodge_burst`, primed by three dodges before every strike, because
# the trigger window is the actor's already-submitted history (A3). `dark` and
# `light` reach the engine untyped (Attack.engine_type), and the game has no
# setting gate: only the oracle gates producing a typed skill.
#
# There is no damage rounding to reuse: `Actor.take_damage` and
# `ExhaustionComponent.credit_damage` take the float as it is, so the expected
# values are exact in binary (12 * 0.5 = 6, 12 * 1.5 = 18).

const GAP_PX := 20.0
const HP := 1000.0
const BASE_STRIKE_POWER := 12.0
const TYPED_ID := "skill:typed"
## The key list and order of every untyped strike event, whatever its outcome.
const UNTYPED_KEYS := [
	"id",
	"t_ticks",
	"actor_turn",
	"actor",
	"verb",
	"outcome",
	"target",
	"observers",
	"skills_fired",
	"ctx",
]
const DAMAGE_TYPE := "damage_type"
const RESIST_APPLIED := "resist_applied"

var _player: PlayerActor
var _enemy: EnemySquare


## No arena: out of combat a verb costs no mana (D-MANA), so priming and striking
## never run the pool dry and the numbers below are the fold and the resistance
## alone.
func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_player = auto_free(TestSupport.make_player("player:typed"))
	add_child(_player)
	_enemy = auto_free(TestSupport.make_enemy("enemy:typed"))
	add_child(_enemy)
	_player.global_position = Vector2.ZERO
	TestSupport.place_at_edge_gap(_enemy, _player, GAP_PX)
	_player.hp_max = HP
	_player.hp = HP
	_reset_enemy()


func after_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func test_the_base_strike_power_is_what_these_tests_assume() -> void:
	assert_float(_player.verb_controller.verb_params.get_spec("strike").power).is_equal(
		BASE_STRIKE_POWER
	)


func test_a_resisted_type_deals_exactly_half_the_untyped_damage() -> void:
	var untyped := _damage_from([_strike_effect()], {"heat": 0.5})
	SkillLedger.clear()
	_reset_enemy()

	var typed := _damage_from([_strike_effect({DAMAGE_TYPE: "heat"})], {"heat": 0.5})

	assert_float(untyped).is_equal(BASE_STRIKE_POWER)
	assert_float(typed).is_equal(untyped * 0.5)
	assert_float(typed).is_equal(6.0)


func test_a_weakness_deals_one_and_a_half_times_the_untyped_damage() -> void:
	var typed := _damage_from([_strike_effect({DAMAGE_TYPE: "heat"})], {"heat": -0.5})

	assert_float(typed).is_equal(18.0)


func test_a_table_without_the_type_deals_the_untyped_damage_and_stamps_zero() -> void:
	_grant([_strike_effect({DAMAGE_TYPE: "heat"})])
	_enemy.resist = {"chill": 0.5}

	var event := _strike()

	assert_float(HP - _enemy.hp).is_equal(BASE_STRIKE_POWER)
	assert_str(event[DAMAGE_TYPE]).is_equal("heat")
	assert_float(event[RESIST_APPLIED]).is_equal(0.0)
	assert_array(ContractLoader.validate("event", event)).is_empty()


func test_a_landed_typed_strike_event_carries_its_type_and_resistance() -> void:
	_grant([_strike_effect({DAMAGE_TYPE: "heat"})])
	_enemy.resist = {"heat": 0.5}

	var event := _strike()

	assert_str(event["outcome"]).is_equal("success")
	assert_str(event[DAMAGE_TYPE]).is_equal("heat")
	assert_float(event[RESIST_APPLIED]).is_equal(0.5)
	assert_array(event["skills_fired"]).contains_exactly([TYPED_ID])
	assert_array(event.keys()).is_equal(UNTYPED_KEYS + [DAMAGE_TYPE, RESIST_APPLIED])
	assert_array(ContractLoader.validate("event", event)).is_empty()


## B3 may store any number in `resist`; the contract holds a spawn's to the
## resistance range, but nothing stops a hand-set one. The multiplier and the
## stamp read the same clamped value, so the event never reports a figure the
## damage did not use, and a bad table can never heal.
func test_an_out_of_range_resistance_is_clamped_for_the_damage_and_the_stamp() -> void:
	_grant([_strike_effect({DAMAGE_TYPE: "heat"})])
	_enemy.resist = {"heat": 1.5}

	var event := _strike()

	assert_float(_enemy.hp).is_equal(HP)
	assert_float(event[RESIST_APPLIED]).is_equal(1.0)
	assert_array(ContractLoader.validate("event", event)).is_empty()


func test_an_out_of_range_weakness_is_clamped_too() -> void:
	_grant([_strike_effect({DAMAGE_TYPE: "heat"})])
	_enemy.resist = {"heat": -3.0}

	var event := _strike()

	assert_float(HP - _enemy.hp).is_equal(24.0)
	assert_float(event[RESIST_APPLIED]).is_equal(-1.0)
	assert_array(ContractLoader.validate("event", event)).is_empty()


func test_a_blocking_target_takes_power_times_block_times_the_type_multiplier() -> void:
	_grant([_strike_effect({DAMAGE_TYPE: "heat"})])
	_enemy.resist = {"heat": 0.5}
	_enemy.blocking = true
	_enemy.block_press_is_fresh = false
	var block_power := _enemy.verb_controller.modified_spec(VerbParams.BLOCK).power

	var event := _strike()

	assert_str(event["outcome"]).is_equal("success")
	assert_float(HP - _enemy.hp).is_equal_approx(BASE_STRIKE_POWER * block_power * 0.5, 1e-9)
	assert_float(event[RESIST_APPLIED]).is_equal(0.5)


func test_a_dodging_target_takes_nothing_even_from_its_weakness() -> void:
	_grant([_strike_effect({DAMAGE_TYPE: "heat"})])
	_enemy.resist = {"heat": -1.0}
	_enemy.open_iframes()

	var event := _strike()

	_assert_typed_miss(event)


func test_a_jump_reads_a_typed_sweep_as_it_reads_an_untyped_one() -> void:
	_grant([_strike_effect({DAMAGE_TYPE: "heat"})])
	_enemy.resist = {"heat": -1.0}
	_enemy.height_layer = HeightLayer.AIRBORNE

	var event := _strike({"shape": Attack.SHAPE_SWEEP})

	_assert_typed_miss(event)


func test_a_crouch_reads_a_typed_swing_as_it_reads_an_untyped_one() -> void:
	_grant([_strike_effect({DAMAGE_TYPE: "heat"})])
	_enemy.resist = {"heat": -1.0}
	_enemy.height_layer = HeightLayer.CROUCHED

	var event := _strike({"shape": Attack.SHAPE_SWING})

	_assert_typed_miss(event)


func test_a_parry_spends_nothing_on_resistance() -> void:
	_grant([_strike_effect({DAMAGE_TYPE: "heat"})])
	_enemy.resist = {"heat": -1.0}
	_enemy.blocking = true
	_enemy.block_press_is_fresh = true

	var event := _strike()

	_assert_typed_miss(event)
	assert_int(_player.stagger_remaining_ms()).is_greater(0)


func test_a_gate_refusal_is_typed_but_resists_nothing() -> void:
	_grant([_strike_effect({DAMAGE_TYPE: "heat"})])
	_enemy.resist = {"heat": 0.5}
	TestSupport.place_at_edge_gap(_enemy, _player, 500.0)

	var event := _strike()

	_assert_typed_miss(event)
	assert_array(event["skills_fired"]).contains_exactly([TYPED_ID])


func test_a_disabled_type_strikes_exactly_as_an_untyped_one() -> void:
	for disabled: String in Attack.DISABLED_TYPES:
		SkillLedger.clear()
		_reset_enemy()
		_grant([_strike_effect({DAMAGE_TYPE: disabled})])
		_enemy.resist = {disabled: 0.5}

		var event := _strike()

		(
			assert_float(HP - _enemy.hp)
			. override_failure_message("%s should deal the untyped damage" % disabled)
			. is_equal(BASE_STRIKE_POWER)
		)
		assert_array(event.keys()).is_equal(UNTYPED_KEYS)
		assert_array(ContractLoader.validate("event", event)).is_empty()


func test_a_typed_effect_on_another_column_leaves_the_strike_untyped() -> void:
	_grant([_effect("verb.dodge.cooldown_turns", "add", 1, {DAMAGE_TYPE: "heat"})])
	_enemy.resist = {"heat": 0.5}

	var event := _strike()

	assert_array(event["skills_fired"]).contains_exactly([TYPED_ID])
	assert_float(HP - _enemy.hp).is_equal(BASE_STRIKE_POWER)
	assert_array(event.keys()).is_equal(UNTYPED_KEYS)


## D-SOCIAL: will has its own power column and its own defences. A type on
## persuade's power is schema-valid and engine-inert, as it is in the oracle's
## sim, and a resist table never touches will.
func test_a_typed_persuade_is_untyped_and_resistance_never_scales_will() -> void:
	_grant([_effect("verb.persuade.power", "mul", 1.0, {DAMAGE_TYPE: "heat"})])
	_enemy.resist = {"heat": 0.5}
	_enemy.disposition = 0.0
	var will_before := _enemy.will
	var power := _player.verb_controller.verb_params.get_spec("persuade").power

	TestSupport.prime_dodge_burst(_player)
	_player.cooldowns.clear()
	var event := _player.verb_controller.resolve("persuade", {"target": _enemy})

	assert_array(event["skills_fired"]).contains_exactly([TYPED_ID])
	assert_float(will_before - _enemy.will).is_equal(power)
	assert_bool(event.has(DAMAGE_TYPE)).is_false()
	assert_bool(event.has(RESIST_APPLIED)).is_false()


func test_a_negative_add_still_types_the_strike() -> void:
	_grant([_strike_effect({"op": "add", "value": -2.0, DAMAGE_TYPE: "heat"})])
	_enemy.resist = {"heat": 0.5}

	var event := _strike()

	assert_str(event[DAMAGE_TYPE]).is_equal("heat")
	assert_float(HP - _enemy.hp).is_equal((BASE_STRIKE_POWER - 2.0) * 0.5)


## The type is the skill's: a typed effect whose `when` is false skips its fold
## and still types the strike, as the oracle's sim types every round.
func test_a_gated_typed_effect_types_the_strike_when_its_gate_is_shut() -> void:
	var gate := {"field": "hp_pct", "op": "lt", "value": 30}
	_grant([_strike_effect({"op": "mul", "value": 2.0, "when": gate, DAMAGE_TYPE: "shock"})])
	_enemy.resist = {"shock": 0.5}

	var event := _strike()

	assert_str(event[DAMAGE_TYPE]).is_equal("shock")
	assert_float(HP - _enemy.hp).is_equal(BASE_STRIKE_POWER * 0.5)


func test_the_later_of_two_fired_skills_in_ledger_order_types_the_strike() -> void:
	_grant([_strike_effect({DAMAGE_TYPE: "heat"})], "skill:first")
	_grant([_strike_effect({DAMAGE_TYPE: "chill"})], "skill:second")
	_enemy.resist = {"heat": 0.5, "chill": -0.5}

	var event := _strike()

	assert_array(event["skills_fired"]).contains_exactly(["skill:first", "skill:second"])
	assert_str(event[DAMAGE_TYPE]).is_equal("chill")
	assert_float(HP - _enemy.hp).is_equal(18.0)


## RFC 0012 B5: the word observe reveals is the type a real strike deals extra
## damage with, not a second reading of the table. Every type in the vocabulary is
## struck for real against one table and the one that out-damages the untyped
## baseline most is compared to `Attack.weakness_of`. `dark` carries the largest
## weakness in the table and still deals the baseline, so never revealing it is
## right, not an omission.
func test_the_word_is_the_type_a_real_strike_deals_extra_damage_with() -> void:
	var table := {"heat": 0.25, "chill": -0.5, "shock": -0.25, "dark": -1.0}
	var baseline := _damage_from([_strike_effect()], table)
	var damage_by_type := {}
	var best := ""
	var best_damage := baseline

	for type: String in ContractLoader.damage_types():
		SkillLedger.clear()
		_reset_enemy()
		var damage := _damage_from([_strike_effect({DAMAGE_TYPE: type})], table)
		damage_by_type[type] = damage
		# Strictly greater, so a tie goes to the earlier type in vocabulary order,
		# which is where `weakness_of` breaks one.
		if damage > best_damage:
			best = type
			best_damage = damage

	assert_str(Attack.weakness_of(table)).is_equal(best)
	assert_str(best).is_equal("chill")
	assert_float(damage_by_type["chill"]).is_equal(BASE_STRIKE_POWER * 1.5)
	assert_float(damage_by_type["shock"]).is_equal(BASE_STRIKE_POWER * 1.25)
	assert_float(damage_by_type["dark"]).is_equal(baseline)


## D-AUTH: the type comes from the authority's ledger, never from what a client
## put in its aim.
func test_a_client_aim_naming_a_type_is_ignored() -> void:
	_enemy.resist = {"heat": 0.5}

	var event := _strike({DAMAGE_TYPE: "heat"})

	assert_float(HP - _enemy.hp).is_equal(BASE_STRIKE_POWER)
	assert_array(event.keys()).is_equal(UNTYPED_KEYS)


func test_exhaustion_is_credited_with_the_damage_after_resistance() -> void:
	_grant([_strike_effect({DAMAGE_TYPE: "heat"})])
	_enemy.resist = {"heat": 0.5}
	var gain := _enemy.exhaustion_component.exhaustion_params.gain_per_damage_pct

	_strike()

	assert_float(_enemy.exhaustion_component.current).is_equal_approx(
		RedRoll.damage_exhaustion_gain(6.0, HP, gain), 1e-9
	)
	assert_float(_enemy.exhaustion_component.current).is_less(
		RedRoll.damage_exhaustion_gain(12.0, HP, gain)
	)


## The unmodified formula, as literals: 1000 - 12 is 988, and 0.2 per percent
## of 12 / 1000 is 0.24.
func test_an_untyped_exchange_matches_the_unmodified_formula() -> void:
	_enemy.resist = {"heat": 0.5}

	_strike()

	assert_float(_enemy.hp).is_equal(988.0)
	assert_float(_enemy.exhaustion_component.current).is_equal_approx(0.24, 1e-9)


func test_every_untyped_strike_outcome_keeps_its_keys_and_their_order() -> void:
	for skill_effects: Array in [
		[],
		[_strike_effect()],
		[_effect("verb.dodge.cooldown_turns", "add", 1, {DAMAGE_TYPE: "heat"})],
	]:
		for outcome: String in ["hit", "dodge", "parry", "block", "gate"]:
			SkillLedger.clear()
			_reset_enemy()
			if not skill_effects.is_empty():
				_grant(skill_effects)
			_enemy.resist = {"heat": 0.5}
			_set_up(outcome)

			var event := _strike()

			(
				assert_array(event.keys())
				. override_failure_message("%s with %s" % [outcome, skill_effects])
				. is_equal(UNTYPED_KEYS)
			)


func _set_up(outcome: String) -> void:
	match outcome:
		"dodge":
			_enemy.open_iframes()
		"parry":
			_enemy.blocking = true
			_enemy.block_press_is_fresh = true
		"block":
			_enemy.blocking = true
			_enemy.block_press_is_fresh = false
		"gate":
			TestSupport.place_at_edge_gap(_enemy, _player, 500.0)


func _assert_typed_miss(event: Dictionary) -> void:
	assert_str(event["outcome"]).is_equal("fail")
	assert_float(_enemy.hp).is_equal(HP)
	assert_str(event[DAMAGE_TYPE]).is_equal("heat")
	assert_bool(event.has(RESIST_APPLIED)).is_false()
	assert_array(event.keys()).is_equal(UNTYPED_KEYS + [DAMAGE_TYPE])
	assert_array(ContractLoader.validate("event", event)).is_empty()


## A fresh, unguarded, full-health target in reach, with nothing in its table.
func _reset_enemy() -> void:
	_enemy.hp_max = HP
	_enemy.hp = HP
	_enemy.resist = {}
	_enemy.exhaustion_component.current = 0.0
	_enemy.blocking = false
	_enemy.block_press_is_fresh = false
	_enemy.close_iframes()
	_enemy.height_layer = HeightLayer.GROUND
	TestSupport.place_at_edge_gap(_enemy, _player, GAP_PX)


## Primes the trigger, then strikes the enemy with the cooldown and pool cleared
## so the gate refuses only what a case sets up to refuse.
func _strike(aim_extra: Dictionary = {}) -> Dictionary:
	TestSupport.prime_dodge_burst(_player)
	_player.cooldowns.clear()
	_player.mana_component.reset()
	var aim := {"target": _enemy}
	for key in aim_extra:
		aim[key] = aim_extra[key]
	return _player.verb_controller.resolve("strike", aim)


func _damage_from(effects: Array, resist: Dictionary) -> float:
	_grant(effects)
	_enemy.resist = resist
	_strike()
	return HP - _enemy.hp


func _grant(effects: Array, skill_id: String = TYPED_ID) -> void:
	var skill := TestSupport.make_effect_skill(effects, {"id": skill_id})
	assert_bool(SkillLedger.apply_grant(_player.actor_id, skill)).is_true()


## `verb.strike.power` multiplied by 1.0, so the fold is the identity; `extra`
## overrides any key, a `damage_type` included.
func _strike_effect(extra: Dictionary = {}) -> Dictionary:
	return _effect("verb.strike.power", "mul", 1.0, extra)


func _effect(target: String, op: String, value: Variant, extra: Dictionary = {}) -> Dictionary:
	var effect := {"target": target, "op": op, "value": value, "when": null, "duration": "instant"}
	for key in extra:
		effect[key] = extra[key]
	return effect
