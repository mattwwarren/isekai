extends GdUnitTestSuite

## The pure route test (`test_full_run_bot.gd`) proves the *plan* ends at
## `stairs_room` on a bossless floor. This proves the *live* Arena run does
## too: real physics frames, real combat, a real `Stairs` overlap trigger —
## the same path `scripts/gameplay-test.sh` exercises, but as a named gdUnit4
## case (#181 deferred SHOULD_FIX).
##
## `FullRunBot._finish()` calls `get_tree().quit()` (full_run_bot.gd:663) unless
## `quit_on_finish` is false, which would otherwise kill this whole suite's
## process, not just this test. `before_test()` sets `quit_on_finish = false`
## as the primary guard; the loop below stops awaiting physics ticks the
## instant the floor advances, and `floors_to_clear` is set above 1 as a
## second, independent guard, so `_finish()` is never expected to fire at all
## in the descent test below.
##
## The outer budget is denominated in physics ticks (`Engine.get_physics_frames`
## via the `physics_frame`+`process_frame` await pair), not `process_frame`
## alone (#307). `process_frame` is a variable-rate idle signal that keeps
## iterating under CPU contention even while the fixed-step physics tick —
## the only thing that actually advances `Arena.evaluate_floor_clear()`
## (arena.gd:103-105) — falls behind, which spent the whole budget on iteration
## count with no proportional simulated progress and produced a false failure
## under load. The pair is the same idiom `test_death_and_decay.gd`'s
## `_settle_physics()` and `test_level_up_offers.gd`'s
## `_advance_one_physics_frame()` already use.

const _MAX_PHYSICS_TICKS := 6000

var _fixture_path := "%s/fixtures/floor/valid/04_no_boss.json" % ContractLoader.contract_dir()

var _arena: Arena
var _player: PlayerActor
var _bot: FullRunBot
var _floor_clears := 0


func before_test() -> void:
	EventSink.clear()
	_floor_clears = 0
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena.run_state.start_run(1)
	_arena.floor_loader.configure("", "world-1", "", 1)
	_arena.floor_clear.connect(func() -> void: _floor_clears += 1)

	var doc := TestSupport.make_floor_doc(_fixture_path)
	(
		assert_bool(doc.is_empty())
		. override_failure_message("cannot read %s" % _fixture_path)
		. is_false()
	)
	(
		assert_bool(doc.has("boss"))
		. override_failure_message("fixture must be bossless for this test to mean anything")
		. is_false()
	)
	_arena.build_floor(doc)

	_player = auto_free(TestSupport.make_player("player:bossless-descent"))
	_arena.actors.add_child(_player, true)
	_player.global_position = _arena.floor_state.entry_room_center()

	_bot = auto_free(FullRunBot.new())
	_bot.actor = _player
	_bot.seed_value = 1
	_bot.floors_to_clear = 2  # see class doc: defense-in-depth against _finish()
	_bot.quit_on_finish = false  # ditto — a failure must fail this test, not the process
	add_child(_bot)


func after_test() -> void:
	for action in FullRunBot.MOVE_ACTIONS:
		Input.action_release(action)
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func test_the_full_run_bot_clears_a_bossless_floor_and_descends_at_the_stairs_room() -> void:
	var doc := _arena.floor_state.floor_doc
	var stairs_room := String(doc["stairs_room"])
	var stairs_center: Vector2 = _arena.floor_state.room_centers[stairs_room]
	var stairs_node := _arena.find_child("Stairs", true, false) as Stairs
	assert_object(stairs_node).is_not_null()
	# The direct falsifier for "gated by boss.room instead of stairs_room": this
	# fixture carries no `boss` key at all, so a stairs placement keyed off it
	# would not land here.
	assert_vector(stairs_node.global_position).is_equal_approx(stairs_center, Vector2.ONE)

	var start_floor := _arena.floor_index
	var reached_stairs := false
	var boss_spawned := false
	var descended := false

	for _tick in _MAX_PHYSICS_TICKS:
		await get_tree().physics_frame
		await get_tree().process_frame
		if not boss_spawned:
			for child in _arena.actors.get_children():
				if (
					child is Actor
					and String((child as Actor).actor_id) == FloorSpawner.BOSS_ACTOR_ID
				):
					boss_spawned = true
					break
		if not reached_stairs and _arena.floor_index == start_floor:
			if _player.global_position.distance_to(stairs_center) <= FullRunBot.TRIGGER_EPSILON_PX:
				reached_stairs = true
		if _arena.floor_index != start_floor:
			descended = true
			break
		if _bot._finished:
			break

	(
		assert_bool(boss_spawned)
		. override_failure_message("a boss body spawned on a bossless floor")
		. is_false()
	)
	(
		assert_bool(reached_stairs)
		. override_failure_message(
			"the bot never stood at stairs_room (%s) before descending" % stairs_room
		)
		. is_true()
	)
	_assert_descended(descended, start_floor)
	(
		assert_int(_floor_clears)
		. override_failure_message(
			"the floor did not clear through the ordinary hostile-clear path"
		)
		. is_equal(1)
	)
	assert_int(_arena.floor_index).is_equal(start_floor + 1)


