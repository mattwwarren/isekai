extends GdUnitTestSuite

# Launch-mode parsing is a pure function so the three modes can be asserted
# without binding a socket (D-AUTH: the listen server and the headless server
# are the same build behind a flag).


func test_no_arguments_is_a_listen_server_with_a_local_client() -> void:
	var parsed := GameBootstrap.parse_launch_mode(PackedStringArray([]))
	assert_int(parsed["mode"]).is_equal(GameBootstrap.LaunchMode.LISTEN_SERVER_WITH_LOCAL_CLIENT)
	assert_int(parsed["port"]).is_equal(GameBootstrap.DEFAULT_PORT)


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
