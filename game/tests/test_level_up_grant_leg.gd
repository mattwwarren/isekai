extends GdUnitTestSuite

## The leg between `offer_choice` and the grant (#142, #610): a grant that never
## lands falls back to the canned upgrades without wiping an unrelated prefetch,
## a grant that lands late is reconciled through `run_state`, and a repeat or
## empty-id choice cannot open or refresh the wait.
##
## Oracle traffic goes through `LinkSupport.StubPeer`: no test here opens a real
## socket or reaches a model (D-LLM).
##
## The listening, offer and grant deadlines stay on the wall clock on purpose:
## each bounds a round trip to the oracle rather than deciding anything in play
## (D-AUTH; `RunLevelUp`'s `# wall-clock: round-trip (D-AUTH)` marks), so these
## cases back-date the wall-clock stamps `RunLevelUp` writes rather than moving
## the timeline clock.

const TICK := 1.0 / 60.0

var _arena: Arena
var _peer: LinkSupport.StubPeer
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


func after_test() -> void:
	# Removed first: the engine holds the logger until then, so a leaked one would
	# record the next suite's output.
	TestSupport.stop_log_capture(_log)
	# Mode changes detach `LevelUpScreen` panels with `queue_free`; flush them so
	# the run reports no orphans (see `test_level_up_offers.gd`).
	await get_tree().process_frame
	TestSupport.reset_oracle_link()
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func test_offer_grant_timeout_falls_back_to_canned() -> void:
	LinkSupport.connect_oracle_link()
	var player := TestSupport.add_player_to_arena(self, _arena, "player:grant-timeout")
	player.hp = 5.0
	player.mana_component.current = 0.0
	player.body_component.current = 0.0
	TestSupport.open_level_up_on_link(self, _arena, player)
	var candidate := TestSupport.make_skill({"id": "skill:never-granted"})
	LinkSupport.deliver_offer(
		_peer,
		{
			"offer_id": TestSupport.live_offer_id(_arena.run_level_up, player.actor_id),
			"candidates": [candidate]
		}
	)
	var screen := _screen(player)
	assert_bool(screen.choose("skill:never-granted")).is_true()

	TestSupport.back_date_grant(_arena, player.actor_id)
	await TestSupport.advance_one_physics_frame(self)

	var canned_ids := TestSupport.canned_ids(_arena)
	(
		assert_array(screen._buttons.keys())
		. override_failure_message("a grant that never lands must still let the player level up")
		. contains(canned_ids)
	)
	assert_bool((screen._buttons[canned_ids[0]] as Button).disabled).is_false()
	assert_bool(_arena.run_level_up._awaiting_oracle_grant.has(player.actor_id)).is_false()
	assert_bool(_arena.run_level_up._offer_state.has(player.actor_id)).is_true()
	(
		assert_str(
			String(
				(_arena.run_level_up._offer_state[player.actor_id] as Dictionary).get(
					"presented_offer_id", "not-empty"
				)
			)
		)
		. is_empty()
	)
	var fallbacks := _log.matching("canned fallback")
	assert_array(fallbacks).has_size(1)
	assert_str(fallbacks[0]).contains(player.actor_id)
	assert_str(fallbacks[0]).contains("reason=grant_timeout")
	(
		assert_str(fallbacks[0])
		. override_failure_message("the answer was shown, so no LISTENING wait ended here")
		. contains("elapsed_ms=none")
	)
	(
		assert_array(_log.matching("falling back to canned"))
		. override_failure_message("the old grant-timeout print is folded into the fallback line")
		. is_empty()
	)

	assert_bool(screen.choose(canned_ids[0])).is_true()

	assert_int(_arena.run_level_up.pending_for(player.actor_id)).is_equal(0)
	assert_float(player.hp).is_equal_approx(player.hp_max, 0.001)
	assert_float(player.mana_component.current).is_equal_approx(0.0, 0.001)
	assert_float(player.body_component.current).is_equal_approx(0.0, 0.001)


