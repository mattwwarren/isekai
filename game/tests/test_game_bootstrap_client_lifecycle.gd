extends GdUnitTestSuite

# The remote client's connection lifecycle (D-JOIN: "a dropped client pauses its
# arena, shows its status, and reconnects with a capped backoff"): the reconnect
# countdown, how a dead transport is routed, the null-peer no-op, the backoff
# and its reset, and the one flag (`_client_timeout_shown`) that decides whether a
# later timeout may show again. `test_game_bootstrap_client_wait.gd` owns the
# spawn wait itself; this suite owns what happens around it.
#
# The client is a real `--connect=` bootstrap whose peer is still CONNECTING to a
# port nothing listens on, which is exactly "a transport that is not up". A peer
# cannot be faked (`_client_peer` is typed `ENetMultiplayerPeer` and built inside
# `_begin_client_connection`), so `ProbedBootstrap` reroutes the three plain
# GDScript methods that matter: it counts begins and disconnect-handler calls and
# can force the transport status up. Time is fed only through `delta`, and a
# healthy-transport feed stays under `ENET_HEARTBEAT_INTERVAL_S` so the heartbeat
# never reaches `get_peer(1)`.
#
# `set_process(false)` and synchronous cases, for the reason given in the wait
# suite: `_process` must not race the test's own feed, and `connection_failed`
# from the CONNECTING peer cannot land mid-case.
#
# `_on_client_connected()` is called directly, and only while the new peer is
# attached: it reads `_client_peer.get_peer(1)`, which is a script error once the
# peer is closed.

const NOTICE_TEXT := "has not spawned your player"
const GIVE_UP_TEXT := "did not spawn your player"
const RETRY_STATUS_TEXT := "Retrying in 1s"
const PEER_ID := 4242

var _net: NetLoopback
var _bootstrap: ProbedBootstrap


func before_test() -> void:
	EventSink.clear()
	_net = NetLoopback.new(get_tree())
	_bootstrap = ProbedBootstrap.new()
	_bootstrap.use_launch_args(PackedStringArray(["--connect=127.0.0.1:1"]))
	_net.client_root.add_child(_bootstrap)
	_bootstrap.set_process(false)
	# `_ready` -> `_start_client` already began the first connection.
	_bootstrap.begin_calls = 0


func after_test() -> void:
	# Freed before `_net.teardown()`, for the reason given in
	# `test_game_bootstrap_start_bot.gd`.
	if is_instance_valid(_bootstrap):
		_bootstrap.free()
	_bootstrap = null
	_net.teardown()
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func _status_text() -> String:
	var label := _bootstrap.get_node_or_null("ClientConnectionStatus/Message") as Label
	return "" if label == null else label.text


func _status_layer_visible() -> bool:
	var layer := _bootstrap.get_node("ClientConnectionStatus") as CanvasLayer
	return layer.visible


## Connected with no body for `CLIENT_SPAWN_TIMEOUT_S`: the notice is up and the
## shared flag is set, which is the state every re-arm case starts from.
func _show_the_spawn_notice() -> void:
	_bootstrap._client_connected = true
	_bootstrap._service_client_progress(GameBootstrap.CLIENT_SPAWN_TIMEOUT_S)
	assert_str(_status_text()).contains(NOTICE_TEXT)
	assert_bool(_bootstrap._client_timeout_shown).is_true()


## A body owned by `PEER_ID` under the arena's actors. Its authority is a foreign
## id: with a CONNECTING peer `is_local_player()` falls back to authority, and a
## body that counted as local would attach a camera and UI.
func _add_the_spawned_body() -> PlayerActor:
	var body: PlayerActor = auto_free(TestSupport.make_player())
	body.owner_peer_id = PEER_ID
	body.set_multiplayer_authority(PEER_ID)
	_bootstrap.arena.actors.add_child(body, true)
	return body


