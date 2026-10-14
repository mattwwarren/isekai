class_name BattleActionMenu
extends Control

## The first readable battle surface. It is deliberately an action bar rather
## than another hidden gesture: a player can see Strike, Observe, Dodge and
## Talk, click them, and open Talk to see the four social verbs by name.
##
## `Arena` owns the turn and `PlayerActor` owns the request. This class only
## presents the current decision and forwards a click/key to that same path, so
## the menu cannot create a second authority for combat.

## Wide enough for the main row plus the Answer button when a call-out is open.
const PANEL_SIZE := Vector2(880.0, 132.0)
const PANEL_MARGIN_PX := 20.0
const PANEL_COLOR := Color(0.06, 0.07, 0.1, 0.94)
const STATUS_COLOR := Color(0.78, 0.82, 0.9, 1.0)
const BUTTON_WIDTH_PX := 110.0
const BUTTON_HEIGHT_PX := 38.0

const MAIN_ACTIONS := ["strike", "observe", "dodge", "block", "jump"]
const SOCIAL_ACTIONS := ["persuade", "intimidate", "deceive", "soothe"]
## Not a verb (D-VERBS): spending the turn standing up a downed ally whose
## call-out is open (D-ORDER). Shown only while there is one to answer, on the
## key after the main row's last.
const ANSWER_ACTION := "answer_call_out"

var arena: Arena = null
var player: PlayerActor = null
## Touch mode supplies its own action surface and uses PlayerActor's existing
## Input poll, so this panel must not also resolve a mouse/key action.
var touch_controls_active := false

var _panel: ColorRect = null
var _status: Label = null
var _main_row: HBoxContainer = null
var _social_row: HBoxContainer = null
var _social_open := false
var _buttons: Dictionary = {}


func _ready() -> void:
	visible = false
	mouse_filter = Control.MOUSE_FILTER_STOP
	_fit_viewport()
	var viewport := get_viewport()
	if viewport != null:
		viewport.size_changed.connect(_fit_viewport)
	_build()


func _process(_delta: float) -> void:
	if touch_controls_active:
		visible = false
		_social_open = false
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
		return
	visible = true
	refresh()


func is_open() -> bool:
	return visible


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
		target_name = target.actor_id
	var pending := arena.turn_controller.pending_attack_count(player)
	var enabled := arena.turn_controller.is_player_turn(player)
	var intent := "ENEMY RESPONSE — wait"
	if player.turn_idle_protected:
		intent = "AWAY — act to rejoin"
	elif enabled:
		if pending > 0:
			intent = "INCOMING STRIKE ×%d — answer the tell" % pending
		else:
			intent = "YOUR TURN — choose an action"
	_status.text = (
		"TURN %d  •  %s  •  target: %s" % [arena.turn_controller.turn_index, intent, target_name]
	)
	for button: Button in _buttons.values():
		button.disabled = not enabled
	var answer := _buttons.get(ANSWER_ACTION) as Button
	if answer != null:
		answer.visible = answer_target() != null
	_refresh_social_labels()


## The downed ally the Answer button would stand up, or null when no call-out
## is open. The authority re-checks it when asked.
func answer_target() -> PlayerActor:
	if arena == null or player == null:
		return null
	return arena.turn_controller.call_out_awaiting_answer(player)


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
		else:
			var index := key - KEY_1
			if index >= 0:
				if _social_open and index < SOCIAL_ACTIONS.size():
					_choose(SOCIAL_ACTIONS[index])
					handled = true
				elif not _social_open and index < MAIN_ACTIONS.size():
					_choose(MAIN_ACTIONS[index])
					handled = true
				elif not _social_open and index == MAIN_ACTIONS.size() and answer_target() != null:
					_choose(ANSWER_ACTION)
					handled = true
	if handled:
		get_viewport().set_input_as_handled()


func _fit_viewport() -> void:
	position = Vector2.ZERO
	size = get_viewport_rect().size
	if _panel != null:
		_panel.position = Vector2(
			maxf(PANEL_MARGIN_PX, (size.x - PANEL_SIZE.x) * 0.5),
			maxf(PANEL_MARGIN_PX, size.y - PANEL_SIZE.y - PANEL_MARGIN_PX)
		)


func _build() -> void:
	_panel = ColorRect.new()
	_panel.name = "Panel"
	_panel.color = PANEL_COLOR
	_panel.size = PANEL_SIZE
	_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	_panel.position = Vector2(
		maxf(PANEL_MARGIN_PX, (size.x - PANEL_SIZE.x) * 0.5),
		maxf(PANEL_MARGIN_PX, size.y - PANEL_SIZE.y - PANEL_MARGIN_PX)
	)
	add_child(_panel)

	_status = _label("YOUR TURN", 14)
	_status.position = Vector2(18.0, 10.0)
	_status.size = Vector2(PANEL_SIZE.x - 36.0, 24.0)
	_status.add_theme_color_override("font_color", STATUS_COLOR)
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


func _add_button(row: HBoxContainer, text: String, verb: String) -> Button:
	var button := Button.new()
	button.text = text
	button.custom_minimum_size = Vector2(BUTTON_WIDTH_PX, BUTTON_HEIGHT_PX)
	button.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	if not verb.is_empty():
		button.pressed.connect(_choose.bind(verb))
		_buttons[verb] = button
	row.add_child(button)
	return button


func _toggle_social(open := true) -> void:
	if not visible:
		return
	_social_open = open
	_social_row.visible = _social_open


func _choose(verb: String) -> void:
	if (
		arena == null
		or player == null
		or arena.run_level_up.has_pending(player)
		or not arena.turn_controller.is_player_turn(player)
	):
		return
	_social_open = false
	_social_row.visible = false
	if verb == ANSWER_ACTION:
		var target := answer_target()
		if target != null:
			player.request_answer_call_out(target)
		return
	player.request_battle_action(verb)


func _label(text: String, font_size: int) -> Label:
	var label := Label.new()
	label.text = text
	label.add_theme_font_size_override("font_size", font_size)
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	return label
