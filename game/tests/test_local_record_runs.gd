extends GdUnitTestSuite

## The offline mirror remembers, end to end (RFC 0010 D-MEMORY, B3):
## a run that ends in death writes the
## record through `GameOverFlow`, and the next launch's floors carry it. A launch
## here is a fresh arena whose loader holds `LocalRecord.open(path)`, the way
## `GameBootstrap` arms it; a launch's floor documents are read off
## `FloorLoader.floor_loaded`, after the overlay. Every file lives under gdUnit4's
## `user://tmp`.
##
## Setup order is load-bearing: `_arena.run_state.start_run(seed)` comes first,
## because it zeroes `deepest_floor` and `end_run` closes only an active run;
## only then are `deepest_floor` and `floor_index` set.

const _SEED := 20261007
const _WORLD := "world-1"
const _VESS := "persona:world-1:4:1"
const _DEPTH_3 := "The last descender got as far as floor 3"
const _VESS_UNSAID := "Vess died on floor 2, and nobody has said who"
## The bot case, after `test_full_run_bot_ascend.gd`, whose class doc explains
## the physics-tick budget and the dead rosters.
const _MAX_PHYSICS_TICKS := 6000
const _START_FLOOR := 1
## The stall that stages a physics catch-up burst (after `test_dodge_trail.gd`): the
## engine pays a stalled frame back as up to `max_physics_steps_per_frame` (8) ticks
## at once, so one loop iteration can see the bot cross a whole floor.
const _BURST_STALL_MS := 120

var _arena: Arena
var _player: PlayerActor
var _dir := ""
var _path := ""
var _bot_nodes: Array[Node] = []


func before_test() -> void:
	SkillLedger.clear()
	EventSink.clear()
	_dir = create_temp_dir("local_record_runs")
	_path = _dir.path_join("record.json")
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena.run_state.start_run(_SEED)
	_arena.floor_loader.configure("", _WORLD, "", _SEED)
	_player = auto_free(TestSupport.make_player("player:remembered"))
	_arena.actors.add_child(_player, true)


func after_test() -> void:
	for action in FullRunBot.MOVE_ACTIONS:
		Input.action_release(action)
	for node in _bot_nodes:
		if is_instance_valid(node):
			node.free()
	_bot_nodes = []
	SkillLedger.clear()
	EventSink.clear()
	clean_temp_dir()
	TestSupport.assert_input_flag_clear(self)


func test_a_death_run_writes_the_record_and_the_next_launch_remembers_it() -> void:
	_arena.floor_loader.local_record = LocalRecord.open(_path)
	await _die_after_killing_vess()

	var written := LocalRecord.open(_path)
	assert_int(written.rotation).is_equal(1)
	assert_int(written.previous["deepest"]).is_equal(3)
	var killed: Dictionary = written.previous["floors"]["2"]["killed"]
	assert_dict(killed[_VESS]).is_equal({"name": "Vess", "killers": ["player"]})

	var docs := await _launch_docs(LocalRecord.open(_path), [0, 2])

	assert_int(docs[0]["rotation"]).is_equal(1)
	assert_array(_texts(docs[0]["rumors"])).is_equal([_DEPTH_3])
	assert_int(docs[2]["rotation"]).is_equal(1)
	assert_array(_texts(docs[2]["rumors"]).slice(2)).is_equal([_VESS_UNSAID, _DEPTH_3])


func test_a_fresh_launch_builds_the_floors_it_built_before_any_record() -> void:
	_arena.floor_loader.local_record = LocalRecord.open(_path)
	await _die_after_killing_vess()
	assert_bool(FileAccess.file_exists(_path)).is_true()
	var baseline := await _launch_docs(null, [0, 1, 2])

	var fresh := await _launch_docs(LocalRecord.open(_path, true), [0, 1, 2])

	for floor in [0, 1, 2]:
		(
			assert_str(JSON.stringify(fresh[floor]))
			. override_failure_message("floor %d" % floor)
			. is_equal(JSON.stringify(baseline[floor]))
		)
		assert_bool((fresh[floor] as Dictionary).has("rotation")).is_false()


