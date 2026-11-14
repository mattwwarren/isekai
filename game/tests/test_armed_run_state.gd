extends GdUnitTestSuite

## `RunState`'s armed hands (RFC 0016 B1, proposal D-ARMED and D-ARMCAP, not yet
## in ARCHITECTURE.md): the authority arms a new grant while the body's hand is
## under the cap, a death prunes what it dropped, a new run clears every hand, and
## the hands ride the run snapshot (D-JOIN). A bare arena cannot run
## `FloorSpawner.spawn_player`, so the hand is formed here with `_seed_armed_for`;
## the real spawn path is `test_armed_hand_join.gd`'s.

const ACTOR := "player:run"
const LEANING := "leaning:swift"
const RITE := "skill:loan:borrowed-step"
const SEED := 20261113
## The meta `RunState.apply_to_player` writes, so its run is observable.
const SYNC_META := "run_upgrade_levels"

var _arena: Arena
var _player: PlayerActor


func before_test() -> void:
	SkillLedger.clear()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_player = TestSupport.add_player_to_arena(self, _arena, ACTOR)


func after_test() -> void:
	await get_tree().process_frame
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func _hand() -> Array:
	return ArmedHand.ids_for(_arena.run_state.armed_hands, ACTOR)


func _grant(skill_id: String) -> void:
	LedgerSupport.grant_skill(self, ACTOR, skill_id, 0.0)


func test_a_grant_under_the_cap_arms_and_one_at_the_cap_is_held_unarmed() -> void:
	assert_bool(_arena.run_state._seed_armed_for(_player)).is_true()
	for skill_id: String in ["skill:a", "skill:b", "skill:c"]:
		_grant(skill_id)

	assert_array(_hand()).is_equal(["skill:a", "skill:b"])

	_arena.run_state.level = 6
	_grant("skill:d")

	assert_array(_hand()).is_equal(["skill:a", "skill:b", "skill:d"])
	assert_bool(ArmedHand.is_armed(_arena.run_state.armed_hands, ACTOR, "skill:c")).is_false()


func test_a_grant_to_a_body_with_no_hand_changes_nothing() -> void:
	var before := _arena.run_state.armed_hands.duplicate(true)

	LedgerSupport.grant_skill(self, FloorSpawner.BOSS_ACTOR_ID, "skill:boss", 0.0)
	_grant("skill:unseeded")

	assert_dict(_arena.run_state.armed_hands).is_equal(before)


func test_a_fuse_drops_the_parents_and_arms_the_child_at_the_end() -> void:
	_arena.run_state.level = 6
	_arena.run_state._seed_armed_for(_player)
	_grant("skill:first")
	_grant(LedgerSupport.FUSE_ELDER_ID)
	_grant(LedgerSupport.FUSE_YOUNGER_ID)
	var child := LedgerSupport.fused_child(
		LedgerSupport.FUSE_ELDER_ID, LedgerSupport.FUSE_YOUNGER_ID
	)

	var retires := [LedgerSupport.FUSE_ELDER_ID, LedgerSupport.FUSE_YOUNGER_ID]
	assert_bool(SkillLedger.apply_grant(ACTOR, child, retires)).is_true()

	assert_array(_hand()).is_equal(["skill:first", str(child["id"])])


## A retire-only resend emits no signal, so its stale parents stay in the hand
## until the next grant prunes them; `ArmedHand.fireable` ignores them meanwhile.
func test_a_retire_only_resend_leaves_stale_ids_for_the_next_grant() -> void:
	_arena.run_state.level = 6
	_arena.run_state._seed_armed_for(_player)
	_grant(LedgerSupport.FUSE_ELDER_ID)
	_grant(LedgerSupport.FUSE_YOUNGER_ID)
	var child := LedgerSupport.fused_child(
		LedgerSupport.FUSE_ELDER_ID, LedgerSupport.FUSE_YOUNGER_ID
	)
	# The child lands first with its parents still held: the lost retire.
	assert_bool(SkillLedger.apply_grant(ACTOR, child)).is_true()
	var child_id := str(child["id"])
	var stale := [LedgerSupport.FUSE_ELDER_ID, LedgerSupport.FUSE_YOUNGER_ID, child_id]
	assert_array(_hand()).is_equal(stale)

	var retires := [LedgerSupport.FUSE_ELDER_ID, LedgerSupport.FUSE_YOUNGER_ID]
	assert_bool(SkillLedger.apply_grant(ACTOR, child, retires)).is_false()

	assert_array(_hand()).is_equal(stale)
	var fireable := ArmedHand.fireable(_player, SkillLedger.skills_for(ACTOR))
	assert_int(fireable.size()).is_equal(1)
	assert_str(str(fireable[0]["id"])).is_equal(child_id)

	_grant("skill:next")

	assert_array(_hand()).is_equal([child_id, "skill:next"])


