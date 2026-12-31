extends GdUnitTestSuite

# What a joining player's starting-skill prompt does when the host's answer is
# late, lost, repeated or meant for an earlier choice (#1319). The prompt is
# resolved from the host's run state on the same connection, never by choosing
# again for the player, and the host grants once whatever is delivered. The host
# side is the real `RunState` with only its answer held back.

const LEANING := "leaning:swift"
const UPGRADE := "quickstep"
const RITE := "skill:loan:borrowed-step"
const OTHER_RITE := "skill:loan:debt-collected"
const HOST_MESSAGE := "The host gave this reason."
const RUN_SEED := 4246
const SETTLE_FRAMES := 5
## A desktop layout for the click cases: a headless viewport is 64x64.
const VIEWPORT := Vector2(1152.0, 648.0)

var _net: NetLoopback
var _run: RunState
var _client_run: RunState
var _server_player: PlayerActor
var _client_player: PlayerActor
var _screen: OriginScreen
## Only the replacement case has one: a real `--server` host.
var _wipe: WipeLoopback
var _capture: TestSupport.LogCapture
## State checks a dropped `_send_state_check` was asked for.
var _checks := 0


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	GameBootstrap.suppress_intro = false
	_checks = 0
	_capture = TestSupport.start_log_capture()
	_net = NetLoopback.new(get_tree())


## The prompt hands each old panel to `queue_free`, which runs on an idle frame.
func after_test() -> void:
	await get_tree().process_frame
	await get_tree().process_frame
	TestSupport.stop_log_capture(_capture)
	if _wipe != null:
		_wipe.teardown()
		_wipe = null
	_net.teardown()
	EventSink.clear()
	SkillLedger.clear()
	GameBootstrap.suppress_intro = false
	TestSupport.assert_input_flag_clear(self)


# --- the wait ends -----------------------------------------------------------


## The assumption the rest rests on: a state reply asked for after a choice
## cannot overtake that choice's own answer. `embers` marks which came first.
func test_a_choice_reply_arrives_before_a_later_state_reply() -> void:
	if not await _join():
		return
	var host := _run as HeldReplyRunState
	host.commit = false
	host.hold = false
	var seen: Array[int] = []
	_client_run.changed.connect(func() -> void: seen.append(_client_run.embers))
	var before := _client_run.embers

	_pick(RITE)
	_client_run._request_run_state.rpc_id(1)
	await _net.pump_until(func() -> bool: return seen.size() >= 2)

	assert_array(seen).is_equal([before, before + 1])


func test_a_lost_reply_still_closes_the_prompt_from_the_run_state() -> void:
	if not await _join():
		return

	_pick(RITE)
	await _net.pump_until(func() -> bool: return not _screen.is_open())

	assert_bool(_screen.is_open()).is_false()
	_assert_granted_once()


## Also what shows the held double keeps the host's RPCs and wiring.
func test_a_delayed_acceptance_grants_once() -> void:
	if not await _join():
		return
	var host := _run as HeldReplyRunState

	_pick(RITE)
	await _net.pump_until(func() -> bool: return host.held.size() == 1)
	host.release_next()
	await _net.pump_until(func() -> bool: return not _screen.is_open())

	assert_bool(_screen.is_open()).is_false()
	_assert_granted_once()


func test_a_refusal_for_a_loan_no_longer_owed_closes_the_prompt() -> void:
	if not await _join(false):
		return
	_run.origin_pending_players.erase(_server_player.actor_id)

	_pick(RITE)
	await _net.pump_until(func() -> bool: return not _screen.is_open())

	assert_bool(_screen.is_open()).is_false()
	assert_array(SkillLedger.skills_for(_server_player.actor_id)).is_empty()


## In real time, so it is also the case that shows the screen's own frame drives
## the wait.
func test_an_unanswered_choice_is_offered_again_after_the_check() -> void:
	if not await _join():
		return
	(_run as HeldReplyRunState).commit = false

	_pick(RITE)
	assert_bool(_rites_enabled()).is_false()
	await await_millis(9000)
	await _net.pump_until(_rites_enabled)

	assert_bool(_rites_enabled()).is_true()
	assert_bool(_screen.is_open()).is_true()


