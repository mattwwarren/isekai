extends GdUnitTestSuite

## When a skill offer is due, and when it is presented (RFC 0017 / 0019 B1, #1066).
## The oracle's refresh says `skill_xp {earned, required}`; `SkillOfferGate` turns
## that into one owed offer per body, waits for the body to be out of combat, then
## raises the existing pick and menu. The retry after a canned fallback (R16) is
## `test_skill_offer_retry.gd`; the cards are `test_skill_offer_cards.gd`.
##
## Oracle traffic goes through `LinkSupport.StubPeer`: no test here opens a real
## socket or reaches a model (D-LLM). `LinkSupport.deliver_skill_xp_refresh`
## delivers an `ack` covering the run's start first unless `cover` is false, so
## the stale-refresh guard (R13) lets the frame through.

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


func test_below_three_quarters_of_required_opens_nothing_and_asks_nothing() -> void:
	_xp(_host, 2, 5)
	await TestSupport.advance_one_physics_frame(self)

	assert_bool(_menu_up(_host)).is_false()
	assert_int(_requests(_host)).is_equal(0)
	assert_bool(_gate()._due.has(_host.actor_id)).is_false()


func test_three_of_four_prefetches_one_request_and_opens_no_menu() -> void:
	_xp(_host, 3, 4)
	await TestSupport.advance_one_physics_frame(self)

	var requests := LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_OFFER_REQUEST)
	assert_array(requests).has_size(1)
	assert_bool(requests[0]["payload"]["prefetch"]).is_true()
	assert_str(String(requests[0]["payload"]["actor"])).is_equal(_host.actor_id)
	assert_bool(_menu_up(_host)).is_false()
	assert_int(_arena.run_level_up.pending_for(_host.actor_id)).is_equal(0)


func test_due_out_of_combat_presents_on_the_next_frame_and_logs_it() -> void:
	_xp(_host, 4, 4)
	assert_bool(_menu_up(_host)).is_false()
	await TestSupport.advance_one_physics_frame(self)

	assert_bool(_menu_up(_host)).is_true()
	assert_int(_arena.run_level_up.pending_for(_host.actor_id)).is_equal(1)
	assert_array(_log.matching(SkillOfferGate.due_log_line(_host.actor_id, 4, 4))).has_size(1)
	assert_array(_log.matching(SkillOfferGate.promoted_log_line(_host.actor_id, 4, 4))).has_size(1)
	assert_bool(_gate()._due.has(_host.actor_id)).is_false()


func test_due_mid_fight_waits_without_holding_the_world_then_presents_when_the_hostile_is_gone(
) -> void:
	var enemy := LinkSupport.start_hostile_fight(self, _arena, _host)
	await TestSupport.advance_one_physics_frame(self)

	_xp(_host, 4, 4)
	for _frame in 3:
		await TestSupport.advance_one_physics_frame(self)

	assert_bool(_gate()._due.has(_host.actor_id)).is_true()
	assert_dict(_arena.run_state.level_ups_pending).is_empty()
	assert_bool(_menu_up(_host)).is_false()
	assert_bool(LevelUpPickHolds.holds_world(_arena.run_level_up)).is_false()
	(
		assert_array(_log.matching(SkillOfferGate.deferred_log_line(_host.actor_id, "combat")))
		. has_size(1)
	)

	LinkSupport.end_hostile_fight(enemy)
	await TestSupport.advance_one_physics_frame(self)

	assert_bool(_menu_up(_host)).is_true()
	assert_int(_arena.run_level_up.pending_for(_host.actor_id)).is_equal(1)
	assert_array(_log.matching(SkillOfferGate.promoted_log_line(_host.actor_id, 4, 4))).has_size(1)


## R8: an idle-protected body is not targetable, so `is_combat_for` reads false
## beside a live hostile; the gate asks `_opponent_within_reach` and still waits.
func test_an_idle_protected_body_beside_a_hostile_is_still_in_combat() -> void:
	var enemy := LinkSupport.start_hostile_fight(self, _arena, _host)
	_host.turn_idle_protected = true
	await TestSupport.advance_one_physics_frame(self)
	assert_bool(_arena.turn_controller.is_combat_for(_host)).is_false()

	_xp(_host, 4, 4)
	for _frame in 2:
		await TestSupport.advance_one_physics_frame(self)

	assert_bool(_menu_up(_host)).is_false()
	assert_bool(_gate()._due.has(_host.actor_id)).is_true()

	LinkSupport.end_hostile_fight(enemy)
	await TestSupport.advance_one_physics_frame(self)

	assert_bool(_menu_up(_host)).is_true()


