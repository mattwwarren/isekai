class_name LevelUpScreen
extends ModalFrame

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
const CHOICE_MIN_HEIGHT := UITokens.BUTTON_HEIGHT_TOUCH
const CHOICE_GAP := 6.0
const CHOICE_LINE_HEIGHT := 22.0
const CHOICE_VERTICAL_PADDING := 14.0
const CHOICE_CHARS_PER_LINE := 72
## The line a LISTENING panel shows for where its offer stands (RFC 0012 A10,
## D-WALL). Plain register (D-CARD): how the wait is going, never what is behind it.
## The status a candidate pick shows while its grant is awaited. An evolve or fuse
## pick shows `LevelUpEntries.STATUS_FORGING` instead.
const STATUS_PICK_SENT := "Saving your pick…"
const OFFER_STATUS_QUEUED := ContractLinkChecks.OFFER_STATUS_STATES[0]
const OFFER_STATUS_THINKING := ContractLinkChecks.OFFER_STATUS_STATES[1]
const OFFER_STATUS_VALIDATING := ContractLinkChecks.OFFER_STATUS_STATES[2]
const WAIT_STATE_TEXT := {
	OFFER_STATUS_QUEUED: "Your skill offer is waiting in line.",
	OFFER_STATUS_THINKING: "Working out your skills…",
	OFFER_STATUS_VALIDATING: "Checking the offer…",
}

var arena: Arena = null
var player: PlayerActor = null
var _choices_override: Array = []
var _mode := Mode.CANNED
var _offer_id := ""
var _wait_state := ""
var _buttons: Dictionary = {}
# RFC 0015 B6: the entry (evolve or fuse) whose second pick is open, `{}` when
# none. Screen-local, like `_buttons`: no clock runs on it (D-ORDER) and no frame
# is sent until the second pick names a skill or pair.
var _second_pick: Dictionary = {}
# The Back button of the second pick. Deliberately not in `_buttons`: it is not a
# number-key target, not in `selectable_choices()`, and not counted in the hint.
var _back_button: Button = null
var _status_label: Label = null
var _status_override := ""
var _awaiting_result := false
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
## enlarges it. The arithmetic is `UIScale.fit_to_height`, shared with the
## ModalFrame height clamp.
static func fit_scale(viewport_size: Vector2, panel_size: Vector2, base_scale: float) -> float:
	return UIScale.fit_to_height(viewport_size, panel_size, base_scale)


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
	_second_pick = {}
	visible = true
	_rebuild()


func _reset_state() -> void:
	_choices_override.clear()
	_mode = Mode.CANNED
	_offer_id = ""
	_wait_state = ""
	_second_pick = {}
	_buttons.clear()
	_back_button = null
	_status_label = null
	_status_override = ""
	_awaiting_result = false


func _panel_size() -> Vector2:
	return Vector2(PANEL_SIZE.x, _panel_height)


func choices() -> Array:
	if not _second_pick.is_empty():
		return LevelUpEntries.options(_second_pick, _skill_names())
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
		return _choose_oracle_any(choice_id)
	if arena.is_multiplayer_authority():
		if not arena.run_level_up._complete_level_up(player, choice_id):
			return false
		arena.turn_controller._release_and_join(player, TurnIdleBound.REASON_PICK)
		resolve_choice(true)
		return true
	return _choose_remote(choice_id)


## An oracle button is a candidate, an entry (opens its second pick) or, while a
## second pick is open, one of its options (sends the entry pick).
func _choose_oracle_any(choice_id: String) -> bool:
	var picked := _find_choice(choice_id)
	if LevelUpEntries.is_entry(picked):
		_open_second_pick(picked)
		return false
	if not _second_pick.is_empty():
		return _choose_oracle_entry(choice_id)
	return _choose_oracle(choice_id)


func _choose_oracle(choice_id: String) -> bool:
	if not _begin_oracle_pick():
		return false
	# The listen server handles its own choice locally; remote clients use RPC.
	if arena.is_multiplayer_authority() and not player._has_active_multiplayer_peer():
		arena.run_level_up._request_oracle_offer_choice(player.actor_id, _offer_id, choice_id)
	else:
		arena.run_level_up._request_oracle_offer_choice.rpc_id(
			1, player.actor_id, _offer_id, choice_id
		)
	return true


