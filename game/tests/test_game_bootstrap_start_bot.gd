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

var _net: NetLoopback


func before_test() -> void:
	EventSink.clear()
	SkillLedger.clear()
	_net = NetLoopback.new(get_tree())


func after_test() -> void:
	_net.teardown()
	TestSupport.reset_oracle_link()
	SkillLedger.clear()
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


## RFC 0016 T1 (#1025): `--bot-ledger=` reaches the bot `_start_bot` builds, and
## the bot seeds the body's ledger from it when no oracle link is live.
func test_start_bot_wires_the_ledger_path_and_seeds_the_body() -> void:
	var port := await _net.connect_peers()
	assert_int(port).override_failure_message("NetLoopback failed to connect peers").is_greater(0)
	var bootstrap := TestSupport.boot_game(self, _net.server_root)
	bootstrap.arena = _net.server_arena
	var parsed := GameBootstrap.parse_launch_mode(
		PackedStringArray(
			["--bot=full-run", "--bot-ledger=res://tests/fixtures/ledger_2026-11-12_run.json"]
		)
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
	assert_str(bot.ledger_path).is_equal("res://tests/fixtures/ledger_2026-11-12_run.json")
	assert_int(SkillLedger.skills_for(bot.actor.actor_id).size()).is_equal(20)
	bootstrap.free()


## The launch-path oracle guard: `_launch` configures the link before `_start_bot`,
## so a live link must refuse the switch and seed nothing.
func test_start_bot_refuses_the_ledger_while_the_oracle_link_is_live() -> void:
	var port := await _net.connect_peers()
	assert_int(port).override_failure_message("NetLoopback failed to connect peers").is_greater(0)
	var bootstrap := TestSupport.boot_game(self, _net.server_root)
	bootstrap.arena = _net.server_arena
	# Set after boot: `_launch` configures the link after boot too, and the stub
	# keeps it from dialling the placeholder host.
	var peer := LinkSupport.StubPeer.new()
	OracleLink.peer_factory = func() -> Variant: return peer
	OracleLink.configure(TestSupport.ORACLE_URL, TestSupport.ORACLE_WORLD, "")
	var parsed := GameBootstrap.parse_launch_mode(
		PackedStringArray(
			["--bot=full-run", "--bot-ledger=res://tests/fixtures/ledger_2026-11-12_run.json"]
		)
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
	assert_str(bot._ledger_error).is_equal("oracle-active")
	assert_array(SkillLedger.skills_for(bot.actor.actor_id)).is_empty()
	bootstrap.free()


## RFC 0021 T1 (#1282): `--bot-defend` reaches the bot `_start_bot` builds, and nothing
## else turns the defence on.
func test_start_bot_wires_the_defend_flag_into_the_full_run_bot() -> void:
	var port := await _net.connect_peers()
	assert_int(port).override_failure_message("NetLoopback failed to connect peers").is_greater(0)
	for flags: Array in [["--bot=full-run"], ["--bot=full-run", "--bot-defend"]]:
		var bootstrap := TestSupport.boot_game(self, _net.server_root)
		bootstrap.arena = _net.server_arena
		bootstrap._start_bot(GameBootstrap.parse_launch_mode(PackedStringArray(flags)))
		var bot := bootstrap.get_node_or_null("FullRunBot") as FullRunBot
		assert_object(bot).is_not_null()
		if bot != null:
			assert_bool(bot.defend).is_equal(flags.has("--bot-defend"))
		bootstrap.free()
