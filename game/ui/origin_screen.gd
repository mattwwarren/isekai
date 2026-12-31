class_name OriginScreen
extends ModalFrame

## The First Loan (docs/lore/0001-the-one-truth.md), asked once at the mouth of
## the Descent and never again in a run.
##
## Two questions in sequence rather than two columns: the leaning first, because
## it is the shape of the body, and the borrowed rite second, because it is a
## figure someone else made in a body like it. The pair is applied as one
## decision — a leaning without a rite is not a legal answer.
##
## Deliberately the opposite register to `IntroSequence`: lit, plain, and
## visibly a piece of UI. The world speaks on the card; the game speaks here.
##
## A joining player's choice is one request, and the wait for its answer is
## bounded on the connection it was sent on (#1319, D-AUTH). After
## `CHECK_AFTER_S` the screen asks the host for its run state: a loan no longer
## owed closes the prompt, and one still owed puts the choices back. With no usable
## state by `OVERDUE_AFTER_S` it says so and offers that check again by hand.
## Nothing here chooses for the player, sends a choice twice or touches the
## connection.

enum Step { LEANING, RITE }

const PANEL_SIZE := UITokens.PANEL_LG
const ROW_HEIGHT := UITokens.BUTTON_HEIGHT_TOUCH
const ROW_STEP := 48.0
const FIRST_ROW_Y := 144.0
## The retry sits beside the title, where no choice row is drawn, and its key is
## no choice's digit: the rites can come back under a player about to retry, and
## that input must not spend the loan.
const RETRY_KEY := KEY_0
const RETRY_SIZE := Vector2(320.0, ROW_HEIGHT)
const RETRY_Y := 17.0
## How long after a choice the host is asked for its run state, and how long until
## the wait is shown as overdue.
## wall-clock: round-trip (D-AUTH)
const CHECK_AFTER_S := 8.0
const OVERDUE_AFTER_S := 20.0
const WAITING_TEXT := "The host is accepting your starting skill…"
const CHECKING_TEXT := "The host has not answered yet. Checking on your starting skill…"
const OFFER_AGAIN_TEXT := "The host has not recorded a starting skill. Choose again."
const OVERDUE_TEXT := "No answer from the host yet. Your choice has not been sent again."
const RETRY_TEXT := "Check with the host again"
const REFUSED_TEXT := "That starting skill is no longer available."

var arena: Arena = null
var player: PlayerActor = null

var _step := Step.LEANING
var _leaning_id := ""
var _buttons: Dictionary = {}
var _status_label: Label = null
var _status_override := ""
var _awaiting_result := false
## Choices sent and not yet answered. Answers come back in the order the choices
## were sent, so one that leaves this above zero is for an earlier choice. Never
## cleared by `open()` or `close()`: a reopened loan must not take an old answer.
var _replies_owed := 0
## The host's message for an earlier choice, shown when the check re-offers.
var _held_refusal := ""
var _waited_s := 0.0
var _check_sent := false
var _overdue := false
## The state request, as a seam: a suite swaps in one that drops or counts it.
var _send_state_check: Callable


func _init() -> void:
	_send_state_check = _rpc_state_check


func _process(delta: float) -> void:
	tick_wait(delta)


func open(owner: PlayerActor) -> void:
	player = owner
	_step = Step.LEANING
	_leaning_id = ""
	_status_override = ""
	_awaiting_result = false
	visible = true
	_rebuild()


func _reset_state() -> void:
	_buttons.clear()
	_status_label = null
	_backdrop = null
	_panel = null
	_status_override = ""
	_awaiting_result = false
	_overdue = false


func _panel_size() -> Vector2:
	return PANEL_SIZE


## The ids offered at the current step, in catalog order. The screen never
## samples or shuffles: a loan is the same offer for every descender, and the
## run's own randomness starts once the player is moving.
func choices() -> Array:
	if _step == Step.LEANING:
		return OriginCatalog.leanings()
	return OriginCatalog.rites()


## Takes one id at the current step. The leaning only advances the screen; the
## rite is what actually spends the decision, so nothing is applied until both
## halves are in hand.
func choose(choice_id: String) -> bool:
	if (
		not visible
		or _awaiting_result
		or arena == null
		or player == null
		or not _buttons.has(choice_id)
	):
		return false
	if _step == Step.LEANING:
		_leaning_id = choice_id
		_step = Step.RITE
		_status_override = ""
		_rebuild()
		return true
	if not arena.is_multiplayer_authority():
		if not player._has_active_multiplayer_peer():
			_show_status("The multiplayer connection is not active.")
			return false
		_replies_owed += 1
		_awaiting_result = true
		_waited_s = 0.0
		_check_sent = false
		_held_refusal = ""
		_show_status(WAITING_TEXT)
		_set_buttons_disabled(true)
		print("origin: choice sent, answers owed %d" % _replies_owed)
		arena.run_state._request_origin_choice.rpc_id(1, player.actor_id, _leaning_id, choice_id)
		return true
	if not arena.run_state.choose_origin(player, _leaning_id, choice_id):
		_show_status("That loan is no longer on offer.")
		return false
	close()
	return true