func test_a_disabled_turn_clock_counts_as_clear() -> void:
	_arena.turn_controller.enabled = false
	var fight := TestSupport.make_combat_arena(_arena, _host)
	auto_free(fight["enemy"])

	assert_bool(SkillOfferGate.combat_clear(_arena, _host)).is_true()

	_arena.turn_controller.enabled = true

	assert_bool(SkillOfferGate.combat_clear(_arena, _host)).is_false()


func test_two_bodies_only_the_one_out_of_combat_is_presented() -> void:
	var enemy := LinkSupport.start_hostile_fight(self, _arena, _host)
	await TestSupport.advance_one_physics_frame(self)

	_xp(_host, 4, 4)
	_xp(_guest, 4, 4)
	await TestSupport.advance_one_physics_frame(self)

	assert_bool(_menu_up(_guest)).is_true()
	assert_bool(_menu_up(_host)).is_false()
	assert_bool(_gate()._due.has(_host.actor_id)).is_true()

	LinkSupport.end_hostile_fight(enemy)
	await TestSupport.advance_one_physics_frame(self)

	assert_bool(_menu_up(_host)).is_true()


func test_repeated_refreshes_at_or_over_required_raise_one_pick_only() -> void:
	_xp(_host, 4, 4)
	await TestSupport.advance_one_physics_frame(self)
	_xp(_host, 5, 4)
	_xp(_host, 6, 4)
	await TestSupport.advance_one_physics_frame(self)

	assert_int(_arena.run_level_up.pending_for(_host.actor_id)).is_equal(1)

	_pick_canned(_host)
	_xp(_host, 7, 4)
	await TestSupport.advance_one_physics_frame(self)

	assert_int(_arena.run_level_up.pending_for(_host.actor_id)).is_equal(0)
	assert_bool(_menu_up(_host)).is_false()


## The re-arm models #1140: a resolved offer consumes `earned -= required` and
## advances the offer ordinal, so the next refresh shows `earned` fallen and a
## higher `required`. No oracle is involved; the frames are modelled.
func test_a_refresh_that_shows_the_consume_rearms_the_body() -> void:
	_xp(_host, 5, 5)
	await TestSupport.advance_one_physics_frame(self)
	_pick_canned(_host)
	assert_int(_arena.run_level_up.pending_for(_host.actor_id)).is_equal(0)

	_xp(_host, 0, 6)
	assert_bool(_gate()._latched.has(_host.actor_id)).is_false()
	_xp(_host, 6, 6)
	await TestSupport.advance_one_physics_frame(self)

	assert_int(_arena.run_level_up.pending_for(_host.actor_id)).is_equal(1)
	assert_bool(_menu_up(_host)).is_true()


func test_a_carry_over_consume_that_stays_due_rearms_on_the_fall_in_earned() -> void:
	_xp(_host, 7, 5)
	assert_bool(_gate()._due.has(_host.actor_id)).is_true()
	_xp(_host, 2, 5)
	assert_bool(_gate()._latched.has(_host.actor_id)).is_false()
	assert_bool(_gate()._due.has(_host.actor_id)).is_false()
	_xp(_host, 12, 5)
	assert_bool(_gate()._due.has(_host.actor_id)).is_true()

	# Latched at 12; a fall to 7 that is still over the next `required`.
	_gate()._due.erase(_host.actor_id)
	_xp(_host, 7, 6)

	assert_bool(_gate()._due.has(_host.actor_id)).is_true()
	assert_int(int(_gate()._owed[_host.actor_id]["required"])).is_equal(6)


func test_a_repeat_or_a_rise_while_over_required_does_not_rearm_and_raises_the_baseline() -> void:
	_xp(_host, 12, 5)
	_gate()._due.erase(_host.actor_id)

	_xp(_host, 12, 5)
	_xp(_host, 13, 5)

	assert_bool(_gate()._due.has(_host.actor_id)).is_false()
	assert_int(int(_gate()._latched[_host.actor_id])).is_equal(13)
	assert_int(int(_gate()._owed[_host.actor_id]["required"])).is_equal(5)


