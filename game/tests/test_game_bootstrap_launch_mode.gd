extends GdUnitTestSuite

# Launch-mode parsing is a pure function so the three modes can be asserted
# without binding a socket (D-AUTH: the listen server and the headless server
# are the same build behind a flag).


func before_test() -> void:
	GameBootstrap.forget_join_answer()


func after_test() -> void:
	GameBootstrap.forget_join_answer()
	TestSupport.assert_input_flag_clear(self)


func test_no_arguments_is_a_listen_server_with_a_local_client() -> void:
	var parsed := GameBootstrap.parse_launch_mode(PackedStringArray([]))
	assert_int(parsed["mode"]).is_equal(GameBootstrap.LaunchMode.LISTEN_SERVER_WITH_LOCAL_CLIENT)
	assert_int(parsed["port"]).is_equal(GameBootstrap.DEFAULT_PORT)
	assert_bool(parsed["turn_based"]).is_true()


## The assertions above compare the parsed port to `DEFAULT_PORT` itself, so they
## would still pass if the constant moved. This pins the number a player's client
## and `scripts/demo.sh` both expect, while tests stop taking it (#244).
func test_the_default_port_is_still_7777() -> void:
	assert_int(GameBootstrap.DEFAULT_PORT).is_equal(7777)
	(
		assert_int(int(ProjectSettings.get_setting(GameBootstrap.DEFAULT_CONNECT_PORT_SETTING)))
		. is_equal(7777)
	)


func test_server_flag_is_a_headless_server() -> void:
	var parsed := GameBootstrap.parse_launch_mode(PackedStringArray(["--server"]))
	assert_int(parsed["mode"]).is_equal(GameBootstrap.LaunchMode.HEADLESS_SERVER)
	assert_int(parsed["port"]).is_equal(GameBootstrap.DEFAULT_PORT)


func test_connect_flag_is_a_remote_client_on_the_default_port() -> void:
	var parsed := GameBootstrap.parse_launch_mode(PackedStringArray(["--connect=127.0.0.1"]))
	assert_int(parsed["mode"]).is_equal(GameBootstrap.LaunchMode.REMOTE_CLIENT)
	assert_str(parsed["host"]).is_equal("127.0.0.1")
	assert_int(parsed["port"]).is_equal(GameBootstrap.DEFAULT_PORT)


func test_connect_flag_carries_an_explicit_port() -> void:
	var parsed := GameBootstrap.parse_launch_mode(PackedStringArray(["--connect=10.0.0.4:9911"]))
	assert_int(parsed["mode"]).is_equal(GameBootstrap.LaunchMode.REMOTE_CLIENT)
	assert_str(parsed["host"]).is_equal("10.0.0.4")
	assert_int(parsed["port"]).is_equal(9911)


func test_server_flag_carries_an_explicit_port() -> void:
	var parsed := GameBootstrap.parse_launch_mode(PackedStringArray(["--server", "--port=9912"]))
	assert_int(parsed["mode"]).is_equal(GameBootstrap.LaunchMode.HEADLESS_SERVER)
	assert_int(parsed["port"]).is_equal(9912)


func test_unrecognised_arguments_are_ignored() -> void:
	var parsed := GameBootstrap.parse_launch_mode(PackedStringArray(["--verbose", "nonsense"]))
	assert_int(parsed["mode"]).is_equal(GameBootstrap.LaunchMode.LISTEN_SERVER_WITH_LOCAL_CLIENT)
	assert_bool(parsed["turn_based"]).is_true()
	assert_bool(parsed["touch"]).is_false()


func test_touch_flag_is_parsed_without_changing_the_launch_mode() -> void:
	var parsed := GameBootstrap.parse_launch_mode(PackedStringArray(["--touch"]))
	assert_int(parsed["mode"]).is_equal(GameBootstrap.LaunchMode.LISTEN_SERVER_WITH_LOCAL_CLIENT)
	assert_bool(parsed["touch"]).is_true()


## No oracle configured is the offline sandbox: an empty base URL, an empty
## token (which is also the oracle's own "the check is disabled" value), and the
## oracle's own default world id.
func test_oracle_arguments_default_to_the_offline_sandbox() -> void:
	var parsed := GameBootstrap.parse_launch_mode(PackedStringArray([]))
	assert_str(parsed["oracle"]).is_equal("")
	assert_str(parsed["world"]).is_equal(GameBootstrap.DEFAULT_WORLD_ID)
	assert_str(parsed["oracle_token"]).is_equal("")


