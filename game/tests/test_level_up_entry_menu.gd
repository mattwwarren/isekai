extends GdUnitTestSuite

## The oracle's evolve and fuse entries on the level-up menu (RFC 0015 B6), end to
## end on a stub link: the entry button, the second pick, the sent pick, the grant
## that spends it, the fuse that retires both parents, Back, and the authority's
## refusals. No model (D-LLM); fixtures 138 and the entry offers are ours.

const TICK := 1.0 / 60.0
const TIDE := "skill:tide-step"
const ANSWER := "skill:answering-cut"
const RIPTIDE := "skill:riptide"

var _log: TestSupport.LogCapture
var _peer: LinkSupport.StubPeer
var _arena: Arena
var _player: PlayerActor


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
	_player = TestSupport.add_player_to_arena(self, _arena, "player:pick")
	_player.hp = 1.0
	_player.mana_component.current = 0.0
	_player.body_component.current = 0.0
	LedgerSupport.grant_skill(self, _player.actor_id, RIPTIDE, 80.0, "Riptide")
	LedgerSupport.grant_skill(self, _player.actor_id, ANSWER, 80.0, "Answering Cut")
	LedgerSupport.grant_skill(self, _player.actor_id, TIDE, 80.0, "Tide Step")


func after_test() -> void:
	TestSupport.stop_log_capture(_log)
	await get_tree().process_frame
	TestSupport.reset_oracle_link()
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func _open_with(overrides: Dictionary) -> LevelUpScreen:
	TestSupport.open_level_up_on_link(self, _arena, _player)
	var offer_id := TestSupport.live_offer_id(_arena.run_level_up, _player.actor_id)
	overrides["offer_id"] = offer_id
	LinkSupport.deliver_offer(_peer, overrides)
	return _player._level_up_screen()


## The offer whose candidates are on screen: the one a pick is checked against.
## Read after delivery, since the live `offer_id` is cleared once the offer lands.
func _presented_offer_id() -> String:
	var state: Dictionary = _arena.run_level_up._offer_state[_player.actor_id]
	return String(state.get("presented_offer_id", ""))


func _grant(skill: Dictionary, retires: Array = []) -> void:
	var payload := {"actor": _player.actor_id, "skill": skill}
	if not retires.is_empty():
		payload[ContractLinkChecks.GRANT_RETIRES_FIELD] = retires
	(
		LinkSupport
		. deliver_frame(
			_peer,
			{
				"type": ContractLinkChecks.TYPE_GRANT,
				"seq": _peer.sent.size() + 1,
				"payload": payload,
			}
		)
	)


func _choice_payloads() -> Array:
	var payloads: Array = []
	for envelope: Dictionary in LinkSupport.sent_of_type(
		_peer, ContractLinkChecks.TYPE_OFFER_CHOICE
	):
		payloads.append(envelope["payload"])
	return payloads


func test_evolve_entry_opens_a_second_pick_and_the_grant_spends_the_pick() -> void:
	var screen := _open_with({"evolve": [RIPTIDE]})
	assert_bool(screen.is_open()).is_true()
	assert_bool(screen._buttons.has(LevelUpEntries.ENTRY_EVOLVE_ID)).is_true()
	assert_str((screen._buttons[LevelUpEntries.ENTRY_EVOLVE_ID] as Button).text).is_equal(
		LevelUpEntries.LABEL_EVOLVE
	)
	assert_bool(screen.choose(LevelUpEntries.ENTRY_EVOLVE_ID)).is_false()
	assert_bool(screen._buttons.has("evolve|%s" % RIPTIDE)).is_true()
	assert_str((screen._buttons["evolve|%s" % RIPTIDE] as Button).text).is_equal("Riptide")
	assert_array(_choice_payloads()).is_empty()

	assert_bool(screen.choose("evolve|%s" % RIPTIDE)).is_true()
	OracleLink.poll(TICK)
	var payloads := _choice_payloads()
	assert_array(payloads).has_size(1)
	assert_str(String(payloads[0]["evolve_id"])).is_equal(RIPTIDE)
	assert_bool(payloads[0].has("skill_id")).is_false()
	assert_bool(payloads[0].has("declined")).is_false()
	assert_int(_arena.run_level_up.pending_for(_player.actor_id)).is_equal(1)

	var child := (
		TestSupport
		. make_skill(
			{
				"id": "skill:riptide-2",
				"name": "Riptide II",
				"lineage": [TIDE, RIPTIDE],
			}
		)
	)
	_grant(child)
	assert_bool(SkillLedger.has_skill_for(_player.actor_id, "skill:riptide-2")).is_true()
	assert_bool(SkillLedger.has_skill_for(_player.actor_id, RIPTIDE)).is_true()
	assert_bool(screen.is_open()).is_false()
	assert_int(_arena.run_level_up.pending_for(_player.actor_id)).is_equal(0)


