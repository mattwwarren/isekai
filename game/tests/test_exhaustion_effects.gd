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
const TOLERANCE_MS := 6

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


## Woozy lengthens the actor's own wind-up — `cooldown_ms`, the one column that
## means "how long before you can act again" for every verb and every body.
func test_woozy_lengthens_this_attempt_s_cooldown() -> void:
	var authored: int = _player.verb_controller.verb_params.dodge.cooldown_ms
	_arm_success(_params.woozy_at + 1.0)
	_player.verb_controller.resolve("dodge", {})
	var woozy_remaining := _player.verb_controller.cooldown_remaining_ms("dodge")
	(
		assert_int(woozy_remaining)
		. override_failure_message("woozy must multiply the cooldown, not merely delay it")
		. is_between(
			int(authored * _params.woozy_cooldown_multiplier) - TOLERANCE_MS,
			int(authored * _params.woozy_cooldown_multiplier)
		)
	)


func test_without_woozy_the_cooldown_is_the_authored_one() -> void:
	var authored: int = _player.verb_controller.verb_params.dodge.cooldown_ms
	_arm_success(0.0)
	_player.verb_controller.resolve("dodge", {})
	assert_int(_player.verb_controller.cooldown_remaining_ms("dodge")).is_between(
		authored - TOLERANCE_MS, authored
	)


## A woozy dodge has a shorter window and a longer cooldown than the same dodge
## without it — both fields move together, mirroring the oracle's own
## `verb.dodge.window_ms /= WOOZY_COOLDOWN_MULTIPLIER` (D-SPLIT).
func test_woozy_shrinks_a_dodge_s_i_frame_window() -> void:
	var authored: int = _player.verb_controller.verb_params.dodge.window_ms
	_arm_success(_params.woozy_at + 1.0)
	_player.verb_controller.resolve("dodge", {})
	var expected := int(authored / _params.woozy_cooldown_multiplier)
	(
		assert_int(_player.iframe_remaining_ms())
		. override_failure_message("a woozy dodge covers less, it does not cover more")
		. is_between(expected - TOLERANCE_MS, expected)
	)


## Parry's `window_ms` is its *press* window, not an i-frame span. The oracle
## models dodge only, and shrinking a window it does not model would invent a
## divergence in the other direction.
func test_woozy_never_touches_a_parry_window() -> void:
	var spec: VerbSpec = _player.verb_controller.verb_params.parry.duplicate(true)
	var authored_window: int = spec.window_ms
	var authored_cooldown: int = spec.cooldown_ms
	_player.verb_controller._apply_woozy("parry", spec, _params)
	assert_int(spec.window_ms).is_equal(authored_window)
	(
		assert_int(spec.cooldown_ms)
		. override_failure_message("every verb's cooldown lengthens, parry included")
		. is_equal(int(authored_cooldown * _params.woozy_cooldown_multiplier))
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
	_player.mana_component.current = -_player.mana_component.mana_params.max_mana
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
	_player.mana_component.current = -20.0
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
	_player.mana_component.current = -20.0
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
	_player.mana_component.current = -20.0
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
	_player.mana_component.current = -20.0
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
	_enemy.open_iframes(2000)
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
	_player.mana_component.current = -20.0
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


## An unaffordable verb at zero deficit: the pool cannot pay, and the curve makes
## the roll a certainty.
func _arm_success(exhaustion: float) -> void:
	_player.exhaustion_component.current = exhaustion
	_player.mana_component.current = 5.0
	_player.cooldowns.clear()


## Steeper odds with a delta of -1.0 and no floor drives the chance to zero, so
## the roll is an impossibility rather than a low probability.
func _arm_failure(exhaustion: float) -> void:
	_params.steeper_odds_delta = -1.0
	_params.steeper_odds_floor = 0.0
	_player.exhaustion_component.current = exhaustion
	_player.cooldowns.clear()


## One strike into a fresh enemy at the given exhaustion, as the HP it took.
func _damage_of_one_strike(exhaustion: float) -> float:
	_enemy.hp = _enemy.hp_max
	_arm_success(exhaustion)
	BacklashRemap.clear(_player)
	_player.verb_controller.resolve("strike", {"target": _enemy})
	return _enemy.hp_max - _enemy.hp
