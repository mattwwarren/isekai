extends GdUnitTestSuite

# What each exhaustion checkpoint actually does to the attempt it fires on
# (D-EXHAUST).
#
# The onsets are pinned by narrowing `onset_ramp` to a single point, so a
# checkpoint the actor has passed fires with certainty and one it has not still
# consumes no draw at all — the real curve, driven to its own ends, rather than a
# stubbed roll. The success/failure roll is pinned the same way: a deficit of
# zero makes the chance a certainty, and steeper odds with a delta of -1.0 and no
# floor makes it an impossibility.

const POINT_RAMP := 1.0

var _arena: Arena
var _player: PlayerActor
var _enemy: EnemySquare
var _params: ExhaustionParams


func before_test() -> void:
	EventSink.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_player = auto_free(TestSupport.make_player())
	_arena.actors.add_child(_player, true)
	_player.global_position = Vector2.ZERO
	_enemy = auto_free(TestSupport.add_enemy_to_arena(_arena, "enemy:near", Vector2(40.0, 0.0)))
	_arena.run_state.run_seed = 1
	_params = _player.exhaustion_component.exhaustion_params
	_params.onset_ramp = POINT_RAMP
	# Neutral unless a case is about steeper odds itself, so the success roll
	# stays the certainty a zero deficit makes it.
	_params.steeper_odds_delta = 0.0


func after_test() -> void:
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


## Woozy lengthens the actor's own wind-up — `cooldown_turns`, the one column
## that means "how long before you can act again" for every verb and every body.
## The dodge's own turn is one of the turns counted, so what is left to wait
## once it resolves is the cooldown less one.
func test_woozy_lengthens_this_attempt_s_cooldown() -> void:
	var authored: int = _player.verb_controller.verb_params.dodge.cooldown_turns
	_arm_success(_params.woozy_at + 1.0)
	_player.verb_controller.resolve("dodge", {})
	(
		assert_int(_player.verb_controller.cooldown_remaining_turns("dodge") + 1)
		. override_failure_message("woozy must multiply the cooldown, not merely delay it")
		. is_equal(ceili(authored * _params.woozy_cooldown_multiplier))
	)


func test_without_woozy_the_cooldown_is_the_authored_one() -> void:
	var authored: int = _player.verb_controller.verb_params.dodge.cooldown_turns
	_arm_success(0.0)
	_player.verb_controller.resolve("dodge", {})
	assert_int(_player.verb_controller.cooldown_remaining_turns("dodge") + 1).is_equal(authored)


## D-COOLDOWN: woozy multiplies turns and rounds up, so a fraction of a turn is
## a whole turn more to wait — never rounded away to nothing.
func test_woozy_rounds_a_fractional_turn_up() -> void:
	_params.woozy_cooldown_multiplier = 1.2
	var spec: VerbSpec = _player.verb_controller.verb_params.strike.duplicate(true)
	spec.cooldown_turns = 1
	_player.verb_controller._apply_woozy(spec, _params)
	assert_int(spec.cooldown_turns).is_equal(2)


func test_woozy_lengthens_parry_s_cooldown_too() -> void:
	var spec: VerbSpec = _player.verb_controller.verb_params.parry.duplicate(true)
	var authored_cooldown: int = spec.cooldown_turns
	_player.verb_controller._apply_woozy(spec, _params)
	(
		assert_int(spec.cooldown_turns)
		. override_failure_message("every verb's cooldown lengthens, parry included")
		. is_equal(ceili(authored_cooldown * _params.woozy_cooldown_multiplier))
	)


func test_steeper_odds_subtracts_its_penalty_from_this_attempt() -> void:
	_params.steeper_odds_delta = -0.2
	_arm_success(_params.steeper_odds_at + 1.0)
	var event: Dictionary = _player.verb_controller.resolve("dodge", {})
	(
		assert_float(event["ctx"]["red"]["chance"])
		. override_failure_message("a certainty less the penalty is 0.8, exactly")
		. is_equal_approx(0.8, 0.0001)
	)
	assert_array(ContractLoader.validate("event", event)).is_empty()


## A hard floor, not zero: stacked with a maxed deficit the naive subtraction
## reaches exactly zero and every later attempt becomes a guaranteed failure with
## no way back out.
func test_steeper_odds_clamps_at_its_floor_rather_than_bottoming_out() -> void:
	_params.steeper_odds_delta = -0.2
	_player.exhaustion_component.current = _params.steeper_odds_at + 1.0
	_player.body_component.current = -_player.body_component.body_params.max_body
	TestSupport.drain_mana(_player)
	var event: Dictionary = _player.verb_controller.resolve("dodge", {})
	(
		assert_float(event["ctx"]["red"]["chance"])
		. override_failure_message("0.2 less 0.2 is 0.0, which the floor has to catch")
		. is_equal_approx(_params.steeper_odds_floor, 0.0001)
	)
	assert_array(ContractLoader.validate("event", event)).is_empty()


