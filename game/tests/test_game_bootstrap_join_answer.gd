extends GdUnitTestSuite

## The join screen's answer outlives a restart. `GameOverScreen.restart` reloads the
## scene, so `GameBootstrap._ready` runs again in the same process; the answer the
## screen gave is held in a static and re-launched without asking again, and
## without setting `_launch_args_set`, so the offline record is still kept. The
## display name is faked as "x11" through `use_display_name`: every suite runs
## under `--headless`, where the screen never arms.

var _net: NetLoopback
var _booted: Array[GameBootstrap] = []


func before_test() -> void:
	EventSink.clear()
	GameBootstrap.suppress_intro = false
	GameBootstrap.forget_join_answer()
	_net = NetLoopback.new(get_tree())


func after_test() -> void:
	# Freed before `_net.teardown()`, for the reason given in
	# `test_game_bootstrap_start_bot.gd`: a booted game spawns a replicated body.
	for bootstrap in _booted:
		if is_instance_valid(bootstrap):
			bootstrap.free()
	_booted.clear()
	GameBootstrap.forget_join_answer()
	GameBootstrap.suppress_intro = false
	_net.teardown()
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func _answer() -> PackedStringArray:
	return PackedStringArray(["--server", "--port=0"])


## A bootstrap on a pretend real display. Injected arguments only when asked, since
## injecting any switches the screen off (`args_injected`).
func _boot(args := PackedStringArray()) -> GameBootstrap:
	var bootstrap := GameBootstrap.new()
	bootstrap.use_display_name("x11")
	if not args.is_empty():
		bootstrap.use_launch_args(args)
	_booted.append(bootstrap)
	_net.server_root.add_child(bootstrap)
	return bootstrap


func test_an_unanswered_interactive_launch_shows_the_join_screen() -> void:
	var bootstrap := _boot()

	var screen := bootstrap.get_node_or_null("JoinLayer/JoinScreen") as JoinScreen
	assert_object(screen).is_not_null()
	if screen != null:
		assert_bool(screen.is_open()).is_true()
	assert_object(bootstrap.arena).is_null()


func test_the_screens_answer_is_held_and_launches() -> void:
	var bootstrap := _boot()
	var screen := bootstrap.get_node("JoinLayer/JoinScreen") as JoinScreen

	screen.chosen.emit(_answer())

	assert_bool(GameBootstrap.join_answered).is_true()
	assert_array(Array(GameBootstrap.join_answer)).is_equal(["--server", "--port=0"])
	assert_bool(bootstrap.get_node("JoinLayer").is_queued_for_deletion()).is_true()
	assert_bool(bootstrap._launch_args_set).is_false()
	TestSupport.assert_game_listening(self, bootstrap, 0)


func test_a_second_ready_with_an_answer_held_launches_it_without_the_screen() -> void:
	GameBootstrap.hold_join_answer(_answer())

	var bootstrap := _boot()

	assert_object(bootstrap.get_node_or_null("JoinLayer")).is_null()
	assert_object(bootstrap.arena).is_not_null()
	assert_bool(bootstrap._launch_args_set).is_false()
	TestSupport.assert_game_listening(self, bootstrap, 0)


func test_a_launch_with_arguments_never_shows_the_screen_on_a_display() -> void:
	var bootstrap := _boot(_answer())

	assert_object(bootstrap.get_node_or_null("JoinLayer")).is_null()
	TestSupport.assert_game_listening(self, bootstrap, 0)