## Takes `delta` seconds of the wait for the host.
func tick_wait(delta: float) -> void:
	if not _awaiting_result or _overdue:
		return
	# wall-clock: round-trip (D-AUTH)
	_waited_s += delta
	if not _check_sent and _waited_s >= CHECK_AFTER_S:
		_ask_state()
	if _waited_s >= OVERDUE_AFTER_S:
		_overdue = true
		_status_override = OVERDUE_TEXT
		_rebuild()
		print("origin: no answer from the host after %d s" % int(_waited_s))


## The player's own retry of the state check, on the same connection. It asks and
## never chooses, and is overdue again after the wait the first check had.
func retry_check() -> bool:
	if not _overdue:
		return false
	_overdue = false
	_waited_s = CHECK_AFTER_S
	_ask_state()
	_rebuild()
	return true


## The host's run state says no loan is owed, so there is nothing left to ask.
func settle() -> void:
	if visible:
		print("origin: prompt closed by the host's run state")
		close()


## A run state has arrived that still owes the loan. Before the check is sent it
## says nothing about the choice in flight; after it, the player chooses again.
func reoffer_after_check() -> void:
	if not _awaiting_result or not _check_sent:
		return
	_offer_again(OFFER_AGAIN_TEXT if _held_refusal.is_empty() else _held_refusal)


## The host's answer to the oldest choice it still owes one. One for an earlier
## choice changes nothing on screen, and one nobody is owed is a repeat.
func resolve_choice(accepted: bool, message: String = "") -> void:
	if _replies_owed == 0:
		return
	_replies_owed -= 1
	print("origin: answer received, accepted=%s, answers owed %d" % [accepted, _replies_owed])
	var refusal := REFUSED_TEXT if message.is_empty() else message
	if _replies_owed > 0:
		if not accepted:
			_held_refusal = refusal
		return
	if not visible:
		return
	if not accepted:
		# Also after the check has put the choices back: the reason is the host's.
		_offer_again(refusal)
	elif _awaiting_result:
		close()


## Back to the leaning. Offered because the second question is the one a player
## needs the first answer in mind for, and re-reading it should not cost a run.
func back() -> bool:
	if not visible or _awaiting_result or _step == Step.LEANING:
		return false
	_step = Step.LEANING
	_leaning_id = ""
	_status_override = ""
	_rebuild()
	return true


## Marks an event handled only when this screen actually consumed it. Doing it
## unconditionally is what turns a refused loan into a soft lock: this screen is
## the last local layer attached, so it sees `1`-`9` before `LevelUpScreen` and
## the downed panel do, and swallowing a digit it did nothing with would leave
## those screens unanswerable.
##
## An auto-repeat echo is not a press, for the reason `IntroSequence` says: the
## loan is two answers taken once per run, and a held `1` would otherwise spend
## both halves before the key came back up.
func _unhandled_input(input: InputEvent) -> void:
	if not visible or not input is InputEventKey:
		return
	var key_event := input as InputEventKey
	if not key_event.pressed or key_event.is_echo():
		return
	var key := key_event.physical_keycode
	if key == RETRY_KEY and retry_check():
		get_viewport().set_input_as_handled()
		return
	if key == KEY_BACKSPACE:
		if back():
			get_viewport().set_input_as_handled()
		return
	if key < KEY_1 or key > KEY_9:
		return
	var ids: Array = _buttons.keys()
	var index := key - KEY_1
	if index < 0 or index >= ids.size():
		return
	if choose(String(ids[index])):
		get_viewport().set_input_as_handled()


func _rebuild() -> void:
	_buttons.clear()
	var panel := _rebuild_frame()

	var title := _title_label("The First Loan")
	title.position = Vector2(28.0, 18.0)
	title.size = Vector2(PANEL_SIZE.x - 56.0, 42.0)
	panel.add_child(title)

	var explanation := _label(_prompt_text(), UITokens.FONT_LABEL, UITokens.INK_MUTED)
	explanation.position = Vector2(28.0, 62.0)
	explanation.size = Vector2(PANEL_SIZE.x - 56.0, 46.0)
	explanation.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	panel.add_child(explanation)

	_status_label = _label(_status_text(), UITokens.FONT_CAPTION, UITokens.INK_MUTED)
	_status_label.position = Vector2(28.0, 112.0)
	_status_label.size = Vector2(PANEL_SIZE.x - 56.0, 22.0)
	panel.add_child(_status_label)

	if _overdue:
		_add_retry_button(panel)
	else:
		_add_choice_buttons(panel)

	var footer := _label(_hint_text(), UITokens.FONT_CAPTION, UITokens.INK_MUTED)
	footer.position = Vector2(28.0, PANEL_SIZE.y - 34.0)
	footer.size = Vector2(PANEL_SIZE.x - 56.0, 22.0)
	panel.add_child(footer)


