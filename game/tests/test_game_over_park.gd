extends GdUnitTestSuite

# The client's half of a dedicated wipe (#1322): Game Over stays up until the
# player restarts, whether the host takes the body away for the next run or the
# connection drops first. What the host decides is `test_dedicated_next_run.gd`.

const REPEATS := 5
const SETTLE_FRAMES := 5

const RESTARTER := 1

var _net: NetLoopback
var _dedicated: WipeLoopback
var _client: GameBootstrap
var _reloads := 0


## A reliable authority RPC of the same kind the park is, recording what its
## client could still see when it ran.
class Probe:
	extends Node

	var seen: Array[bool] = []

	@rpc("authority", "call_remote", "reliable")
	func ping() -> void:
		var arena := get_parent() as Arena
		var body := arena.actor_for_peer(multiplayer.get_unique_id())
		seen.append(body != null and is_instance_valid(body.get_node_or_null("GameOverLayer")))


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_reloads = 0


func after_test() -> void:
	if _net != null:
		_net.teardown()
	_net = null
	# Freed before the loopback's peers close, as the raw arenas are.
	if is_instance_valid(_client):
		_client.free()
	_client = null
	if _dedicated != null:
		_dedicated.teardown()
	_dedicated = null
	EventSink.clear()
	SkillLedger.clear()
	TestSupport.reset_oracle_link()
	TestSupport.assert_input_flag_clear(self)


## The ordering the park rests on: what the host says before it takes a body away
## is heard while the body, and the Game Over layer under it, are still there.
func test_the_hosts_word_arrives_before_the_despawn_that_follows_it() -> void:
	_net = NetLoopback.new(get_tree())
	var probes: Array[Probe] = []
	for arena: Arena in [_net.server_arena, _net.client_arena]:
		var probe := Probe.new()
		probe.name = "Probe"
		arena.add_child(probe)
		probes.append(probe)
	var pair := await _net.joined(self)
	if pair[1] == null:
		return
	var peer_id := _net.client_api.get_unique_id()

	for turn: int in REPEATS:
		var own := _net.client_arena.actor_for_peer(peer_id)
		# Quiet the owner's own stream first: a packet of it still in flight for a
		# body the host has dropped is engine noise, not what this case is about.
		var stream := own.get_node("PredictedStateSynchronizer") as MultiplayerSynchronizer
		stream.public_visibility = false
		await _net.advance_frames(self, SETTLE_FRAMES)
		var body := _net.server_arena.actor_for_peer(peer_id)
		probes[0].ping.rpc_id(peer_id)
		_net.server_arena.despawn_player(peer_id)
		_net.server_arena.actors.remove_child(body)
		await _net.pump_until(
			func() -> bool: return _net.client_arena.actor_for_peer(peer_id) == null
		)
		assert_int(probes[1].seen.size()).is_equal(turn + 1)
		_net.server_arena.floor_spawner.spawn_player(peer_id)
		await _net.pump_until(
			func() -> bool: return _net.client_arena.actor_for_peer(peer_id) != null
		)

	assert_array(probes[1].seen).is_equal([true, true, true, true, true])


## The next run takes the body away; the screen stays, no notice covers it, and
## the client waits past every reconnect bound without rejoining.
func test_the_screen_outlives_the_body_and_the_client_never_rejoins_alone() -> void:
	var screen := await _on_game_over(["--server", "--skip-intro"])
	var peer_id := _client._client_peer_id
	var body := _client.arena.actor_for_peer(peer_id)
	var stream := body.get_node("PredictedStateSynchronizer") as MultiplayerSynchronizer
	assert_bool(stream.public_visibility).is_false()

	await _dedicated.join_with_body(RESTARTER)
	await _dedicated.pump_until(
		func() -> bool: return _client.arena.actor_for_peer(peer_id) == null
	)
	_client._service_client_progress(GameBootstrap.CLIENT_SPAWN_GIVE_UP_S + 1.0)

	assert_object(_client.arena.actor_for_peer(peer_id)).is_null()
	_assert_still_on(screen)
	assert_bool(_client._client_connected).is_true()
	assert_float(_client._client_reconnect_remaining_s).is_less(0.0)


func test_a_dropped_connection_leaves_the_screen_up_and_does_not_reconnect(
	host_died: bool, _test_parameters := [[false], [true]]
) -> void:
	var screen := await _on_game_over(["--server", "--skip-intro"])

	if host_died:
		_dedicated.bootstrap.free()
		_dedicated.server_api.multiplayer_peer.close()
	await _drop_client()

	_assert_still_on(screen)
	assert_float(_client._client_reconnect_remaining_s).is_less(0.0)
	assert_object(_client._client_peer).is_null()


## With no body there is no screen to stay on, so the client rejoins as it would
## from any other drop.
func test_a_hold_without_a_body_still_reconnects_on_a_drop() -> void:
	await _boot(["--server", "--skip-intro"])
	var held := _client.arena.get_node_or_null("RunRestart")
	assert_object(held).is_not_null()
	if held == null:
		return
	held.call("_hold_game_over")
	_client.arena.actor_for_peer(_client._client_peer_id).free()

	await _drop_client()

	assert_float(_client._client_reconnect_remaining_s).is_greater(0.0)


## A drop can land before the terminal flag does: the hold alone is enough to
## put the player on the screen.
func test_a_hold_with_no_screen_yet_opens_it_on_the_drop() -> void:
	await _boot(["--server", "--skip-intro"])
	var host := _dedicated.bootstrap.arena
	var held := host.get_node_or_null("RunRestart")
	assert_object(held).is_not_null()
	if held == null:
		return
	held.rpc_id(_client._client_peer_id, "_hold_game_over")
	var restart := _client.arena.get_node("RunRestart")
	await _dedicated.pump_until(func() -> bool: return restart.get("_host_holds"))

	await _drop_client()

	var screen := _client.get_node_or_null("GameOverLayer/GameOverScreen") as GameOverScreen
	assert_object(screen).is_not_null()
	_assert_still_on(screen)


