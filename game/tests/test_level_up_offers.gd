extends GdUnitTestSuite

## The level-up menu asks the oracle what this player has earned, and falls back
## to the canned `UPGRADE_DEFS` only when there is no answer (#142).
##
## Every test drives `OracleLink` through the peer-factory seam against
## `LinkSupport.StubPeer`, exactly as `test_oracle_link.gd` does: no test here
## opens a real socket or reaches a model (D-LLM).
##
## The listening, offer and grant deadlines stay on the wall clock on purpose:
## each bounds a round trip to the oracle rather than deciding anything in play
## (D-AUTH; `RunLevelUp`'s `# wall-clock: round-trip (D-AUTH)` marks), so these
## cases back-date the wall-clock stamps `RunLevelUp` writes rather than moving
## the timeline clock.

const TICK := 1.0 / 60.0
const LISTENING_PHRASE := "oracle is naming what you have been doing"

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
	# `LevelUpScreen._rebuild()` detaches the previous panel with `remove_child`
	# and `queue_free`, so every mode change this suite drives leaves a subtree
	# alive-but-detached until the free queue flushes. These tests change mode
	# several times inside one frame, so without the flush the run reports orphan
	# nodes and exits 101 with every case passing.
	await get_tree().process_frame
	TestSupport.reset_oracle_link()
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


func test_prefetch_fires_at_75_percent_xp() -> void:
	LinkSupport.connect_oracle_link()
	var player := TestSupport.add_player_to_arena(self, _arena, "player:prefetch")

	_arena.run_state.add_experience(50)
	OracleLink.poll(TICK)

	(
		assert_array(LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_OFFER_REQUEST))
		. override_failure_message("half a level is not close enough to spend a request on")
		. is_empty()
	)

	_arena.run_state.add_experience(25)
	OracleLink.poll(TICK)

	var requests := LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_OFFER_REQUEST)
	assert_array(requests).has_size(1)
	var payload: Dictionary = requests[0]["payload"]
	assert_str(String(payload["actor"])).is_equal(player.actor_id)
	assert_int(int(payload["level"])).is_equal(1)
	(
		assert_bool(bool(payload["prefetch"]))
		. override_failure_message("a request sent before the menu opens is a prefetch")
		. is_true()
	)


func test_offer_present_at_level_up_shows_candidates() -> void:
	LinkSupport.connect_oracle_link()
	var player := TestSupport.add_player_to_arena(self, _arena, "player:candidates")
	TestSupport.open_level_up_on_link(self, _arena, player)
	var offer_id := TestSupport.live_offer_id(_arena.run_level_up, player.actor_id)
	var simple := TestSupport.make_skill({"id": "skill:simple", "name": "Tide Step"})
	var chained := (
		TestSupport
		. make_skill(
			{
				"id": "skill:chained",
				"name": "Undertow",
				"effects": [{"form": "chain", "from": "dodge", "to": "strike", "window_ms": 400}],
			}
		)
	)

	LinkSupport.deliver_offer(_peer, {"offer_id": offer_id, "candidates": [simple, chained]})

	(
		assert_bool(OracleLink._offer_actors.has(offer_id))
		. override_failure_message(
			"presentation must release the wire correlation, not hold it until the pick"
		)
		. is_false()
	)

	var screen := _screen(player)
	assert_array(screen._buttons.keys()).contains(["skill:simple", "skill:chained"])
	# The expected phrasings are stated here rather than read back out of
	# `EffectsSummary`, so this suite is a second reading of the Effect grammar
	# instead of an echo of the renderer.
	assert_str(_button_text(screen, "skill:simple")).contains("Tide Step")
	assert_str(_button_text(screen, "skill:simple")).contains("verb.dodge.cooldown_turns +1")
	assert_str(_button_text(screen, "skill:chained")).contains("Undertow")
	assert_str(_button_text(screen, "skill:chained")).contains(
		"dodge chains into strike within 400ms"
	)


