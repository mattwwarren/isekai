extends GdUnitTestSuite

# D-ORDER as B6 builds it (#262): the authority keeps one turn queue for every
# player in a fight, by the same rule that governs one. A second player is
# another body with decisions, not a second clock, so entering a fight waits its
# turn rather than taking it, and the order rotates round-robin. On their own
# turn a living player may spend it standing up a downed ally whose call-out
# went unanswered (D-DOWNED, D-EMBER).

## Inside strike reach of a player standing at its fight's origin.
const _ENEMY_OFFSET := Vector2(40.0, 0.0)
## Well past observe's reach, so each player's hostile is its own fight and
## each tell is scoped to one body.
const _FIGHT_SPACING := Vector2(2000.0, 0.0)
## Where the loopback's remote body stands, one fight's width from the host.
const _REMOTE_AT := Vector2(2000.0, 0.0)
const _POSITION_EPSILON := 1.0

var _arena: Arena
var _panel_frames: Array = []
var _enemies: Dictionary = {}


func before_test() -> void:
	EventSink.clear()
	DamageNumbers.clear()
	_panel_frames = []
	_enemies = {}
	EventSink.panel_resolved_submitted.connect(_record_panel)
	_arena = auto_free(TestSupport.make_arena())
	add_child(_arena)
	_arena.turn_controller.enabled = true


func after_test() -> void:
	EventSink.panel_resolved_submitted.disconnect(_record_panel)
	EventSink.clear()
	DamageNumbers.clear()
	TestSupport.assert_input_flag_clear(self)


## The regression itself: before B6, whichever player polled `is_player_turn`
## last restarted the battle around itself, so a second player's own poll
## stole the turn and wiped the first player's prepared tell.
func test_a_second_player_entering_combat_waits_its_turn_instead_of_stealing_it() -> void:
	var a := _player_in_own_fight("player:a", 0)
	var b := _player_in_own_fight("player:b", 1)
	var turns := _arena.turn_controller

	assert_bool(turns.is_player_turn(a)).is_true()
	assert_int(turns.turn_index).is_equal(1)
	assert_int(turns.pending_attack_count(a)).is_equal(1)

	(
		assert_bool(turns.is_player_turn(b))
		. override_failure_message("a second player's poll took the turn from the first")
		. is_false()
	)
	assert_int(turns.turn_index).is_equal(1)
	assert_int(turns.pending_attack_count(a)).is_equal(1)
	assert_bool(turns.is_player_turn(a)).is_true()
	assert_bool(turns.can_player_act(b)).is_false()
	assert_dict(b.verb_controller.resolve("observe", {"target": _enemies[b]})).is_empty()


## Round-robin, not a one-shot swap: three full rounds, each decision handing
## the turn to the other player and advancing the one shared clock.
func test_two_players_in_one_fight_alternate_turns_in_a_stable_order() -> void:
	var a := _player_in_own_fight("player:a", 0)
	var b := _player_in_own_fight("player:b", 1)
	var turns := _arena.turn_controller
	assert_bool(turns.is_player_turn(a)).is_true()
	assert_bool(turns.is_player_turn(b)).is_false()

	for round_number: int in 3:
		a.verb_controller.resolve("observe", {"target": _enemies[a]})
		assert_int(turns.turn_index).is_equal(2 + round_number * 2)
		(
			assert_bool(turns.is_player_turn(b))
			. override_failure_message(
				"round %d: A's decision did not hand B the turn" % round_number
			)
			. is_true()
		)
		assert_bool(turns.is_player_turn(a)).is_false()

		b.verb_controller.resolve("observe", {"target": _enemies[b]})
		assert_int(turns.turn_index).is_equal(3 + round_number * 2)
		(
			assert_bool(turns.is_player_turn(a))
			. override_failure_message(
				"round %d: B's decision did not hand A the turn" % round_number
			)
			. is_true()
		)
		assert_bool(turns.is_player_turn(b)).is_false()


## B3 (#948), R7: a shock delays a hostile only. It moves neither player's
## `next_at`, so the round-robin keeps its order, and a shock on a player
## attaches nothing (player delay is a design, tracked in #959).
func test_a_delayed_hostile_does_not_reorder_the_players_and_a_shocked_player_is_untouched(
) -> void:
	var a := _player_in_own_fight("player:a", 0)
	var b := _player_in_own_fight("player:b", 1)
	var turns := _arena.turn_controller
	var a_next := a.next_at
	var b_next := b.next_at

	BlowRider.attach(_enemies[a], "shock", 4.0)

	assert_int((_enemies[a] as EnemySquare).next_at).is_greater(0)
	assert_int(a.next_at).is_equal(a_next)
	assert_int(b.next_at).is_equal(b_next)
	for round_number: int in 3:
		a.verb_controller.resolve("observe", {"target": _enemies[a]})
		(
			assert_bool(turns.is_player_turn(b))
			. override_failure_message(
				"round %d: A's decision did not hand B the turn" % round_number
			)
			. is_true()
		)
		assert_array(turns._turn_queue).is_equal([b, a])
		b.verb_controller.resolve("observe", {"target": _enemies[b]})
		(
			assert_bool(turns.is_player_turn(a))
			. override_failure_message(
				"round %d: B's decision did not hand A the turn" % round_number
			)
			. is_true()
		)
		assert_array(turns._turn_queue).is_equal([a, b])

	var queue: Array = turns._turn_queue.duplicate()
	var b_before := b.next_at
	BlowRider.attach(b, "shock", 4.0)
	assert_int(b.next_at).is_equal(b_before)
	assert_array(turns._turn_queue).is_equal(queue)


