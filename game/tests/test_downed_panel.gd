extends GdUnitTestSuite

# D-DOWNED's panel (#258, RFC 0007 B3): a downed player is offered struggle,
# aggress, escape, call out and let go. Each option resolves on the authority
# through `TurnBasedCombat.request_downed_action` and reports one
# `panel_resolved` frame; the first four spend their cost off what the body
# holds, and let go pays nothing and dies. When no source covers any of the
# first four, no panel opens and no frame is sent: the body falls through to
# the ordinary death with nothing kept (D-DEATH). Let go's own cases live in
# `test_downed_let_go.gd`.

## Far past any fixture's `hp_max`, `TestSupport.ROOMY_CEILING` included, so a single call is
## always the emptying blow.
const _KILLING_BLOW := 1.0e6
## Inside strike reach of a player standing at the origin.
const _IN_STRIKE_REACH := Vector2(30.0, 0.0)
const _KILLER_ID := "enemy:downer"
const _PRESS_ACTIONS: Array[String] = ["strike", "observe", "move_left"]

var _arena: Arena
var _player: PlayerActor
var _panel_frames: Array = []
var _recorder: LedgerSupport.PanelRecorder


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_panel_frames = []
	_recorder = LedgerSupport.PanelRecorder.new(_panel_frames)
	_recorder.attach()
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_player = auto_free(TestSupport.make_player())
	_arena.actors.add_child(_player, true)
	_player.global_position = Vector2.ZERO


func after_test() -> void:
	for action: String in _PRESS_ACTIONS:
		Input.action_release(action)
	_recorder.detach()
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.assert_input_flag_clear(self)


## The panel's five names are the contract's closed set, in the contract's order
## — the order the number keys and the touch buttons are laid out in. Let go
## (RFC 0007 B3) is the fifth, so key 5 lets go on every surface.
func test_the_panel_offers_the_contracts_options_in_its_order() -> void:
	var contract_options := ContractLoader.downed_options()
	assert_array(DownedResolver.OPTIONS).is_equal(
		["struggle", "aggress", "escape", "call_out", "let_go"]
	)
	(
		assert_array(contract_options)
		. override_failure_message(
			"the panel's options must be the contract's, in order: %s" % str(contract_options)
		)
		. is_equal(DownedResolver.OPTIONS)
	)


## The acceptance criterion itself, and the operator's pin on it: a *player's*
## panel choice reports its frame, although a player never carries a persona.
## Every option a sacrifice pays spends exactly its cost off the ceiling, and the
## frame it reports validates on its own and wrapped as a link message. Let go
## pays nothing and ends the body, so it has its own tests below.
func test_a_players_every_option_spends_and_emits_a_contract_valid_frame() -> void:
	assert_str(_player.persona_id).is_empty()
	var params := _player.downed_panel_params
	# This loop downs the same body four times in a row with no will recovery
	# between them, which is orthogonal to what is under test here (D-RATCHET,
	# #376) -- zeroed so the downing-cost will roll never fires and steals a
	# later iteration's panel.
	params.downing_will_cost_base = 0.0
	params.downing_will_cost_step = 0.0
	# aggress needs a living downer, which each landed aggress must leave standing
	auto_free(TestSupport.add_enemy_to_arena(_arena, _KILLER_ID, _IN_STRIKE_REACH))
	for option: String in DownedResolver.OPTIONS:
		if option == DownedResolver.LET_GO:
			continue
		TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)
		var cost := DownedResolver.cost_for(option, params)
		var before := _panel_frames.size()

		_arena.turn_controller.request_downed_action(_player.actor_id, option)

		(
			assert_float(_player.hp_max)
			. override_failure_message("%s did not spend exactly its cost off hp_max" % option)
			. is_equal_approx(TestSupport.ROOMY_CEILING - cost, 0.001)
		)
		(
			assert_int(_panel_frames.size())
			. override_failure_message("%s reported no panel_resolved frame" % option)
			. is_equal(before + 1)
		)
		var frame: Dictionary = _panel_frames[-1]
		assert_str(str(frame["actor"])).is_equal(_player.actor_id)
		assert_str(str(frame["option"])).is_equal(option)
		assert_array(["success", "fail"]).contains([str(frame["outcome"])])
		assert_float(float(frame["cost"])).is_equal_approx(cost, 0.001)
		assert_float(float(frame["hp_max"])).is_equal_approx(_player.hp_max, 0.001)
		assert_array(ContractLoader.validate("panel_resolved", frame)).is_empty()
		var wrapped := {"type": "panel_resolved", "seq": 1, "payload": frame}
		assert_array(ContractLoader.validate("link_message", wrapped)).is_empty()


## A body alone has no living answerer for a call-out (a living ally answers on
## their own turn under D-ORDER; `test_turn_order_multiplayer.gd` pins that).
## With no ember in the run either (D-EMBER), it still spends without landing.
func test_call_out_always_fails_and_still_spends() -> void:
	assert_int(_arena.run_state.embers).is_equal(0)
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)
	var cost := DownedResolver.cost_for("call_out", _player.downed_panel_params)

	for _attempt: int in 5:
		_arena.turn_controller.request_downed_action(_player.actor_id, "call_out")

	assert_int(_panel_frames.size()).is_equal(5)
	for frame: Dictionary in _panel_frames:
		assert_str(str(frame["outcome"])).is_equal("fail")
	assert_float(_player.hp_max).is_equal_approx(TestSupport.ROOMY_CEILING - cost * 5.0, 0.001)
	assert_bool(_player.is_downed).is_true()