func test_oracle_arguments_are_parsed() -> void:
	var parsed := GameBootstrap.parse_launch_mode(
		PackedStringArray(
			["--oracle=http://10.0.0.9:8000", "--world=world-7", "--oracle-token=secret"]
		)
	)
	assert_str(parsed["oracle"]).is_equal("http://10.0.0.9:8000")
	assert_str(parsed["world"]).is_equal("world-7")
	assert_str(parsed["oracle_token"]).is_equal("secret")


func test_oracle_token_falls_back_to_the_environment() -> void:
	var parsed := GameBootstrap.parse_launch_mode(PackedStringArray([]), "environment-secret")
	assert_str(parsed["oracle_token"]).is_equal("environment-secret")


func test_cli_oracle_token_takes_precedence_over_the_environment() -> void:
	var parsed := GameBootstrap.parse_launch_mode(
		PackedStringArray(["--oracle-token=cli-secret"]), "environment-secret"
	)
	assert_str(parsed["oracle_token"]).is_equal("cli-secret")


func test_an_empty_cli_oracle_token_can_disable_the_environment_token() -> void:
	var parsed := GameBootstrap.parse_launch_mode(
		PackedStringArray(["--oracle-token="]), "environment-secret"
	)
	assert_str(parsed["oracle_token"]).is_equal("")


## `--oracle-token=` begins with `--oracle`, so a prefix test written in the
## wrong order would swallow it into the base URL.
func test_oracle_token_is_not_swallowed_by_the_oracle_url_prefix() -> void:
	var parsed := GameBootstrap.parse_launch_mode(PackedStringArray(["--oracle-token=secret"]))
	assert_str(parsed["oracle"]).is_equal("")
	assert_str(parsed["oracle_token"]).is_equal("secret")


## No bot is the ordinary launch: an empty name, and the C6 loop's own defaults
## standing by for the run that does ask for one.
func test_bot_arguments_default_to_no_bot() -> void:
	var parsed := GameBootstrap.parse_launch_mode(PackedStringArray([]))
	assert_str(parsed["bot"]).is_equal("")
	assert_int(parsed["bot_frames"]).is_equal(GameBootstrap.DEFAULT_BOT_FRAMES)
	assert_bool(parsed["bot_frames_explicit"]).is_false()
	assert_int(parsed["bot_seed"]).is_equal(GameBootstrap.DEFAULT_BOT_SEED)


## The two constants are restated independently (see `DEFAULT_BOT_FRAMES`'s own
## comment), so nothing else catches them drifting apart if one changes alone.
func test_default_bot_frames_matches_dodge_bots_own_default() -> void:
	assert_int(GameBootstrap.DEFAULT_BOT_FRAMES).is_equal(DodgeBot.DEFAULT_FRAMES)


## The same drift guard as above, for the sibling constant duplicated for the
## identical reason.
func test_default_bot_seed_matches_dodge_bots_own_default() -> void:
	assert_int(GameBootstrap.DEFAULT_BOT_SEED).is_equal(DodgeBot.DEFAULT_SEED)


func test_bot_arguments_are_parsed() -> void:
	var parsed := GameBootstrap.parse_launch_mode(
		PackedStringArray(["--bot=dodge", "--bot-frames=900", "--bot-seed=7"])
	)
	assert_str(parsed["bot"]).is_equal("dodge")
	assert_int(parsed["bot_frames"]).is_equal(900)
	assert_bool(parsed["bot_frames_explicit"]).is_true()
	assert_int(parsed["bot_seed"]).is_equal(7)


func test_full_run_bot_arguments_include_a_bounded_floor_count() -> void:
	var parsed := GameBootstrap.parse_launch_mode(
		PackedStringArray(["--bot=full-run", "--run-floors=5"])
	)
	assert_str(parsed["bot"]).is_equal(GameBootstrap.FULL_RUN_BOT)
	assert_int(parsed["run_floors"]).is_equal(5)


func test_run_floor_count_is_clamped_to_one() -> void:
	var parsed := GameBootstrap.parse_launch_mode(PackedStringArray(["--run-floors=0"]))
	assert_int(parsed["run_floors"]).is_equal(1)


