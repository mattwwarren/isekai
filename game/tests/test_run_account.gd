extends GdUnitTestSuite

## The account from above (RFC 0010 B2, #535; D-ACCOUNT proposed, ARCHITECTURE.md
## entry pending #538): one paragraph per world, shown once per rotation per body,
## in the hub. `RunAccount` holds the latest paragraph — the hello's, or offline
## the shipped one — and on the authority offers it to every live body standing in
## floor zero's entry room (D-HUB) whose highest seen rotation is lower. The offer
## is a replicated per-body entry on `RunState.account_screens` (D-JOIN, D-BODY);
## the seen-memory is this process's, keyed by `actor_id`, and survives a new run
## and a new arena (the operator's "per process").
##
## The authority side is driven tick by tick through `RunAccount._physics_process`
## (D-SIM: a physics-tick poll, never a clock). The NetLoopback cases drive
## `_offer_to` directly, with no floor on the server: a loaded floor with nothing
## on it would clear itself, pay XP and queue a level-up ahead of the account.
## This file is the single owner of `_open_net` and `_rpc_barrier` for the account.
## No test reaches a model (D-LLM).

const ACTOR := "player:account"
const OTHER := "player:other"
const SEED := 20261011
const TICK := 1.0 / 60.0
const FIRST := "The stair went on without them."
const SECOND := "On the fourth floor a lamp is out that was lit before."
const THIRD := "The ledger-keeper counts one fewer at the checkpoint."

var _arena: Arena
var _player: PlayerActor
var _net: TestSupport.NetLoopback = null
var _client_body: PlayerActor = null
var _guest: PlayerActor = null


func before_test() -> void:
	SkillLedger.clear()
	EventSink.clear()
	GameBootstrap.suppress_intro = false
	_arena = _hub_arena()
	_player = _add_in_hub(_arena, ACTOR)


## The account screen rebuilds its children in place and hands the old ones to
## `queue_free`, which runs only on an idle frame — `test_taunt_card.gd`'s reason.
func after_test() -> void:
	if _net != null:
		_net.teardown()
	_net = null
	_client_body = null
	_guest = null
	await get_tree().process_frame
	await get_tree().process_frame
	SkillLedger.clear()
	EventSink.clear()
	GameBootstrap.suppress_intro = false
	TestSupport.assert_input_flag_clear(self)


func test_nothing_is_offered_until_an_account_is_held() -> void:
	_tick()

	assert_dict(_arena.run_state.account_screens).is_empty()
	assert_str(_arena.run_account.state_for(_player)).is_empty()
	assert_dict(_arena.run_account.entry_for(_player)).is_empty()
	assert_bool(_arena.run_account._offer_to(_player)).is_false()


func test_hold_shipped_offers_the_shipped_paragraph_at_rotation_zero() -> void:
	assert_bool(_arena.run_account.hold_shipped()).is_true()

	_tick()

	(
		assert_dict(_arena.run_account.entry_for(_player))
		. is_equal(
			{
				"state": RunAccount.OPEN,
				"rotation": RunAccount.SHIPPED_ROTATION,
				"text": RunAccount.SHIPPED_ACCOUNT,
			}
		)
	)
	assert_int(RunAccount.SHIPPED_ROTATION).is_equal(0)


func test_each_rotation_is_offered_once_and_an_equal_or_lower_one_never_again() -> void:
	_arena.run_account.hold_account(2, FIRST)
	_tick()
	assert_bool(_arena.run_account.dismiss(_player)).is_true()
	assert_int(RunAccount.seen_rotation(ACTOR)).is_equal(2)

	assert_bool(_arena.run_account.hold_account(2, FIRST)).is_true()
	_tick()
	assert_str(_arena.run_account.state_for(_player)).is_equal(RunAccount.SEEN)

	assert_bool(_arena.run_account.hold_account(1, SECOND)).is_false()
	_tick()
	assert_str(_arena.run_account.state_for(_player)).is_equal(RunAccount.SEEN)
	assert_str(String(_arena.run_account.account["text"])).is_equal(FIRST)

	assert_bool(_arena.run_account.hold_account(3, THIRD)).is_true()
	_tick()
	var entry := _arena.run_account.entry_for(_player)
	assert_str(String(entry["state"])).is_equal(RunAccount.OPEN)
	assert_int(int(entry["rotation"])).is_equal(3)
	assert_str(String(entry["text"])).is_equal(THIRD)
	assert_bool(_arena.run_account.dismiss(_player)).is_true()

	assert_bool(_arena.run_account.hold_account(3, THIRD)).is_true()
	_tick()
	assert_str(_arena.run_account.state_for(_player)).is_equal(RunAccount.SEEN)
	assert_int(RunAccount.seen_rotation(ACTOR)).is_equal(3)