# --- the clock ---------------------------------------------------------------


func test_the_check_is_sent_once_at_eight_seconds() -> void:
	if not await _join():
		return
	(_run as HeldReplyRunState).commit = false
	_drop_checks()
	_screen.tick_wait(60.0)
	assert_int(_checks).override_failure_message("nothing was sent yet").is_equal(0)

	_pick(RITE)
	_screen.tick_wait(7.9)
	assert_int(_checks).is_equal(0)
	assert_str(_status()).is_equal(OriginScreen.WAITING_TEXT)
	_screen.tick_wait(0.2)
	assert_int(_checks).is_equal(1)
	assert_str(_status()).is_equal(OriginScreen.CHECKING_TEXT)
	for _tick: int in 3:
		_screen.tick_wait(1.0)
	assert_int(_checks).is_equal(1)
	assert_bool(_rites_enabled()).is_false()


func test_a_snapshot_before_the_check_changes_nothing() -> void:
	if not await _join():
		return
	(_run as HeldReplyRunState).commit = false
	_drop_checks()

	_pick(RITE)
	await _held_replies(1)
	await _sync_state()

	assert_bool(_screen.is_open()).is_true()
	assert_bool(_rites_enabled()).is_false()
	assert_str(_status()).is_equal(OriginScreen.WAITING_TEXT)


## The second choice has a wait and a check of its own.
func test_a_second_choice_starts_its_own_wait() -> void:
	if not await _join():
		return
	(_run as HeldReplyRunState).commit = false
	_drop_checks()
	_pick(RITE)
	await _held_replies(1)
	_screen.tick_wait(OriginScreen.CHECK_AFTER_S + 1.0)
	await _sync_state()

	assert_bool(_screen.choose(OTHER_RITE)).is_true()
	await _held_replies(2)
	_screen.tick_wait(OriginScreen.CHECK_AFTER_S - 0.1)
	await _sync_state()
	assert_int(_checks).is_equal(1)
	assert_bool(_rites_enabled()).is_false()
	_screen.tick_wait(0.2)

	assert_int(_checks).is_equal(2)


func test_an_overdue_prompt_retries_without_choosing() -> void:
	if not await _join():
		return
	var host := _run as HeldReplyRunState
	host.commit = false
	_drop_checks()
	var peer_id := _net.client_api.get_unique_id()
	_pick(RITE)
	await _held_replies(1)
	assert_bool(_screen.retry_check()).is_false()

	_screen.tick_wait(OriginScreen.OVERDUE_AFTER_S - 0.1)
	assert_object(_retry_button()).is_null()
	_screen.tick_wait(0.2)
	assert_int(_checks).is_equal(1)
	_assert_overdue()
	assert_bool(_screen.choose(RITE)).is_false()
	assert_bool(_screen.back()).is_false()

	_retry_button().pressed.emit()
	assert_int(_checks).is_equal(2)
	assert_object(_retry_button()).is_null()
	assert_bool(_rites_enabled()).is_false()
	assert_str(_status()).is_equal(OriginScreen.CHECKING_TEXT)
	_press_key(KEY_0)
	assert_int(_checks).override_failure_message("one check at a time").is_equal(2)
	_screen.tick_wait(11.9)
	assert_object(_retry_button()).is_null()
	_screen.tick_wait(0.2)
	_assert_overdue()
	var button := _retry_button()
	_screen.tick_wait(1.0)
	assert_object(_retry_button()).override_failure_message("rebuilt every frame").is_same(button)

	var echo := TestSupport.key_event(KEY_0, true)
	echo.echo = true
	_screen._unhandled_input(echo)
	_press_key(KEY_1)
	assert_int(_checks).is_equal(2)
	assert_bool(get_viewport().is_input_handled()).is_false()
	_press_key(KEY_0)
	assert_int(_checks).is_equal(3)
	assert_bool(get_viewport().is_input_handled()).is_true()
	assert_object(_retry_button()).is_null()

	await _net.advance_frames(self, SETTLE_FRAMES)
	assert_int(host.held.size()).override_failure_message("a choice was sent again").is_equal(1)
	assert_int(_net.client_api.get_unique_id()).is_equal(peer_id)
	assert_object(_net.client_arena.actor_for_peer(peer_id)).is_same(_client_player)