## An entry's second pick, once a skill or pair is named (RFC 0015 B6). The
## option's `ids` come from `_choose_oracle`'s button id, so the pick sent is the
## one the second pick offered.
func _choose_oracle_entry(option_id: String) -> bool:
	var kind := String(_second_pick.get("entry", ""))
	var ids: Array = []
	for option: Dictionary in choices():
		if String(option.get("id", "")) == option_id:
			ids = option["ids"]
	if ids.is_empty() or not _begin_oracle_pick(LevelUpEntries.STATUS_FORGING):
		return false
	if arena.is_multiplayer_authority() and not player._has_active_multiplayer_peer():
		arena.run_level_up._request_oracle_entry_choice(player.actor_id, _offer_id, kind, ids)
	else:
		arena.run_level_up._request_oracle_entry_choice.rpc_id(
			1, player.actor_id, _offer_id, kind, ids
		)
	return true


## The shared start of an oracle pick: the connection check, then the buttons
## (Back included) go inert until the grant or a refusal re-enables them.
func _begin_oracle_pick(status := STATUS_PICK_SENT) -> bool:
	if not arena.is_multiplayer_authority() and not player._has_active_multiplayer_peer():
		_set_status("The multiplayer connection is not active.")
		return false
	_awaiting_result = true
	_set_buttons_disabled(true)
	_set_status(status)
	return true


func _find_choice(choice_id: String) -> Dictionary:
	for choice: Dictionary in choices():
		if String(choice.get("id", "")) == choice_id:
			return choice
	return {}


## Opens an entry's second pick. Local: no RPC and no frame until a pick is named.
func _open_second_pick(entry: Dictionary) -> void:
	_second_pick = entry
	_rebuild()


func _leave_second_pick() -> void:
	if _awaiting_result or _second_pick.is_empty():
		return
	_second_pick = {}
	_rebuild()


## The display names the second pick labels its options with: the actor's own
## ledger, an id it does not hold labels as the id (`LevelUpEntries.options`).
func _skill_names() -> Dictionary:
	var names := {}
	if arena == null or player == null:
		return names
	for skill: Dictionary in SkillLedger.skills_for(player.actor_id):
		names[String(skill.get("id", ""))] = String(skill.get("name", ""))
	return names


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
			_second_pick = {}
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


## The viewport-height clamp runs only for a panel that actually grew past
## `PANEL_SIZE.y`; the canned and listening panels keep the width-only scale and
## centring they always had, at any window height.
func _layout_panel() -> void:
	if _panel == null:
		return
	var panel_size := _panel_size()
	var panel_scale := _ui_scale
	if _panel_height > PANEL_SIZE.y:
		panel_scale = fit_scale(size, panel_size, _ui_scale)
	_panel.size = panel_size
	_panel.scale = Vector2.ONE * panel_scale
	_panel.position = UIScale.centered_panel_position(size, panel_size, panel_scale)


func _rebuild() -> void:
	# Released from the panel, not from `_buttons`: `_reset_state` clears `_buttons` on close, so a
	# reopen would otherwise leave the old panel's sigils behind.
	if _panel != null:
		for button: Node in _panel.find_children("*", "Button", true, false):
			SigilButton.release(button as Button)
	_buttons.clear()
	_panel_height = PANEL_SIZE.y
	_rebuild_frame()

	var title := _title_label(SkillOfferCards.HEADER)
	title.position = Vector2(28.0, 18.0)
	title.size = Vector2(PANEL_SIZE.x - 56.0, 42.0)
	_panel.add_child(title)

	var explanation := _label(_explanation_text(), UITokens.FONT_LABEL)
	explanation.position = Vector2(28.0, 62.0)
	explanation.size = Vector2(PANEL_SIZE.x - 56.0, 28.0)
	_panel.add_child(explanation)

	_status_label = _label(_status_text(), UITokens.FONT_CAPTION)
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
			var wait_label := _label(wait_text, UITokens.FONT_LABEL)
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
		if _shows_sigil(choice):
			SigilButton.attach(button, choice)
		_buttons[id] = button
		y += height + CHOICE_GAP

	if not _second_pick.is_empty():
		_back_button = Button.new()
		_back_button.name = "BackButton"
		_back_button.text = LevelUpEntries.LABEL_BACK
		_back_button.position = Vector2(28.0, y)
		_back_button.size = Vector2(PANEL_SIZE.x - 56.0, CHOICE_MIN_HEIGHT)
		_back_button.disabled = _awaiting_result
		_back_button.pressed.connect(_leave_second_pick)
		_panel.add_child(_back_button)
		y += CHOICE_MIN_HEIGHT + CHOICE_GAP

	var hint_y := maxf(PANEL_SIZE.y - 34.0, y + CHOICE_GAP)
	var hint := _label("Press 1–%d or click." % max(1, _buttons.size()), UITokens.FONT_CAPTION)
	hint.name = "Hint"
	hint.position = Vector2(28.0, hint_y)
	hint.size = Vector2(PANEL_SIZE.x - 56.0, 22.0)
	_panel.add_child(hint)
	_panel_height = maxf(PANEL_SIZE.y, hint_y + 28.0)
	_layout_panel()


