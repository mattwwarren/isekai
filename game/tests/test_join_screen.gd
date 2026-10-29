extends GdUnitTestSuite

## The join screen (menu system spec, 2026-10-28): one host entry, remembered,
## producing the arguments the command line would. It is shown only on an
## interactive launch (D-ASK). Every file here lives under gdUnit4's `user://tmp`;
## the real `user://join.cfg` is never touched.

## The two viewports the repo pins for the frame's fit (`test_modal_frame.gd`):
## the 1152-wide reference at scale 1.0 and a phone at scale 2.0.
const REFERENCE_VIEWPORT := Vector2(1152.0, 648.0)
const PHONE_VIEWPORT := Vector2(2640.0, 1080.0)
const KEYPAD_NODE_NAMES: Array[String] = [
	"Key1",
	"Key2",
	"Key3",
	"Key4",
	"Key5",
	"Key6",
	"Key7",
	"Key8",
	"Key9",
	"Key0",
	"KeyDot",
	"KeyColon",
	"KeyBackspace",
	"KeyClear",
]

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


## An opened screen told what the device reports, fitted to a pinned viewport:
## a headless viewport is 64x64 and a headless display has no touchscreen.
func _touch_screen(
	touchscreen: bool = true,
	args: PackedStringArray = PackedStringArray(),
	viewport: Vector2 = REFERENCE_VIEWPORT
) -> JoinScreen:
	var screen := _screen()
	screen.use_touch_environment(touchscreen, args)
	screen._fit_to(viewport)
	screen.open()
	return screen


func _keypad(screen: JoinScreen) -> Control:
	return screen.find_child("Keypad", true, false) as Control


func _entry_of(screen: JoinScreen) -> LineEdit:
	return screen.find_child("Host", true, false) as LineEdit


func _entry_text(screen: JoinScreen) -> String:
	var entry := _entry_of(screen)
	assert_object(entry).is_not_null()
	return "" if entry == null else entry.text


func _tap(screen: JoinScreen, key_name: String) -> void:
	var keypad := _keypad(screen)
	assert_object(keypad).is_not_null()
	if keypad == null:
		return
	var key := keypad.find_child(key_name, false, false) as Button
	assert_object(key).override_failure_message(key_name).is_not_null()
	if key != null:
		key.pressed.emit()


func _tap_all(screen: JoinScreen, key_names: Array[String]) -> void:
	for key_name in key_names:
		_tap(screen, key_name)


## A control's rectangle in the panel's own coordinates, summed up the parent
## chain (the panel is scaled, so global rectangles would not compare).
func _panel_rect(control: Control, panel: Control) -> Rect2:
	var origin := Vector2.ZERO
	var node: Control = control
	while node != null and node != panel:
		origin += node.position
		node = node.get_parent() as Control
	return Rect2(origin, control.size)


func _controls_under(node: Node) -> Array[Control]:
	var found: Array[Control] = []
	for child in node.get_children():
		var control := child as Control
		if control != null:
			found.append(control)
		found.append_array(_controls_under(child))
	return found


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


# --- #919: the on-screen keypad ---


func test_the_keypad_builds_an_ipv4_host_and_port() -> void:
	var screen := _touch_screen()
	var keys: Array[String] = [
		"Key1",
		"Key9",
		"Key2",
		"KeyDot",
		"Key1",
		"Key6",
		"Key8",
		"KeyDot",
		"Key1",
		"KeyDot",
		"Key5",
		"KeyColon",
		"Key7",
		"Key7",
		"Key7",
		"Key7",
	]
	_tap_all(screen, ["KeyClear"])

	_tap_all(screen, keys)

	var text := _entry_text(screen)
	assert_str(text).is_equal("192.168.1.5:7777")
	var result := JoinScreen.parse_entry(text)
	assert_bool(result["ok"]).is_true()
	assert_array(Array(result["args"])).is_equal(["--connect=192.168.1.5:7777"])