func test_an_overdue_prompt_takes_a_late_run_state() -> void:
	if not await _join():
		return
	(_run as HeldReplyRunState).commit = false
	_drop_checks()
	_pick(RITE)
	_screen.tick_wait(OriginScreen.OVERDUE_AFTER_S)
	_assert_overdue()

	await _sync_state()

	assert_bool(_rites_enabled()).is_true()
	assert_object(_retry_button()).is_null()
	assert_str(_status()).is_equal(OriginScreen.OFFER_AGAIN_TEXT)


## A loan settled while its prompt is overdue, then owed again, starts clean.
func test_an_overdue_prompt_reopens_with_its_choices() -> void:
	if not await _join():
		return
	_drop_checks()
	_pick(RITE)
	_screen.tick_wait(OriginScreen.OVERDUE_AFTER_S)
	_assert_overdue()
	await _net.pump_until(func() -> bool: return not _screen.is_open())
	assert_bool(_screen.is_open()).is_false()

	_run._arm_origin_for_rebirth(_server_player)
	await _sync_state()
	await _net.pump_until(_prompt_open)

	assert_bool(_rites_enabled()).is_true()
	assert_object(_retry_button()).is_null()


## A late run state puts the rites back under a player about to retry: the key
## the screen named for that chooses none, after one press or between two.
func test_a_retry_key_never_chooses_a_rite() -> void:
	if not await _join():
		return
	var host := _run as HeldReplyRunState
	var key := await _overdue_prompt()

	await _sync_state()
	_press_key(key)
	await _assert_nothing_chosen(1)

	assert_bool(_screen.choose(OTHER_RITE)).is_true()
	await _held_replies(2)
	_screen.tick_wait(OriginScreen.OVERDUE_AFTER_S)
	_press_key(key)
	assert_bool(_screen._overdue).override_failure_message("the key did not retry").is_false()
	await _sync_state()
	_press_key(key)
	await _assert_nothing_chosen(2)

	host.commit = true
	_press_key(KEY_1)
	await _held_replies(3)
	_assert_granted_once()


## The same for a click or a tap where the retry button was, with a late refusal
## as what brings the rites back.
func test_a_retry_click_never_chooses_a_rite() -> void:
	if not await _join():
		return
	var host := _run as HeldReplyRunState
	_screen._fit_to(VIEWPORT)
	await _overdue_prompt()
	var at := _retry_button().get_global_rect().get_center()

	await _release()
	assert_bool(_rites_enabled()).is_true()
	assert_object(TouchModalTap.target(_screen, at)).is_null()
	_click(at)
	await _assert_nothing_chosen(0)

	assert_bool(_screen.choose(OTHER_RITE)).is_true()
	await _held_replies(1)
	_screen.tick_wait(OriginScreen.OVERDUE_AFTER_S)
	_click(at)
	assert_bool(_screen._overdue).override_failure_message("the click did not retry").is_false()
	await _sync_state()
	_click(at)
	await _assert_nothing_chosen(1)

	host.commit = true
	_click((_screen._buttons[RITE] as Button).get_global_rect().get_center())
	await _held_replies(2)
	_assert_granted_once()


## A dead transport is the connection's to report: the check is not sent on it.
func test_a_check_on_a_closed_connection_sends_nothing() -> void:
	if not await _join():
		return
	(_run as HeldReplyRunState).commit = false
	_pick(RITE)
	await _held_replies(1)
	_net.client_peer.close()

	await assert_error(func() -> void: _screen.tick_wait(OriginScreen.CHECK_AFTER_S)).is_success()