## One player's fight ending is not everyone's: the leaver drops out of the
## queue, the next player's turn opens where the clock stood, and the fight
## goes on counting rather than restarting at turn one.
func test_a_player_leaving_combat_mid_queue_does_not_end_the_other_players_battle() -> void:
	var a := _player_in_own_fight("player:a", 0)
	var b := _player_in_own_fight("player:b", 1)
	var turns := _arena.turn_controller
	assert_bool(turns.is_player_turn(a)).is_true()
	assert_bool(turns.is_player_turn(b)).is_false()
	a.verb_controller.resolve("observe", {"target": _enemies[a]})
	b.verb_controller.resolve("observe", {"target": _enemies[b]})
	assert_int(turns.turn_index).is_equal(3)
	assert_bool(turns.is_player_turn(a)).is_true()

	# A's only opponent falls while A holds the turn: A is no longer in a fight.
	var gone: EnemySquare = _enemies[a]
	gone.hp = 0.0
	turns._physics_process(0.0)

	(
		assert_bool(turns._battle_started)
		. override_failure_message("A leaving ended B's battle too")
		. is_true()
	)
	assert_int(turns.turn_index).is_equal(3)
	assert_bool(turns.is_player_turn(b)).is_true()
	assert_int(turns.pending_attack_count(b)).is_equal(1)
	assert_bool(gone.has_pending_turn_attack()).is_false()

	b.verb_controller.resolve("observe", {"target": _enemies[b]})

	assert_bool(turns._battle_started).is_true()
	assert_int(turns.turn_index).is_equal(4)
	assert_bool(turns.is_player_turn(b)).is_true()


## Acceptance criterion 3: one player is a queue of one, and a fight of one reads
## exactly as it did before the queue — the same tell on entry, the same
## answer-then-response on a decision.
func test_a_single_player_fight_is_unchanged() -> void:
	var solo := _player_in_own_fight("player:solo", 0)
	var enemy: EnemySquare = _enemies[solo]
	var turns := _arena.turn_controller

	assert_bool(turns.is_player_turn(solo)).is_true()
	assert_int(turns.turn_index).is_equal(1)
	assert_int(turns.pending_attack_count(solo)).is_equal(1)
	assert_bool(enemy.has_pending_turn_attack()).is_true()
	assert_int(enemy.state).is_equal(EnemySquare.State.TELEGRAPH)
	assert_float(enemy.telegraph_progress()).is_equal_approx(0.0, 0.001)

	var before_hp := solo.hp
	solo.verb_controller.resolve("dodge", {})

	(
		assert_float(solo.hp)
		. override_failure_message("a turn dodge should answer the already-visible strike")
		. is_equal_approx(before_hp, 0.001)
	)
	assert_int(turns.turn_index).is_equal(2)
	assert_int(turns.pending_attack_count(solo)).is_equal(1)
	assert_array(EventSink.events()).has_size(2)
	assert_str(EventSink.events()[0]["verb"]).is_equal("dodge")
	assert_str(EventSink.events()[1]["verb"]).is_equal("strike")


## The living answer: a downed ally's call-out that no ember paid for stays
## open, and a living player standing it up spends their own turn on it. The
## frame is the same `panel_resolved` shape B2 reports, as a success costing
## nothing — the downed body already paid when it called.
func test_a_living_player_can_spend_a_turn_answering_a_downed_allys_call_out() -> void:
	var a := _called_out_ally()
	var b: PlayerActor = _arena.actor_for_id("player:b")
	var c: PlayerActor = _arena.actor_for_id("player:c")
	var turns := _arena.turn_controller
	var turn := turns.turn_index
	var frames_before := _panel_frames.size()

	_ask_as(b)
	turns.request_answer_call_out(b.actor_id, a.actor_id)

	assert_bool(a.is_downed).is_false()
	assert_bool(a.awaiting_call_out).is_false()
	assert_str(a.downed_by).is_empty()
	assert_float(a.hp).is_equal_approx(
		minf(a.downed_panel_params.call_out_stand_hp, a.hp_max), 0.001
	)
	assert_int(_arena.run_state.embers).is_equal(0)
	assert_int(_panel_frames.size()).is_equal(frames_before + 1)
	var frame: Dictionary = _panel_frames[-1]
	assert_str(str(frame["actor"])).is_equal(a.actor_id)
	assert_str(str(frame["option"])).is_equal(DownedResolver.CALL_OUT)
	assert_str(str(frame["outcome"])).is_equal(DownedResolver.SUCCESS)
	assert_float(float(frame["cost"])).is_equal_approx(0.0, 0.001)
	assert_float(float(frame["hp_max"])).is_equal_approx(a.hp_max, 0.001)
	assert_array(ContractLoader.validate("panel_resolved", frame)).is_empty()

	(
		assert_int(turns.turn_index)
		. override_failure_message("answering a call-out did not spend the responder's turn")
		. is_equal(turn + 1)
	)
	assert_bool(turns.is_player_turn(c)).is_true()
	assert_bool(turns.is_player_turn(b)).is_false()


