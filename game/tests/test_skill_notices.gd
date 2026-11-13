extends GdUnitTestSuite

# `SkillNotices` (#782 R1): the local player's watcher over its own ledger
# entries. It floats one line per upward step change and one per evolution it
# observes between two scans, and stays silent for anything it has held less
# than `SETTLE_MS`, which is what keeps a reconnect's resent grants and first
# refresh from reading as evolutions and jumps.
#
# The direct cases build the node off the tree and drive `scan(now_ms)` with an
# injected clock, so `_process` never runs and every case is deterministic. The
# texts themselves are `SkillReadout`'s and are pinned in `test_skill_readout.gd`.

const ACTOR := "player:notices"
const TIDE := "skill:test"

var _player: PlayerActor
var _net: NetLoopback = null


func before_test() -> void:
	SkillLedger.clear()
	EventSink.clear()
	HitStop.reset()
	DamageNumbers.clear()
	_player = auto_free(TestSupport.make_player(ACTOR))
	add_child(_player)


func after_test() -> void:
	if _net != null:
		_net.teardown()
		_net = null
	SkillLedger.clear()
	EventSink.clear()
	HitStop.reset()
	DamageNumbers.clear()
	TestSupport.assert_input_flag_clear(self)


func test_the_first_scan_baselines_silently_and_stamps_every_held_id() -> void:
	LedgerSupport.grant_skill(self, ACTOR, TIDE, 80.0)
	LedgerSupport.grant_skill(self, ACTOR, "skill:other", 10.0)
	var notices := _notices()

	notices.scan(0)

	assert_array(LedgerSupport.floating_texts()).is_empty()
	assert_dict(notices._first_seen_ms).is_equal({TIDE: 0, "skill:other": 0})


func test_a_settled_step_floats_one_notice() -> void:
	LedgerSupport.grant_skill(self, ACTOR, TIDE, 0.0)
	var notices := _notices()
	notices.scan(0)

	SkillLedger.apply_proficiencies(ACTOR, [{"id": TIDE, "proficiency": 30.0}])
	notices.scan(SkillNotices.SETTLE_MS)

	assert_array(LedgerSupport.floating_texts()).is_equal(["Tide Step reached 25%"])


func test_an_unsettled_step_is_dropped_and_never_replayed() -> void:
	LedgerSupport.grant_skill(self, ACTOR, TIDE, 0.0)
	var notices := _notices()
	notices.scan(0)

	SkillLedger.apply_proficiencies(ACTOR, [{"id": TIDE, "proficiency": 30.0}])
	notices.scan(1000)
	notices.scan(SkillNotices.SETTLE_MS)

	assert_array(LedgerSupport.floating_texts()).is_empty()


func test_a_child_of_a_settled_parent_floats_the_evolved_notice() -> void:
	LedgerSupport.grant_skill(self, ACTOR, TIDE, 80.0)
	var notices := _notices()
	notices.scan(0)

	_grant_child()
	notices.scan(SkillNotices.SETTLE_MS)

	assert_array(LedgerSupport.floating_texts()).is_equal(["Tide Step evolved into Riptide"])


## A reconnect's resent grants can land a parent and its kept child on separate
## frames, which must not read as an evolution.
func test_a_staggered_restore_floats_nothing() -> void:
	var notices := _notices()
	notices.scan(0)
	LedgerSupport.grant_skill(self, ACTOR, TIDE, 80.0)
	notices.scan(100)
	_grant_child()
	notices.scan(200)

	assert_array(LedgerSupport.floating_texts()).is_empty()

	SkillLedger.clear()
	notices.scan(10000)
	LedgerSupport.grant_skill(self, ACTOR, TIDE, 80.0)
	notices.scan(10005)
	_grant_child()
	notices.scan(10010)

	assert_array(LedgerSupport.floating_texts()).is_empty()


func test_a_step_and_an_evolution_in_one_scan_float_on_separate_rows_step_first() -> void:
	LedgerSupport.grant_skill(self, ACTOR, TIDE, 60.0)
	var notices := _notices()
	notices.scan(0)

	SkillLedger.apply_proficiencies(ACTOR, [{"id": TIDE, "proficiency": 80.0}])
	_grant_child()
	notices.scan(SkillNotices.SETTLE_MS)

	assert_array(LedgerSupport.floating_texts()).is_equal(
		["Tide Step reached 75% and can now evolve", "Tide Step evolved into Riptide"]
	)
	var labels := DamageNumbers.live_labels()
	assert_float(labels[0].position.y - labels[1].position.y).is_equal_approx(
		DamageNumbers.feedback_params.text_row_step_px, 0.01
	)


