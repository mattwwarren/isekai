extends GdUnitTestSuite

# #618, operator option C: a soothed, persuaded or yielded hostile stays on the
# wall clock but does not close distance on the player. The approach tick is
# keyed to disposition (D-SOCIAL: such a body is no longer a standing hostile),
# so a body that is not hostile never enters or keeps the APPROACH state. Only
# the approach is gated: the pause (D-TURN) and the break states, follow
# included, are deliberately unchanged, and these cases pin that too.

const STEP := 1.0 / 60.0
## One tick past the idle hold, so a single `tick()` runs the notice decision.
const IDLE_TICK_S := (EnemySquare.IDLE_MS + 1) / 1000.0
## Inside the 320px aggro radius and outside intimidate's 220px reach, so a
## `tick()` at this gap notices the player without emitting an intimidate event.
const BETWEEN_GAP_PX := 260.0
const CHASE_FRAMES := 120
const FOLLOW_FRAMES := 60
const DISTANCE_TOLERANCE_PX := 0.001
## Where `_prime_break` sets the clock before the tipping verb resolves.
const _PRIMED_TICK := 5000
## Dispositions that must not approach, and the band each one sits in. The
## hostile threshold is -0.3 (`Actor.disposition_kind()`), so -0.29 is the last
## neutral value and -0.31 the first hostile one.
const NON_HOSTILE_BANDS := {
	"neutral at zero": 0.0,
	"neutral just above the hostile edge": -0.29,
	"neutral just below the friendly edge": 0.29,
	"friendly": 0.5,
	"friendly at the ceiling": 1.0,
}
const HOSTILE_BANDS := {
	"hostile just below the edge": -0.31,
	"hostile at the floor": -1.0,
}

var _player: PlayerActor
var _enemy: EnemySquare
var _arena: Arena
var _arena_player: PlayerActor
var _arena_enemy: EnemySquare


func before_test() -> void:
	EventSink.clear()
	_player = auto_free(TestSupport.make_player())
	add_child(_player)
	_enemy = auto_free(TestSupport.make_enemy())
	add_child(_enemy)
	_enemy.global_position = Vector2.ZERO
	TestSupport.place_at_edge_gap(_player, _enemy, BETWEEN_GAP_PX)


func after_test() -> void:
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func test_neutral_idle_does_not_enter_approach() -> void:
	_enemy.disposition = 0.0

	_enemy.tick(IDLE_TICK_S)

	_assert_not_approaching(_enemy, "a neutral body at the aggro range")
	assert_object(_enemy.attack_target).is_null()
	assert_array(EventSink.events()).is_empty()


func test_neutral_distance_to_player_never_shrinks() -> void:
	_enemy.disposition = 0.0
	var start := _enemy.edge_distance_to(_player)
	var closest := start

	for _frame in range(CHASE_FRAMES):
		_enemy.tick(STEP)
		await TestSupport.advance_one_physics_frame(self)
		closest = minf(closest, _enemy.edge_distance_to(_player))

	(
		assert_float(closest)
		. override_failure_message(
			"a neutral body closed on the player from %.2f to %.2f" % [start, closest]
		)
		. is_greater_equal(start - DISTANCE_TOLERANCE_PX)
	)


func test_a_body_soothed_mid_chase_stops_closing() -> void:
	_enemy.tick(IDLE_TICK_S)
	assert_int(_enemy.state).is_equal(EnemySquare.State.APPROACH)

	_enemy.disposition = 0.0
	_enemy.tick(STEP)

	(
		assert_int(_enemy.state)
		. override_failure_message("a chaser that went neutral should drop the chase")
		. is_equal(EnemySquare.State.IDLE)
	)
	assert_vector(_enemy.movement_component.input_direction).is_equal(Vector2.ZERO)


func test_only_a_hostile_disposition_band_approaches() -> void:
	for band: String in NON_HOSTILE_BANDS:
		_reset_for_notice(_enemy, NON_HOSTILE_BANDS[band])
		_enemy.tick(IDLE_TICK_S)
		_assert_not_approaching(_enemy, band)

	for band: String in HOSTILE_BANDS:
		_reset_for_notice(_enemy, HOSTILE_BANDS[band])
		_enemy.tick(IDLE_TICK_S)
		(
			assert_int(_enemy.state)
			. override_failure_message("%s should still approach" % band)
			. is_equal(EnemySquare.State.APPROACH)
		)


func test_a_yielded_body_stays_put_after_the_yield_expires() -> void:
	_build_arena_fixture()
	_prime_break(-0.5)
	_arena_player.verb_controller.resolve("persuade", {"target": _arena_enemy})
	assert_str(_arena_enemy.will_break_state).is_equal("yield")
	_arena.turn_controller.current_tick = _arena_enemy.will_break_until_ms
	_arena_enemy.tick(0.016)
	assert_bool(_arena_enemy.is_will_broken()).is_false()
	assert_str(_arena_enemy.will_break_state).is_empty()

	TestSupport.place_at_edge_gap(_arena_player, _arena_enemy, BETWEEN_GAP_PX)
	_arena_enemy.tick(IDLE_TICK_S)

	_assert_not_approaching(_arena_enemy, "a body whose yield just expired")


func test_soothed_into_neutral_does_not_approach() -> void:
	_enemy.disposition = -1.0
	_enemy.disposition = -0.29

	_enemy.tick(IDLE_TICK_S)

	_assert_not_approaching(_enemy, "a body soothed to just above the hostile edge")
	assert_object(_enemy.attack_target).is_null()
	assert_array(EventSink.events()).is_empty()