## #660: a `last_verbs` condition used to reach the button as a raw list dump
## (`[["strike", "strike", "strike"]]`). The button reads a sequence instead,
## inside the one wrapper pair `_choice_text` adds.
func test_oracle_button_for_a_bare_last_verbs_leaf_shows_a_sequence() -> void:
	LinkSupport.connect_oracle_link()
	var player := TestSupport.add_player_to_arena(self, _arena, "player:sequence")
	TestSupport.open_level_up_on_link(self, _arena, player)
	var offer_id := TestSupport.live_offer_id(_arena.run_level_up, player.actor_id)
	var skill := TestSupport.make_skill({"id": "skill:sequence", "effects": [_sequence_effect()]})

	LinkSupport.deliver_offer(_peer, {"offer_id": offer_id, "candidates": [skill]})

	var text := _button_text(_screen(player), "skill:sequence")
	assert_str(text).contains("strike > strike > strike")
	assert_str(text).not_contains("[[")
	assert_str(text).not_contains('"')
	assert_str(text).not_contains("{")
	assert_str(text).not_contains("<null>")
	(
		assert_int(text.count("["))
		. override_failure_message("only the wrapper's own bracket pair may remain: %s" % text)
		. is_equal(1)
	)


func test_oracle_buttons_grow_to_fit_a_280_char_flavor() -> void:
	LinkSupport.connect_oracle_link()
	var player := TestSupport.add_player_to_arena(self, _arena, "player:long-flavor")
	TestSupport.open_level_up_on_link(self, _arena, player)
	var offer_id := TestSupport.live_offer_id(_arena.run_level_up, player.actor_id)
	var screen := _screen(player)
	_fit_screen(screen, Vector2(1152.0, 648.0))

	_deliver_three_candidates(offer_id)

	# Distinct ids are the point: `_buttons` is keyed by id, so a shared id would
	# collapse the trio into one button and the assertions below would test one.
	assert_int(screen._buttons.size()).is_equal(3)
	var short := screen._buttons["skill:short"] as Button
	var long_a := screen._buttons["skill:long_a"] as Button
	var long_b := screen._buttons["skill:long_b"] as Button
	assert_float(short.size.y).is_equal(44.0)
	assert_float(long_a.size.y).is_greater(44.0)
	assert_float(long_b.size.y).is_greater(44.0)

	var previous: Button = null
	for button: Button in [short, long_a, long_b]:
		if previous != null:
			(
				assert_float(button.position.y)
				. override_failure_message("choice buttons overlap")
				. is_greater_equal(previous.position.y + previous.size.y)
			)
		previous = button

	var panel := screen.get_node("Panel") as ColorRect
	var hint := screen.get_node("Panel/Hint") as Label
	var lowest_bottom := long_b.position.y + long_b.size.y
	assert_float(panel.size.y).is_greater(LevelUpScreen.PANEL_SIZE.y)
	assert_float(lowest_bottom).is_less_equal(panel.size.y)
	assert_float(hint.position.y).is_greater_equal(lowest_bottom)
	assert_float(hint.position.y + hint.size.y).is_less_equal(panel.size.y)
	assert_float(panel.position.y).is_greater_equal(0.0)
	assert_float(panel.position.y + panel.size.y * panel.scale.y).is_less_equal(
		screen.size.y + 0.001
	)


func test_grown_oracle_panel_is_shrunk_to_a_short_viewport() -> void:
	LinkSupport.connect_oracle_link()
	var player := TestSupport.add_player_to_arena(self, _arena, "player:short-window")
	TestSupport.open_level_up_on_link(self, _arena, player)
	var offer_id := TestSupport.live_offer_id(_arena.run_level_up, player.actor_id)
	var screen := _screen(player)
	_fit_screen(screen, Vector2(1152.0, 400.0))

	_deliver_three_candidates(offer_id)

	var panel := screen.get_node("Panel") as ColorRect
	var hint := screen.get_node("Panel/Hint") as Label
	assert_float(panel.size.y).is_greater(LevelUpScreen.PANEL_SIZE.y)
	var expected := LevelUpScreen.fit_scale(
		screen.size, panel.size, UIScale.factor_for_viewport(screen.size)
	)
	assert_float(panel.scale.x).is_less(1.0)
	assert_float(panel.scale.x).is_equal_approx(expected, 0.001)
	assert_float(panel.scale.x).is_equal_approx(400.0 / panel.size.y, 0.001)
	assert_float(panel.size.y * panel.scale.y).is_less_equal(screen.size.y + 0.001)
	assert_float(panel.position.y).is_greater_equal(-0.001)
	var hint_bottom := panel.position.y + (hint.position.y + hint.size.y) * panel.scale.y
	assert_float(hint_bottom).is_less_equal(screen.size.y + 0.001)


