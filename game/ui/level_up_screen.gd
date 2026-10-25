class_name LevelUpScreen
extends Control

## A short, local decision at the end of a progression threshold. The choices
## are the oracle's when it has named any, and RunState's sampled upgrades when
## it has not, so leveling makes the run legible without turning the game's
## usage-based skill system into a fixed class tree.

## What this menu is showing. `LISTENING` is the panel with no buttons: the
## request is out and the answer has not arrived yet (#142).
enum Mode { CANNED, ORACLE, LISTENING }

const PANEL_SIZE := Vector2(760.0, 350.0)
## An oracle candidate's button is sized to its text rather than fixed; a
## canned upgrade stays at `CHOICE_MIN_HEIGHT` (#660).
const CHOICE_MIN_HEIGHT := 44.0
const CHOICE_GAP := 6.0
const CHOICE_LINE_HEIGHT := 22.0
const CHOICE_VERTICAL_PADDING := 14.0
const CHOICE_CHARS_PER_LINE := 72
const BACKDROP := Color(0.02, 0.02, 0.04, 0.82)
const PANEL_COLOR := Color(0.11, 0.12, 0.17, 0.99)
const ACCENT := Color(0.84, 0.67, 0.3, 1.0)
## The line a LISTENING panel shows for where its offer stands (RFC 0012 A10,
## D-WALL). Plain register (D-CARD): how the wait is going, never what is behind it.
const OFFER_STATUS_QUEUED := ContractLinkChecks.OFFER_STATUS_STATES[0]
const OFFER_STATUS_THINKING := ContractLinkChecks.OFFER_STATUS_STATES[1]
const OFFER_STATUS_VALIDATING := ContractLinkChecks.OFFER_STATUS_STATES[2]
const WAIT_STATE_TEXT := {
	OFFER_STATUS_QUEUED: "Your request is waiting its turn.",
	OFFER_STATUS_THINKING: "The oracle is working it out.",
	OFFER_STATUS_VALIDATING: "The oracle is checking what it came up with.",
}

var arena: Arena = null
var player: PlayerActor = null
var _choices_override: Array = []
var _mode := Mode.CANNED
var _offer_id := ""
var _wait_state := ""
var _buttons: Dictionary = {}
var _status_label: Label = null
var _status_override := ""
var _awaiting_result := false
var _panel: ColorRect = null
var _ui_scale := 1.0
var _panel_height := PANEL_SIZE.y


## The height a choice button needs for `text`: an ESTIMATE, not a measurement.
## It counts `CHOICE_CHARS_PER_LINE` characters to a wrapped line plus every
## explicit newline, because the headless TextServer is not reliable enough to
## assert against. An over-estimate only adds slack under the button.
static func choice_height(text: String) -> float:
	var lines := 0
	for line in text.split("\n"):
		lines += maxi(1, ceili(float(line.length()) / CHOICE_CHARS_PER_LINE))
	return maxf(CHOICE_MIN_HEIGHT, lines * CHOICE_LINE_HEIGHT + CHOICE_VERTICAL_PADDING)


## The copy for one wire state, or empty for none or one this build has no copy for.
static func wait_state_text(state: String) -> String:
	return String(WAIT_STATE_TEXT.get(state, ""))


## `UIScale.factor_for_viewport` is driven by width alone, so a panel that grew
## to fit its buttons can be taller than the window. This shrinks it just enough
## that the whole panel, first button and hint included, is on screen, and never
## enlarges it. `ui_scale.gd` is shared by four screens and is left alone.
static func fit_scale(viewport_size: Vector2, panel_size: Vector2, base_scale: float) -> float:
	if viewport_size.y <= 0.0 or panel_size.y <= 0.0:
		return base_scale
	return minf(base_scale, viewport_size.y / panel_size.y)


func _ready() -> void:
	visible = false
	mouse_filter = Control.MOUSE_FILTER_STOP
	_fit_viewport()
	var viewport := get_viewport()
	if viewport != null:
		viewport.size_changed.connect(_fit_viewport)


## Also the re-render: the authority calls this again to swap an open menu from
## `LISTENING` to `ORACLE` when the answer lands, or back to `CANNED` when a
## deadline passes. Every field a previous mode set is reset here, so a menu
## never carries half of the state it used to be in. `wait_state` is where a
## LISTENING menu's offer stands, re-rendered here as each status lands.
func open(
	owner: PlayerActor,
	offered_choices: Array = [],
	mode := Mode.CANNED,
	offer_id := "",
	wait_state := "",
) -> void:
	player = owner
	_choices_override = offered_choices.duplicate(true)
	_mode = mode
	_offer_id = offer_id
	_wait_state = wait_state
	_status_override = ""
	_awaiting_result = false
	visible = true
	_rebuild()


