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
