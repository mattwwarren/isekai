extends GdUnitTestSuite

## R16 (#1066): an owed skill offer that falls back to the canned menu stays owed,
## because a canned pick consumes no skill XP (#1140). The gate asks the oracle
## again, silently, at most once per body per combat end, and opens a menu only
## once an answer has arrived. The canned menu shows at most once per owed offer.
## The re-arm after a consume ends the retry.
##
## Oracle traffic goes through `LinkSupport.StubPeer`: no test here opens a real
## socket or reaches a model (D-LLM). Fights are `LinkSupport.start_hostile_fight`
## and `end_hostile_fight`, each followed by one physics frame. The listening and
## grant deadlines are wall-clock stamps, back-dated rather than waited out.

const OFFER_FIXTURE := "172_offer_with_evolve_and_fuse_upgrades.json"
const GRANT_FIXTURE := "138_grant_retires_both_parents.json"

var _arena: Arena
var _peer: LinkSupport.StubPeer
var _host: PlayerActor
var _guest: PlayerActor
var _log: TestSupport.LogCapture


func before_test() -> void:
	_log = TestSupport.start_log_capture()
	EventSink.clear()
	SkillLedger.clear()
	_peer = LinkSupport.StubPeer.new()
	OracleLink.peer_factory = func() -> Variant: return _peer
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena.run_state.start_run(12345)
	_host = TestSupport.add_player_to_arena(self, _arena, "player:host")
	_guest = TestSupport.add_player_to_arena(self, _arena, "player:guest")
	_guest.global_position = Vector2(4000.0, 0.0)
	LinkSupport.connect_oracle_link()


func after_test() -> void:
	TestSupport.stop_log_capture(_log)
	await get_tree().process_frame
	TestSupport.reset_oracle_link()
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func test_a_fallback_then_a_retry_that_succeeds_presents_the_offer_without_a_second_canned(
) -> void:
	var first := await _owed_offer_that_fell_back()
	for _frame in 5:
		await TestSupport.advance_one_physics_frame(self)
	assert_int(_requests()).is_equal(1)

	await _fight_cycle()

	OracleLink.poll(TestSupport.LINK_TICK)
	var requests := LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_OFFER_REQUEST)
	assert_int(_requests()).is_equal(2)
	assert_bool(requests[1]["payload"]["prefetch"]).is_true()
	var second := TestSupport.live_offer_id(_arena.run_level_up, _host.actor_id)
	assert_str(second).is_not_empty()
	assert_str(second).is_not_equal(first)
	assert_array(_log.matching(SkillOfferGate.retry_log_line(_host.actor_id, 5, 5))).has_size(1)
	assert_array(_log.matching("retry waiting")).is_empty()
	assert_bool(_menu_up()).is_false()
	assert_int(_pending()).is_equal(0)

	_deliver_candidates(second)
	await TestSupport.advance_one_physics_frame(self)

	assert_bool(_menu_up()).is_true()
	assert_int(_pending()).is_equal(1)
	assert_int(_canned_count()).is_equal(1)
	assert_array(_host._level_up_screen()._buttons.keys()).contains(["skill:undertow"])
	assert_array(_log.matching(SkillOfferGate.promoted_log_line(_host.actor_id, 5, 5))).has_size(2)

	assert_bool(_host._level_up_screen().choose("skill:undertow")).is_true()
	OracleLink.poll(TestSupport.LINK_TICK)
	assert_array(LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_OFFER_CHOICE)).has_size(1)
	_deliver_grant()

	assert_int(_pending()).is_equal(0)
	assert_bool(_menu_up()).is_false()
	await _fight_cycle()
	assert_int(_requests()).is_equal(2)


func test_a_retry_answered_exhausted_shows_nothing_and_is_tried_again_at_the_next_combat_end(
) -> void:
	await _owed_offer_that_fell_back()
	await _fight_cycle()
	var second := TestSupport.live_offer_id(_arena.run_level_up, _host.actor_id)

	LinkSupport.deliver_offer(_peer, {"offer_id": second, "candidates": [], "exhausted": true})
	for _frame in 5:
		await TestSupport.advance_one_physics_frame(self)

	assert_bool(_menu_up()).is_false()
	assert_int(_pending()).is_equal(0)
	assert_int(_canned_count()).is_equal(1)
	assert_int(_requests()).is_equal(2)

	await _fight_cycle()

	assert_int(_requests()).is_equal(3)
	assert_int(_canned_count()).is_equal(1)