func test_a_returned_run_writes_nothing_and_turns_nothing() -> void:
	_arena.floor_loader.local_record = LocalRecord.open(_path)
	_kill_vess()

	_arena.game_over.end_game(_player, GameOverFlow.GAME_OVER_RETURNED)

	assert_bool(_player.is_game_over).is_true()
	assert_bool(_arena.run_state.is_active()).is_false()
	assert_bool(FileAccess.file_exists(_path)).is_false()


func test_a_body_that_came_back_up_makes_the_run_returned() -> void:
	_arena.floor_loader.local_record = LocalRecord.open(_path)
	_arena.run_state.bottom_answers[_player.actor_id] = {"state": RunBottom.RETURNED, "floor": 3}

	_arena.game_over.end_game(_player)

	assert_bool(_arena.run_state.is_active()).is_false()
	assert_bool(FileAccess.file_exists(_path)).is_false()


func test_a_returned_runs_death_never_reaches_a_later_death_run() -> void:
	_arena.floor_loader.local_record = LocalRecord.open(_path)
	_kill_vess()
	_arena.game_over.end_game(_player, GameOverFlow.GAME_OVER_RETURNED)
	assert_bool(FileAccess.file_exists(_path)).is_false()

	_arena.run_state.start_run(_SEED)
	_arena.run_state.deepest_floor = 2
	_arena.game_over.end_game(_player)

	var written := LocalRecord.open(_path)
	assert_int(written.rotation).is_equal(1)
	assert_int(written.previous["deepest"]).is_equal(2)
	assert_dict(written.previous["floors"]).is_empty()


func test_a_null_record_writes_nothing() -> void:
	assert_object(_arena.floor_loader.local_record).is_null()
	await _die_after_killing_vess()

	assert_bool(_player.is_game_over).is_true()
	assert_array(DirAccess.get_files_at(_dir)).is_empty()


func test_an_unarmed_record_writes_nothing() -> void:
	_arena.floor_loader.local_record = LocalRecord.new("")
	await _die_after_killing_vess()

	assert_bool(_player.is_game_over).is_true()
	assert_array(DirAccess.get_files_at(_dir)).is_empty()


func test_a_write_failure_still_ends_the_game() -> void:
	var unwritable := _dir.path_join("missing/record.json")
	_arena.floor_loader.local_record = LocalRecord.open(unwritable)
	await _die_after_killing_vess()

	assert_bool(_player.is_game_over).is_true()
	assert_bool(_arena.run_state.is_active()).is_false()
	assert_bool(FileAccess.file_exists(unwritable)).is_false()


func test_a_death_never_replaces_a_foreign_file_at_the_record_path() -> void:
	await _assert_a_death_leaves_the_file_whole("Dear diary, today I descended.")


func test_a_death_never_replaces_a_json_file_that_only_says_version_one() -> void:
	await _assert_a_death_leaves_the_file_whole('{"version": 1, "name": "not a record"}')


func test_the_saved_depth_never_passes_the_offline_cap() -> void:
	_arena.floor_loader.local_record = LocalRecord.open(_path)
	_arena.run_state.deepest_floor = 15
	_arena._floor_loaded = true
	_player.hp_max = 1.0
	_player.take_damage(1.0e6, "enemy:downer")
	await TestSupport.finish_death(self, _arena)

	assert_int(LocalRecord.open(_path).previous["deepest"]).is_less_equal(10)
	assert_int(LocalRecord.open(_path).previous["deepest"]).is_equal(LocalRecord.DEEPEST_MAX)


func test_a_kept_skill_is_remembered_by_name() -> void:
	_arena.floor_loader.local_record = LocalRecord.open(_path)
	var skill := TestSupport.make_skill({"id": "skill:answering-step", "name": "Answering Step"})
	assert_bool(SkillLedger.apply_grant(_player.actor_id, skill)).is_true()
	_player._pending_death_kept_skill_ids = PackedStringArray(["skill:answering-step"])
	_arena.game_over._report_persona_death(_player)
	_arena.game_over.end_game(_player)

	assert_array(LocalRecord.open(_path).previous["rites"]).is_equal(["Answering Step"])