func test_the_parked_screen_restarts_on_r_and_on_a_touch(
	touched: bool, _test_parameters := [[false], [true]]
) -> void:
	var screen := await _on_game_over(["--server", "--skip-intro"])
	await _dedicated.join_with_body(RESTARTER)
	await _dedicated.pump_until(
		func() -> bool: return _client.arena.actor_for_peer(_client._client_peer_id) == null
	)
	assert_bool(is_instance_valid(screen)).is_true()
	if not is_instance_valid(screen):
		return
	screen.reload_scene = func() -> int:
		_reloads += 1
		return OK

	if touched:
		var button := screen.find_child("RestartButton", true, false) as Button
		var touch := InputEventScreenTouch.new()
		touch.pressed = true
		touch.position = button.get_global_rect().get_center()
		get_viewport().push_input(touch)
	else:
		get_viewport().push_input(TestSupport.key_event(KEY_R, true))
	await get_tree().process_frame

	assert_int(_reloads).is_equal(1)


## While the body is still here its own touch layer routes the tap; the screen
## taking it as well would restart twice.
func test_the_screen_leaves_a_touch_alone_while_its_body_is_here() -> void:
	var screen := await _on_game_over(["--server", "--skip-intro"])
	screen.reload_scene = func() -> int:
		_reloads += 1
		return OK
	var touch := InputEventScreenTouch.new()
	touch.pressed = true
	var button := screen.find_child("RestartButton", true, false) as Button
	touch.position = button.get_global_rect().get_center()

	screen._input(touch)
	await get_tree().process_frame

	assert_int(_reloads).is_equal(0)


## A listen server never says it leaves the choice to the player, so its clients
## reconnect on their own as they always have.
func test_a_listen_servers_client_still_reconnects_by_itself() -> void:
	await _on_game_over(["--skip-intro"])

	await _drop_client()

	assert_float(_client._client_reconnect_remaining_s).is_greater(0.0)
	assert_object(_client.get_node_or_null("GameOverLayer")).is_null()


## A held client has no screen to stay on: the spawn wait's own bound still ends.
func test_a_held_client_without_a_body_still_gives_up_and_retries() -> void:
	_dedicated = WipeLoopback.new(get_tree())
	var host := _dedicated.boot(self, PackedStringArray(["--server", "--skip-intro"]))
	var peer := LinkSupport.StubPeer.new()
	LinkSupport.connect_oracle_link(peer)
	host.run_state.run_id = OracleLink.name_run(host.run_state.run_seed)
	await _dedicated.join_with_body(RESTARTER)
	await _wipe(host)
	await _connect_client(false)

	_client._service_client_progress(GameBootstrap.CLIENT_SPAWN_GIVE_UP_S)

	assert_float(_client._client_reconnect_remaining_s).is_greater(0.0)


# --- helpers -----------------------------------------------------------------


func _boot(args: Array) -> void:
	_dedicated = WipeLoopback.new(get_tree())
	_dedicated.boot(self, PackedStringArray(args))
	await _connect_client(true)


func _connect_client(with_body: bool) -> void:
	_client = GameBootstrap.new()
	_client.name = WipeLoopback.GAME_NODE
	_client.use_launch_args(
		PackedStringArray(
			["--skip-intro", "--connect=127.0.0.1:%d" % _dedicated.bootstrap.listen_port]
		)
	)
	_dedicated.client_root.add_child(_client)
	await _dedicated.pump_until(func() -> bool: return _client._client_connected)
	if with_body:
		await _dedicated.pump_until(
			func() -> bool: return _client.arena.actor_for_peer(_client._client_peer_id) != null
		)


func _wipe(host: Arena) -> void:
	for child: Node in host.actors.get_children():
		if child is PlayerActor:
			TestSupport.down_player(self, child as PlayerActor, TestSupport.ROOMY_CEILING)
			host.game_over._let_go(child as PlayerActor, PackedStringArray(), false)
	await TestSupport.finish_death(self, host)


## A client whose whole party fell, with its Game Over screen up.
func _on_game_over(args: Array) -> GameOverScreen:
	await _boot(args)
	await _wipe(_dedicated.bootstrap.arena)
	var body := _client.arena.actor_for_peer(_client._client_peer_id)
	var screen := body.screens.game_over_screen()
	# A dedicated host also says it leaves the screen to the player. That travels
	# apart from the flag that opens it, so one arriving does not mean both have.
	var held := _dedicated.bootstrap.arena.run_restart.is_processing()
	var arrived := func() -> bool:
		return screen.visible and _client.arena.run_restart._host_holds == held
	await _dedicated.pump_until(arrived)
	assert_bool(arrived.call()).is_true()
	return screen


## The transport goes away under the client.
func _drop_client() -> void:
	if _dedicated.bootstrap != null and is_instance_valid(_dedicated.bootstrap):
		_client._client_peer.close()
	await _dedicated.pump_until(func() -> bool: return not _client._client_connected)
	await get_tree().process_frame


## Untyped: a screen that went with its body is a freed object, not a type error.
func _assert_still_on(screen: Variant) -> void:
	assert_bool(is_instance_valid(screen) and screen.visible).is_true()
	var status := _client.get_node_or_null("ClientConnectionStatus") as CanvasLayer
	assert_bool(status != null and status.visible).is_false()