# --- refusals ----------------------------------------------------------------


func test_a_refusal_after_the_reoffer_keeps_its_message() -> void:
	if not await _join():
		return
	var host := _run as HeldReplyRunState
	host.commit = false
	_pick(RITE)
	await _held_replies(1)
	_screen.tick_wait(OriginScreen.CHECK_AFTER_S)
	await _net.pump_until(_rites_enabled)
	assert_str(_status()).is_equal(OriginScreen.OFFER_AGAIN_TEXT)

	host.held[0][3] = HOST_MESSAGE
	await _release()

	assert_bool(_rites_enabled()).is_true()
	assert_str(_status()).is_equal(HOST_MESSAGE)
	await _sync_state()
	(
		assert_str(_status())
		. override_failure_message("a later broadcast replaced the reason")
		. is_equal(HOST_MESSAGE)
	)


func test_a_refusal_after_a_sent_check_keeps_its_message() -> void:
	if not await _join():
		return
	var host := _run as HeldReplyRunState
	host.commit = false
	_drop_checks()
	_pick(RITE)
	await _held_replies(1)
	_screen.tick_wait(OriginScreen.CHECK_AFTER_S)

	host.held[0][3] = HOST_MESSAGE
	await _release()

	assert_bool(_rites_enabled()).is_true()
	assert_str(_status()).is_equal(HOST_MESSAGE)


## A refusal with no words still says something.
func test_a_refusal_without_a_message_has_one() -> void:
	if not await _join():
		return
	var host := _run as HeldReplyRunState
	host.commit = false
	_pick(RITE)
	await _held_replies(1)

	host.held[0][3] = ""
	await _release()

	assert_str(_status()).is_equal(OriginScreen.REFUSED_TEXT)


# --- old and repeated answers ------------------------------------------------


## The check's reply can be a broadcast sent before the host saw the choice, so
## the prompt can come back while that choice is still on its way.
func test_two_choices_in_flight_grant_once() -> void:
	if not await _join():
		return
	var host := _run as HeldReplyRunState
	_drop_checks()

	_pick(RITE)
	_screen.tick_wait(OriginScreen.CHECK_AFTER_S)
	_screen.reoffer_after_check()
	assert_bool(_screen.choose(OTHER_RITE)).is_true()
	await _held_replies(2)
	await _net.pump_until(func() -> bool: return not _screen.is_open())

	assert_array(host.held.map(func(reply: Array) -> bool: return reply[2])).is_equal([true, false])
	_assert_granted_once()
	await _release()
	await _release()
	assert_bool(_screen.is_open()).is_false()
	(
		assert_dict(_screen._buttons)
		. override_failure_message("a closed prompt was refilled")
		. is_empty()
	)
	assert_int(_screen._replies_owed).is_equal(0)
	assert_array(_capture.matching("origin: prompt closed by the host's run state")).has_size(1)
	_assert_granted_once()


func test_an_old_refusal_does_not_resolve_a_later_choice() -> void:
	if not await _join():
		return
	var host := _run as HeldReplyRunState
	host.commit = false
	await _pick_twice_unanswered()
	_screen.tick_wait(OriginScreen.CHECK_AFTER_S)

	await _release()
	assert_bool(_rites_enabled()).is_false()
	assert_str(_status()).is_equal(OriginScreen.CHECKING_TEXT)
	host.held[0][3] = HOST_MESSAGE
	await _release()

	assert_bool(_rites_enabled()).is_true()
	assert_str(_status()).is_equal(HOST_MESSAGE)


func test_an_old_acceptance_does_not_resolve_a_later_choice() -> void:
	if not await _join():
		return
	var host := _run as HeldReplyRunState
	host.commit = false
	await _pick_twice_unanswered()

	host.held[0][2] = true
	host.held[0][3] = ""
	await _release()
	assert_bool(_screen.is_open()).is_true()
	assert_bool(_rites_enabled()).is_false()
	_screen.tick_wait(OriginScreen.CHECK_AFTER_S)
	await _sync_state()

	assert_str(_status()).is_equal(OriginScreen.OFFER_AGAIN_TEXT)