## A consume with carry-over that leaves `required` unchanged is read off `earned`
## alone: it fell below the highest value seen since the latch.
func test_a_fall_in_earned_alone_rearms_even_when_still_over_an_unchanged_required() -> void:
	_xp(_host, 12, 5)
	_gate()._due.erase(_host.actor_id)

	_xp(_host, 7, 5)

	assert_bool(_gate()._due.has(_host.actor_id)).is_true()
	assert_int(int(_gate()._latched[_host.actor_id])).is_equal(7)


func test_the_baseline_ratchets_so_a_later_consume_reads_as_a_fall() -> void:
	_xp(_host, 5, 5)
	_gate()._due.erase(_host.actor_id)
	_xp(_host, 14, 5)

	_xp(_host, 9, 6)

	assert_bool(_gate()._due.has(_host.actor_id)).is_true()
	assert_int(int(_gate()._owed[_host.actor_id]["required"])).is_equal(6)


## The R16 stop rule: a higher `required` alone shows the offer consumed.
func test_a_higher_required_alone_rearms_even_when_earned_did_not_fall() -> void:
	_xp(_host, 5, 5)
	assert_bool(_gate()._owed.has(_host.actor_id)).is_true()

	_xp(_host, 5, 6)

	assert_bool(_gate()._owed.has(_host.actor_id)).is_false()
	assert_bool(_gate()._latched.has(_host.actor_id)).is_false()
	assert_bool(_gate()._due.has(_host.actor_id)).is_false()

	_xp(_host, 6, 6)

	assert_bool(_gate()._due.has(_host.actor_id)).is_true()
	assert_int(int(_gate()._owed[_host.actor_id]["required"])).is_equal(6)


func test_a_higher_required_with_earned_still_over_it_is_due_again_as_a_new_offer() -> void:
	_xp(_host, 7, 5)
	_gate()._due.erase(_host.actor_id)
	_gate()._owed[_host.actor_id]["canned"] = true

	_xp(_host, 7, 6)

	assert_bool(_gate()._due.has(_host.actor_id)).is_true()
	assert_int(int(_gate()._owed[_host.actor_id]["required"])).is_equal(6)
	assert_bool(bool(_gate()._owed[_host.actor_id]["canned"])).is_false()


## R6: a body that already owes a pick is never raised a second one.
func test_a_due_body_that_already_owes_a_pick_waits_and_presents_after_it_is_spent() -> void:
	TestSupport.owe_level_up(_arena, _host)

	_xp(_host, 4, 4)
	await TestSupport.advance_one_physics_frame(self)
	await TestSupport.advance_one_physics_frame(self)

	assert_int(_arena.run_level_up.pending_for(_host.actor_id)).is_equal(1)
	assert_bool(_gate()._due.has(_host.actor_id)).is_true()
	(
		assert_array(_log.matching(SkillOfferGate.deferred_log_line(_host.actor_id, "pick_owed")))
		. has_size(1)
	)

	_arena.run_level_up._spend_pending(_host.actor_id)
	await TestSupport.advance_one_physics_frame(self)

	assert_int(_arena.run_level_up.pending_for(_host.actor_id)).is_equal(1)
	assert_bool(_gate()._due.has(_host.actor_id)).is_false()


## R7: a latched body with no due offer never asks the oracle again from a refresh.
func test_growth_refreshes_after_the_offer_cost_no_further_requests() -> void:
	_xp(_host, 4, 4)
	await TestSupport.advance_one_physics_frame(self)
	var first_id := TestSupport.live_offer_id(_arena.run_level_up, _host.actor_id)
	LinkSupport.deliver_offer(_peer, {"offer_id": first_id, "candidates": [], "exhausted": true})
	await TestSupport.advance_one_physics_frame(self)
	_pick_canned(_host)
	var asked := _requests(_host)

	for earned in [5, 6, 7]:
		_xp(_host, earned, 4)
		await TestSupport.advance_one_physics_frame(self)

	assert_int(_requests(_host)).is_equal(asked)
	assert_int(asked).is_equal(1)


func test_a_refresh_older_than_the_runs_start_is_dropped_once_and_a_covered_one_is_taken() -> void:
	_arena.run_state.start_run(999)
	assert_int(OracleLink.buffer().acked_through()).is_less(OracleLink.buffer().last_seq())

	_xp(_host, 5, 5, false)
	_xp(_host, 5, 5, false)

	assert_bool(_gate()._due.has(_host.actor_id)).is_false()
	assert_bool(_gate()._skill_xp.has(_host.actor_id)).is_false()
	assert_array(_log.matching(SkillOfferGate.dropped_log_line(_host.actor_id, "stale"))).has_size(
		1
	)

	LinkSupport.cover_run_start(_peer)
	_xp(_host, 5, 5, false)

	assert_bool(_gate()._due.has(_host.actor_id)).is_true()


