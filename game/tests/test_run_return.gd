extends GdUnitTestSuite

## The return (D-RETURN, RFC 0008 B3): a body that answered "go back" at the
## false bottom walks up every refilled floor, and once it stands in floor
## zero's entry room — the hub — its run ends alive. That is one `returned`
## frame to the oracle naming the body and the deepest floor it was asked on,
## and nothing else: no killer, and no ledger prune, so what it held it keeps.
## The party's run ends once every body has returned or is at game over.
##
## Offline, "go back" is the only answer at floor ten (RFC 0010 B4), so every
## case that has a body go on first calls `_go_online()`, which points the
## loader at an address nothing answers; the rest stay offline. Every floor is
## the generator's or a bundled document, and no test reaches a model (D-LLM).
## Settlement is a per-physics-tick position check (D-SIM): each case drives
## `RunBottom._physics_process` itself rather than waiting on any clock.

const ACTOR := "player:returning"
const OTHER := "player:staying"
const WORLD := "world-1"
const SEED := 20261004
const LOCAL_SEED := 1
const TICK := 1.0 / 60.0
const _JOINER_PEER := 2
## A local port nothing listens on (`test_floor_loader.gd`'s trick).
const UNREACHABLE_ORACLE := "http://127.0.0.1:1"

var _arena: Arena
var _player: PlayerActor
var _returned: Array = []


func before_test() -> void:
	SkillLedger.clear()
	EventSink.clear()
	GameBootstrap.suppress_intro = false
	_returned = []
	EventSink.returned_submitted.connect(_record_returned)
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena.run_state.start_run(SEED)
	_arena.floor_loader.configure("", WORLD, "", LOCAL_SEED)
	FloorFixtures.record_roster_dead(_arena, 0)
	FloorFixtures.record_roster_dead(_arena, RunBottom.BOTTOM_FLOOR)
	_arena.floor_loader.load_floor(RunBottom.BOTTOM_FLOOR)
	assert_int(_arena.floor_index).is_equal(RunBottom.BOTTOM_FLOOR)
	_player = _add_player(ACTOR, 1)


func after_test() -> void:
	EventSink.returned_submitted.disconnect(_record_returned)
	await get_tree().process_frame
	await get_tree().process_frame
	SkillLedger.clear()
	EventSink.clear()
	GameBootstrap.suppress_intro = false
	TestSupport.assert_input_flag_clear(self)


func test_a_body_that_went_back_sends_one_returned_frame_from_the_hub() -> void:
	_answer(_player, RunBottom.GO_BACK)
	_go_to_the_hub()

	_tick()

	assert_int(_returned.size()).is_equal(1)
	var frame: Dictionary = _returned[0]
	assert_str(String(frame["actor"])).is_equal(_player.actor_id)
	assert_int(int(frame["deepest_floor"])).is_equal(RunBottom.BOTTOM_FLOOR)
	assert_array(ContractLoader.validate(ContractLinkChecks.TYPE_RETURNED, frame)).is_empty()
	var envelope := {"type": ContractLinkChecks.TYPE_RETURNED, "seq": 1, "payload": frame}
	assert_array(ContractLoader.validate("link_message", envelope)).is_empty()
	assert_str(_arena.run_bottom.state_for(_player)).is_equal(RunBottom.RETURNED)


## The offline "go back" takes D-RETURN's path exactly as the online one does:
## one `returned` frame, and the run ends through the game-over screen's own
## line. No new end reason.
func test_an_offline_go_back_climbs_and_ends_the_run_returned() -> void:
	_answer(_player, RunBottom.GO_BACK)
	var entry: Dictionary = _arena.run_state.bottom_answers[ACTOR]
	assert_bool(bool(entry.get(RunBottom.OFFLINE_KEY, false))).is_true()
	_go_to_the_hub()

	_tick()

	assert_int(_returned.size()).is_equal(1)
	var frame: Dictionary = _returned[0]
	assert_array(ContractLoader.validate(ContractLinkChecks.TYPE_RETURNED, frame)).is_empty()
	assert_bool(_arena.run_state.is_active()).is_false()
	assert_str(_player.game_over_reason).is_equal(GameOverFlow.GAME_OVER_RETURNED)


## RFC 0010 D-2's climb home, offline: floors nine to zero all load under the
## cap, one at a time, through the ungated stairs-up path (`ascend`). Offline
## `load_floor` is synchronous, so nothing is walked or stubbed.
func test_the_offline_climb_loads_every_floor_from_nine_to_zero() -> void:
	assert_bool(_arena.floor_loader.is_offline()).is_true()
	for expected: int in range(RunBottom.BOTTOM_FLOOR - 1, -1, -1):
		assert_bool(_arena.floor_transitions.ascend(_player)).is_true()
		assert_int(_arena.floor_index).is_equal(expected)
		(
			assert_str(_arena.last_floor_error())
			. override_failure_message("floor %d: %s" % [expected, _arena.last_floor_error()])
			. is_empty()
		)
		assert_bool(_arena.is_floor_loaded()).is_true()
	assert_int(_arena.floor_index).is_equal(FloorTransitions.HUB_FLOOR)