## The resolver alone: call out lands only when the caller says an ember paid,
## and never draws from the RNG either way (D-EMBER extends the existing
## no-draw rule for a call-out that cannot land).
func test_the_resolver_call_out_lands_only_when_an_ember_pays_and_draws_no_random() -> void:
	var params := DownedPanelParams.new()
	var rng := RandomNumberGenerator.new()
	rng.seed = 11
	var state_before := rng.state

	var unpaid := DownedResolver.resolve("call_out", 50.0, params, rng, false)
	assert_str(str(unpaid["outcome"])).is_equal("fail")
	assert_bool(bool(unpaid["ends_downed"])).is_false()
	assert_int(rng.state).is_equal(state_before)

	var paid := DownedResolver.resolve("call_out", 50.0, params, rng, true)
	assert_str(str(paid["outcome"])).is_equal("success")
	assert_bool(bool(paid["ends_downed"])).is_true()
	assert_int(rng.state).is_equal(state_before)


## Acceptance criterion 2: a call-out with no ember in the run resolves as an
## ordinary refusal, not a hang — the panel stays open and nothing is spent
## from `embers`.
func test_call_out_with_no_ember_resolves_as_a_refusal_not_a_hang() -> void:
	_arena.run_state.embers = 0
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)

	_arena.turn_controller.request_downed_action(_player.actor_id, "call_out")

	assert_str(str(_panel_frames[-1]["outcome"])).is_equal("fail")
	assert_bool(_player.is_downed).is_true()
	assert_int(_arena.run_state.embers).is_equal(0)


## D-EMBER: an ember available when the call-out lands restores the body and is
## spent from the run's shared ledger.
func test_call_out_with_an_ember_available_restores_the_body_and_spends_the_ember() -> void:
	_arena.run_state.embers = 1
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)

	_arena.turn_controller.request_downed_action(_player.actor_id, "call_out")

	assert_str(str(_panel_frames[-1]["outcome"])).is_equal("success")
	assert_bool(_player.is_downed).is_false()
	assert_float(_player.hp).is_greater(0.0)
	assert_float(_player.hp).is_less_equal(_player.hp_max)
	assert_int(_arena.run_state.embers).is_equal(0)


## Acceptance criterion 3: the spend reports which figure paid, as provenance
## on a `RunState` signal (D-CHORUS) rather than a wire-contract frame.
func test_call_out_ember_spend_reports_which_figure_paid() -> void:
	var payers: Array = []
	var reported := func(actor_id: String, floor: int, payer: String) -> void:
		payers.append({"actor_id": actor_id, "floor": floor, "payer": payer})
	_arena.run_state.ember_spent.connect(reported)
	_arena.run_state.embers = 1
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)

	_arena.turn_controller.request_downed_action(_player.actor_id, "call_out")

	_arena.run_state.ember_spent.disconnect(reported)
	assert_int(payers.size()).is_equal(1)
	assert_str(str(payers[0]["actor_id"])).is_equal(_player.actor_id)
	assert_int(int(payers[0]["floor"])).is_equal(_arena.floor_index)
	assert_str(str(payers[0]["payer"])).is_equal(RunState.EMBER_PAYER)


## The spend lands first, same as every other option: an ember-paid call-out
## that drains the ceiling to exactly zero still spends the ember and still
## lands (`outcome == "success"`), but there is no HP left to stand the body
## up with, so `ends_downed` is false — and D-DEATH's fallthrough
## (`_check_downed_afford_or_die`) then falls the body through to death on
## this same request, since nothing else is payable at a zero ceiling either.
func test_call_out_ember_spent_at_zero_ceiling_still_spends_but_cannot_stand_the_body() -> void:
	var params := _player.downed_panel_params
	params.call_out_cost = TestSupport.ROOMY_CEILING
	_arena.run_state.embers = 1
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)

	_arena.turn_controller.request_downed_action(_player.actor_id, "call_out")

	assert_str(str(_panel_frames[-1]["outcome"])).is_equal("success")
	assert_int(_arena.run_state.embers).is_equal(0)
	assert_bool(_player.is_downed).is_false()
	assert_bool(_player.is_dead).is_true()


## Same shape as a downed body's refused battle action: the request changes
## nothing and reports nothing, and the body is still offered what it can pay.
func test_an_option_costing_more_than_the_ceiling_is_a_no_op() -> void:
	auto_free(TestSupport.add_enemy_to_arena(_arena, _KILLER_ID, _IN_STRIKE_REACH))
	_player.downed_panel_params.aggress_cost = 50.0
	TestSupport.down_player(self, _player, 40.0)

	_arena.turn_controller.request_downed_action(_player.actor_id, "aggress")

	assert_float(_player.hp_max).is_equal_approx(40.0, 0.001)
	assert_array(_panel_frames).is_empty()
	assert_bool(_player.is_downed).is_true()
	assert_bool(_player.is_dead).is_false()


## The closed set, as the contract's own refusal fixtures state it: a misspelling
## and a verb name are not options, and neither is a made-up fifth one.
func test_a_name_outside_the_closed_set_is_a_no_op() -> void:
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)

	for option: String in ["strike", "Struggle", "call out", "surrender", ""]:
		_arena.turn_controller.request_downed_action(_player.actor_id, option)

	assert_float(_player.hp_max).is_equal_approx(TestSupport.ROOMY_CEILING, 0.001)
	assert_array(_panel_frames).is_empty()
	assert_bool(_player.is_downed).is_true()


