extends SceneTree

const KEYS := {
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
	"observe": KEY_E,
}

const BUTTONS := {
	"strike": MOUSE_BUTTON_LEFT,
	"block": MOUSE_BUTTON_RIGHT,
}


func _initialize() -> void:
	for action in KEYS:
		var event := InputEventKey.new()
		event.physical_keycode = KEYS[action]
		ProjectSettings.set_setting("input/%s" % action, {"deadzone": 0.2, "events": [event]})
	for action in BUTTONS:
		var event := InputEventMouseButton.new()
		event.button_index = BUTTONS[action]
		ProjectSettings.set_setting("input/%s" % action, {"deadzone": 0.2, "events": [event]})
	var error := ProjectSettings.save()
	print("gen_input: %d" % error)
	quit(0 if error == OK else 1)