func test_a_standing_hostile_still_closes() -> void:
	var start := _enemy.edge_distance_to(_player)

	_enemy.tick(IDLE_TICK_S)
	assert_int(_enemy.state).is_equal(EnemySquare.State.APPROACH)
	for _frame in range(CHASE_FRAMES):
		_enemy.tick(STEP)
		await TestSupport.advance_one_physics_frame(self)

	assert_float(_enemy.edge_distance_to(_player)).is_less(start - 1.0)


func test_a_standing_hostile_is_still_paused_in_turn_mode() -> void:
	_build_arena_fixture()
	_arena.turn_controller.enabled = true
	_arena_enemy.state = EnemySquare.State.APPROACH
	var elapsed_before := _arena_enemy._elapsed_ms
	var position_before := _arena_enemy.global_position

	assert_bool(_arena.turn_controller.should_pause_enemy(_arena_enemy)).is_true()
	_arena_enemy._physics_process(0.0)

	assert_float(_arena_enemy._elapsed_ms).is_equal(elapsed_before)
	assert_vector(_arena_enemy.global_position).is_equal(position_before)
	assert_int(_arena_enemy.state).is_equal(EnemySquare.State.APPROACH)


## RFC 0006 B5: the exhausted grey is a display tint over the base colour. It
## never writes disposition, so an exhausted hostile is still a standing hostile
## that turn mode holds, and in real time it still closes.
func test_an_exhausted_hostile_is_unchanged_by_the_guard() -> void:
	_build_arena_fixture()
	_arena.turn_controller.enabled = true
	_arena_enemy.exhaustion_component.credit_failure(ExhaustionComponent.MAX_EXHAUSTION - 1.0)

	assert_that(_arena_enemy.exhaustion_component.tell_color(Actor.COLOR_HOSTILE)).is_not_equal(
		Actor.COLOR_HOSTILE
	)
	assert_str(_arena_enemy.disposition_kind()).is_equal(Actor.DISPOSITION_HOSTILE)
	assert_bool(_arena.turn_controller.should_pause_enemy(_arena_enemy)).is_true()

	_enemy.exhaustion_component.credit_failure(ExhaustionComponent.MAX_EXHAUSTION - 1.0)
	_enemy.tick(IDLE_TICK_S)
	assert_int(_enemy.state).is_equal(EnemySquare.State.APPROACH)


## Follow is a break state driven by `_tick_following`, not the approach tick,
## so the guard must leave it alone: a follower closing on the player is
## deliberate D-SOCIAL behaviour. Entered by the two calls
## `SocialResolution._soothe` makes when the follow threshold is crossed.
func test_a_following_body_still_closes_on_the_player() -> void:
	_enemy.disposition = 0.7
	_enemy.set_attention(_player)
	_enemy.enter_break_state(
		SocialParams.FOLLOW_STATE, _enemy.verb_controller.social_params.follow_duration_ms
	)
	assert_str(_enemy.will_break_state).is_equal(SocialParams.FOLLOW_STATE)
	assert_str(_enemy.disposition_kind()).is_equal(Actor.DISPOSITION_FRIENDLY)
	var start := _enemy.edge_distance_to(_player)
	assert_float(start).is_greater(_enemy.verb_controller.social_params.follow_distance_px)
	var previous := start

	for _frame in range(FOLLOW_FRAMES):
		_enemy.tick(STEP)
		assert_int(_enemy.state).is_not_equal(EnemySquare.State.APPROACH)
		await TestSupport.advance_one_physics_frame(self)
		previous = _enemy.edge_distance_to(_player)

	assert_float(previous).is_less(start - 1.0)


func _assert_not_approaching(enemy: EnemySquare, who: String) -> void:
	(
		assert_int(enemy.state)
		. override_failure_message("%s must not enter the approach" % who)
		. is_not_equal(EnemySquare.State.APPROACH)
	)
	(
		assert_vector(enemy.movement_component.input_direction)
		. override_failure_message("%s must not be steering at the player" % who)
		. is_equal(Vector2.ZERO)
	)


## Back to a fresh idle body at the notice gap with `disposition`, so one case
## can walk several bands without one band's state leaking into the next.
func _reset_for_notice(enemy: EnemySquare, disposition: float) -> void:
	enemy.disposition = disposition
	enemy._enter(EnemySquare.State.IDLE)
	enemy._elapsed_ms = 0.0
	enemy.attack_target = null
	TestSupport.place_at_edge_gap(_player, enemy, BETWEEN_GAP_PX)


## The arena fixture, for pause, break-expiry and state assertions. Distance is
## never asserted here: `MovementComponent._physics_process` zeroes input while
## the arena's floor is not loaded, so a distance check would pass vacuously.
func _build_arena_fixture() -> void:
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena_player = auto_free(TestSupport.make_player("player:arena"))
	_arena.actors.add_child(_arena_player, true)
	_arena_enemy = auto_free(TestSupport.make_enemy("enemy:arena"))
	_arena.actors.add_child(_arena_enemy, true)
	_arena_player.global_position = Vector2.ZERO
	_arena_enemy.global_position = Vector2(60.0, 0.0)


## Leaves the target one point of will short of breaking, so a single resolve is
## what tips it. Copied from `test_break_states.gd`: the four existing copies
## differ in signature, so this suite carries its own rather than widening
## `TestSupport` for #618.
func _prime_break(disposition: float) -> void:
	_arena_player.mana_component.reset()
	_arena_player.cooldowns.clear()
	_arena_enemy.disposition = disposition
	_arena_enemy.will = 1.0
	_arena_enemy.will_break_state = ""
	_arena_enemy.will_break_until_ms = 0
	_arena_enemy.dialogue_affordance_open = false
	# Off zero, so a deadline stamped from anything but the clock cannot pass.
	_arena.turn_controller.current_tick = _PRIMED_TICK