## A choice nobody ever answers leaves the count one high. The later refusal is
## then shown at the next check instead of at once.
func test_a_lost_first_reply_does_not_wedge_the_prompt() -> void:
	if not await _join():
		return
	var host := _run as HeldReplyRunState
	host.commit = false
	await _pick_twice_unanswered()
	host.held.pop_front()
	host.held[0][3] = HOST_MESSAGE

	await _release()
	assert_bool(_rites_enabled()).is_false()
	_screen.tick_wait(OriginScreen.CHECK_AFTER_S)
	await _sync_state()
	assert_bool(_rites_enabled()).is_true()
	assert_str(_status()).is_equal(HOST_MESSAGE)

	host.commit = true
	assert_bool(_screen.choose(RITE)).is_true()
	await _net.pump_until(func() -> bool: return not _screen.is_open())
	assert_bool(_screen.is_open()).is_false()
	_assert_granted_once()


## The message goes with the choice it answered.
func test_a_held_message_is_not_shown_for_the_next_choice() -> void:
	if not await _join():
		return
	var host := _run as HeldReplyRunState
	host.commit = false
	await _pick_twice_unanswered()
	host.held[0][3] = HOST_MESSAGE
	await _release()
	_screen.tick_wait(OriginScreen.CHECK_AFTER_S)
	await _sync_state()
	assert_str(_status()).is_equal(HOST_MESSAGE)

	assert_bool(_screen.choose(RITE)).is_true()
	_screen.tick_wait(OriginScreen.CHECK_AFTER_S)
	await _sync_state()

	assert_str(_status()).is_equal(OriginScreen.OFFER_AGAIN_TEXT)


func test_a_reopened_loan_ignores_an_earlier_reply() -> void:
	if not await _join():
		return
	var host := _run as HeldReplyRunState
	await _take_and_owe_again()
	host.commit = false
	_pick(OTHER_RITE)
	await _held_replies(2)

	await _release()

	assert_bool(_screen.is_open()).is_true()
	assert_bool(_rites_enabled()).is_false()
	assert_int(_screen._replies_owed).is_equal(1)


## The same old answer while the player is between the two halves.
func test_an_earlier_acceptance_does_not_restart_a_reopened_loan() -> void:
	if not await _join():
		return
	await _take_and_owe_again()
	assert_bool(_screen.choose(LEANING)).is_true()

	await _release()
	await _net.advance_frames(self, SETTLE_FRAMES)

	assert_bool(_screen.is_open()).is_true()
	assert_int(_screen._step).is_equal(OriginScreen.Step.RITE)


## The loan was taken and is owed again before the answer went out: this prompt
## is over, and the next one starts from the leaning.
func test_an_acceptance_ends_its_prompt_when_a_loan_is_owed_again() -> void:
	if not await _join():
		return
	var host := _run as HeldReplyRunState
	host.commit = false
	_pick(RITE)
	await _held_replies(1)

	host.held[0][2] = true
	await _release()
	await _net.pump_until(_rites_enabled)

	assert_bool(_rites_enabled()).is_true()
	assert_int(_screen._step).is_equal(OriginScreen.Step.LEANING)


func test_a_repeated_result_resolves_once() -> void:
	if not await _join():
		return
	var host := _run as HeldReplyRunState
	host.commit = false
	_pick(RITE)
	await _held_replies(1)
	await _release(2)
	assert_bool(_rites_enabled()).is_true()
	assert_int(_screen._replies_owed).is_equal(0)

	host.commit = true
	assert_bool(_screen.choose(OTHER_RITE)).is_true()
	await _held_replies(1)
	await _release(2)

	assert_bool(_screen.is_open()).is_false()
	assert_int(_screen._replies_owed).is_equal(0)
	_assert_granted_once(OTHER_RITE)