func close() -> void:
	visible = false
	_choices_override.clear()
	_mode = Mode.CANNED
	_offer_id = ""
	_wait_state = ""
	_buttons.clear()
	_status_label = null
	_status_override = ""
	_awaiting_result = false


func is_open() -> bool:
	return visible


func choices() -> Array:
	if not _choices_override.is_empty():
		return _choices_override
	if arena == null:
		return []
	return RunUpgrades.level_up_choices(arena.run_state)


## The subset of choices() this menu can actually accept right now: empty
## while LISTENING has no buttons up yet, the real candidate or canned set
## once _rebuild() has drawn them. choose() gates on exactly this set
## (_buttons), so a driver that means to click has to pick from here, not
## from a store of ids the menu is not currently showing.
func selectable_choices() -> Array:
	var result: Array = []
	for choice: Dictionary in choices():
		if _buttons.has(String(choice.get("id", ""))):
			result.append(choice)
	return result


func choose(choice_id: String) -> bool:
	if not visible or arena == null or player == null or _awaiting_result:
		return false
	if not _buttons.has(choice_id):
		return false
	if _mode == Mode.ORACLE:
		return _choose_oracle(choice_id)
	if arena.is_multiplayer_authority():
		if not arena.run_level_up._complete_level_up(player, choice_id):
			return false
		arena.turn_controller._release_and_join(player, TurnIdleBound.REASON_PICK)
		resolve_choice(true)
		return true
	return _choose_remote(choice_id)


func _choose_oracle(choice_id: String) -> bool:
	if not arena.is_multiplayer_authority() and not player._has_active_multiplayer_peer():
		_set_status("The multiplayer connection is not active.")
		return false
	_awaiting_result = true
	_set_buttons_disabled(true)
	_set_status("The oracle is writing it down…")
	# The listen server handles its own choice locally; remote clients use RPC.
	if arena.is_multiplayer_authority() and not player._has_active_multiplayer_peer():
		arena.run_level_up._request_oracle_offer_choice(player.actor_id, _offer_id, choice_id)
	else:
		arena.run_level_up._request_oracle_offer_choice.rpc_id(
			1, player.actor_id, _offer_id, choice_id
		)
	return true


func _choose_remote(choice_id: String) -> bool:
	if not player._has_active_multiplayer_peer():
		_set_status("The multiplayer connection is not active.")
		return false
	_awaiting_result = true
	_set_buttons_disabled(true)
	arena.run_level_up._request_level_up_choice.rpc_id(1, player.actor_id, choice_id)
	return true


func resolve_choice(accepted: bool, message: String = "") -> void:
	if not visible:
		return
	if accepted:
		if arena != null and arena.run_level_up.has_pending(player):
			_choices_override.clear()
			_status_override = ""
			_awaiting_result = false
			_rebuild()
			return
		close()
		return
	_awaiting_result = false
	_set_buttons_disabled(false)
	_set_status(message)


func _unhandled_input(input: InputEvent) -> void:
	if not visible or not input is InputEventKey or not (input as InputEventKey).pressed:
		return
	var key := (input as InputEventKey).physical_keycode
	if key < KEY_1 or key > KEY_9:
		return
	var ids: Array = _buttons.keys()
	var index := key - KEY_1
	if index >= 0 and index < ids.size():
		choose(String(ids[index]))
		get_viewport().set_input_as_handled()


func _fit_viewport() -> void:
	position = Vector2.ZERO
	size = get_viewport_rect().size
	_ui_scale = UIScale.factor_for_viewport(size)
	_apply_panel_layout()


## Size, scale and place the panel for the current `_panel_height`. The
## viewport-height clamp runs only for a panel that actually grew past
## `PANEL_SIZE.y`; the canned and listening panels keep the width-only scale and
## centring they always had, at any window height.
func _apply_panel_layout() -> void:
	if _panel == null:
		return
	var panel_size := Vector2(PANEL_SIZE.x, _panel_height)
	var panel_scale := _ui_scale
	if _panel_height > PANEL_SIZE.y:
		panel_scale = fit_scale(size, panel_size, _ui_scale)
	_panel.size = panel_size
	_panel.scale = Vector2.ONE * panel_scale
	_panel.position = UIScale.centered_panel_position(size, panel_size, panel_scale)