func test_fuse_entry_sends_the_pair_elder_first_and_retires_both_parents() -> void:
	var screen := _open_with({"fuse": [[TIDE, ANSWER]]})
	assert_bool(screen._buttons.has(LevelUpEntries.ENTRY_FUSE_ID)).is_true()
	assert_str((screen._buttons[LevelUpEntries.ENTRY_FUSE_ID] as Button).text).is_equal(
		LevelUpEntries.LABEL_FUSE
	)
	screen.choose(LevelUpEntries.ENTRY_FUSE_ID)
	var pair_id := "fuse|%s|%s" % [TIDE, ANSWER]
	assert_str((screen._buttons[pair_id] as Button).text).is_equal("Tide Step + Answering Cut")

	assert_bool(screen.choose(pair_id)).is_true()
	OracleLink.poll(TICK)
	var payloads := _choice_payloads()
	assert_array(payloads).has_size(1)
	assert_array(payloads[0]["fuse_ids"]).is_equal([TIDE, ANSWER])
	assert_bool(payloads[0].has("skill_id")).is_false()

	var fused := (
		TestSupport
		. make_skill(
			{
				"id": "skill:undertow",
				"name": "Undertow",
				"lineage": ["skill:wave-sense", TIDE, ANSWER],
			}
		)
	)
	var capture := TestSupport.start_log_capture()
	_grant(fused, [TIDE, ANSWER])
	TestSupport.stop_log_capture(capture)
	assert_bool(SkillLedger.has_skill_for(_player.actor_id, TIDE)).is_false()
	assert_bool(SkillLedger.has_skill_for(_player.actor_id, ANSWER)).is_false()
	assert_bool(SkillLedger.has_skill_for(_player.actor_id, "skill:undertow")).is_true()
	(
		assert_bool(
			capture.lines.has("retire: Tide Step and Answering Cut retired by fuse into Undertow")
		)
		. is_true()
	)
	assert_bool(screen.is_open()).is_false()


func test_back_returns_to_the_first_menu_with_no_frame() -> void:
	var screen := _open_with({"evolve": [RIPTIDE]})
	screen.choose(LevelUpEntries.ENTRY_EVOLVE_ID)
	var back := LinkSupport.back_button(screen)
	assert_object(back).is_not_null()
	assert_bool(screen._buttons.has("BackButton")).is_false()
	for choice: Dictionary in screen.selectable_choices():
		assert_str(String(choice["id"])).is_not_equal("BackButton")
	back.pressed.emit()
	assert_bool(screen._buttons.has(LevelUpEntries.ENTRY_EVOLVE_ID)).is_true()
	assert_array(_choice_payloads()).is_empty()


func test_an_unlisted_pick_is_dropped_on_the_authority_with_a_refusal_line() -> void:
	_open_with({"evolve": [RIPTIDE], "fuse": [[TIDE, ANSWER]]})
	var run := _arena.run_level_up
	var offer_id := _presented_offer_id()
	var capture := TestSupport.start_log_capture()
	run._request_oracle_entry_choice(_player.actor_id, offer_id, "evolve", ["skill:ghost"])
	run._request_oracle_entry_choice(_player.actor_id, offer_id, "fuse", [ANSWER, TIDE])
	run._request_oracle_entry_choice(_player.actor_id, offer_id, "fuse", [TIDE, TIDE])
	run._request_oracle_entry_choice(_player.actor_id, offer_id, "learn", [RIPTIDE])
	run._request_oracle_entry_choice(_player.actor_id, offer_id, "evolve", [7])
	TestSupport.stop_log_capture(capture)
	assert_array(_choice_payloads()).is_empty()
	assert_int(capture.matching("entry_pick_refused").size()).is_equal(5)
	assert_bool(run._awaiting_oracle_grant.has(_player.actor_id)).is_false()


func test_back_is_inert_while_an_entry_pick_is_in_flight() -> void:
	var screen := _open_with({"evolve": [RIPTIDE]})
	screen.choose(LevelUpEntries.ENTRY_EVOLVE_ID)
	screen.choose("evolve|%s" % RIPTIDE)
	var back := LinkSupport.back_button(screen)
	assert_bool(back.disabled).is_true()