## The meditation walk (#337) is opt-in: with no flag the bot's floor is -1, which
## leaves its descent policy alone.
func test_bot_meditate_floor_defaults_to_off() -> void:
	var parsed := GameBootstrap.parse_launch_mode(PackedStringArray(["--bot=full-run"]))
	assert_int(parsed["bot_meditate_floor"]).is_equal(-1)


func test_bot_meditate_floor_is_parsed_without_changing_the_bot_name() -> void:
	var parsed := GameBootstrap.parse_launch_mode(
		PackedStringArray(["--bot=full-run", "--bot-meditate-floor=2"])
	)
	assert_int(parsed["bot_meditate_floor"]).is_equal(2)
	assert_str(parsed["bot"]).is_equal(GameBootstrap.FULL_RUN_BOT)


## RFC 0016 T1 (#1025): the measurement ledger switch is off by default, and it
## is parsed without changing the bot's name.
func test_bot_ledger_defaults_to_off() -> void:
	var parsed := GameBootstrap.parse_launch_mode(PackedStringArray(["--bot=full-run"]))
	assert_str(parsed["bot_ledger"]).is_empty()


func test_bot_ledger_is_parsed_without_changing_the_bot_name() -> void:
	var parsed := GameBootstrap.parse_launch_mode(
		PackedStringArray(["--bot=full-run", "--bot-ledger=res://tests/fixtures/x.json"])
	)
	assert_str(parsed["bot_ledger"]).is_equal("res://tests/fixtures/x.json")
	assert_str(parsed["bot"]).is_equal(GameBootstrap.FULL_RUN_BOT)


func test_bot_ledger_alone_is_not_swallowed_into_the_bot_name() -> void:
	var parsed := GameBootstrap.parse_launch_mode(PackedStringArray(["--bot-ledger=/tmp/l.json"]))
	assert_str(parsed["bot_ledger"]).is_equal("/tmp/l.json")
	assert_str(parsed["bot"]).is_empty()


## RFC 0021 T1 (#1282): the defence is opt-in, and the flag is not read as a bot name.
func test_bot_defend_is_off_by_default_and_a_bare_flag_turns_it_on() -> void:
	var off := GameBootstrap.parse_launch_mode(PackedStringArray(["--bot=full-run"]))
	assert_bool(off["bot_defend"]).is_false()
	var on := GameBootstrap.parse_launch_mode(PackedStringArray(["--bot-defend"]))
	assert_bool(on["bot_defend"]).is_true()
	assert_str(on["bot"]).is_empty()


func test_a_negative_bot_meditate_floor_is_clamped_to_off() -> void:
	var parsed := GameBootstrap.parse_launch_mode(PackedStringArray(["--bot-meditate-floor=-5"]))
	assert_int(parsed["bot_meditate_floor"]).is_equal(-1)


## `--bot-frames=` and `--bot-seed=` both begin with `--bot`, the same prefix
## hazard `--oracle-token=` has against `--oracle=`.
func test_bot_frames_and_seed_are_not_swallowed_by_the_bot_name_prefix() -> void:
	var parsed := GameBootstrap.parse_launch_mode(
		PackedStringArray(["--bot-frames=120", "--bot-seed=3"])
	)
	assert_str(parsed["bot"]).is_equal("")
	assert_int(parsed["bot_frames"]).is_equal(120)
	assert_int(parsed["bot_seed"]).is_equal(3)


## The bot rides on top of a launch mode rather than being one: the C6 loop is a
## headless server that also happens to drive its own player.
func test_a_bot_does_not_change_the_launch_mode() -> void:
	var parsed := GameBootstrap.parse_launch_mode(PackedStringArray(["--server", "--bot=dodge"]))
	assert_int(parsed["mode"]).is_equal(GameBootstrap.LaunchMode.HEADLESS_SERVER)
	assert_str(parsed["bot"]).is_equal("dodge")


func test_playground_max_stats_selects_every_category_and_floor() -> void:
	var parsed := GameBootstrap.parse_launch_mode(PackedStringArray(["--max-stats", "--floor=2"]))
	assert_array(parsed["max_categories"]).contains_exactly_in_any_order(
		DebugLoadout.ALL_CATEGORIES
	)
	assert_int(parsed["floor"]).is_equal(2)