## Honoured for the caller's own body only, and only while it is downed, so a
## repeat after the body stood back up is a no-op without a latch.
func test_a_request_for_another_body_or_a_standing_one_is_a_no_op() -> void:
	_player.downed_panel_params.struggle_chance = 1.0
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)

	_arena.turn_controller.request_downed_action("player:someone-else", "struggle")
	assert_array(_panel_frames).is_empty()
	assert_bool(_player.is_downed).is_true()

	_arena.turn_controller.request_downed_action(_player.actor_id, "struggle")
	var ceiling_after := _player.hp_max
	_arena.turn_controller.request_downed_action(_player.actor_id, "struggle")

	assert_bool(_player.is_downed).is_false()
	assert_int(_panel_frames.size()).is_equal(1)
	assert_float(_player.hp_max).is_equal_approx(ceiling_after, 0.001)


## "At least one option is always affordable, or the panel falls through to a
## stated default" (D-DOWNED): a body whose ceiling already covers nothing is
## never shown a panel and never reports a panel frame — it dies.
func test_a_body_downed_below_every_cost_dies_with_no_panel() -> void:
	_player.hp_max = 1.0
	assert_bool(DownedResolver.can_afford_any(1.0, _player.downed_panel_params)).is_false()

	_player.take_damage(_KILLING_BLOW, _KILLER_ID)

	assert_bool(_player.is_downed).is_false()
	(
		assert_bool(_player.is_dead)
		. override_failure_message("a body that could pay for nothing was left downed")
		. is_true()
	)
	assert_array(_panel_frames).is_empty()
	var panel := _player.screens.downed_panel()
	panel._process(0.0)
	assert_bool(panel.is_open()).is_false()


## A spend can exhaust what is left: the body that can no longer cover any option
## dies the moment that spend lands, and the frame for the spend is the last
## panel frame it sends — there is no fifth option after it.
func test_spending_down_to_nothing_affordable_dies_right_after_that_spend() -> void:
	var params := _player.downed_panel_params
	params.struggle_cost = 30.0
	params.aggress_cost = 30.0
	params.escape_cost = 30.0
	params.call_out_cost = 30.0
	TestSupport.down_player(self, _player, 70.0)

	_arena.turn_controller.request_downed_action(_player.actor_id, "call_out")
	assert_bool(_player.is_downed).is_true()
	_arena.turn_controller.request_downed_action(_player.actor_id, "call_out")

	assert_bool(_player.is_downed).is_false()
	assert_bool(_player.is_dead).is_true()
	assert_int(_panel_frames.size()).is_equal(2)
	assert_float(float(_panel_frames[-1]["hp_max"])).is_equal_approx(10.0, 0.001)
	assert_int(_arena.game_over._dying_players.size()).is_equal(1)


## Struggle is the one option that can end the downed state: a success stands
## the body back up with HP in it, a failure leaves it lying there.
func test_struggle_success_stands_the_body_and_failure_leaves_it_down() -> void:
	var params := _player.downed_panel_params
	params.struggle_chance = 0.0
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)

	_arena.turn_controller.request_downed_action(_player.actor_id, "struggle")

	assert_str(str(_panel_frames[-1]["outcome"])).is_equal("fail")
	assert_bool(_player.is_downed).is_true()

	params.struggle_chance = 1.0
	_arena.turn_controller.request_downed_action(_player.actor_id, "struggle")

	assert_str(str(_panel_frames[-1]["outcome"])).is_equal("success")
	assert_bool(_player.is_downed).is_false()
	assert_bool(_player.is_dead).is_false()
	assert_float(_player.hp).is_greater(0.0)
	assert_float(_player.hp).is_less_equal(_player.hp_max)
	assert_bool(_player.is_targetable()).is_true()


## The resolver alone, off a fixed draw: the chance is what the roll is made
## against, and call out consumes no draw at all.
func test_the_resolver_rolls_each_option_against_its_own_chance() -> void:
	var params := DownedPanelParams.new()
	params.struggle_chance = 1.0
	params.aggress_chance = 0.0
	var rng := RandomNumberGenerator.new()
	rng.seed = 7

	var stood := DownedResolver.resolve("struggle", 50.0, params, rng)
	var missed := DownedResolver.resolve("aggress", 50.0, params, rng)
	var state_before_call_out := rng.state
	var called := DownedResolver.resolve("call_out", 50.0, params, rng)

	assert_str(str(stood["outcome"])).is_equal("success")
	assert_bool(bool(stood["ends_downed"])).is_true()
	assert_float(float(stood["hp_max"])).is_equal_approx(50.0 - params.struggle_cost, 0.001)
	assert_str(str(missed["outcome"])).is_equal("fail")
	assert_bool(bool(missed["ends_downed"])).is_false()
	assert_str(str(called["outcome"])).is_equal("fail")
	assert_int(rng.state).is_equal(state_before_call_out)


## Aggress is one action from the floor, aimed back at whoever put the body there.
func test_aggress_success_hits_the_body_that_downed_it() -> void:
	var enemy: EnemySquare = auto_free(
		TestSupport.add_enemy_to_arena(_arena, _KILLER_ID, _IN_STRIKE_REACH)
	)
	var params := _player.downed_panel_params
	params.aggress_chance = 0.0
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)
	var enemy_hp := enemy.hp

	_arena.turn_controller.request_downed_action(_player.actor_id, "aggress")
	assert_float(enemy.hp).is_equal_approx(enemy_hp, 0.001)

	params.aggress_chance = 1.0
	_arena.turn_controller.request_downed_action(_player.actor_id, "aggress")

	assert_float(enemy.hp).is_equal_approx(enemy_hp - params.aggress_damage, 0.001)
	assert_bool(_player.is_downed).is_true()


