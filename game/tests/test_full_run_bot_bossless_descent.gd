extends GdUnitTestSuite

## The pure route test (`test_full_run_bot.gd`) proves the *plan* ends at
## `stairs_room` on a bossless floor. This proves the *live* Arena run does
## too: real physics frames, real combat, a real `Stairs` overlap trigger —
## the same path `scripts/gameplay-test.sh` exercises, but as a named gdUnit4
## case (#181 deferred SHOULD_FIX).
##
## `FullRunBot._finish()` calls `get_tree().quit()` (full_run_bot.gd:663),
## which would kill this whole suite's process, not just this test. The loop
## below stops awaiting frames the instant the floor advances, and
## `floors_to_clear` is set above 1 as a second, independent guard: even a bot
## that got one more `_process()` call in the same frame the floor changed
## would still have a floor left to play rather than reaching `_finish()`.

const _MAX_FRAMES := 6000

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

	for _frame in _MAX_FRAMES:
		await get_tree().process_frame
		if not boss_spawned:
			for child in _arena.actors.get_children():
				if child is Actor and String((child as Actor).actor_id) == Arena.BOSS_ACTOR_ID:
					boss_spawned = true
					break
		if not reached_stairs and _arena.floor_index == start_floor:
			if _player.global_position.distance_to(stairs_center) <= FullRunBot.TRIGGER_EPSILON_PX:
				reached_stairs = true
		if _arena.floor_index != start_floor:
			descended = true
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
	(
		assert_bool(descended)
		. override_failure_message(
			"the bot never descended past floor %d in %d frames" % [start_floor, _MAX_FRAMES]
		)
		. is_true()
	)
	(
		assert_int(_floor_clears)
		. override_failure_message(
			"the floor did not clear through the ordinary hostile-clear path"
		)
		. is_equal(1)
	)
	assert_int(_arena.floor_index).is_equal(start_floor + 1)
