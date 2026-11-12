extends GdUnitTestSuite

## `FullRunBot._handle_level_up()` must click from what the level-up screen is
## actually showing, never from the canned `RunUpgrades.UPGRADE_DEFS` pool alone — the
## bot-side half of the contract `test_level_up_offers.gd` already pins for a
## human's click through the screen itself (#298).
##
## Every test drives `OracleLink` through the peer-factory seam against
## `LinkSupport.StubPeer`, exactly as `test_level_up_offers.gd` does: no test
## here opens a real socket or reaches a model (D-LLM).

const TICK := 1.0 / 60.0

var _arena: Arena
var _peer: LinkSupport.StubPeer


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_peer = LinkSupport.StubPeer.new()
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
	LinkSupport.connect_oracle_link()
	var player := TestSupport.add_player_to_arena(self, _arena, "player:listening")
	var bot := _add_bot(player)
	TestSupport.open_level_up_on_link(self, _arena, player)

	var handled := bot._handle_level_up()

	(
		assert_bool(handled)
		. override_failure_message("nothing to click yet is still a handled frame, not a stall")
		. is_true()
	)
	(
		assert_array(LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_OFFER_CHOICE))
		. override_failure_message("a LISTENING screen has no buttons; the bot must not guess one")
		. is_empty()
	)
	assert_int(_arena.run_level_up.pending_for(player.actor_id)).is_equal(1)
	assert_int(bot._level_ups).is_equal(0)


func test_handle_level_up_still_uses_the_canned_pool_offline() -> void:
	var player := TestSupport.add_player_to_arena(self, _arena, "player:offline")
	var bot := _add_bot(player)
	TestSupport.open_level_up_on_link(self, _arena, player)

	assert_bool(OracleLink.is_active()).is_false()
	var handled := bot._handle_level_up()

	assert_bool(handled).is_true()
	(
		assert_int(_arena.run_level_up.pending_for(player.actor_id))
		. override_failure_message(
			"the offline fallback must still resolve the level-up immediately"
		)
		. is_equal(0)
	)
	assert_int(bot._level_ups).is_equal(1)


func test_handle_level_up_accepts_the_oracles_offered_candidate() -> void:
	LinkSupport.connect_oracle_link()
	var player := TestSupport.add_player_to_arena(self, _arena, "player:accept")
	var bot := _add_bot(player)
	TestSupport.open_level_up_on_link(self, _arena, player)
	var offer_id := TestSupport.live_offer_id(_arena.run_level_up, player.actor_id)
	var candidate := TestSupport.make_skill({"id": "skill:taken"})
	LinkSupport.deliver_offer(_peer, {"offer_id": offer_id, "candidates": [candidate]})

	var handled := bot._handle_level_up()
	OracleLink.poll(TICK)

	assert_bool(handled).is_true()
	var choices := LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_OFFER_CHOICE)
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
		assert_int(_arena.run_level_up.pending_for(player.actor_id))
		. override_failure_message("the menu closes on the grant, never on the click")
		. is_equal(1)
	)

	assert_bool(SkillLedger.apply_grant(player.actor_id, candidate)).is_true()

	assert_int(_arena.run_level_up.pending_for(player.actor_id)).is_equal(0)
	assert_int(bot._level_ups).is_equal(1)
	assert_array(bot._upgrades).contains(["skill:taken"])


## `bot._arena` is set directly rather than left for `_prepare_frame()` to
## discover, the same reach-into-private-state precedent the rest of this
## suite's helpers already follow -- no frame advances between this and the
## `_handle_level_up()` call under test, so `_physics_process()` never runs to set it
## itself.
func _add_bot(player: PlayerActor) -> FullRunBot:
	var bot: FullRunBot = auto_free(FullRunBot.new())
	bot.actor = player
	bot.quit_on_finish = false
	add_child(bot)
	bot._arena = _arena
	return bot


## RFC 0015 B6: the policy never picks an evolve or fuse entry, whatever the menu
## order, and an entry-only menu has no pick (the bot takes its canned escape).
func test_policy_never_picks_an_entry() -> void:
	var entry: Dictionary = LevelUpEntries.merge([], {"evolve": ["skill:riptide"]})[0]
	var candidate := {"id": "skill:tide", "cost_points": 0, "cost_embers": 0, "category": ""}
	assert_str(FullRunPolicy.preferred_choice([entry, candidate], 0, 0)).is_equal("skill:tide")
	assert_str(FullRunPolicy.preferred_choice([candidate, entry], 0, 0)).is_equal("skill:tide")
	assert_str(FullRunPolicy.preferred_choice([entry], 0, 0)).is_empty()


func test_entries_only_bot_fallback_clears_the_old_entry_authorization() -> void:
	LinkSupport.connect_oracle_link()
	var player := TestSupport.add_player_to_arena(self, _arena, "player:entry-only")
	var bot := _add_bot(player)
	TestSupport.open_level_up_on_link(self, _arena, player)
	var offer_id := TestSupport.live_offer_id(_arena.run_level_up, player.actor_id)
	(
		LinkSupport
		. deliver_offer(
			_peer,
			{
				"offer_id": offer_id,
				"candidates": [],
				ContractLinkChecks.OFFER_EVOLVE_FIELD: ["skill:riptide"],
			}
		)
	)

	assert_bool(bot._handle_level_up()).is_true()
	var state: Dictionary = _arena.run_level_up._offer_state[player.actor_id]
	assert_str(String(state.get("presented_offer_id", ""))).is_empty()
	assert_dict(state.get("presented_entries", {})).is_equal({})

	_arena.run_level_up._request_oracle_entry_choice(
		player.actor_id, offer_id, LevelUpEntries.KIND_EVOLVE, ["skill:riptide"]
	)
	assert_array(LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_OFFER_CHOICE)).is_empty()
	assert_bool(_arena.run_level_up._awaiting_oracle_grant.has(player.actor_id)).is_false()
