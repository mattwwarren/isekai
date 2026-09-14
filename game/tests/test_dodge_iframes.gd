extends GdUnitTestSuite

# The i-frame window is a parameter (VerbSpec.dodge.window_ms), and it is read
# at the moment the attack *resolves* — not when the dodge started — so a
# telegraphed attack landing late still meets an expired dodge.

var _player: PlayerActor
var _enemy: EnemySquare


func before_test() -> void:
	EventSink.clear()
	_player = auto_free(TestSupport.make_player())
	add_child(_player)
	_enemy = auto_free(TestSupport.make_enemy())
	add_child(_enemy)
	_enemy.global_position = _player.global_position + Vector2(40.0, 0.0)


func after_test() -> void:
	EventSink.clear()
	TestSupport.assert_input_flag_clear(self)


func test_dodge_opens_a_window_of_the_configured_length() -> void:
	var spec := _player.verb_controller.verb_params.get_spec("dodge")
	var event: Dictionary = _player.verb_controller.resolve("dodge", {})
	assert_str(event["outcome"]).is_equal("success")
	var remaining := _player.iframe_remaining_ms()
	(
		assert_int(remaining)
		. override_failure_message("dodge should open a %dms window" % spec.window_ms)
		. is_between(spec.window_ms - 50, spec.window_ms)
	)


func test_the_window_length_follows_the_parameter() -> void:
	_player.verb_controller.verb_params.dodge.window_ms = 900
	_player.verb_controller.resolve("dodge", {})
	assert_int(_player.iframe_remaining_ms()).is_between(850, 900)


func test_an_attack_inside_the_window_is_negated() -> void:
	_player.verb_controller.resolve("dodge", {})
	var before := _player.hp
	var event: Dictionary = _enemy.verb_controller.resolve(
		"strike", {"shape": "sweep", "target": _player}
	)
	(
		assert_str(event["outcome"])
		. override_failure_message("a strike into i-frames must not connect")
		. is_equal("fail")
	)
	assert_float(_player.hp).is_equal_approx(before, 0.001)


func test_i_frames_ignore_the_height_layer_and_the_block_state() -> void:
	_player.height_layer = HeightLayer.GROUND
	_player.verb_controller.resolve("dodge", {})
	var before := _player.hp
	var event: Dictionary = _enemy.verb_controller.resolve(
		"strike", {"shape": "swing", "target": _player}
	)
	assert_str(event["outcome"]).is_equal("fail")
	assert_float(_player.hp).is_equal_approx(before, 0.001)


func test_an_attack_after_the_window_connects() -> void:
	_player.verb_controller.resolve("dodge", {})
	# The window is read when the attack resolves, so expiring it after the
	# dodge has already started is exactly the case worth asserting.
	_player.iframe_until_ms = Time.get_ticks_msec() - 1
	var before := _player.hp
	var event: Dictionary = _enemy.verb_controller.resolve(
		"strike", {"shape": "sweep", "target": _player}
	)
	(
		assert_str(event["outcome"])
		. override_failure_message("an expired dodge must not still be protecting")
		. is_equal("success")
	)
	assert_bool(_player.hp < before).is_true()
