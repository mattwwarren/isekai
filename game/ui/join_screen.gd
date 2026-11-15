class_name JoinScreen
extends ModalFrame

## The screen a player sees before an arena exists, on an interactive launch with
## no arguments and no default host (menu system spec, 2026-10-28). One entry for
## `host[:port]`, remembered for next time, producing the arguments the command
## line would, so `GameBootstrap` parses the same thing either way. It decides
## nothing about the connection: D-JOIN's waits, reconnects and status overlay
## are the bootstrap's and are untouched.
##
## On a touchscreen (or with `--touch`, as `TouchControls` decides) an on-screen
## keypad edits the same entry, because a tap on a `LineEdit` never focuses it
## with mouse emulation off and so never raises the OS keyboard (#919). The
## entry stays editable for hostnames.

signal chosen(args: PackedStringArray)

const PANEL_SIZE := UITokens.PANEL_SM
## The keypad is two rows of seven keys between the entry and Join.
const KEYPAD_COLUMNS := 7
const KEYPAD_KEY_HEIGHT_PX := UITokens.BUTTON_HEIGHT_TOUCH
const KEYPAD_GAP_PX := 6.0
const KEYPAD_BLOCK_PX := 104.0
const KEYPAD_PANEL_SIZE := Vector2(PANEL_SIZE.x, PANEL_SIZE.y + KEYPAD_BLOCK_PX)
## Named ACTION_* so they do not shadow Godot's global `Key` enum.
const ACTION_BACKSPACE := "backspace"
const ACTION_CLEAR := "clear"
## Grid order: node name, label, key value. A character key's value is itself.
const KEYPAD_KEYS: Array = [
	["Key1", "1", "1"],
	["Key2", "2", "2"],
	["Key3", "3", "3"],
	["Key4", "4", "4"],
	["Key5", "5", "5"],
	["Key6", "6", "6"],
	["Key7", "7", "7"],
	["Key8", "8", "8"],
	["Key9", "9", "9"],
	["Key0", "0", "0"],
	["KeyDot", ".", "."],
	["KeyColon", ":", ":"],
	["KeyBackspace", "Back", ACTION_BACKSPACE],
	["KeyClear", "Clear", ACTION_CLEAR],
]
const TITLE := "Where to?"
const PLAY_HERE_TEXT := "Play here"
const JOIN_TEXT := "Join"
const HOST_PLACEHOLDER := "host or host:port"
const EMPTY_HOST_TEXT := "Enter a host to join."
const BAD_PORT_TEXT := "The port must be a number from 1 to 65535."
const BAD_HOST_TEXT := "Use host or host:port, with no spaces."
const MIN_PORT := 1
const MAX_PORT := 65535
const REMEMBER_PATH := "user://join.cfg"
const REMEMBER_SECTION := "join"
const REMEMBER_KEY := "last_host"

## Where this screen remembers the host. A test points it at a temp file.
var remember_path := REMEMBER_PATH

var _touch_injected := false
var _touchscreen_available := false
var _launch_args := PackedStringArray()
var _entry: LineEdit = null
var _status_label: Label = null
var _status := ""


## Pure: the arguments for what the player typed, or the reason they cannot be
## used. An empty `args` on a success never happens; "play here" is its own path.
## At most one colon: an IPv6 literal is not supported here (nor promised on the
## command line), and `GameBootstrap._parse_endpoint` splits on the last colon, so
## a multi-colon entry would otherwise yield a garbage host.
static func parse_entry(text: String) -> Dictionary:
	var entry := text.strip_edges()
	if entry.is_empty():
		return _refused(EMPTY_HOST_TEXT)
	if " " in entry or "\t" in entry or entry.count(":") > 1:
		return _refused(BAD_HOST_TEXT)
	var colon := entry.rfind(":")
	if colon != -1:
		if colon == 0:
			return _refused(EMPTY_HOST_TEXT)
		var port_text := entry.substr(colon + 1)
		if not port_text.is_valid_int():
			return _refused(BAD_PORT_TEXT)
		var port := port_text.to_int()
		if port < MIN_PORT or port > MAX_PORT:
			return _refused(BAD_PORT_TEXT)
	return {
		"ok": true,
		"args": PackedStringArray([GameBootstrap.CONNECT_ARGUMENT_PREFIX + entry]),
		"error": "",
	}


## Pure: the entry text after one keypad key. A character is appended, backspace
## drops the last character (nothing on an empty entry), clear empties it, and
## an unknown key leaves the text alone. Validity is `parse_entry`'s, not this.
static func apply_key(text: String, key: String) -> String:
	if key == ACTION_BACKSPACE:
		return text.substr(0, maxi(text.length() - 1, 0))
	if key == ACTION_CLEAR:
		return ""
	if key.length() == 1:
		for spec in KEYPAD_KEYS:
			if String(spec[2]) == key:
				return text + key
	return text


static func remembered_host(path: String = REMEMBER_PATH) -> String:
	var config := ConfigFile.new()
	if config.load(path) != OK:
		return ""
	return String(config.get_value(REMEMBER_SECTION, REMEMBER_KEY, ""))


## A failed write warns and moves on: the join itself is not worth blocking on a
## player's unwritable data directory (same handling as `LocalRecord`).
static func remember_host(host: String, path: String = REMEMBER_PATH) -> void:
	var config := ConfigFile.new()
	config.set_value(REMEMBER_SECTION, REMEMBER_KEY, host)
	var error := config.save(path)
	if error != OK:
		push_warning("join_screen: could not remember the host (%d)" % error)