func test_the_countdown_begins_one_connection_when_it_reaches_zero() -> void:
	_bootstrap._schedule_client_reconnect("x")
	assert_float(_bootstrap._client_reconnect_remaining_s).is_equal(
		GameBootstrap.CLIENT_RECONNECT_INITIAL_DELAY_S
	)
	assert_int(_bootstrap.arena.process_mode).is_equal(Node.PROCESS_MODE_DISABLED)

	_bootstrap._service_remote_client(0.25)

	assert_int(_bootstrap.begin_calls).is_equal(0)
	assert_object(_bootstrap._client_peer).is_null()

	_bootstrap._service_remote_client(0.75)

	assert_int(_bootstrap.begin_calls).is_equal(1)
	assert_float(_bootstrap._client_reconnect_remaining_s).is_equal(-1.0)
	assert_float(_bootstrap._client_elapsed_s).is_equal(0.0)
	assert_object(_bootstrap._client_peer).is_not_null()
	assert_str(_status_text()).starts_with("Reconnecting")
	assert_int(_bootstrap.arena.process_mode).is_equal(Node.PROCESS_MODE_INHERIT)

	# The next frame is an ordinary one, not a second begin.
	_bootstrap._service_remote_client(0.25)

	assert_int(_bootstrap.begin_calls).is_equal(1)


func test_a_second_schedule_while_one_is_pending_does_not_stack_a_timer() -> void:
	_bootstrap._schedule_client_reconnect("first")
	_bootstrap._service_remote_client(0.25)
	var delay_before: float = _bootstrap._client_retry_delay_s

	_bootstrap._schedule_client_reconnect("second")

	assert_float(_bootstrap._client_reconnect_remaining_s).is_equal(0.75)
	assert_int(_bootstrap._client_retry_count).is_equal(1)
	assert_float(_bootstrap._client_retry_delay_s).is_equal(delay_before)
	assert_str(_status_text()).contains("first")
	assert_str(_status_text()).not_contains("second")

	_bootstrap._service_remote_client(0.75)

	assert_int(_bootstrap.begin_calls).is_equal(1)


func test_a_schedule_during_a_close_in_flight_is_ignored() -> void:
	_bootstrap._client_connected = true
	var peer_before: ENetMultiplayerPeer = _bootstrap._client_peer
	var status_before := _status_text()

	_bootstrap._client_closing = true
	_bootstrap._schedule_client_reconnect("x")
	_bootstrap._client_closing = false

	assert_bool(_bootstrap._client_connected).is_true()
	assert_object(_bootstrap._client_peer).is_same(peer_before)
	assert_float(_bootstrap._client_reconnect_remaining_s).is_equal(-1.0)
	assert_int(_bootstrap._client_retry_count).is_equal(0)
	assert_str(_status_text()).is_equal(status_before)


func test_the_backoff_doubles_and_holds_at_the_cap() -> void:
	var delays: Array[float] = []
	for _attempt in 6:
		_bootstrap._schedule_client_reconnect("x")
		var remaining: float = _bootstrap._client_reconnect_remaining_s
		delays.append(remaining)
		# The stored value is what the next schedule reads; only it can show the
		# write-side cap, since the read side re-caps whatever it finds.
		assert_float(_bootstrap._client_retry_delay_s).is_less_equal(
			GameBootstrap.CLIENT_RECONNECT_MAX_DELAY_S
		)
		_bootstrap._service_remote_client(remaining)

	assert_float(delays[0]).is_equal(GameBootstrap.CLIENT_RECONNECT_INITIAL_DELAY_S)
	assert_float(delays[1]).is_equal(GameBootstrap.CLIENT_RECONNECT_INITIAL_DELAY_S * 2.0)
	for delay in delays:
		assert_float(delay).is_less_equal(GameBootstrap.CLIENT_RECONNECT_MAX_DELAY_S)
	assert_float(delays.max()).is_equal(GameBootstrap.CLIENT_RECONNECT_MAX_DELAY_S)
	assert_float(delays[-1]).is_equal(GameBootstrap.CLIENT_RECONNECT_MAX_DELAY_S)
	assert_int(_bootstrap.begin_calls).is_equal(6)


