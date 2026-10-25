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
## under load. The pair is centralized in
## `TestSupport.advance_one_physics_frame()`.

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
		await TestSupport.advance_one_physics_frame(self)
		if not boss_spawned:
			for child in _arena.actors.get_children():
				if (
					child is Actor
					and String((child as Actor).actor_id) == FloorSpawner.BOSS_ACTOR_ID
				):
					boss_spawned = true
					break
		if not reached_stairs and _arena.floor_index == start_floor:
			if _player.global_position.distance_to(stairs_center) <= FullRunBot.ROOM_EPSILON_PX:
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


## Pins the #201 impl-block resolution: the bot can legitimately see "nothing
## left standing, floor not yet flagged clear" on the tick its own attack lands
## the last kill, because `Arena.evaluate_floor_clear()` flags the clear on the
## next `Arena._physics_process`. The grace window absorbs that, and it counts
## bot calls, each of which is now a physics tick (#829). Calls the private
## _play_current_floor() directly (house precedent: test_first_loan.gd and
## test_mana_component.gd call private _process()/_physics_process() the same
## way) so the race reproduces deterministically -- no physics tick ever runs
## here, so is_floor_cleared() can never flip true on its own, and the grace
## window is the only thing standing between "nothing standing" and a declared
## failure.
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


## Pins #370's room-advance fix: the room-advance branch's old bare `if` (no
## `else`) did nothing when the bot was still short of `_at_room(target_room)`
## after its route had already latched "arrived" (`_walk_route()`'s one-shot
## check, `full_run_bot.gd:414-416`). Forces that exact latched state directly
## (house precedent, same idiom as the grace-window test above) rather than
## relying on a real physics-driven walk, since no physics tick runs here.
func test_the_bot_re_drives_toward_the_room_center_when_it_has_drifted_off_it_after_combat(
) -> void:
	for enemy in _arena.actors.get_children():
		if enemy is EnemySquare:
			enemy.free()
	_bot._arena = _arena
	_bot._target_rooms = ["room:1"]
	_bot._target_index = 0
	_bot._route = ["room:1"]
	_bot._route_index = 1
	var room_center: Vector2 = _arena.floor_state.room_centers["room:1"]
	_player.global_position = room_center + Vector2(FullRunBot.ROOM_EPSILON_PX + 40.0, 0.0)
	var drifted_gap := _player.global_position.distance_to(room_center)

	_bot._play_current_floor()
	(
		assert_float(_player.global_position.distance_to(room_center))
		. override_failure_message(
			"the bot did not re-drive toward room:1 after finding itself drifted off it"
		)
		. is_less(drifted_gap)
	)

	for _step in FullRunBot.ROOM_ARRIVAL_STALL_FRAMES:
		if _bot._target_index > 0 or _bot._finished:
			break
		_bot._play_current_floor()
	(
		assert_bool(_bot._finished)
		. override_failure_message(
			(
				"the bot finished (%s) instead of reaching room:1"
				% String(_bot.last_result.get("reason", ""))
			)
		)
		. is_false()
	)
	(
		assert_int(_bot._target_index)
		. override_failure_message("the re-driven bot never arrived at room:1 and advanced")
		. is_equal(1)
	)


