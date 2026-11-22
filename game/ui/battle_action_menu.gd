class_name BattleActionMenu
extends ModalFrame

## The first readable battle surface. It is deliberately an action bar rather
## than another hidden gesture: a player can see Strike, Observe, Dodge and
## Talk, click them, and open Talk to see the four social verbs by name.
##
## `Arena` owns the turn and `PlayerActor` owns the request. This class only
## presents the current decision and forwards a click/key to that same path, so
## the menu cannot create a second authority for combat.
##
## The bar sizes itself from its content (#1169). Its parts are real containers
## (flow rows for the verbs, the infused buttons and the social verbs). `BattleBarLayout`
## decides the line structure and every part's rect from the buttons' widths and two
## constant text floors, and this class places them. Text never decides a button's place.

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

## The packer's items, in the order `_measure_items` builds them.
const ITEM_VERBS := 0
const ITEM_HOLD := 1
const ITEM_INFUSED := 2
const ITEM_PREVIEW := 3
const ITEM_STATUS := 4

var arena: Arena = null
var player: PlayerActor = null
## Touch mode supplies its own action surface and uses PlayerActor's existing
## Input poll, so this panel must not also resolve a mouse/key action.
var touch_controls_active := false

var _status: Label = null
var _main_row: HFlowContainer = null
var _social_row: HFlowContainer = null
var _infused_flow: HFlowContainer = null
var _infused: BattleInfusionButtons = null
var _hold_flow: HBoxContainer = null
var _hold_row: BattleHoldRow = null
var _social_open := false
var _buttons: Dictionary = {}
## The armed infused type and the hold flag for the next press. Cleared when the panel hides.
var _selector := InfusionSelector.new()
## The panel's size as the last layout set it, and the packer's single-line verdict.
var _bar_size := Vector2.ZERO
var _bar_single_line := false
## The packer's items as of the last layout. `refresh` re-lays out only when they change.
var _layout_key := ""


func _init() -> void:
	presentation = Presentation.DOCKED
	dock_margin_px = PANEL_MARGIN_PX


func _ready() -> void:
	super()
	_build()


func _process(_delta: float) -> void:
	if touch_controls_active:
		visible = false
		_set_social(false)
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
		_set_social(false)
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


## The bar's top edge in viewport pixels, read live from its placed panel (#1169). The strip
## and the pool panel take their room from it. INF before the bar has a panel.
func bar_top() -> float:
	if _panel == null:
		return INF
	return _panel.global_position.y


func refresh() -> void:
	if _status == null or arena == null or player == null:
		return
	_set_social(_social_open)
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
	var preview := _hold_row.preview()
	_hold_row.refresh(
		player, enabled, _preview_room(), func(s: String) -> float: return _text_width(preview, s)
	)
	var items := _measure_items()
	if _key_of(items) != _layout_key:
		_layout_panel()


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
	_set_social(false)
	InfusionRequest.press_armed(player, verb, _selector)


## The bar does not scale: touch mode hides it on a phone.
func _scales_with_viewport() -> bool:
	return false


## The bar sizes itself from its content, so it takes the packer's height. It is
## clamped to the viewport's height when that is short (a 64 px headless viewport).
func _clamps_to_viewport_height() -> bool:
	return true


## The panel's size: the packer's last layout, or a one-line fallback before the first one.
func _panel_size() -> Vector2:
	if _bar_size == Vector2.ZERO:
		var avail := float(_pack_spec()["avail"])
		return Vector2(avail + 2.0 * UITokens.SPACE_3, BUTTON_HEIGHT_PX + 2.0 * UITokens.SPACE_3)
	return _bar_size


## Lays the bar out from its live items before the frame places the panel. Before `_build`
## has made the parts there is nothing to lay out, and `_panel_size` falls back.
func _layout_panel() -> void:
	if _status != null:
		var items := _measure_items()
		_layout_key = _key_of(items)
		_relayout(items)
	super()


func _build() -> void:
	_rebuild_frame()

	_status = _label("YOUR TURN", UITokens.FONT_BODY)
	_status.clip_text = true
	_status.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	_status.add_theme_color_override("font_color", UITokens.INK_MUTED)
	_panel.add_child(_status)

	_main_row = _flow_row("MainActions")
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

	_social_row = _flow_row("SocialActions")
	_panel.add_child(_social_row)
	for verb: String in SOCIAL_ACTIONS:
		_add_button(_social_row, verb.capitalize(), verb)
	var back := _add_button(_social_row, "Back", "")
	back.pressed.connect(_toggle_social.bind(false))

	_infused_flow = _flow_row("InfusedActions")
	_panel.add_child(_infused_flow)
	_infused = BattleInfusionButtons.new(_infused_flow, _buttons, _choose_infused)

	_hold_flow = HBoxContainer.new()
	_hold_flow.name = "HoldRow"
	_panel.add_child(_hold_flow)
	_hold_row = BattleHoldRow.new(_hold_flow, _selector, refresh)
	_panel.add_child(_hold_row.preview())

	_set_social(false)
	_layout_panel()


## A part that wraps: the verb spacing as tokens, so the packer's prediction and the engine's
## real wrap use the same numbers.
func _flow_row(row_name: String) -> HFlowContainer:
	var row := HFlowContainer.new()
	row.name = row_name
	row.add_theme_constant_override("h_separation", UITokens.SPACE_2)
	row.add_theme_constant_override("v_separation", UITokens.SPACE_1)
	return row


func _add_button(row: Container, text: String, verb: String) -> Button:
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
	_set_social(open)


## The one switch between the main row and the social row. Both rows are null-safe until
## `_build` has made them.
func _set_social(open: bool) -> void:
	_social_open = open
	if _main_row == null or _social_row == null:
		return
	_social_row.visible = open
	_main_row.visible = not open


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
	_set_social(false)
	_press(verb, damage_type)


