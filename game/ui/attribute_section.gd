class_name AttributeSection
extends Control

## The attributes column of the build screen (RFC 0017 B2, #1067): a heading with the
## points to place, then one fixed row per attribute with its numbers and a Place
## button. A child of the existing `BuildScreen`, not a screen of its own.
##
## The rows sit at fixed positions, outside the screen's scroll area, on purpose:
## `TouchControls` consumes every drag while a modal is up and presses a `Button`
## only on a touch press, so a control inside a scroll is unreachable by finger. A
## fixed rect is found by its global rect with no frame wait.
##
## It reads, and never writes, the run: the numbers are the body's `attributes` and
## `RunState.placed_layers`, the points `RunState.attribute_points`. What it may do
## is ask. On the authority, Place calls `RunPlacement.apply`; on a client it sends
## the request to the host, waits for the host's reply and bounds that wait itself.
## Whether Place is enabled, and the one status line under the screen, come from
## `RunPlacement.refusal_for`, one line at a time, first match wins:
## 1. unavailable, in a fight, no link, not reported: that reason, Place disabled;
## 2. a placement waiting or settling (a client's own wait too): the waiting line;
## 3. the last point not yet acked: that reason's line;
## 4. no points: no status line;
## 5. otherwise the last resolved status, and a row at its limit reads `At limit`.

const WIDTH := 300.0
const HEADING_HEIGHT := 18.0
const ROW_TOP := 20.0
const ROW_STEP := 46.0
const NAME_SIZE := Vector2(186.0, 22.0)
const CAPTION_AT := Vector2(0.0, 24.0)
const CAPTION_SIZE := Vector2(186.0, 18.0)
const BUTTON_X := 190.0
## The section's own height: the heading and six rows.
const HEIGHT := ROW_TOP + ROW_STEP * 5.0 + UITokens.BUTTON_HEIGHT_TOUCH

var _arena: Arena = null
var _player: PlayerActor = null
var _status: Label = null
var _heading: Label = null
var _rows: Dictionary = {}
## The last status a stage left behind, shown once nothing in rules 1 to 4 outranks it.
var _last_status := ""
## A client has no hold knowledge, so it keeps its own wait: set at a press, ended by
## the host's reply or by `RunPlacement.CLIENT_WAIT_MS`, read from this seam.
var _pending := false
var _pending_since_ms := 0
var _now_ms: Callable = _wall_clock_ms  # wall-clock: round-trip (D-AUTH)
## The request to the host, as a seam so a suite records it. Unset, it is the RPC.
var _request: Callable


func _init() -> void:
	name = "Attributes"
	mouse_filter = Control.MOUSE_FILTER_PASS
	size = Vector2(WIDTH, HEIGHT)
	_heading = _label("Heading", Vector2.ZERO, Vector2(WIDTH, HEADING_HEIGHT), UITokens.FONT_BODY)
	add_child(_heading)
	for index: int in AttributeReadout.ORDER.size():
		_add_row(index, String(AttributeReadout.ORDER[index]))


func setup(arena: Arena, player: PlayerActor, status_label: Label) -> void:
	_arena = arena
	_player = player
	_status = status_label


## Repaints from the run. Writes only what changed, so a per-frame call costs little.
## A no-op before `setup`, and with no arena, body or `RunPlacement` to ask.
func sync() -> void:
	if not _ready_to_read():
		return
	var run := _arena.run_state
	var actor_id := _player.actor_id
	var unspent := AttributePoints.unspent_for(run.attribute_points, actor_id)
	var layer := PlacedLayer.entry_for(run.placed_layers, actor_id)
	var reason := _arena.run_placement.refusal_for(_player)
	var blocked := _blocked(reason)
	_set_text(_heading, AttributeReadout.heading(unspent))
	for key: String in _rows:
		var row := AttributeReadout.row(key, _player.attributes, layer)
		_paint_row(key, row, blocked, PlacedLayer.at_limit(run.placed_layers, actor_id, key))
	if _status != null:
		_set_text(_status, _status_for(reason))


## One stage the host reached for this body's last request. An unknown stage is
## ignored. Ends a client's own wait.
func resolve(stage: String, reason: String) -> void:
	match stage:
		RunPlacement.STAGE_REFUSED:
			_last_status = RunPlacement.refusal_text(reason)
		RunPlacement.STAGE_LANDED:
			_last_status = ""
		RunPlacement.STAGE_NOT_LANDED:
			_last_status = AttributeReadout.NOT_PLACED_TEXT
		RunPlacement.STAGE_TIMED_OUT:
			_last_status = AttributeReadout.NO_REPLY_TEXT
		_:
			return
	_pending = false
	sync()


func button_for(attribute: String) -> Button:
	var row: Control = _rows.get(attribute)
	return null if row == null else row.get_node("Place") as Button


