extends GdUnitTestSuite

# D-RED end to end: in combat, a verb the pool cannot pay for is rolled for
# rather than refused, and the roll it bought is recorded on the Event.
#
# "Pinned" here means "seeded so the draw is known", never "stubbed": the roll is
# the thing under test, so the tests reach it through the same seeded stream the
# game uses. A deficit of zero makes the chance a literal certainty, and a full
# pool of deficit drops it to 0.2 — low enough that a seed producing a failure is
# found immediately.

const STEP := 1.0 / 60.0
const SEED_SEARCH_LIMIT := 5000

var _arena: Arena
var _player: PlayerActor
var _enemy: EnemySquare


func before_test() -> void:
	EventSink.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_player = auto_free(TestSupport.make_player())
	_arena.actors.add_child(_player, true)
	_player.global_position = Vector2.ZERO
	_enemy = auto_free(TestSupport.add_enemy_to_arena(_arena, "enemy:near", Vector2(40.0, 0.0)))


func after_test() -> void:
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func test_the_harness_puts_the_player_in_combat() -> void:
	assert_bool(_player.verb_controller._in_combat()).is_true()


func test_a_lone_body_is_not_in_combat() -> void:
	_enemy.disposition = 1.0
	(
		assert_bool(_player.verb_controller._in_combat())
		. override_failure_message("a friendly square is nobody's opponent")
		. is_false()
	)


## The central mechanic: the verb resolves, and the cost joins the deficit.
func test_a_successful_roll_resolves_the_verb_and_deepens_the_deficit() -> void:
	_pin_success()
	var cost: float = _player.verb_controller.verb_params.dodge.cost
	var before := _player.mana_component.current
	var event: Dictionary = _player.verb_controller.resolve("dodge", {})
	assert_str(event["outcome"]).is_equal("success")
	(
		assert_float(_player.mana_component.current)
		. override_failure_message("a red success still pays; that is what deepens the deficit")
		. is_equal_approx(before - cost, 0.001)
	)
	assert_bool(_player.is_iframe_active()).is_true()
	assert_array(ContractLoader.validate("event", event)).is_empty()


func test_a_successful_roll_records_a_red_on_the_event() -> void:
	_pin_success()
	var event: Dictionary = _player.verb_controller.resolve("dodge", {})
	var red: Dictionary = event["ctx"]["red"]
	assert_float(red["deficit_pct"]).is_equal_approx(0.0, 0.0001)
	assert_float(red["chance"]).is_equal_approx(1.0, 0.0001)
	assert_bool(red["success"]).is_true()


func test_a_failed_roll_changes_nothing_on_the_body() -> void:
	_pin_failure()
	var before := _player.mana_component.current
	var event: Dictionary = _player.verb_controller.resolve("dodge", {})
	assert_str(event["outcome"]).is_equal("fail")
	(
		assert_float(_player.mana_component.current)
		. override_failure_message("a failed roll spends nothing — there was nothing to spend")
		. is_equal_approx(before, 0.001)
	)
	assert_bool(_player.is_iframe_active()).is_false()
	var red: Dictionary = event["ctx"]["red"]
	assert_float(red["deficit_pct"]).is_equal_approx(100.0, 0.0001)
	assert_float(red["chance"]).is_equal_approx(0.2, 0.0001)
	assert_bool(red["success"]).is_false()
	assert_array(ContractLoader.validate("event", event)).is_empty()


func test_a_failed_roll_credits_exhaustion() -> void:
	_pin_failure()
	var gain := _player.exhaustion_component.exhaustion_params.gain_per_failure
	_player.verb_controller.resolve("dodge", {})
	assert_float(_player.exhaustion_component.current).is_equal_approx(gain, 0.0001)


## Mana is spent only in combat (D-MANA), so out of one there is nothing for a
## roll to answer for. The same action's run-clock time restores its mana.
func test_out_of_combat_an_empty_pool_is_never_rolled_for() -> void:
	_enemy.disposition = 1.0
	_player.mana_component.current = -_player.mana_component.mana_params.max_mana
	var before := _player.mana_component.current
	var interval := TimelineClock.interval(_player)
	var event: Dictionary = _player.verb_controller.resolve("dodge", {})
	assert_str(event["outcome"]).is_equal("success")
	assert_bool(event["ctx"].has("red")).is_false()
	assert_float(_player.mana_component.current).is_equal_approx(
		(
			before
			+ _player.mana_component.mana_params.out_of_combat_regen_per_second * interval / 1000.0
		),
		0.001
	)


## "The same seed reproduces the same outcomes" — the acceptance criterion, read
## on the authority side. The replication half is `test_networking_authority.gd`'s.
func test_the_same_seed_reproduces_the_same_outcome() -> void:
	var first := _replay_one_attempt(20260915)
	var second := _replay_one_attempt(20260915)
	assert_str(first["outcome"]).is_equal(second["outcome"])
	assert_float(first["ctx"]["red"]["chance"]).is_equal_approx(
		second["ctx"]["red"]["chance"], 0.0001
	)
	assert_bool(first["ctx"]["red"]["success"]).is_equal(second["ctx"]["red"]["success"])


## A held stance rolls once, when it is requested — never per frame.
func test_a_held_stance_at_an_empty_pool_rolls_once_and_can_start_in_the_red() -> void:
	_player.mana_component.current = 0.0
	var event: Dictionary = _player.verb_controller.resolve("sprint", {})
	assert_str(event["outcome"]).is_equal("success")
	assert_bool(event["ctx"]["red"]["success"]).is_true()
	assert_int(_player.movement_component.mode).is_equal(MovementComponent.Mode.SPRINT)
	assert_array(ContractLoader.validate("event", event)).is_empty()


