extends GdUnitTestSuite

# D-DOWNED's panel as B2 builds it (#258): a downed player is offered struggle,
# aggress, escape and call out. Each option resolves on the authority through
# `TurnBasedCombat.request_downed_action`, spends its cost off `hp_max` rather
# than off the empty pool, and reports one `panel_resolved` frame. When the
# ceiling covers no option, no panel opens and no frame is sent: the body falls
# through to the ordinary death (D-DEATH), never to a fifth option.

## Far past any fixture's `hp_max`, `_ROOMY_CEILING` included, so a single call is
## always the emptying blow.
const _KILLING_BLOW := 1.0e6
## Inside strike reach of a player standing at the origin.
const _IN_STRIKE_REACH := Vector2(30.0, 0.0)
const _KILLER_ID := "enemy:downer"
const _PRESS_ACTIONS: Array[String] = ["strike", "observe", "move_left"]
## Ceiling a fixture starts from when it wants room for many spends.
const _ROOMY_CEILING := 1000.0

var _arena: Arena
var _player: PlayerActor
var _panel_frames: Array = []


func before_test() -> void:
	EventSink.clear()
	_panel_frames = []
	EventSink.panel_resolved_submitted.connect(_record_panel)
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_player = auto_free(TestSupport.make_player())
	_arena.actors.add_child(_player, true)
	_player.global_position = Vector2.ZERO


func after_test() -> void:
	for action: String in _PRESS_ACTIONS:
		Input.action_release(action)
	EventSink.panel_resolved_submitted.disconnect(_record_panel)
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


## The panel's four names are drawn from the contract's closed set, in the
## contract's order — the order the number keys and the touch buttons are laid
## out in. The contract names a fifth, `let_go` (RFC 0007 S1), before the panel
## offers it: making it playable is B3's, so until then the panel's options are
## a prefix of the contract's rather than all of them.
func test_the_panel_offers_the_contracts_options_in_its_order() -> void:
	var contract_options := ContractLoader.downed_options()
	assert_array(DownedResolver.OPTIONS).is_equal(["struggle", "aggress", "escape", "call_out"])
	(
		assert_array(contract_options.slice(0, DownedResolver.OPTIONS.size()))
		. override_failure_message(
			"the panel's options must lead the contract's, in order: %s" % str(contract_options)
		)
		. is_equal(DownedResolver.OPTIONS)
	)