func test_canned_buttons_keep_the_fixed_44px_row() -> void:
	var player := TestSupport.add_player_to_arena(self, _arena, "player:canned-row")
	TestSupport.open_level_up_on_link(self, _arena, player)
	var screen := _screen(player)
	_fit_screen(screen, Vector2(1152.0, 648.0))

	var panel := screen.get_node("Panel") as ColorRect
	var hint := screen.get_node("Panel/Hint") as Label
	assert_array(screen._buttons.keys()).contains(TestSupport.canned_ids(_arena))
	var previous: Button = null
	for button: Button in screen._buttons.values():
		assert_float(button.size.y).is_equal(44.0)
		if previous != null:
			assert_float(button.position.y - previous.position.y).is_equal(50.0)
		previous = button
	assert_vector(panel.size).is_equal(LevelUpScreen.PANEL_SIZE)
	assert_float(hint.position.y).is_equal(LevelUpScreen.PANEL_SIZE.y - 34.0)
	assert_vector(panel.scale).is_equal(Vector2.ONE * UIScale.factor_for_viewport(screen.size))


## R7: only a panel that actually grew is clamped to the viewport height. The
## canned panel keeps the width-only scale it always had, even where that
## overflows a window shorter than the panel; that is outside this ticket.
func test_canned_panel_is_not_shrunk_on_a_short_viewport() -> void:
	var player := TestSupport.add_player_to_arena(self, _arena, "player:canned-short")
	TestSupport.open_level_up_on_link(self, _arena, player)
	var screen := _screen(player)

	_fit_screen(screen, Vector2(1152.0, 300.0))

	_assert_unclamped_panel(screen)


func test_listening_panel_is_not_shrunk_on_a_short_viewport() -> void:
	LinkSupport.connect_oracle_link()
	var player := TestSupport.add_player_to_arena(self, _arena, "player:listening-short")
	TestSupport.open_level_up_on_link(self, _arena, player)
	var screen := _screen(player)
	assert_int(screen._mode).is_equal(LevelUpScreen.Mode.LISTENING)

	_fit_screen(screen, Vector2(1152.0, 300.0))

	_assert_unclamped_panel(screen)


## 72 chars a line, 22 px a line plus 14 px of padding, never below the 44 px
## canned row. An estimate on purpose: headless TextServer is not a measurement.
func test_choice_height_estimate_counts_wrapped_and_explicit_lines() -> void:
	assert_float(LevelUpScreen.choice_height("")).is_equal(44.0)
	assert_float(LevelUpScreen.choice_height("a".repeat(72))).is_equal(44.0)
	assert_float(LevelUpScreen.choice_height("a".repeat(73))).is_equal(58.0)
	assert_float(LevelUpScreen.choice_height("a\nb")).is_equal(58.0)
	assert_float(LevelUpScreen.choice_height("a".repeat(72) + "\n" + "b")).is_equal(58.0)
	assert_float(LevelUpScreen.choice_height("a".repeat(432))).is_equal(146.0)


func test_fit_scale_leaves_a_panel_that_fits_alone() -> void:
	var panel := Vector2(760.0, 350.0)
	assert_float(LevelUpScreen.fit_scale(Vector2(1152.0, 648.0), panel, 1.0)).is_equal(1.0)
	assert_float(LevelUpScreen.fit_scale(Vector2(2640.0, 1080.0), panel, 2.0)).is_equal(2.0)


func test_fit_scale_shrinks_a_grown_panel_to_the_viewport_height() -> void:
	var panel := Vector2(760.0, 620.0)
	var cases: Array = [[Vector2(1152.0, 400.0), 1.0], [Vector2(2640.0, 1080.0), 2.0]]
	for case: Array in cases:
		var viewport: Vector2 = case[0]
		var result := LevelUpScreen.fit_scale(viewport, panel, float(case[1]))
		assert_float(result).is_equal_approx(viewport.y / panel.y, 0.0001)
		assert_float(panel.y * result).is_less_equal(viewport.y + 0.001)
		var top := UIScale.centered_panel_position(viewport, panel, result)
		assert_float(top.y).is_greater_equal(-0.001)


func test_fit_scale_ignores_an_unmeasured_viewport() -> void:
	var panel := Vector2(760.0, 620.0)
	assert_float(LevelUpScreen.fit_scale(Vector2.ZERO, panel, 1.0)).is_equal(1.0)
	assert_float(LevelUpScreen.fit_scale(Vector2(1152.0, 648.0), Vector2.ZERO, 1.5)).is_equal(1.5)


