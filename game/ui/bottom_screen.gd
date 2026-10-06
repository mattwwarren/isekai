class_name BottomScreen
extends Control

## The false bottom's question (D-BOTTOM, RFC 0008 B3), on the asked body's own
## screen: go back up, or go on. Plain and lit, the origin screen's register —
## the game asking, not the world speaking.
##
## The screen decides nothing. Whether it is open is read off replicated run
## state every frame (`RunState.bottom_answers`), the way the downed panel reads
## `is_downed`: it opens while its body is asked and has an answer to give, and
## closes the moment that state changes or the body dies. It never opens over
## another modal, a downed body, the death beat or a floor still loading; it
## waits them out.
##
## The authority's own body answers through `RunBottom.answer` directly. A remote
## body sends one RPC and disables its buttons until the replicated state change
## closes the screen. If no change comes within `ANSWER_REPLY_TICKS` physics
## ticks, the latch re-arms with a notice and the player may press again; it is
## never re-sent on its own. A late original arriving after a re-press is refused
## by the authority, which only takes an answer from `ASKED`.
##
## Offline (the entry's replicated `offline` flag, `RunBottom.is_offline_for`)
## the ask first shows the body one card, once per ask, on the taunt card's node
## and behind the same holds; the screen opens once the card ends, with only "go
## back" and a line saying the full descent is played online (RFC 0010 B4).

## D-AUTH's "stated maximum wait and fallback per leg" for a remote answer:
## about five seconds at 60 Hz, counted in this screen's own physics ticks —
## simulation time (D-SIM), never a wall clock.
const ANSWER_REPLY_TICKS := 300
const TITLE := "The floors below are open."
const GO_BACK_TEXT := "Go back up. The way up is ten refilled floors. You keep what you hold."
const GO_ON_TEXT := "Go on."
const WAITING_TEXT := "The host is taking your answer…"
const NO_REPLY_TEXT := "The host has not answered. Choose again."
const OFFLINE_TEXT := "The multiplayer connection is not active."
const HINT_TEXT := "Press 1 or 2, or click."
## Offline the descent ends at ten (D-BOTTOM, RFC 0010 B4). The card is the world
## speaking (D-CARD), on the taunt card's node; the screen after it offers only
## `GO_BACK_TEXT` and explains, in the plain register, why.
const OFFLINE_CARD_TEXT := "The stair does not end at ten.\nBelow it the Descent knows no bounds."
const OFFLINE_TITLE := "Floor ten is as deep as this goes."
const OFFLINE_NOTE := "The full descent is played online."
const OFFLINE_HINT := "Press 1, or click."

const PANEL_SIZE := Vector2(780.0, 260.0)
const BACKDROP := Color(0.02, 0.02, 0.03, 0.88)
const PANEL_COLOR := Color(0.1, 0.11, 0.14, 0.99)
const ACCENT := Color(0.84, 0.79, 0.62, 1.0)
const MUTED := Color(0.7, 0.69, 0.72, 1.0)
const ROW_HEIGHT := 44.0
const ROW_STEP := 52.0

var arena: Arena = null
var player: PlayerActor = null

## A remote answer is on its way and the buttons are down until it lands or the
## bound passes. Never set on the authority, whose answer is synchronous.
var _answer_in_flight := false
var _ticks_waiting := 0
## The send, as a seam: a suite swaps in one that drops the answer (R6).
var _send_answer: Callable
var _buttons: Dictionary = {}
var _status := ""
var _status_label: Label = null
var _backdrop: ColorRect = null
var _panel: ColorRect = null
var _ui_scale := 1.0
## This ask's card has been shown. Reset only when the body's replicated state
## leaves `ASKED` — never on an empty answer set, so a body that dies after the
## card and comes back still asked is not shown it twice.
var _card_shown := false


func _init() -> void:
	_send_answer = _rpc_answer