func test_playground_max_flag_keeps_only_the_requested_categories() -> void:
	var parsed := GameBootstrap.parse_launch_mode(
		PackedStringArray(["--max=dodge, sneak, speed, dodge"])
	)
	assert_array(parsed["max_categories"]).is_equal(["dodge", "sneak", "speed"])


func test_playground_seed_and_deep_floor_are_parsed() -> void:
	var parsed := GameBootstrap.parse_launch_mode(
		PackedStringArray(["--seed=4242", "--floor=9999", "--max=survival"])
	)
	assert_int(parsed["run_seed"]).is_equal(4242)
	assert_int(parsed["floor"]).is_equal(9999)
	assert_array(parsed["max_categories"]).is_equal(["survival"])


## The false bottom's own screen (D-BOTTOM, RFC 0008 B3) is answered for a
## scripted body — a tool capture or `--skip-intro` — but never for a bot, which
## reaches the real screen and answers it as a player would. Deliberately not
## `taunt_card_suppressed`, which a bot launch also sets.
func test_bottom_auto_answers_covers_scripted_and_skip_intro_launches_but_not_a_bot() -> void:
	var cases := [
		[PackedStringArray([]), false, false],
		[PackedStringArray(["--skip-intro"]), false, true],
		[PackedStringArray([]), true, true],
		[PackedStringArray(["--bot=full-run"]), false, false],
		[PackedStringArray(["--server", "--bot=dodge"]), false, false],
		[PackedStringArray(["--connect=127.0.0.1", "--skip-intro"]), false, true],
	]
	for entry: Array in cases:
		var args: PackedStringArray = entry[0]
		var parsed := GameBootstrap.parse_launch_mode(args)
		(
			assert_bool(GameBootstrap.bottom_auto_answers(parsed, bool(entry[1])))
			. override_failure_message("%s suppressed=%s" % [str(args), str(entry[1])])
			. is_equal(bool(entry[2]))
		)


## `--level-up-wait-s=<seconds>` (#664): how long a level-up menu listens for the
## oracle before it shows the canned upgrades. The parser only reads the number;
## `RunLevelUp.configure_listening_wait` clamps it, in one place.
func test_level_up_wait_defaults_to_the_listening_deadline() -> void:
	var parsed := GameBootstrap.parse_launch_mode(PackedStringArray([]))

	assert_int(parsed[GameBootstrap.LEVEL_UP_WAIT_S_KEY]).is_equal(
		roundi(float(RunLevelUp.LISTENING_DEADLINE_MS) / 1000.0)
	)
	assert_int(parsed[GameBootstrap.LEVEL_UP_WAIT_S_KEY]).is_equal(60)


func test_level_up_wait_flag_is_parsed_without_changing_the_launch_mode() -> void:
	var parsed := GameBootstrap.parse_launch_mode(
		PackedStringArray(["--server", "--level-up-wait-s=300"])
	)

	assert_int(parsed[GameBootstrap.LEVEL_UP_WAIT_S_KEY]).is_equal(300)
	assert_int(parsed["mode"]).is_equal(GameBootstrap.LaunchMode.HEADLESS_SERVER)


func test_a_malformed_level_up_wait_keeps_the_default() -> void:
	for arg: String in ["--level-up-wait-s=abc", "--level-up-wait-s=", "--level-up-wait-s=90.5"]:
		var parsed := GameBootstrap.parse_launch_mode(PackedStringArray([arg]))
		(
			assert_int(parsed[GameBootstrap.LEVEL_UP_WAIT_S_KEY])
			. override_failure_message("a malformed value keeps the default: %s" % arg)
			. is_equal(60)
		)


func test_the_parser_does_not_clamp_the_level_up_wait() -> void:
	var short := GameBootstrap.parse_launch_mode(PackedStringArray(["--level-up-wait-s=5"]))
	var long := GameBootstrap.parse_launch_mode(PackedStringArray(["--level-up-wait-s=99999"]))

	assert_int(short[GameBootstrap.LEVEL_UP_WAIT_S_KEY]).is_equal(5)
	assert_int(long[GameBootstrap.LEVEL_UP_WAIT_S_KEY]).is_equal(99999)


func test_the_join_screen_is_armed_only_for_an_interactive_launch() -> void:
	var no_args := PackedStringArray()

	assert_bool(GameBootstrap.join_screen_armed(no_args, "", false, false, "x11")).is_true()
	assert_bool(GameBootstrap.join_screen_armed(no_args, "", false, false, "android")).is_true()