## Escape disengages the fight the body fell in; it does not stand the body up.
func test_escape_success_ends_the_battle_and_leaves_the_body_down() -> void:
	_arena.turn_controller.enabled = true
	auto_free(TestSupport.add_enemy_to_arena(_arena, "enemy:in-reach", _IN_STRIKE_REACH))
	_arena.turn_controller.begin_battle(_player)
	assert_bool(_arena.turn_controller._battle_started).is_true()
	_player.downed_panel_params.escape_chance = 1.0
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)

	_arena.turn_controller.request_downed_action(_player.actor_id, "escape")

	assert_str(str(_panel_frames[-1]["outcome"])).is_equal("success")
	assert_bool(_arena.turn_controller._battle_started).is_false()
	assert_bool(_player.is_downed).is_true()


## The panel is the downed body's surface, not the fight's: it opens on the
## downing whether or not a battle is running, hides for touch, and shows an
## option the ceiling cannot cover as unavailable rather than hiding it.
func test_the_panel_opens_only_while_downed_and_greys_what_it_cannot_pay() -> void:
	var panel := _player.screens.downed_panel()
	panel._process(0.0)
	assert_bool(panel.is_open()).is_false()

	auto_free(TestSupport.add_enemy_to_arena(_arena, _KILLER_ID, _IN_STRIKE_REACH))
	_player.downed_panel_params.aggress_cost = 50.0
	TestSupport.down_player(self, _player, 40.0)
	panel._process(0.0)

	assert_bool(panel.is_open()).is_true()
	assert_bool(panel.button_for("aggress").disabled).is_true()
	assert_bool(panel.button_for("struggle").disabled).is_false()

	# D-SACRIFICE: what the ceiling cannot cover, a scar or a skill still can, so
	# the option greys out only for the source that cannot pay it.
	(
		panel
		. source_button_for(DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_SCAR))
		. pressed
		. emit()
	)
	panel._process(0.0)
	assert_bool(panel.button_for("aggress").disabled).is_false()
	LedgerSupport.grant_skill(self, _player.actor_id, "skill:tide", 30.0)
	panel._process(0.0)
	(
		panel
		. source_button_for(
			DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_SKILL, "skill:tide")
		)
		. pressed
		. emit()
	)
	panel._process(0.0)
	assert_bool(panel.button_for("aggress").disabled).is_false()
	(
		panel
		. source_button_for(DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_DEFAULT))
		. pressed
		. emit()
	)
	panel._process(0.0)
	assert_bool(panel.button_for("aggress").disabled).is_true()

	panel.touch_controls_active = true
	panel._process(0.0)
	assert_bool(panel.is_open()).is_false()


## D-INPUT: the number key, the panel's own button and the touch button for the
## same option ask the same resolver for the same option, with no rule of their
## own. Every chance is zero so each ask is a spend that leaves the body down.
func test_keyboard_panel_and_touch_reach_the_same_resolver_with_the_same_option() -> void:
	var params := _player.downed_panel_params
	params.struggle_chance = 0.0
	params.aggress_chance = 0.0
	params.escape_chance = 0.0
	auto_free(TestSupport.add_enemy_to_arena(_arena, _KILLER_ID, _IN_STRIKE_REACH))
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)
	var panel := _player.screens.downed_panel()
	panel._process(0.0)
	var controls: TouchControls = auto_free(TouchControls.new())
	add_child(controls)
	controls.size = Vector2(1152.0, 648.0)
	controls.player = _player
	assert_array(controls.visible_button_actions()).is_equal(DownedResolver.OPTIONS)

	for index: int in DownedResolver.OPTIONS.size():
		var option: String = DownedResolver.OPTIONS[index]
		if option == DownedResolver.LET_GO:
			continue
		var key := InputEventKey.new()
		key.pressed = true
		key.physical_keycode = KEY_1 + index
		var before := _panel_frames.size()
		panel._unhandled_input(key)
		_assert_resolved(option, "the number key", before)

		before = _panel_frames.size()
		panel.button_for(option).pressed.emit()
		_assert_resolved(option, "the panel button", before)

		var touch := InputEventScreenTouch.new()
		touch.index = 0
		touch.position = controls.button_center(option)
		touch.pressed = true
		before = _panel_frames.size()
		get_viewport().push_input(touch)
		touch.pressed = false
		get_viewport().push_input(touch)
		_assert_resolved(option, "the touch button", before)

	assert_int(_panel_frames.size()).is_equal((DownedResolver.OPTIONS.size() - 1) * 3)
	assert_bool(_player.is_downed).is_true()


## D-AUTH: an ember spent on the authority to answer a call-out replicates to
## every peer, the same one-call sync path (`Arena._sync_run_state_to_all_players`)
## every other `RunState` counter uses. The request itself comes in as a genuine
## remote RPC from the client, the same as the codebase's other authority-only
## request tests, so the server resolves the sender from the network, not from
## a locally-assumed peer id.
func test_call_out_ember_decrement_replicates_to_every_peer() -> void:
	var net := NetLoopback.new(get_tree())
	var client_body := await net.spawn_client_owned_player()
	assert_bool(client_body != null).is_true()
	if client_body == null:
		net.teardown()
		return
	var client_peer_id := net.client_api.get_unique_id()
	var server_body := net.server_arena.actor_for_peer(client_peer_id) as PlayerActor
	assert_bool(server_body != null).is_true()
	if server_body == null:
		net.teardown()
		return

	net.server_arena.run_state.start_run(4242)
	net.server_arena.run_state.embers = 2
	server_body.hp_max = TestSupport.ROOMY_CEILING
	server_body.hp = TestSupport.ROOMY_CEILING
	server_body.take_damage(_KILLING_BLOW, _KILLER_ID)
	assert_bool(server_body.is_downed).is_true()

	net.client_arena.turn_controller.request_downed_action.rpc_id(
		1, server_body.actor_id, "call_out"
	)

	await net.pump_until(func() -> bool: return net.client_arena.run_state.embers == 1)
	assert_int(net.server_arena.run_state.embers).is_equal(1)
	assert_int(net.client_arena.run_state.embers).is_equal(1)

	net.teardown()