func test_a_stale_entry_cannot_validate_against_a_later_offer() -> void:
	_open_with({"evolve": [RIPTIDE]})
	var run := _arena.run_level_up
	var first_id := _presented_offer_id()
	# Offer 2 has replaced offer 1 on screen with no entries listed.
	var state: Dictionary = run._offer_state[_player.actor_id]
	state["presented_offer_id"] = "offer-2"
	state["presented_entries"] = LevelUpEntries.listed([])
	run._request_oracle_entry_choice(_player.actor_id, first_id, "evolve", [RIPTIDE])
	run._request_oracle_entry_choice(_player.actor_id, "offer-2", "evolve", [RIPTIDE])
	assert_array(_choice_payloads()).is_empty()
	assert_bool(run._awaiting_oracle_grant.has(_player.actor_id)).is_false()


func _status_of(screen: LevelUpScreen) -> String:
	return screen._status_text()


func _acks() -> int:
	return LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_ACK).size()


## An entry pick outlives the 20 s candidate bound; only the entry deadline ends it.
func test_an_entry_pick_outlives_the_candidate_deadline() -> void:
	var screen := _open_with({"evolve": [RIPTIDE]})
	screen.choose(LevelUpEntries.ENTRY_EVOLVE_ID)
	screen.choose("evolve|%s" % RIPTIDE)
	var pending: Dictionary = _arena.run_level_up._awaiting_oracle_grant[_player.actor_id]
	pending["requested_at_ms"] = Time.get_ticks_msec() - RunLevelUp.GRANT_TIMEOUT_MS - 1000
	await TestSupport.advance_one_physics_frame(self)
	assert_bool(_arena.run_level_up._awaiting_oracle_grant.has(_player.actor_id)).is_true()
	assert_bool(LinkSupport.back_button(screen).disabled).is_true()
	assert_int(_log.matching("canned fallback").size()).is_equal(0)

	TestSupport.back_date_grant(_arena, _player.actor_id)
	await TestSupport.advance_one_physics_frame(self)
	assert_int(_log.matching("canned fallback reason=grant_timeout").size()).is_equal(1)
	assert_bool(_arena.run_level_up._awaiting_oracle_grant.has(_player.actor_id)).is_false()


## The wait says the oracle is forging for both entry kinds; candidates keep "writing it down".
func test_an_entry_pick_says_the_oracle_is_forging() -> void:
	var screen := _open_with({"evolve": [RIPTIDE], "fuse": [[TIDE, ANSWER]]})
	assert_str(_status_of(screen)).is_not_equal(LevelUpEntries.STATUS_FORGING)
	screen.choose(LevelUpEntries.ENTRY_EVOLVE_ID)
	assert_str(_status_of(screen)).is_not_equal(LevelUpEntries.STATUS_FORGING)
	screen.choose("evolve|%s" % RIPTIDE)
	assert_str(_status_of(screen)).is_equal(LevelUpEntries.STATUS_FORGING)


func test_a_fuse_pick_says_the_oracle_is_forging() -> void:
	var screen := _open_with({"fuse": [[TIDE, ANSWER]]})
	screen.choose(LevelUpEntries.ENTRY_FUSE_ID)
	screen.choose("fuse|%s|%s" % [TIDE, ANSWER])
	assert_str(_status_of(screen)).is_equal(LevelUpEntries.STATUS_FORGING)


func test_a_candidate_pick_still_says_the_oracle_is_writing_it_down() -> void:
	var candidate := TestSupport.make_skill({"id": "skill:cand-writing"})
	var screen := _open_with({"candidates": [candidate]})
	assert_bool(screen.choose("skill:cand-writing")).is_true()
	assert_str(_status_of(screen)).is_equal(LevelUpScreen.STATUS_PICK_SENT)
	assert_str(_status_of(screen)).is_not_equal(LevelUpEntries.STATUS_FORGING)