## Only on the responder's own turn, and only for the responder's own body —
## the same no-op-without-a-latch shape `request_downed_action` has.
func test_answering_a_call_out_is_a_no_op_off_the_responders_own_turn() -> void:
	var a := _called_out_ally()
	var b: PlayerActor = _arena.actor_for_id("player:b")
	var c: PlayerActor = _arena.actor_for_id("player:c")
	var turns := _arena.turn_controller
	var turn := turns.turn_index
	var frames_before := _panel_frames.size()
	var turn_player_before := turns._turn_player
	var phase_before := turns.phase

	# C is in the fight and queued, but it is B's turn.
	_ask_as(c)
	turns.request_answer_call_out(c.actor_id, a.actor_id)
	# B's peer naming C's body is not C asking.
	_ask_as(b)
	turns.request_answer_call_out(c.actor_id, a.actor_id)

	assert_bool(a.is_downed).is_true()
	assert_bool(a.awaiting_call_out).is_true()
	assert_int(_panel_frames.size()).is_equal(frames_before)
	assert_int(turns.turn_index).is_equal(turn)
	assert_bool(turns.is_player_turn(b)).is_true()
	(
		assert_object(turns._turn_player)
		. override_failure_message("a non-turn player's gated RPC changed whose turn it is")
		. is_same(turn_player_before)
	)
	(
		assert_int(turns.phase)
		. override_failure_message("a non-turn player's gated RPC changed the phase")
		. is_equal(phase_before)
	)


## #635 (R11): an idle-protected body's call-out answer is the input that ends
## its protection and queues it at the back at that moment; off its turn the
## answer itself is still refused, so nothing else changes.
func test_a_call_out_answer_releases_and_queues_a_host_body_last() -> void:
	var a := _called_out_ally()
	var b: PlayerActor = _arena.actor_for_id("player:b")
	var c: PlayerActor = _arena.actor_for_id("player:c")
	var turns := _arena.turn_controller
	TestSupport.expire_idle_turn(_arena)
	assert_bool(b.turn_idle_protected).is_true()
	assert_object(turns._turn_player).is_same(c)
	var turn := turns.turn_index
	var frames_before := _panel_frames.size()

	_ask_as(b)
	turns.request_answer_call_out(b.actor_id, a.actor_id)

	assert_bool(b.turn_idle_protected).is_false()
	assert_array(turns._turn_queue).contains_exactly([c, b])
	assert_bool(a.is_downed).is_true()
	assert_bool(a.awaiting_call_out).is_true()
	assert_int(_panel_frames.size()).is_equal(frames_before)
	assert_int(turns.turn_index).is_equal(turn)


## A living player cannot stand up any downed body for free — only one that
## asked, and whose ask is still open.
func test_answering_with_no_open_call_out_is_a_no_op() -> void:
	var b := _player_in_own_fight("player:b", 1)
	var c := _player_in_own_fight("player:c", 2)
	var a := _lone_player("player:a", -_FIGHT_SPACING)
	var turns := _arena.turn_controller
	assert_bool(turns.is_player_turn(b)).is_true()
	assert_bool(turns.is_player_turn(c)).is_false()
	TestSupport.down_player(self, a, TestSupport.ROOMY_CEILING)
	assert_bool(a.awaiting_call_out).is_false()
	var turn := turns.turn_index

	_ask_as(b)
	turns.request_answer_call_out(b.actor_id, a.actor_id)
	turns.request_answer_call_out(b.actor_id, c.actor_id)

	assert_bool(a.is_downed).is_true()
	assert_bool(c.is_downed).is_false()
	assert_array(_panel_frames).is_empty()
	assert_int(turns.turn_index).is_equal(turn)
	assert_bool(turns.is_player_turn(b)).is_true()