func test_a_completed_connect_restarts_the_backoff() -> void:
	for _attempt in 3:
		_bootstrap._schedule_client_reconnect("x")
		_bootstrap._service_remote_client(_bootstrap._client_reconnect_remaining_s)
	assert_int(_bootstrap._client_retry_count).is_equal(3)
	assert_float(_bootstrap._client_retry_delay_s).is_greater(
		GameBootstrap.CLIENT_RECONNECT_INITIAL_DELAY_S
	)

	_bootstrap._on_client_connected()

	assert_int(_bootstrap._client_retry_count).is_equal(0)
	assert_float(_bootstrap._client_retry_delay_s).is_equal(
		GameBootstrap.CLIENT_RECONNECT_INITIAL_DELAY_S
	)
	assert_str(_status_text()).starts_with("Connected.")

	_bootstrap._schedule_client_reconnect("x")

	assert_float(_bootstrap._client_reconnect_remaining_s).is_equal(
		GameBootstrap.CLIENT_RECONNECT_INITIAL_DELAY_S
	)


func test_a_dropped_transport_under_a_connected_client_routes_to_the_disconnect_handler() -> void:
	# `_client_connected` with a peer that is still CONNECTING is a transport that
	# dropped under a connection the client believed in.
	_bootstrap._client_connected = true

	_bootstrap._service_remote_client(0.25)

	assert_int(_bootstrap.disconnect_calls).is_equal(1)
	assert_bool(_bootstrap._client_connected).is_false()
	assert_float(_bootstrap._client_reconnect_remaining_s).is_equal(
		GameBootstrap.CLIENT_RECONNECT_INITIAL_DELAY_S
	)
	assert_str(_status_text()).contains("interrupted")
	assert_str(_status_text()).contains(RETRY_STATUS_TEXT)
	assert_str(_status_text()).not_contains(GIVE_UP_TEXT)
	assert_bool(_bootstrap.multiplayer.has_multiplayer_peer()).is_false()
	assert_int(_bootstrap.arena.process_mode).is_equal(Node.PROCESS_MODE_DISABLED)


func test_a_healthy_transport_is_not_a_drop() -> void:
	_bootstrap.force_transport_up = true
	_bootstrap._client_connected = true

	_bootstrap._service_remote_client(0.25)

	assert_bool(_bootstrap._client_connected).is_true()
	assert_float(_bootstrap._client_reconnect_remaining_s).is_less(0.0)
	assert_int(_bootstrap.disconnect_calls).is_equal(0)
	assert_float(_bootstrap._client_elapsed_s).is_equal(0.25)


func test_a_handshake_in_flight_is_not_a_drop() -> void:
	# Not connected yet, so a transport that is not up is the normal state.
	_bootstrap._client_connected = false

	_bootstrap._service_remote_client(0.25)

	assert_int(_bootstrap.disconnect_calls).is_equal(0)
	assert_float(_bootstrap._client_reconnect_remaining_s).is_less(0.0)
	assert_str(_status_text()).starts_with("Connecting")
	assert_float(_bootstrap._client_elapsed_s).is_equal(0.25)


func test_a_null_peer_is_a_no_op() -> void:
	_bootstrap._close_client_peer()
	var status_before := _status_text()

	for connected in [false, true]:
		_bootstrap._client_connected = connected
		_bootstrap._service_remote_client(1.0)

		assert_float(_bootstrap._client_elapsed_s).is_equal(0.0)
		assert_float(_bootstrap._client_reconnect_remaining_s).is_less(0.0)
		assert_int(_bootstrap.begin_calls).is_equal(0)
		assert_int(_bootstrap.disconnect_calls).is_equal(0)
		assert_object(_bootstrap._client_peer).is_null()
		assert_str(_status_text()).is_equal(status_before)