func test_a_repeated_request_grants_once() -> void:
	if not await _join():
		return
	var host := _run as HeldReplyRunState
	var actor_id := _client_player.actor_id

	_client_run._request_origin_choice.rpc_id(1, actor_id, LEANING, RITE)
	_client_run._request_origin_choice.rpc_id(1, actor_id, LEANING, RITE)
	_client_run._request_origin_choice.rpc_id(1, actor_id, LEANING, OTHER_RITE)
	await _held_replies(3)

	(
		assert_array(host.held.map(func(reply: Array) -> bool: return reply[2]))
		. is_equal([true, false, false])
	)
	_assert_granted_once()


# --- somebody else's answer --------------------------------------------------


func test_an_answer_for_another_character_is_ignored() -> void:
	if not await _join():
		return
	var host := _run as HeldReplyRunState
	host.commit = false
	_drop_checks()
	_pick(RITE)
	await _held_replies(1)

	host.held[0][1] = "player:somebody-else"
	host.held[0][2] = true
	var deliver := func() -> void:
		host.release_next()
		await _sync_state()
	await assert_error(deliver).is_push_warning(
		"origin: an answer arrived for a character this client does not have"
	)

	assert_bool(_screen.is_open()).is_true()
	assert_bool(_rites_enabled()).is_false()
	assert_int(_screen._replies_owed).is_equal(1)


## A real departure and a real join on a `--server` host: the replacement has
## another peer id and is owed its own loan, and nothing sent for the body before
## it can answer that.
func test_a_replaced_body_ignores_the_old_reply() -> void:
	_wipe = WipeLoopback.new(get_tree())
	_run = _wipe.boot(self, PackedStringArray(["--server"])).run_state
	_run.set_script(HeldReplyRunState)
	_run.start_run(RUN_SEED, false, true)
	var host := _run as HeldReplyRunState
	var old_peer := await _wipe.join_with_body(0)
	if not await _adopt_wipe_client(0):
		return
	var old_actor := _client_player.actor_id
	_pick(RITE)
	await _held_replies(1)
	await _wipe.leave(0)
	var new_peer := await _wipe.join_with_body(1)
	if not await _adopt_wipe_client(1):
		return
	assert_int(new_peer).is_not_equal(old_peer)
	assert_bool(_run._origin_pending_for(_server_player)).is_true()

	_drop_checks()
	host.commit = false
	_pick(OTHER_RITE)
	await _held_replies(2)
	host.release_next()
	var state := _run.snapshot()
	_run._receive_origin_result.rpc_id(new_peer, new_peer, old_actor, true, "", state)
	_run._receive_origin_result.rpc_id(new_peer, new_peer, old_actor, false, HOST_MESSAGE, state)
	_run._receive_origin_result.rpc_id(new_peer, old_peer, _client_player.actor_id, true, "", state)
	await _sync_state()

	assert_bool(_screen.is_open()).is_true()
	assert_bool(_rites_enabled()).is_false()
	assert_str(_status()).is_equal(OriginScreen.WAITING_TEXT)
	assert_int(_screen._replies_owed).is_equal(1)

	await _release()
	assert_bool(_rites_enabled()).is_true()
	host.held.clear()
	host.commit = true
	assert_bool(_screen.choose(OTHER_RITE)).is_true()
	await _wipe.pump_until(func() -> bool: return not _screen.is_open())
	assert_bool(_screen.is_open()).is_false()
	assert_array(SkillLedger.skills_for(_server_player.actor_id)).has_size(1)
	# The departed player's upgrade is the run's and stays, as before.
	assert_int(int(_run.upgrade_levels.get(UPGRADE, 0))).is_equal(2)


# --- the trace ---------------------------------------------------------------