## The acceptance criterion itself, and the operator's pin on it: a *player's*
## panel choice reports its frame, although a player never carries a persona.
## Every option spends exactly its cost off the ceiling, and the frame it reports
## validates on its own and wrapped as a link message.
func test_a_players_every_option_spends_and_emits_a_contract_valid_frame() -> void:
	assert_str(_player.persona_id).is_empty()
	var params := _player.downed_panel_params
	for option: String in DownedResolver.OPTIONS:
		TestSupport.down_player(self, _player, _ROOMY_CEILING)
		var cost := DownedResolver.cost_for(option, params)
		var before := _panel_frames.size()

		_arena.turn_controller.request_downed_action(_player.actor_id, option)

		(
			assert_float(_player.hp_max)
			. override_failure_message("%s did not spend exactly its cost off hp_max" % option)
			. is_equal_approx(_ROOMY_CEILING - cost, 0.001)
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
	TestSupport.down_player(self, _player, _ROOMY_CEILING)
	var cost := DownedResolver.cost_for("call_out", _player.downed_panel_params)

	for _attempt: int in 5:
		_arena.turn_controller.request_downed_action(_player.actor_id, "call_out")

	assert_int(_panel_frames.size()).is_equal(5)
	for frame: Dictionary in _panel_frames:
		assert_str(str(frame["outcome"])).is_equal("fail")
	assert_float(_player.hp_max).is_equal_approx(_ROOMY_CEILING - cost * 5.0, 0.001)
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
	TestSupport.down_player(self, _player, _ROOMY_CEILING)

	_arena.turn_controller.request_downed_action(_player.actor_id, "call_out")

	assert_str(str(_panel_frames[-1]["outcome"])).is_equal("fail")
	assert_bool(_player.is_downed).is_true()
	assert_int(_arena.run_state.embers).is_equal(0)


## D-EMBER: an ember available when the call-out lands restores the body and is
## spent from the run's shared ledger.
func test_call_out_with_an_ember_available_restores_the_body_and_spends_the_ember() -> void:
	_arena.run_state.embers = 1
	TestSupport.down_player(self, _player, _ROOMY_CEILING)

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
	TestSupport.down_player(self, _player, _ROOMY_CEILING)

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
	params.call_out_cost = _ROOMY_CEILING
	_arena.run_state.embers = 1
	TestSupport.down_player(self, _player, _ROOMY_CEILING)

	_arena.turn_controller.request_downed_action(_player.actor_id, "call_out")

	assert_str(str(_panel_frames[-1]["outcome"])).is_equal("success")
	assert_int(_arena.run_state.embers).is_equal(0)
	assert_bool(_player.is_downed).is_false()
	assert_bool(_player.is_dead).is_true()


## Same shape as a downed body's refused battle action: the request changes
## nothing and reports nothing, and the body is still offered what it can pay.
func test_an_option_costing_more_than_the_ceiling_is_a_no_op() -> void:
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
	TestSupport.down_player(self, _player, _ROOMY_CEILING)

	for option: String in ["strike", "Struggle", "call out", "surrender", ""]:
		_arena.turn_controller.request_downed_action(_player.actor_id, option)

	assert_float(_player.hp_max).is_equal_approx(_ROOMY_CEILING, 0.001)
	assert_array(_panel_frames).is_empty()
	assert_bool(_player.is_downed).is_true()


## Honoured for the caller's own body only, and only while it is downed, so a
## repeat after the body stood back up is a no-op without a latch.
func test_a_request_for_another_body_or_a_standing_one_is_a_no_op() -> void:
	_player.downed_panel_params.struggle_chance = 1.0
	TestSupport.down_player(self, _player, _ROOMY_CEILING)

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
	TestSupport.down_player(self, _player, _ROOMY_CEILING)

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
	TestSupport.down_player(self, _player, _ROOMY_CEILING)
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
	TestSupport.down_player(self, _player, _ROOMY_CEILING)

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

	_player.downed_panel_params.aggress_cost = 50.0
	TestSupport.down_player(self, _player, 40.0)
	panel._process(0.0)

	assert_bool(panel.is_open()).is_true()
	assert_bool(panel.button_for("aggress").disabled).is_true()
	assert_bool(panel.button_for("struggle").disabled).is_false()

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
	TestSupport.down_player(self, _player, _ROOMY_CEILING)
	var panel := _player.screens.downed_panel()
	panel._process(0.0)
	var controls: TouchControls = auto_free(TouchControls.new())
	add_child(controls)
	controls.size = Vector2(1152.0, 648.0)
	controls.player = _player
	assert_array(controls.visible_button_actions()).is_equal(DownedResolver.OPTIONS)

	for index: int in DownedResolver.OPTIONS.size():
		var option: String = DownedResolver.OPTIONS[index]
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

	assert_int(_panel_frames.size()).is_equal(DownedResolver.OPTIONS.size() * 3)
	assert_bool(_player.is_downed).is_true()


## D-AUTH: an ember spent on the authority to answer a call-out replicates to
## every peer, the same one-call sync path (`Arena._sync_run_state_to_all_players`)
## every other `RunState` counter uses. The request itself comes in as a genuine
## remote RPC from the client, the same as the codebase's other authority-only
## request tests, so the server resolves the sender from the network, not from
## a locally-assumed peer id.
func test_call_out_ember_decrement_replicates_to_every_peer() -> void:
	var net := TestSupport.NetLoopback.new(get_tree())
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
	server_body.hp_max = _ROOMY_CEILING
	server_body.hp = _ROOMY_CEILING
	server_body.take_damage(_KILLING_BLOW, _KILLER_ID)
	assert_bool(server_body.is_downed).is_true()

	net.client_arena.turn_controller.request_downed_action.rpc_id(
		1, server_body.actor_id, "call_out"
	)

	await net.pump_until(func() -> bool: return net.client_arena.run_state.embers == 1)
	assert_int(net.server_arena.run_state.embers).is_equal(1)
	assert_int(net.client_arena.run_state.embers).is_equal(1)

	net.teardown()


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


func _record_panel(payload: Dictionary) -> void:
	_panel_frames.append(payload)