## A paragraph that lands while the screen is up queues behind it: the open text
## is never swapped under the reader, and the newer one is offered on the first
## tick after the dismissal, once.
func test_a_late_paragraph_while_the_screen_is_open_shows_once_after_the_dismissal() -> void:
	_arena.run_account.hold_account(1, FIRST)
	_tick()
	_arena.run_account.hold_account(2, SECOND)
	_tick()

	var open := _arena.run_account.entry_for(_player)
	assert_int(int(open["rotation"])).is_equal(1)
	assert_str(String(open["text"])).is_equal(FIRST)

	assert_bool(_arena.run_account.dismiss(_player)).is_true()
	_tick()
	var late := _arena.run_account.entry_for(_player)
	assert_str(String(late["state"])).is_equal(RunAccount.OPEN)
	assert_int(int(late["rotation"])).is_equal(2)
	assert_str(String(late["text"])).is_equal(SECOND)

	assert_bool(_arena.run_account.dismiss(_player)).is_true()
	_tick()
	assert_str(_arena.run_account.state_for(_player)).is_equal(RunAccount.SEEN)


## The seen-memory is the process's (OA): a new run and a brand-new arena keep
## it, `forget_seen` clears it, and it is keyed by `actor_id`, so a second id is
## shown the same paragraph again (the documented guest-reconnect re-show).
func test_the_seen_memory_survives_a_new_run_and_a_new_arena_and_is_keyed_by_actor_id() -> void:
	_arena.run_account.hold_account(1, FIRST)
	_tick()
	assert_bool(_arena.run_account.dismiss(_player)).is_true()

	_arena.run_state.start_run(SEED)
	assert_dict(_arena.run_state.account_screens).is_empty()
	_tick()
	assert_str(_arena.run_account.state_for(_player)).is_empty()

	var fresh := _hub_arena()
	var again := _add_in_hub(fresh, ACTOR)
	fresh.run_account.hold_account(1, FIRST)
	fresh.run_account._physics_process(TICK)
	assert_str(fresh.run_account.state_for(again)).is_empty()

	var other := _add_in_hub(_arena, OTHER)
	_tick()
	assert_str(_arena.run_account.state_for(other)).is_equal(RunAccount.OPEN)
	assert_str(_arena.run_account.state_for(_player)).is_empty()

	RunAccount.forget_seen()
	assert_int(RunAccount.seen_rotation(ACTOR)).is_equal(-1)
	_tick()
	assert_str(_arena.run_account.state_for(_player)).is_equal(RunAccount.OPEN)


func test_a_body_is_offered_only_alive_in_the_hub_on_an_active_run_and_a_loaded_floor() -> void:
	_arena.run_account.hold_account(1, FIRST)

	_player.is_dead = true
	_tick()
	_player.is_dead = false
	_assert_not_offered("a dead body")

	_player.is_game_over = true
	_tick()
	_player.is_game_over = false
	_assert_not_offered("a body at game over")

	_arena.run_state.end_run()
	_tick()
	_arena.run_state.active = true
	_assert_not_offered("an ended run")

	_arena._floor_loaded = false
	_tick()
	_arena._floor_loaded = true
	_assert_not_offered("a floor still loading")

	_player.global_position = _room_center("room:1")
	_tick()
	_assert_not_offered("a body outside the hub's entry room")

	_player.global_position = _arena.floor_state.entry_room_center()
	await TestSupport.advance_one_physics_frame(self)
	assert_str(_arena.run_account.state_for(_player)).is_equal(RunAccount.OPEN)


## R5: a body this process owns, with `auto_dismiss` set, is marked seen at the
## offer through the same `_mark_seen` a dismissal takes: no screen, and the same
## rotation is never offered again.
func test_auto_dismiss_writes_seen_exactly_as_a_dismissal_does() -> void:
	_arena.run_account.auto_dismiss = true
	_arena.run_account.hold_account(4, FIRST)

	_tick()

	assert_dict(_arena.run_account.entry_for(_player)).is_equal(
		{"state": RunAccount.SEEN, "rotation": 4}
	)
	assert_int(RunAccount.seen_rotation(ACTOR)).is_equal(4)
	_player.screens.account_screen().reconcile()
	assert_bool(_player.screens.is_account_screen_open()).is_false()
	_arena.run_account.hold_account(4, FIRST)
	assert_bool(_arena.run_account._offer_to(_player)).is_false()