func test_a_retry_that_is_never_answered_waits_on_its_live_slot_until_the_ttl() -> void:
	await _owed_offer_that_fell_back()
	await _fight_cycle()
	var second := TestSupport.live_offer_id(_arena.run_level_up, _host.actor_id)
	for _frame in 5:
		await TestSupport.advance_one_physics_frame(self)
	assert_int(_requests()).is_equal(2)
	assert_bool(_menu_up()).is_false()
	assert_int(_canned_count()).is_equal(1)
	assert_array(_log.matching("retry requested")).has_size(1)

	await _fight_cycle()

	assert_int(_requests()).is_equal(2)
	assert_array(_log.matching("retry requested")).has_size(1)
	(
		assert_array(_log.matching(SkillOfferGate.retry_waiting_log_line(_host.actor_id, second)))
		. has_size(1)
	)

	_back_date_request()
	await TestSupport.advance_one_physics_frame(self)
	await _fight_cycle()

	assert_int(_requests()).is_equal(3)
	assert_array(_log.matching("retry requested")).has_size(2)


func test_a_retry_menu_whose_grant_times_out_closes_silently_and_the_retry_goes_on() -> void:
	await _owed_offer_that_fell_back()
	await _fight_cycle()
	_deliver_candidates(TestSupport.live_offer_id(_arena.run_level_up, _host.actor_id))
	await TestSupport.advance_one_physics_frame(self)
	assert_bool(_menu_up()).is_true()
	_host._level_up_screen().choose("skill:undertow")
	var hp_before := _host.hp

	TestSupport.back_date_grant(_arena, _host.actor_id)
	await TestSupport.advance_one_physics_frame(self)

	assert_int(_canned_count()).is_equal(1)
	(
		assert_array(
			_log.matching(SkillOfferGate.suppressed_log_line(_host.actor_id, "grant_timeout"))
		)
		. has_size(1)
	)
	assert_bool(_menu_up()).is_false()
	assert_int(_pending()).is_equal(0)
	assert_bool(LevelUpPickHolds.holds_world(_arena.run_level_up)).is_false()
	assert_float(_host.hp).is_equal(hp_before)

	await _fight_cycle()

	assert_int(_requests()).is_equal(3)


func test_a_re_opened_retry_menu_that_times_out_listening_closes_silently_and_keeps_its_slot(
) -> void:
	await _owed_offer_that_fell_back()
	await _fight_cycle()
	_deliver_candidates(TestSupport.live_offer_id(_arena.run_level_up, _host.actor_id))
	await TestSupport.advance_one_physics_frame(self)
	assert_bool(_menu_up()).is_true()
	# A death closes the screen and keeps the pick; the respawn presents it again.
	_host._level_up_screen().close()
	_arena.run_level_up._present_level_up_screens()
	var third := TestSupport.live_offer_id(_arena.run_level_up, _host.actor_id)
	assert_str(third).is_not_empty()

	TestSupport.back_date_listening(_arena, _host.actor_id)
	await TestSupport.advance_one_physics_frame(self)

	assert_int(_canned_count()).is_equal(1)
	(
		assert_array(
			_log.matching(SkillOfferGate.suppressed_log_line(_host.actor_id, "listening_deadline"))
		)
		. has_size(1)
	)
	assert_int(_pending()).is_equal(0)
	assert_str(TestSupport.live_offer_id(_arena.run_level_up, _host.actor_id)).is_equal(third)

	var asked := _requests()
	await _fight_cycle()

	assert_int(_requests()).is_equal(asked)
	(
		assert_array(_log.matching(SkillOfferGate.retry_waiting_log_line(_host.actor_id, third)))
		. has_size(1)
	)