## D-INPUT: the number key, the action panel's button, and the touch button ask
## the same resolver with no rule of their own, and each is offered only while a
## call-out is open.
func test_keyboard_panel_and_touch_answer_through_the_same_request() -> void:
	var a := _called_out_ally()
	# This loop downs `a` again for each surface with no will recovery between
	# them, which is orthogonal to what is under test here (D-RATCHET, #376) --
	# zeroed so the downing-cost will roll never fires and steals a later
	# surface's call-out.
	a.downed_panel_params.downing_will_cost_base = 0.0
	a.downed_panel_params.downing_will_cost_step = 0.0
	var b: PlayerActor = _arena.actor_for_id("player:b")
	var c: PlayerActor = _arena.actor_for_id("player:c")
	var turns := _arena.turn_controller
	var menu: BattleActionMenu = auto_free(BattleActionMenu.new())
	menu.arena = _arena
	menu.player = b
	add_child(menu)
	var controls: TouchControls = auto_free(TouchControls.new())
	add_child(controls)
	controls.size = Vector2(1152.0, 648.0)
	controls.player = b

	for surface: String in ["the number key", "the panel button", "the touch button"]:
		if not a.is_downed:
			TestSupport.down_player(self, a, TestSupport.ROOMY_CEILING)
			_ask_as(a)
			turns.request_downed_action(a.actor_id, DownedResolver.CALL_OUT)
		_ask_as(b)
		assert_bool(turns.is_player_turn(b)).is_true()
		menu._process(0.0)
		assert_bool(menu._buttons[BattleActionMenu.ANSWER_ACTION].visible).is_true()
		assert_array(controls.visible_button_actions()).contains([TouchControls.ANSWER_ACTION])
		var before := _panel_frames.size()

		match surface:
			"the number key":
				var key := InputEventKey.new()
				key.pressed = true
				key.physical_keycode = KEY_6
				menu._unhandled_input(key)
			"the panel button":
				menu._buttons[BattleActionMenu.ANSWER_ACTION].pressed.emit()
			"the touch button":
				var touch := InputEventScreenTouch.new()
				touch.index = 0
				touch.position = controls.button_center(TouchControls.ANSWER_ACTION)
				touch.pressed = true
				get_viewport().push_input(touch)
				touch.pressed = false
				get_viewport().push_input(touch)

		(
			assert_bool(
				(
					_panel_frames.size() == before + 1
					and str(_panel_frames[-1]["option"]) == DownedResolver.CALL_OUT
					and not a.is_downed
				)
			)
			. override_failure_message("%s did not answer the call-out exactly once" % surface)
			. is_true()
		)
		menu.refresh()
		assert_bool(menu._buttons[BattleActionMenu.ANSWER_ACTION].visible).is_false()
		assert_array(controls.visible_button_actions()).not_contains([TouchControls.ANSWER_ACTION])
		# C's decision hands the turn back to B for the next surface.
		c.verb_controller.resolve("observe", {"target": _enemies[c]})


## An ask belongs to the downing it was made in: a body that called out, stood
## back up on its own, and went down again has asked nobody this time.
func test_a_call_out_left_open_does_not_carry_into_the_next_downing() -> void:
	var a := _called_out_ally()
	var b: PlayerActor = _arena.actor_for_id("player:b")
	var turns := _arena.turn_controller
	a.downed_panel_params.struggle_chance = 1.0
	turns.request_downed_action(a.actor_id, DownedResolver.STRUGGLE)
	assert_bool(a.is_downed).is_false()
	TestSupport.down_player(self, a, TestSupport.ROOMY_CEILING)
	var turn := turns.turn_index
	var frames_before := _panel_frames.size()

	assert_bool(a.awaiting_call_out).is_false()
	_ask_as(b)
	turns.request_answer_call_out(b.actor_id, a.actor_id)

	assert_bool(a.is_downed).is_true()
	assert_int(_panel_frames.size()).is_equal(frames_before)
	assert_int(turns.turn_index).is_equal(turn)


## "Every peer agrees" as D-AUTH makes it true: the authority alone owns the
## order, and what each decision did to each body replicates to every peer.
## The host decides locally; the remote body's decisions and its answer to the
## host's call-out come in as genuine RPCs, so the server resolves each sender
## from the network rather than from a locally-assumed peer id.
func test_two_players_across_a_real_loopback_agree_on_the_order_and_its_effects() -> void:
	var net := NetLoopback.new(get_tree())
	# The remote body's position is its own client's to predict (D-AUTH).
	var fight := await net.spawn_two_body_fight()
	assert_bool(fight.is_empty()).is_false()
	if fight.is_empty():
		net.teardown()
		return
	var client_remote: PlayerActor = fight["client_remote"]
	var server_remote: PlayerActor = fight["server_remote"]
	var server_host: PlayerActor = fight["server_host"]
	var client_host := net.client_arena.actor_for_peer(1)
	var turns := net.server_arena.turn_controller
	assert_bool(turns.is_player_turn(server_host)).is_true()
	assert_bool(turns.is_player_turn(server_remote)).is_false()
	assert_int(turns.turn_index).is_equal(1)

	turns.request_player_move(server_host.actor_id)
	assert_int(turns.turn_index).is_equal(2)
	assert_bool(turns.is_player_turn(server_remote)).is_true()
	assert_bool(turns.is_player_turn(server_host)).is_false()

	net.client_arena.turn_controller.request_player_move.rpc_id(1, server_remote.actor_id)
	await net.pump_until(func() -> bool: return turns.turn_index == 3)
	assert_int(turns.turn_index).is_equal(3)
	assert_bool(turns.is_player_turn(server_host)).is_true()
	assert_bool(turns.is_player_turn(server_remote)).is_false()
	(
		assert_bool(server_host.hp < server_host.hp_max and server_remote.hp < server_remote.hp_max)
		. override_failure_message("each fight's tell should have landed after its own decision")
		. is_true()
	)

	# The host goes down and calls out with no ember to pay; the open call-out
	# reaches the remote peer, and the host drops out of the order.
	TestSupport.down_player(self, server_host, TestSupport.ROOMY_CEILING)
	turns.request_downed_action(server_host.actor_id, DownedResolver.CALL_OUT)
	assert_bool(server_host.awaiting_call_out).is_true()
	await net.pump_until(
		func() -> bool: return client_host.is_downed and client_host.awaiting_call_out
	)
	assert_bool(client_host.awaiting_call_out).is_true()
	await net.pump_until(func() -> bool: return turns._turn_player == server_remote)
	assert_bool(turns.is_player_turn(server_remote)).is_true()

	net.client_arena.turn_controller.request_answer_call_out.rpc_id(
		1, server_remote.actor_id, server_host.actor_id
	)
	await net.pump_until(func() -> bool: return not client_host.is_downed)
	assert_bool(server_host.is_downed).is_false()
	assert_bool(server_host.awaiting_call_out).is_false()
	assert_int(turns.turn_index).is_equal(4)

	await net.pump_until(
		func() -> bool:
			return (
				_bodies_agree(server_host, client_host)
				and _bodies_agree(server_remote, client_remote)
			)
	)
	for pair: Array in [[server_host, client_host], [server_remote, client_remote]]:
		var server_body: PlayerActor = pair[0]
		var client_body: PlayerActor = pair[1]
		assert_float(client_body.hp).is_equal_approx(server_body.hp, 0.001)
		assert_bool(client_body.is_downed).is_equal(server_body.is_downed)
		assert_bool(client_body.awaiting_call_out).is_equal(server_body.awaiting_call_out)
		assert_vector(client_body.global_position).is_equal_approx(
			server_body.global_position, Vector2(_POSITION_EPSILON, _POSITION_EPSILON)
		)

	net.teardown()