## Receipt is logged before the request is judged, and the outcome after.
func test_the_host_logs_a_request_and_what_became_of_it() -> void:
	if not await _join():
		return
	var peer_id := _client_player.owner_peer_id
	var received := "origin: request from peer %d for " % peer_id

	var forged := "player:\nforged" + "x".repeat(60)
	_client_run._request_origin_choice.rpc_id(1, forged, LEANING, RITE)
	_client_run._request_origin_choice.rpc_id(1, _client_player.actor_id, LEANING, RITE)
	_client_run._request_origin_choice.rpc_id(1, _client_player.actor_id, LEANING, RITE)
	await _held_replies(3)

	(
		assert_array(Array(_capture.matching("peer %d" % peer_id)).filter(_is_host_trace))
		. is_equal(
			[
				received + forged.left(32).c_escape(),
				"origin: peer %d refused, not its character" % peer_id,
				received + _client_player.actor_id,
				"origin: peer %d accepted" % peer_id,
				received + _client_player.actor_id,
				"origin: peer %d refused" % peer_id,
			]
		)
	)


# --- steps -------------------------------------------------------------------


## A joined client whose prompt is open and whose startup state request has been
## answered. False once the join has already failed the case.
func _join(double := true) -> bool:
	_run = _net.server_arena.run_state
	if double:
		_run.set_script(HeldReplyRunState)
	_client_run = _net.client_arena.run_state
	_run.start_run(RUN_SEED, false, true)
	var players := await _net.joined_players(self)
	if players.is_empty():
		return false
	_server_player = players["server"]
	_client_player = players["client"]
	await _net.pump_until(_prompt_open)
	assert_bool(_prompt_open()).override_failure_message("the prompt never opened").is_true()
	if not _prompt_open():
		return false
	_screen = _client_player._origin_screen()
	await _net.advance_frames(self, SETTLE_FRAMES)
	return true


func _prompt_open() -> bool:
	var screen := _client_player._origin_screen()
	return screen != null and screen.is_open()


## Both halves, as a player at the keys gives them.
func _pick(rite_id: String) -> void:
	assert_bool(_screen.choose(LEANING)).is_true()
	assert_bool(_screen.choose(rite_id)).is_true()


func _is_host_trace(line: String) -> bool:
	return line.begins_with("origin: request") or line.begins_with("origin: peer")


## Stops the screen's own clock and counts its checks instead of sending them.
func _drop_checks() -> void:
	_screen.set_process(false)
	_screen._send_state_check = func() -> void: _checks += 1


func _held_replies(count: int) -> void:
	var host := _run as HeldReplyRunState
	await _net.pump_until(func() -> bool: return host.held.size() >= count)
	assert_int(host.held.size()).is_equal(count)


## One ordinary run-state broadcast, delivered. `embers` is the marker.
func _sync_state() -> void:
	_run.embers += 1
	_run._arena()._sync_run_state_to(_server_player)
	await _marker_landed()


## The oldest held answer, delivered `times` over.
func _release(times := 1) -> void:
	_run.embers += 1
	(_run as HeldReplyRunState).release_next(times)
	await _marker_landed()


func _marker_landed() -> void:
	await _net.pump_until(func() -> bool: return _client_run.embers == _run.embers)
	assert_int(_client_run.embers).is_equal(_run.embers)
	await _net.advance_frames(self, SETTLE_FRAMES)


## Two choices sent, the first put back by a check, and neither answered.
func _pick_twice_unanswered() -> void:
	_drop_checks()
	_pick(RITE)
	await _held_replies(1)
	_screen.tick_wait(OriginScreen.CHECK_AFTER_S)
	await _sync_state()
	assert_bool(_screen.choose(OTHER_RITE)).is_true()
	await _held_replies(2)


## A loan taken with its answer still held, then owed again: the prompt is open
## and that answer is still to come.
func _take_and_owe_again() -> void:
	_drop_checks()
	_pick(RITE)
	await _held_replies(1)
	await _net.pump_until(func() -> bool: return not _screen.is_open())
	assert_bool(_screen.is_open()).is_false()
	assert_bool(_run._arm_origin_for_rebirth(_server_player)).is_true()
	await _sync_state()
	await _net.pump_until(_prompt_open)
	assert_bool(_screen.is_open()).is_true()


