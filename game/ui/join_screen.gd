class_name JoinScreen
extends ModalFrame

## The screen a player sees before an arena exists, on an interactive launch with
## no arguments and no default host (menu system spec, 2026-10-28). One entry for
## `host[:port]`, remembered for next time, producing the arguments the command
## line would, so `GameBootstrap` parses the same thing either way. It decides
## nothing about the connection: D-JOIN's waits, reconnects and status overlay
## are the bootstrap's and are untouched.

signal chosen(args: PackedStringArray)

const PANEL_SIZE := Vector2(560.0, 300.0)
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


func _panel_size() -> Vector2:
	return PANEL_SIZE


func _rebuild() -> void:
	var panel := _rebuild_frame()

	var title := Label.new()
	title.text = TITLE
	title.add_theme_font_size_override("font_size", 30)
	title.position = Vector2(28.0, 18.0)
	title.size = Vector2(PANEL_SIZE.x - 56.0, 42.0)
	panel.add_child(title)

	var play := Button.new()
	play.name = "PlayHere"
	play.text = PLAY_HERE_TEXT
	play.position = Vector2(28.0, 76.0)
	play.size = Vector2(PANEL_SIZE.x - 56.0, 44.0)
	play.pressed.connect(play_here)
	panel.add_child(play)

	_entry = LineEdit.new()
	_entry.name = "Host"
	_entry.placeholder_text = HOST_PLACEHOLDER
	_entry.text = remembered_host(remember_path)
	_entry.position = Vector2(28.0, 140.0)
	_entry.size = Vector2(PANEL_SIZE.x - 56.0, 40.0)
	_entry.text_submitted.connect(join)
	panel.add_child(_entry)

	var join_button := Button.new()
	join_button.name = "Join"
	join_button.text = JOIN_TEXT
	join_button.position = Vector2(28.0, 192.0)
	join_button.size = Vector2(PANEL_SIZE.x - 56.0, 44.0)
	join_button.pressed.connect(func() -> void: join(_entry.text))
	panel.add_child(join_button)

	_status_label = Label.new()
	_status_label.text = _status
	_status_label.position = Vector2(28.0, 246.0)
	_status_label.size = Vector2(PANEL_SIZE.x - 56.0, 28.0)
	panel.add_child(_status_label)

	play.grab_focus()


func _reset_state() -> void:
	_entry = null
	_status_label = null
	_status = ""


func _set_status(text: String) -> void:
	_status = text
	if _status_label != null:
		_status_label.text = text