## Pins the #201 impl-block resolution: FullRunBot._process() ticks on the
## variable _process tick while Arena.evaluate_floor_clear() (arena.gd:139)
## only runs on the fixed physics tick, so a frame can legitimately see
## "nothing left standing, floor not yet flagged clear" without that being a
## real failure. Calls the private _play_current_floor() directly (house
## precedent: test_first_loan.gd and test_mana_component.gd call private
## _process()/_physics_process() the same way) so the race reproduces
## deterministically — no physics tick ever runs here, so is_floor_cleared()
## can never flip true on its own, and the grace window is the only thing
## standing between "nothing standing" and a declared failure.
func test_the_bot_waits_out_the_grace_window_before_declaring_a_floor_not_clear() -> void:
	for enemy in _arena.actors.get_children():
		if enemy is EnemySquare:
			enemy.free()
	_bot._arena = _arena

	for _grace_frame in FullRunBot.FLOOR_CLEAR_GRACE_FRAMES:
		_bot._play_current_floor()
		(
			assert_bool(_bot._finished)
			. override_failure_message(
				"the bot declared floor-not-clear before the grace window elapsed"
			)
			. is_false()
		)
	(
		assert_bool(_arena.is_floor_cleared())
		. override_failure_message(
			"the arena flagged the floor clear on its own — the grace window was never exercised"
		)
		. is_false()
	)

	_bot._play_current_floor()
	(
		assert_bool(_bot._finished)
		. override_failure_message(
			"the bot never declared floor-not-clear once the grace window elapsed"
		)
		. is_true()
	)


## Pins the #307 budget mechanism cheaply, without a full simulated run: a
## `physics_frame`+`process_frame` await pair (the loop's own idiom, see class
## doc) must advance `Engine.get_physics_frames()` by at least one tick per
## pass. `>=` rather than `==` on purpose — verified empirically false under
## contention, where a single `physics_frame` await in one pass can observe a
## catch-up burst of up to `max_physics_steps_per_frame` (8) physics steps
## landing in that one pass, which would fail an exact-equality assertion for
## a reason that has nothing to do with the mechanism being pinned here.
func test_the_physics_frame_and_process_frame_pair_advances_the_physics_tick_counter() -> void:
	const _TICKS_TO_AWAIT := 8
	var start_tick := Engine.get_physics_frames()

	for _tick in _TICKS_TO_AWAIT:
		await get_tree().physics_frame
		await get_tree().process_frame

	var advanced := Engine.get_physics_frames() - start_tick
	(
		assert_int(advanced)
		. override_failure_message(
			(
				"expected at least %d physics ticks across %d await pairs, got %d"
				% [_TICKS_TO_AWAIT, _TICKS_TO_AWAIT, advanced]
			)
		)
		. is_greater_equal(_TICKS_TO_AWAIT)
	)


## Coverage for the early-exit path the main descent test's loop takes when
## `_bot._finished` flips true before the floor advances (#307): the failure
## message must name the bot's own reason rather than just restating the tick
## budget, so a real bot-internal failure (which this forces with "no-player")
## reads as a bot failure and not as budget exhaustion. Distinct from
## `test_the_bot_waits_out_the_grace_window_before_declaring_a_floor_not_clear`
## above, which pins the grace window itself and never drives this test file's
## outer loop or its failure-message text at all.
func test_the_descent_assertion_names_the_bots_reason_when_it_finishes_early() -> void:
	_bot.actor = null
	_bot._process(0.0)
	(
		assert_bool(_bot._finished)
		. override_failure_message("expected setting actor to null to finish the bot early")
		. is_true()
	)
	var reason := String(_bot.last_result.get("reason", ""))
	(
		assert_str(reason)
		. override_failure_message("expected the no-player early-exit reason")
		. is_equal("no-player")
	)

	(
		assert_failure(func() -> void: _assert_descended(false, _arena.floor_index))
		. is_failed()
		. contains_message(reason)
	)


func _assert_descended(descended: bool, start_floor: int) -> void:
	(
		assert_bool(descended)
		. override_failure_message(_descended_failure_message(start_floor))
		. is_true()
	)


func _descended_failure_message(start_floor: int) -> String:
	if _bot._finished:
		return (
			"the bot finished early (%s) instead of descending past floor %d"
			% [String(_bot.last_result.get("reason", "unknown")), start_floor]
		)
	return (
		"the bot never descended past floor %d in %d physics ticks"
		% [start_floor, _MAX_PHYSICS_TICKS]
	)