func test_the_keypad_has_exactly_the_fourteen_keys() -> void:
	var screen := _touch_screen()
	var keypad := _keypad(screen)
	assert_object(keypad).is_not_null()
	if keypad == null:
		return

	var names: Array[String] = []
	for child in keypad.get_children():
		names.append(String(child.name))

	assert_int(JoinScreen.KEYPAD_KEYS.size()).is_equal(14)
	assert_array(names).is_equal(KEYPAD_NODE_NAMES)
	for spec: Array in JoinScreen.KEYPAD_KEYS:
		var key := keypad.find_child(String(spec[0]), false, false) as Button
		assert_object(key).override_failure_message(String(spec[0])).is_not_null()
		if key != null:
			assert_str(key.text).is_equal(String(spec[1]))


func test_each_character_key_appends_its_character() -> void:
	var screen := _touch_screen()
	_tap_all(screen, ["KeyClear"])

	_tap_all(
		screen,
		[
			"Key0",
			"Key1",
			"Key2",
			"Key3",
			"Key4",
			"Key5",
			"Key6",
			"Key7",
			"Key8",
			"Key9",
			"KeyDot",
			"KeyColon",
		]
	)

	assert_str(_entry_text(screen)).is_equal("0123456789.:")


func test_backspace_removes_the_last_character_and_is_a_no_op_when_empty() -> void:
	var screen := _touch_screen()
	_tap_all(screen, ["KeyClear", "Key1", "Key9", "Key2"])

	_tap_all(screen, ["KeyBackspace"])
	assert_str(_entry_text(screen)).is_equal("19")

	_tap_all(screen, ["KeyClear", "KeyBackspace"])
	assert_str(_entry_text(screen)).is_equal("")

	_tap_all(screen, ["Key4", "KeyBackspace", "KeyBackspace"])
	assert_str(_entry_text(screen)).is_equal("")
	assert_str(JoinScreen.apply_key("12", JoinScreen.ACTION_BACKSPACE)).is_equal("1")
	assert_str(JoinScreen.apply_key("", JoinScreen.ACTION_BACKSPACE)).is_equal("")


func test_clear_empties_the_entry() -> void:
	var screen := _touch_screen()
	_tap_all(screen, ["KeyClear", "Key1", "KeyDot", "Key5", "KeyColon", "Key7"])

	_tap_all(screen, ["KeyClear"])
	assert_str(_entry_text(screen)).is_equal("")

	_tap_all(screen, ["KeyBackspace"])
	assert_str(_entry_text(screen)).is_equal("")
	assert_str(JoinScreen.apply_key("1.2", JoinScreen.ACTION_CLEAR)).is_equal("")


func test_apply_key_ignores_an_unknown_key() -> void:
	assert_str(JoinScreen.apply_key("12", "x")).is_equal("12")
	assert_str(JoinScreen.apply_key("12", "")).is_equal("12")
	assert_str(JoinScreen.apply_key("12", "ab")).is_equal("12")


func test_the_keypad_edits_the_remembered_host() -> void:
	JoinScreen.remember_host("10.0.0.7:9000", _path)
	var screen := _touch_screen()
	assert_str(_entry_text(screen)).is_equal("10.0.0.7:9000")

	_tap_all(screen, ["KeyBackspace", "KeyBackspace"])
	assert_str(_entry_text(screen)).is_equal("10.0.0.7:90")

	_tap_all(screen, ["Key5"])
	assert_str(_entry_text(screen)).is_equal("10.0.0.7:905")

	_tap_all(screen, ["KeyClear"])
	assert_str(_entry_text(screen)).is_equal("")


func test_a_keypad_edit_puts_the_caret_at_the_end_and_emits_text_changed() -> void:
	JoinScreen.remember_host("10.0.0.7", _path)
	var screen := _touch_screen()
	var entry := _entry_of(screen)
	assert_object(entry).is_not_null()
	if entry == null:
		return
	var changes: Array = []
	entry.text_changed.connect(func(new_text: String) -> void: changes.append(new_text))

	_tap_all(screen, ["KeyColon"])

	assert_str(entry.text).is_equal("10.0.0.7:")
	assert_int(entry.caret_column).is_equal(entry.text.length())
	assert_int(changes.size()).is_equal(1)
	assert_str(changes[0]).is_equal("10.0.0.7:")

	_tap_all(screen, ["Key9"])

	assert_str(entry.text).is_equal("10.0.0.7:9")
	assert_int(entry.caret_column).is_equal(entry.text.length())


