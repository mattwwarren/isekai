class_name BattleActionMenu
extends ModalFrame

## The first readable battle surface. It is deliberately an action bar rather
## than another hidden gesture: a player can see Strike, Observe, Dodge and
## Talk, click them, and open Talk to see the four social verbs by name.
##
## `Arena` owns the turn and `PlayerActor` owns the request. This class only
## presents the current decision and forwards a click/key to that same path, so
## the menu cannot create a second authority for combat.

## The infused region sits under the social row (RFC 0015 B3). The panel is one fixed
## height sized for its most buttons, so the frame never re-lays out or rebuilds.
const INFUSED_ROW_Y := 130.0
const INFUSED_ROW_HEIGHT_PX := (
	BattleInfusionButtons.LINES * BattleInfusionButtons.BUTTON_HEIGHT_PX + 2.0 * 4.0
)
## The hold row sits under the infused region (RFC 0016 B3): the toggle and its fire preview.
const HOLD_ROW_Y := INFUSED_ROW_Y + INFUSED_ROW_HEIGHT_PX + 4.0
const HOLD_ROW_HEIGHT_PX := UITokens.BUTTON_HEIGHT
## Wide enough for the main row, with a cost chip on each verb, plus the Answer button when a
## call-out is open (RFC 0018 H4): the seven buttons come to about 1021 px of the 1044 px line.
## The infused region keeps its own 844 px line (`BattleInfusionButtons.LINE_WIDTH_PX`).
const PANEL_SIZE := Vector2(1080.0, HOLD_ROW_Y + HOLD_ROW_HEIGHT_PX + 8.0)
const PANEL_MARGIN_PX := 20.0
const BUTTON_WIDTH_PX := UITokens.BUTTON_MIN_WIDTH
const BUTTON_HEIGHT_PX := UITokens.BUTTON_HEIGHT

const MAIN_ACTIONS := ["strike", "observe", "dodge", "block", "jump"]
const SOCIAL_ACTIONS := Infusion.SOCIAL_VERBS
## Not a verb (D-VERBS): spending the turn standing up a downed ally whose
## call-out is open (D-ORDER). Shown only while there is one to answer, on the
## key after the main row's last.
const ANSWER_ACTION := "answer_call_out"
## Cycles the armed infused type (RFC 0015 B3, #1012). The downed panel uses the same key
## for its payer cycle; the two panels are never shown together, and the cycle handler
## here does nothing (and does not consume the event) for a downed body, so the downed
## handler gets it.
const CYCLE_INFUSION_KEY := KEY_BRACKETRIGHT
## Toggles the hold for the next press (RFC 0016 B3). KEY_H is unused in `game/`.
const HOLD_KEY := KEY_H

var arena: Arena = null
var player: PlayerActor = null
## Touch mode supplies its own action surface and uses PlayerActor's existing
## Input poll, so this panel must not also resolve a mouse/key action.
var touch_controls_active := false

var _status: Label = null
var _main_row: HBoxContainer = null
var _social_row: HBoxContainer = null
var _infused: BattleInfusionButtons = null
var _hold_row: BattleHoldRow = null
var _social_open := false
var _buttons: Dictionary = {}
## The armed infused type and the hold flag for the next press. Cleared when the panel hides.
var _selector := InfusionSelector.new()


func _init() -> void:
	presentation = Presentation.DOCKED
	dock_margin_px = PANEL_MARGIN_PX


func _ready() -> void:
	super()
	_build()


func _process(_delta: float) -> void:
	if touch_controls_active:
		visible = false
		_social_open = false
		_selector.clear()
		return
	# An idle-protected body rejoins from here too, where there is a fight to
	# rejoin and no other screen is up (D-ORDER, #635).
	var away := (
		arena != null
		and player != null
		and player.turn_idle_protected
		and not arena.is_neutral_ground(player)
	)
	var active := (
		arena != null and player != null and (arena.turn_controller.is_combat_for(player) or away)
	)
	var level_up_paused := arena != null and arena.run_level_up.has_pending(player)
	var conversation_open := player != null and player.screens.is_conversation_screen_open()
	if (
		not active
		or level_up_paused
		or conversation_open
		or (away and player.is_other_modal_open())
	):
		visible = false
		_social_open = false
		_selector.clear()
		return
	visible = true
	refresh()


func is_talk_open() -> bool:
	return visible and _social_open


func main_actions() -> Array:
	return MAIN_ACTIONS.duplicate()


func social_actions() -> Array:
	return SOCIAL_ACTIONS.duplicate()


