extends GdUnitTestSuite

# `_start_bot()` wiring: the wired fields (`actor`, `frame_count`, `seed_value`)
# and its two `push_error` guards get no coverage from
# `test_game_bootstrap_launch_mode.gd`, which only asserts the pure argument
# parser. A real `NetLoopback` peer, not a bare `Arena`, because
# `spawn_player()` routes through `MultiplayerSpawner.spawn()`, which needs an
# actual multiplayer API bound to the tree (see `test_arena_spawn_order.gd`).
#
# The node is booted through `TestSupport.boot_game`, so its own `_ready()` binds an
# OS-chosen port rather than `DEFAULT_PORT`'s 7777, which a running game server
# holds (#244).

var _net: TestSupport.NetLoopback


func before_test() -> void:
	EventSink.clear()
	_net = TestSupport.NetLoopback.new(get_tree())


func after_test() -> void:
	_net.teardown()
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func test_start_bot_spawns_a_dodge_bot_wired_from_parsed_arguments() -> void:
	var port := await _net.connect_peers()
	assert_int(port).override_failure_message("NetLoopback failed to connect peers").is_greater(0)
	var bootstrap := TestSupport.boot_game(self, _net.server_root)
	bootstrap.arena = _net.server_arena
	var parsed := GameBootstrap.parse_launch_mode(
		PackedStringArray(["--bot=dodge", "--bot-frames=42", "--bot-seed=9"])
	)

	bootstrap._start_bot(parsed)

	var bot := bootstrap.get_node_or_null("DodgeBot") as DodgeBot
	(
		assert_object(bot)
		. override_failure_message("--bot=dodge did not add a DodgeBot child")
		. is_not_null()
	)
	assert_object(bot.actor).is_not_null()
	assert_int(bot.frame_count).is_equal(42)
	assert_int(bot.seed_value).is_equal(9)
	# Freed before `after_test()` tears NetLoopback's arena down: the bot holds
	# a reference to a spawned, replicated body, and freeing it out of order
	# leaves the SceneMultiplayer replication interface with stale tracking.
	bootstrap.free()


func test_start_bot_spawns_the_full_run_bot_with_its_floor_bound() -> void:
	var port := await _net.connect_peers()
	assert_int(port).override_failure_message("NetLoopback failed to connect peers").is_greater(0)
	var bootstrap := TestSupport.boot_game(self, _net.server_root)
	bootstrap.arena = _net.server_arena
	var parsed := GameBootstrap.parse_launch_mode(
		PackedStringArray(["--bot=full-run", "--bot-frames=90", "--run-floors=4"])
	)

	bootstrap._start_bot(parsed)

	var bot := bootstrap.get_node_or_null("FullRunBot") as FullRunBot
	(
		assert_object(bot)
		. override_failure_message("--bot=full-run did not add a FullRunBot child")
		. is_not_null()
	)
	if bot == null:
		bootstrap.free()
		return
	assert_object(bot.actor).is_not_null()
	assert_int(bot.frame_count).is_equal(90)
	assert_int(bot.seed_value).is_equal(GameBootstrap.DEFAULT_BOT_SEED)
	assert_int(bot.floors_to_clear).is_equal(4)
	bootstrap.free()


## #337: `--bot-meditate-floor=` reaches the bot `_start_bot` builds.
func test_start_bot_wires_the_meditate_floor_into_the_full_run_bot() -> void:
	var port := await _net.connect_peers()
	assert_int(port).override_failure_message("NetLoopback failed to connect peers").is_greater(0)
	var bootstrap := TestSupport.boot_game(self, _net.server_root)
	bootstrap.arena = _net.server_arena
	var parsed := GameBootstrap.parse_launch_mode(
		PackedStringArray(["--bot=full-run", "--bot-meditate-floor=3"])
	)

	bootstrap._start_bot(parsed)

	var bot := bootstrap.get_node_or_null("FullRunBot") as FullRunBot
	(
		assert_object(bot)
		. override_failure_message("--bot=full-run did not add a FullRunBot child")
		. is_not_null()
	)
	if bot == null:
		bootstrap.free()
		return
	assert_int(bot.meditate_on_floor).is_equal(3)
	bootstrap.free()


## The prefix hazard `--bot-frames=`/`--bot-seed=` are guarded against on the
## parse side; this is the wiring side's own guard, for a name the build does
## not recognise at all.
func test_start_bot_adds_nothing_for_a_bot_name_this_build_does_not_know() -> void:
	var port := await _net.connect_peers()
	assert_int(port).override_failure_message("NetLoopback failed to connect peers").is_greater(0)
	var bootstrap := TestSupport.boot_game(self, _net.server_root)
	bootstrap.arena = _net.server_arena
	var parsed := GameBootstrap.parse_launch_mode(PackedStringArray(["--bot=unknown"]))

	bootstrap._start_bot(parsed)

	(
		assert_object(bootstrap.get_node_or_null("DodgeBot"))
		. override_failure_message("an unrecognised --bot= name must not spawn a DodgeBot")
		. is_null()
	)
	bootstrap.free()