func test_parse_entry_accepts_what_the_keypad_builds() -> void:
	for entry: String in ["192.168.1.5", "192.168.1.5:7777", "10.0.0.7:65535"]:
		var built := ""
		for character in entry:
			built = JoinScreen.apply_key(built, character)
		var result := JoinScreen.parse_entry(built)

		assert_str(built).is_equal(entry)
		assert_bool(result["ok"]).override_failure_message(entry).is_true()
		assert_array(Array(result["args"])).is_equal(["--connect=" + entry])


func test_parse_entry_still_refuses_what_it_refused_for_keypad_built_text() -> void:
	var cases := [
		["1::1", JoinScreen.BAD_HOST_TEXT],
		["192.168.1.5:", JoinScreen.BAD_PORT_TEXT],
		[":7777", JoinScreen.EMPTY_HOST_TEXT],
		["192.168.1.5:0", JoinScreen.BAD_PORT_TEXT],
		["1.2.3.4:70000", JoinScreen.BAD_PORT_TEXT],
	]
	for spec: Array in cases:
		var built := ""
		for character in String(spec[0]):
			built = JoinScreen.apply_key(built, character)
		var result := JoinScreen.parse_entry(built)

		assert_bool(result["ok"]).override_failure_message(built).is_false()
		assert_str(result["error"]).override_failure_message(built).is_equal(spec[1])

	var screen := _touch_screen()
	_tap_all(screen, ["Key1", "KeyClear"])
	(screen.find_child("Join", true, false) as Button).pressed.emit()
	assert_str(screen.status_text()).is_equal(JoinScreen.EMPTY_HOST_TEXT)


func test_a_keypad_built_entry_joins_end_to_end() -> void:
	var screen := _touch_screen()
	var emitted: Array = []
	screen.chosen.connect(func(args: PackedStringArray) -> void: emitted.append(args))
	_tap_all(
		screen,
		[
			"KeyClear",
			"Key1",
			"Key9",
			"Key2",
			"KeyDot",
			"Key1",
			"Key6",
			"Key8",
			"KeyDot",
			"Key1",
			"KeyDot",
			"Key5",
			"KeyColon",
			"Key7",
			"Key7",
			"Key7",
			"Key7",
		]
	)

	var join_button := screen.find_child("Join", true, false) as Button
	assert_object(join_button).is_not_null()
	if join_button != null:
		join_button.pressed.emit()

	assert_int(emitted.size()).is_equal(1)
	assert_array(Array(emitted[0])).is_equal(["--connect=192.168.1.5:7777"])
	assert_bool(screen.is_open()).is_false()
	assert_str(JoinScreen.remembered_host(_path)).is_equal("192.168.1.5:7777")


func test_a_keypad_built_bad_entry_stays_open_and_says_why() -> void:
	var screen := _touch_screen()
	var emitted: Array = []
	screen.chosen.connect(func(args: PackedStringArray) -> void: emitted.append(args))
	_tap_all(screen, ["KeyClear", "Key1", "KeyColon", "KeyColon"])

	var join_button := screen.find_child("Join", true, false) as Button
	assert_object(join_button).is_not_null()
	if join_button != null:
		join_button.pressed.emit()

	assert_int(emitted.size()).is_equal(0)
	assert_bool(screen.is_open()).is_true()
	assert_str(screen.status_text()).is_equal(JoinScreen.BAD_HOST_TEXT)


func test_the_keypad_is_hidden_without_a_touchscreen_or_touch_flag() -> void:
	for args: PackedStringArray in [PackedStringArray(), PackedStringArray(["--server"])]:
		var screen := _touch_screen(false, args)

		assert_bool(screen.keypad_shown()).override_failure_message(str(args)).is_false()
		assert_object(_keypad(screen)).override_failure_message(str(args)).is_null()


func test_the_keypad_is_shown_on_a_touchscreen_or_with_touch() -> void:
	# A desktop launch with `--touch` never reaches this screen in production
	# (an argument disarms it), so the second case is the only coverage of
	# `TouchControls.should_show`'s flag branch here.
	var cases := [[true, PackedStringArray()], [false, PackedStringArray(["--touch"])]]
	for spec: Array in cases:
		var screen := _touch_screen(bool(spec[0]), spec[1])

		assert_bool(screen.keypad_shown()).override_failure_message(str(spec)).is_true()
		var keypad := _keypad(screen)
		assert_object(keypad).override_failure_message(str(spec)).is_not_null()
		if keypad != null:
			assert_bool(keypad.visible).is_true()


