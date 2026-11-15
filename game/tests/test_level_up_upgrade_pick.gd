extends GdUnitTestSuite

## A skill offer that carries `upgrade` candidates, end to end on a stub link (RFC
## 0017 S1, B1 #1066): the cards name their parents, the pick is an ordinary
## `skill_id`, nothing is deleted before the grant, and the grant retires the
## parents in one ledger reassignment. The candidates are contract fixture 172
## and the grants fixtures 138 and 171, whose body is `player:1`. No model (D-LLM).

const OFFER_FIXTURE := "172_offer_with_evolve_and_fuse_upgrades.json"
const HELD_LOOK := "skill:held-look"
const TIDE := "skill:tide-step"
const ANSWER := "skill:answering-cut"
const BODY := "player:1"

var _arena: Arena
var _peer: LinkSupport.StubPeer
var _player: PlayerActor
var _log: TestSupport.LogCapture
var _candidates: Array = []


func before_test() -> void:
	_log = TestSupport.start_log_capture()
	EventSink.clear()
	SkillLedger.clear()
	_peer = LinkSupport.StubPeer.new()
	OracleLink.peer_factory = func() -> Variant: return _peer
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena.run_state.start_run(12345)
	LinkSupport.connect_oracle_link()
	_player = TestSupport.add_player_to_arena(self, _arena, BODY)
	LedgerSupport.grant_skill(self, BODY, HELD_LOOK, 40.0, "Held Look")
	LedgerSupport.grant_skill(self, BODY, TIDE, 40.0, "Tide Step")
	LedgerSupport.grant_skill(self, BODY, ANSWER, 40.0, "Answering Cut")
	var frame := ContractFixtures.link_message_fixture(self, "valid", OFFER_FIXTURE)
	_candidates = frame["payload"]["candidates"]


func after_test() -> void:
	TestSupport.stop_log_capture(_log)
	await get_tree().process_frame
	TestSupport.reset_oracle_link()
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func test_the_cards_name_their_parents_and_a_new_skill_reads_as_before() -> void:
	var screen := await _present_offer()

	assert_array(screen._buttons.keys()).contains_exactly_in_any_order(
		["skill:marked-breath", "skill:held-gaze", "skill:undertow"]
	)
	assert_str((screen._buttons["skill:held-gaze"] as Button).text).starts_with(
		"Evolve Held Look into Held Gaze"
	)
	assert_str((screen._buttons["skill:held-gaze"] as Button).text).ends_with("Replaces Held Look")
	assert_str((screen._buttons["skill:undertow"] as Button).text).starts_with(
		"Fuse Tide Step + Answering Cut into Undertow"
	)
	assert_str((screen._buttons["skill:undertow"] as Button).text).ends_with(
		"Replaces Tide Step, Answering Cut"
	)
	var line := EffectsSummary.summarize_skill(_candidates[0])
	assert_str((screen._buttons["skill:marked-breath"] as Button).text).is_equal(
		"Marked Breath" if line.is_empty() else "Marked Breath\n%s" % line
	)


func test_the_screen_reads_as_a_skill_offer_with_no_skill_xp_figure() -> void:
	var screen := await _present_offer()

	var text := LinkSupport.screen_text(screen)
	assert_str(text).contains(SkillOfferCards.HEADER)
	assert_str(text).contains(SkillOfferCards.status_line(1))
	assert_str(text).not_contains("Level up")
	assert_str(text).not_contains("XP")


