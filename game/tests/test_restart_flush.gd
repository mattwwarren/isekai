extends GdUnitTestSuite

# #556: `GameOverScreen.restart()` waits, bounded, for the oracle to acknowledge a
# frame that closes a run before it reloads the scene. `OracleLink` is an autoload
# whose `configure()` drops its buffer, so a terminal frame still unacked at the
# reload is lost. Every test drives the stub link (`LinkSupport.StubPeer`) and the
# screen's `reload_scene` seam, so none touches a model, a socket or the runner's
# own scene.

var _peer: LinkSupport.StubPeer
var _screen: GameOverScreen
var _reloads := 0
## The tree's own multiplayer peer (an offline one under gdUnit). `restart()` closes
## and nulls it before the reload, and the next suite shares this tree.
var _tree_peer: MultiplayerPeer


func before_test() -> void:
	_tree_peer = multiplayer.multiplayer_peer
	EventSink.clear()
	_reloads = 0
	_peer = LinkSupport.StubPeer.new()
	OracleLink.peer_factory = func() -> Variant: return _peer
	var layer := CanvasLayer.new()
	add_child(auto_free(layer))
	_screen = GameOverScreen.new()
	layer.add_child(auto_free(_screen))
	_screen.open(null, GameOverFlow.GAME_OVER_NO_SACRIFICE, 3)
	_screen.reload_scene = func() -> int:
		_reloads += 1
		return OK


func after_test() -> void:
	multiplayer.multiplayer_peer = _tree_peer
	EventSink.clear()
	TestSupport.reset_oracle_link()
	TestSupport.assert_input_flag_clear(self)


# --- detection ---------------------------------------------------------------


func test_has_pending_of_type_matches_only_the_named_types() -> void:
	var terminal := [
		ContractLinkChecks.TYPE_RUN_ENDED,
		ContractLinkChecks.TYPE_DEATH,
		ContractLinkChecks.TYPE_RETURNED,
	]
	var buffer := LinkBuffer.new()
	assert_bool(buffer.has_pending_of_type(terminal)).is_false()

	# The game's own acks fill the buffer on a live link; they are never terminal.
	buffer.enqueue(ContractLinkChecks.TYPE_ACK, {"seq": 1})
	assert_bool(buffer.has_pending_of_type(terminal)).is_false()

	for type_name: String in terminal:
		var single := LinkBuffer.new()
		single.enqueue(type_name, {})
		assert_bool(single.has_pending_of_type(terminal)).is_true()

	buffer.enqueue(ContractLinkChecks.TYPE_RUN_ENDED, {})
	buffer.enqueue(ContractLinkChecks.TYPE_DEATH, {})
	buffer.enqueue(ContractLinkChecks.TYPE_RETURNED, {})
	assert_bool(buffer.has_pending_of_type(terminal)).is_true()
	buffer.ack(10)
	assert_bool(buffer.has_pending_of_type(terminal)).is_false()


func test_terminal_frames_unacked_is_false_with_no_link_and_offline() -> void:
	assert_bool(OracleLink.terminal_frames_unacked()).is_false()

	OracleLink.configure("", TestSupport.ORACLE_WORLD, "")

	assert_bool(OracleLink.terminal_frames_unacked()).is_false()


func test_a_pending_run_ended_is_terminal_until_an_ack_covers_it() -> void:
	_end_run_on_link()
	assert_bool(OracleLink.terminal_frames_unacked()).is_true()

	_oracle_ack(_highest_pending_seq())

	assert_bool(OracleLink.terminal_frames_unacked()).is_false()


func test_a_down_socket_is_not_terminal_unacked() -> void:
	_end_run_on_link()
	LinkSupport.drop_link(_peer)

	assert_array(OracleLink.buffer().pending()).is_not_empty()
	assert_bool(OracleLink.terminal_frames_unacked()).is_false()


# --- the restart wait --------------------------------------------------------


func test_restart_holds_while_a_run_ended_is_unacked_then_releases_on_its_ack() -> void:
	_end_run_on_link()

	_screen.restart()
	for _frame in 3:
		await get_tree().process_frame
	assert_int(_reloads).is_equal(0)

	_oracle_ack(_highest_pending_seq())
	for _frame in 2:
		await get_tree().process_frame

	assert_int(_reloads).is_equal(1)