func test_offer_absent_shows_listening_then_falls_back_after_deadline() -> void:
	LinkSupport.connect_oracle_link()
	var player := TestSupport.add_player_to_arena(self, _arena, "player:listening")
	TestSupport.open_level_up_on_link(self, _arena, player)
	var offer_id := TestSupport.live_offer_id(_arena.run_level_up, player.actor_id)
	var screen := _screen(player)

	assert_bool(screen.is_open()).is_true()
	(
		assert_dict(screen._buttons)
		. override_failure_message("a listening panel has nothing to click yet")
		. is_empty()
	)
	assert_str(_screen_text(screen)).contains(LISTENING_PHRASE)

	TestSupport.back_date_listening(_arena, player.actor_id)
	await TestSupport.advance_one_physics_frame(self)

	assert_array(screen._buttons.keys()).contains(TestSupport.canned_ids(_arena))
	(
		assert_str(TestSupport.live_offer_id(_arena.run_level_up, player.actor_id))
		. override_failure_message("A4: a listening deadline must not release the offer slot")
		. is_equal(offer_id)
	)


func test_offer_exhausted_falls_back_immediately() -> void:
	LinkSupport.connect_oracle_link()
	var player := TestSupport.add_player_to_arena(self, _arena, "player:exhausted")
	TestSupport.open_level_up_on_link(self, _arena, player)
	var offer_id := TestSupport.live_offer_id(_arena.run_level_up, player.actor_id)
	var canned_ids := TestSupport.canned_ids(_arena)

	LinkSupport.deliver_offer(_peer, {"offer_id": offer_id, "candidates": [], "exhausted": true})

	var screen := _screen(player)
	(
		assert_array(screen._buttons.keys())
		. override_failure_message("an exhausted answer is a real answer: show the canned upgrades")
		. contains(canned_ids)
	)
	(
		assert_str(TestSupport.live_offer_id(_arena.run_level_up, player.actor_id))
		. override_failure_message("nothing was invented, so nothing is worth holding the slot for")
		. is_empty()
	)


func test_choice_sends_offer_choice_and_closes_on_grant() -> void:
	LinkSupport.connect_oracle_link()
	var player := TestSupport.add_player_to_arena(self, _arena, "player:pick")
	player.hp = 1.0
	player.mana_component.current = 0.0
	TestSupport.open_level_up_on_link(self, _arena, player)
	var offer_id := TestSupport.live_offer_id(_arena.run_level_up, player.actor_id)
	var candidate := TestSupport.make_skill({"id": "skill:taken"})
	LinkSupport.deliver_offer(_peer, {"offer_id": offer_id, "candidates": [candidate]})
	var screen := _screen(player)

	assert_bool(screen.choose("skill:taken")).is_true()
	OracleLink.poll(TICK)

	var choices := LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_OFFER_CHOICE)
	assert_array(choices).has_size(1)
	assert_str(String(choices[0]["payload"]["offer_id"])).is_equal(offer_id)
	assert_str(String(choices[0]["payload"]["skill_id"])).is_equal("skill:taken")
	(
		assert_bool(screen.is_open())
		. override_failure_message("the menu closes on the grant, never on the click")
		. is_true()
	)
	assert_bool((screen._buttons["skill:taken"] as Button).disabled).is_true()
	assert_int(_arena.run_level_up.pending_for(player.actor_id)).is_equal(1)

	assert_bool(SkillLedger.apply_grant(player.actor_id, candidate)).is_true()

	assert_bool(screen.is_open()).is_false()
	assert_int(_arena.run_level_up.pending_for(player.actor_id)).is_equal(0)
	assert_float(player.hp).is_equal_approx(player.hp_max, 0.001)
	assert_float(player.mana_component.current).is_equal_approx(
		player.mana_component.mana_params.max_mana, 0.001
	)


