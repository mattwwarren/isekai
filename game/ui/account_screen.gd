class_name AccountScreen
extends Control

## The account from above (RFC 0010 B2, #535), on the offered body's own screen:
## one paragraph from the people above, under a plain title. It is the game's
## screen carrying the world's words (D-CARD), in the run-event screen's style,
## and the paragraph gates nothing (D-LORE).
##
## The screen decides nothing. Whether it is open is read off the replicated
## entry (`RunState.account_screens`, via `RunAccount.state_for`) every frame: it
## opens while its body's entry is `OPEN` and the body is alive on an active run,
## and closes the moment that changes. It never opens over another modal, the
## origin flow or a First Loan still owed, the taunt card, a downed body, the
## death beat or a floor still loading; it waits them out.
##
## Any deliberate press — a key, a click, a touch — dismisses it from its first
## frame and is consumed. The authority's own body dismisses through
## `RunAccount.dismiss` directly. A remote body sends one RPC and stays closed
## until the replicated change lands; if none comes within `REPLY_TICKS` physics
## ticks it re-opens with a notice, and nothing is re-sent until the player
## presses again. A late original after a re-press is refused by the authority,
## which only takes a dismissal from `OPEN`.

const DISMISS := "dismiss"
const TITLE := "What the people above say"
const HINT_TEXT := "Press any key, or click, to close."
const CLOSE_TEXT := "Close"
const NO_REPLY_TEXT := "The host has not answered. Press again."
const OFFLINE_TEXT := "The multiplayer connection is not active."
## The run-event screen's look, referenced rather than copied so the two cannot
## drift apart.
const PANEL_SIZE := RunEventScreen.PANEL_SIZE
const BACKDROP := RunEventScreen.BACKDROP
const PANEL_COLOR := RunEventScreen.PANEL_COLOR
const ACCENT := Color(0.84, 0.79, 0.62, 1.0)
const MUTED := Color(0.7, 0.69, 0.72, 1.0)
const TEXT_COLOR := Color(0.9, 0.89, 0.86, 1.0)
## D-AUTH's stated maximum wait for a remote dismissal, in this screen's own
## physics ticks (D-SIM). The false bottom's bound, aliased: retuning one retunes
## both, which is the intent — it is tuning, not contract.
const REPLY_TICKS := BottomScreen.ANSWER_REPLY_TICKS

var arena: Arena = null
var player: PlayerActor = null

## A remote dismissal is on its way, and the screen stays closed until it lands
## or the bound passes. Never set on the authority, whose dismissal is synchronous.
var _dismiss_in_flight := false
var _ticks_waiting := 0
## The send, as a seam: a suite swaps in one that drops the dismissal.
var _send_dismiss: Callable
var _status := ""
var _backdrop: ColorRect = null
var _panel: ColorRect = null
var _ui_scale := 1.0


## The bot's dismissal (`FullRunBot`), static here so the bot file keeps under its
## line ceiling. No entry or a `SEEN` one is nothing to do. An `OPEN` entry is
## dismissed through the open screen as a press would, or on the authority
## directly for a body with no screen of its own. An `OPEN` entry the screen is
## still holding back (behind a level-up, a loading floor, the taunt card) is not
## handled, so whatever holds it keeps its priority. True when handled.
static func bot_dismiss(on_arena: Arena, actor: PlayerActor) -> bool:
	if on_arena == null or actor == null:
		return false
	if on_arena.run_account.state_for(actor) != RunAccount.OPEN:
		return false
	var screen := actor.screens.account_screen()
	if screen == null:
		on_arena.run_account.dismiss(actor)
		return true
	if screen.is_open():
		screen.choose(DISMISS)
		return true
	return false


func _init() -> void:
	_send_dismiss = _rpc_dismiss


func _ready() -> void:
	visible = false
	mouse_filter = Control.MOUSE_FILTER_STOP
	_fit_viewport()
	var viewport := get_viewport()
	if viewport != null:
		viewport.size_changed.connect(_fit_viewport)


func _process(_delta: float) -> void:
	reconcile()


## The bound on a lost remote dismissal, one tick at a time.
func _physics_process(_delta: float) -> void:
	if not _dismiss_in_flight:
		return
	_ticks_waiting += 1
	if _ticks_waiting < REPLY_TICKS:
		return
	_dismiss_in_flight = false
	_ticks_waiting = 0
	_status = NO_REPLY_TEXT


## Opens or closes the screen from the entry its body sees. A body whose own
## launch auto-dismisses is never shown it: its dismissal is sent as a press
## would be.
func reconcile() -> void:
	var owed := _is_owed()
	if visible:
		if not owed:
			close()
		return
	if not owed:
		_dismiss_in_flight = false
		_ticks_waiting = 0
		_status = ""
		return
	if _dismiss_in_flight:
		return
	if arena.run_account.auto_dismiss:
		_submit()
		return
	if _is_held():
		return
	open()