func test_restart_gives_up_after_the_bound_when_the_oracle_never_acks() -> void:
	_screen.restart_flush_max_s = 0.05
	_end_run_on_link()

	var ok: bool = await _screen.restart()

	assert_bool(ok).is_true()
	assert_int(_reloads).is_equal(1)
	assert_bool(OracleLink.terminal_frames_unacked()).is_true()


func test_restart_does_not_wait_on_a_down_socket() -> void:
	_end_run_on_link()
	LinkSupport.drop_link(_peer)

	var ok: bool = await _screen.restart()

	assert_bool(ok).is_true()
	assert_int(_reloads).is_equal(1)


func test_restart_does_not_wait_offline() -> void:
	OracleLink.configure("", TestSupport.ORACLE_WORLD, "")

	var ok: bool = await _screen.restart()

	assert_bool(ok).is_true()
	assert_int(_reloads).is_equal(1)


func test_ack_frames_alone_never_hold_the_wait() -> void:
	_end_run_on_link()
	# A hello's `last_ack` covers the run_ended, and receiving it enqueues the game's
	# own ack. The oracle sends no ack in reply to an ack, though it does answer one
	# with a ready offer (#609); this stub delivers only what the test hands it, so
	# the buffer holds the game's ack alone.
	var hello := LinkSupport.make_hello_frame(1)
	hello["payload"]["last_ack"] = _highest_pending_seq()
	_peer.deliver(hello)
	OracleLink.poll(TestSupport.LINK_TICK)

	var pending := OracleLink.buffer().pending()
	assert_array(pending).is_not_empty()
	for envelope: Dictionary in pending:
		assert_str(String(envelope["type"])).is_equal(ContractLinkChecks.TYPE_ACK)
	assert_bool(OracleLink.terminal_frames_unacked()).is_false()

	var ok: bool = await _screen.restart()

	assert_bool(ok).is_true()
	assert_int(_reloads).is_equal(1)


func test_a_second_restart_while_waiting_reloads_once() -> void:
	_end_run_on_link()
	_screen.restart()

	var second: bool = await _screen.restart()
	assert_bool(second).is_false()

	_oracle_ack(_highest_pending_seq())
	for _frame in 2:
		await get_tree().process_frame

	assert_int(_reloads).is_equal(1)


func test_a_failed_reload_lets_the_player_retry() -> void:
	_screen.reload_scene = func() -> int:
		_reloads += 1
		return ERR_UNAVAILABLE if _reloads == 1 else OK

	var first: bool = await _screen.restart()
	var second: bool = await _screen.restart()

	assert_bool(first).is_false()
	assert_bool(second).is_true()
	assert_int(_reloads).is_equal(2)


func test_a_closed_screen_does_not_restart() -> void:
	_screen.close()

	var ok: bool = await _screen.restart()

	assert_bool(ok).is_false()
	assert_int(_reloads).is_equal(0)


# --- helpers -----------------------------------------------------------------


## Connects the stub link and ends a run on it. The stub never acks, so the
## `run_ended` frame is on the wire and still pending.
func _end_run_on_link() -> void:
	LinkSupport.connect_oracle_link()
	var run := OracleLink.name_run(4242)
	EventSink.submit_run_ended(
		{"run": run, "reason": "death", "deepest_floor": 1, "actors": ["player:a"]}
	)
	OracleLink.poll(TestSupport.LINK_TICK)
	assert_array(LinkSupport.sent_of_type(_peer, ContractLinkChecks.TYPE_RUN_ENDED)).has_size(1)


## The oracle's cumulative ack through `watermark`, delivered and polled in.
func _oracle_ack(watermark: int) -> void:
	_peer.deliver({"type": ContractLinkChecks.TYPE_ACK, "seq": 1, "payload": {"seq": watermark}})
	OracleLink.poll(TestSupport.LINK_TICK)


func _highest_pending_seq() -> int:
	return int(OracleLink.buffer().pending()[-1]["seq"])