## D-SACRIFICE (RFC 0007 B2), acceptance 1: a body whose ceiling cannot cover an
## option can still take it by giving up a skill's proficiency. The ceiling is
## untouched and the frame names the skill that paid and what it paid.
func test_a_skill_pays_for_an_option_the_ceiling_cannot_cover() -> void:
	var params := _player.downed_panel_params
	auto_free(TestSupport.add_enemy_to_arena(_arena, _KILLER_ID, _IN_STRIKE_REACH))
	params.aggress_cost = 50.0
	LedgerSupport.grant_skill(self, _player.actor_id, "skill:tide", 30.0)
	TestSupport.down_player(self, _player, 40.0)

	_arena.turn_controller.request_downed_action(
		_player.actor_id, "aggress", ContractLinkChecks.PAID_WITH_SKILL, "skill:tide"
	)

	assert_float(_player.hp_max).is_equal_approx(40.0, 0.001)
	assert_float(LedgerSupport.proficiency_of(_player.actor_id, "skill:tide")).is_equal_approx(
		30.0 - params.aggress_skill_cost, 0.001
	)
	assert_int(_panel_frames.size()).is_equal(1)
	var frame: Dictionary = _panel_frames[-1]
	assert_str(str(frame["paid_with"])).is_equal(ContractLinkChecks.PAID_WITH_SKILL)
	assert_str(str(frame["skill_id"])).is_equal("skill:tide")
	assert_float(float(frame["cost"])).is_equal_approx(params.aggress_skill_cost, 0.001)
	assert_float(float(frame["hp_max"])).is_equal_approx(40.0, 0.001)
	assert_array(ContractLoader.validate("panel_resolved", frame)).is_empty()
	var wrapped := {"type": "panel_resolved", "seq": 1, "payload": frame}
	assert_array(ContractLoader.validate("link_message", wrapped)).is_empty()


## RFC 0007 D-SACRIFICE: which skill pays is the body's choice. Naming the less
## proficient of two qualifying skills drains that one — never the richer one an
## auto-pick would reach for — and never below zero.
func test_the_named_skill_pays_not_the_most_proficient_one() -> void:
	var params := _player.downed_panel_params
	params.struggle_chance = 0.0
	LedgerSupport.grant_skill(self, _player.actor_id, "skill:low", 4.0)
	LedgerSupport.grant_skill(self, _player.actor_id, "skill:high", 80.0)
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)

	_arena.turn_controller.request_downed_action(
		_player.actor_id, "struggle", ContractLinkChecks.PAID_WITH_SKILL, "skill:low"
	)

	assert_float(LedgerSupport.proficiency_of(_player.actor_id, "skill:low")).is_equal_approx(
		0.0, 0.001
	)
	assert_float(LedgerSupport.proficiency_of(_player.actor_id, "skill:high")).is_equal_approx(
		80.0, 0.001
	)
	assert_str(str(_panel_frames[-1]["skill_id"])).is_equal("skill:low")
	assert_float(_player.hp_max).is_equal_approx(TestSupport.ROOMY_CEILING, 0.001)


## Acceptance 2: a scar taken on the panel is the run's scar — the counter goes
## up by one and the ceiling takes the existing per-scar cut, floor and all.
func test_a_scar_pays_for_an_option_and_cuts_the_ceiling_by_the_scar_amount() -> void:
	auto_free(TestSupport.add_enemy_to_arena(_arena, _KILLER_ID, _IN_STRIKE_REACH))
	_player.downed_panel_params.aggress_cost = 50.0
	TestSupport.down_player(self, _player, 40.0)
	var scars_before := _arena.run_state.scars

	_arena.turn_controller.request_downed_action(
		_player.actor_id, "aggress", ContractLinkChecks.PAID_WITH_SCAR
	)

	var expected := maxf(RunState.SCAR_FLOOR_HP, 40.0 - RunState.SCAR_HP_CUT)
	assert_int(_arena.run_state.scars).is_equal(scars_before + 1)
	assert_float(_player.hp_max).is_equal_approx(expected, 0.001)
	assert_int(_panel_frames.size()).is_equal(1)
	var frame: Dictionary = _panel_frames[-1]
	assert_str(str(frame["paid_with"])).is_equal(ContractLinkChecks.PAID_WITH_SCAR)
	assert_bool(frame.has("skill_id")).is_false()
	assert_float(float(frame["cost"])).is_equal_approx(1.0, 0.001)
	assert_float(float(frame["hp_max"])).is_equal_approx(expected, 0.001)
	assert_array(ContractLoader.validate("panel_resolved", frame)).is_empty()