## RFC 0013 B2 (#799): an anonymous hostile's death is now reported, but it has
## no persona to remember, so the record files no `killed` entry for it.
func test_an_anonymous_hostile_kill_files_nothing_in_the_record() -> void:
	_arena.floor_loader.local_record = LocalRecord.open(_path)
	# After `start_run`, which zeroes `deepest_floor` (see the class doc).
	_arena.run_state.deepest_floor = 3
	_arena.floor_index = 2
	var hostile: EnemySquare = auto_free(
		TestSupport.add_enemy_to_arena(
			_arena, "enemy:room:2:0:0", Vector2(Arena.TILE_PX * 4.0, 0.0)
		)
	)
	hostile.take_damage(1.0e6, "player:x")
	assert_float(hostile.hp).is_less_equal(0.0)
	_arena._floor_loaded = true
	_player.hp_max = 1.0
	_player.take_damage(1.0e6, "enemy:downer")
	await TestSupport.finish_death(self, _arena)
	assert_bool(_player.is_game_over).is_true()

	var written := LocalRecord.open(_path)
	assert_int(written.rotation).is_equal(1)
	var floors: Dictionary = written.previous.get("floors", {})
	for key: String in floors:
		(
			assert_bool((floors[key] as Dictionary).has("killed"))
			. override_failure_message("floor %s filed a kill for an anonymous body" % key)
			. is_false()
		)


func test_the_full_run_bot_passes_both_launches() -> void:
	await _assert_the_bot_passes_both_launches(false)


func test_the_full_run_bot_passes_both_launches_under_catch_up_bursts() -> void:
	await _assert_the_bot_passes_both_launches(true)


func _assert_the_bot_passes_both_launches(stall: bool) -> void:
	var forgetful := await _bot_run(null, stall)
	var seeded := (
		LocalRecord
		. from_dict(
			{
				"rotation": 1,
				"record":
				{
					"deepest": 3,
					"floors": {"2": {"killed": {_VESS: {"name": "Vess", "killers": ["player"]}}}},
					"rites": [],
				},
			}
		)
	)
	var remembered := await _bot_run(seeded, stall)

	var expected := [_START_FLOOR, _START_FLOOR - 1, _START_FLOOR]
	assert_array(forgetful["floors_seen"]).is_equal(expected)
	assert_array(remembered["floors_seen"]).is_equal(forgetful["floors_seen"])
	assert_bool(forgetful["finished"]).is_false()
	assert_bool(remembered["finished"]).is_false()
	assert_array(forgetful["rotations"]).is_equal([0, 0, 0])
	assert_array(remembered["rotations"]).is_equal([1, 1, 1])


## Launch 1's run: Vess, a persona on floor 2, falls to a player, then the last
## body dies with nothing to keep, so the run ends `death`.
func _die_after_killing_vess() -> void:
	_kill_vess()
	_arena._floor_loaded = true
	_player.hp_max = 1.0
	_player.take_damage(1.0e6, "enemy:downer")
	await TestSupport.finish_death(self, _arena)
	assert_bool(_player.is_game_over).is_true()


func _kill_vess() -> void:
	# After `start_run`, which zeroes `deepest_floor` (see the class doc).
	_arena.run_state.deepest_floor = 3
	# The floor a death is filed under is the arena's, as the death payload's is.
	_arena.floor_index = 2
	var vess: NPCSquare = auto_free(
		TestSupport.add_npc_to_arena(
			_arena,
			"npc:%s" % _VESS,
			Vector2(Arena.TILE_PX * 4.0, 0.0),
			TestSupport.make_persona(_VESS, "Vess")
		)
	)
	vess.take_damage(1.0e6, "player:x")
	assert_float(vess.hp).is_less_equal(0.0)