## The oracle answers an `offer_choice` with the grant it just created (#614), so
## the game sends nothing while it waits: the grant frame alone closes the menu.
func test_a_grant_frame_closes_the_menu_with_no_event_sent_in_between() -> void:
	LinkSupport.connect_oracle_link()
	var player := TestSupport.add_player_to_arena(self, _arena, "player:pick-idle")
	TestSupport.open_level_up_on_link(self, _arena, player)
	var offer_id := TestSupport.live_offer_id(_arena.run_level_up, player.actor_id)
	var candidate := TestSupport.make_skill({"id": "skill:taken"})
	LinkSupport.deliver_offer(_peer, {"offer_id": offer_id, "candidates": [candidate]})
	var screen := _screen(player)

	assert_bool(screen.choose("skill:taken")).is_true()
	OracleLink.poll(TICK)
	var events_before := LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_EVENT).size()
	assert_bool(screen.is_open()).is_true()

	(
		_peer
		. deliver(
			{
				"type": ContractLinkChecks.TYPE_GRANT,
				"seq": _peer.sent.size() + 1,
				"payload": {"actor": player.actor_id, "skill": candidate},
			}
		)
	)
	OracleLink.poll(TICK)

	assert_bool(screen.is_open()).is_false()
	assert_int(_arena.run_level_up.pending_for(player.actor_id)).is_equal(0)
	(
		assert_int(LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_EVENT).size())
		. override_failure_message("the grant closed the menu with no event sent in between")
		. is_equal(events_before)
	)


func test_offline_shows_canned_upgrades() -> void:
	var player := TestSupport.add_player_to_arena(self, _arena, "player:offline")
	player.hp = 5.0
	player.mana_component.current = 0.0
	var canned_ids := TestSupport.canned_ids(_arena)

	TestSupport.open_level_up_on_link(self, _arena, player)

	assert_bool(OracleLink.is_active()).is_false()
	var screen := _screen(player)
	assert_array(screen._buttons.keys()).contains(canned_ids)
	assert_str(_screen_text(screen)).not_contains(LISTENING_PHRASE)
	(
		assert_bool(_arena.run_level_up._offer_state.is_empty())
		. override_failure_message("the offline sandbox tracks no offers at all")
		. is_true()
	)

	assert_bool(screen.choose(canned_ids[0])).is_true()

	assert_float(player.hp).is_equal_approx(player.hp_max, 0.001)
	assert_float(player.mana_component.current).is_equal_approx(
		player.mana_component.mana_params.max_mana, 0.001
	)


## D-WINDOW left Quickstep nothing to widen, so it shortens what dodge and parry
## make the body wait instead: one turn off each cooldown per level.
func test_quickstep_takes_a_turn_off_dodge_and_parry_cooldowns() -> void:
	var player := TestSupport.add_player_to_arena(self, _arena, "player:quickstep")
	var params := player.verb_controller.verb_params
	assert_int(params.dodge.cooldown_turns).is_equal(1)
	assert_int(params.parry.cooldown_turns).is_equal(1)

	_arena.run_state.upgrade_levels["quickstep"] = 1
	_arena.run_state.apply_to_player(player)

	assert_int(params.dodge.cooldown_turns).is_equal(0)
	assert_int(params.parry.cooldown_turns).is_equal(0)


## A cooldown cannot run below zero turns, however many levels are stacked.
func test_quickstep_floors_the_cooldowns_at_zero() -> void:
	var player := TestSupport.add_player_to_arena(self, _arena, "player:quickstep-floor")
	var params := player.verb_controller.verb_params

	_arena.run_state.upgrade_levels["quickstep"] = RunState.MAX_UPGRADE_LEVEL
	_arena.run_state.apply_to_player(player)

	assert_int(params.dodge.cooldown_turns).is_equal(0)
	assert_int(params.parry.cooldown_turns).is_equal(0)


func test_level_up_heals_to_max() -> void:
	LinkSupport.connect_oracle_link()
	var player := TestSupport.add_player_to_arena(self, _arena, "player:heal")
	player.hp = 5.0
	player.will = 10.0
	player.mana_component.current = 0.0
	TestSupport.open_level_up_on_link(self, _arena, player)
	var candidate := TestSupport.make_skill({"id": "skill:heal"})
	LinkSupport.deliver_offer(
		_peer,
		{
			"offer_id": TestSupport.live_offer_id(_arena.run_level_up, player.actor_id),
			"candidates": [candidate]
		}
	)

	_screen(player).choose("skill:heal")
	SkillLedger.apply_grant(player.actor_id, candidate)

	assert_float(player.hp).is_equal_approx(player.hp_max, 0.001)
	assert_float(player.mana_component.current).is_equal_approx(
		player.mana_component.mana_params.max_mana, 0.001
	)
	(
		assert_float(player.will)
		. override_failure_message("A2: will is deliberately not part of the level-up heal")
		. is_equal_approx(10.0, 0.001)
	)