## R5, bare-arena form: a suppressed boot holds nothing, so nothing is written and
## nothing is seen; the play driver's explicit ask is then the first offer and the
## screen opens on it.
func test_a_suppressed_launch_then_the_drivers_offer_opens_the_screen() -> void:
	_arena.run_account.auto_dismiss = true
	for _tick_index: int in 3:
		_tick()
	assert_dict(_arena.run_state.account_screens).is_empty()
	assert_int(RunAccount.seen_rotation(ACTOR)).is_equal(-1)

	_arena.run_account.auto_dismiss = false
	_arena.run_account.hold_shipped()
	_tick()
	var screen := _player.screens.account_screen()
	screen.reconcile()

	assert_str(_arena.run_account.state_for(_player)).is_equal(RunAccount.OPEN)
	assert_bool(screen.is_open()).is_true()


func test_an_empty_account_counts_as_rotation_minus_one() -> void:
	assert_dict(_arena.run_account.account).is_empty()
	assert_int(_arena.run_account._held_rotation()).is_equal(-1)

	assert_bool(_arena.run_account.hold_account(0, FIRST)).is_true()

	assert_int(_arena.run_account._held_rotation()).is_equal(0)


func test_a_seen_entry_keeps_its_rotation_and_drops_its_text() -> void:
	_arena.run_account.hold_account(1, FIRST)
	_tick()

	assert_bool(_arena.run_account.dismiss(_player)).is_true()

	assert_dict(_arena.run_account.entry_for(_player)).is_equal(
		{"state": RunAccount.SEEN, "rotation": 1}
	)


## Idempotent and only from `OPEN`, the guard shape of `RunBottom.answer`.
func test_dismiss_takes_only_an_open_entry_and_only_once() -> void:
	assert_bool(_arena.run_account.dismiss(_player)).is_false()
	assert_bool(_arena.run_account.dismiss(null)).is_false()
	_arena.run_account.hold_account(1, FIRST)
	_tick()

	assert_bool(_arena.run_account.dismiss(_player)).is_true()
	assert_bool(_arena.run_account.dismiss(_player)).is_false()
	assert_str(_arena.run_account.state_for(_player)).is_equal(RunAccount.SEEN)


func test_the_log_lines_are_the_specified_text() -> void:
	assert_str(RunAccount.offer_log_line("player:1", 0, RunAccount.OPEN, false)).is_equal(
		"account: player:1 offered rotation 0 (state=open, auto=false)"
	)
	assert_str(RunAccount.offer_log_line("player:2", 3, RunAccount.SEEN, true)).is_equal(
		"account: player:2 offered rotation 3 (state=seen, auto=true)"
	)
	assert_str(RunAccount.dismiss_log_line("player:1", 0)).is_equal(
		"account: player:1 dismissed rotation 0"
	)


## The game's copy is a valid `Account` by the contract's own bound; its exact
## text is held to the oracle's by `test_offline_record_parity.py` (R2).
func test_the_shipped_account_is_a_valid_account_text() -> void:
	assert_str(RunAccount.SHIPPED_ACCOUNT).is_not_empty()
	assert_int(RunAccount.SHIPPED_ACCOUNT.length()).is_less_equal(
		ContractLinkChecks.MAX_ACCOUNT_TEXT_LEN
	)


## A joining peer reads its screen state from the run snapshot the authority
## sends (D-JOIN), the same path every other per-body run dictionary rides.
func test_the_entries_round_trip_through_the_run_snapshot() -> void:
	_arena.run_account.hold_account(1, FIRST)
	_tick()
	var copy: RunState = auto_free(RunState.new())

	copy.apply_snapshot(_arena.run_state.snapshot())
	assert_dict(copy.account_screens).is_equal(_arena.run_state.account_screens)

	_arena.run_account.dismiss(_player)
	copy.apply_snapshot(_arena.run_state.snapshot())
	assert_dict(copy.account_screens).is_equal({ACTOR: {"state": RunAccount.SEEN, "rotation": 1}})

	copy.start_run(SEED)
	assert_dict(copy.account_screens).is_empty()


## A connected launch's paragraph is the hello's: delivered through the stub
## socket, held, and offered on the next tick.
func test_a_hello_account_from_the_link_is_held_and_offered() -> void:
	var peer := TestSupport.StubPeer.new()
	OracleLink.peer_factory = func() -> Variant: return peer
	TestSupport.connect_oracle_link()

	peer.deliver(TestSupport.make_hello_frame(1, [], {"rotation": 5, "text": SECOND}))
	OracleLink.poll(TestSupport.LINK_TICK)
	_tick()

	assert_dict(_arena.run_account.account).is_equal({"rotation": 5, "text": SECOND})
	assert_str(_arena.run_account.state_for(_player)).is_equal(RunAccount.OPEN)
	TestSupport.reset_oracle_link()


