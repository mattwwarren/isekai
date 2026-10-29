extends GdUnitTestSuite

# The boot warning for a `--server` host that still has a window (#917). A windowed
# host blocks on presenting a frame once its window is hidden and stops polling the
# network, so clients time out. The predicate and the text are asserted in
# `test_game_bootstrap_launch_mode.gd`; this proves `_launch` is wired to them on
# every path. Every suite runs `--headless`, so the display name is faked through
# `TestSupport.boot_game`. `push_warning` output is not assertable in gdUnit4, so
# the test reads `windowed_server_warned`.

var _net: NetLoopback
var _bootstrap: GameBootstrap


func before_test() -> void:
	EventSink.clear()
	GameBootstrap.forget_join_answer()
	_net = NetLoopback.new(get_tree())


func after_test() -> void:
	# Freed before `_net.teardown()`, for the reason given in
	# `test_game_bootstrap_start_bot.gd`: the booted game spawned a replicated body.
	if is_instance_valid(_bootstrap):
		_bootstrap.free()
	_bootstrap = null
	_net.teardown()
	GameBootstrap.forget_join_answer()
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func test_a_server_on_a_real_display_warns() -> void:
	_bootstrap = TestSupport.boot_game(
		self, _net.server_root, 0, PackedStringArray(["--server"]), "x11"
	)

	assert_bool(_bootstrap.windowed_server_warned).is_true()


func test_a_server_under_headless_does_not_warn() -> void:
	_bootstrap = TestSupport.boot_game(
		self,
		_net.server_root,
		0,
		PackedStringArray(["--server"]),
		GameBootstrap.HEADLESS_DISPLAY_SERVER
	)

	assert_bool(_bootstrap.windowed_server_warned).is_false()


func test_a_listen_launch_on_a_real_display_does_not_warn() -> void:
	_bootstrap = TestSupport.boot_game(self, _net.server_root, 0, PackedStringArray(), "x11")

	assert_bool(_bootstrap.windowed_server_warned).is_false()


## A held answer makes `_ready` relaunch it and ignore the injected arguments, so the
## held `--port=0` supplies the bind. The warning repeats on each relaunch (a scene
## restart is a fresh host window), which this pins.
func test_a_held_server_answer_warns_on_relaunch() -> void:
	GameBootstrap.hold_join_answer(PackedStringArray(["--server", "--port=0"]))

	_bootstrap = TestSupport.boot_game(self, _net.server_root, 0, PackedStringArray(), "x11")

	assert_bool(_bootstrap.windowed_server_warned).is_true()