## The hub is floor zero's entry room only (D-HUB): floor zero's other rooms, and
## every other floor, are the walk and not the arrival.
func test_nothing_is_sent_until_the_body_stands_in_floor_zeros_entry_room() -> void:
	_answer(_player, RunBottom.GO_BACK)

	_tick()
	assert_array(_returned).is_empty()

	FloorFixtures.record_roster_dead(_arena, 5)
	_arena.floor_loader.load_floor(5)
	_tick()
	assert_array(_returned).is_empty()

	_go_to_the_hub()
	var stairs_room := String(_arena.floor_state.floor_doc["stairs_room"])
	_player.global_position = _arena.floor_state.room_centers[stairs_room]
	assert_bool(_arena.floor_transitions.is_in_the_hub(_player)).is_false()
	_tick()
	assert_array(_returned).is_empty()

	_player.global_position = _arena.floor_state.entry_room_center()
	_tick()
	assert_int(_returned.size()).is_equal(1)


## Settlement is latched by RETURNED: only a body still at BACK is polled, so a
## second tick with the body still in the hub sends nothing.
func test_a_second_tick_after_settlement_sends_nothing() -> void:
	var other := _add_player(OTHER, _JOINER_PEER)
	_go_online()
	_answer(_player, RunBottom.GO_BACK)
	_answer(other, RunBottom.GO_ON)
	_go_to_the_hub()

	_tick()
	_tick()

	assert_int(_returned.size()).is_equal(1)
	assert_bool(_arena.run_state.is_active()).is_true()


## A disconnect reaches the arena as `despawn_player` (`GameBootstrap`'s
## peer-disconnected handler), so the two are one path: a body that left before
## it reached the hub never arrives there, and no frame names it.
func test_a_body_despawned_or_disconnected_while_going_back_sends_no_returned() -> void:
	var leaver := _add_player(OTHER, _JOINER_PEER)
	_go_online()
	_answer(_player, RunBottom.GO_ON)
	_answer(leaver, RunBottom.GO_BACK)

	_arena.despawn_player(_JOINER_PEER)
	_go_to_the_hub()
	_tick()

	assert_array(_returned).is_empty()
	assert_bool(_arena.run_state.is_active()).is_true()


## R1: the run ends through the game-over screen's own path, with its own line.
func test_the_run_ends_once_every_body_has_returned() -> void:
	_answer(_player, RunBottom.GO_BACK)
	_go_to_the_hub()

	_tick()

	assert_bool(_arena.run_state.is_active()).is_false()
	assert_bool(_player.is_game_over).is_true()
	assert_str(_player.game_over_reason).is_equal(GameOverFlow.GAME_OVER_RETURNED)


## Co-op: one body that went on keeps the party's run going after the other
## returned, wherever the floor is.
func test_one_body_returned_and_one_gone_on_keeps_the_run_active() -> void:
	var other := _add_player(OTHER, _JOINER_PEER)
	_go_online()
	_answer(_player, RunBottom.GO_BACK)
	_answer(other, RunBottom.GO_ON)
	_go_to_the_hub()
	_tick()
	assert_str(_arena.run_bottom.state_for(_player)).is_equal(RunBottom.RETURNED)

	FloorFixtures.record_roster_dead(_arena, RunBottom.BOTTOM_FLOOR + 1)
	_arena.build_floor(LocalFloorGenerator.build(WORLD, RunBottom.BOTTOM_FLOOR + 1, LOCAL_SEED))
	assert_int(_arena.floor_index).is_equal(RunBottom.BOTTOM_FLOOR + 1)

	assert_bool(_arena.run_bottom.check_run_end()).is_false()
	assert_bool(_arena.run_state.is_active()).is_true()
	assert_bool(_player.is_game_over).is_false()
	assert_bool(other.is_game_over).is_false()


## A body dead in its beat is neither living nor returned: it blocks the return's
## own check, and its settlement ends the run once nobody else is living
## (D-DEATH) — a returned body is not living.
func test_a_dead_in_beat_body_blocks_the_end_then_its_settlement_ends_the_run() -> void:
	var other := _add_player(OTHER, _JOINER_PEER)
	_go_online()
	_answer(_player, RunBottom.GO_BACK)
	_answer(other, RunBottom.GO_ON)
	_go_to_the_hub()
	other.hp_max = 1.0
	other.take_damage(1.0e6, "enemy:downer")
	assert_bool(other.is_dead).is_true()

	_tick()

	assert_str(_arena.run_bottom.state_for(_player)).is_equal(RunBottom.RETURNED)
	assert_bool(_arena.run_bottom.check_run_end()).is_false()
	assert_bool(_arena.run_state.is_active()).is_true()

	await TestSupport.finish_death(self, _arena)

	assert_bool(_arena.run_state.is_active()).is_false()
	assert_bool(_player.is_game_over).is_true()
	assert_bool(other.is_game_over).is_true()