## Acceptance 4, authority half: an option no source can pay — the ceiling too
## low, no proficient skill, the ceiling already at the scar floor — is refused
## whichever source the request names, with no spend and no frame.
func test_an_option_no_source_can_pay_is_refused_on_the_authority() -> void:
	auto_free(TestSupport.add_enemy_to_arena(_arena, _KILLER_ID, _IN_STRIKE_REACH))
	_player.downed_panel_params.aggress_cost = 50.0
	LedgerSupport.grant_skill(self, _player.actor_id, "skill:spent", 0.0)
	TestSupport.down_player(self, _player, RunState.SCAR_FLOOR_HP)

	for paid: Array in [
		[ContractLinkChecks.PAID_WITH_DEFAULT, ""],
		[ContractLinkChecks.PAID_WITH_SCAR, ""],
		[ContractLinkChecks.PAID_WITH_SKILL, "skill:spent"],
		[ContractLinkChecks.PAID_WITH_SKILL, ""],
	]:
		_arena.turn_controller.request_downed_action(
			_player.actor_id, "aggress", str(paid[0]), str(paid[1])
		)

	assert_float(_player.hp_max).is_equal_approx(RunState.SCAR_FLOOR_HP, 0.001)
	assert_int(_arena.run_state.scars).is_equal(0)
	assert_array(_panel_frames).is_empty()
	assert_bool(_player.is_downed).is_true()


## The authority never picks a skill for the body: a skill payment naming one it
## does not hold, naming none, or naming one with nothing left to give is refused,
## as is a payer outside the contract's closed set — the game-side twin of the
## oracle's own unknown-skill guard.
func test_a_skill_payment_the_body_cannot_make_is_refused() -> void:
	LedgerSupport.grant_skill(self, _player.actor_id, "skill:tide", 30.0)
	LedgerSupport.grant_skill(self, _player.actor_id, "skill:spent", 0.0)
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)

	for paid: Array in [
		[ContractLinkChecks.PAID_WITH_SKILL, "skill:other"],
		[ContractLinkChecks.PAID_WITH_SKILL, ""],
		[ContractLinkChecks.PAID_WITH_SKILL, "skill:spent"],
		["ember", ""],
	]:
		_arena.turn_controller.request_downed_action(
			_player.actor_id, "struggle", str(paid[0]), str(paid[1])
		)

	assert_array(_panel_frames).is_empty()
	assert_float(LedgerSupport.proficiency_of(_player.actor_id, "skill:tide")).is_equal_approx(
		30.0, 0.001
	)
	assert_float(_player.hp_max).is_equal_approx(TestSupport.ROOMY_CEILING, 0.001)

	SkillLedger.clear()
	_arena.turn_controller.request_downed_action(
		_player.actor_id, "struggle", ContractLinkChecks.PAID_WITH_SKILL, "skill:tide"
	)
	assert_array(_panel_frames).is_empty()


## Connected: the oracle owns proficiency (A1's
## `apply_panel_sacrifice`), so the game sends the frame naming the skill and
## leaves its own ledger alone: the oracle's `refresh.skills` push (#784) is what
## moves it, and the re-check when that push lands is `test_downed_proficiency_recheck.gd`'s.
func test_connected_a_skill_payment_sends_the_frame_and_leaves_the_ledger_alone() -> void:
	var peer := LinkSupport.StubPeer.new()
	OracleLink.peer_factory = func() -> Variant: return peer
	OracleLink.configure("http://oracle.invalid:8000", "world-1", "")
	assert_bool(OracleLink.is_active()).is_true()
	_player.downed_panel_params.struggle_chance = 0.0
	LedgerSupport.grant_skill(self, _player.actor_id, "skill:tide", 30.0)
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)

	_arena.turn_controller.request_downed_action(
		_player.actor_id, "struggle", ContractLinkChecks.PAID_WITH_SKILL, "skill:tide"
	)

	TestSupport.reset_oracle_link()
	assert_int(_panel_frames.size()).is_equal(1)
	assert_str(str(_panel_frames[-1]["paid_with"])).is_equal(ContractLinkChecks.PAID_WITH_SKILL)
	assert_str(str(_panel_frames[-1]["skill_id"])).is_equal("skill:tide")
	assert_float(LedgerSupport.proficiency_of(_player.actor_id, "skill:tide")).is_equal_approx(
		30.0, 0.001
	)


## Offline: with no oracle to own the sacrifice, the game's
## own ledger applies it.
func test_offline_a_skill_payment_is_applied_to_the_local_ledger() -> void:
	assert_bool(OracleLink.is_active()).is_false()
	var params := _player.downed_panel_params
	params.struggle_chance = 0.0
	LedgerSupport.grant_skill(self, _player.actor_id, "skill:tide", 30.0)
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)

	_arena.turn_controller.request_downed_action(
		_player.actor_id, "struggle", ContractLinkChecks.PAID_WITH_SKILL, "skill:tide"
	)

	assert_int(_panel_frames.size()).is_equal(1)
	assert_float(LedgerSupport.proficiency_of(_player.actor_id, "skill:tide")).is_equal_approx(
		30.0 - params.struggle_skill_cost, 0.001
	)