## The re-arm models #1140: a refresh that shows the offer consumed ends the
## retry, and the next due offer is a fresh owed offer that may show one canned.
func test_a_consume_ends_the_retry_and_the_next_owed_offer_may_show_one_canned_again() -> void:
	await _owed_offer_that_fell_back()

	_xp(0, 6)
	assert_bool(_gate()._owed.has(_host.actor_id)).is_false()
	assert_bool(_gate()._retry.has(_host.actor_id)).is_false()
	await _fight_cycle()
	assert_int(_requests()).is_equal(1)

	_xp(6, 6)
	await TestSupport.advance_one_physics_frame(self)
	assert_bool(_menu_up()).is_true()
	assert_int(_requests()).is_equal(2)
	TestSupport.back_date_listening(_arena, _host.actor_id)
	await TestSupport.advance_one_physics_frame(self)

	assert_int(_canned_count()).is_equal(2)


func test_a_higher_required_alone_also_ends_the_retry() -> void:
	await _owed_offer_that_fell_back()

	_xp(5, 6)

	assert_bool(_gate()._owed.has(_host.actor_id)).is_false()
	assert_bool(_gate()._retry.has(_host.actor_id)).is_false()
	var asked := _requests()
	await _fight_cycle()
	assert_int(_requests()).is_equal(asked)


func test_a_consume_while_a_retry_is_outstanding_leaves_its_answer_for_the_next_due_offer() -> void:
	await _owed_offer_that_fell_back()
	await _fight_cycle()
	var second := TestSupport.live_offer_id(_arena.run_level_up, _host.actor_id)

	_xp(0, 6)
	_deliver_candidates(second)
	for _frame in 3:
		await TestSupport.advance_one_physics_frame(self)

	assert_bool(_menu_up()).is_false()
	assert_dict(_offer_state()["late_offer"]).is_not_empty()

	_xp(6, 6)
	await TestSupport.advance_one_physics_frame(self)

	assert_bool(_menu_up()).is_true()
	assert_array(_host._level_up_screen()._buttons.keys()).contains(["skill:undertow"])
	assert_int(_requests()).is_equal(2)


## Pinned for the accepted behaviour in the plan: `required` also rises with the
## deepest floor, so a floor descent while an offer is owed re-offers it.
func test_a_floor_descent_that_raises_required_re_offers_the_owed_offer() -> void:
	await _owed_offer_that_fell_back()

	_xp(5, 7)

	assert_bool(_gate()._owed.has(_host.actor_id)).is_false()
	_xp(7, 7)
	assert_bool(_gate()._due.has(_host.actor_id)).is_true()
	assert_int(int(_gate()._owed[_host.actor_id]["required"])).is_equal(7)
	assert_bool(bool(_gate()._owed[_host.actor_id]["canned"])).is_false()


func test_growth_refreshes_and_a_hostile_that_stays_send_no_retry_request() -> void:
	await _owed_offer_that_fell_back()

	_xp(6, 5)
	_xp(7, 5)
	var enemy := LinkSupport.start_hostile_fight(self, _arena, _host)
	for _frame in 4:
		await TestSupport.advance_one_physics_frame(self)

	assert_int(_requests()).is_equal(1)

	LinkSupport.end_hostile_fight(enemy)
	await TestSupport.advance_one_physics_frame(self)

	assert_int(_requests()).is_equal(2)


func test_an_idle_protected_body_beside_a_hostile_is_still_in_combat_for_the_retry() -> void:
	await _owed_offer_that_fell_back()
	_host.turn_idle_protected = true
	var enemy := LinkSupport.start_hostile_fight(self, _arena, _host)
	for _frame in 3:
		await TestSupport.advance_one_physics_frame(self)

	assert_int(_requests()).is_equal(1)

	LinkSupport.end_hostile_fight(enemy)
	await TestSupport.advance_one_physics_frame(self)

	assert_int(_requests()).is_equal(2)


