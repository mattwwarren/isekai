extends GdUnitTestSuite

# The remote client's spawn wait (D-AUTH, D-JOIN): connected, but the host never
# hands back a body. The wait shows a notice at `CLIENT_SPAWN_TIMEOUT_S` and gives
# up at `CLIENT_SPAWN_GIVE_UP_S` by dropping the connection and reconnecting
# (#498), so a host that accepts a peer and never spawns it cannot leave the
# client staring at one frozen message forever.
#
# The client is a real `--connect=` bootstrap whose peer is still CONNECTING to a
# port nothing listens on. "Connected, no body" is simulated by setting
# `_client_connected`; `_client_peer_id` stays 0, so `arena.actor_for_peer` finds
# nothing. Time is fed only through `_service_client_progress(delta)`.
#
# `set_process(false)`: with `_client_connected` true and the peer still
# CONNECTING, the bootstrap's own `_process` would see a transport that dropped
# under a connection it believed in and schedule a reconnect on the first frame,
# before the test's own feed. Switching `_process` off removes that race
# structurally. Every case is also synchronous, so `connection_failed` from the
# CONNECTING peer cannot land mid-case.

const NOTICE_TEXT := "has not spawned your player"
const GIVE_UP_TEXT := "did not spawn your player"

var _net: TestSupport.NetLoopback
var _bootstrap: GameBootstrap


func before_test() -> void:
	EventSink.clear()
	_net = TestSupport.NetLoopback.new(get_tree())
	_bootstrap = GameBootstrap.new()
	_bootstrap.use_launch_args(PackedStringArray(["--connect=127.0.0.1:1"]))
	_net.client_root.add_child(_bootstrap)
	_bootstrap.set_process(false)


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


func _wait_for_a_body_that_never_comes(seconds: float) -> void:
	_bootstrap._client_connected = true
	_bootstrap._service_client_progress(seconds)


func test_the_spawn_notice_shows_at_the_notice_bound_and_does_not_drop() -> void:
	_wait_for_a_body_that_never_comes(GameBootstrap.CLIENT_SPAWN_TIMEOUT_S)

	assert_str(_status_text()).contains(NOTICE_TEXT)
	assert_bool(_bootstrap._client_connected).is_true()
	assert_float(_bootstrap._client_reconnect_remaining_s).is_less(0.0)


func test_the_wait_does_not_drop_before_the_give_up_bound() -> void:
	_wait_for_a_body_that_never_comes(GameBootstrap.CLIENT_SPAWN_TIMEOUT_S)
	_bootstrap._service_client_progress(
		GameBootstrap.CLIENT_SPAWN_GIVE_UP_S - GameBootstrap.CLIENT_SPAWN_TIMEOUT_S - 0.5
	)

	assert_bool(_bootstrap._client_connected).is_true()
	assert_float(_bootstrap._client_reconnect_remaining_s).is_less(0.0)
	assert_str(_status_text()).contains(NOTICE_TEXT)


func test_the_spawn_wait_drops_the_connection_and_says_so_at_the_give_up_bound() -> void:
	_wait_for_a_body_that_never_comes(GameBootstrap.CLIENT_SPAWN_TIMEOUT_S)
	_bootstrap._service_client_progress(
		GameBootstrap.CLIENT_SPAWN_GIVE_UP_S - GameBootstrap.CLIENT_SPAWN_TIMEOUT_S
	)

	assert_bool(_bootstrap._client_connected).is_false()
	assert_float(_bootstrap._client_reconnect_remaining_s).is_equal(
		GameBootstrap.CLIENT_RECONNECT_INITIAL_DELAY_S
	)
	assert_bool(_bootstrap.multiplayer.has_multiplayer_peer()).is_false()
	# Not "interrupted": the drop must come from the give-up, not the transport
	# branch of `_service_remote_client`.
	assert_str(_status_text()).contains(GIVE_UP_TEXT)
	assert_str(_status_text()).contains("Retrying in 1s")
	assert_str(_status_text()).not_contains("interrupted")


func test_the_dropped_wait_reconnects_and_restarts_the_bound() -> void:
	_wait_for_a_body_that_never_comes(GameBootstrap.CLIENT_SPAWN_GIVE_UP_S)
	assert_bool(_bootstrap._client_connected).is_false()

	# `_client_connected` is false, so this is exactly the countdown path.
	_bootstrap._service_remote_client(GameBootstrap.CLIENT_RECONNECT_INITIAL_DELAY_S)

	assert_str(_status_text()).starts_with("Reconnecting")
	assert_float(_bootstrap._client_elapsed_s).is_equal(0.0)
	assert_bool(_bootstrap.multiplayer.has_multiplayer_peer()).is_true()

	# The wait is bounded every cycle, not only the first.
	_wait_for_a_body_that_never_comes(GameBootstrap.CLIENT_SPAWN_GIVE_UP_S)

	assert_bool(_bootstrap._client_connected).is_false()
	assert_float(_bootstrap._client_reconnect_remaining_s).is_greater(0.0)
	assert_str(_status_text()).contains(GIVE_UP_TEXT)
