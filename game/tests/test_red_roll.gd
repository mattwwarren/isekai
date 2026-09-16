extends GdUnitTestSuite

# The odds curves, in isolation and against their literal formulas rather than
# against a "rises with the deficit" property — D-SPLIT means the oracle
# simulator computes the same numbers from its own independent implementation,
# and two curves that are merely both monotonic can still disagree everywhere.
#
# Every pinned value here has a twin constant in
# `oracle/isekai_oracle/balance/fight.py` (`RED_CHANCE_FLOOR`, `ONSET_RAMP`,
# `STEEPER_ODDS_PENALTY`, `PROBABILITY_FLOOR`).

const POOL := 100.0
const RAMP := 20.0


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_chance_is_a_certainty_at_zero_deficit() -> void:
	assert_float(RedRoll.chance(0.0)).is_equal_approx(1.0, 0.0001)


func test_chance_falls_to_the_floor_at_one_full_pool_in_the_red() -> void:
	assert_float(RedRoll.chance(100.0)).is_equal_approx(0.2, 0.0001)


func test_chance_is_linear_between_the_two_ends() -> void:
	(
		assert_float(RedRoll.chance(50.0))
		. override_failure_message("chance(50) must be exactly 1.0 - 0.8 * 0.5")
		. is_equal_approx(0.6, 0.0001)
	)


func test_chance_clamps_a_deficit_past_one_pool() -> void:
	assert_float(RedRoll.chance(400.0)).is_equal_approx(0.2, 0.0001)


func test_deficit_is_zero_while_the_pool_is_not_in_the_red() -> void:
	assert_float(RedRoll.deficit_pct(35.0, POOL)).is_equal_approx(0.0, 0.0001)
	assert_float(RedRoll.deficit_pct(0.0, POOL)).is_equal_approx(0.0, 0.0001)


func test_one_full_pool_in_the_red_reads_as_a_hundred() -> void:
	assert_float(RedRoll.deficit_pct(-POOL, POOL)).is_equal_approx(100.0, 0.0001)


func test_the_deficit_cap_holds_past_one_pool() -> void:
	(
		assert_float(RedRoll.deficit_pct(-POOL * 3.0, POOL))
		. override_failure_message("D-RED prices at most one pool of deficit")
		. is_equal_approx(100.0, 0.0001)
	)


func test_attempt_reports_the_raw_curve_when_no_chance_is_supplied() -> void:
	var rolled := RedRoll.attempt(50.0, _rng(7))
	assert_float(rolled["chance"]).is_equal_approx(0.6, 0.0001)


## Steeper odds hands its already-adjusted chance down rather than making the
## resolver re-derive it, so the override has to be used verbatim.
func test_attempt_uses_a_supplied_chance_verbatim() -> void:
	var rolled := RedRoll.attempt(50.0, _rng(7), 0.05)
	assert_float(rolled["chance"]).is_equal_approx(0.05, 0.0001)


func test_a_certain_chance_always_succeeds() -> void:
	for seed_value in 32:
		assert_bool(RedRoll.attempt(0.0, _rng(seed_value))["success"]).is_true()


func test_a_zero_chance_never_succeeds() -> void:
	for seed_value in 32:
		assert_bool(RedRoll.attempt(0.0, _rng(seed_value), 0.0)["success"]).is_false()


func test_onset_is_impossible_at_the_checkpoint_itself() -> void:
	assert_float(RedRoll.onset_chance(20.0, 20.0, RAMP)).is_equal_approx(0.0, 0.0001)


func test_onset_is_even_odds_half_way_up_the_ramp() -> void:
	assert_float(RedRoll.onset_chance(30.0, 20.0, RAMP)).is_equal_approx(0.5, 0.0001)


func test_onset_is_certain_a_full_ramp_past_the_checkpoint() -> void:
	assert_float(RedRoll.onset_chance(40.0, 20.0, RAMP)).is_equal_approx(1.0, 0.0001)
	assert_float(RedRoll.onset_chance(90.0, 20.0, RAMP)).is_equal_approx(1.0, 0.0001)