## #360: `Actor.downing_ordinal` replicates alongside `is_downed` (D-AUTH), so a
## client's own mirror of "which downing this is" is never a stale read of
## `RunState.downing_counts` between floor transitions — it is stamped where
## `is_downed` is, in the same authority-only write.
func test_a_downed_players_downing_ordinal_replicates_to_every_peer() -> void:
	var net := NetLoopback.new(get_tree())
	var port := await net.connect_peers()
	assert_int(port).is_greater(0)
	if port <= 0:
		net.teardown()
		return
	var server_host := net.server_arena.floor_spawner.spawn_player(1) as PlayerActor
	await net.pump_until(func() -> bool: return net.client_arena.actor_for_peer(1) != null)
	var client_host := net.client_arena.actor_for_peer(1)
	assert_object(client_host).is_not_null()
	if client_host == null:
		net.teardown()
		return

	TestSupport.down_player(self, server_host, TestSupport.ROOMY_CEILING)

	await net.pump_until(func() -> bool: return client_host.is_downed)
	assert_int(client_host.downing_ordinal).is_equal(server_host.downing_ordinal)
	assert_int(server_host.downing_ordinal).is_equal(1)

	net.teardown()


## #432: the run clock is the authority's to advance (D-CLOCK, D-AUTH), and
## every peer reads it back through `Arena.now_tick()` to count down a break
## badge, a teach prompt or an observe reveal on the same deadline the authority
## stamped. A client whose clock stayed at zero would hold every one of those
## open forever.
func test_the_run_clock_advanced_on_the_authority_reaches_every_peer() -> void:
	var net := NetLoopback.new(get_tree())
	var port := await net.connect_peers()
	assert_int(port).is_greater(0)
	if port <= 0:
		net.teardown()
		return
	var server_host := net.server_arena.floor_spawner.spawn_player(1) as PlayerActor
	await net.pump_until(func() -> bool: return net.client_arena.actor_for_peer(1) != null)

	net.server_arena.turn_controller.advance_out_of_fight(server_host)
	var advanced := net.server_arena.now_tick()
	assert_int(advanced).is_greater(0)

	await net.pump_until(func() -> bool: return net.client_arena.now_tick() == advanced)
	(
		assert_int(net.client_arena.now_tick())
		. override_failure_message("a client's clock must read the tick the authority committed")
		. is_equal(advanced)
	)

	net.teardown()


## A peer that joins after the clock has moved gets the current tick on arrival,
## not only on the authority's next commit — its first frame counts down the
## same deadlines everyone else does.
func test_a_late_joining_peer_receives_the_run_clock_already_advanced() -> void:
	var net := NetLoopback.new(get_tree())
	var joined_at := 4200
	net.server_arena.turn_controller.current_tick = joined_at

	var port := await net.connect_peers()
	assert_int(port).is_greater(0)
	if port <= 0:
		net.teardown()
		return

	await net.pump_until(func() -> bool: return net.client_arena.now_tick() == joined_at)
	(
		assert_int(net.client_arena.now_tick())
		. override_failure_message("a late joiner must start from the authority's clock, not zero")
		. is_equal(joined_at)
	)

	net.teardown()


