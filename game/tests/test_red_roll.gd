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

# -- Golden roll-order pin constants (D-RED, D-EXHAUST, D-SPLIT) -----------
#
# See the doc comments on the two golden tests below for the full scenario
# derivations. Twin tests live in
# oracle/isekai_oracle/tests/unit/balance/test_fight.py under the same
# header.

const GOLDEN_SEED := 20260921
const GOLDEN_EXHAUSTION := 90.0
const GOLDEN_DEFICIT := 40.0
const GOLDEN_STEEPENED_CHANCE := 0.48
# Recorded once against GOLDEN_SEED -- see the golden test's own run-once note.
const GOLDEN_SUCCESS := true
const GOLDEN_DARK_ENERGY := true
const GOLDEN_BODILY_HARM := false

# A second golden scenario, distinct from GOLDEN_SEED's exhaustion=90.0: there, woozy and
# steeper-odds are both already certain, so a positional swap between their draws is not
# independently observable. Here exhaustion sits half way up steeper-odds' own ramp
# (checkpoint 40, certainty at 60) while woozy (checkpoint 20, certainty at 40) is already
# certain -- so a swap of the woozy/steeper-odds draws changes whether steeper-odds fires,
# and the discriminating success/failure roll below (strictly between the steepened and raw
# chance) makes that flip externally observable.
#
# Godot's RandomNumberGenerator output for a given seed cannot be hand-derived, and this
# scenario needs two relational properties, not just "any values": the draw the woozy check
# consumes and the draw the steeper-odds check consumes must fall on opposite sides of
# steeper-odds' onset chance (0.5), and the success/failure draw must fall strictly between
# the steepened and raw chance -- otherwise both orders resolve the same way and the test
# proves nothing. The golden test below re-derives all three draws against a probe RNG seeded
# identically and asserts both properties directly, rather than trusting this comment. Found
# by probing candidate seeds from 20260922 upward for the first satisfying both; the first
# nine candidates (20260922-20260973) fail one property or the other -- 20260974 is the first
# that satisfies both.
const SWAP_GUARD_SEED := 20260974
const SWAP_GUARD_EXHAUSTION := 50.0
const SWAP_GUARD_DEFICIT := 40.0
const SWAP_GUARD_STEEPENED_CHANCE := 0.48
const SWAP_GUARD_RAW_CHANCE := 0.68
# Recorded once against SWAP_GUARD_SEED -- see the swap-guard test's own run-once note.
# false: the discriminating draw (~0.524) sits above the steepened chance (0.48), so the
# unswapped order (steeper-odds fires, chance steepens) fails. A swap stops steeper-odds
# firing, leaving the raw chance (0.68) -- which the same draw beats -- turning failure
# into success.
const SWAP_GUARD_SUCCESS := false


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


## Mirrors `fight._pct_of_pool`/`_credit_damage_exhaustion`: gain scales linearly
## with the percentage of `hp_max` a landed attack took, at the tuned rate.
func test_damage_exhaustion_gain_scales_with_percentage_of_hp_max() -> void:
	(
		assert_float(RedRoll.damage_exhaustion_gain(50.0, 100.0, 0.2))
		. override_failure_message("50 of 100 hp_max is 50%%, at 0.2 per point that is 10.0")
		. is_equal_approx(10.0, 0.0001)
	)


func test_damage_exhaustion_gain_is_zero_without_a_pool() -> void:
	assert_float(RedRoll.damage_exhaustion_gain(50.0, 0.0, 0.2)).is_equal_approx(0.0, 0.0001)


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
	assert_float(params.gain_per_damage_pct).is_equal_approx(0.2, 0.0001)
	assert_float(RedRoll.CHANCE_FLOOR).is_equal_approx(0.2, 0.0001)


## Composes RedRoll's four functions against one shared RandomNumberGenerator,
## in the literal order fight._attempt_red's docstring and
## VerbController._roll_the_red's doc-comment state: woozy onset, steeper-odds
## onset, the success/failure roll, then dark energy on a success or bodily
## harm on a failure.
##
## GDScript's PRNG sequence for a chosen seed cannot be hand-derived without
## running Godot: this test was run once against GOLDEN_SEED, its actual
## outcomes recorded as the GOLDEN_* constants above, then re-run to confirm
## green.
func test_a_golden_fixed_seed_pins_the_reds_full_roll_order() -> void:
	var params := _params()
	var rng := _rng(GOLDEN_SEED)

	var state_before_pre := rng.state
	var pre := RedRoll.roll_checkpoints_pre(GOLDEN_EXHAUSTION, params, rng)
	(
		assert_bool(pre[RedRoll.WOOZY])
		. override_failure_message(
			"golden roll order stage 1 (woozy onset) must pin true at exhaustion 90.0"
		)
		. is_true()
	)
	(
		assert_bool(pre[RedRoll.STEEPER_ODDS])
		. override_failure_message(
			"golden roll order stage 2 (steeper-odds onset) must pin true at exhaustion 90.0"
		)
		. is_true()
	)
	(
		assert_int(rng.state)
		. override_failure_message(
			"stages 1-2 (woozy, steeper-odds) must consume draws from the stream"
		)
		. is_not_equal(state_before_pre)
	)
	var state_after_pre := rng.state

	var odds := RedRoll.steepened(RedRoll.chance(GOLDEN_DEFICIT), params)
	(
		assert_float(odds)
		. override_failure_message(
			"steeper odds must steepen the chance to 0.48 ahead of the success/failure roll"
		)
		. is_equal_approx(GOLDEN_STEEPENED_CHANCE, 0.0001)
	)

	var rolled := RedRoll.attempt(GOLDEN_DEFICIT, rng, odds)
	(
		assert_bool(rolled["success"])
		. override_failure_message("stage 3 (success/failure roll) must pin GOLDEN_SUCCESS")
		. is_equal(GOLDEN_SUCCESS)
	)
	(
		assert_int(rng.state)
		. override_failure_message("stage 3 (success/failure roll) must consume a draw")
		. is_not_equal(state_after_pre)
	)
	var state_after_attempt := rng.state

	var post := RedRoll.roll_checkpoints_post(GOLDEN_EXHAUSTION, params, rng, rolled["success"])
	(
		assert_bool(post[RedRoll.DARK_ENERGY])
		. override_failure_message(
			"stage 4 (dark energy, success branch) must pin GOLDEN_DARK_ENERGY"
		)
		. is_equal(GOLDEN_DARK_ENERGY)
	)
	(
		assert_bool(post[RedRoll.BODILY_HARM])
		. override_failure_message(
			"stage 4 (bodily harm, failure branch) must pin GOLDEN_BODILY_HARM"
		)
		. is_equal(GOLDEN_BODILY_HARM)
	)
	(
		assert_int(rng.state)
		. override_failure_message("stage 4 (dark energy xor bodily harm) must consume a draw")
		. is_not_equal(state_after_attempt)
	)