func test_late_offer_is_cached_and_presented_at_next_level_up() -> void:
	LinkSupport.connect_oracle_link()
	var player := TestSupport.add_player_to_arena(self, _arena, "player:late")
	TestSupport.open_level_up_on_link(self, _arena, player)
	var offer_id := TestSupport.live_offer_id(_arena.run_level_up, player.actor_id)
	var screen := _screen(player)
	TestSupport.back_date_listening(_arena, player.actor_id)
	await TestSupport.advance_one_physics_frame(self)
	var canned_ids := TestSupport.canned_ids(_arena)
	assert_array(screen._buttons.keys()).contains(canned_ids)

	LinkSupport.deliver_offer(
		_peer, {"offer_id": offer_id, "candidates": [TestSupport.make_skill({"id": "s:late"})]}
	)

	(
		assert_array(screen._buttons.keys())
		. override_failure_message("a late answer must not rewrite a menu already being read")
		. contains(canned_ids)
	)
	assert_bool(screen._buttons.has("s:late")).is_false()

	assert_bool(screen.choose(canned_ids[0])).is_true()
	OracleLink.poll(TICK)
	var requests_before := (
		LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_OFFER_REQUEST).size()
	)

	TestSupport.open_level_up_on_link(self, _arena, player)
	OracleLink.poll(TICK)

	assert_array(screen._buttons.keys()).contains(["s:late"])
	(
		assert_int(LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_OFFER_REQUEST).size())
		. override_failure_message("a cached answer has already been paid for")
		. is_equal(requests_before)
	)


func test_offer_abandoned_after_ttl_frees_the_slot() -> void:
	LinkSupport.connect_oracle_link()
	var player := TestSupport.add_player_to_arena(self, _arena, "player:ttl")
	_arena.run_state.add_experience(75)
	OracleLink.poll(TICK)
	assert_str(TestSupport.live_offer_id(_arena.run_level_up, player.actor_id)).is_not_empty()

	var state: Dictionary = _arena.run_level_up._offer_state[player.actor_id]
	state["requested_at_ms"] = Time.get_ticks_msec() - RunLevelUp.OFFER_TTL_MS
	await TestSupport.advance_one_physics_frame(self)

	(
		assert_str(TestSupport.live_offer_id(_arena.run_level_up, player.actor_id))
		. override_failure_message("an answer that never came must not hold the slot forever")
		. is_empty()
	)

	_arena.run_level_up._maybe_prefetch_offer(player.actor_id, 1)
	OracleLink.poll(TICK)

	assert_array(LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_OFFER_REQUEST)).has_size(2)


func test_two_players_level_up_independently_with_own_offers() -> void:
	var net := NetLoopback.new(get_tree())
	var client_body := await net.spawn_client_owned_player()
	assert_bool(client_body != null).is_true()
	if client_body == null:
		net.teardown()
		return
	var client_peer_id := net.client_api.get_unique_id()
	net.server_arena.floor_spawner.spawn_player(1)
	await net.pump_until(func() -> bool: return net.server_arena.actor_for_peer(1) != null)
	var host := net.server_arena.actor_for_peer(1)
	var guest := net.server_arena.actor_for_peer(client_peer_id)
	assert_bool(host != null and guest != null).is_true()
	if host == null or guest == null:
		net.teardown()
		return
	LinkSupport.connect_oracle_link()
	net.server_arena.run_state.start_run(4242)
	var run_level_up: RunLevelUp = net.server_arena.run_level_up

	net.server_arena.run_state.add_experience(75)
	OracleLink.poll(TICK)

	var requested_actors: Array = []
	for frame: Dictionary in LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_OFFER_REQUEST):
		requested_actors.append(String(frame["payload"]["actor"]))
	(
		assert_array(requested_actors)
		. override_failure_message("A5: every connected player gets its own offer_request")
		. contains([host.actor_id, guest.actor_id])
	)

	TestSupport.owe_level_up(net.server_arena, host)
	TestSupport.owe_level_up(net.server_arena, guest)
	run_level_up._present_level_up_screens()
	var guest_offer_id := TestSupport.live_offer_id(run_level_up, guest.actor_id)
	var host_offer_id := TestSupport.live_offer_id(run_level_up, host.actor_id)
	assert_str(guest_offer_id).is_not_empty()
	assert_str(host_offer_id).is_not_empty()
	assert_str(guest_offer_id).is_not_equal(host_offer_id)

	(
		LinkSupport
		. deliver_offer(
			_peer,
			{
				"offer_id": guest_offer_id,
				"candidates": [TestSupport.make_skill({"id": "skill:guest-only"})],
			}
		)
	)
	var guest_screen := (client_body as PlayerActor)._level_up_screen()
	await net.pump_until(func() -> bool: return guest_screen._buttons.has("skill:guest-only"))

	assert_array(guest_screen._buttons.keys()).contains(["skill:guest-only"])
	var host_screen := host._level_up_screen()
	(
		assert_bool(host_screen._buttons.has("skill:guest-only"))
		. override_failure_message("one player's candidates must never reach the other's menu")
		. is_false()
	)
	(
		assert_str(TestSupport.live_offer_id(run_level_up, host.actor_id))
		. override_failure_message("resolving one actor's offer must not touch the other's slot")
		. is_equal(host_offer_id)
	)

	net.teardown()