## D-JOIN: the authority holds an `OPEN` entry for the guest, and the guest's own
## peer sees the same entry and its own screen opens on it.
func test_a_joined_peer_sees_the_entry_the_authority_holds_and_its_screen_opens() -> void:
	if not await _open_net():
		return
	var server_account := _net.server_arena.run_account
	server_account.hold_account(1, FIRST)

	assert_bool(server_account._offer_to(_guest)).is_true()
	var screen := _client_body.screens.account_screen()
	await _net.pump_until(func() -> bool: return screen.is_open())

	assert_dict(_net.client_arena.run_state.account_screens).is_equal(
		_net.server_arena.run_state.account_screens
	)
	assert_bool(screen.is_open()).is_true()
	assert_str(_net.client_arena.run_account.state_for(_client_body)).is_equal(RunAccount.OPEN)


## D-AUTH: the guest's dismissal is one RPC; the authority flips the entry, syncs
## it, and the replicated change closes the guest's screen.
func test_a_remote_dismissal_is_taken_by_the_authority_and_closes_the_screen() -> void:
	if not await _open_net():
		return
	var server_account := _net.server_arena.run_account
	server_account.hold_account(1, FIRST)
	server_account._offer_to(_guest)
	var screen := _client_body.screens.account_screen()
	await _net.pump_until(func() -> bool: return screen.is_open())

	assert_bool(screen.choose(AccountScreen.DISMISS)).is_true()
	await _net.pump_until(
		func() -> bool:
			return _net.client_arena.run_account.state_for(_client_body) == RunAccount.SEEN
	)

	assert_str(server_account.state_for(_guest)).is_equal(RunAccount.SEEN)
	assert_int(RunAccount.seen_rotation(_guest.actor_id)).is_equal(1)
	assert_bool(screen.is_open()).is_false()


## The sender must own the body it dismisses for.
func test_a_remote_dismissal_for_a_body_the_sender_does_not_own_is_refused() -> void:
	if not await _open_net():
		return
	var host: PlayerActor = auto_free(TestSupport.make_player("player:host"))
	_net.server_arena.actors.add_child(host, true)
	var server_account := _net.server_arena.run_account
	server_account.hold_account(1, FIRST)
	server_account._offer_to(host)
	server_account._offer_to(_guest)

	var client_account := _net.client_arena.run_account
	client_account._request_account_dismiss.rpc_id(1, host.actor_id)
	# Reliable RPCs share one ordered channel: once the guest's own dismissal has
	# landed, the forged one before it has too.
	client_account._request_account_dismiss.rpc_id(1, _guest.actor_id)
	await _net.pump_until(
		func() -> bool: return server_account.state_for(_guest) == RunAccount.SEEN
	)

	assert_str(server_account.state_for(_guest)).is_equal(RunAccount.SEEN)
	assert_str(server_account.state_for(host)).is_equal(RunAccount.OPEN)
	assert_int(RunAccount.seen_rotation(host.actor_id)).is_equal(-1)


## D-AUTH's stated maximum wait: a lost dismissal re-arms after `REPLY_TICKS`
## physics ticks — a count, never a wall clock (D-SIM) — with a notice, and
## nothing is re-sent until the player presses again.
func test_a_lost_remote_dismissal_re_arms_after_the_stated_tick_bound() -> void:
	if not await _open_net():
		return
	_net.server_arena.run_account.hold_account(1, FIRST)
	_net.server_arena.run_account._offer_to(_guest)
	var screen := _client_body.screens.account_screen()
	await _net.pump_until(func() -> bool: return screen.is_open())
	var sent: Array = []
	screen._send_dismiss = func(actor_id: String) -> void: sent.append(actor_id)

	assert_bool(screen.choose(AccountScreen.DISMISS)).is_true()
	assert_array(sent).is_equal([_client_body.actor_id])
	assert_bool(screen.is_open()).is_false()
	screen.reconcile()
	assert_bool(screen.is_open()).is_false()
	assert_bool(screen.choose(AccountScreen.DISMISS)).is_false()

	for _tick_index: int in AccountScreen.REPLY_TICKS - 1:
		screen._physics_process(TICK)
	screen.reconcile()
	assert_bool(screen.is_open()).is_false()
	assert_int(sent.size()).is_equal(1)

	screen._physics_process(TICK)
	screen.reconcile()
	assert_bool(screen.is_open()).is_true()
	assert_str(screen.status_text()).is_equal(AccountScreen.NO_REPLY_TEXT)
	assert_int(sent.size()).is_equal(1)

	assert_bool(screen.choose(AccountScreen.DISMISS)).is_true()
	assert_int(sent.size()).is_equal(2)