func _ready() -> void:
	visible = false
	mouse_filter = Control.MOUSE_FILTER_STOP
	_fit_viewport()
	var viewport := get_viewport()
	if viewport != null:
		viewport.size_changed.connect(_fit_viewport)


func _process(_delta: float) -> void:
	reconcile()


## The bound on a lost remote answer, one tick at a time.
func _physics_process(_delta: float) -> void:
	if not _answer_in_flight:
		return
	_ticks_waiting += 1
	if _ticks_waiting < ANSWER_REPLY_TICKS:
		return
	_answer_in_flight = false
	_ticks_waiting = 0
	_set_status(NO_REPLY_TEXT)
	_set_buttons_disabled(false)


## Opens or closes the screen from the run state its body sees. A scripted body
## (`RunBottom.auto_answer`) is never shown it, nor the card: its answer is "go
## back" offline and "go on" online, sent as a press would be. The card flag is
## reset first, ahead of the open screen's early return, so an entry erased while
## the screen is up still gives the next ask its card.
func reconcile() -> void:
	var holds := _holds_ask()
	if not holds:
		_card_shown = false
	var asked := holds and not arena.run_bottom.available_answers(player).is_empty()
	if visible:
		if not asked:
			close()
		return
	if not asked:
		_answer_in_flight = false
		_ticks_waiting = 0
		return
	var offline := arena.run_bottom.is_offline_for(player)
	if arena.run_bottom.auto_answer:
		if not _answer_in_flight:
			_submit(RunBottom.GO_BACK if offline else RunBottom.GO_ON)
		return
	if _is_held():
		return
	var card := player._taunt_card()
	if offline and not _card_shown and not arena.run_taunt.card_suppressed and card != null:
		_card_shown = true
		card.play_one(OFFLINE_CARD_TEXT)
		return
	open()


func open() -> void:
	visible = true
	_answer_in_flight = false
	_ticks_waiting = 0
	_status = ""
	_rebuild()


func close() -> void:
	visible = false
	_buttons.clear()
	_status_label = null
	_backdrop = null
	_panel = null
	_status = ""
	_answer_in_flight = false
	_ticks_waiting = 0


func is_open() -> bool:
	return visible


func button_for(choice: String) -> Button:
	return _buttons.get(choice) as Button


## The notice under the title: waiting on the host, no reply, or nothing.
func status_text() -> String:
	return _status


## One answer, from a button, a number key, or a driver.
func choose(choice: String) -> bool:
	if (
		not visible
		or _answer_in_flight
		or arena == null
		or player == null
		or not arena.run_bottom.available_answers(player).has(choice)
	):
		return false
	return _submit(choice)


## Marks an event handled only when this screen consumed it, for the reason the
## origin screen does: swallowing a digit it did nothing with would leave the
## screens under it unanswerable. An auto-repeat echo is not a press.
func _unhandled_input(input: InputEvent) -> void:
	if not visible or not input is InputEventKey:
		return
	var key_event := input as InputEventKey
	if not key_event.pressed or key_event.is_echo():
		return
	var choice := ""
	match key_event.physical_keycode:
		KEY_1:
			choice = RunBottom.GO_BACK
		KEY_2:
			choice = RunBottom.GO_ON
		_:
			return
	if choose(choice):
		get_viewport().set_input_as_handled()


func _submit(choice: String) -> bool:
	if arena.is_multiplayer_authority():
		if not arena.run_bottom.answer(player, choice):
			return false
		close()
		return true
	if not player._has_active_multiplayer_peer():
		_set_status(OFFLINE_TEXT)
		return false
	_answer_in_flight = true
	_ticks_waiting = 0
	_set_status(WAITING_TEXT)
	_set_buttons_disabled(true)
	_send_answer.call(player.actor_id, choice)
	return true


func _rpc_answer(actor_id: String, choice: String) -> void:
	arena.run_bottom._request_bottom_answer.rpc_id(1, actor_id, choice)