## The grant timeout must only clear the offer it was guarding, never the
## actor's whole `_offer_state` entry — an independently in-flight prefetch
## (A4) that legitimately fired into the freed slot has to survive it, and
## `OracleLink` must not lose that prefetch's own bookkeeping either.
func test_offer_grant_timeout_preserves_unrelated_prefetch() -> void:
	LinkSupport.connect_oracle_link()
	var player := TestSupport.add_player_to_arena(self, _arena, "player:grant-timeout-prefetch")
	TestSupport.open_level_up_on_link(self, _arena, player)
	var offer_id := TestSupport.live_offer_id(_arena.run_level_up, player.actor_id)
	var candidate := TestSupport.make_skill({"id": "skill:never-granted"})
	LinkSupport.deliver_offer(_peer, {"offer_id": offer_id, "candidates": [candidate]})
	var screen := _screen(player)
	assert_bool(screen.choose("skill:never-granted")).is_true()

	# A next-level prefetch that legitimately fired into the now-free slot
	# (A4) while the pick above is still awaiting its grant.
	_arena.run_level_up._maybe_prefetch_offer(player.actor_id, 2)
	var prefetch_id := String(
		(_arena.run_level_up._offer_state[player.actor_id] as Dictionary).get("offer_id", "")
	)

	TestSupport.back_date_grant(_arena, player.actor_id)
	await TestSupport.advance_one_physics_frame(self)

	assert_bool(_arena.run_level_up._awaiting_oracle_grant.has(player.actor_id)).is_false()
	var surviving_state: Dictionary = _arena.run_level_up._offer_state.get(player.actor_id, {})
	(
		assert_bool(_arena.run_level_up._offer_state.has(player.actor_id))
		. override_failure_message("a grant timeout must not wipe an actor's whole offer entry")
		. is_true()
	)
	assert_str(String(surviving_state.get("presented_offer_id", "not-empty"))).is_empty()
	(
		assert_str(String(surviving_state.get("offer_id", "")))
		. override_failure_message(
			"the unrelated in-flight prefetch must survive the grant timeout"
		)
		. is_equal(prefetch_id)
	)
	(
		assert_bool(OracleLink._offer_actors.has(prefetch_id))
		. override_failure_message("the prefetch must not leak out of OracleLink's own bookkeeping")
		. is_true()
	)


## A late `grant` frame for the timed-out skill must not be silently absorbed
## into `SkillLedger` with no trace: it has to reconcile through the same
## completion path a timely grant takes, so `run_state` never drifts from what
## the ledger actually holds (#142 cycle 5).
func test_late_grant_after_timeout_is_reconciled() -> void:
	LinkSupport.connect_oracle_link()
	var player := TestSupport.add_player_to_arena(self, _arena, "player:late-grant")
	player.hp = 5.0
	player.mana_component.current = 0.0
	player.body_component.current = 0.0
	TestSupport.open_level_up_on_link(self, _arena, player)
	var candidate := TestSupport.make_skill({"id": "skill:late-grant"})
	LinkSupport.deliver_offer(
		_peer,
		{
			"offer_id": TestSupport.live_offer_id(_arena.run_level_up, player.actor_id),
			"candidates": [candidate]
		}
	)
	var screen := _screen(player)
	assert_bool(screen.choose("skill:late-grant")).is_true()

	TestSupport.back_date_grant(_arena, player.actor_id)
	await TestSupport.advance_one_physics_frame(self)

	var canned_ids := TestSupport.canned_ids(_arena)
	assert_bool(screen.choose(canned_ids[0])).is_true()
	assert_int(_arena.run_level_up.pending_for(player.actor_id)).is_equal(0)

	monitor_signals(_arena.run_state, false)

	# The oracle's answer finally lands, well after the timeout gave up on it.
	assert_bool(SkillLedger.apply_grant(player.actor_id, candidate)).is_true()

	await (
		assert_signal(_arena.run_state)
		. override_failure_message(
			"a late grant must reconcile through run_state, not vanish into the ledger silently"
		)
		. is_emitted("changed")
	)
	await assert_signal(_arena.run_state).is_emitted("build_changed")
	(
		assert_int(_arena.run_level_up.pending_for(player.actor_id))
		. override_failure_message("a late grant must not push the body's owed picks below zero")
		. is_equal(0)
	)
	(
		assert_str(
			String(
				(_arena.run_level_up._offer_state[player.actor_id] as Dictionary).get(
					"late_grant_skill_id", "not-empty"
				)
			)
		)
		. is_empty()
	)