## A swap of the woozy and steeper-odds draws must flip whether steeper-odds fires and
## therefore this attempt's success/failure -- see the SWAP_GUARD_* constants above for the
## full scenario derivation. Same run-once-and-pin pattern as GOLDEN_SEED, extended by two
## checks this test proves against a probe RNG rather than trusting the derivation comment:
## the straddle property (draws 1-2 sit on opposite sides of steeper-odds' 0.5 onset chance,
## so a swap stops the wrong one from firing) and the discriminator property (the
## success/failure draw sits strictly between the steepened and raw chance, so the two
## orders' outcomes actually differ). Without both, a positional swap could leave the
## outcome unchanged and this test would pass either way.
func test_a_positional_swap_of_woozy_and_steeper_odds_flips_which_stage_fires() -> void:
	var params := _params()

	var probe := _rng(SWAP_GUARD_SEED)
	var woozy_draw := probe.randf()
	var steeper_odds_draw := probe.randf()
	var discriminating_draw := probe.randf()
	(
		assert_float(woozy_draw)
		. override_failure_message(
			"draw 1 must sit at or past steeper-odds' 0.5 onset chance -- a swap must stop it firing"
		)
		. is_greater_equal(0.5)
	)
	(
		assert_float(steeper_odds_draw)
		. override_failure_message(
			"draw 2 must sit below steeper-odds' 0.5 onset chance -- the unswapped order fires it"
		)
		. is_less(0.5)
	)
	(
		assert_float(discriminating_draw)
		. override_failure_message(
			(
				"the discriminating draw must sit strictly above the steepened chance -- else the"
				+ " unswapped order also succeeds and the swap proves nothing"
			)
		)
		. is_greater(SWAP_GUARD_STEEPENED_CHANCE)
	)
	(
		assert_float(discriminating_draw)
		. override_failure_message(
			(
				"the discriminating draw must sit strictly below the raw chance -- else the swapped"
				+ " order also fails and the swap proves nothing"
			)
		)
		. is_less(SWAP_GUARD_RAW_CHANCE)
	)

	var rng := _rng(SWAP_GUARD_SEED)

	var pre := RedRoll.roll_checkpoints_pre(SWAP_GUARD_EXHAUSTION, params, rng)
	(
		assert_bool(pre[RedRoll.WOOZY])
		. override_failure_message("woozy must stay true either way (its onset is certain)")
		. is_true()
	)
	(
		assert_bool(pre[RedRoll.STEEPER_ODDS])
		. override_failure_message("steeper-odds must pin true here, in the unswapped order")
		. is_true()
	)

	var odds := RedRoll.chance(SWAP_GUARD_DEFICIT)
	(
		assert_float(odds)
		. override_failure_message(
			"the raw (unsteepened) chance must be 0.68 ahead of the steeper-odds check"
		)
		. is_equal_approx(SWAP_GUARD_RAW_CHANCE, 0.0001)
	)
	if pre[RedRoll.STEEPER_ODDS]:
		odds = RedRoll.steepened(odds, params)
	(
		assert_float(odds)
		. override_failure_message("steeper-odds firing must steepen the chance to 0.48")
		. is_equal_approx(SWAP_GUARD_STEEPENED_CHANCE, 0.0001)
	)

	var rolled := RedRoll.attempt(SWAP_GUARD_DEFICIT, rng, odds)
	(
		assert_bool(rolled["success"])
		. override_failure_message("a woozy/steeper-odds swap must flip SWAP_GUARD_SUCCESS")
		. is_equal(SWAP_GUARD_SUCCESS)
	)

	var state_before_post := rng.state
	RedRoll.roll_checkpoints_post(SWAP_GUARD_EXHAUSTION, params, rng, rolled["success"])
	(
		assert_int(rng.state)
		. override_failure_message(
			"exhaustion 50.0 is below both checkpoints (60.0, 80.0): zero draw either way"
		)
		. is_equal(state_before_post)
	)


func _rng(seed_value: int) -> RandomNumberGenerator:
	var rng := RandomNumberGenerator.new()
	rng.seed = seed_value
	return rng


func _params() -> ExhaustionParams:
	return ExhaustionParams.new()


## The `ctx.red` record names the pool a roll read (RFC 0015 B1): the deficit, the
## chance it was rolled at, the outcome and `pool`, and nothing else.
func test_record_builds_the_contract_red_shape_with_its_pool() -> void:
	var record := RedRoll.record(25.0, {"chance": 0.6, "success": true}, true, "body")
	assert_dict(record).is_equal(
		{"deficit_pct": 25.0, "chance": 0.6, "success": true, "pool": "body"}
	)