## Pins #370's stall bound itself: pinning `room_centers` so the distance can
## never close proves the bounded failure fires within `ROOM_ARRIVAL_STALL_FRAMES`
## calls, not the outer 6000-physics-tick/100s run budget.
func test_the_bot_declares_stuck_navigating_after_the_stall_bound_without_ever_reaching_the_room(
) -> void:
	for enemy in _arena.actors.get_children():
		if enemy is EnemySquare:
			enemy.free()
	_bot._arena = _arena
	_bot._target_rooms = ["room:1"]
	_bot._target_index = 0
	_bot._route = ["room:1"]
	_bot._route_index = 1
	_arena.floor_state.room_centers["room:1"] = Vector2(-100000.0, -100000.0)
	_player.global_position = Vector2.ZERO

	for _stall_frame in FullRunBot.ROOM_ARRIVAL_STALL_FRAMES:
		_bot._play_current_floor()
		(
			assert_bool(_bot._finished)
			. override_failure_message(
				"the bot declared stuck-navigating before its stall bound elapsed"
			)
			. is_false()
		)

	_bot._play_current_floor()
	(
		assert_bool(_bot._finished)
		. override_failure_message(
			"the bot never declared stuck-navigating once its stall bound elapsed"
		)
		. is_true()
	)
	(
		assert_str(String(_bot.last_result.get("reason", "")))
		. override_failure_message("expected the stuck-navigating reason naming room:1")
		. is_equal("%s:room:1" % FullRunBot.STUCK_NAVIGATING)
	)


## The `_walk_route()` variant of the stall-bound test above (#345): with
## `_route_index < _route.size()` the stall runs through `_walk_route()`'s own
## per-waypoint arrival check, which had no bound at all and froze a real run
## for 1680 frames under `--fixed-fps` before recovering by chance.
func test_the_bot_declares_stuck_navigating_when_a_route_waypoint_is_never_reached() -> void:
	for enemy in _arena.actors.get_children():
		if enemy is EnemySquare:
			enemy.free()
	_bot._arena = _arena
	_bot._target_rooms = ["room:1"]
	_bot._target_index = 0
	_bot._route = ["room:1"]
	_bot._route_index = 0
	_arena.floor_state.room_centers["room:1"] = Vector2(-100000.0, -100000.0)
	_player.global_position = Vector2.ZERO

	for _stall_frame in FullRunBot.ROOM_ARRIVAL_STALL_FRAMES:
		_bot._play_current_floor()
		(
			assert_bool(_bot._finished)
			. override_failure_message(
				"the bot declared stuck-navigating before its stall bound elapsed"
			)
			. is_false()
		)
	(
		assert_int(_bot._route_index)
		. override_failure_message("the stall never ran through _walk_route()'s waypoint check")
		. is_equal(0)
	)

	_bot._play_current_floor()
	(
		assert_bool(_bot._finished)
		. override_failure_message(
			"_walk_route() never declared stuck-navigating once its stall bound elapsed"
		)
		. is_true()
	)
	(
		assert_str(String(_bot.last_result.get("reason", "")))
		. override_failure_message("expected the stuck-navigating reason naming room:1")
		. is_equal("%s:room:1" % FullRunBot.STUCK_NAVIGATING)
	)


## Pins #370's second contributing mechanism at the room-advance site: a
## movement key held from the bot's last `_drive_to()` call must not stay
## pressed through a fight and after it, since a still-held key is one of the
## two independently real ways the bot can end up short of a room center once
## combat ends.
func test_fight_releases_movement_input_before_requesting_a_battle_action() -> void:
	_bot._arena = _arena
	var enemy: EnemySquare = auto_free(
		TestSupport.add_enemy_to_arena(_arena, "enemy:fight-release-test", _player.global_position)
	)
	Input.action_press("move_right")

	_bot._fight(enemy)

	for action in FullRunBot.MOVE_ACTIONS:
		(
			assert_bool(Input.is_action_pressed(action))
			. override_failure_message(
				"expected _fight() to release %s before requesting a battle action" % action
			)
			. is_false()
		)