func _add_choice_buttons(panel: ColorRect) -> void:
	var y := FIRST_ROW_Y
	for choice: Dictionary in choices():
		var id := String(choice.get("id", ""))
		var button := Button.new()
		button.name = "Choice_%s" % id.replace(":", "_")
		button.text = _choice_text(choice, id)
		button.clip_text = false
		button.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		button.position = Vector2(28.0, y)
		button.size = Vector2(PANEL_SIZE.x - 56.0, ROW_HEIGHT)
		button.pressed.connect(choose.bind(id))
		panel.add_child(button)
		_buttons[id] = button
		y += ROW_STEP
	_set_buttons_disabled(_awaiting_result)


## In place of the choices, so an overdue prompt holds no dead list.
func _add_retry_button(panel: ColorRect) -> void:
	var button := Button.new()
	button.name = "RetryCheck"
	button.text = RETRY_TEXT
	button.position = Vector2(PANEL_SIZE.x - 28.0 - RETRY_SIZE.x, RETRY_Y)
	button.size = RETRY_SIZE
	button.pressed.connect(retry_check)
	panel.add_child(button)


func _hint_text() -> String:
	if _overdue:
		return "Press 0, or click."
	var hint := "Press 1–%d or click." % maxi(1, _buttons.size())
	if _step == Step.RITE:
		hint += "   Backspace goes back to your leaning."
	return hint


## The card for one answer: its name, then what choosing it does (#771). A
## leaning reads as its upgrade's own one-line description and a rite as its
## effects line, so both cards use the vocabulary the level-up menu does. The
## in-world flavor stays in the catalog; D-CARD keeps this screen plain. With
## nothing to say, the card is the name alone.
func _choice_text(choice: Dictionary, id: String) -> String:
	var title := String(choice.get("name", id))
	var detail := ""
	if _step == Step.LEANING:
		detail = _upgrade_description(String(choice.get("upgrade", "")))
	else:
		detail = EffectsSummary.summarize_skill(choice)
	return title if detail.is_empty() else "%s  —  %s" % [title, detail]


## The `RunUpgrades.UPGRADE_DEFS` description for `upgrade_id`, or "" for an id
## this build does not have.
static func _upgrade_description(upgrade_id: String) -> String:
	for definition: Dictionary in RunUpgrades.UPGRADE_DEFS:
		if String(definition["id"]) == upgrade_id:
			return String(definition.get("description", ""))
	return ""


func _prompt_text() -> String:
	if _step == Step.LEANING:
		return "There is nothing of yours to read yet. Choose a leaning to start with."
	return (
		"And one skill to start with, still carrying the name of whoever made it. "
		+ "It is not yours. Use it until it is."
	)


func _status_text() -> String:
	if not _status_override.is_empty():
		return _status_override
	if _step == Step.LEANING:
		return "Step 1 of 2   •   your leaning"
	var leaning := OriginCatalog.leaning_for(_leaning_id)
	return (
		"Step 2 of 2   •   your starting skill   •   %s" % String(leaning.get("name", _leaning_id))
	)


func _show_status(text: String) -> void:
	_status_override = text
	if _status_label != null:
		_status_label.text = _status_text()


func _ask_state() -> void:
	_check_sent = true
	_show_status(CHECKING_TEXT)
	print("origin: asking the host for the run state")
	_send_state_check.call()


func _rpc_state_check() -> void:
	if player._has_active_multiplayer_peer():
		arena.run_state._request_run_state.rpc_id(1)


## Puts the choices back for the player to pick by hand.
func _offer_again(status: String) -> void:
	_awaiting_result = false
	_overdue = false
	_status_override = status
	_rebuild()
	print("origin: the starting skill is offered again")


func _set_buttons_disabled(disabled: bool) -> void:
	for button: Button in _buttons.values():
		button.disabled = disabled


func _label(text: String, font_size: int, color: Color) -> Label:
	var label := Label.new()
	label.text = text
	label.add_theme_font_size_override("font_size", font_size)
	label.add_theme_color_override("font_color", color)
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	return label