## Meditation (B1) restores only ceiling the panel spent, so
## only a ceiling payment is recorded as owed back. A skill or a scar payment
## leaves the record where it was.
func test_only_a_ceiling_payment_is_recorded_for_meditation_to_restore() -> void:
	var params := _player.downed_panel_params
	LedgerSupport.grant_skill(self, _player.actor_id, "skill:tide", 30.0)
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)
	assert_float(_player._downed_ceiling_spent).is_equal_approx(0.0, 0.001)

	_arena.turn_controller.request_downed_action(
		_player.actor_id, "call_out", ContractLinkChecks.PAID_WITH_SKILL, "skill:tide"
	)
	assert_float(_player._downed_ceiling_spent).is_equal_approx(0.0, 0.001)

	_arena.turn_controller.request_downed_action(
		_player.actor_id, "call_out", ContractLinkChecks.PAID_WITH_SCAR
	)
	assert_float(_player._downed_ceiling_spent).is_equal_approx(0.0, 0.001)

	_arena.turn_controller.request_downed_action(_player.actor_id, "call_out")
	assert_float(_player._downed_ceiling_spent).is_equal_approx(params.call_out_cost, 0.001)
	assert_int(_panel_frames.size()).is_equal(3)


## D-DEATH's fallthrough asks every source, not the ceiling alone: a body whose
## ceiling covers nothing but that still holds a proficient skill is left downed
## with its panel open.
func test_a_body_a_skill_can_still_pay_for_is_not_fallen_through() -> void:
	LedgerSupport.grant_skill(self, _player.actor_id, "skill:tide", 30.0)
	assert_bool(DownedResolver.can_afford_any(1.0, _player.downed_panel_params)).is_false()
	assert_bool(DownedResolver.can_afford_any(1.0, _player.downed_panel_params, true)).is_true()

	TestSupport.down_player(self, _player, 1.0)

	assert_bool(_player.is_dead).is_false()
	var panel := _player.screens.downed_panel()
	panel._process(0.0)
	assert_bool(panel.is_open()).is_true()


## RFC 0007 D-SACRIFICE: the source picker is one flat list — the ceiling, a scar,
## then each skill the body holds, in the ledger's order — on the panel and the
## touch surface alike. A new skill adds one entry at the end. A spent one is
## still offered, since let go may keep it (RFC 0007 B3), though it pays for
## nothing (`test_an_option_no_source_can_pay_is_refused_on_the_authority`).
func test_the_source_picker_is_one_flat_list_on_every_surface() -> void:
	LedgerSupport.grant_skill(self, _player.actor_id, "skill:tide", 30.0)
	LedgerSupport.grant_skill(self, _player.actor_id, "skill:spent", 0.0)
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)
	var panel := _player.screens.downed_panel()
	panel._process(0.0)
	var controls: TouchControls = auto_free(TouchControls.new())
	add_child(controls)
	controls.size = Vector2(1152.0, 648.0)
	controls.player = _player

	var expected: Array[Dictionary] = [
		DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_DEFAULT),
		DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_SCAR),
		DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_SKILL, "skill:tide"),
		DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_SKILL, "skill:spent"),
	]
	assert_array(panel.source_entries()).is_equal(expected)
	assert_array(controls._downed_source_actions()).is_equal(expected)

	LedgerSupport.grant_skill(self, _player.actor_id, "skill:ember", 5.0)
	panel._process(0.0)
	expected.append(DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_SKILL, "skill:ember"))
	assert_array(panel.source_entries()).is_equal(expected)
	assert_array(controls._downed_source_actions()).is_equal(expected)
	for entry: Dictionary in expected:
		assert_object(panel.source_button_for(entry)).is_not_null()


## D-INPUT for the source: a skill chosen on the panel's source row, then an
## option by button or number key, and a skill tapped on the touch source row,
## then an option tapped, each forward that exact skill to the one resolver.
func test_a_chosen_skill_is_forwarded_exactly_by_every_surface() -> void:
	var params := _player.downed_panel_params
	params.struggle_chance = 0.0
	LedgerSupport.grant_skill(self, _player.actor_id, "skill:low", 40.0)
	LedgerSupport.grant_skill(self, _player.actor_id, "skill:high", 90.0)
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)
	var panel := _player.screens.downed_panel()
	panel._process(0.0)
	var controls: TouchControls = auto_free(TouchControls.new())
	add_child(controls)
	controls.size = Vector2(1152.0, 648.0)
	controls.player = _player

	var low := DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_SKILL, "skill:low")
	panel.source_button_for(low).pressed.emit()
	panel.button_for("struggle").pressed.emit()
	var key := InputEventKey.new()
	key.pressed = true
	key.physical_keycode = KEY_1
	panel._unhandled_input(key)
	_tap(controls.downed_source_button_center(low))
	_tap(controls.button_center("struggle"))

	assert_int(_panel_frames.size()).is_equal(3)
	for frame: Dictionary in _panel_frames:
		assert_str(str(frame["paid_with"])).is_equal(ContractLinkChecks.PAID_WITH_SKILL)
		assert_str(str(frame["skill_id"])).is_equal("skill:low")
	assert_float(LedgerSupport.proficiency_of(_player.actor_id, "skill:high")).is_equal_approx(
		90.0, 0.001
	)
	assert_float(_player.hp_max).is_equal_approx(TestSupport.ROOMY_CEILING, 0.001)


## #352: a keyboard-only player has no way to reach a scar or a skill payer —
## the source row only responds to a click or a touch tap. The cycle key walks
## the same `_select_entry` every other surface already uses (D-INPUT), one
## entry per press, in `source_entries()` order, wrapping back to the ceiling.
func test_a_key_press_cycles_the_selected_source() -> void:
	LedgerSupport.grant_skill(self, _player.actor_id, "skill:tide", 30.0)
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)
	var panel := _player.screens.downed_panel()
	panel._process(0.0)
	var ceiling := DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_DEFAULT)
	var scar := DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_SCAR)
	var tide := DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_SKILL, "skill:tide")
	assert_array(panel.source_entries()).is_equal([ceiling, scar, tide])

	var cycle := InputEventKey.new()
	cycle.pressed = true
	cycle.physical_keycode = DownedPanel.CYCLE_SOURCE_KEY

	for entry: Dictionary in [scar, tide, ceiling]:
		panel._unhandled_input(cycle)
		panel._process(0.0)
		(
			assert_bool(panel.source_button_for(entry).button_pressed)
			. override_failure_message("cycling did not land on %s" % str(entry))
			. is_true()
		)