## Pins #370's hostile-relocation fix: a remaining hostile in a different room
## replaces the existing pending target instead of growing the room list, and
## the next call re-verifies arrival through the shared helper. The
## deduplication uses the pending target/index because the replacement path
## clears `_route`.
func test_the_bot_re_drives_toward_a_remaining_hostiles_room_past_the_room_list() -> void:
	for enemy in _arena.actors.get_children():
		if enemy is EnemySquare:
			enemy.free()
	_bot._arena = _arena
	var room_center: Vector2 = _arena.floor_state.room_centers["room:3"]
	auto_free(TestSupport.add_enemy_to_arena(_arena, "enemy:relocation-test", room_center))
	_bot._target_rooms = ["room:1", "room:2"]
	_bot._target_index = 1
	_bot._route = ["room:2"]
	_bot._route_index = 1
	_bot._room_arrival_target = "room:2"
	_bot._room_arrival_stall = 17
	_player.global_position = room_center + Vector2(FullRunBot.ROOM_EPSILON_PX + 40.0, 0.0)
	var drifted_gap := _player.global_position.distance_to(room_center)

	_bot._play_past_the_room_list()
	(
		assert_int(_bot._target_rooms.size())
		. override_failure_message(
			"the bot grew the room list instead of replacing its pending target"
		)
		. is_equal(2)
	)
	assert_str(String(_bot._target_rooms[_bot._target_index])).is_equal("room:3")
	assert_str(_bot._room_arrival_target).is_equal("room:3")
	assert_int(_bot._room_arrival_stall).is_equal(0)
	assert_int(_bot._route.size()).is_equal(0)
	assert_int(_bot._route_index).is_equal(0)
	_bot._play_past_the_room_list()
	(
		assert_int(_bot._target_rooms.size())
		. override_failure_message(
			"the bot appended a duplicate target room instead of re-verifying the existing one"
		)
		. is_equal(2)
	)
	(
		assert_float(_player.global_position.distance_to(room_center))
		. override_failure_message(
			"the bot did not re-drive toward the remaining hostile's room after the first call"
		)
		. is_less(drifted_gap)
	)

	for _step in FullRunBot.ROOM_ARRIVAL_STALL_FRAMES:
		if _bot._at_room("room:3") or _bot._finished:
			break
		_bot._play_past_the_room_list()
		(
			assert_int(_bot._target_rooms.size())
			. override_failure_message("target_rooms grew past one new entry for the same room")
			. is_equal(2)
		)
	(
		assert_bool(_bot._finished)
		. override_failure_message(
			(
				"the bot finished (%s) instead of reaching room:3"
				% String(_bot.last_result.get("reason", ""))
			)
		)
		. is_false()
	)
	(
		assert_bool(_bot._at_room("room:3"))
		. override_failure_message("the re-driven bot never reached the remaining hostile's room")
		. is_true()
	)


## The hostile-relocation sibling of the room-advance stall-bound test: pins
## `room_centers` so the distance can never close, proving the bounded failure
## fires within `ROOM_ARRIVAL_STALL_FRAMES` calls here too.
func test_the_bot_declares_stuck_relocating_when_a_room_is_unreachable() -> void:
	for enemy in _arena.actors.get_children():
		if enemy is EnemySquare:
			enemy.free()
	_bot._arena = _arena
	var room_center: Vector2 = _arena.floor_state.room_centers["room:3"]
	auto_free(TestSupport.add_enemy_to_arena(_arena, "enemy:relocation-stall-test", room_center))
	_bot._target_rooms = ["room:1", "room:3"]
	_bot._target_index = 1
	_arena.floor_state.room_centers["room:3"] = Vector2(-100000.0, -100000.0)
	_player.global_position = Vector2.ZERO

	for _stall_frame in FullRunBot.ROOM_ARRIVAL_STALL_FRAMES:
		_bot._play_past_the_room_list()
		(
			assert_bool(_bot._finished)
			. override_failure_message(
				"the bot declared stuck-relocating before its stall bound elapsed"
			)
			. is_false()
		)

	_bot._play_past_the_room_list()
	(
		assert_bool(_bot._finished)
		. override_failure_message(
			"the bot never declared stuck-relocating once its stall bound elapsed"
		)
		. is_true()
	)
	(
		assert_str(String(_bot.last_result.get("reason", "")))
		. override_failure_message("expected the stuck-relocating reason naming room:3")
		. is_equal("%s:room:3" % FullRunBot.STUCK_RELOCATING)
	)