func open() -> void:
	visible = true
	_rebuild()


func close() -> void:
	visible = false
	_backdrop = null
	_panel = null


func is_open() -> bool:
	return visible


## The notice under the title: no reply from the host, or nothing.
func status_text() -> String:
	return _status


## The one way the screen is answered: a press, the button, a tap, or the bot.
func choose(choice: String) -> bool:
	if choice != DISMISS or not visible or _dismiss_in_flight or arena == null or player == null:
		return false
	return _submit()


## Any deliberate press dismisses, and is marked handled only when it did, so a
## press the screen did nothing with still reaches whatever is under it.
func _unhandled_input(input: InputEvent) -> void:
	if not visible or not IntroSequence.is_press(input):
		return
	if choose(DISMISS):
		get_viewport().set_input_as_handled()


## The backdrop stops the mouse, so a click lands here rather than in
## `_unhandled_input`.
func _on_backdrop_input(input: InputEvent) -> void:
	if IntroSequence.is_press(input) and choose(DISMISS):
		accept_event()


func _submit() -> bool:
	if arena.is_multiplayer_authority():
		if not arena.run_account.dismiss(player):
			return false
		close()
		return true
	if not player._has_active_multiplayer_peer():
		_status = OFFLINE_TEXT
		return false
	_dismiss_in_flight = true
	_ticks_waiting = 0
	_status = ""
	close()
	_send_dismiss.call(player.actor_id)
	return true


func _rpc_dismiss(actor_id: String) -> void:
	arena.run_account._request_account_dismiss.rpc_id(1, actor_id)


## The body's entry is `OPEN`, and the body can read it.
func _is_owed() -> bool:
	return (
		arena != null
		and player != null
		and is_instance_valid(player)
		and arena.run_account.state_for(player) == RunAccount.OPEN
		and not player.is_dead
		and not player.is_game_over
		and arena.run_state.is_active()
	)


## What the screen waits out before it opens: body state that is not a screen,
## every other modal, the taunt card, a floor still loading, and a First Loan
## still owed.
func _is_held() -> bool:
	return (
		player.is_downed
		or player._death_beat_holding
		or player.is_other_modal_open()
		or player._is_taunt_card_open()
		or not arena.is_floor_loaded()
		or arena.run_state._origin_pending_for(player)
	)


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

	var backdrop := ColorRect.new()
	backdrop.name = "Backdrop"
	backdrop.color = BACKDROP
	backdrop.size = size
	backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	backdrop.gui_input.connect(_on_backdrop_input)
	add_child(backdrop)
	_backdrop = backdrop

	var panel := ColorRect.new()
	panel.name = "Panel"
	panel.color = PANEL_COLOR
	panel.size = PANEL_SIZE
	panel.position = UIScale.centered_panel_position(size, PANEL_SIZE, _ui_scale)
	panel.scale = Vector2.ONE * _ui_scale
	panel.mouse_filter = Control.MOUSE_FILTER_STOP
	panel.gui_input.connect(_on_backdrop_input)
	add_child(panel)
	_panel = panel

	var title := _label(TITLE, 28, ACCENT)
	title.name = "Title"
	title.position = Vector2(28.0, 18.0)
	title.size = Vector2(PANEL_SIZE.x - 56.0, 40.0)
	panel.add_child(title)

	var status := _label(_status, 13, MUTED)
	status.name = "Status"
	status.position = Vector2(28.0, 62.0)
	status.size = Vector2(PANEL_SIZE.x - 56.0, 20.0)
	panel.add_child(status)

	# Room for the contract's longest paragraph (600 characters) at this size.
	var text := String(arena.run_account.entry_for(player).get("text", ""))
	var paragraph := _label(text, 16, TEXT_COLOR)
	paragraph.name = "Paragraph"
	paragraph.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	paragraph.vertical_alignment = VERTICAL_ALIGNMENT_TOP
	paragraph.position = Vector2(28.0, 90.0)
	paragraph.size = Vector2(PANEL_SIZE.x - 56.0, 196.0)
	panel.add_child(paragraph)

	var button := Button.new()
	button.name = "Choice_%s" % DISMISS
	button.text = CLOSE_TEXT
	button.position = Vector2(PANEL_SIZE.x - 148.0, PANEL_SIZE.y - 72.0)
	button.size = Vector2(120.0, 32.0)
	button.pressed.connect(choose.bind(DISMISS))
	panel.add_child(button)

	var hint := _label(HINT_TEXT, 13, MUTED)
	hint.name = "Hint"
	hint.position = Vector2(28.0, PANEL_SIZE.y - 34.0)
	hint.size = Vector2(PANEL_SIZE.x - 56.0, 22.0)
	panel.add_child(hint)


func _label(text: String, font_size: int, color: Color) -> Label:
	var label := Label.new()
	label.text = text
	label.add_theme_font_size_override("font_size", font_size)
	label.add_theme_color_override("font_color", color)
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	return label