## The body's replicated state is `ASKED`, whatever its answers are right now.
func _holds_ask() -> bool:
	return (
		arena != null
		and player != null
		and is_instance_valid(player)
		and arena.run_bottom.state_for(player) == RunBottom.ASKED
	)


## What the screen waits out before it opens: body state that is not a screen,
## every other modal, the taunt card, and a floor still loading.
func _is_held() -> bool:
	return (
		player.is_downed
		or player._death_beat_holding
		or player.is_other_modal_open()
		or player._is_taunt_card_open()
		or not arena.is_floor_loaded()
	)


func _set_status(text: String) -> void:
	_status = text
	if _status_label != null:
		_status_label.text = text


func _set_buttons_disabled(disabled: bool) -> void:
	for button: Button in _buttons.values():
		button.disabled = disabled


func _fit_viewport() -> void:
	position = Vector2.ZERO
	size = get_viewport_rect().size
	_ui_scale = UIScale.factor_for_viewport(size)
	if _backdrop != null:
		_backdrop.size = size
	if _panel != null:
		_panel.position = UIScale.centered_panel_position(size, PANEL_SIZE, _ui_scale)
		_panel.scale = Vector2.ONE * _ui_scale


func _rebuild() -> void:
	for child in get_children():
		remove_child(child)
		child.queue_free()
	_buttons.clear()

	var backdrop := ColorRect.new()
	backdrop.name = "Backdrop"
	backdrop.color = BACKDROP
	backdrop.size = size
	backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(backdrop)
	_backdrop = backdrop

	var panel := ColorRect.new()
	panel.name = "Panel"
	panel.color = PANEL_COLOR
	panel.size = PANEL_SIZE
	panel.position = UIScale.centered_panel_position(size, PANEL_SIZE, _ui_scale)
	panel.scale = Vector2.ONE * _ui_scale
	panel.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(panel)
	_panel = panel

	var offline := arena.run_bottom.is_offline_for(player)
	var title := _label(OFFLINE_TITLE if offline else TITLE, 30, ACCENT)
	title.name = "Title"
	title.position = Vector2(28.0, 18.0)
	title.size = Vector2(PANEL_SIZE.x - 56.0, 42.0)
	panel.add_child(title)

	_status_label = _label(_status, 13, MUTED)
	_status_label.position = Vector2(28.0, 66.0)
	_status_label.size = Vector2(PANEL_SIZE.x - 56.0, 22.0)
	panel.add_child(_status_label)

	var y := 98.0
	var rows := [[RunBottom.GO_BACK, GO_BACK_TEXT]]
	if not offline:
		rows.append([RunBottom.GO_ON, GO_ON_TEXT])
	for entry: Array in rows:
		var choice := String(entry[0])
		var button := Button.new()
		button.name = "Choice_%s" % choice
		button.text = "%d.  %s" % [_buttons.size() + 1, String(entry[1])]
		button.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		button.position = Vector2(28.0, y)
		button.size = Vector2(PANEL_SIZE.x - 56.0, ROW_HEIGHT)
		button.pressed.connect(choose.bind(choice))
		panel.add_child(button)
		_buttons[choice] = button
		y += ROW_STEP
	_set_buttons_disabled(_answer_in_flight)

	if offline:
		var note := _label(OFFLINE_NOTE, 15, MUTED)
		note.name = "Note"
		note.position = Vector2(28.0, y)
		note.size = Vector2(PANEL_SIZE.x - 56.0, 26.0)
		panel.add_child(note)

	var footer := _label(OFFLINE_HINT if offline else HINT_TEXT, 13, MUTED)
	footer.name = "Hint"
	footer.position = Vector2(28.0, PANEL_SIZE.y - 34.0)
	footer.size = Vector2(PANEL_SIZE.x - 56.0, 22.0)
	panel.add_child(footer)


func _label(text: String, font_size: int, color: Color) -> Label:
	var label := Label.new()
	label.text = text
	label.add_theme_font_size_override("font_size", font_size)
	label.add_theme_color_override("font_color", color)
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	return label