func _adopt_wipe_client(client: int) -> bool:
	_client_run = _wipe.arena(client).run_state
	_client_player = _wipe.body(client)
	_server_player = _run._arena().actor_for_peer(_wipe.peer_id(client)) as PlayerActor
	assert_object(_client_player).is_not_null()
	if _client_player == null:
		return false
	await _wipe.pump_until(_prompt_open)
	assert_bool(_prompt_open()).override_failure_message("the prompt never opened").is_true()
	_screen = _client_player._origin_screen()
	return _prompt_open()


## A rite chosen and left unanswered until overdue. Returns the key the screen
## then names for the retry.
func _overdue_prompt() -> Key:
	(_run as HeldReplyRunState).commit = false
	_drop_checks()
	_pick(RITE)
	await _held_replies(1)
	_screen.tick_wait(OriginScreen.OVERDUE_AFTER_S)
	_assert_overdue()
	var hints := _screen.find_children("*", "Label", true, false).filter(
		func(label: Label) -> bool: return label.text.begins_with("Press ")
	)
	assert_array(hints).has_size(1)
	var named := (hints[0] as Label).text.trim_prefix("Press ").get_slice(",", 0)
	return OS.find_keycode_from_string(named)


func _press_key(key: Key) -> void:
	_screen._unhandled_input(TestSupport.key_event(key, true))


## A click or a tap at `at`. Headless Godot delivers no GUI pointer event, so
## this is the touch layer's own hit test: the button drawn there is pressed.
func _click(at: Vector2) -> void:
	TouchModalTap.handle(_screen, at)


## The host has been sent no further choice, and the rites wait for one.
func _assert_nothing_chosen(held: int) -> void:
	await _net.advance_frames(self, SETTLE_FRAMES)
	assert_int((_run as HeldReplyRunState).held.size()).is_equal(held)
	assert_bool(_rites_enabled()).is_true()


func _status() -> String:
	return _screen._status_label.text


func _retry_button() -> Button:
	return _screen.find_child("RetryCheck", true, false) as Button


## The status and one live button, with no choice left on show.
func _assert_overdue() -> void:
	assert_str(_status()).is_equal(OriginScreen.OVERDUE_TEXT)
	var buttons := _screen.find_children("*", "Button", true, false)
	assert_array(buttons).is_equal([_retry_button()])
	assert_bool(_retry_button().disabled).is_false()
	var lines := _screen.find_children("*", "Label", true, false).map(
		func(label: Label) -> String: return label.text
	)
	assert_array(lines).contains(["Press 0, or click."])


func _rites_enabled() -> bool:
	if not _screen.is_open() or _screen._buttons.is_empty():
		return false
	return _screen._buttons.values().all(func(button: Button) -> bool: return not button.disabled)


func _assert_granted_once(rite_id := RITE) -> void:
	var held := SkillLedger.skills_for(_server_player.actor_id)
	assert_array(held).has_size(1)
	if held.size() == 1:
		assert_str(String(held[0]["id"])).is_equal(rite_id)
	assert_int(int(_run.upgrade_levels.get(UPGRADE, 0))).is_equal(1)
	assert_bool(_run._origin_pending_for(_server_player)).is_false()


## The host's RunState with its answer to a loan held, lost or repeated.
class HeldReplyRunState:
	extends RunState

	## False: the choice is not taken.
	var commit := true
	## False: the answer is sent, then `embers` is bumped to mark later snapshots.
	var hold := true
	var held: Array = []

	func choose_origin(player: PlayerActor, leaning_id: String, rite_id: String) -> bool:
		return commit and super(player, leaning_id, rite_id)

	func _send_origin_result(
		peer_id: int, actor_id: String, accepted: bool, message: String
	) -> void:
		if hold:
			held.append([peer_id, actor_id, accepted, message])
			return
		super(peer_id, actor_id, accepted, message)
		embers += 1

	## Sends the oldest held answer, with the run state as it is now.
	func release_next(times := 1) -> void:
		var reply: Array = held.pop_front()
		for _time: int in times:
			super._send_origin_result(reply[0], reply[1], reply[2], reply[3])