func test_scheduling_a_reconnect_rearms_the_notice() -> void:
	_show_the_spawn_notice()

	_bootstrap._schedule_client_reconnect("x")

	assert_bool(_bootstrap._client_timeout_shown).is_false()


func test_a_new_attempt_rearms_the_notice() -> void:
	_show_the_spawn_notice()
	# A pending reconnect without going through `_schedule_client_reconnect`,
	# which clears the flag itself. The count is poked too: it is only ever
	# incremented there, and `_begin_client_connection` says "Reconnecting" only
	# when it is above zero.
	_bootstrap._client_connected = false
	_bootstrap._client_reconnect_remaining_s = 0.25
	_bootstrap._client_retry_count = 1

	_bootstrap._service_remote_client(0.25)

	assert_bool(_bootstrap._client_timeout_shown).is_false()
	assert_str(_status_text()).starts_with("Reconnecting")


func test_a_completed_connect_rearms_the_notice() -> void:
	_show_the_spawn_notice()

	_bootstrap._on_client_connected()

	assert_bool(_bootstrap._client_timeout_shown).is_false()
	assert_str(_status_text()).starts_with("Connected.")


func test_a_second_timeout_shows_after_a_reconnect_and_a_cleared_surface() -> void:
	_show_the_spawn_notice()
	# The give-up: drop, count down, begin a fresh attempt, connect again.
	_bootstrap._service_client_progress(
		GameBootstrap.CLIENT_SPAWN_GIVE_UP_S - GameBootstrap.CLIENT_SPAWN_TIMEOUT_S
	)
	assert_bool(_bootstrap._client_connected).is_false()
	_bootstrap._service_remote_client(GameBootstrap.CLIENT_RECONNECT_INITIAL_DELAY_S)
	_bootstrap._on_client_connected()
	_bootstrap._client_peer_id = PEER_ID

	# The body arrives: the surface retires.
	var body := _add_the_spawned_body()
	_bootstrap._service_client_progress(0.25)

	assert_bool(_status_layer_visible()).is_false()

	# The body goes again and the host never re-spawns it: the notice must be able
	# to show on the surface that was hidden.
	body.free()
	_bootstrap._service_client_progress(GameBootstrap.CLIENT_SPAWN_TIMEOUT_S)

	assert_str(_status_text()).contains(NOTICE_TEXT)
	assert_bool(_status_layer_visible()).is_true()
	assert_bool(_bootstrap._client_timeout_shown).is_true()


func test_a_peer_that_closed_before_connecting_schedules_a_retry() -> void:
	# Still attached to `multiplayer`, and `_client_connected` stays false.
	_bootstrap._client_peer.close()

	_bootstrap._service_remote_client(0.25)

	assert_bool(_bootstrap._client_connected).is_false()
	assert_float(_bootstrap._client_reconnect_remaining_s).is_equal(
		GameBootstrap.CLIENT_RECONNECT_INITIAL_DELAY_S
	)
	assert_str(_status_text()).contains("did not complete")
	assert_str(_status_text()).contains(RETRY_STATUS_TEXT)
	# The polling branch, not the disconnect handler.
	assert_int(_bootstrap.disconnect_calls).is_equal(0)
	assert_int(_bootstrap.begin_calls).is_equal(0)


## Counts the two transitions the tests assert on and can force the transport up,
## the `RecordingScreen` idiom (`test_rpc_sender_ownership.gd`): override, record,
## then `super()`.
class ProbedBootstrap:
	extends GameBootstrap

	var begin_calls := 0
	var disconnect_calls := 0
	var force_transport_up := false

	func _begin_client_connection() -> void:
		begin_calls += 1
		super()

	func _on_client_server_disconnected() -> void:
		disconnect_calls += 1
		super()

	func _client_transport_is_connected() -> bool:
		return force_transport_up or super()