## Escape disengages only the escaping body: the fight the others are still in
## goes on, and the next queued player's turn opens without the clock restarting.
func test_escaping_while_downed_removes_only_that_player_from_the_queue() -> void:
	var a := _player_in_own_fight("player:a", 0)
	var b := _player_in_own_fight("player:b", 1)
	var turns := _arena.turn_controller
	turns.begin_battle(a)
	assert_bool(turns.is_player_turn(b)).is_false()
	var turn := turns.turn_index
	a.downed_panel_params.escape_chance = 1.0
	TestSupport.down_player(self, a, TestSupport.ROOMY_CEILING)

	_ask_as(a)
	turns.request_downed_action(a.actor_id, DownedResolver.ESCAPE)

	var frame: Dictionary = _panel_frames[-1]
	assert_str(str(frame["actor"])).is_equal(a.actor_id)
	assert_str(str(frame["option"])).is_equal(DownedResolver.ESCAPE)
	assert_str(str(frame["outcome"])).is_equal(DownedResolver.SUCCESS)
	assert_bool(a.is_downed).is_true()
	(
		assert_bool(turns._battle_started)
		. override_failure_message("one player's escape ended the fight B is still in")
		. is_true()
	)
	assert_bool(turns._turn_queue.has(a)).is_false()
	assert_bool(turns.is_player_turn(b)).is_true()
	assert_int(turns.turn_index).is_equal(turn)
	assert_int(turns.pending_attack_count(b)).is_equal(1)


## A disconnect is not a decision either: the leaving peer drops out of the
## queue exactly the way an escape does, and the fight the other peer is still
## in keeps its clock rather than restarting (#305).
func test_a_disconnecting_player_is_removed_from_the_queue_and_the_battle_continues() -> void:
	var a := _player_in_own_fight("player:a", 0)
	var b := _player_in_own_fight("player:b", 1)
	var turns := _arena.turn_controller
	a.owner_peer_id = 2
	b.owner_peer_id = 3
	turns.begin_battle(a)
	assert_bool(turns.is_player_turn(a)).is_true()
	assert_bool(turns.is_player_turn(b)).is_false()
	var turn := turns.turn_index

	_arena.despawn_player(a.owner_peer_id)

	assert_bool(turns._turn_queue.has(a)).is_false()
	# `despawn_player` only calls `queue_free()`, which Godot defers to the end
	# of the frame -- `is_queued_for_deletion()` is the synchronous, same-frame
	# read of that outcome. (`is_instance_valid(a)` would still read true here,
	# and awaiting a frame to make it read false is exactly the same-call-stack
	# trap `actor_for_peer` has: see `test_despawn_player_never_frees_an_enemy_
	# at_the_same_peer_id` in test_arena_spawn_order.gd.)
	(
		assert_bool(a.is_queued_for_deletion())
		. override_failure_message(
			"despawn_player did not queue the disconnecting player for deletion"
		)
		. is_true()
	)
	(
		assert_bool(turns._battle_started)
		. override_failure_message("one player's disconnect ended the fight B is still in")
		. is_true()
	)
	assert_int(turns.turn_index).is_equal(turn)
	assert_bool(turns.is_player_turn(b)).is_true()
	assert_int(turns.pending_attack_count(b)).is_equal(1)


## The required real-loopback case: the authority alone runs `despawn_player`
## (`GameBootstrap._on_peer_disconnected` calls it directly, with no request
## from the leaving peer), and only the leaving peer's slot drops out of the
## queue the host is still in.
func test_two_players_disconnect_across_a_real_loopback_removes_only_the_leaving_player() -> void:
	var net := NetLoopback.new(get_tree())
	var fight := await net.spawn_two_body_fight()
	assert_bool(fight.is_empty()).is_false()
	if fight.is_empty():
		net.teardown()
		return
	var client_remote: PlayerActor = fight["client_remote"]
	var server_remote: PlayerActor = fight["server_remote"]
	var server_host: PlayerActor = fight["server_host"]
	var turns := net.server_arena.turn_controller
	assert_bool(turns.is_player_turn(server_host)).is_true()
	assert_bool(turns.is_player_turn(server_remote)).is_false()
	assert_int(turns.turn_index).is_equal(1)
	var turn := turns.turn_index

	net.server_arena.despawn_player(client_remote.owner_peer_id)

	assert_bool(turns._turn_queue.has(server_remote)).is_false()
	# `despawn_player` only calls `queue_free()`, which Godot defers to the end
	# of the frame -- `is_queued_for_deletion()` is the synchronous, same-frame
	# read of that outcome, so this needs no awaited frame at all (a polled
	# `is_instance_valid` predicate on an already-freed capture is also its own
	# footgun: it re-evaluates a stale lambda capture every polled frame).
	(
		assert_bool(server_remote.is_queued_for_deletion())
		. override_failure_message(
			"despawn_player did not queue the disconnecting remote player for deletion"
		)
		. is_true()
	)
	(
		assert_bool(turns._battle_started)
		. override_failure_message("the remote peer's disconnect ended the host's own battle")
		. is_true()
	)
	assert_int(turns.turn_index).is_equal(turn)
	assert_bool(turns.is_player_turn(server_host)).is_true()

	net.teardown()