## Bodily harm reads the pool, never the attempted verb's own cost — the exact
## bug #183's review caught once on the oracle side.
func test_bodily_harm_deals_the_accumulated_deficit_not_the_verb_s_cost() -> void:
	var cost: float = _player.verb_controller.verb_params.dodge.cost
	(
		assert_bool(absf(cost - 20.0) > 0.001)
		. override_failure_message(
			(
				(
					"dodge.cost (%f) has drifted onto the test's own hardcoded 20.0 deficit — "
					+ "if the two ever coincide, this test can no longer distinguish "
					+ "deficit-based damage from cost-based damage"
				)
				% cost
			)
		)
		. is_true()
	)
	_arm_failure(_params.bodily_harm_at + 1.0)
	_player.body_component.current = -20.0
	var hp_before := _player.hp
	var event: Dictionary = _player.verb_controller.resolve("dodge", {})
	assert_str(event["outcome"]).is_equal("fail")
	(
		assert_float(hp_before - _player.hp)
		. override_failure_message("the deficit carried is 20, the verb's own cost is %f" % cost)
		. is_equal_approx(20.0, 0.001)
	)
	assert_array(ContractLoader.validate("event", event)).is_empty()


## A5: a failure that crosses the checkpoint cannot also trigger it — the onset
## is rolled against the value from before this same failure's own credit.
func test_a_checkpoint_crossing_failure_cannot_trigger_bodily_harm() -> void:
	_arm_failure(_params.bodily_harm_at - 1.0)
	_player.body_component.current = -20.0
	var hp_before := _player.hp
	var event: Dictionary = _player.verb_controller.resolve("dodge", {})
	assert_array(ContractLoader.validate("event", event)).is_empty()
	(
		assert_float(_player.exhaustion_component.current)
		. override_failure_message(
			"the failure still credits, it just does not read its own credit"
		)
		. is_equal_approx(_params.bodily_harm_at + 1.0, 0.0001)
	)
	(
		assert_float(_player.hp)
		. override_failure_message("79 is below the checkpoint; crossing it here must not fire it")
		. is_equal_approx(hp_before, 0.001)
	)


func test_the_next_failure_past_the_checkpoint_does_fire() -> void:
	_arm_failure(_params.bodily_harm_at + 1.0)
	_player.body_component.current = -20.0
	var hp_before := _player.hp
	var event: Dictionary = _player.verb_controller.resolve("dodge", {})
	assert_float(_player.hp).is_equal_approx(hp_before - 20.0, 0.001)
	assert_array(ContractLoader.validate("event", event)).is_empty()


## Dark energy's either/or. One seeded sub-roll picks a branch; the two are
## mutually exclusive, never both.
func test_a_dark_energy_surge_can_take_the_power_bonus() -> void:
	_params.dark_energy_backfire_chance = 0.0
	var unsurged := _damage_of_one_strike(0.0)
	var surged := _damage_of_one_strike(_params.dark_energy_at + 1.0)
	(
		assert_float(surged)
		. override_failure_message("a surge multiplies this one resolution's power")
		. is_equal_approx(unsurged * _params.dark_energy_power_multiplier, 0.01)
	)
	assert_str(_player.active_backlash_op).is_empty()
	var event: Dictionary = EventSink.events()[EventSink.events().size() - 1]
	assert_array(ContractLoader.validate("event", event)).is_empty()


func test_a_dark_energy_surge_can_backfire_instead() -> void:
	_params.dark_energy_backfire_chance = 1.0
	var unsurged := _damage_of_one_strike(0.0)
	var backfired := _damage_of_one_strike(_params.dark_energy_at + 1.0)
	(
		assert_float(backfired)
		. override_failure_message("a backfire grants no bonus; the two branches are exclusive")
		. is_equal_approx(unsurged, 0.01)
	)
	assert_str(_player.active_backlash_op).is_not_empty()
	var event: Dictionary = EventSink.events()[EventSink.events().size() - 1]
	assert_str(str(event["ctx"]["red"]["backlash_id"])).is_equal(_player.active_backlash_id)
	assert_array(ContractLoader.validate("event", event)).is_empty()


## A red failure short-circuits before dark energy is consulted at all.
func test_a_failed_roll_never_surges() -> void:
	_params.dark_energy_backfire_chance = 1.0
	_arm_failure(_params.dark_energy_at + 1.0)
	_player.body_component.current = -20.0
	var event: Dictionary = _player.verb_controller.resolve("dodge", {})
	assert_str(event["outcome"]).is_equal("fail")
	assert_str(_player.active_backlash_op).is_empty()
	assert_bool(event["ctx"]["red"].has("backlash_id")).is_false()
	assert_array(ContractLoader.validate("event", event)).is_empty()


