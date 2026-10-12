class_name GameOverScreen
extends Control

## A terminal run screen. It is local presentation of the authority-owned
## `PlayerActor.is_game_over` flag, so a death that cannot be paid never leaves
## the player staring at an empty decay decision or a frozen corpse.

const PANEL_SIZE := Vector2(720.0, 390.0)
const BACKDROP := Color(0.015, 0.01, 0.02, 0.9)
const PANEL_COLOR := Color(0.14, 0.1, 0.13, 0.99)
const ACCENT := Color(0.95, 0.43, 0.4, 1.0)
const MUTED := Color(0.72, 0.7, 0.76, 1.0)
## The longest `restart()` waits for the oracle to acknowledge a terminal frame
## before it reloads (D-AUTH: a screen blocking on a downstream round trip states
## its maximum wait and its fallback; D-WALL). The fallback on timeout is to
## restart anyway, which is exactly what `restart()` did before the wait existed.
## Tuning, not contract.
## wall-clock: round-trip (D-AUTH)
const RESTART_FLUSH_MAX_S := 2.0

var arena: Arena = null
var player: PlayerActor = null
## Public only so a test can shorten it.
var restart_flush_max_s := RESTART_FLUSH_MAX_S
## The scene-reload seam. Empty means `SceneTree.reload_current_scene`.
var reload_scene := Callable()
var _reason := ""
var _floor := 0
## The floor's name at `open()`, empty for an unnamed floor (RFC 0010 B2).
var _floor_name := ""
var _restarting := false


func _ready() -> void:
	visible = false
	mouse_filter = Control.MOUSE_FILTER_STOP
	_fit_viewport()
	var viewport := get_viewport()
	if viewport != null:
		viewport.size_changed.connect(_fit_viewport)


## `floor_name` is the floor's name, taken now so a floor rebuilt under the open
## screen does not rename the one the run ended on.
func open(owner: PlayerActor, reason: String, floor_index: int, floor_name := "") -> void:
	player = owner
	_reason = reason.strip_edges()
	_floor = floor_index
	_floor_name = floor_name
	visible = true
	_rebuild()


func close() -> void:
	visible = false


func is_open() -> bool:
	return visible


## Restarts the current launch mode after the player explicitly chooses to try
## again. Closing a listen-server peer first prevents the new scene from racing
## the old socket while it binds the same port. It first waits, for at most
## `RESTART_FLUSH_MAX_S`, until the oracle has acknowledged a buffered `run_ended`,
## `death` or `returned` frame: the reload drops the link's buffer, so a frame
## still unacked then is lost. On timeout it restarts anyway.
func restart() -> bool:
	if not visible or _restarting:
		return false
	_restarting = true
	await _await_terminal_ack()
	if not is_inside_tree() or not visible:
		_restarting = false
		return false
	if multiplayer.has_multiplayer_peer():
		var peer := multiplayer.multiplayer_peer
		multiplayer.multiplayer_peer = null
		if peer != null:
			peer.close()
	var reloaded := false
	if reload_scene.is_valid():
		reloaded = reload_scene.call() == OK
	else:
		var tree := get_tree()
		reloaded = tree != null and tree.reload_current_scene() == OK
	if not reloaded:
		# A failed reload must not lock the button out.
		_restarting = false
	return reloaded


func _unhandled_input(input: InputEvent) -> void:
	if not visible or not input is InputEventKey or not (input as InputEventKey).pressed:
		return
	if (input as InputEventKey).physical_keycode != KEY_R:
		return
	restart()
	get_viewport().set_input_as_handled()


func _await_terminal_ack() -> void:
	var tree := get_tree()
	if tree == null:
		return
	# wall-clock: round-trip (D-AUTH)
	var deadline_ms := Time.get_ticks_msec() + int(restart_flush_max_s * 1000.0)
	# wall-clock: round-trip (D-AUTH)
	while OracleLink.terminal_frames_unacked() and Time.get_ticks_msec() < deadline_ms:
		await tree.process_frame


func _fit_viewport() -> void:
	position = Vector2.ZERO
	size = get_viewport_rect().size
	var backdrop := get_node_or_null("Backdrop") as ColorRect
	if backdrop != null:
		backdrop.size = size
	var panel := get_node_or_null("Panel") as ColorRect
	if panel != null:
		panel.position = (size - PANEL_SIZE) * 0.5


func _rebuild() -> void:
	for child in get_children():
		remove_child(child)
		child.queue_free()

	var backdrop := ColorRect.new()
	backdrop.name = "Backdrop"
	backdrop.color = BACKDROP
	backdrop.size = size
	backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(backdrop)

	var panel := ColorRect.new()
	panel.name = "Panel"
	panel.color = PANEL_COLOR
	panel.size = PANEL_SIZE
	panel.position = (size - PANEL_SIZE) * 0.5
	panel.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(panel)

	var title := _label("Game over", 34, ACCENT)
	title.position = Vector2(32.0, 26.0)
	title.size = Vector2(PANEL_SIZE.x - 64.0, 50.0)
	panel.add_child(title)

	var subtitle := _label("This run has ended.", 18, Color.WHITE)
	subtitle.position = Vector2(32.0, 86.0)
	subtitle.size = Vector2(PANEL_SIZE.x - 64.0, 30.0)
	panel.add_child(subtitle)

	var reason := _label(
		_reason if not _reason.is_empty() else "There is nothing left to sacrifice.",
		20,
		Color.WHITE
	)
	reason.position = Vector2(32.0, 128.0)
	reason.size = Vector2(PANEL_SIZE.x - 64.0, 56.0)
	reason.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	panel.add_child(reason)

	var status := _label(_status_text(), 14, MUTED)
	status.position = Vector2(32.0, 204.0)
	status.size = Vector2(PANEL_SIZE.x - 64.0, 28.0)
	panel.add_child(status)

	var restart_button := Button.new()
	restart_button.name = "RestartButton"
	restart_button.text = "Start a new run"
	restart_button.position = Vector2(32.0, 252.0)
	restart_button.size = Vector2(PANEL_SIZE.x - 64.0, 52.0)
	restart_button.add_theme_font_size_override("font_size", 18)
	restart_button.pressed.connect(restart)
	panel.add_child(restart_button)

	var hint := _label("Press R or click to return to the entry room.", 13, MUTED)
	hint.position = Vector2(32.0, PANEL_SIZE.y - 42.0)
	hint.size = Vector2(PANEL_SIZE.x - 64.0, 24.0)
	panel.add_child(hint)


func _status_text() -> String:
	var floor := FloorState.with_name("Floor %d" % _floor, _floor_name)
	if arena == null:
		return floor
	return (
		"%s   •   Level %d   •   %d rebirth(s)"
		% [floor, arena.run_state.level, arena.run_state.rebirths]
	)


func _label(text: String, font_size: int, color: Color) -> Label:
	var label := Label.new()
	label.text = text
	label.add_theme_font_size_override("font_size", font_size)
	label.add_theme_color_override("font_color", color)
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	return label