## A return is a death without the ledger prune: the body keeps every skill it
## held into its next run, while the run itself starts over clean.
func test_a_returned_body_keeps_its_skills_and_the_next_run_starts_clean() -> void:
	_grant("skill:tide")
	_grant("skill:ember")
	_answer(_player, RunBottom.GO_BACK)
	_go_to_the_hub()
	_tick()
	assert_bool(_arena.run_state.is_active()).is_false()

	_arena.run_state.end_run()
	_arena.run_state.start_run(SEED + 1)

	assert_array(SkillLedger.skills_for(_player.actor_id)).has_size(2)
	var run := _arena.run_state
	assert_int(run.level).is_equal(RunState.START_LEVEL)
	assert_int(run.experience).is_equal(0)
	assert_int(run.embers).is_equal(1)
	assert_int(run.upgrade_points).is_equal(1)
	assert_dict(run.upgrade_levels).is_empty()
	assert_dict(run.bottom_answers).is_empty()


## The oracle re-arms a body's taunt when its run ends (D-TAUNT), and a return
## ends one: the gate goes beside the `returned` send.
func test_a_returned_body_has_its_taunt_gate_cleared() -> void:
	var other := _add_player(OTHER, _JOINER_PEER)
	_arena.run_state._mark_taunt_shown(ACTOR)
	_arena.run_state._mark_taunt_shown(OTHER)
	_go_online()
	_answer(_player, RunBottom.GO_BACK)
	_answer(other, RunBottom.GO_ON)
	_go_to_the_hub()

	_tick()

	assert_bool(_arena.run_state._has_shown_taunt(ACTOR)).is_false()
	assert_bool(_arena.run_state._has_shown_taunt(OTHER)).is_true()


## The last body that had not returned leaving ends the run for the ones that did.
func test_despawning_the_last_unreturned_body_ends_the_run() -> void:
	var other := _add_player(OTHER, _JOINER_PEER)
	_go_online()
	_answer(_player, RunBottom.GO_BACK)
	_answer(other, RunBottom.GO_ON)
	_go_to_the_hub()
	_tick()
	assert_bool(_arena.run_state.is_active()).is_true()

	_arena.despawn_player(_JOINER_PEER)

	assert_bool(_arena.run_state.is_active()).is_false()
	assert_bool(_player.is_game_over).is_true()
	assert_str(_player.game_over_reason).is_equal(GameOverFlow.GAME_OVER_RETURNED)


func _add_player(actor_id: String, peer_id: int) -> PlayerActor:
	var player: PlayerActor = auto_free(TestSupport.make_player(actor_id))
	player.owner_peer_id = peer_id
	_arena.actors.add_child(player, true)
	player.global_position = _arena.floor_state.entry_room_center()
	return player


## Asked on floor ten, then answered: the ask alone, without the clear's XP and
## the level-up that pays out beside it.
func _answer(player: PlayerActor, choice: String) -> void:
	_arena.run_bottom.on_floor_clear(RunBottom.BOTTOM_FLOOR, _arena.floor_state.floor_doc)
	assert_bool(_arena.run_bottom.answer(player, choice)).is_true()


## Puts the loader online at `UNREACHABLE_ORACLE`, keeping the suite's world and
## seed so `FloorFixtures.record_roster_dead` still reaches the generator. Call it
## before the first `_answer`: the first clear asks every body present, and the
## ask records the flag then. While online, every `Arena.build_floor` (the hub,
## floor eleven) fires `FloorLoader.notify_entered`'s real POST at the
## unreachable address, which fails later with a harmless `push_warning`.
func _go_online() -> void:
	_arena.floor_loader.configure(UNREACHABLE_ORACLE, WORLD, "", LOCAL_SEED)


## The walk up, collapsed: floor zero built, every body placed at its entry room.
## Built directly rather than loaded, so it also works with the loader online.
func _go_to_the_hub() -> void:
	_arena.build_floor(TestSupport.make_floor_doc(FloorLoader.LOCAL_FLOOR_PATH % 0))
	assert_int(_arena.floor_index).is_equal(FloorTransitions.HUB_FLOOR)
	assert_bool(_arena.floor_transitions.is_in_the_hub(_player)).is_true()


func _tick() -> void:
	_arena.run_bottom._physics_process(TICK)


func _grant(skill_id: String) -> void:
	var skill := TestSupport.make_skill({"id": skill_id, "proficiency": 25.0})
	assert_bool(SkillLedger.apply_grant(_player.actor_id, skill)).is_true()


func _record_returned(payload: Dictionary) -> void:
	_returned.append(payload)