## #328: a remote player whose very first combat action is a move — never a
## verb — must still be joined to the shared queue (D-ORDER) the same way
## `_begin_or_join_battle` joins one whose first action is a verb (D-TURN).
## Deliberately does *not* pre-join `server_remote` the way the other
## real-loopback tests here do, so this reproduces the gap directly.
func test_a_remote_players_first_combat_action_being_a_move_joins_the_turn_queue() -> void:
	var net := NetLoopback.new(get_tree())
	var spawned := await net.spawn_client_owned_player()
	var client_remote := spawned as PlayerActor
	assert_object(client_remote).is_not_null()
	if client_remote == null:
		net.teardown()
		return
	var server_remote := net.server_arena.actor_for_peer(client_remote.owner_peer_id)
	assert_object(server_remote).is_not_null()
	if server_remote == null:
		net.teardown()
		return

	var turns := net.server_arena.turn_controller
	turns.enabled = true
	client_remote.position = _REMOTE_AT
	await net.pump_until(
		func() -> bool:
			return server_remote.global_position.distance_to(_REMOTE_AT) < _POSITION_EPSILON
	)
	var enemy := TestSupport.add_enemy_to_arena(
		net.server_arena, "enemy:remote-first-move", _REMOTE_AT + _ENEMY_OFFSET
	)
	enemy.set_physics_process(false)

	assert_bool(turns._turn_queue.is_empty()).is_true()

	# The remote peer's very first combat ask, ever: a move, not a verb.
	net.client_arena.turn_controller.request_player_move.rpc_id(1, server_remote.actor_id)
	await net.pump_until(func() -> bool: return not turns._turn_queue.is_empty())

	(
		assert_bool(turns._turn_queue.has(server_remote))
		. override_failure_message(
			(
				"a remote player's first combat action being a move should join it"
				+ " to the turn queue (#328)"
			)
		)
		. is_true()
	)
	# Joining an empty queue opens turn 1 and immediately spends it as the
	# move itself (`_begin_or_join_battle` then `_finish_player_move` in the
	# same handler call), the same as the local `request_player_move_step` ->
	# `player_move_resolved` path already does, so the clock is on turn 2.
	assert_int(turns.turn_index).is_equal(2)

	net.teardown()


## #328 (operator-approved scope addition): a remote player whose very first
## combat action is a pass — the broken-body fallback with nowhere to go, per
## `pass_player_turn`'s own doc comment — has the same shape and the same gap
## as the move case above: `request_pass_player_turn` calls `_finish_player_move`
## directly with no `_begin_or_join_battle` in between. Deliberately does *not*
## pre-join `server_remote`, so this reproduces the gap directly.
func test_a_remote_players_first_combat_action_being_a_pass_joins_the_turn_queue() -> void:
	var net := NetLoopback.new(get_tree())
	var spawned := await net.spawn_client_owned_player()
	var client_remote := spawned as PlayerActor
	assert_object(client_remote).is_not_null()
	if client_remote == null:
		net.teardown()
		return
	var server_remote := net.server_arena.actor_for_peer(client_remote.owner_peer_id)
	assert_object(server_remote).is_not_null()
	if server_remote == null:
		net.teardown()
		return

	var turns := net.server_arena.turn_controller
	turns.enabled = true
	client_remote.position = _REMOTE_AT
	await net.pump_until(
		func() -> bool:
			return server_remote.global_position.distance_to(_REMOTE_AT) < _POSITION_EPSILON
	)
	var enemy := TestSupport.add_enemy_to_arena(
		net.server_arena, "enemy:remote-first-pass", _REMOTE_AT + _ENEMY_OFFSET
	)
	enemy.set_physics_process(false)

	assert_bool(turns._turn_queue.is_empty()).is_true()

	# The remote peer's very first combat ask, ever: a pass, not a move or a verb.
	net.client_arena.turn_controller.request_pass_player_turn.rpc_id(1, server_remote.actor_id)
	await net.pump_until(func() -> bool: return not turns._turn_queue.is_empty())

	(
		assert_bool(turns._turn_queue.has(server_remote))
		. override_failure_message(
			(
				"a remote player's first combat action being a pass should join it"
				+ " to the turn queue (#328)"
			)
		)
		. is_true()
	)
	# Same as the move case above: joining an empty queue opens turn 1 and
	# the pass immediately spends it in the same handler call, landing on 2.
	assert_int(turns.turn_index).is_equal(2)

	net.teardown()


## Acceptance criterion 1: asking whether a player can act is a pure read. It
## must not itself start a fight or join the turn queue as a side effect —
## that is `_begin_or_join_battle`'s job, called explicitly at the few places a
## player's own body actually attempts to spend a turn.
func test_asking_about_a_player_has_no_side_effects() -> void:
	var a := _lone_player("player:a", Vector2.ZERO)
	auto_free(TestSupport.add_enemy_to_arena(_arena, "enemy:a", _ENEMY_OFFSET))
	var b := _lone_player("player:b", _FIGHT_SPACING)
	auto_free(TestSupport.add_enemy_to_arena(_arena, "enemy:b", _FIGHT_SPACING + _ENEMY_OFFSET))
	var turns := _arena.turn_controller

	assert_bool(turns._battle_started).is_false()
	assert_bool(turns._turn_queue.is_empty()).is_true()

	turns.is_player_turn(a)
	turns.can_player_act(b)
	turns.is_player_turn(b)
	turns.can_player_act(a)
	turns.is_player_turn(a)
	turns.is_player_turn(b)

	(
		assert_bool(turns._battle_started)
		. override_failure_message("asking whether a player can act started a battle")
		. is_false()
	)
	(
		assert_bool(turns._turn_queue.is_empty())
		. override_failure_message("asking whether a player can act joined the turn queue")
		. is_true()
	)
	assert_object(turns._turn_player).is_null()
	assert_int(turns.phase).is_equal(TurnBasedCombat.Phase.PLAYER)
	assert_int(turns.turn_index).is_equal(0)


