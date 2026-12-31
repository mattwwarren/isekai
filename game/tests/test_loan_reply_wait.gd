extends GdUnitTestSuite

# What a joining player's starting-skill prompt does when the host's answer is
# late, lost, repeated or meant for an earlier choice (#1319). The prompt is
# resolved from the host's run state on the same connection, never by choosing
# again for the player, and the host grants once whatever is delivered. The host
# side is the real `RunState` with only its answer held back.

const LEANING := "leaning:swift"
const UPGRADE := "quickstep"
const RITE := "skill:loan:borrowed-step"
const RUN_SEED := 4246
const SETTLE_FRAMES := 5

var _net: NetLoopback
var _run: RunState
var _client_run: RunState
var _server_player: PlayerActor
var _client_player: PlayerActor
var _screen: OriginScreen


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	GameBootstrap.suppress_intro = false
	_net = NetLoopback.new(get_tree())


## The prompt hands each old panel to `queue_free`, which runs on an idle frame.
func after_test() -> void:
	await get_tree().process_frame
	await get_tree().process_frame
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