## A client launched with nobody at the keys answers for its own body without
## ever showing the screen; the authority takes it as any other dismissal.
func test_a_client_whose_own_launch_auto_dismisses_submits_without_showing() -> void:
	if not await _open_net():
		return
	_net.client_arena.run_account.auto_dismiss = true
	var screen := _client_body.screens.account_screen()
	var shown := [false]
	var watch := func() -> void: shown[0] = shown[0] or screen.visible
	screen.visibility_changed.connect(watch)
	var server_account := _net.server_arena.run_account
	server_account.hold_account(1, FIRST)

	assert_bool(server_account._offer_to(_guest)).is_true()
	await _net.pump_until(
		func() -> bool: return server_account.state_for(_guest) == RunAccount.SEEN
	)

	screen.visibility_changed.disconnect(watch)
	assert_str(server_account.state_for(_guest)).is_equal(RunAccount.SEEN)
	assert_bool(shown[0]).override_failure_message("the screen was shown").is_false()
	await _rpc_barrier()


## The offer is the authority's alone (D-AUTH): a client's own node never writes.
func test_a_client_arena_never_offers() -> void:
	if not await _open_net():
		return
	var client_account := _net.client_arena.run_account
	client_account.hold_account(1, FIRST)

	assert_bool(client_account._offer_to(_client_body)).is_false()
	assert_bool(client_account.dismiss(_client_body)).is_false()
	assert_dict(_net.client_arena.run_state.account_screens).is_empty()


func _tick() -> void:
	_arena.run_account._physics_process(TICK)


func _assert_not_offered(label: String) -> void:
	(
		assert_str(_arena.run_account.state_for(_player))
		. override_failure_message("offered to %s" % label)
		. is_empty()
	)


## A bare arena on the offline floor zero, its run begun. Floor zero's entry room
## is the hub (D-HUB); its first chamber holds a hostile, so the floor never calls
## itself clear and queues no level-up underneath these cases.
func _hub_arena() -> Arena:
	var arena: Arena = auto_free(TestSupport.make_arena())
	add_child(arena)
	arena.run_state.start_run(SEED)
	arena.build_floor(TestSupport.make_floor_doc(FloorLoader.LOCAL_FLOOR_PATH % 0))
	assert_int(arena.floor_index).is_equal(FloorTransitions.HUB_FLOOR)
	return arena


func _add_in_hub(arena: Arena, actor_id: String) -> PlayerActor:
	var player := TestSupport.add_player_to_arena(self, arena, actor_id)
	player.global_position = arena.floor_state.entry_room_center()
	assert_bool(arena.floor_transitions.is_in_the_hub(player)).is_true()
	return player


func _room_center(room_id: String) -> Vector2:
	return _arena.floor_state.room_centers.get(room_id, Vector2.ZERO)


## A server and one joined client, the client's body spawned on both, the
## client's floor marked loaded and the authority's run begun. The server loads
## no floor (see the header). False (after failing the test) if the pair never
## came up.
func _open_net() -> bool:
	_net = TestSupport.NetLoopback.new(get_tree())
	_client_body = await _net.spawn_client_owned_player() as PlayerActor
	assert_object(_client_body).override_failure_message("the client never spawned").is_not_null()
	if _client_body == null:
		return false
	_guest = _net.server_arena.actor_for_peer(_net.client_api.get_unique_id())
	assert_object(_guest).is_not_null()
	_net.client_arena._floor_loaded = true
	_net.server_arena.run_state.start_run(SEED)
	return _guest != null


## Waits until everything the authority sent before this call has landed on the
## client: reliable RPCs share one ordered channel, so a run-state sync sent now
## arrives after them — `test_taunt_card.gd`'s barrier, the one copy for the account.
func _rpc_barrier() -> void:
	var marker := _net.server_arena.run_state.experience + 37
	_net.server_arena.run_state.experience = marker
	_net.server_arena._sync_run_state_to(_guest)
	await _net.pump_until(func() -> bool: return _net.client_arena.run_state.experience >= marker)
	assert_int(_net.client_arena.run_state.experience).is_greater_equal(marker)