## The closest structural proof available without reflection that the
## room-advance and hostile-relocation stalls share one helper rather than two
## independently-tuned copies: both must take exactly `ROOM_ARRIVAL_STALL_FRAMES
## + 1` calls to fail loud, and both reasons must follow the same
## `"stuck-<verb>:<room_id>"` shape.
func test_the_room_advance_and_hostile_relocation_stalls_share_the_same_bound() -> void:
	for enemy in _arena.actors.get_children():
		if enemy is EnemySquare:
			enemy.free()

	_bot._arena = _arena
	_bot._target_rooms = ["room:1"]
	_bot._target_index = 0
	_bot._route = ["room:1"]
	_bot._route_index = 1
	_arena.floor_state.room_centers["room:1"] = Vector2(-100000.0, -100000.0)
	_player.global_position = Vector2.ZERO

	var navigate_calls := 0
	for call_index in FullRunBot.ROOM_ARRIVAL_STALL_FRAMES + 5:
		navigate_calls = call_index + 1
		_bot._play_current_floor()
		if _bot._finished:
			break
	(
		assert_bool(_bot._finished)
		. override_failure_message("room-advance stall never failed loud within the shared bound")
		. is_true()
	)
	(
		assert_int(navigate_calls)
		. override_failure_message("room-advance stall did not take exactly the shared bound")
		. is_equal(FullRunBot.ROOM_ARRIVAL_STALL_FRAMES + 1)
	)
	var navigate_reason := String(_bot.last_result.get("reason", ""))
	assert_str(navigate_reason).is_equal("%s:room:1" % FullRunBot.STUCK_NAVIGATING)

	var relocation_bot: FullRunBot = auto_free(FullRunBot.new())
	relocation_bot.actor = _player
	relocation_bot.quit_on_finish = false
	add_child(relocation_bot)
	relocation_bot._arena = _arena
	var room_center: Vector2 = _arena.floor_state.room_centers["room:3"]
	auto_free(TestSupport.add_enemy_to_arena(_arena, "enemy:shared-bound-test", room_center))
	relocation_bot._target_rooms = ["room:1", "room:3"]
	relocation_bot._target_index = 1
	_arena.floor_state.room_centers["room:3"] = Vector2(100000.0, 100000.0)
	_player.global_position = Vector2.ZERO

	var relocate_calls := 0
	for call_index in FullRunBot.ROOM_ARRIVAL_STALL_FRAMES + 5:
		relocate_calls = call_index + 1
		relocation_bot._play_past_the_room_list()
		if relocation_bot._finished:
			break
	(
		assert_bool(relocation_bot._finished)
		. override_failure_message(
			"hostile-relocation stall never failed loud within the shared bound"
		)
		. is_true()
	)
	(
		assert_int(relocate_calls)
		. override_failure_message("hostile-relocation stall did not take the shared bound")
		. is_equal(FullRunBot.ROOM_ARRIVAL_STALL_FRAMES + 1)
	)
	var relocate_reason := String(relocation_bot.last_result.get("reason", ""))
	assert_str(relocate_reason).is_equal("%s:room:3" % FullRunBot.STUCK_RELOCATING)

	(
		assert_bool(navigate_reason.begins_with("stuck-") and relocate_reason.begins_with("stuck-"))
		. override_failure_message("both stall reasons must share the stuck-<verb>:<room_id> shape")
		. is_true()
	)


## Pins the #307 budget mechanism cheaply, without a full simulated run:
## `TestSupport.advance_one_physics_frame()` must advance
## `Engine.get_physics_frames()` by at least one tick per pass. `>=` rather
## than `==` on purpose — verified empirically false under contention, where a
## single await pair in one pass can observe a catch-up burst of up to
## `max_physics_steps_per_frame` (8) physics steps landing in that one pass,
## which would fail an exact-equality assertion for a reason that has nothing
## to do with the mechanism being pinned here.
func test_the_physics_frame_and_process_frame_pair_advances_the_physics_tick_counter() -> void:
	const _TICKS_TO_AWAIT := 8
	var start_tick := Engine.get_physics_frames()

	for _tick in _TICKS_TO_AWAIT:
		await TestSupport.advance_one_physics_frame(self)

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


