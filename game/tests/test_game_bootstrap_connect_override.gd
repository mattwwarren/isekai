extends GdUnitTestSuite


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_a_project_connect_override_starts_a_remote_client() -> void:
	var parsed := GameBootstrap.parse_launch_mode(
		PackedStringArray([]), "", "10.0.0.4", GameBootstrap.DEFAULT_PORT
	)
	assert_int(parsed["mode"]).is_equal(GameBootstrap.LaunchMode.REMOTE_CLIENT)
	assert_str(parsed["host"]).is_equal("10.0.0.4")
	assert_int(parsed["port"]).is_equal(GameBootstrap.DEFAULT_PORT)


func test_an_explicit_connect_argument_overrides_a_project_connect_override() -> void:
	var parsed := GameBootstrap.parse_launch_mode(
		PackedStringArray(["--connect=10.0.0.8:9911"]), "", "10.0.0.4", GameBootstrap.DEFAULT_PORT
	)
	assert_int(parsed["mode"]).is_equal(GameBootstrap.LaunchMode.REMOTE_CLIENT)
	assert_str(parsed["host"]).is_equal("10.0.0.8")
	assert_int(parsed["port"]).is_equal(9911)