## The link must be inactive at presentation: `OracleLink.is_active()` is false only
## after `shutdown()`, so the offline case goes through `reset_oracle_link`.
func test_the_offline_canned_menu_is_the_one_canned_and_the_retry_waits_for_the_link() -> void:
	_xp(5, 5)
	var first := TestSupport.live_offer_id(_arena.run_level_up, _host.actor_id)
	LinkSupport.deliver_offer(_peer, {"offer_id": first, "candidates": [], "exhausted": true})
	assert_int(_requests()).is_equal(1)
	TestSupport.reset_oracle_link()

	await TestSupport.advance_one_physics_frame(self)

	assert_bool(_menu_up()).is_true()
	assert_int(_host._level_up_screen()._mode).is_equal(LevelUpScreen.Mode.CANNED)
	assert_int(_canned_count()).is_equal(0)
	assert_bool(bool(_gate()._owed[_host.actor_id]["canned"])).is_true()
	assert_bool(_gate()._retry.has(_host.actor_id)).is_true()
	_pick_canned()

	await _fight_cycle()

	assert_int(_requests()).is_equal(1)
	assert_array(_log.matching("retry requested")).is_empty()

	_peer = LinkSupport.StubPeer.new()
	OracleLink.peer_factory = func() -> Variant: return _peer
	LinkSupport.connect_oracle_link()
	await _fight_cycle()

	assert_int(_requests()).is_equal(1)
	assert_array(_log.matching("retry requested")).has_size(1)
	var retry_id := TestSupport.live_offer_id(_arena.run_level_up, _host.actor_id)
	LinkSupport.deliver_offer(_peer, {"offer_id": retry_id, "candidates": [], "exhausted": true})
	await TestSupport.advance_one_physics_frame(self)

	assert_bool(_menu_up()).is_false()
	assert_int(_canned_count()).is_equal(0)


func test_after_a_listening_deadline_the_first_request_stays_live_and_the_retry_waits_for_it(
) -> void:
	var first := await _owed_offer_that_fell_back(false)
	assert_str(TestSupport.live_offer_id(_arena.run_level_up, _host.actor_id)).is_equal(first)

	await _fight_cycle()

	assert_int(_requests()).is_equal(1)
	(
		assert_array(_log.matching(SkillOfferGate.retry_waiting_log_line(_host.actor_id, first)))
		. has_size(1)
	)
	assert_array(_log.matching("retry requested")).is_empty()
	assert_bool(_menu_up()).is_false()
	assert_int(_canned_count()).is_equal(1)

	await _fight_cycle()

	assert_int(_requests()).is_equal(1)
	(
		assert_array(_log.matching(SkillOfferGate.retry_waiting_log_line(_host.actor_id, first)))
		. has_size(2)
	)

	_back_date_request()
	await TestSupport.advance_one_physics_frame(self)
	await _fight_cycle()

	assert_int(_requests()).is_equal(2)
	assert_array(_log.matching("retry requested")).has_size(1)


func test_the_first_requests_late_answer_is_presented_at_the_next_combat_end() -> void:
	var first := await _owed_offer_that_fell_back(false)

	_deliver_candidates(first)
	for _frame in 3:
		await TestSupport.advance_one_physics_frame(self)

	assert_bool(_menu_up()).is_false()
	assert_int(_requests()).is_equal(1)
	assert_str(TestSupport.live_offer_id(_arena.run_level_up, _host.actor_id)).is_empty()

	await _fight_cycle()

	assert_bool(_menu_up()).is_true()
	assert_int(_pending()).is_equal(1)
	assert_int(_requests()).is_equal(1)
	assert_array(_log.matching("retry requested")).is_empty()
	assert_array(_log.matching("retry waiting")).is_empty()
	assert_int(_canned_count()).is_equal(1)
	assert_array(_log.matching(SkillOfferGate.promoted_log_line(_host.actor_id, 5, 5))).has_size(2)


func test_an_exhausted_late_answer_frees_the_slot_for_a_request_at_the_next_combat_end() -> void:
	var first := await _owed_offer_that_fell_back(false)

	LinkSupport.deliver_offer(_peer, {"offer_id": first, "candidates": [], "exhausted": true})
	await TestSupport.advance_one_physics_frame(self)

	assert_bool(_menu_up()).is_false()
	assert_str(TestSupport.live_offer_id(_arena.run_level_up, _host.actor_id)).is_empty()
	assert_dict(_offer_state()["late_offer"]).is_empty()

	await _fight_cycle()

	assert_int(_requests()).is_equal(2)
	assert_array(_log.matching("retry requested")).has_size(1)