func refresh() -> void:
	if _status == null or arena == null or player == null:
		return
	var target := player.aimed_target_for_verb("strike")
	var target_name := "none"
	if target != null:
		target_name = StrikeAim.status_name(player, target)
	var pending := arena.turn_controller.pending_attack_count(player)
	var enabled := arena.turn_controller.is_player_turn(player)
	var intent := TurnStatus.intent_text(TurnStatus.state_for(player, enabled, pending), pending)
	var held := Infusion.held_types(player.actor_id)
	var armed := _selector.armed(held)
	_status.text = TurnStatus.battle_line(
		arena.turn_controller.turn_index, intent, target_name, armed, _selector.is_holding()
	)
	_infused.sync(held, _social_open)
	_infused.refresh_hints(player)
	_refresh_cost_chips()
	for button: Button in _buttons.values():
		button.disabled = not enabled
	var answer := _buttons.get(ANSWER_ACTION) as Button
	if answer != null:
		answer.visible = answer_target() != null
	_refresh_social_labels()
	_hold_row.refresh(player, enabled)


## The downed ally the Answer button would stand up, or null when no call-out
## is open. The authority re-checks it when asked.
func answer_target() -> PlayerActor:
	if arena == null or player == null:
		return null
	return arena.turn_controller.call_out_awaiting_answer(player)


## Writes each verb button's cost chips from `VerbCostReadout`. The bar exists only in combat,
## where the cost is charged. Answer, Talk and Back carry no chips, so `refresh` skips them.
func _refresh_cost_chips() -> void:
	for verb: String in MAIN_ACTIONS + SOCIAL_ACTIONS:
		var button := _buttons.get(verb) as Button
		if button != null:
			VerbCostChip.refresh(button, VerbCostReadout.read(player, verb))
	_infused.refresh_chips(player)


## A strike's progress is legible off the HP bar it is emptying; a social verb's
## was legible nowhere on this panel. Each social button carries the will it is
## aimed at, looked up through the same per-verb target query the status line
## above already uses — so a button that names a fraction is a button that has a
## target, and the two cannot disagree.
func _refresh_social_labels() -> void:
	for verb: String in SOCIAL_ACTIONS:
		var button := _buttons.get(verb) as Button
		if button == null:
			continue
		var target := player.aimed_target_for_verb(verb)
		if target == null:
			button.text = verb.capitalize()
			continue
		button.text = (
			"%s (%d/%d)" % [verb.capitalize(), roundi(target.will), roundi(target.will_max)]
		)


func _unhandled_input(input: InputEvent) -> void:
	if not visible:
		return
	var handled := false
	if input.is_action_pressed("talk"):
		_toggle_social()
		handled = true
	elif input is InputEventKey and (input as InputEventKey).pressed:
		var key := (input as InputEventKey).physical_keycode
		if key == KEY_ESCAPE and _social_open:
			_toggle_social(false)
			handled = true
		elif key == CYCLE_INFUSION_KEY:
			handled = _cycle_infusion(input as InputEventKey)
		elif key == HOLD_KEY:
			handled = _toggle_hold(input as InputEventKey)
		else:
			var index := key - KEY_1
			if index >= 0:
				if _social_open and index < SOCIAL_ACTIONS.size():
					_choose_key(SOCIAL_ACTIONS[index])
					handled = true
				elif not _social_open and index < MAIN_ACTIONS.size():
					_choose_key(MAIN_ACTIONS[index])
					handled = true
				elif not _social_open and index == MAIN_ACTIONS.size() and answer_target() != null:
					_choose(ANSWER_ACTION)
					handled = true
	if handled:
		get_viewport().set_input_as_handled()


## Advances the armed type. Echo is ignored, and the event is consumed only when the
## selector actually moved (the downed panel's `]` handler follows the same rule).
func _cycle_infusion(key: InputEventKey) -> bool:
	if key.echo or not InfusionRequest.can_cycle(player):
		return false
	return _selector.cycle(Infusion.held_types(player.actor_id))


## Flips the hold for the next press (H, RFC 0016 B3). Echo is ignored, and the event is
## consumed only when the toggle took effect: on the player's turn, like the Hold button.
func _toggle_hold(key: InputEventKey) -> bool:
	if key.echo or not _can_choose():
		return false
	_selector.toggle_hold()
	refresh()
	return true


## A number-key press. With a type armed and an infusable verb it goes infused; otherwise
## it is the plain press it always was.
func _choose_key(verb: String) -> void:
	var armed := ""
	if player != null:
		armed = _selector.armed(Infusion.held_types(player.actor_id))
	if armed.is_empty() or not verb in Infusion.INFUSABLE_VERBS:
		_choose(verb)
		return
	if not _can_choose():
		return
	_social_open = false
	_social_row.visible = false
	InfusionRequest.press_armed(player, verb, _selector)


func _panel_size() -> Vector2:
	return PANEL_SIZE


## The bar does not scale: touch mode hides it on a phone.
func _scales_with_viewport() -> bool:
	return false