## The Touch-point Contract's CONFIRMED verdict on `battle_action_menu.gd` and
## `touch_controls.gd` rests on Godot's per-frame ordering: every node's
## `_physics_process` for a frame completes before that frame's single
## `_process` runs, with no `process_priority` override anywhere in this
## codebase. This pins that the per-frame join `player_actor.gd`'s combat gate
## now performs always lands before the same-frame UI reads that depend on it —
## the host can act on the panel and the touch surface the very tick it enters
## combat range, not a tick late.
func test_a_host_entering_combat_range_can_act_on_the_ui_the_same_physics_tick_it_joins() -> void:
	# player_actor.gd's _physics_process holds movement/combat input until the
	# floor has loaded (the placeholder-floor guard); a bare test arena never
	# runs FloorLoader, so this is the same direct-field convention
	# test_game_over.gd:25 already uses to let a driven _physics_process reach
	# the combat gate below it.
	_arena._floor_loaded = true
	var player := _lone_player("player:lone", Vector2.ZERO)
	auto_free(TestSupport.add_enemy_to_arena(_arena, "enemy:lone", _ENEMY_OFFSET))
	var turns := _arena.turn_controller
	var menu: BattleActionMenu = auto_free(BattleActionMenu.new())
	menu.arena = _arena
	menu.player = player
	add_child(menu)
	var controls: TouchControls = auto_free(TouchControls.new())
	add_child(controls)
	controls.size = Vector2(1152.0, 648.0)
	controls.player = player

	assert_bool(turns._battle_started).is_false()

	player._physics_process(1.0 / 60.0)
	menu._process(0.0)
	controls._process(0.0)

	assert_bool(turns.is_player_turn(player)).is_true()
	(
		assert_bool((menu._buttons["strike"] as Button).disabled)
		. override_failure_message(
			"the panel's strike button should already be enabled the same tick combat starts"
		)
		. is_false()
	)
	(
		assert_bool(controls._can_choose_turn_action())
		. override_failure_message(
			"touch controls should already allow a turn action the same tick combat starts"
		)
		. is_true()
	)


## A player standing at fight `slot`, with its own hostile inside strike reach,
## explicitly joined into the turn queue the way a production caller would —
## `is_player_turn`/`can_player_act` no longer do this as a read side effect.
func _player_in_own_fight(actor_id: String, slot: int) -> PlayerActor:
	var at := _FIGHT_SPACING * float(slot)
	var player := _lone_player(actor_id, at)
	var enemy: EnemySquare = auto_free(
		TestSupport.add_enemy_to_arena(_arena, "enemy:%s" % actor_id, at + _ENEMY_OFFSET)
	)
	_enemies[player] = enemy
	_arena.turn_controller._begin_or_join_battle(player)
	return player


func _lone_player(actor_id: String, at: Vector2) -> PlayerActor:
	var player: PlayerActor = auto_free(TestSupport.make_player(actor_id))
	_arena.actors.add_child(player, true)
	player.global_position = at
	return player


## B and C queued in that order, B's turn open, and A — out of any fight — downed
## with a call-out no ember could pay for, so it stays open for a living answer.
func _called_out_ally() -> PlayerActor:
	var b := _player_in_own_fight("player:b", 1)
	var c := _player_in_own_fight("player:c", 2)
	var a := _lone_player("player:a", -_FIGHT_SPACING)
	var turns := _arena.turn_controller
	assert_bool(turns.is_player_turn(b)).is_true()
	assert_bool(turns.is_player_turn(c)).is_false()
	_arena.run_state.embers = 0
	TestSupport.down_player(self, a, TestSupport.ROOMY_CEILING)
	_ask_as(a)
	turns.request_downed_action(a.actor_id, DownedResolver.CALL_OUT)
	assert_str(str(_panel_frames[-1]["outcome"])).is_equal(DownedResolver.FAIL)
	assert_bool(a.is_downed).is_true()
	assert_bool(a.awaiting_call_out).is_true()
	return a


## A local-only arena has one peer, so every request arrives from peer 1 and the
## authority resolves the asker as `actor_for_peer(1)`. This hands peer 1 to the
## asking body and a distinct peer to every other, the way a real session's
## sender id would name exactly one of them.
func _ask_as(body: PlayerActor) -> void:
	var next_peer := 2
	for child in _arena.actors.get_children():
		if not child is PlayerActor:
			continue
		var player := child as PlayerActor
		if player == body:
			player.owner_peer_id = 1
		else:
			player.owner_peer_id = next_peer
			next_peer += 1


func _bodies_agree(server_body: PlayerActor, client_body: PlayerActor) -> bool:
	return (
		is_equal_approx(server_body.hp, client_body.hp)
		and server_body.is_downed == client_body.is_downed
		and server_body.awaiting_call_out == client_body.awaiting_call_out
		and (
			server_body.global_position.distance_to(client_body.global_position) < _POSITION_EPSILON
		)
	)


func _record_panel(payload: Dictionary) -> void:
	_panel_frames.append(payload)