func test_offer_grant_timeout_falls_back_to_canned() -> void:
	LinkSupport.connect_oracle_link()
	var player := TestSupport.add_player_to_arena(self, _arena, "player:grant-timeout")
	player.hp = 5.0
	player.mana_component.current = 0.0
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

	assert_bool(screen.choose(canned_ids[0])).is_true()

	assert_int(_arena.run_level_up.pending_for(player.actor_id)).is_equal(0)
	assert_float(player.hp).is_equal_approx(player.hp_max, 0.001)
	assert_float(player.mana_component.current).is_equal_approx(
		player.mana_component.mana_params.max_mana, 0.001
	)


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


## #609: a menu that is listening sends no event, and the oracle only replies to
## an inbound frame, so the game nudges it with an `ack` on an interval. The
## hello comes first because a link that has heard nothing has no watermark to
## report, and `request_ready_offers` sends nothing then (an `ack` below seq 1
## is a contract violation the oracle closes the socket over).
func test_a_listening_menu_polls_the_oracle_and_renders_oracle_mode_without_canned() -> void:
	LinkSupport.connect_oracle_link()
	_peer.deliver(LinkSupport.make_hello_frame(1))
	OracleLink.poll(TICK)
	var player := TestSupport.add_player_to_arena(self, _arena, "player:poll")
	TestSupport.open_level_up_on_link(self, _arena, player)
	var offer_id := TestSupport.live_offer_id(_arena.run_level_up, player.actor_id)
	var screen := _screen(player)
	var baseline := _ack_count()

	await TestSupport.advance_one_physics_frame(self)
	OracleLink.poll(TICK)

	assert_int(_ack_count()).override_failure_message("the first poll is immediate").is_equal(
		baseline + 1
	)
	var acks := LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_ACK)
	assert_int(int((acks[acks.size() - 1]["payload"] as Dictionary)["seq"])).is_equal(1)

	await TestSupport.advance_one_physics_frame(self)
	OracleLink.poll(TICK)

	(
		assert_int(_ack_count())
		. override_failure_message("a second poll inside the interval is a flood")
		. is_equal(baseline + 1)
	)

	_arena.run_level_up._next_offer_poll_ms = Time.get_ticks_msec() - 1
	await TestSupport.advance_one_physics_frame(self)
	OracleLink.poll(TICK)

	assert_int(_ack_count()).override_failure_message("a due poll goes out").is_equal(baseline + 2)

	(
		LinkSupport
		. deliver_offer(
			_peer,
			{
				"offer_id": offer_id,
				"candidates":
				[TestSupport.make_skill({"id": "skill:polled", "name": "Polled Step"})],
			}
		)
	)

	assert_array(screen._buttons.keys()).contains(["skill:polled"])
	for canned_id: String in TestSupport.canned_ids(_arena):
		assert_bool(screen._buttons.has(canned_id)).is_false()
	(
		assert_str(String(_arena.run_level_up._offer_state[player.actor_id]["presented_offer_id"]))
		. is_equal(offer_id)
	)
	(
		assert_int(
			int(_arena.run_level_up._offer_state[player.actor_id].get("listening_until_ms", 0))
		)
		. override_failure_message("the offer arrived by the poll, not by the fallback")
		. is_equal(0)
	)