## Pins the root cause of #829: the bot used to tick on the variable-rate,
## uncapped `_process`, so several bot frames could run between two physics
## ticks and see "nothing standing, arena not yet clear" in a different order
## from the replay. It must tick on the physics callback only, so its decisions
## (and `FULL_RUN_CLEAR`) land on the same tick the arena clears the floor.
func test_the_bot_ticks_on_the_physics_callback_only() -> void:
	(
		assert_bool(_bot.is_physics_processing())
		. override_failure_message("the bot is not ticking on _physics_process")
		. is_true()
	)
	(
		assert_bool(_bot.is_processing())
		. override_failure_message("the bot still ticks on the variable-rate _process")
		. is_false()
	)


## The arena must evaluate the floor clear before the bot looks, on every tick,
## whatever order the two were added to the tree (D-AUTH: the authority makes
## the call and the bot only observes it). Tree order alone would silently lose
## that if a suite added the bot first, so the bot carries a later physics
## priority. The enemies are dead before the tick, so the bot must see the flag
## on that same tick and spend no grace; `_floor_clear_grace == 0` is valid only
## for this pre-freed scenario. The await pair can span more than one physics
## tick, which would let a bot that ran first catch up on the next one, so the
## order itself is read at the moment the arena flags the clear: the bot must
## not have ticked since the test started.
func test_the_bot_runs_after_the_arena_whatever_the_tree_order() -> void:
	(
		assert_int(_bot.process_physics_priority)
		. override_failure_message("the bot does not run after the arena in a physics tick")
		. is_greater(_arena.process_physics_priority)
	)

	var bot_frames_at_clear: Array[int] = []
	_arena.floor_clear.connect(func() -> void: bot_frames_at_clear.append(_bot._frame))
	var bot_frame_before := _bot._frame
	move_child(_bot, 0)
	for enemy in _arena.actors.get_children():
		if enemy is EnemySquare:
			enemy.free()
	await TestSupport.advance_one_physics_frame(self)

	(
		assert_array(bot_frames_at_clear)
		. override_failure_message("the arena should flag the clear exactly once")
		. has_size(1)
	)
	(
		assert_int(bot_frames_at_clear[0])
		. override_failure_message("the bot ticked before the arena flagged the clear")
		. is_equal(bot_frame_before)
	)

	(
		assert_bool(_arena.is_floor_cleared())
		. override_failure_message("the arena did not flag the floor clear on the tick")
		. is_true()
	)
	(
		assert_int(_bot._floors_cleared)
		. override_failure_message("the bot ran before the arena flagged the clear")
		. is_equal(1)
	)
	(
		assert_int(_bot._floor_clear_grace)
		. override_failure_message("the bot spent grace on a clear the arena had already flagged")
		. is_equal(0)
	)


## Regression pin for the unit change (#829): the bot's frame counter, which
## `--bot-frames` bounds, counts physics ticks. Equality holds because both
## counters are read over the same window after a completed process pass and
## `_frame` increments once per physics callback unconditionally. Not a
## discriminator against the old `_process` tick (the await pair keeps process
## frames and physics ticks mostly 1:1); the callback pin above carries that.
func test_the_bots_frame_counter_counts_physics_ticks() -> void:
	const _TICKS_TO_AWAIT := 8
	await TestSupport.advance_one_physics_frame(self)
	var start_tick := Engine.get_physics_frames()
	var start_frame := _bot._frame

	for _tick in _TICKS_TO_AWAIT:
		await TestSupport.advance_one_physics_frame(self)

	(
		assert_int(_bot._frame - start_frame)
		. override_failure_message("the bot's frame counter drifted from the physics tick count")
		. is_equal(Engine.get_physics_frames() - start_tick)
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
	_bot._physics_process(0.0)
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