func test_the_first_refresh_after_the_cover_lifts_the_guard_whatever_its_earned() -> void:
	_arena.run_state.start_run(999)
	LinkSupport.cover_run_start(_peer)

	_xp(_host, 0, 5, false)

	assert_bool(_gate()._lifted.has(_host.actor_id)).is_true()
	assert_dict(_gate()._skill_xp[_host.actor_id]).is_equal({"earned": 0, "required": 5})

	_xp(_host, 5, 5, false)

	assert_bool(_gate()._due.has(_host.actor_id)).is_true()


func test_a_late_joiner_is_awaiting_until_the_cover_then_accepted() -> void:
	_arena.run_state.start_run(999)
	var late := TestSupport.add_player_to_arena(self, _arena, "player:late")
	late.global_position = Vector2(4000.0, 400.0)

	_xp(late, 3, 5, false)
	assert_bool(_gate()._skill_xp.has(late.actor_id)).is_false()
	LinkSupport.cover_run_start(_peer)
	_xp(late, 3, 5, false)

	assert_dict(_gate()._skill_xp[late.actor_id]).is_equal({"earned": 3, "required": 5})


func test_forgetting_a_body_clears_its_lifted_state_and_a_refresh_lifts_again_at_once() -> void:
	_xp(_host, 1, 5)
	assert_bool(_gate()._lifted.has(_host.actor_id)).is_true()

	_arena.run_level_up._forget_body(_host.actor_id)

	assert_bool(_gate()._lifted.has(_host.actor_id)).is_false()
	assert_bool(_gate()._skill_xp.has(_host.actor_id)).is_false()

	_xp(_host, 2, 5, false)

	assert_dict(_gate()._skill_xp[_host.actor_id]).is_equal({"earned": 2, "required": 5})


func test_with_no_link_the_guard_never_drops_a_refresh() -> void:
	TestSupport.reset_oracle_link()
	_arena.run_state.start_run(999)

	OracleLink.skill_xp_received.emit(_host.actor_id, {"earned": 4, "required": 4})

	assert_bool(_gate()._due.has(_host.actor_id)).is_true()
	assert_array(_log.matching("refresh dropped")).is_empty()


func test_a_rebuilt_link_is_a_new_epoch_and_lifts_the_guard() -> void:
	_arena.run_state.start_run(999)
	assert_int(OracleLink.buffer().last_seq()).is_greater_equal(1)
	TestSupport.reset_oracle_link()
	_peer = LinkSupport.StubPeer.new()
	OracleLink.peer_factory = func() -> Variant: return _peer
	LinkSupport.connect_oracle_link()
	assert_int(OracleLink.buffer().acked_through()).is_equal(0)

	_xp(_host, 4, 4, false)

	assert_bool(_gate()._due.has(_host.actor_id)).is_true()


func test_a_restart_that_enqueues_no_hello_still_marks_and_lifts_once_covered() -> void:
	_arena.run_state.start_run(999)
	LinkSupport.cover_run_start(_peer)
	var hellos := LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_HELLO).size()

	_arena.run_state.start_run(999)
	OracleLink.poll(TestSupport.LINK_TICK)

	assert_int(LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_HELLO).size()).is_equal(
		hellos
	)
	_xp(_host, 4, 4, false)

	assert_bool(_gate()._due.has(_host.actor_id)).is_true()


func test_a_refresh_for_an_unknown_actor_is_ignored_and_logged_once() -> void:
	_xp_for("player:nobody", 4, 4)
	_xp_for("player:nobody", 5, 4)

	assert_bool(_gate()._skill_xp.has("player:nobody")).is_false()
	assert_bool(_gate()._due.has("player:nobody")).is_false()
	(
		assert_array(
			_log.matching(SkillOfferGate.dropped_log_line("player:nobody", "unknown_actor"))
		)
		. has_size(1)
	)


func test_a_dead_or_downed_body_stays_due_and_presents_once_it_is_back() -> void:
	_host.is_dead = true
	_xp(_host, 4, 4)
	await TestSupport.advance_one_physics_frame(self)
	assert_bool(_menu_up(_host)).is_false()
	assert_bool(_gate()._due.has(_host.actor_id)).is_true()

	_host.is_dead = false
	_guest.is_downed = true
	_xp(_guest, 4, 4)
	await TestSupport.advance_one_physics_frame(self)

	assert_bool(_menu_up(_host)).is_true()
	assert_bool(_menu_up(_guest)).is_false()
	assert_bool(_gate()._due.has(_guest.actor_id)).is_true()

	_guest.is_downed = false
	await TestSupport.advance_one_physics_frame(self)

	assert_bool(_menu_up(_guest)).is_true()