func test_a_refused_held_stance_never_begins_draining() -> void:
	_pin_failure()
	var before := _player.mana_component.current
	var event: Dictionary = _player.verb_controller.resolve("sprint", {})
	assert_str(event["outcome"]).is_equal("fail")
	assert_bool(event["ctx"]["red"]["success"]).is_false()
	assert_int(_player.movement_component.mode).is_not_equal(MovementComponent.Mode.SPRINT)
	assert_float(_player.mana_component.current).is_equal_approx(before, 0.001)
	assert_array(ContractLoader.validate("event", event)).is_empty()


func test_block_reaches_the_roll_like_every_other_verb() -> void:
	_player.mana_component.current = 0.0
	var event: Dictionary = _player.verb_controller.resolve("block", {})
	(
		assert_bool(event["ctx"].has("red"))
		. override_failure_message("block is no longer exempt; it rolls like the rest")
		. is_true()
	)
	assert_str(event["outcome"]).is_equal("success")
	assert_bool(_player.blocking).is_true()
	assert_array(ContractLoader.validate("event", event)).is_empty()


## Once held, the drain never re-rolls: it just runs, at the verb's own rate.
func test_a_held_stance_drains_per_second_without_rolling_again() -> void:
	var rate: float = _player.verb_controller.verb_params.sprint.cost
	_player.verb_controller.resolve("sprint", {})
	EventSink.clear()
	var before := _player.mana_component.current
	for _frame in 30:
		_player.verb_controller._physics_process(STEP)
	assert_float(before - _player.mana_component.current).is_equal_approx(rate * 30 * STEP, 0.001)
	(
		assert_array(EventSink.events())
		. override_failure_message("a drain frame is not a verb and must emit nothing")
		. is_empty()
	)


func test_the_drain_stops_entirely_out_of_combat() -> void:
	_player.verb_controller.resolve("sprint", {})
	_enemy.disposition = 1.0
	var before := _player.mana_component.current
	for _frame in 30:
		_player.verb_controller._physics_process(STEP)
	(
		assert_float(_player.mana_component.current)
		. override_failure_message("a stance held outside a fight costs nothing (D-MANA)")
		. is_equal_approx(before, 0.001)
	)


func test_a_held_sprint_force_releases_at_one_full_pool_in_the_red() -> void:
	_player.verb_controller.resolve("sprint", {})
	assert_int(_player.movement_component.mode).is_equal(MovementComponent.Mode.SPRINT)
	_player.mana_component.current = -_player.mana_component.mana_params.max_mana + 0.01
	_player.verb_controller._physics_process(STEP)
	(
		assert_int(_player.movement_component.mode)
		. override_failure_message("the drain floor is what stops a sprint running forever")
		. is_equal(MovementComponent.Mode.WALK)
	)


func test_a_held_block_force_releases_at_the_same_floor() -> void:
	_player.verb_controller.resolve("block", {})
	assert_bool(_player.blocking).is_true()
	_player.mana_component.current = -_player.mana_component.mana_params.max_mana + 0.01
	_player.verb_controller._physics_process(STEP)
	assert_bool(_player.blocking).is_false()
	assert_bool(_player.block_press_is_fresh).is_false()


## The pool cannot pay, but the deficit is still zero — the curve makes that a
## certainty, so no seed search is needed.
func _pin_success() -> void:
	_arena.run_state.run_seed = 1
	_player.mana_component.current = 5.0


## A grown pool has to be priced as a grown pool everywhere the red reads it,
## without `verb_controller.gd` changing at all: both the drain floor and the
## deficit percentage already read `mana_params.max_mana` directly, so growing
## that one field in place is what moves them together.
func test_a_grown_pool_moves_the_drain_floor_and_lowers_the_deficit_pct() -> void:
	var mana := _player.mana_component
	mana.current = -mana.mana_params.max_mana
	(
		assert_bool(_player.verb_controller._at_drain_floor())
		. override_failure_message("one full pool below zero is the floor before any growth")
		. is_true()
	)
	var deficit_before := RedRoll.deficit_pct(mana.current, mana.mana_params.max_mana)

	_player.apply_vitals({"hp_max_bonus": 0.0, "will_max_bonus": 0.0, "mana_max_bonus": 50.0})

	(
		assert_bool(_player.verb_controller._at_drain_floor())
		. override_failure_message("a deeper floor means the same deficit no longer reaches it")
		. is_false()
	)
	(
		assert_float(RedRoll.deficit_pct(mana.current, mana.mana_params.max_mana))
		. override_failure_message("the same deficit is a smaller share of a larger pool")
		. is_less(deficit_before)
	)


## A full pool of deficit drops the chance to its 0.2 floor; the seed is searched
## through the same generator the resolver will ask, so the draw is known rather
## than hoped for.
func _pin_failure() -> void:
	_player.mana_component.current = -_player.mana_component.mana_params.max_mana
	var key := "%s|red|%d" % [_player.actor_id, _player.verb_controller._sequence]
	var chance := RedRoll.chance(100.0)
	for candidate in range(1, SEED_SEARCH_LIMIT):
		_arena.run_state.run_seed = candidate
		if _arena.run_state.rng_for(key).randf() >= chance:
			return
	fail("no seed in range produced a failed red roll")


func _replay_one_attempt(seed_value: int) -> Dictionary:
	_player.mana_component.current = -50.0
	_player.exhaustion_component.reset()
	_player.cooldowns.clear()
	_player.verb_controller._sequence = 0
	_arena.run_state.run_seed = seed_value
	return _player.verb_controller.resolve("dodge", {})