func test_an_unseamed_join_screen_in_a_headless_suite_hides_the_keypad() -> void:
	var screen := _screen()
	screen.open()

	assert_bool(screen.keypad_shown()).is_false()
	assert_object(_keypad(screen)).is_null()


func test_the_desktop_panel_is_unchanged_without_the_keypad() -> void:
	var screen := _touch_screen(false)
	var panel := screen.find_child("Panel", true, false) as Control
	var join_button := screen.find_child("Join", true, false) as Control
	assert_object(panel).is_not_null()
	assert_object(join_button).is_not_null()
	if panel == null or join_button == null:
		return

	assert_vector(JoinScreen.PANEL_SIZE).is_equal(Vector2(560.0, 300.0))
	assert_vector(panel.size).is_equal(JoinScreen.PANEL_SIZE)
	assert_float(join_button.position.y).is_equal(192.0)


func test_the_keypad_panel_fits_the_reference_and_phone_viewports() -> void:
	var cases := [[REFERENCE_VIEWPORT, 1.0], [PHONE_VIEWPORT, 2.0]]
	for spec: Array in cases:
		var viewport: Vector2 = spec[0]
		var screen := _touch_screen(true, PackedStringArray(), viewport)
		var panel := screen.find_child("Panel", true, false) as Control
		var keypad := _keypad(screen)
		assert_object(panel).is_not_null()
		assert_object(keypad).is_not_null()
		if panel == null or keypad == null:
			return

		assert_vector(panel.scale).is_equal(Vector2.ONE * float(spec[1]))
		assert_vector(panel.size).is_equal(JoinScreen.KEYPAD_PANEL_SIZE)
		var on_screen := Rect2(panel.position, panel.size * panel.scale)
		assert_bool(Rect2(Vector2.ZERO, viewport).encloses(on_screen)).is_true()

		var inside := Rect2(Vector2.ZERO, panel.size)
		for control in _controls_under(panel):
			var rect := _panel_rect(control, panel)
			(
				assert_bool(inside.encloses(rect))
				. override_failure_message("%s %s outside %s" % [control.name, rect, inside])
				. is_true()
			)

		var keys: Array[Control] = []
		for child in keypad.get_children():
			keys.append(child as Control)
		var others: Array[Control] = []
		for name_of in ["Host", "Join"]:
			others.append(screen.find_child(name_of, true, false) as Control)
		var status: Control = null
		for child in panel.get_children():
			if child is Label:
				status = child as Control
		others.append(status)
		for index in keys.size():
			var key_rect := _panel_rect(keys[index], panel)
			for other_index in range(index + 1, keys.size()):
				assert_bool(key_rect.intersects(_panel_rect(keys[other_index], panel))).is_false()
			for other in others:
				assert_object(other).is_not_null()
				if other != null:
					assert_bool(key_rect.intersects(_panel_rect(other, panel))).is_false()


func test_keys_are_at_least_as_tall_as_the_join_button() -> void:
	var screen := _touch_screen()
	var keypad := _keypad(screen)
	var join_button := screen.find_child("Join", true, false) as Control
	assert_object(keypad).is_not_null()
	assert_object(join_button).is_not_null()
	if keypad == null or join_button == null:
		return

	assert_float(join_button.size.y).is_equal(44.0)
	for child in keypad.get_children():
		var key := child as Button
		assert_float(key.size.y).override_failure_message(key.name).is_greater_equal(
			join_button.size.y
		)
		assert_int(key.focus_mode).override_failure_message(key.name).is_equal(Control.FOCUS_NONE)


func test_reopening_does_not_duplicate_the_keypad() -> void:
	var screen := _touch_screen()

	screen.open()
	screen.open()
	# The rebuilt frames are queued for freeing; let them go so none is an orphan.
	await get_tree().process_frame

	assert_int(screen.find_children("Keypad", "", true, false).size()).is_equal(1)
	assert_int(_keypad(screen).get_child_count()).is_equal(14)
