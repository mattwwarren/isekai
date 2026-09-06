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


## `--oracle-token=` begins with `--oracle`, so a prefix test written in the
## wrong order would swallow it into the base URL.
func test_oracle_token_is_not_swallowed_by_the_oracle_url_prefix() -> void:
	var parsed := GameBootstrap.parse_launch_mode(PackedStringArray(["--oracle-token=secret"]))
	assert_str(parsed["oracle"]).is_equal("")
	assert_str(parsed["oracle_token"]).is_equal("secret")