## The same echo guard the option-key branch already has: a held key does not
## advance the source twice.
func test_a_held_cycle_key_does_not_advance_the_source_twice() -> void:
	LedgerSupport.grant_skill(self, _player.actor_id, "skill:tide", 30.0)
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)
	var panel := _player.screens.downed_panel()
	panel._process(0.0)

	var cycle := InputEventKey.new()
	cycle.pressed = true
	cycle.physical_keycode = DownedPanel.CYCLE_SOURCE_KEY
	panel._unhandled_input(cycle)
	panel._process(0.0)
	var scar := DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_SCAR)
	assert_bool(panel.source_button_for(scar).button_pressed).is_true()

	cycle.echo = true
	panel._unhandled_input(cycle)
	panel._process(0.0)
	(
		assert_bool(panel.source_button_for(scar).button_pressed)
		. override_failure_message("an echoed cycle key advanced the source")
		. is_true()
	)


## An option key resolves its option exactly as before and never touches the
## selected source.
func test_an_option_key_still_resolves_and_leaves_the_source_untouched() -> void:
	LedgerSupport.grant_skill(self, _player.actor_id, "skill:tide", 30.0)
	_player.downed_panel_params.struggle_chance = 0.0
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)
	var panel := _player.screens.downed_panel()
	panel._process(0.0)

	var key := InputEventKey.new()
	key.pressed = true
	key.physical_keycode = KEY_1
	panel._unhandled_input(key)

	assert_int(_panel_frames.size()).is_equal(1)
	assert_str(str(_panel_frames[-1]["option"])).is_equal("struggle")
	(
		assert_bool(
			(
				panel
				. source_button_for(DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_DEFAULT))
				. button_pressed
			)
		)
		. is_true()
	)


## #360: struggle, aggress and escape show the odds `DownedResolver.chance_for`
## actually resolves against, so the ratchet's lowered chance is visible on the
## button and not just in the resolver.
func test_struggle_aggress_and_escapes_buttons_show_their_chance_for_the_current_downing_ordinal(
) -> void:
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)
	var panel := _player.screens.downed_panel()
	panel._process(0.0)
	var params := _player.downed_panel_params
	for option: String in [DownedResolver.STRUGGLE, DownedResolver.AGGRESS, DownedResolver.ESCAPE]:
		var expected := "%d%%" % roundi(DownedResolver.chance_for(option, params, 1) * 100.0)
		(
			assert_str(panel.button_for(option).text)
			. override_failure_message("%s button missing its chance %s" % [option, expected])
			. contains(expected)
		)


## Call out is never rolled (D-EMBER); showing a percentage next to it would
## read as odds nothing computes. It marks its cell "ember" instead.
func test_call_out_shows_no_percentage() -> void:
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)
	var panel := _player.screens.downed_panel()
	panel._process(0.0)
	var text := panel.button_for(DownedResolver.CALL_OUT).text
	assert_str(text).not_contains("%")
	assert_str(text).contains("ember")


## Let go pays nothing and has never shown a second field (#360 Decisions):
## regression pin that adding chance display elsewhere did not add one here.
func test_let_go_shows_no_percentage() -> void:
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)
	var panel := _player.screens.downed_panel()
	panel._process(0.0)
	assert_str(panel.button_for(DownedResolver.LET_GO).text).not_contains("%")


## The layout decision (#360): buttons grow to fit the longest label rather
## than clipping it, so every option's minimum size must still fit inside its
## configured width at its worst case — a 100% chance, the longest percentage.
func test_every_option_buttons_minimum_size_fits_its_configured_width() -> void:
	var params := _player.downed_panel_params
	params.struggle_chance = 1.0
	params.aggress_chance = 1.0
	params.escape_chance = 1.0
	TestSupport.down_player(self, _player, TestSupport.ROOMY_CEILING)
	var panel := _player.screens.downed_panel()
	panel._process(0.0)
	for option: String in DownedResolver.OPTIONS:
		var button := panel.button_for(option)
		(
			assert_float(button.get_minimum_size().x)
			. override_failure_message(
				(
					"%s button's minimum width %.1f exceeds BUTTON_WIDTH_PX %.1f (label %s)"
					% [
						option,
						button.get_minimum_size().x,
						DownedPanel.BUTTON_WIDTH_PX,
						button.text,
					]
				)
			)
			. is_less_equal(DownedPanel.BUTTON_WIDTH_PX)
		)


func _tap(at: Vector2) -> void:
	var touch := InputEventScreenTouch.new()
	touch.index = 0
	touch.position = at
	touch.pressed = true
	get_viewport().push_input(touch)
	touch.pressed = false
	get_viewport().push_input(touch)


## Exactly one new frame since `before`, naming `option` — a surface that asked
## nothing, or asked twice, fails here rather than passing on an older frame.
func _assert_resolved(option: String, surface: String, before: int) -> void:
	(
		assert_bool(
			_panel_frames.size() == before + 1 and str(_panel_frames[-1]["option"]) == option
		)
		. override_failure_message("%s did not resolve %s exactly once" % [surface, option])
		. is_true()
	)