## `text` stands at the record path when the run dies: the game still ends, the
## file is byte-identical, and no `.tmp` was left beside it.
func _assert_a_death_leaves_the_file_whole(text: String) -> void:
	var file := FileAccess.open(_path, FileAccess.WRITE)
	assert_object(file).is_not_null()
	file.store_string(text)
	file.close()
	_arena.floor_loader.local_record = LocalRecord.open(_path)
	await _die_after_killing_vess()
	assert_bool(_arena.run_state.is_active()).is_false()
	assert_str(FileAccess.get_file_as_string(_path)).is_equal(text)
	assert_array(DirAccess.get_files_at(_dir)).is_equal(PackedStringArray(["record.json"]))


## A later launch: a fresh arena and loader holding `record`, and each of
## `floors` loaded in turn. The documents are captured off `floor_loaded`.
func _launch_docs(record: LocalRecord, floors: Array) -> Dictionary:
	var arena: Arena = auto_free(TestSupport.make_arena())
	add_child(arena)
	arena.run_state.start_run(_SEED)
	arena.floor_loader.configure("", _WORLD, "", _SEED)
	arena.floor_loader.local_record = record
	var docs := {}
	var capture := func(doc: Dictionary) -> void: docs[int(doc["floor"])] = doc
	arena.floor_loader.floor_loaded.connect(capture)
	for floor: int in floors:
		arena.floor_loader.load_floor(floor)
	arena.floor_loader.floor_loaded.disconnect(capture)
	assert_array(docs.keys()).is_equal(floors)
	# Each load tears the last floor down with `queue_free`; let that land.
	await get_tree().process_frame
	return docs


## The ascend-and-descend run `test_full_run_bot_ascend.gd` drives, on a launch
## whose loader holds `record`. Reports the floors loaded (off `floor_loaded`),
## whether the bot gave up, and the rotation of every document it loaded.
func _bot_run(record: LocalRecord, stall := false) -> Dictionary:
	var arena := TestSupport.make_arena()
	_bot_nodes.append(arena)
	add_child(arena)
	arena.run_state.start_run(1)
	arena.floor_loader.configure("", _WORLD, "", 1)
	arena.floor_loader.local_record = record
	var rotations: Array = []
	arena.floor_loader.floor_loaded.connect(
		func(doc: Dictionary) -> void: rotations.append(int(doc.get("rotation", 0)))
	)
	# Off the loader's signal rather than sampled off `floor_index` once per
	# iteration, so a catch-up burst cannot hide a floor the bot entered and left.
	var floors_seen := FloorFixtures.record_floor_loads(arena)
	FloorFixtures.record_roster_dead(arena, 0)
	FloorFixtures.record_roster_dead(arena, _START_FLOOR)
	arena.floor_loader.load_floor(_START_FLOOR)

	var player := TestSupport.make_player("player:ascending")
	arena.actors.add_child(player, true)
	player.global_position = arena.floor_state.entry_room_center()
	var bot := FullRunBot.new()
	_bot_nodes.append(bot)
	bot.actor = player
	bot.seed_value = 1
	bot.ascend_on_floor = _START_FLOOR
	bot.floors_to_clear = 5
	bot.quit_on_finish = false
	add_child(bot)
	assert_object(FloorFixtures.find_stairs_up(arena)).is_not_null()

	for _tick in _MAX_PHYSICS_TICKS:
		if stall:
			OS.delay_msec(_BURST_STALL_MS)
		await get_tree().physics_frame
		await get_tree().process_frame
		if floors_seen.size() >= 3 or bot._finished:
			break
	var result := {"floors_seen": floors_seen, "finished": bot._finished, "rotations": rotations}

	for action in FullRunBot.MOVE_ACTIONS:
		Input.action_release(action)
	bot.free()
	arena.free()
	await get_tree().process_frame
	return result


func _texts(pool: Array) -> Array:
	var out: Array = []
	for rumor: Dictionary in pool:
		out.append(rumor["text"])
	return out
