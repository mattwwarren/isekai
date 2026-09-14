extends GdUnitTestSuite

# An enemy has to show its intent before it swings, or jump and crouch are
# reflex tests rather than reads. The tell's length is a tier in
# TelegraphParams, and the tier is what the Event reports.

const STEP := 1.0 / 60.0
## Three seconds at the project's 60Hz physics tick.
const APPROACH_BUDGET_FRAMES := 180
## Well outside the widest aggro radius, so the parked square stays idle.
const FIXTURE_PARK_PX := 2000.0

var _player: PlayerActor
var _enemy: EnemySquare


func before_test() -> void:
	EventSink.clear()
	_player = auto_free(TestSupport.make_player())
	add_child(_player)
	_enemy = auto_free(TestSupport.make_enemy())
	add_child(_enemy)
	_enemy.global_position = _player.global_position + Vector2(20.0, 0.0)
	_enemy.attack_target = _player


func after_test() -> void:
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func test_it_starts_idle() -> void:
	assert_int(_enemy.state).is_equal(EnemySquare.State.IDLE)
	assert_int(_enemy.current_tier).is_equal(0)
	assert_float(_enemy.telegraph_progress()).is_equal_approx(0.0, 0.001)


func test_each_tier_fills_the_bar_over_its_configured_span() -> void:
	var params := _enemy.telegraph_params
	for tier in params.tier_count():
		var enemy: EnemySquare = auto_free(TestSupport.make_enemy())
		add_child(enemy)
		enemy.attack_target = _player
		enemy.begin_telegraph(tier, _player)
		var span_s := params.ms_for_tier(tier) / 1000.0
		enemy.tick(span_s * 0.5)
		(
			assert_float(enemy.telegraph_progress())
			. override_failure_message("tier %d should be half filled at half its span" % tier)
			. is_equal_approx(0.5, 0.02)
		)
		enemy.tick(span_s * 0.5)
		(
			assert_float(enemy.telegraph_progress())
			. override_failure_message(
				"tier %d should be full at %dms" % [tier, params.ms_for_tier(tier)]
			)
			. is_equal_approx(1.0, 0.001)
		)


func test_the_tier_is_readable_while_telegraphing() -> void:
	_enemy.begin_telegraph(2, _player)
	assert_int(_enemy.state).is_equal(EnemySquare.State.TELEGRAPH)
	assert_int(_enemy.current_tier).is_equal(2)
	_enemy.tick(0.05)
	(
		assert_int(_enemy.current_tier)
		. override_failure_message("the tier has to stay readable mid-tell")
		. is_equal(2)
	)


func test_remaining_telegraph_time_is_readable_through_the_public_api() -> void:
	_enemy.begin_telegraph(1, _player)
	var span_ms := float(_enemy.telegraph_params.ms_for_tier(1))
	_enemy.tick(0.05)

	(
		assert_float(_enemy.telegraph_remaining_ms())
		. override_failure_message("the public remaining-time read drifted from the telegraph")
		. is_equal_approx(span_ms - 50.0, 0.001)
	)


func test_the_telegraph_resolves_into_a_strike() -> void:
	_enemy.begin_telegraph(0, _player)
	_enemy.tick(_enemy.telegraph_params.ms_for_tier(0) / 1000.0)
	_enemy.tick(STEP)
	var strikes := _strike_events()
	(
		assert_array(strikes)
		. override_failure_message("a finished telegraph should resolve one strike")
		. has_size(1)
	)
	assert_str(strikes[0]["actor"]).is_equal(_enemy.actor_id)
	assert_array(ContractLoader.validate("event", strikes[0])).is_empty()


func test_resolved_attacks_alternate_sweep_and_swing() -> void:
	var shapes: Array = []
	for _round in 4:
		shapes.append(TestSupport.run_one_attack_cycle(_enemy, _player))
	(
		assert_array(shapes)
		. override_failure_message(
			"the enemy should alternate its two shapes, got %s" % str(shapes)
		)
		. is_equal(["sweep", "swing", "sweep", "swing"])
	)