func test_picking_the_fuse_sends_a_plain_skill_id_and_deletes_nothing_before_the_grant() -> void:
	var screen := await _present_offer()
	var presented := String(_arena.run_level_up._offer_state[BODY]["presented_offer_id"])

	assert_bool(screen.choose("skill:undertow")).is_true()
	OracleLink.poll(TestSupport.LINK_TICK)

	var choices := LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_OFFER_CHOICE)
	assert_array(choices).has_size(1)
	var payload: Dictionary = choices[0]["payload"]
	assert_str(String(payload["offer_id"])).is_equal(presented)
	assert_str(String(payload["skill_id"])).is_equal("skill:undertow")
	assert_bool(payload["declined"]).is_false()
	assert_dict(payload).not_contains_keys("evolve_id", "fuse_ids")
	assert_bool(SkillLedger.has_skill_for(BODY, TIDE)).is_true()
	assert_bool(SkillLedger.has_skill_for(BODY, ANSWER)).is_true()
	var awaited: Dictionary = _arena.run_level_up._awaiting_oracle_grant[BODY]
	assert_dict(awaited["entry"]).is_empty()
	assert_int(RunLevelUp.grant_timeout_ms(awaited)).is_equal(RunLevelUp.GRANT_TIMEOUT_MS)
	assert_str(LinkSupport.screen_text(screen)).contains(LevelUpScreen.STATUS_PICK_SENT)
	assert_str(LinkSupport.screen_text(screen)).not_contains(LevelUpEntries.STATUS_FORGING)


func test_the_fuse_grant_lands_the_child_and_retires_both_parents_and_spends_the_pick() -> void:
	var screen := await _present_offer()
	screen.choose("skill:undertow")

	_deliver_grant("138_grant_retires_both_parents.json")

	assert_bool(SkillLedger.has_skill_for(BODY, "skill:undertow")).is_true()
	assert_bool(SkillLedger.has_skill_for(BODY, TIDE)).is_false()
	assert_bool(SkillLedger.has_skill_for(BODY, ANSWER)).is_false()
	assert_bool(SkillLedger.has_skill_for(BODY, HELD_LOOK)).is_true()
	assert_int(_arena.run_level_up.pending_for(BODY)).is_equal(0)
	assert_bool(screen.is_open()).is_false()


func test_an_evolve_grant_retires_its_one_parent() -> void:
	var screen := await _present_offer()
	screen.choose("skill:held-gaze")

	_deliver_grant("171_grant_retires_evolve_parent.json")

	assert_bool(SkillLedger.has_skill_for(BODY, "skill:held-gaze")).is_true()
	assert_bool(SkillLedger.has_skill_for(BODY, HELD_LOOK)).is_false()
	assert_bool(SkillLedger.has_skill_for(BODY, TIDE)).is_true()
	assert_int(_arena.run_level_up.pending_for(BODY)).is_equal(0)


## The first fallback of an owed offer shows the canned menu; the retry suite
## covers a second one.
func test_a_grant_that_never_arrives_falls_back_to_canned_after_the_grant_timeout() -> void:
	var screen := await _present_offer()
	screen.choose("skill:undertow")

	TestSupport.back_date_grant(_arena, BODY)
	await TestSupport.advance_one_physics_frame(self)

	assert_array(_log.matching("reason=grant_timeout")).has_size(1)
	assert_array(screen._buttons.keys()).contains(TestSupport.canned_ids(_arena))
	assert_bool(SkillLedger.has_skill_for(BODY, TIDE)).is_true()


## Opens the menu through the gate: a due offer, LISTENING on the prefetched
## request, then fixture 172's three candidates delivered against its id.
func _present_offer() -> LevelUpScreen:
	LinkSupport.deliver_skill_xp_refresh(_peer, BODY, 5, 5)
	await TestSupport.advance_one_physics_frame(self)
	var offer_id := TestSupport.live_offer_id(_arena.run_level_up, BODY)
	assert_str(offer_id).is_not_empty()
	LinkSupport.deliver_offer(
		_peer, {"offer_id": offer_id, "candidates": _candidates, "exhausted": false}
	)
	var screen := _player._level_up_screen()
	assert_bool(screen.is_open()).is_true()
	assert_int(_arena.run_level_up.pending_for(BODY)).is_equal(1)
	return screen


func _deliver_grant(fixture: String) -> void:
	var frame := ContractFixtures.link_message_fixture(self, "valid", fixture)
	frame["seq"] = _peer.sent.size() + 1
	LinkSupport.deliver_frame(_peer, frame)
