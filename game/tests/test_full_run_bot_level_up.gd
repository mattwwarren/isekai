extends GdUnitTestSuite

## `FullRunBot._handle_level_up()` must click from what the level-up screen is
## actually showing, never from the canned `UPGRADE_DEFS` pool alone — the
## bot-side half of the contract `test_level_up_offers.gd` already pins for a
## human's click through the screen itself (#298).
##
## Every test drives `OracleLink` through the peer-factory seam against
## `TestSupport.StubPeer`, exactly as `test_level_up_offers.gd` does: no test
## here opens a real socket or reaches a model (D-LLM).

const ORACLE_URL := "http://oracle.invalid:8000"
const WORLD := "world-1"
const TICK := 1.0 / 60.0

var _arena: Arena
var _peer: TestSupport.StubPeer


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_peer = TestSupport.StubPeer.new()
	OracleLink.peer_factory = func() -> Variant: return _peer
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena.run_state.start_run(12345)


func after_test() -> void:
	# Mirrors test_level_up_offers.gd's teardown: LevelUpScreen._rebuild()
	# detaches the previous panel with remove_child/queue_free, so the mode
	# changes this suite drives leave a subtree alive-but-detached until the
	# free queue flushes.
	await get_tree().process_frame
	TestSupport.reset_oracle_link()
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func test_handle_level_up_waits_during_listening() -> void:
	_connect()
	var player := _add_player("player:listening")
	var bot := _add_bot(player)
	_open_level_up(player)

	var handled := bot._handle_level_up()

	(
		assert_bool(handled)
		. override_failure_message("nothing to click yet is still a handled frame, not a stall")
		. is_true()
	)
	(
		assert_array(_sent_of_type("offer_choice"))
		. override_failure_message("a LISTENING screen has no buttons; the bot must not guess one")
		. is_empty()
	)
	assert_int(_arena.run_state.pending_level_ups).is_equal(1)
	assert_int(bot._level_ups).is_equal(0)


func test_handle_level_up_still_uses_the_canned_pool_offline() -> void:
	var player := _add_player("player:offline")
	var bot := _add_bot(player)
	_open_level_up(player)

	assert_bool(OracleLink.is_active()).is_false()
	var handled := bot._handle_level_up()

	assert_bool(handled).is_true()
	(
		assert_int(_arena.run_state.pending_level_ups)
		. override_failure_message(
			"the offline fallback must still resolve the level-up immediately"
		)
		. is_equal(0)
	)
	assert_int(bot._level_ups).is_equal(1)


func test_handle_level_up_accepts_the_oracles_offered_candidate() -> void:
	_connect()
	var player := _add_player("player:accept")
	var bot := _add_bot(player)
	_open_level_up(player)
	var offer_id := _live_offer_id(player.actor_id)
	var candidate := TestSupport.make_skill({"id": "skill:taken"})
	_deliver_offer({"offer_id": offer_id, "candidates": [candidate]})

	var handled := bot._handle_level_up()
	OracleLink.poll(TICK)

	assert_bool(handled).is_true()
	var choices := _sent_of_type("offer_choice")
	(
		assert_int(choices.size())
		. override_failure_message(
			"the bot must click the oracle's own candidate id, not a canned one it isn't showing"
		)
		. is_equal(1)
	)
	if choices.size() == 1:
		var payload: Dictionary = choices[0]["payload"]
		assert_str(String(payload["offer_id"])).is_equal(offer_id)
		assert_str(String(payload["skill_id"])).is_equal("skill:taken")
	(
		assert_int(_arena.run_state.pending_level_ups)
		. override_failure_message("the menu closes on the grant, never on the click")
		. is_equal(1)
	)

	assert_bool(SkillLedger.apply_grant(player.actor_id, candidate)).is_true()

	assert_int(_arena.run_state.pending_level_ups).is_equal(0)
	assert_int(bot._level_ups).is_equal(1)
	assert_array(bot._upgrades).contains(["skill:taken"])


func _connect() -> void:
	OracleLink.configure(ORACLE_URL, WORLD, "")
	OracleLink.poll(TICK)


func _add_player(actor_id: String) -> PlayerActor:
	var player: PlayerActor = auto_free(TestSupport.make_player(actor_id))
	_arena.actors.add_child(player, true)
	return player


## `bot._arena` is set directly rather than left for `_prepare_frame()` to
## discover, the same reach-into-private-state precedent the rest of this
## suite's helpers already follow -- no frame advances between this and the
## `_handle_level_up()` call under test, so `_process()` never runs to set it
## itself.
func _add_bot(player: PlayerActor) -> FullRunBot:
	var bot: FullRunBot = auto_free(FullRunBot.new())
	bot.actor = player
	bot.quit_on_finish = false
	add_child(bot)
	bot._arena = _arena
	return bot


## One pending level-up, presented -- the same two steps
## `_record_hostile_defeat` performs once XP has crossed a threshold.
func _open_level_up(player: PlayerActor) -> void:
	_arena.run_state.pending_level_ups = 1
	_arena.run_level_up._present_level_up_screens()
	OracleLink.poll(TICK)
	assert_bool(player._level_up_screen() != null).is_true()


func _deliver_offer(overrides: Dictionary) -> void:
	_peer.deliver(
		{
			"type": "offer",
			"seq": _peer.sent.size() + 1,
			"payload": TestSupport.make_offer_frame(overrides)
		}
	)
	OracleLink.poll(TICK)


func _sent_of_type(type_name: String) -> Array:
	var frames: Array = []
	for frame: Dictionary in _peer.sent:
		if String(frame["type"]) == type_name:
			frames.append(frame)
	return frames


func _live_offer_id(actor_id: String) -> String:
	var state: Dictionary = _arena.run_level_up._offer_state.get(actor_id, {})
	return String(state.get("offer_id", ""))
