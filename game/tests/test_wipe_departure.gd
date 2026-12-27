extends GdUnitTestSuite

# A body that leaves inside its own death beat (#1322): the death still settles,
# and when nobody is left standing the run still ends, once, naming everyone who
# died with it (D-DEATH, D-RUN). Every death here is a real let go followed by the
# real beat. The stub link stands in for the oracle, so no test touches a socket
# or a model. What a dedicated host does next is `test_dedicated_next_run.gd`.

const SEED := 1322
const DEEPEST := 3
const KEPT := "skill:kept"
const LOST := "skill:lost"

var _arena: Arena
var _peer: LinkSupport.StubPeer
var _run_id := ""


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_peer = LinkSupport.StubPeer.new()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	LinkSupport.connect_oracle_link(_peer)
	_arena.run_state.start_run(SEED)
	_arena.run_state.on_floor_built(DEEPEST)
	_run_id = _arena.run_state.run_id


func after_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.reset_oracle_link()
	TestSupport.assert_input_flag_clear(self)


# --- a wipe whose bodies leave -----------------------------------------------


func test_a_sole_player_who_leaves_mid_beat_still_ends_the_run() -> void:
	_die(_body(2))

	_arena.despawn_player(2)

	assert_bool(_arena.run_state.is_active()).is_false()
	var ended := _only_run_ended()
	assert_str(str(ended.get("run"))).is_equal(_run_id)
	assert_str(str(ended.get("reason"))).is_equal("death")
	assert_int(int(ended.get("deepest_floor", -1))).is_equal(DEEPEST)
	assert_array(ended.get("actors", [])).is_equal(["player:2"])


func test_the_beat_running_out_and_a_second_despawn_add_no_second_end() -> void:
	_die(_body(2))
	_arena.despawn_player(2)

	await TestSupport.finish_death(self, _arena)
	_arena.despawn_player(2)
	await TestSupport.finish_death(self, _arena)

	assert_array(_only_run_ended().get("actors", [])).is_equal(["player:2"])


func test_a_dead_member_who_leaves_is_named_when_the_rest_of_the_party_falls() -> void:
	_die(_body(2))
	_die(_body(3))

	_arena.despawn_player(2)
	assert_bool(_arena.run_state.is_active()).is_true()
	await TestSupport.finish_death(self, _arena)

	assert_array(_only_run_ended().get("actors", [])).is_equal(["player:2", "player:3"])
	assert_array(_departed()).is_empty()


func test_two_dead_members_who_drop_together_end_one_run_naming_both_once() -> void:
	_die(_body(2))
	_die(_body(3))

	_arena.despawn_player(2)
	_arena.despawn_player(3)

	assert_array(_only_run_ended().get("actors", [])).is_equal(["player:2", "player:3"])


## The frame holds at most `MAX_HELLO_ACTORS`, the bodies still here first, and
## an id that is both here and departed is named once.
func test_the_named_bodies_are_capped_and_never_repeated() -> void:
	for peer_id: int in range(2, 2 + ContractLinkChecks.MAX_HELLO_ACTORS):
		_die(_body(peer_id))
	_die(_body(90))
	_die(_body(91, "player:2"))
	_arena.despawn_player(90)
	_arena.despawn_player(91)

	await TestSupport.finish_death(self, _arena)

	var actors: Array = _only_run_ended().get("actors", [])
	assert_array(actors).has_size(ContractLinkChecks.MAX_HELLO_ACTORS)
	assert_array(actors).not_contains(["player:90"])
	assert_int(actors.count("player:2")).is_equal(1)


## Under the cap the same overlap is the only thing that could repeat an id.
func test_an_id_both_here_and_departed_is_named_once() -> void:
	_die(_body(2))
	_die(_body(91, "player:2"))
	_arena.despawn_player(91)

	await TestSupport.finish_death(self, _arena)

	assert_array(_only_run_ended().get("actors", [])).is_equal(["player:2"])


# --- a party that goes on ----------------------------------------------------


func test_a_dead_member_who_leaves_a_survivor_settles_without_ending_the_run() -> void:
	_body(3)
	_grant_two(2)
	_die(_body(2), [KEPT])

	_arena.despawn_player(2)

	assert_bool(_arena.run_state.is_active()).is_true()
	assert_array(_run_ends()).is_empty()
	assert_array(_skill_ids(2)).is_equal([KEPT])


func test_a_long_departed_member_is_not_named_by_a_later_wipe() -> void:
	var survivor := _body(3)
	_die(_body(2))
	_arena.despawn_player(2)

	_die(survivor)
	await TestSupport.finish_death(self, _arena)

	assert_array(_only_run_ended().get("actors", [])).is_equal(["player:3"])


func test_a_beat_that_ends_in_rebirth_forgets_who_left_during_it() -> void:
	var survivor := _body(4)
	var reborn := _body(3)
	_die(_body(2))
	_die(reborn)
	_arena.despawn_player(2)

	await TestSupport.finish_death(self, _arena)
	assert_bool(reborn.is_dead).is_false()
	_die(reborn)
	_die(survivor)
	await TestSupport.finish_death(self, _arena)

	assert_array(_only_run_ended().get("actors", [])).is_equal(["player:3", "player:4"])


