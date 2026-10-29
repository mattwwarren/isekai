extends GdUnitTestSuite

## The join screen (menu system spec, 2026-10-28): one host entry, remembered,
## producing the arguments the command line would. It is shown only on an
## interactive launch (D-ASK). Every file here lives under gdUnit4's `user://tmp`;
## the real `user://join.cfg` is never touched.

var _dir := ""
var _path := ""


func before_test() -> void:
	_dir = create_temp_dir("join_screen")
	_path = _dir.path_join("join.cfg")


func after_test() -> void:
	clean_temp_dir()
	TestSupport.assert_input_flag_clear(self)


func _screen() -> JoinScreen:
	var screen := JoinScreen.new()
	screen.remember_path = _path
	add_child(auto_free(screen))
	return screen


func test_a_bare_host_becomes_a_connect_argument() -> void:
	var result := JoinScreen.parse_entry("192.168.1.50")

	assert_bool(result["ok"]).is_true()
	assert_array(Array(result["args"])).is_equal(["--connect=192.168.1.50"])


func test_a_host_with_a_port_keeps_it() -> void:
	var result := JoinScreen.parse_entry("  host.example:7788 ")

	assert_bool(result["ok"]).is_true()
	assert_array(Array(result["args"])).is_equal(["--connect=host.example:7788"])


func test_an_empty_entry_is_refused_with_a_reason() -> void:
	var result := JoinScreen.parse_entry("   ")

	assert_bool(result["ok"]).is_false()
	assert_str(result["error"]).is_equal(JoinScreen.EMPTY_HOST_TEXT)


func test_a_non_numeric_port_is_refused() -> void:
	var result := JoinScreen.parse_entry("host:abc")

	assert_bool(result["ok"]).is_false()
	assert_str(result["error"]).is_equal(JoinScreen.BAD_PORT_TEXT)


func test_a_host_with_a_space_in_it_is_refused() -> void:
	assert_bool(JoinScreen.parse_entry("my host")["ok"]).is_false()


func test_the_parsed_arguments_round_trip_through_the_launch_parser() -> void:
	var args: PackedStringArray = JoinScreen.parse_entry("10.0.0.7:9000")["args"]

	var parsed := GameBootstrap.parse_launch_mode(args)

	assert_int(parsed["mode"]).is_equal(GameBootstrap.LaunchMode.REMOTE_CLIENT)
	assert_str(parsed["host"]).is_equal("10.0.0.7")
	assert_int(parsed["port"]).is_equal(9000)


func test_play_here_emits_no_arguments() -> void:
	var screen := _screen()
	var emitted: Array = []
	screen.chosen.connect(func(args: PackedStringArray) -> void: emitted.append(args))

	screen.play_here()

	assert_int(emitted.size()).is_equal(1)
	assert_int(emitted[0].size()).is_equal(0)


func test_join_with_a_bad_entry_stays_open_and_says_why() -> void:
	var screen := _screen()
	screen.open()
	var emitted: Array = []
	screen.chosen.connect(func(args: PackedStringArray) -> void: emitted.append(args))

	screen.join("")

	assert_int(emitted.size()).is_equal(0)
	assert_bool(screen.is_open()).is_true()
	assert_str(screen.status_text()).is_equal(JoinScreen.EMPTY_HOST_TEXT)


# --- New in this revision: the stricter validation ---


func test_an_empty_host_part_is_refused() -> void:
	var result := JoinScreen.parse_entry(":7777")

	assert_bool(result["ok"]).is_false()
	assert_str(result["error"]).is_equal(JoinScreen.EMPTY_HOST_TEXT)


func test_a_port_of_zero_is_refused() -> void:
	var result := JoinScreen.parse_entry("host:0")

	assert_bool(result["ok"]).is_false()
	assert_str(result["error"]).is_equal(JoinScreen.BAD_PORT_TEXT)


func test_a_port_above_65535_is_refused() -> void:
	var result := JoinScreen.parse_entry("host:70000")

	assert_bool(result["ok"]).is_false()
	assert_str(result["error"]).is_equal(JoinScreen.BAD_PORT_TEXT)


func test_a_negative_port_is_refused() -> void:
	var result := JoinScreen.parse_entry("host:-5")

	assert_bool(result["ok"]).is_false()
	assert_str(result["error"]).is_equal(JoinScreen.BAD_PORT_TEXT)


func test_a_trailing_colon_is_refused_as_a_bad_port() -> void:
	var result := JoinScreen.parse_entry("host:")

	assert_bool(result["ok"]).is_false()
	assert_str(result["error"]).is_equal(JoinScreen.BAD_PORT_TEXT)


func test_the_port_bounds_are_accepted() -> void:
	for entry: String in ["host:1", "host:65535"]:
		assert_bool(JoinScreen.parse_entry(entry)["ok"]).override_failure_message(entry).is_true()


func test_more_than_one_colon_is_refused_because_ipv6_is_not_supported() -> void:
	for entry: String in ["::1", "fe80::1", "[::1]:7777"]:
		var result := JoinScreen.parse_entry(entry)

		assert_bool(result["ok"]).override_failure_message(entry).is_false()
		assert_str(result["error"]).override_failure_message(entry).is_equal(
			JoinScreen.BAD_HOST_TEXT
		)


# --- New in this revision: the success path and the remember round trip ---


func test_join_with_a_good_entry_emits_the_connect_argument_and_closes() -> void:
	var screen := _screen()
	screen.open()
	var emitted: Array = []
	screen.chosen.connect(func(args: PackedStringArray) -> void: emitted.append(args))

	screen.join(" host:7788 ")

	assert_int(emitted.size()).is_equal(1)
	assert_array(Array(emitted[0])).is_equal(["--connect=host:7788"])
	assert_bool(screen.is_open()).is_false()


func test_a_joined_host_is_remembered_in_the_screens_file() -> void:
	var screen := _screen()
	screen.open()

	screen.join(" host:7788 ")

	assert_str(JoinScreen.remembered_host(_path)).is_equal("host:7788")


func test_a_refused_entry_is_not_remembered() -> void:
	var screen := _screen()
	screen.open()

	screen.join("host:abc")

	assert_str(JoinScreen.remembered_host(_path)).is_equal("")


func test_a_remembered_host_round_trips() -> void:
	JoinScreen.remember_host("10.0.0.7:9000", _path)

	assert_str(JoinScreen.remembered_host(_path)).is_equal("10.0.0.7:9000")


func test_nothing_is_remembered_before_the_first_join() -> void:
	assert_str(JoinScreen.remembered_host(_path)).is_equal("")


func test_the_screen_opens_with_the_remembered_host_filled_in() -> void:
	JoinScreen.remember_host("10.0.0.7:9000", _path)
	var screen := _screen()

	screen.open()

	var entry := screen.find_child("Host", true, false) as LineEdit
	assert_object(entry).is_not_null()
	if entry != null:
		assert_str(entry.text).is_equal("10.0.0.7:9000")


func test_the_default_remember_path_is_the_players_user_file() -> void:
	assert_str(JoinScreen.REMEMBER_PATH).is_equal("user://join.cfg")