func test_a_retry_answer_that_arrives_mid_fight_waits_for_the_hostile_to_go() -> void:
	await _owed_offer_that_fell_back()
	await _fight_cycle()
	var second := TestSupport.live_offer_id(_arena.run_level_up, _host.actor_id)
	var enemy := LinkSupport.start_hostile_fight(self, _arena, _host)
	await TestSupport.advance_one_physics_frame(self)

	_deliver_candidates(second)
	for _frame in 3:
		await TestSupport.advance_one_physics_frame(self)

	assert_bool(_menu_up()).is_false()
	assert_dict(_offer_state()["late_offer"]).is_not_empty()

	LinkSupport.end_hostile_fight(enemy)
	await TestSupport.advance_one_physics_frame(self)

	assert_bool(_menu_up()).is_true()
	assert_int(_requests()).is_equal(2)


func test_only_the_body_whose_offer_fell_back_retries() -> void:
	await _owed_offer_that_fell_back()

	await _fight_cycle()

	assert_int(_requests()).is_equal(2)
	assert_int(LinkSupport.offer_requests_for(_peer, _guest.actor_id)).is_equal(0)
	assert_bool(_gate()._retry.has(_guest.actor_id)).is_false()


func test_a_body_that_owes_a_pick_neither_steps_the_retry_nor_gets_a_second_pick() -> void:
	await _owed_offer_that_fell_back()
	TestSupport.owe_level_up(_arena, _host)

	await _fight_cycle()

	assert_int(_requests()).is_equal(1)
	assert_int(_pending()).is_equal(1)


func test_forgetting_the_body_and_a_new_run_erase_the_retry_and_leave_no_request_outstanding(
) -> void:
	await _owed_offer_that_fell_back()
	await _fight_cycle()
	var second := TestSupport.live_offer_id(_arena.run_level_up, _host.actor_id)
	assert_bool(OracleLink._offer_actors.has(second)).is_true()

	_arena.run_state.start_run(555)

	assert_bool(_gate()._owed.has(_host.actor_id)).is_false()
	assert_bool(_gate()._retry.has(_host.actor_id)).is_false()
	assert_bool(OracleLink._offer_actors.has(second)).is_false()
	assert_str(TestSupport.live_offer_id(_arena.run_level_up, _host.actor_id)).is_empty()

	_gate()._owed[_guest.actor_id] = {"required": 5, "canned": true}
	_gate()._retry[_guest.actor_id] = {"seen_combat": false, "window": false}

	_arena.run_level_up._forget_body(_guest.actor_id)

	assert_bool(_gate()._owed.has(_guest.actor_id)).is_false()
	assert_bool(_gate()._retry.has(_guest.actor_id)).is_false()


## A fallback for a body the gate never made owed changes nothing: every existing
## suite raises its pick this way.
func test_a_fallback_for_a_pick_raised_without_the_gate_shows_one_canned_and_opens_no_retry(
) -> void:
	TestSupport.open_level_up_on_link(self, _arena, _host)
	var first := TestSupport.live_offer_id(_arena.run_level_up, _host.actor_id)
	TestSupport.back_date_listening(_arena, _host.actor_id)
	await TestSupport.advance_one_physics_frame(self)

	assert_int(_canned_count()).is_equal(1)
	assert_bool(_gate()._owed.has(_host.actor_id)).is_false()
	assert_bool(_gate()._retry.has(_host.actor_id)).is_false()
	_pick_canned()
	LinkSupport.deliver_offer(_peer, {"offer_id": first, "candidates": [], "exhausted": true})
	var asked := _requests()

	await _fight_cycle()

	assert_int(_requests()).is_equal(asked)
	assert_array(_log.matching("retry")).is_empty()