func test_start_run_clears_every_hand() -> void:
	_arena.run_state._seed_armed_for(_player)
	_grant("skill:a")

	_arena.run_state.start_run(SEED)

	assert_dict(_arena.run_state.armed_hands).is_empty()


## The loan is an ordinary grant, so it arms with no origin-specific code.
func test_the_first_loan_is_the_bodys_first_armed_skill() -> void:
	_arena.run_state.start_run(SEED, true)
	_arena.run_state._seed_armed_for(_player)
	assert_bool(_arena.run_state._arm_origin_for(_player)).is_true()

	assert_bool(_arena.run_state.choose_origin(_player, LEANING, RITE)).is_true()

	assert_array(_hand()).is_equal([RITE])


func test_a_death_keeps_the_kept_skills_armed_in_their_old_order() -> void:
	_arena.run_state.start_run(SEED)
	_arena.run_state._seed_armed_for(_player)
	_grant("skill:kept")
	_grant("skill:lost")
	_arena.run_state.armed_hands[ACTOR] = ["skill:lost", "skill:kept"]
	_arena.run_state.level = 6
	_grant("skill:also")
	_player._pending_death_kept_skill_ids = PackedStringArray(["skill:also", "skill:kept"])

	_arena.game_over._settle_one_death(_player)

	assert_array(_hand()).is_equal(["skill:kept", "skill:also"])


## Keeping nothing leaves an empty hand, not none, so the re-armed loan arms.
func test_a_death_keeping_nothing_leaves_an_empty_hand_the_loan_arms() -> void:
	_arena.run_state.start_run(SEED, true)
	_arena.run_state._seed_armed_for(_player)
	_grant("skill:lost")
	_player._pending_death_kept_skill_ids = PackedStringArray()

	_arena.game_over._settle_one_death(_player)

	assert_bool(ArmedHand.has_hand(_arena.run_state.armed_hands, ACTOR)).is_true()
	assert_array(_hand()).is_empty()
	assert_bool(_arena.run_state.choose_origin(_player, LEANING, RITE)).is_true()
	assert_array(_hand()).is_equal([RITE])


## Modelled on `test_body_slots.gd`'s round trip.
func test_armed_hands_round_trip_through_the_run_snapshot() -> void:
	_arena.run_state.armed_hands = {ACTOR: ["skill:a", "skill:b"], "player:other": []}
	var copy: RunState = auto_free(RunState.new())

	var snapshot := _arena.run_state.snapshot()
	_arena.run_state.armed_hands[ACTOR].append("skill:c")
	copy.apply_snapshot(snapshot)

	assert_array(snapshot[RunState.ARMED_HANDS_KEY][ACTOR]).is_equal(["skill:a", "skill:b"])
	assert_dict(copy.armed_hands).is_equal({ACTOR: ["skill:a", "skill:b"], "player:other": []})
	copy.armed_hands[ACTOR].append("skill:d")
	assert_array(snapshot[RunState.ARMED_HANDS_KEY][ACTOR]).is_equal(["skill:a", "skill:b"])
	copy.start_run(SEED)
	assert_dict(copy.armed_hands).is_empty()


func test_a_snapshot_without_armed_hands_leaves_the_current_hands() -> void:
	var copy: RunState = auto_free(RunState.new())
	copy.armed_hands = {ACTOR: ["skill:a"]}

	copy.apply_snapshot({"run_seed": SEED})

	assert_dict(copy.armed_hands).is_equal({ACTOR: ["skill:a"]})


## A grant that changed the hand syncs the run to the body one frame later, once
## the grant's caller has finished; one that changed nothing queues no sync.
func test_a_grant_that_changes_a_hand_syncs_the_body_once_deferred() -> void:
	_arena.run_state._seed_armed_for(_player)
	await get_tree().process_frame
	_player.remove_meta(SYNC_META)

	_grant("skill:a")

	assert_bool(_player.has_meta(SYNC_META)).is_false()
	await get_tree().process_frame
	assert_bool(_player.has_meta(SYNC_META)).is_true()
	assert_array(_hand()).is_equal(["skill:a"])


func test_a_grant_that_changes_nothing_queues_no_sync() -> void:
	_arena.run_state._seed_armed_for(_player)
	_grant("skill:a")
	_grant("skill:b")
	await get_tree().process_frame
	_player.remove_meta(SYNC_META)

	_grant("skill:at-cap")
	LedgerSupport.grant_skill(self, FloorSpawner.BOSS_ACTOR_ID, "skill:boss", 0.0)
	await get_tree().process_frame

	assert_bool(_player.has_meta(SYNC_META)).is_false()