## The entry grant wait nudges the oracle with `ack` on the throttle; candidates do not.
func test_an_entry_grant_wait_polls_the_oracle_on_the_throttle() -> void:
	_peer.deliver(LinkSupport.make_hello_frame(1))
	OracleLink.poll(TICK)
	var screen := _open_with({"evolve": [RIPTIDE]})
	screen.choose(LevelUpEntries.ENTRY_EVOLVE_ID)
	screen.choose("evolve|%s" % RIPTIDE)
	OracleLink.poll(TICK)
	var baseline := _acks()

	await TestSupport.advance_one_physics_frame(self)
	OracleLink.poll(TICK)
	assert_int(_acks()).override_failure_message("the first grant-wait poll is immediate").is_equal(
		baseline + 1
	)

	await TestSupport.advance_one_physics_frame(self)
	OracleLink.poll(TICK)
	assert_int(_acks()).override_failure_message("a poll inside the interval is a flood").is_equal(
		baseline + 1
	)

	_arena.run_level_up._next_offer_poll_ms = Time.get_ticks_msec() - 1
	await TestSupport.advance_one_physics_frame(self)
	OracleLink.poll(TICK)
	assert_int(_acks()).override_failure_message("a due poll goes out").is_equal(baseline + 2)

	var child := TestSupport.make_skill(
		{"id": "skill:riptide-poll", "name": "Riptide Poll", "lineage": [TIDE, RIPTIDE]}
	)
	_grant(child)
	var after_grant := _acks()
	_arena.run_level_up._next_offer_poll_ms = Time.get_ticks_msec() - 1
	await TestSupport.advance_one_physics_frame(self)
	OracleLink.poll(TICK)
	assert_int(_acks()).override_failure_message("no poll once the grant landed").is_equal(
		after_grant
	)


func test_a_candidate_grant_wait_sends_no_ack_poll() -> void:
	_peer.deliver(LinkSupport.make_hello_frame(1))
	OracleLink.poll(TICK)
	var candidate := TestSupport.make_skill({"id": "skill:cand-nopoll"})
	var screen := _open_with({"candidates": [candidate]})
	assert_bool(screen.choose("skill:cand-nopoll")).is_true()
	OracleLink.poll(TICK)
	var baseline := _acks()
	await TestSupport.advance_one_physics_frame(self)
	OracleLink.poll(TICK)
	assert_int(_acks()).override_failure_message("a candidate wait is not polled").is_equal(
		baseline
	)


## A grant that lands after the entry timeout, before any canned pick, is still
## reconciled: the child is held, both parents stay (evolve), the owed pick is spent.
func test_a_late_evolve_grant_is_reconciled() -> void:
	var screen := _open_with({"evolve": [RIPTIDE]})
	screen.choose(LevelUpEntries.ENTRY_EVOLVE_ID)
	screen.choose("evolve|%s" % RIPTIDE)
	OracleLink.poll(TICK)
	TestSupport.back_date_grant(_arena, _player.actor_id)
	await TestSupport.advance_one_physics_frame(self)
	assert_bool(screen.is_open()).is_true()
	assert_int(_arena.run_level_up.pending_for(_player.actor_id)).is_equal(1)

	monitor_signals(_arena.run_state, false)
	var child := TestSupport.make_skill(
		{"id": "skill:riptide-late", "name": "Riptide Late", "lineage": [TIDE, RIPTIDE]}
	)
	_grant(child)
	assert_bool(SkillLedger.has_skill_for(_player.actor_id, "skill:riptide-late")).is_true()
	assert_bool(SkillLedger.has_skill_for(_player.actor_id, RIPTIDE)).is_true()
	assert_int(_arena.run_level_up.pending_for(_player.actor_id)).is_equal(0)
	assert_bool(screen.is_open()).is_false()
	assert_bool(_arena.run_level_up._awaiting_oracle_grant.has(_player.actor_id)).is_false()
	var state: Dictionary = _arena.run_level_up._offer_state[_player.actor_id]
	assert_dict(state.get("late_grant_entry", {})).is_empty()
	await assert_signal(_arena.run_state).is_emitted("build_changed")