func test_a_consume_while_the_oracle_menu_is_open_leaves_a_later_timeout_with_no_retry() -> void:
	_xp(5, 5)
	await TestSupport.advance_one_physics_frame(self)
	assert_bool(_menu_up()).is_true()
	var first := TestSupport.live_offer_id(_arena.run_level_up, _host.actor_id)

	_xp(0, 6)
	TestSupport.back_date_listening(_arena, _host.actor_id)
	await TestSupport.advance_one_physics_frame(self)

	assert_int(_canned_count()).is_equal(1)
	assert_bool(_gate()._retry.has(_host.actor_id)).is_false()
	_pick_canned()
	LinkSupport.deliver_offer(_peer, {"offer_id": first, "candidates": [], "exhausted": true})
	var asked := _requests()

	await _fight_cycle()

	assert_int(_requests()).is_equal(asked)


## The most common failure, the 60 s listening deadline: due, listening on the
## prefetched request, then back-dated to its deadline so the canned menu shows
## and is picked. The first request's slot is still live at this point (A4).
## `resolve_first` answers it `exhausted` with no menu listening, which frees the
## slot and shows and caches nothing. Returns the first request's id.
func _owed_offer_that_fell_back(resolve_first := true) -> String:
	_xp(5, 5)
	await TestSupport.advance_one_physics_frame(self)
	assert_bool(_menu_up()).is_true()
	var first := TestSupport.live_offer_id(_arena.run_level_up, _host.actor_id)
	assert_str(first).is_not_empty()
	TestSupport.back_date_listening(_arena, _host.actor_id)
	await TestSupport.advance_one_physics_frame(self)
	assert_int(_canned_count()).is_equal(1)
	_pick_canned()
	assert_int(_pending()).is_equal(0)
	assert_str(TestSupport.live_offer_id(_arena.run_level_up, _host.actor_id)).is_equal(first)
	if resolve_first:
		LinkSupport.deliver_offer(_peer, {"offer_id": first, "candidates": [], "exhausted": true})
		assert_str(TestSupport.live_offer_id(_arena.run_level_up, _host.actor_id)).is_empty()
		assert_int(_canned_count()).is_equal(1)
	return first


## One combat start and one combat end, each sampled by one physics frame.
func _fight_cycle() -> void:
	var enemy := LinkSupport.start_hostile_fight(self, _arena, _host)
	await TestSupport.advance_one_physics_frame(self)
	LinkSupport.end_hostile_fight(enemy)
	await TestSupport.advance_one_physics_frame(self)


func _deliver_candidates(offer_id: String) -> void:
	var frame := ContractFixtures.link_message_fixture(self, "valid", OFFER_FIXTURE)
	LinkSupport.deliver_offer(
		_peer,
		{"offer_id": offer_id, "candidates": frame["payload"]["candidates"], "exhausted": false}
	)


func _deliver_grant() -> void:
	var frame := ContractFixtures.link_message_fixture(self, "valid", GRANT_FIXTURE)
	frame["payload"]["actor"] = _host.actor_id
	frame["seq"] = _peer.sent.size() + 1
	LinkSupport.deliver_frame(_peer, frame)


func _back_date_request() -> void:
	_offer_state()["requested_at_ms"] = (
		Time.get_ticks_msec() - _arena.run_level_up._offer_ttl_ms - 1
	)


func _gate() -> SkillOfferGate:
	return _arena.run_level_up.skill_offers


func _offer_state() -> Dictionary:
	return _arena.run_level_up._offer_state[_host.actor_id]


func _xp(earned: int, required: int) -> void:
	LinkSupport.deliver_skill_xp_refresh(_peer, _host.actor_id, earned, required)


func _menu_up() -> bool:
	return _host._level_up_screen().is_open()


func _pending() -> int:
	return _arena.run_level_up.pending_for(_host.actor_id)


func _requests() -> int:
	OracleLink.poll(TestSupport.LINK_TICK)
	return LinkSupport.offer_requests_for(_peer, _host.actor_id)


func _canned_count() -> int:
	return _log.matching("canned fallback").size()


func _pick_canned() -> void:
	_arena.run_level_up._complete_level_up(_host, TestSupport.canned_ids(_arena)[0])