## Whether `choice` is a skill offer candidate that carries a sigil: an oracle candidate on the
## menu, a skill document, and not an entry button or a second-pick option (RFC 0018 B2).
func _shows_sigil(choice: Dictionary) -> bool:
	return (
		_mode == Mode.ORACLE
		and _second_pick.is_empty()
		and not LevelUpEntries.is_entry(choice)
		and SkillSigil.is_skill(choice)
	)


func _explanation_text() -> String:
	if not _second_pick.is_empty():
		return (
			LevelUpEntries.HEADING_EVOLVE
			if _second_pick.get("entry", "") == LevelUpEntries.KIND_EVOLVE
			else LevelUpEntries.HEADING_FUSE
		)
	match _mode:
		Mode.ORACLE:
			return "These skills come from how you fought. Take one."
		Mode.LISTENING:
			return "Working out your skills from how you have been playing…"
	return "Skill offers are unavailable. Choose one for now."


## A canned upgrade states the level it is going to; an oracle candidate has no
## level at all — it is a skill that did not exist a moment ago — so it shows its
## name and, on a second line, what its effects do and what it costs in mana.
## Its flavor is deliberately not shown (#771): the card is for choosing, and the
## flavor stays in the skill document, `SkillLedger` and the viewer. A candidate
## with nothing readable to say is its name alone.
func _choice_text(choice: Dictionary, id: String) -> String:
	if choice.has("label"):
		return String(choice["label"])
	if LevelUpEntries.is_entry(choice):
		return (
			LevelUpEntries.LABEL_EVOLVE
			if choice["entry"] == LevelUpEntries.KIND_EVOLVE
			else LevelUpEntries.LABEL_FUSE
		)
	if _mode == Mode.ORACLE and SkillOfferCards.is_upgrade(choice):
		var parents: Array = choice[ContractOfferChecks.UPGRADE_FIELD][
			ContractOfferChecks.UPGRADE_PARENTS_FIELD
		]
		var names := SkillOfferCards.parent_names(parents, SkillLedger.skills_for(player.actor_id))
		var listed := SkillReadout.listing(choice)
		return SkillOfferCards.card_text(choice, names, listed["effects"], listed["cost"])
	if _mode == Mode.ORACLE:
		# The name, then the mana cost after the separator, then the mana-free effect line.
		var listed := SkillReadout.listing(choice)
		var head := String(choice.get("name", id))
		if not String(listed["cost"]).is_empty():
			head += EffectsSummary.MANA_SEPARATOR + String(listed["cost"])
		var line := String(listed["effects"])
		return head if line.is_empty() else "%s\n%s" % [head, line]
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
	return SkillOfferCards.status_line(arena.run_level_up.pending_for(player.actor_id))


func _set_buttons_disabled(disabled: bool) -> void:
	for button: Button in _buttons.values():
		button.disabled = disabled
	if _back_button != null:
		_back_button.disabled = disabled


func _label(text: String, font_size: int) -> Label:
	var label := Label.new()
	label.text = text
	label.add_theme_font_size_override("font_size", font_size)
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	return label