## A row's name line, a newline, then its caption.
func row_text(attribute: String) -> String:
	var row: Control = _rows.get(attribute)
	if row == null:
		return ""
	return (
		"%s\n%s" % [(row.get_node("Name") as Label).text, (row.get_node("Caption") as Label).text]
	)


func heading_text() -> String:
	return _heading.text


## The status line `sync` last wrote, or "" with no status label.
func status_text() -> String:
	return "" if _status == null else _status.text


## A client's own wait ends at its own bound: the host's first terminal reply, plus one
## RPC leg. Each side measures only its own elapsed time.
func _physics_process(_delta: float) -> void:
	if not _pending:
		return
	var now := int(_now_ms.call())  # wall-clock: round-trip (D-AUTH)
	if now - _pending_since_ms >= RunPlacement.CLIENT_WAIT_MS:
		resolve(RunPlacement.STAGE_TIMED_OUT, "")


func _on_place(attribute: String) -> void:
	if not _ready_to_read():
		return
	if _arena.is_multiplayer_authority():
		var reason := _arena.run_placement.apply(_player, attribute)
		if reason.is_empty():
			_last_status = ""
			sync()
		else:
			resolve(RunPlacement.STAGE_REFUSED, reason)
		return
	_pending = true
	_pending_since_ms = int(_now_ms.call())  # wall-clock: round-trip (D-AUTH)
	_last_status = ""
	if _request.is_valid():
		_request.call(_player.actor_id, attribute)
	else:
		_arena.run_placement._request_placement.rpc_id(1, _player.actor_id, attribute)
	sync()


## Rules 1 to 4: whether the whole section is held shut.
func _blocked(reason: String) -> bool:
	return _pending or not reason.is_empty()


func _status_for(reason: String) -> String:
	if reason == RunPlacement.REASON_NO_POINTS:
		return ""
	if not reason.is_empty() and reason != RunPlacement.REASON_PENDING:
		return RunPlacement.refusal_text(reason)
	if _pending or reason == RunPlacement.REASON_PENDING:
		return AttributeReadout.WAITING_TEXT
	return _last_status


func _paint_row(key: String, row: Dictionary, blocked: bool, at_limit: bool) -> void:
	var holder: Control = _rows[key]
	_set_text(holder.get_node("Name") as Label, str(row["name_line"]))
	_set_text(holder.get_node("Caption") as Label, str(row["caption"]))
	var button := holder.get_node("Place") as Button
	_set_text_of(
		button, AttributeReadout.LIMIT_BUTTON_TEXT if at_limit else AttributeReadout.PLACE_TEXT
	)
	var disabled := blocked or at_limit
	if button.disabled != disabled:
		button.disabled = disabled


func _add_row(index: int, key: String) -> void:
	var holder := Control.new()
	holder.name = "Row_%s" % key
	holder.mouse_filter = Control.MOUSE_FILTER_PASS
	holder.position = Vector2(0.0, ROW_TOP + ROW_STEP * index)
	holder.size = Vector2(WIDTH, UITokens.BUTTON_HEIGHT_TOUCH)
	add_child(holder)
	holder.add_child(_label("Name", Vector2.ZERO, NAME_SIZE, UITokens.FONT_BODY))
	holder.add_child(_label("Caption", CAPTION_AT, CAPTION_SIZE, UITokens.FONT_CAPTION, true))
	var button := Button.new()
	button.name = "Place"
	button.text = AttributeReadout.PLACE_TEXT
	button.position = Vector2(BUTTON_X, 0.0)
	button.size = Vector2(UITokens.BUTTON_MIN_WIDTH, UITokens.BUTTON_HEIGHT_TOUCH)
	button.pressed.connect(_on_place.bind(key))
	holder.add_child(button)
	_rows[key] = holder


func _label(
	node_name: String, at: Vector2, label_size: Vector2, font_size: int, muted := false
) -> Label:
	var label := Label.new()
	label.name = node_name
	label.position = at
	label.size = label_size
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	label.clip_text = true
	label.add_theme_font_size_override("font_size", font_size)
	label.add_theme_color_override("font_color", UITokens.INK_MUTED if muted else UITokens.INK)
	return label


func _ready_to_read() -> bool:
	return (
		_arena != null
		and _player != null
		and is_instance_valid(_arena)
		and is_instance_valid(_player)
		and _arena.run_placement != null
	)


func _set_text(label: Label, text: String) -> void:
	if label.text != text:
		label.text = text


func _set_text_of(button: Button, text: String) -> void:
	if button.text != text:
		button.text = text


func _wall_clock_ms() -> int:
	return Time.get_ticks_msec()  # wall-clock: round-trip (D-AUTH)
