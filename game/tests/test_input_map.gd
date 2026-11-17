extends GdUnitTestSuite

# Parry is deliberately absent: it is not an input, it is block's press edge
# landing inside a tight window against an incoming attack (D-VERBS).

const EXPECTED_KEYS := {
	"move_up": KEY_W,
	"move_down": KEY_S,
	"move_left": KEY_A,
	"move_right": KEY_D,
	"sprint": KEY_SHIFT,
	"jump": KEY_SPACE,
	"dodge": KEY_CTRL,
	"crouch": KEY_C,
	"sneak": KEY_ALT,
	"social_menu": KEY_Q,
	"talk": KEY_T,
	"observe": KEY_E,
	# RFC 0018 H2 (#1085): cycles the open status strip entry.
	"status_menu": KEY_V,
	# #1170: held to skip a cutscene card.
	"skip_cutscene": KEY_ESCAPE,
}

const EXPECTED_MOUSE_BUTTONS := {
	"strike": MOUSE_BUTTON_LEFT,
	"block": MOUSE_BUTTON_RIGHT,
	"social_menu": MOUSE_BUTTON_MIDDLE,
}


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_every_action_exists() -> void:
	for action in EXPECTED_KEYS.keys() + EXPECTED_MOUSE_BUTTONS.keys():
		(
			assert_bool(InputMap.has_action(action))
			. override_failure_message("project.godot has no input action %s" % action)
			. is_true()
		)


func test_there_is_no_parry_action() -> void:
	(
		assert_bool(InputMap.has_action("parry"))
		. override_failure_message("parry is a timing classification of block, not an input")
		. is_false()
	)


func test_keyboard_actions_are_bound_to_the_expected_key() -> void:
	for action in EXPECTED_KEYS:
		var expected: int = EXPECTED_KEYS[action]
		(
			assert_array(_physical_keycodes(action))
			. override_failure_message("%s should be bound to physical key %d" % [action, expected])
			. contains([expected])
		)


func test_mouse_actions_are_bound_to_the_expected_button() -> void:
	for action in EXPECTED_MOUSE_BUTTONS:
		var expected: int = EXPECTED_MOUSE_BUTTONS[action]
		(
			assert_array(_mouse_buttons(action))
			. override_failure_message("%s should be bound to mouse button %d" % [action, expected])
			. contains([expected])
		)


func _physical_keycodes(action: String) -> Array:
	var codes: Array = []
	if not InputMap.has_action(action):
		return codes
	for event in InputMap.action_get_events(action):
		if event is InputEventKey:
			codes.append(int((event as InputEventKey).physical_keycode))
	return codes


func _mouse_buttons(action: String) -> Array:
	var buttons: Array = []
	if not InputMap.has_action(action):
		return buttons
	for event in InputMap.action_get_events(action):
		if event is InputEventMouseButton:
			buttons.append(int((event as InputEventMouseButton).button_index))
	return buttons