func _choose(verb: String) -> void:
	if not _can_choose():
		return
	_set_social(false)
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


## The packer's items, measured from the live parts. Widths come from each part's minimum
## size, the preview's and status's from their font. The two text floors are measured from
## constant sample strings, so the structure never reads live text.
func _measure_items() -> Array:
	var verbs := _social_row if _social_open else _main_row
	var verb_widths := _row_widths(verbs)
	var infused_widths := _row_widths(_infused_flow)
	var preview := _hold_row.preview()
	var preview_w := minf(_text_width(preview, preview.text), _preview_room())
	var preview_floor := _preview_floor()
	var status_floor := _status_floor()
	var hold_w := _hold_flow.get_combined_minimum_size().x
	return [
		{
			"w": BattleBarLayout.natural_width(verb_widths, UITokens.SPACE_2),
			"h": BUTTON_HEIGHT_PX,
			"hidden": verb_widths.is_empty(),
			"widths": verb_widths,
		},
		{
			"w": hold_w,
			"h": BUTTON_HEIGHT_PX,
			"lead": true,
		},
		{
			"w": BattleBarLayout.natural_width(infused_widths, UITokens.SPACE_2),
			"h": BUTTON_HEIGHT_PX,
			"hidden": infused_widths.is_empty(),
			"widths": infused_widths,
		},
		{
			"w": preview_w,
			"h": _text_height(preview),
			"hidden": not preview.visible,
			"trail": true,
			"floor": preview_floor,
		},
		{
			"w": 0.0,
			"h": _text_height(_status),
			"trail": true,
			"floor": status_floor,
		},
	]


## The packer's spec for the bar's content: the viewport less the margins and the padding.
func _pack_spec() -> Dictionary:
	return {
		"avail": maxf(size.x - 2.0 * dock_margin_px - 2.0 * UITokens.SPACE_3, BUTTON_WIDTH_PX),
		"gap_x": float(UITokens.SPACE_2),
		"gap_y": float(UITokens.SPACE_2),
		"flow_y": float(UITokens.SPACE_1),
		"trail_gap": float(UITokens.SPACE_3),
	}


## Runs the packer and places every part. Never calls `_layout_panel`: it is the leaf.
func _relayout(items: Array) -> void:
	var spec := _pack_spec()
	var packed := BattleBarLayout.pack(items, spec)
	var rects: Array = packed["rects"]
	var content := packed["size"] as Vector2
	_bar_size = Vector2(
		float(spec["avail"]) + 2.0 * UITokens.SPACE_3, content.y + 2.0 * UITokens.SPACE_3
	)
	_bar_single_line = bool(packed["single_line"])
	var origin := Vector2.ONE * UITokens.SPACE_3
	# Both verb rows take the one verbs rect; only the open one is visible.
	_place(_main_row, rects[ITEM_VERBS], origin)
	_place(_social_row, rects[ITEM_VERBS], origin)
	_place(_hold_flow, rects[ITEM_HOLD], origin)
	_place(_infused_flow, rects[ITEM_INFUSED], origin)
	_place(_hold_row.preview(), rects[ITEM_PREVIEW], origin)
	_place(_status, rects[ITEM_STATUS], origin)


func _place(node: Control, rect: Rect2, origin: Vector2) -> void:
	node.position = origin + rect.position
	node.size = rect.size


## The layout's identity: the viewport width and every item except the status's width, which
## is never a layout input. A change of any other value re-lays the bar out on `refresh`.
func _key_of(items: Array) -> String:
	var parts := PackedStringArray(["%s" % size.x])
	for index in items.size():
		var item: Dictionary = (items[index] as Dictionary).duplicate()
		if index == ITEM_STATUS:
			item.erase("w")
		parts.append(str(item))
	return "|".join(parts)


## The widths of a row's visible children, as their minimum sizes.
func _row_widths(row: Container) -> Array:
	var widths: Array = []
	for child: Node in row.get_children():
		var control := child as Control
		if control != null and control.visible:
			widths.append(control.get_combined_minimum_size().x)
	return widths


## The preview's width cap. #1172: the preview is not the last trail item, so the packer would
## give it `w` before the status. A long reason would then squeeze the status (#1174 order: the
## target clips last) instead of clipping itself. Cap `w` at what is left beside Hold and the
## status's floor (exact when Hold leads the preview's line); only `w` moves, never a height or
## the structure. It reads no live text, so #1190 fits the preview line to it with no cycle.
func _preview_room() -> float:
	var hold_w := _hold_flow.get_combined_minimum_size().x
	var room := float(_pack_spec()["avail"]) - hold_w - 2.0 * UITokens.SPACE_3 - _status_floor()
	return maxf(_preview_floor(), room)


## The preview's text floor: "fires: none", a constant sample string.
func _preview_floor() -> float:
	return _text_width(_hold_row.preview(), FirePreview.line({}, false))


## The status's text floor, from a constant sample line.
func _status_floor() -> float:
	return _text_width(
		_status, TurnStatus.battle_line(10, TurnStatus.INTENT_INCOMING % 1, "Enemy", "", false)
	)


## The width `text` takes on `label`, in the label's own font and size.
func _text_width(label: Label, text: String) -> float:
	var font := label.get_theme_font("font")
	var font_size := label.get_theme_font_size("font_size")
	return font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x


## One line's height in the label's own font and size, independent of its text.
func _text_height(label: Label) -> float:
	var font := label.get_theme_font("font")
	return font.get_height(label.get_theme_font_size("font_size"))


func _label(text: String, font_size: int) -> Label:
	var label := Label.new()
	label.text = text
	label.add_theme_font_size_override("font_size", font_size)
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	return label