func test_onset_is_zero_below_the_checkpoint() -> void:
	assert_float(RedRoll.onset_chance(19.9, 20.0, RAMP)).is_equal_approx(0.0, 0.0001)


## Load-bearing for replay parity, not an optimisation: a draw burned on a
## checkpoint that cannot fire shifts every later draw in the same resolution.
func test_below_a_checkpoint_consumes_no_draw() -> void:
	var params := _params()
	var rng := _rng(99)
	var before := rng.state
	var rolled := RedRoll.roll_checkpoints_pre(0.0, params, rng)
	assert_bool(rolled[RedRoll.WOOZY]).is_false()
	assert_bool(rolled[RedRoll.STEEPER_ODDS]).is_false()
	(
		assert_int(rng.state)
		. override_failure_message("a checkpoint below its threshold must not touch the stream")
		. is_equal(before)
	)


func test_at_or_past_a_checkpoint_a_draw_is_consumed() -> void:
	var rng := _rng(99)
	var before := rng.state
	RedRoll.roll_checkpoints_pre(20.0, _params(), rng)
	assert_int(rng.state).is_not_equal(before)


func test_steeper_odds_subtracts_its_penalty() -> void:
	assert_float(RedRoll.steepened(0.6, _params())).is_equal_approx(0.4, 0.0001)


## A hard floor, not zero: stacked with a maxed deficit the naive subtraction
## reaches 0.0 and turns every later attempt into a guaranteed failure with no
## way back out.
func test_steeper_odds_clamps_at_its_floor() -> void:
	assert_float(RedRoll.steepened(0.2, _params())).is_equal_approx(0.05, 0.0001)


func test_the_post_roll_asks_only_dark_energy_on_a_success() -> void:
	var rolled := RedRoll.roll_checkpoints_post(100.0, _params(), _rng(3), true)
	assert_bool(rolled[RedRoll.DARK_ENERGY]).is_true()
	assert_bool(rolled[RedRoll.BODILY_HARM]).is_false()


func test_the_post_roll_asks_only_bodily_harm_on_a_failure() -> void:
	var rolled := RedRoll.roll_checkpoints_post(100.0, _params(), _rng(3), false)
	assert_bool(rolled[RedRoll.BODILY_HARM]).is_true()
	assert_bool(rolled[RedRoll.DARK_ENERGY]).is_false()


## The parity list itself: the defaults this side ships have to be the oracle's,
## since neither runtime reads the other's numbers.
func test_the_shipped_defaults_match_the_oracle_simulator() -> void:
	var params := _params()
	assert_float(params.onset_ramp).is_equal_approx(20.0, 0.0001)
	assert_float(params.gain_per_failure).is_equal_approx(2.0, 0.0001)
	assert_float(params.woozy_cooldown_multiplier).is_equal_approx(1.5, 0.0001)
	assert_float(params.steeper_odds_delta).is_equal_approx(-0.2, 0.0001)
	assert_float(params.steeper_odds_floor).is_equal_approx(0.05, 0.0001)
	assert_float(params.dark_energy_backfire_chance).is_equal_approx(0.25, 0.0001)
	assert_float(params.dark_energy_power_multiplier).is_equal_approx(1.5, 0.0001)
	assert_float(params.woozy_at).is_equal_approx(20.0, 0.0001)
	assert_float(params.steeper_odds_at).is_equal_approx(40.0, 0.0001)
	assert_float(params.dark_energy_at).is_equal_approx(60.0, 0.0001)
	assert_float(params.bodily_harm_at).is_equal_approx(80.0, 0.0001)
	assert_float(RedRoll.CHANCE_FLOOR).is_equal_approx(0.2, 0.0001)


func _rng(seed_value: int) -> RandomNumberGenerator:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value
	return rng


func _params() -> ExhaustionParams:
	return ExhaustionParams.new()