func test_an_unchanged_ledger_floats_nothing_on_a_second_scan() -> void:
	LedgerSupport.grant_skill(self, ACTOR, TIDE, 30.0)
	var notices := _notices()
	notices.scan(0)

	notices.scan(SkillNotices.SETTLE_MS)
	notices.scan(SkillNotices.SETTLE_MS * 2)

	assert_array(LedgerSupport.floating_texts()).is_empty()


func test_the_seen_array_is_the_ledger_until_the_ledger_changes() -> void:
	LedgerSupport.grant_skill(self, ACTOR, TIDE, 10.0)
	var notices := _notices()
	notices.scan(0)

	assert_bool(is_same(SkillLedger.skills, notices._seen)).is_true()
	SkillLedger.apply_proficiencies(ACTOR, [{"id": TIDE, "proficiency": 40.0}])
	assert_bool(is_same(SkillLedger.skills, notices._seen)).is_false()
	notices.scan(SkillNotices.SETTLE_MS)
	assert_bool(is_same(SkillLedger.skills, notices._seen)).is_true()


## `test_downed_proficiency_recheck.gd` forbids a production subscriber; the
## watcher polls instead.
func test_the_watcher_never_subscribes_to_skill_changed() -> void:
	await get_tree().process_frame
	for connection: Dictionary in SkillLedger.skill_changed.get_connections():
		var callable: Callable = connection["callable"]
		assert_bool(callable.get_object() is SkillNotices).is_false()


func test_a_local_player_carries_the_watcher() -> void:
	assert_object(_player.get_node_or_null("SkillNotices")).is_instanceof(SkillNotices)


func test_the_servers_mirror_of_a_client_owned_player_has_no_watcher() -> void:
	_net = NetLoopback.new(get_tree())
	var client_actor := await _net.spawn_client_owned_player()
	(
		assert_object(client_actor)
		. override_failure_message("NetLoopback failed to spawn a client-owned player")
		. is_not_null()
	)
	if client_actor == null:
		return
	var server_actor := _net.server_arena.actor_for_peer(client_actor.owner_peer_id)

	assert_object(server_actor).is_not_null()
	assert_object(server_actor.get_node_or_null("SkillNotices")).is_null()
	assert_object(client_actor.get_node_or_null("SkillNotices")).is_instanceof(SkillNotices)


## The real clock: the attached watcher baselines on its first frame, so a push
## inside a fresh session's first `SETTLE_MS` floats nothing. This is also why a
## suite that pushes proficiency on a local test player stays quiet.
func test_a_fresh_session_push_is_silenced_by_the_settle_window() -> void:
	LedgerSupport.grant_skill(self, ACTOR, TIDE, 0.0)
	await get_tree().process_frame
	await get_tree().process_frame

	SkillLedger.apply_proficiencies(ACTOR, [{"id": TIDE, "proficiency": 91.0}])
	await get_tree().process_frame
	await get_tree().process_frame

	assert_array(LedgerSupport.floating_texts()).is_empty()
	var notices := _player.get_node_or_null("SkillNotices") as SkillNotices
	assert_object(notices).is_not_null()
	if notices != null:
		assert_bool(is_same(SkillLedger.skills, notices._seen)).is_true()


func _notices() -> SkillNotices:
	var notices: SkillNotices = auto_free(SkillNotices.new())
	notices.owner_actor = _player
	return notices


func _grant_child() -> void:
	var child := TestSupport.make_skill(
		{"id": "skill:child", "name": "Riptide", "lineage": [TIDE], "proficiency": 0.0}
	)
	assert_bool(SkillLedger.apply_grant(ACTOR, child)).is_true()


func test_a_fuse_floats_the_fused_notice_once_both_parents_settle() -> void:
	LedgerSupport.grant_skill(self, ACTOR, LedgerSupport.FUSE_ELDER_ID, 40.0, "Tide Step")
	LedgerSupport.grant_skill(self, ACTOR, LedgerSupport.FUSE_YOUNGER_ID, 40.0, "Answering Cut")
	var notices := _notices()
	notices.scan(0)

	var child := LedgerSupport.fused_child(
		LedgerSupport.FUSE_ELDER_ID, LedgerSupport.FUSE_YOUNGER_ID
	)
	(
		assert_bool(
			SkillLedger.apply_grant(
				ACTOR, child, [LedgerSupport.FUSE_ELDER_ID, LedgerSupport.FUSE_YOUNGER_ID]
			)
		)
		. is_true()
	)
	notices.scan(SkillNotices.SETTLE_MS)

	assert_array(LedgerSupport.floating_texts()).is_equal(
		["Tide Step and Answering Cut fused into Undertow"]
	)