func test_the_tier_returns_to_zero_outside_the_telegraph() -> void:
	_enemy.begin_telegraph(2, _player)
	_enemy.tick(_enemy.telegraph_params.ms_for_tier(2) / 1000.0)
	_enemy.tick(STEP)
	assert_int(_enemy.current_tier).is_equal(0)
	assert_int(_enemy.state).is_not_equal(EnemySquare.State.TELEGRAPH)


## The bar is the read, so it has to be driven by the same number
## `telegraph_progress()` reports rather than a second, drifting copy of it.
func test_the_telegraph_bar_tracks_progress() -> void:
	_enemy.begin_telegraph(0, _player)
	_enemy.tick(_enemy.telegraph_params.ms_for_tier(0) / 1000.0 * 0.5)
	_enemy._update_bars()
	var bar: ProgressBar = _enemy.get_node("TelegraphBar")
	(
		assert_float(bar.value)
		. override_failure_message("the drawn bar drifted from the telegraph it reports")
		. is_equal_approx(_enemy.telegraph_progress(), 0.001)
	)


## `strike.range` is melee balance data, far shorter than the opening distance
## — without a wider aggro radius and an approach, an enemy spawned across the
## arena stands still forever and B1 has no fight in it.
##
## The one case in this suite that cannot use the manual `tick()` drive the
## others do: `CharacterBody2D.move_and_slide()` takes no delta and reads the
## engine's own, and outside a physics frame that is the *process* delta, not
## the 1/60 a caller passes to `_physics_process`. Driving it by hand advances
## the body by whatever the last rendered frame happened to cost, so "three
## seconds" would measure nothing. Awaiting real physics frames is what makes
## the budget below an actual budget — and it exercises the authority-gated
## `_physics_process` path the running game uses rather than a hand-rolled
## substitute for it.
func test_the_enemy_approaches_and_reaches_strike_range_within_three_seconds() -> void:
	# The arena opens with one enemy, and this is the only test in the suite
	# whose bodies actually travel: the shared fixture square is parked in
	# melee range, where it would both screen the player from the approach and
	# shove them off the mark it is measured from. Moved before the first
	# awaited frame, so no physics step ever sees the two overlapping.
	_enemy.global_position = _player.global_position + Vector2(0.0, -FIXTURE_PARK_PX)
	var enemy: EnemySquare = auto_free(TestSupport.make_enemy())
	add_child(enemy)
	enemy.global_position = _player.global_position + TestSupport.ENEMY_START_OFFSET
	var reached := false
	for _frame in APPROACH_BUDGET_FRAMES:
		if enemy.state == EnemySquare.State.TELEGRAPH:
			reached = true
			break
		await get_tree().physics_frame
	(
		assert_bool(reached)
		. override_failure_message(
			(
				"the enemy stalled %fpx away instead of closing"
				% enemy.global_position.distance_to(_player.global_position)
			)
		)
		. is_true()
	)


## Losing the target mid-chase has to hand the body back to `_stop_moving()`
## the same way every other APPROACH exit does, or a square that wandered off
## the aggro radius keeps drifting with stale input.
func test_the_enemy_returns_to_idle_when_the_target_leaves_aggro_range() -> void:
	_enemy.state = EnemySquare.State.APPROACH
	_enemy.attack_target = _player
	_player.global_position = (
		_enemy.global_position + Vector2(_enemy.enemy_params.aggro_range + 50.0, 0.0)
	)
	_enemy.tick(STEP)
	assert_int(_enemy.state).is_equal(EnemySquare.State.IDLE)
	assert_vector(_enemy.movement_component.input_direction).is_equal(Vector2.ZERO)
	assert_float(_enemy.movement_component.speed_scale).is_equal_approx(1.0, 0.001)


func _strike_events() -> Array:
	var strikes: Array = []
	for event in EventSink.events():
		if event["verb"] == "strike":
			strikes.append(event)
	return strikes
