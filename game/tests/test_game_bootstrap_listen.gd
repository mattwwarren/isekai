extends GdUnitTestSuite

# What `GameBootstrap._start_server` reports about its bind, and the two
# `TestSupport` helpers built on it (#244): a booted game listens on a port the OS
# chose, and a game that could not bind fails the calling test with a message
# naming the port. `NetLoopback` is built without `connect_peers()` -- the game
# under test brings its own peer -- and its `teardown()` tolerates that.

var _net: NetLoopback
var _bootstrap: GameBootstrap
var _blocker: ENetMultiplayerPeer


func before_test() -> void:
	EventSink.clear()
	_net = NetLoopback.new(get_tree())


func after_test() -> void:
	# Freed before `_net.teardown()`, for the reason given in
	# `test_game_bootstrap_start_bot.gd`: the booted game spawned a replicated body.
	if is_instance_valid(_bootstrap):
		_bootstrap.free()
	_bootstrap = null
	if _blocker != null:
		_blocker.close()
	_blocker = null
	_net.teardown()
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func test_a_booted_game_listens_on_an_os_chosen_port() -> void:
	_bootstrap = TestSupport.boot_game(self, _net.server_root)

	assert_int(_bootstrap.listen_port).is_greater(0)
	assert_int(_bootstrap.listen_port).is_not_equal(GameBootstrap.DEFAULT_PORT)
	assert_int(_bootstrap.listen_error).is_equal(OK)


## A real launch draws reactions (RFC 0020 B1); a bare arena fixture does not.
func test_a_booted_game_turns_the_clash_on() -> void:
	_bootstrap = TestSupport.boot_game(self, _net.server_root)

	assert_bool(_bootstrap.arena.clash_enabled).is_true()


## The run log for this test carries the engine's "Couldn't create an ENet host."
## and `net: cannot listen on <port>` errors, by design: they are the failure this
## test provokes. gdUnit4 does not fail a test on `push_error`, so the assertion
## message is what makes a game that cannot bind loud in a test, and this is what
## proves it names the port. The player-facing side is the on-screen test below.
func test_a_bind_failure_names_the_port() -> void:
	_blocker = ENetMultiplayerPeer.new()
	assert_int(_blocker.create_server(0)).is_equal(OK)
	var port := _blocker.host.get_local_port()
	# Not in the tree: the failure path returns before `_start_server` reaches
	# `multiplayer`, so a bare node can be asked to bind.
	var bootstrap: GameBootstrap = auto_free(GameBootstrap.new())

	bootstrap._start_server(port)

	assert_int(bootstrap.listen_port).is_equal(-1)
	assert_int(bootstrap.listen_error).is_not_equal(OK)
	(
		assert_failure(func() -> void: TestSupport.assert_game_listening(self, bootstrap, port))
		. is_failed()
		. contains_message("port %d" % port)
	)


## The failure is also on screen, in plain words that name the port and the way
## out (#498): a player who double-clicked the game sees no log, and a game that
## could not bind otherwise looks like it is running. Same blocker setup as
## above; `_show_client_status` never touches `arena` or `multiplayer`, so a bare
## node can build the overlay.
func test_a_bind_failure_shows_a_plain_message_naming_the_port_on_screen() -> void:
	_blocker = ENetMultiplayerPeer.new()
	assert_int(_blocker.create_server(0)).is_equal(OK)
	var port := _blocker.host.get_local_port()
	var bootstrap: GameBootstrap = auto_free(GameBootstrap.new())

	bootstrap._start_server(port)

	var label := bootstrap.get_node_or_null("ClientConnectionStatus/Message") as Label
	assert_bool(label != null).override_failure_message("no on-screen bind failure").is_true()
	if label != null:
		assert_str(label.text).contains("Cannot host")
		assert_str(label.text).contains("port %d" % port)
		assert_str(label.text).contains("--port=")
		var layer := bootstrap.get_node("ClientConnectionStatus") as CanvasLayer
		assert_bool(layer.visible).is_true()