func test_the_join_screen_is_never_armed_for_a_scripted_or_headless_launch() -> void:
	var no_args := PackedStringArray()
	var with_args := PackedStringArray(["--server"])

	assert_bool(GameBootstrap.join_screen_armed(with_args, "", false, false, "x11")).is_false()
	(
		assert_bool(GameBootstrap.join_screen_armed(no_args, "192.168.1.50", false, false, "x11"))
		. is_false()
	)
	assert_bool(GameBootstrap.join_screen_armed(no_args, "", true, false, "x11")).is_false()
	assert_bool(GameBootstrap.join_screen_armed(no_args, "", false, true, "x11")).is_false()
	(
		assert_bool(
			GameBootstrap.join_screen_armed(
				no_args, "", false, false, GameBootstrap.HEADLESS_DISPLAY_SERVER
			)
		)
		. is_false()
	)


func test_a_server_on_a_real_display_is_a_windowed_server() -> void:
	var bare := GameBootstrap.parse_launch_mode(PackedStringArray(["--server"]))
	var scripted := GameBootstrap.parse_launch_mode(
		PackedStringArray(["--server", "--port=0", "--bot=dodge"])
	)

	for display_name in ["x11", "windows", "macos", "android"]:
		assert_bool(GameBootstrap.windowed_server_launch(bare, display_name)).is_true()
	assert_bool(GameBootstrap.windowed_server_launch(scripted, "x11")).is_true()


func test_a_server_under_the_headless_display_is_not_windowed() -> void:
	var parsed := GameBootstrap.parse_launch_mode(PackedStringArray(["--server"]))

	(
		assert_bool(
			GameBootstrap.windowed_server_launch(parsed, GameBootstrap.HEADLESS_DISPLAY_SERVER)
		)
		. is_false()
	)


func test_a_launch_that_is_not_a_server_is_never_a_windowed_server() -> void:
	var launches := [
		PackedStringArray(),
		PackedStringArray(["--connect=h:1"]),
		# The last flag wins, so this is a client, and a client with a window is fine.
		PackedStringArray(["--server", "--connect=h"]),
		PackedStringArray(["--max-stats"]),
	]

	for args: PackedStringArray in launches:
		var parsed := GameBootstrap.parse_launch_mode(args)
		assert_bool(GameBootstrap.windowed_server_launch(parsed, "x11")).is_false()
		(
			assert_bool(
				GameBootstrap.windowed_server_launch(parsed, GameBootstrap.HEADLESS_DISPLAY_SERVER)
			)
			. is_false()
		)
	# A malformed dictionary must not warn: the missing mode defaults to LISTEN.
	assert_bool(GameBootstrap.windowed_server_launch({}, "x11")).is_false()


func test_the_windowed_server_warning_names_the_stall_and_the_fix() -> void:
	var warning := GameBootstrap.windowed_server_warning()

	assert_str(warning).contains("godot --headless")
	assert_str(warning).contains("--server")
	assert_str(warning).contains("main thread")
	assert_str(warning).contains("stops polling")
	assert_bool(warning.contains("\n")).is_false()


func test_no_join_answer_is_held_until_the_screen_gives_one() -> void:
	assert_bool(GameBootstrap.join_answered).is_false()
	assert_int(GameBootstrap.join_answer.size()).is_equal(0)


func test_a_held_empty_answer_is_an_answer_and_is_not_the_unanswered_state() -> void:
	GameBootstrap.hold_join_answer(PackedStringArray())

	assert_bool(GameBootstrap.join_answered).is_true()
	assert_int(GameBootstrap.join_answer.size()).is_equal(0)


func test_a_held_answer_keeps_the_exact_arguments() -> void:
	GameBootstrap.hold_join_answer(PackedStringArray(["--connect=10.0.0.7:9000"]))

	assert_bool(GameBootstrap.join_answered).is_true()
	assert_array(Array(GameBootstrap.join_answer)).is_equal(["--connect=10.0.0.7:9000"])


func test_forgetting_the_answer_returns_to_unanswered() -> void:
	GameBootstrap.hold_join_answer(PackedStringArray())

	GameBootstrap.forget_join_answer()

	assert_bool(GameBootstrap.join_answered).is_false()
	assert_int(GameBootstrap.join_answer.size()).is_equal(0)