static func _refused(reason: String) -> Dictionary:
	return {"ok": false, "args": PackedStringArray(), "error": reason}


func open() -> void:
	_status = ""
	visible = true
	_rebuild()


func status_text() -> String:
	return _status


## The old default: host a listen server and play in it.
func play_here() -> void:
	close()
	chosen.emit(PackedStringArray())


func join(text: String) -> void:
	var result := parse_entry(text)
	if not bool(result["ok"]):
		_set_status(String(result["error"]))
		return
	remember_host(text.strip_edges(), remember_path)
	close()
	chosen.emit(result["args"])


## A test replaces what the device reports, as `GameBootstrap.use_launch_args`
## does: a headless display has no touchscreen and a suite has no user args.
func use_touch_environment(touchscreen_available: bool, args: PackedStringArray) -> void:
	_touch_injected = true
	_touchscreen_available = touchscreen_available
	_launch_args = args


## Whether the keypad is built, decided by the rule the touch controls use.
func keypad_shown() -> bool:
	if _touch_injected:
		return TouchControls.should_show(_touchscreen_available, _launch_args)
	return TouchControls.should_show(
		DisplayServer.is_touchscreen_available(), OS.get_cmdline_user_args()
	)


## One keypad tap. Edits always land at the end: a caret cannot be placed by
## touch with mouse emulation off, and assigning `text` resets it to the start.
func press_key(key: String) -> void:
	if _entry == null:
		return
	_entry.deselect()
	_entry.text = apply_key(_entry.text, key)
	_entry.caret_column = _entry.text.length()
	_entry.text_changed.emit(_entry.text)


func _panel_size() -> Vector2:
	return KEYPAD_PANEL_SIZE if keypad_shown() else PANEL_SIZE


func _rebuild() -> void:
	var keypad := keypad_shown()
	var block := KEYPAD_BLOCK_PX if keypad else 0.0
	var panel := _rebuild_frame()

	var title := _title_label(TITLE)
	title.position = Vector2(28.0, 18.0)
	title.size = Vector2(PANEL_SIZE.x - 56.0, 42.0)
	panel.add_child(title)

	var play := Button.new()
	play.name = "PlayHere"
	play.text = PLAY_HERE_TEXT
	play.position = Vector2(28.0, 76.0)
	play.size = Vector2(PANEL_SIZE.x - 56.0, UITokens.BUTTON_HEIGHT_TOUCH)
	play.pressed.connect(play_here)
	panel.add_child(play)

	_entry = LineEdit.new()
	_entry.name = "Host"
	_entry.placeholder_text = HOST_PLACEHOLDER
	_entry.text = remembered_host(remember_path)
	_entry.position = Vector2(28.0, 140.0)
	_entry.size = Vector2(PANEL_SIZE.x - 56.0, UITokens.BUTTON_HEIGHT)
	_entry.text_submitted.connect(join)
	panel.add_child(_entry)

	if keypad:
		_build_keypad(panel)

	var join_button := Button.new()
	join_button.name = "Join"
	join_button.text = JOIN_TEXT
	join_button.position = Vector2(28.0, 192.0 + block)
	join_button.size = Vector2(PANEL_SIZE.x - 56.0, UITokens.BUTTON_HEIGHT_TOUCH)
	join_button.pressed.connect(func() -> void: join(_entry.text))
	panel.add_child(join_button)

	_status_label = Label.new()
	_status_label.text = _status
	_status_label.position = Vector2(28.0, 246.0 + block)
	_status_label.size = Vector2(PANEL_SIZE.x - 56.0, 28.0)
	panel.add_child(_status_label)

	play.grab_focus()


## Fourteen absolutely placed buttons in a seven-column grid under the entry.
## Keys take no focus: a tap must not move it off Play, and a desktop Enter
## afterwards must not press the last key again.
func _build_keypad(panel: Control) -> void:
	var width := PANEL_SIZE.x - 56.0
	var key_width := (width - KEYPAD_GAP_PX * (KEYPAD_COLUMNS - 1)) / KEYPAD_COLUMNS
	var keypad := Control.new()
	keypad.name = "Keypad"
	keypad.position = Vector2(28.0, 190.0)
	keypad.size = Vector2(width, 2.0 * KEYPAD_KEY_HEIGHT_PX + KEYPAD_GAP_PX)
	panel.add_child(keypad)
	for index in KEYPAD_KEYS.size():
		var spec: Array = KEYPAD_KEYS[index]
		var key := Button.new()
		key.name = String(spec[0])
		key.text = String(spec[1])
		key.focus_mode = Control.FOCUS_NONE
		key.position = Vector2(
			(index % KEYPAD_COLUMNS) * (key_width + KEYPAD_GAP_PX),
			(index / KEYPAD_COLUMNS) * (KEYPAD_KEY_HEIGHT_PX + KEYPAD_GAP_PX)
		)
		key.size = Vector2(key_width, KEYPAD_KEY_HEIGHT_PX)
		key.pressed.connect(press_key.bind(String(spec[2])))
		keypad.add_child(key)


func _reset_state() -> void:
	_entry = null
	_status_label = null
	_status = ""


func _set_status(text: String) -> void:
	_status = text
	if _status_label != null:
		_status_label.text = text