func test_no_poll_goes_out_without_a_listening_menu() -> void:
	LinkSupport.connect_oracle_link()
	_peer.deliver(LinkSupport.make_hello_frame(1))
	OracleLink.poll(TICK)
	var player := TestSupport.add_player_to_arena(self, _arena, "player:nopoll")
	_arena.run_state.add_experience(75)
	OracleLink.poll(TICK)
	assert_str(TestSupport.live_offer_id(_arena.run_level_up, player.actor_id)).is_not_empty()
	var baseline := _ack_count()

	for _frame in 3:
		await TestSupport.advance_one_physics_frame(self)
		OracleLink.poll(TICK)

	(
		assert_int(_ack_count())
		. override_failure_message("a prefetch outstanding with no menu is not a reason to poll")
		. is_equal(baseline)
	)

	TestSupport.open_level_up_on_link(self, _arena, player)
	TestSupport.back_date_listening(_arena, player.actor_id)
	await TestSupport.advance_one_physics_frame(self)
	OracleLink.poll(TICK)
	var after_fallback := _ack_count()

	for _frame in 3:
		_arena.run_level_up._next_offer_poll_ms = Time.get_ticks_msec() - 1
		await TestSupport.advance_one_physics_frame(self)
		OracleLink.poll(TICK)

	(
		assert_int(_ack_count())
		. override_failure_message("a menu past its listening deadline has stopped listening")
		. is_equal(after_fallback)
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


## Pins the layout to a known viewport. `_fit_viewport()` cannot do it: it
## re-reads the real viewport, which is 64x64 headless. The width factor is
## cached in `_ui_scale`, so the size alone would leave a stale factor.
func _fit_screen(screen: LevelUpScreen, viewport_size: Vector2) -> void:
	screen.size = viewport_size
	screen._ui_scale = UIScale.factor_for_viewport(viewport_size)
	screen._rebuild()


func _sequence_effect() -> Dictionary:
	return {
		"target": "verb.dodge.cooldown_turns",
		"op": "add",
		"value": 1,
		"when": {"field": "last_verbs", "op": "in", "value": [["strike", "strike", "strike"]]},
		"duration": "instant",
	}


## One short candidate and two at the schema's 280-char flavor cap. The ids are
## distinct because `_buttons` is keyed by id and `make_skill` defaults every
## id to the same one.
func _deliver_three_candidates(offer_id: String) -> void:
	var long_flavor := "tide ".repeat(56)
	var short := TestSupport.make_skill({"id": "skill:short", "flavor": "Roll with it."})
	var long_a := TestSupport.make_skill(
		{
			"id": "skill:long_a",
			"name": "Undertow",
			"flavor": long_flavor,
			"effects": [_sequence_effect()],
		}
	)
	var long_b := TestSupport.make_skill(
		{
			"id": "skill:long_b",
			"name": "Riptide",
			"flavor": long_flavor,
			"effects": [_sequence_effect()],
		}
	)
	LinkSupport.deliver_offer(_peer, {"offer_id": offer_id, "candidates": [short, long_a, long_b]})


func _assert_unclamped_panel(screen: LevelUpScreen) -> void:
	var panel := screen.get_node("Panel") as ColorRect
	var factor := UIScale.factor_for_viewport(screen.size)
	assert_vector(panel.size).is_equal(LevelUpScreen.PANEL_SIZE)
	assert_vector(panel.scale).is_equal(Vector2.ONE * factor)
	assert_vector(panel.position).is_equal(
		UIScale.centered_panel_position(screen.size, LevelUpScreen.PANEL_SIZE, factor)
	)


func _ack_count() -> int:
	return LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_ACK).size()


func _button_text(screen: LevelUpScreen, choice_id: String) -> String:
	return (screen._buttons[choice_id] as Button).text


## Every Label in the open panel, joined — the listening state is text rather
## than a button, so there is nothing in `_buttons` to assert against.
func _screen_text(screen: LevelUpScreen) -> String:
	return "\n".join(_labels_under(screen))


func _labels_under(node: Node) -> Array:
	var texts: Array = []
	for child in node.get_children():
		if child is Label:
			texts.append((child as Label).text)
		texts.append_array(_labels_under(child))
	return texts