## A fuse grant that lands after a canned pick: both parents retire, the pick is
## never spent below zero, and `changed` and `build_changed` still fire.
func test_a_late_fuse_grant_after_a_canned_pick_never_spends_below_zero() -> void:
	var screen := _open_with({"fuse": [[TIDE, ANSWER]]})
	screen.choose(LevelUpEntries.ENTRY_FUSE_ID)
	screen.choose("fuse|%s|%s" % [TIDE, ANSWER])
	OracleLink.poll(TICK)
	TestSupport.back_date_grant(_arena, _player.actor_id)
	await TestSupport.advance_one_physics_frame(self)
	assert_bool(screen.choose(TestSupport.canned_ids(_arena)[0])).is_true()
	assert_int(_arena.run_level_up.pending_for(_player.actor_id)).is_equal(0)

	monitor_signals(_arena.run_state, false)
	var fused := TestSupport.make_skill(
		{
			"id": "skill:undertow-late",
			"name": "Undertow",
			"lineage": ["skill:wave-sense", TIDE, ANSWER]
		}
	)
	_grant(fused, [TIDE, ANSWER])
	assert_bool(SkillLedger.has_skill_for(_player.actor_id, "skill:undertow-late")).is_true()
	assert_bool(SkillLedger.has_skill_for(_player.actor_id, TIDE)).is_false()
	assert_bool(SkillLedger.has_skill_for(_player.actor_id, ANSWER)).is_false()
	assert_int(_arena.run_level_up.pending_for(_player.actor_id)).is_equal(0)
	await assert_signal(_arena.run_state).is_emitted("changed")
	await assert_signal(_arena.run_state).is_emitted("build_changed")
	var state: Dictionary = _arena.run_level_up._offer_state[_player.actor_id]
	assert_dict(state.get("late_grant_entry", {})).is_empty()


## Two owed picks, the first timed out: the late grant spends one and presents the next.
func test_a_late_grant_with_a_second_owed_pick_presents_the_next_menu() -> void:
	var screen := _open_with({"evolve": [RIPTIDE]})
	TestSupport.owe_level_up(_arena, _player, 2)
	screen.choose(LevelUpEntries.ENTRY_EVOLVE_ID)
	screen.choose("evolve|%s" % RIPTIDE)
	OracleLink.poll(TICK)
	TestSupport.back_date_grant(_arena, _player.actor_id)
	await TestSupport.advance_one_physics_frame(self)
	(
		assert_int(_arena.run_level_up.pending_for(_player.actor_id))
		. override_failure_message("before the late grant: two owed")
		. is_equal(2)
	)
	var child := TestSupport.make_skill(
		{"id": "skill:riptide-two", "name": "Riptide Two", "lineage": [TIDE, RIPTIDE]}
	)
	_grant(child)
	(
		assert_int(_arena.run_level_up.pending_for(_player.actor_id))
		. override_failure_message("after the late grant: one owed")
		. is_equal(1)
	)
	assert_bool(screen.is_open()).is_true()


## A grant that does not end in the abandoned pair is not the timed-out pick: it lands
## in the ledger, spends nothing, and leaves the late record set.
func test_a_grant_not_matching_the_abandoned_fuse_is_not_misattributed() -> void:
	var screen := _open_with({"fuse": [[TIDE, ANSWER]]})
	screen.choose(LevelUpEntries.ENTRY_FUSE_ID)
	screen.choose("fuse|%s|%s" % [TIDE, ANSWER])
	OracleLink.poll(TICK)
	TestSupport.back_date_grant(_arena, _player.actor_id)
	await TestSupport.advance_one_physics_frame(self)
	assert_bool(screen.choose(TestSupport.canned_ids(_arena)[0])).is_true()
	var pending_before := _arena.run_level_up.pending_for(_player.actor_id)

	var other := TestSupport.make_skill(
		{"id": "skill:other-lineage", "name": "Other", "lineage": [TIDE, RIPTIDE]}
	)
	_grant(other)
	assert_bool(SkillLedger.has_skill_for(_player.actor_id, "skill:other-lineage")).is_true()
	assert_int(_arena.run_level_up.pending_for(_player.actor_id)).is_equal(pending_before)
	var state: Dictionary = _arena.run_level_up._offer_state[_player.actor_id]
	assert_bool(state.get("late_grant_entry", {}).is_empty()).is_false()


## A repeat entry pick during the wait is refused and does not restamp the deadline.
func test_a_repeat_entry_pick_during_the_wait_keeps_its_stamp() -> void:
	_open_with({"evolve": [RIPTIDE]})
	var run := _arena.run_level_up
	run._request_oracle_entry_choice(_player.actor_id, _presented_offer_id(), "evolve", [RIPTIDE])
	var pending: Dictionary = run._awaiting_oracle_grant[_player.actor_id]
	var stamp := Time.get_ticks_msec() - 1000
	pending["requested_at_ms"] = stamp
	run._request_oracle_entry_choice(_player.actor_id, _presented_offer_id(), "evolve", [RIPTIDE])
	assert_int(int(run._awaiting_oracle_grant[_player.actor_id]["requested_at_ms"])).is_equal(stamp)
	OracleLink.poll(TICK)
	assert_array(_choice_payloads()).has_size(1)