func test_a_new_run_and_a_departing_body_clear_the_gates_state() -> void:
	_xp(_host, 4, 4)
	_xp(_guest, 4, 4)
	_gate()._retry[_host.actor_id] = {"seen_combat": false, "window": false}
	_gate()._retry[_guest.actor_id] = {"seen_combat": false, "window": false}

	_arena.run_level_up._forget_body(_guest.actor_id)

	for table: Dictionary in _gate_tables():
		assert_bool(table.has(_guest.actor_id)).is_false()
	assert_bool(_gate()._due.has(_host.actor_id)).is_true()

	_arena.run_state.start_run(31337)

	for table: Dictionary in _gate_tables():
		assert_dict(table).is_empty()


## The gate checks the link at presentation: a menu with no oracle is canned, and
## that menu is the owed offer's one canned (R16).
func test_a_link_that_drops_between_due_and_presentation_presents_the_canned_menu() -> void:
	var enemy := LinkSupport.start_hostile_fight(self, _arena, _host)
	await TestSupport.advance_one_physics_frame(self)
	_xp(_host, 4, 4)
	TestSupport.reset_oracle_link()
	LinkSupport.end_hostile_fight(enemy)

	await TestSupport.advance_one_physics_frame(self)

	assert_bool(_menu_up(_host)).is_true()
	assert_array(_host._level_up_screen()._buttons.keys()).contains(TestSupport.canned_ids(_arena))
	assert_bool(bool(_gate()._owed[_host.actor_id]["canned"])).is_true()
	assert_bool(_gate()._retry.has(_host.actor_id)).is_true()
	assert_array(_log.matching("canned fallback")).is_empty()


func test_the_skill_offer_log_lines_are_pinned() -> void:
	assert_str(SkillOfferGate.due_log_line("player:a", 5, 4)).is_equal(
		"skill-offer: player:a due earned=5 required=4"
	)
	assert_str(SkillOfferGate.deferred_log_line("player:a", "combat")).is_equal(
		"skill-offer: player:a deferred reason=combat"
	)
	assert_str(SkillOfferGate.promoted_log_line("player:a", 5, 4)).is_equal(
		"skill-offer: player:a presented earned=5 required=4"
	)
	assert_str(SkillOfferGate.dropped_log_line("player:a", "stale")).is_equal(
		"skill-offer: player:a refresh dropped reason=stale"
	)
	assert_str(SkillOfferGate.retry_log_line("player:a", 5, 4)).is_equal(
		"skill-offer: player:a retry requested earned=5 required=4"
	)
	assert_str(SkillOfferGate.retry_waiting_log_line("player:a", "offer:x:1")).is_equal(
		"skill-offer: player:a retry waiting on live offer offer:x:1"
	)
	assert_str(SkillOfferGate.suppressed_log_line("player:a", "grant_timeout")).is_equal(
		"skill-offer: player:a second canned menu suppressed reason=grant_timeout"
	)
	assert_str(SkillOfferGate.suppressed_log_line("player:a", "grant_timeout")).not_contains(
		"canned fallback"
	)


func _gate() -> SkillOfferGate:
	return _arena.run_level_up.skill_offers


func _gate_tables() -> Array:
	var gate := _gate()
	return [gate._skill_xp, gate._due, gate._latched, gate._lifted, gate._owed, gate._retry]


func _xp(player: PlayerActor, earned: int, required: int, cover := true) -> void:
	LinkSupport.deliver_skill_xp_refresh(_peer, player.actor_id, earned, required, cover)


func _xp_for(actor_id: String, earned: int, required: int) -> void:
	LinkSupport.deliver_skill_xp_refresh(_peer, actor_id, earned, required)


func _menu_up(player: PlayerActor) -> bool:
	return player._level_up_screen().is_open()


func _requests(player: PlayerActor) -> int:
	OracleLink.poll(TestSupport.LINK_TICK)
	return LinkSupport.offer_requests_for(_peer, player.actor_id)


func _pick_canned(player: PlayerActor) -> void:
	_arena.run_level_up._complete_level_up(player, TestSupport.canned_ids(_arena)[0])