## RFC 0006 A2b: a landed strike credits the *victim's* exhaustion, mirroring
## the oracle's `_credit_damage_exhaustion` (#254, `fight.py`).
func test_a_landed_strike_raises_the_target_s_exhaustion() -> void:
	_arm_success(0.0)
	var power: float = _player.verb_controller.verb_params.strike.power
	var hp_max: float = _enemy.hp_max
	var event: Dictionary = _player.verb_controller.resolve("strike", {"target": _enemy})
	assert_str(event["outcome"]).is_equal("success")
	var expected: float = _params.gain_per_damage_pct * (power / hp_max * 100.0)
	(
		assert_float(_enemy.exhaustion_component.current)
		. override_failure_message("a landed strike must credit the target, not the attacker")
		. is_equal_approx(expected, 0.01)
	)
	assert_float(_player.exhaustion_component.current).is_equal_approx(0.0, 0.0001)
	assert_array(ContractLoader.validate("event", event)).is_empty()


## A dodged swing never reaches `take_damage` at all, so the damage-driven
## exhaustion channel has nothing to credit.
func test_a_dodged_strike_credits_no_exhaustion_from_damage() -> void:
	_arm_success(0.0)
	_enemy.open_iframes()
	var event: Dictionary = _player.verb_controller.resolve("strike", {"target": _enemy})
	assert_str(event["outcome"]).is_equal("fail")
	(
		assert_float(_enemy.exhaustion_component.current)
		. override_failure_message("an i-framed target took no damage, so it gains no exhaustion")
		. is_equal_approx(0.0, 0.0001)
	)


## Bodily harm's self-inflicted HP loss (`_roll_the_red`'s failure branch) must
## not also fire the new damage-driven channel — mirroring `fight._resolve_red_failure`,
## which moves HP on bodily harm without ever calling `_credit_damage_exhaustion`.
func test_bodily_harms_self_damage_does_not_also_credit_the_damage_channel() -> void:
	_arm_failure(_params.bodily_harm_at + 1.0)
	_player.body_component.current = -20.0
	var before := _params.bodily_harm_at + 1.0 + _params.gain_per_failure
	var event: Dictionary = _player.verb_controller.resolve("dodge", {})
	assert_str(event["outcome"]).is_equal("fail")
	(
		assert_float(_player.exhaustion_component.current)
		. override_failure_message(
			"only the failed-red credit should land here, not a second damage-driven credit"
		)
		. is_equal_approx(before, 0.0001)
	)


## RFC 0013 B2 (#799): a backlash that empties the bar is the killing blow of
## the verb that was attempted, untyped and self-inflicted. 20 deficit into 5 HP.
func test_a_lethal_bodily_harm_backlash_reports_the_attempted_verb() -> void:
	_arm_failure(_params.bodily_harm_at + 1.0)
	_player.body_component.current = -20.0
	_player.hp = 5.0

	var event: Dictionary = _player.verb_controller.resolve(VerbParams.DODGE, {})

	assert_str(event["outcome"]).is_equal("fail")
	assert_bool(_player.is_downed).is_true()
	var blow: KillingBlow = _player.killing_blow
	assert_object(blow).is_not_null()
	if blow == null:
		return
	assert_float(blow.overkill).is_equal_approx(4.0, 0.0001)
	assert_str(blow.verb).is_equal(VerbParams.DODGE)
	assert_str(blow.damage_type).is_empty()
	assert_str(_player.last_killer_id).is_equal(_player.actor_id)


## An unaffordable verb at zero deficit: the pool cannot pay, and the curve makes
## the roll a certainty.
func _arm_success(exhaustion: float) -> void:
	_player.exhaustion_component.current = exhaustion
	_player.body_component.current = 5.0
	TestSupport.drain_mana(_player)
	_player.cooldowns.clear()


## Steeper odds with a delta of -1.0 and no floor drives the chance to zero, so
## the roll is an impossibility rather than a low probability.
func _arm_failure(exhaustion: float) -> void:
	_params.steeper_odds_delta = -1.0
	_params.steeper_odds_floor = 0.0
	_player.exhaustion_component.current = exhaustion
	_player.cooldowns.clear()
	TestSupport.drain_mana(_player)


## One strike into a fresh enemy at the given exhaustion, as the HP it took.
func _damage_of_one_strike(exhaustion: float) -> float:
	_enemy.hp = _enemy.hp_max
	_arm_success(exhaustion)
	BacklashRemap.clear(_player)
	_player.verb_controller.resolve("strike", {"target": _enemy})
	return _enemy.hp_max - _enemy.hp