func _build() -> void:
	_rebuild_frame()

	_status = _label("YOUR TURN", UITokens.FONT_BODY)
	_status.position = Vector2(18.0, 10.0)
	_status.size = Vector2(PANEL_SIZE.x - 36.0, 24.0)
	_status.add_theme_color_override("font_color", UITokens.INK_MUTED)
	_panel.add_child(_status)

	_main_row = HBoxContainer.new()
	_main_row.name = "MainActions"
	_main_row.position = Vector2(18.0, 42.0)
	_main_row.size = Vector2(PANEL_SIZE.x - 36.0, BUTTON_HEIGHT_PX)
	_main_row.add_theme_constant_override("separation", 8)
	_panel.add_child(_main_row)
	_add_button(_main_row, "Strike [1]", "strike")
	_add_button(_main_row, "Observe [2]", "observe")
	_add_button(_main_row, "Dodge [3]", "dodge")
	_add_button(_main_row, "Block [4]", "block")
	_add_button(_main_row, "Jump [5]", "jump")
	var answer := _add_button(_main_row, "Answer [6]", ANSWER_ACTION)
	answer.visible = false
	var talk := _add_button(_main_row, "Talk [T]", "")
	talk.pressed.connect(_toggle_social)

	_social_row = HBoxContainer.new()
	_social_row.name = "SocialActions"
	_social_row.position = Vector2(18.0, 86.0)
	_social_row.size = Vector2(PANEL_SIZE.x - 36.0, BUTTON_HEIGHT_PX)
	_social_row.add_theme_constant_override("separation", 8)
	_social_row.visible = false
	_panel.add_child(_social_row)
	for verb: String in SOCIAL_ACTIONS:
		_add_button(_social_row, verb.capitalize(), verb)
	var back := _add_button(_social_row, "Back", "")
	back.pressed.connect(_toggle_social.bind(false))

	var infused_flow := HFlowContainer.new()
	infused_flow.name = "InfusedActions"
	infused_flow.position = Vector2(18.0, INFUSED_ROW_Y)
	infused_flow.size = Vector2(BattleInfusionButtons.LINE_WIDTH_PX, INFUSED_ROW_HEIGHT_PX)
	infused_flow.add_theme_constant_override("h_separation", 8)
	infused_flow.add_theme_constant_override("v_separation", 4)
	_panel.add_child(infused_flow)
	_infused = BattleInfusionButtons.new(infused_flow, _buttons, _choose_infused)

	var hold_flow := HBoxContainer.new()
	hold_flow.name = "HoldRow"
	hold_flow.position = Vector2(18.0, HOLD_ROW_Y)
	hold_flow.size = Vector2(PANEL_SIZE.x - 36.0, HOLD_ROW_HEIGHT_PX)
	hold_flow.add_theme_constant_override("separation", 12)
	_panel.add_child(hold_flow)
	_hold_row = BattleHoldRow.new(hold_flow, _selector, refresh)


func _add_button(row: HBoxContainer, text: String, verb: String) -> Button:
	var button := Button.new()
	button.text = text
	button.custom_minimum_size = Vector2(BUTTON_WIDTH_PX, BUTTON_HEIGHT_PX)
	button.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	if not verb.is_empty():
		button.pressed.connect(_choose.bind(verb))
		_buttons[verb] = button
	row.add_child(button)
	# A verb row carries its verb's mark beside the word and its cost chips after it. Answer, Talk
	# and Back have neither, so `attach` leaves them bare. The chips go on after the mark, which
	# has already widened the left margin.
	VerbMarkButton.attach(button, verb)
	VerbCostChip.attach(button, verb)
	return button


func _toggle_social(open := true) -> void:
	if not visible:
		return
	_social_open = open
	_social_row.visible = _social_open


func _can_choose() -> bool:
	return (
		arena != null
		and player != null
		and not arena.run_level_up.has_pending(player)
		and arena.turn_controller.is_player_turn(player)
	)


## An infused press: the same resolver as a plain one, carrying the chosen type.
func _choose_infused(verb: String, damage_type: String) -> void:
	if not _can_choose():
		return
	_social_open = false
	_social_row.visible = false
	_press(verb, damage_type)


func _choose(verb: String) -> void:
	if not _can_choose():
		return
	_social_open = false
	_social_row.visible = false
	if verb == ANSWER_ACTION:
		var target := answer_target()
		if target != null:
			player.request_answer_call_out(target)
		return
	_press(verb)


## The one dispatch path for a panel press. Carries the armed hold, and consumes it (one-shot,
## R2) only when the press was actually sent.
func _press(verb: String, damage_type := "") -> void:
	if InfusionRequest.press(player, verb, damage_type, _selector.is_holding()):
		_selector.consume_hold()


func _label(text: String, font_size: int) -> Label:
	var label := Label.new()
	label.text = text
	label.add_theme_font_size_override("font_size", font_size)
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	return label