func test_a_new_run_starts_with_nobody_departed(
	online: bool, _test_parameters := [[true], [false]]
) -> void:
	if not online:
		OracleLink.configure("", TestSupport.ORACLE_WORLD, "")
		_arena.run_state.start_run(SEED)
	_body(4)
	_die(_body(3))
	_die(_body(2))
	_arena.despawn_player(2)
	assert_array(_departed()).is_equal(["player:2"])

	_arena.run_state.start_run(SEED + 1)

	assert_array(_departed()).is_empty()


# --- what the leaver keeps ---------------------------------------------------


## Leaving inside the beat settles exactly what waiting it out does (D-DEATH,
## RFC 0011): the named skills stay, the rest and nothing else goes, and a slot
## bought with them leaves the same entry behind.
func test_a_leaver_keeps_exactly_what_staying_would_have_kept(
	bought: bool, _test_parameters := [[false], [true]]
) -> void:
	_body(4)
	var kept := [KEPT, "skill:second"] if bought else [KEPT]
	for peer_id: int in [2, 3]:
		_grant_two(peer_id)
		LedgerSupport.grant_skill(self, "player:%d" % peer_id, "skill:second", 5.0)
		RunSlots.store(
			_arena.run_state.body_slots,
			"player:%d" % peer_id,
			{"held": 1, "unlocked": true, "next_price": 10.0}
		)
		_die(_body(peer_id), kept, bought)

	_arena.despawn_player(2)
	await TestSupport.finish_death(self, _arena)

	assert_array(_skill_ids(2)).is_equal(kept)
	assert_array(_skill_ids(2)).is_equal(_skill_ids(3))
	assert_dict(_arena.run_state.body_slots["player:2"]).is_equal(
		_arena.run_state.body_slots["player:3"]
	)


# --- leaving is not dying ----------------------------------------------------


func test_a_sole_player_who_leaves_alive_or_only_downed_ends_nothing(
	downed: bool, _test_parameters := [[false], [true]]
) -> void:
	var body := _body(2)
	_grant_two(2)
	if downed:
		TestSupport.down_player(self, body, TestSupport.ROOMY_CEILING)

	_arena.despawn_player(2)
	await TestSupport.finish_death(self, _arena)

	assert_bool(_arena.run_state.is_active()).is_true()
	assert_array(_run_ends()).is_empty()
	assert_array(_skill_ids(2)).is_equal([KEPT, LOST])


func test_a_run_that_returned_stays_returned_when_its_dead_member_leaves() -> void:
	_body(3)
	_arena.run_state.bottom_answers["player:3"] = {"state": RunBottom.RETURNED, "floor": 10}
	_die(_body(2))

	_arena.despawn_player(2)
	await TestSupport.finish_death(self, _arena)

	assert_str(str(_only_run_ended().get("reason"))).is_equal("returned")


## The close is buffered, so a socket that was down at the wipe replays the same
## frame, ahead of anything the next run says about itself.
func test_a_wipe_with_the_socket_down_is_replayed_before_the_next_runs_hello() -> void:
	LinkSupport.drop_link(_peer)
	var body := _body(2)
	_die(body)
	await TestSupport.finish_death(self, _arena)
	var held := LinkSupport.first_of_type(
		OracleLink.buffer().pending(), ContractLinkChecks.TYPE_RUN_ENDED
	)

	_peer = LinkSupport.reconnect_link(_peer)
	_arena.run_state.start_run(SEED + 1)
	OracleLink.poll(TestSupport.LINK_TICK)

	var replayed := LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_RUN_ENDED)
	assert_array(replayed).has_size(1)
	assert_str(JSON.stringify(replayed[0], "", true)).is_equal(
		JSON.stringify(JSON.parse_string(JSON.stringify(held)), "", true)
	)
	var new_run := _arena.run_state.run_id
	var greeted := func(frame: Dictionary) -> bool:
		return str((frame["payload"] as Dictionary).get("run", "")) == new_run
	var hello := LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_HELLO).filter(greeted)
	assert_array(hello).has_size(1)
	assert_int(_peer.sent.find(replayed[0])).is_less(_peer.sent.find(hello[0]))


# --- helpers -----------------------------------------------------------------


func _body(peer_id: int, actor_id := "") -> PlayerActor:
	var named := actor_id if not actor_id.is_empty() else "player:%d" % peer_id
	var body := TestSupport.add_player_to_arena(self, _arena, named)
	body.owner_peer_id = peer_id
	return body


## Downed, then let go: a real death, with its beat armed.
func _die(body: PlayerActor, kept: Array = [], bought := false) -> void:
	TestSupport.down_player(self, body, TestSupport.ROOMY_CEILING)
	_arena.game_over._let_go(body, PackedStringArray(kept), bought)
	assert_bool(body.is_dead).is_true()


func _grant_two(peer_id: int) -> void:
	LedgerSupport.grant_skill(self, "player:%d" % peer_id, KEPT, 30.0)
	LedgerSupport.grant_skill(self, "player:%d" % peer_id, LOST, 20.0)


func _skill_ids(peer_id: int) -> Array:
	return SkillLedger.skills_for("player:%d" % peer_id).map(
		func(skill: Dictionary) -> String: return str(skill["id"])
	)


func _departed() -> Array:
	var departed: Variant = _arena.game_over.get("_departed_dead")
	return departed if departed is Array else ["game_over tracks no departed dead"]


func _run_ends() -> Array:
	OracleLink.poll(TestSupport.LINK_TICK)
	return LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_RUN_ENDED)


func _only_run_ended() -> Dictionary:
	var frames := _run_ends()
	assert_array(frames).has_size(1)
	return frames[0]["payload"] if frames.size() == 1 else {}