func _rebuild() -> void:
	for child in get_children():
		remove_child(child)
		child.queue_free()
	_buttons.clear()
	_panel_height = PANEL_SIZE.y

	var backdrop := ColorRect.new()
	backdrop.name = "Backdrop"
	backdrop.color = BACKDROP
	backdrop.size = size
	backdrop.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(backdrop)

	_panel = ColorRect.new()
	_panel.name = "Panel"
	_panel.color = PANEL_COLOR
	_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	add_child(_panel)
	_apply_panel_layout()

	var title := _label("Level up", 30)
	title.position = Vector2(28.0, 18.0)
	title.size = Vector2(PANEL_SIZE.x - 56.0, 42.0)
	title.add_theme_color_override("font_color", ACCENT)
	_panel.add_child(title)

	var explanation := _label(_explanation_text(), 16)
	explanation.position = Vector2(28.0, 62.0)
	explanation.size = Vector2(PANEL_SIZE.x - 56.0, 28.0)
	_panel.add_child(explanation)

	_status_label = _label(_status_text(), 13)
	_status_label.position = Vector2(28.0, 96.0)
	_status_label.size = Vector2(PANEL_SIZE.x - 56.0, 24.0)
	_panel.add_child(_status_label)

	# Nothing to click while the request is still out. The explanation above is
	# the whole panel, and the hint below would be a lie. Where the offer stands
	# goes under the status line once the oracle has said; until then the panel
	# is the one it always was.
	if _mode == Mode.LISTENING:
		var wait_text := wait_state_text(_wait_state)
		if not wait_text.is_empty():
			var wait_label := _label(wait_text, 16)
			wait_label.name = "WaitState"
			wait_label.position = Vector2(28.0, 132.0)
			wait_label.size = Vector2(PANEL_SIZE.x - 56.0, 24.0)
			_panel.add_child(wait_label)
		return

	var y := 132.0
	for choice: Dictionary in choices():
		var id := String(choice.get("id", ""))
		var button := Button.new()
		button.name = "Choice_%s" % id
		button.text = _choice_text(choice, id)
		var height := choice_height(button.text) if _mode == Mode.ORACLE else CHOICE_MIN_HEIGHT
		button.clip_text = false
		button.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
		button.position = Vector2(28.0, y)
		button.size = Vector2(PANEL_SIZE.x - 56.0, height)
		button.pressed.connect(choose.bind(id))
		_panel.add_child(button)
		_buttons[id] = button
		y += height + CHOICE_GAP

	var hint_y := maxf(PANEL_SIZE.y - 34.0, y + CHOICE_GAP)
	var hint := _label("Press 1–%d or click." % max(1, _buttons.size()), 13)
	hint.name = "Hint"
	hint.position = Vector2(28.0, hint_y)
	hint.size = Vector2(PANEL_SIZE.x - 56.0, 22.0)
	_panel.add_child(hint)
	_panel_height = maxf(PANEL_SIZE.y, hint_y + 28.0)
	_apply_panel_layout()


func _explanation_text() -> String:
	match _mode:
		Mode.ORACLE:
			return "The oracle watched how you fought. Take one of the things it named."
		Mode.LISTENING:
			return "The oracle is naming what you have been doing…"
	return "Fallback upgrade — the oracle offer was unavailable. Choose one for now."


## A canned upgrade states the level it is going to; an oracle candidate has no
## level at all — it is a skill that did not exist a moment ago — so it shows its
## name and, on a second line, what its effects do and what it costs in mana.
## Its flavor is deliberately not shown (#771): the card is for choosing, and the
## flavor stays in the skill document, `SkillLedger` and the viewer. A candidate
## with nothing readable to say is its name alone.
func _choice_text(choice: Dictionary, id: String) -> String:
	if _mode == Mode.ORACLE:
		var title := String(choice.get("name", id))
		var line := EffectsSummary.summarize_skill(choice)
		return title if line.is_empty() else "%s\n%s" % [title, line]
	var next_level := int(choice.get("next_level", int(choice.get("level", 0)) + 1))
	return "%s  Lv.%d  —  %s" % [choice.get("name", id), next_level, choice.get("description", "")]


func _set_status(message: String) -> void:
	_status_override = message
	if _status_label != null:
		_status_label.text = _status_text()


func _status_text() -> String:
	if not _status_override.is_empty():
		return _status_override
	if arena == null or player == null:
		return ""
	return (
		"Level %d   •   %d/%d XP   •   %d reward(s) waiting"
		% [
			arena.run_state.level,
			arena.run_state.experience,
			arena.run_level_up.xp_to_next_level(),
			arena.run_level_up.pending_for(player.actor_id),
		]
	)


func _set_buttons_disabled(disabled: bool) -> void:
	for button: Button in _buttons.values():
		button.disabled = disabled


func _label(text: String, font_size: int) -> Label:
	var label := Label.new()
	label.text = text
	label.add_theme_font_size_override("font_size", font_size)
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	return label
