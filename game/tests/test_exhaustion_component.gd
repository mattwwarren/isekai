extends GdUnitTestSuite

# Exhaustion rises on a failed red roll and on nothing else, and it is cleared
# wholesale rather than drained (D-EXHAUST). Meditation's own call site is B5's;
# the death half is wired here (see `test_death_and_decay.gd`).


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_starts_empty() -> void:
	var component: ExhaustionComponent = auto_free(TestSupport.make_exhaustion_component())
	assert_float(component.current).is_equal_approx(0.0, 0.001)
	assert_float(component.percent()).is_equal_approx(0.0, 0.001)


## The amount is always the param, never a literal at the call site — 50 failures
## to fully exhaust. The first pick of 20.0 produced an inescapable loss spiral
## in simulation, which is why the number is pinned rather than described.
func test_one_failure_credits_exactly_the_tuned_gain() -> void:
	var component: ExhaustionComponent = auto_free(TestSupport.make_exhaustion_component())
	assert_float(component.exhaustion_params.gain_per_failure).is_equal_approx(2.0, 0.0001)
	component.credit_failure(component.exhaustion_params.gain_per_failure)
	assert_float(component.current).is_equal_approx(2.0, 0.0001)


func test_fifty_failures_reach_the_ceiling_exactly() -> void:
	var component: ExhaustionComponent = auto_free(TestSupport.make_exhaustion_component())
	for _failure in 50:
		component.credit_failure(component.exhaustion_params.gain_per_failure)
	assert_float(component.current).is_equal_approx(100.0, 0.0001)


## `exhaustion` is a percentage in `contract/schema/event.json`, so a value past
## the ceiling would fail validation at submit time rather than simply reading
## oddly.
func test_the_gain_clamps_rather_than_overflowing() -> void:
	var component: ExhaustionComponent = auto_free(TestSupport.make_exhaustion_component())
	for _failure in 200:
		component.credit_failure(component.exhaustion_params.gain_per_failure)
	assert_float(component.current).is_equal_approx(100.0, 0.0001)


func test_reset_clears_it_wholesale() -> void:
	var component: ExhaustionComponent = auto_free(TestSupport.make_exhaustion_component())
	component.credit_failure(40.0)
	component.reset()
	assert_float(component.current).is_equal_approx(0.0, 0.001)


## RFC 0006 A2b: a landed strike credits the victim's exhaustion at the same
## flat-per-percentage-of-hp_max rate as the oracle's `_credit_damage_exhaustion`.
func test_damage_credits_exhaustion_by_the_tuned_percentage() -> void:
	var component: ExhaustionComponent = auto_free(TestSupport.make_exhaustion_component())
	assert_float(component.exhaustion_params.gain_per_damage_pct).is_equal_approx(0.2, 0.0001)
	component.credit_damage(50.0, 100.0)
	assert_float(component.current).is_equal_approx(10.0, 0.0001)


func test_damage_driven_exhaustion_clamps_at_the_ceiling() -> void:
	var component: ExhaustionComponent = auto_free(TestSupport.make_exhaustion_component())
	for _hit in 20:
		component.credit_damage(500.0, 100.0)
	assert_float(component.current).is_equal_approx(100.0, 0.0001)


## D-CALM/D-MEDITATE's shallower clear: meditation.gd reads this instead of
## `reset()` so what does not clear survives as residue.
func test_clear_to_depth_reduces_current_by_the_depth_amount() -> void:
	var component: ExhaustionComponent = auto_free(TestSupport.make_exhaustion_component())
	component.credit_failure(40.0)
	component.clear_to_depth(15.0)
	assert_float(component.current).is_equal_approx(25.0, 0.001)


func test_clear_to_depth_floors_at_zero_when_depth_exceeds_current() -> void:
	var component: ExhaustionComponent = auto_free(TestSupport.make_exhaustion_component())
	component.credit_failure(10.0)
	component.clear_to_depth(50.0)
	assert_float(component.current).is_equal_approx(0.0, 0.001)


func test_clear_to_depth_of_the_ceiling_reproduces_a_full_clear() -> void:
	var component: ExhaustionComponent = auto_free(TestSupport.make_exhaustion_component())
	component.credit_failure(100.0)
	component.clear_to_depth(100.0)
	assert_float(component.current).is_equal_approx(0.0, 0.001)


## The onset curve, per checkpoint, against its literal formula rather than
## against "rises with distance" — D-SPLIT parity with the oracle's
## `onset_chance`, which is an independent implementation of the same three
## points.
func test_every_checkpoint_shares_the_same_onset_curve() -> void:
	var params := ExhaustionParams.new()
	for checkpoint: float in [
		params.woozy_at, params.steeper_odds_at, params.dark_energy_at, params.bodily_harm_at
	]:
		(
			assert_float(RedRoll.onset_chance(checkpoint, checkpoint, params.onset_ramp))
			. override_failure_message("onset must be impossible at checkpoint %f" % checkpoint)
			. is_equal_approx(0.0, 0.0001)
		)
		(
			assert_float(RedRoll.onset_chance(checkpoint + 10.0, checkpoint, params.onset_ramp))
			. override_failure_message("onset must be even odds half a ramp past %f" % checkpoint)
			. is_equal_approx(0.5, 0.0001)
		)
		(
			assert_float(RedRoll.onset_chance(checkpoint + 40.0, checkpoint, params.onset_ramp))
			. override_failure_message("onset must cap at a certainty past %f" % checkpoint)
			. is_equal_approx(1.0, 0.0001)
		)


## Split three ways (mirroring `test_red_roll.gd`'s own
## `test_below_a_checkpoint_consumes_no_draw`), one fresh
## `RandomNumberGenerator` per call, so a regression in any one of the three is
## individually attributable rather than only visible on their combined state.
func test_exhaustion_below_every_checkpoint_pre_consumes_no_draw() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 12345
	var before := rng.state
	RedRoll.roll_checkpoints_pre(0.0, ExhaustionParams.new(), rng)
	(
		assert_int(rng.state)
		. override_failure_message("no pre-checkpoint was reachable, so no draw may be spent")
		. is_equal(before)
	)


func test_exhaustion_below_every_checkpoint_post_success_consumes_no_draw() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 12345
	var before := rng.state
	RedRoll.roll_checkpoints_post(0.0, ExhaustionParams.new(), rng, true)
	(
		assert_int(rng.state)
		. override_failure_message(
			"no post-checkpoint was reachable on a success, so no draw may be spent"
		)
		. is_equal(before)
	)


func test_exhaustion_below_every_checkpoint_post_failure_consumes_no_draw() -> void:
	var rng := RandomNumberGenerator.new()
	rng.seed = 12345
	var before := rng.state
	RedRoll.roll_checkpoints_post(0.0, ExhaustionParams.new(), rng, false)
	(
		assert_int(rng.state)
		. override_failure_message(
			"no post-checkpoint was reachable on a failure, so no draw may be spent"
		)
		. is_equal(before)
	)