## #610: a grant wait is stamped once per leg. The choice handler is `any_peer`,
## so a repeat send of the same offer must not refresh the 20 s bound it is
## waiting on, or a peer could hold its own pick out of the owed-pick window.
func test_a_repeat_choice_cannot_keep_the_grant_leg_alive() -> void:
	LinkSupport.connect_oracle_link()
	var player := TestSupport.add_player_to_arena(self, _arena, "player:repeat-choice")
	TestSupport.open_level_up_on_link(self, _arena, player)
	var offer_id := TestSupport.live_offer_id(_arena.run_level_up, player.actor_id)
	var candidate := TestSupport.make_skill({"id": "skill:x"})
	LinkSupport.deliver_offer(_peer, {"offer_id": offer_id, "candidates": [candidate]})
	var level_up := _arena.run_level_up

	level_up._request_oracle_offer_choice(player.actor_id, offer_id, "skill:x")
	OracleLink.poll(TICK)
	assert_array(LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_OFFER_CHOICE)).has_size(1)
	TestSupport.back_date_grant(_arena, player.actor_id)
	var stamped := int(level_up._awaiting_oracle_grant[player.actor_id]["requested_at_ms"])

	level_up._request_oracle_offer_choice(player.actor_id, offer_id, "skill:x")
	OracleLink.poll(TICK)

	(
		assert_int(int(level_up._awaiting_oracle_grant[player.actor_id]["requested_at_ms"]))
		. override_failure_message("a repeat choice refreshed the grant wait it is bounded by")
		. is_equal(stamped)
	)
	assert_array(LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_OFFER_CHOICE)).has_size(1)

	await TestSupport.advance_one_physics_frame(self)

	assert_bool(level_up._awaiting_oracle_grant.has(player.actor_id)).is_false()
	assert_int(_screen(player)._mode).is_equal(LevelUpScreen.Mode.CANNED)
	assert_str(String(level_up._offer_state[player.actor_id]["presented_offer_id"])).is_empty()
	level_up._request_oracle_offer_choice(player.actor_id, offer_id, "skill:x")
	(
		assert_bool(level_up._awaiting_oracle_grant.has(player.actor_id))
		. override_failure_message("a choice of candidates no longer on screen opened a grant wait")
		. is_false()
	)


## #610: an empty offer id names no presented offer, even while a listening
## menu's own `presented_offer_id` happens to be empty too.
func test_an_empty_offer_id_choice_is_refused() -> void:
	LinkSupport.connect_oracle_link()
	var player := TestSupport.add_player_to_arena(self, _arena, "player:forged-choice")
	TestSupport.open_level_up_on_link(self, _arena, player)
	assert_int(_screen(player)._mode).is_equal(LevelUpScreen.Mode.LISTENING)

	_arena.run_level_up._request_oracle_offer_choice(player.actor_id, "", "skill:forged")
	OracleLink.poll(TICK)

	assert_bool(_arena.run_level_up._awaiting_oracle_grant.has(player.actor_id)).is_false()
	assert_array(LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_OFFER_CHOICE)).is_empty()


func _screen(player: PlayerActor) -> LevelUpScreen:
	return player._level_up_screen()


## An entry pick is bounded like an offer (the model call starts after the pick),
## while a candidate pick keeps the 20 s bound.
func test_entry_grant_deadline_outlives_the_model_timeout() -> void:
	assert_int(RunLevelUp.ENTRY_GRANT_TIMEOUT_MS).is_greater(300_000)
	assert_int(RunLevelUp.ENTRY_GRANT_TIMEOUT_MS).is_equal(RunLevelUp.OFFER_TTL_MS)
	assert_int(RunLevelUp.ENTRY_GRANT_TIMEOUT_MS).is_greater(RunLevelUp.GRANT_TIMEOUT_MS)


func test_grant_deadline_follows_the_pick_kind() -> void:
	assert_int(RunLevelUp.grant_timeout_ms({})).is_equal(RunLevelUp.GRANT_TIMEOUT_MS)
	assert_int(RunLevelUp.grant_timeout_ms({"entry": {}})).is_equal(RunLevelUp.GRANT_TIMEOUT_MS)
	(
		assert_int(
			RunLevelUp.grant_timeout_ms({"entry": {"kind": "evolve", "ids": ["skill:tide-step"]}})
		)
		. is_equal(RunLevelUp.ENTRY_GRANT_TIMEOUT_MS)
	)
