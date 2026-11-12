class_name DownedPanel
extends Control

## The downed body's five answers, on screen (D-DOWNED): struggle, aggress,
## escape and call out, each labelled with what it costs the payer the body has
## chosen — its ceiling, a skill's proficiency or a scar (D-SACRIFICE) — and let
## go, which costs nothing and dies keeping the skill the row names (D-DEATH).
##
## Shaped like `BattleActionMenu` and for the same reason: the authority owns the
## decision and `PlayerActor.request_downed_action` owns the request, so this
## class only presents the choice and forwards a click or a number key to that
## one path (D-INPUT). It carries no rule of its own — an option the chosen payer
## cannot cover is drawn disabled so the player can see why, but the authority is
## what refuses it.
##
## The payer is picked from one flat row above the options: the ceiling (the
## default), a scar, then each skill the body holds, in the ledger's order.
## Choosing a skill names that skill; nothing here picks one for the body.
## While the keep row is hidden, the same row names what let go keeps: a skill
## keeps that skill, and the ceiling or a scar keeps nothing. A skill worn to
## zero is on the row because it can still be kept; parked on it, the four paid
## options grey out, since it pays for nothing.
##
## The keep row (D-KEEP, RFC 0011 B1b) shows once the body holds more
## than one slot or a buy is on offer, between the payer row and the options,
## and is then the only source of the let-go list: each skill toggles, in click
## order, and the buy toggle asks for one more. Its rules are `DownedKeepRow`'s;
## let go is drawn disabled, and sends nothing, while the authority would refuse
## the keep. Hidden, the panel is exactly as it was.
##
## Gated on `is_downed`, not on combat: a body can be downed outside a fight, and
## a downed body is never "in combat" anyway, since it is not targetable.
##
## The source row also answers one keyboard key (D-INPUT, #352): it cycles the
## selected payer through `source_entries()`, one entry per press, wrapping back
## to the ceiling, so a keyboard-only player can reach a scar or a skill without
## a click or a touch tap.
##
## The result line under the options names the last action (RFC 0015 D3, #988).
## It reads the replicated `DownedResultComponent` state, never a local timer, so
## authority and client show the same text (D-AUTH). It carries no rule of its own.

## Grown from 680x142/122 (#360) to fit each option's chance alongside its
## cost without clipping, still inside the smallest supported viewport
## (1152x648, Android/touch included): `PANEL_SIZE.x + 2*PANEL_MARGIN_PX <=
## 1152`. `test_every_option_buttons_minimum_size_fits_its_configured_width` is
## the actual gate; these are a reasoned starting point, not a measured one.
const PANEL_SIZE := Vector2(1018.0, 158.0)
const PANEL_MARGIN_PX := 20.0
const PANEL_COLOR := Color(0.1, 0.04, 0.05, 0.94)
const STATUS_COLOR := Color(0.92, 0.72, 0.72, 1.0)
const BUTTON_WIDTH_PX := 190.0
const BUTTON_HEIGHT_PX := 38.0
## Smaller than the panel's other text so the longest label (name, index, cost
## and chance together) still fits `BUTTON_WIDTH_PX` (#360).
const OPTION_BUTTON_FONT_SIZE_PX := 13
const SOURCE_BUTTON_WIDTH_PX := 96.0
const SOURCE_BUTTON_HEIGHT_PX := 30.0
const ROW_SEPARATION_PX := 8
## `]` collides with no built-in `ui_*` action, unlike `KEY_TAB`, which
## `ui_focus_next` would consume at the Control-focus layer before
## `_unhandled_input` ever saw it once a panel Button holds focus.
const CYCLE_SOURCE_KEY := KEY_BRACKETRIGHT
## `[` names the payer row's skill on the keep row and `\` toggles the buy
## (D-INPUT, #352); like `]`, neither is a built-in `ui_*` action.
const KEEP_KEY := KEY_BRACKETLEFT
const BUY_KEY := KEY_BACKSLASH
const OPTIONS_ROW_Y_PX := 86.0
## The keep row's status label and row, between the payer row (ending at y 72)
## and the options, which move down by `KEEP_ROW_EXTRA_PX` only while it shows.
## The label's height is explicit: a default one would overlap the row.
const KEEP_STATUS_Y_PX := 76.0
const KEEP_STATUS_HEIGHT_PX := 20.0
const KEEP_ROW_Y_PX := 98.0
const KEEP_BUTTON_HEIGHT_PX := 30.0
const KEEP_ROW_EXTRA_PX := 52.0
## The last action's result line, always reserved under the options row (#988),
## so the panel never jumps when it appears. It moves with the options while the
## keep row is shown.
const RESULT_Y_PX := 128.0
const RESULT_HEIGHT_PX := 20.0
const KEEP_BUTTON_WIDTH_PX := 110.0
const BUY_BUTTON_WIDTH_PX := 230.0
## Plain UI copy (D-CARD); the buy's tooltip is `RunSlots.PRICE_LINE`.
const BUY_TOGGLE_LABEL := "Keep one more: %d proficiency"
const KEEP_ORDER_LABEL := "%d. %s"

var player: PlayerActor = null
## Touch mode draws its own five downed buttons, so this panel must not also
## resolve a click or a key.
var touch_controls_active := false

var _status: Label = null
var _result: Label = null
var _panel: ColorRect = null
var _buttons: Dictionary = {}
var _source_row: HBoxContainer = null
var _source_group := ButtonGroup.new()
## Parallel to `_source_entries`: a skill's id is not a key, since one named
## "scar" would overwrite the real scar's button.
var _source_buttons: Array[Button] = []
var _source_entries: Array[Dictionary] = []
var _selected_source := ContractLinkChecks.PAID_WITH_DEFAULT
var _selected_skill_id := ""
var _options_row: HBoxContainer = null
var _keep := DownedKeepRow.new()
var _keep_status: Label = null
var _keep_row: HBoxContainer = null
## Parallel to `_keep_entries`, as `_source_buttons` is to `_source_entries`.
var _keep_buttons: Array[Button] = []
var _keep_entries: Array[Dictionary] = []
var _keep_extra := 0.0


func _ready() -> void:
	visible = false
	mouse_filter = Control.MOUSE_FILTER_STOP
	_fit_viewport()
	var viewport := get_viewport()
	if viewport != null:
		viewport.size_changed.connect(_fit_viewport)
	_build()


func _process(_delta: float) -> void:
	if (
		touch_controls_active
		or player == null
		or not player.is_downed
		or player.is_dead
		or player.is_game_over
	):
		visible = false
		# Every downing starts on the ceiling, the default payer, naming nothing.
		_select_entry(DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_DEFAULT))
		_keep.reset()
		return
	visible = true
	refresh()


func is_open() -> bool:
	return visible


func button_for(option: String) -> Button:
	return _buttons.get(option) as Button


func source_button_for(entry: Dictionary) -> Button:
	var index := _source_entries.find(entry)
	if index < 0:
		return null
	return _source_buttons[index]


func source_entries() -> Array[Dictionary]:
	return _source_entries.duplicate(true)


func keep_button_for(entry: Dictionary) -> Button:
	var index := _keep_entries.find(entry)
	if index < 0:
		return null
	return _keep_buttons[index]


## The result line as drawn: "" until an action lands, and after a new downing.
func result_text() -> String:
	return _result.text if _result != null else ""


func keep_entries() -> Array[Dictionary]:
	return _keep_entries.duplicate(true)


func refresh() -> void:
	if _status == null or player == null:
		return
	var entries := DownedResolver.source_entries(player.keepable_skill_ids())
	if entries != _source_entries:
		_rebuild_sources(entries)
	if not entries.has(_selected_entry()):
		_select_entry(DownedResolver.entry_for(ContractLinkChecks.PAID_WITH_DEFAULT))
	_refresh_keep()
	_result.text = DownedResult.line(DownedResultComponent.current(player))
	var params := player.downed_panel_params
	var skill_available := player.can_sacrifice_skill(_selected_skill_id)
	var scar_available := player.can_sacrifice_scar()
	# Greyed, never hidden, so every number key keeps its option (D-INPUT).
	var downer_open := GameOverFlow.living_downer(player) != null
	_status.text = (
		"DOWNED  •  ceiling %d  •  paying with %s  •  %s"
		% [
			roundi(player.hp_max),
			_entry_label(_selected_entry()),
			_break_odds_label(params),
		]
	)
	for index: int in DownedResolver.OPTIONS.size():
		var option: String = DownedResolver.OPTIONS[index]
		var button := button_for(option)
		if option == DownedResolver.LET_GO:
			button.text = "%s [%d]" % [_label_for(option), index + 1]
			button.disabled = not _keep.can_let_go()
			continue
		var cost := DownedResolver.cost_for_source(option, _selected_source, params)
		button.text = (
			"%s [%d] %s %s"
			% [_label_for(option), index + 1, _price_label(cost), _chance_label(option)]
		)
		button.disabled = not DownedResolver.can_afford_source(
			option,
			_selected_source,
			player.hp_max,
			params,
			skill_available,
			scar_available,
			downer_open
		)
	for entry: Dictionary in _source_entries:
		var source_button := source_button_for(entry)
		source_button.text = _entry_label(entry)
		source_button.set_pressed_no_signal(entry == _selected_entry())


func _unhandled_input(input: InputEvent) -> void:
	if not visible or not input is InputEventKey:
		return
	var key := input as InputEventKey
	if not key.pressed or key.echo:
		return
	if key.physical_keycode == CYCLE_SOURCE_KEY:
		_cycle_source()
		get_viewport().set_input_as_handled()
		return
	if key.physical_keycode == KEEP_KEY or key.physical_keycode == BUY_KEY:
		_keep.sync_for(player)
		if key.physical_keycode == KEEP_KEY:
			_keep.toggle_skill(_selected_skill_id)
		else:
			_keep.toggle_buy()
		get_viewport().set_input_as_handled()
		return
	var index := key.physical_keycode - KEY_1
	if index < 0 or index >= DownedResolver.OPTIONS.size():
		return
	_choose(DownedResolver.OPTIONS[index])
	get_viewport().set_input_as_handled()


func _fit_viewport() -> void:
	position = Vector2.ZERO
	size = get_viewport_rect().size
	if _panel != null:
		_panel.position = _panel_position()


func _panel_position() -> Vector2:
	return Vector2(
		maxf(PANEL_MARGIN_PX, (size.x - PANEL_SIZE.x) * 0.5),
		maxf(PANEL_MARGIN_PX, size.y - PANEL_SIZE.y - _keep_extra - PANEL_MARGIN_PX)
	)


func _build() -> void:
	_panel = ColorRect.new()
	_panel.name = "Panel"
	_panel.color = PANEL_COLOR
	_panel.size = PANEL_SIZE
	_panel.mouse_filter = Control.MOUSE_FILTER_STOP
	_panel.position = _panel_position()
	add_child(_panel)

	_status = Label.new()
	_status.text = "DOWNED"
	_status.add_theme_font_size_override("font_size", 14)
	_status.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_status.position = Vector2(18.0, 10.0)
	_status.size = Vector2(PANEL_SIZE.x - 36.0, 24.0)
	_status.add_theme_color_override("font_color", STATUS_COLOR)
	_panel.add_child(_status)

	_source_row = HBoxContainer.new()
	_source_row.name = "Sources"
	_source_row.position = Vector2(18.0, 42.0)
	_source_row.size = Vector2(PANEL_SIZE.x - 36.0, SOURCE_BUTTON_HEIGHT_PX)
	_source_row.add_theme_constant_override("separation", ROW_SEPARATION_PX)
	_panel.add_child(_source_row)

	_result = Label.new()
	_result.name = "Result"
	_result.add_theme_font_size_override("font_size", OPTION_BUTTON_FONT_SIZE_PX)
	_result.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	_result.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_result.clip_text = true
	_result.add_theme_color_override("font_color", STATUS_COLOR)
	_panel.add_child(_result)
	# Sized after the tree, as the keep status is: a default label's minimum
	# height would hold it above the explicit one.
	_result.position = Vector2(18.0, RESULT_Y_PX)
	_result.size = Vector2(PANEL_SIZE.x - 36.0, RESULT_HEIGHT_PX)

	_keep_status = Label.new()
	_keep_status.name = "KeepStatus"
	_keep_status.visible = false
	_keep_status.add_theme_font_size_override("font_size", OPTION_BUTTON_FONT_SIZE_PX)
	_keep_status.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	_keep_status.add_theme_color_override("font_color", STATUS_COLOR)
	_panel.add_child(_keep_status)
	# Sized once in the tree: out of it, the label's minimum height is the
	# default font's, which would hold it above the explicit height.
	_keep_status.position = Vector2(18.0, KEEP_STATUS_Y_PX)
	_keep_status.size = Vector2(PANEL_SIZE.x - 36.0, KEEP_STATUS_HEIGHT_PX)

	_keep_row = HBoxContainer.new()
	_keep_row.name = "Keep"
	_keep_row.visible = false
	_keep_row.position = Vector2(18.0, KEEP_ROW_Y_PX)
	_keep_row.size = Vector2(PANEL_SIZE.x - 36.0, KEEP_BUTTON_HEIGHT_PX)
	_keep_row.add_theme_constant_override("separation", ROW_SEPARATION_PX)
	_panel.add_child(_keep_row)

	_options_row = HBoxContainer.new()
	_options_row.name = "Options"
	_options_row.position = Vector2(18.0, OPTIONS_ROW_Y_PX)
	_options_row.size = Vector2(PANEL_SIZE.x - 36.0, BUTTON_HEIGHT_PX)
	_options_row.add_theme_constant_override("separation", ROW_SEPARATION_PX)
	_panel.add_child(_options_row)
	for option: String in DownedResolver.OPTIONS:
		var button := Button.new()
		button.text = _label_for(option)
		button.custom_minimum_size = Vector2(BUTTON_WIDTH_PX, BUTTON_HEIGHT_PX)
		button.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
		button.add_theme_font_size_override("font_size", OPTION_BUTTON_FONT_SIZE_PX)
		button.pressed.connect(_choose.bind(option))
		_buttons[option] = button
		_options_row.add_child(button)


## Rebuilt only when the list's membership changes — a skill granted, or one
## sacrificed to zero — so a click in flight is not lost to a per-frame rebuild.
## Buttons narrow to keep a long skill list inside the panel.
func _rebuild_sources(entries: Array[Dictionary]) -> void:
	for child: Node in _source_row.get_children():
		_source_row.remove_child(child)
		child.queue_free()
	_source_buttons.clear()
	_source_entries = entries.duplicate(true)
	var room := PANEL_SIZE.x - 36.0 - float(ROW_SEPARATION_PX * (entries.size() - 1))
	var width := minf(SOURCE_BUTTON_WIDTH_PX, room / float(entries.size()))
	for entry: Dictionary in entries:
		var button := Button.new()
		button.toggle_mode = true
		button.button_group = _source_group
		button.clip_text = true
		button.custom_minimum_size = Vector2(width, SOURCE_BUTTON_HEIGHT_PX)
		button.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
		button.pressed.connect(_select_entry.bind(entry))
		_source_buttons.append(button)
		_source_row.add_child(button)


## Syncs the keep row and lays the panel out around it: the label and row show,
## and the options and the panel move by `KEEP_ROW_EXTRA_PX`, only while it is
## shown, so a hidden row leaves every number as it was.
func _refresh_keep() -> void:
	_keep.sync_for(player)
	var entries := _keep.entries()
	if entries != _keep_entries:
		_rebuild_keep(entries)
	var shown := _keep.shown()
	_keep_status.visible = shown
	_keep_row.visible = shown
	_keep_extra = KEEP_ROW_EXTRA_PX if shown else 0.0
	_panel.size.y = PANEL_SIZE.y + _keep_extra
	_options_row.position.y = OPTIONS_ROW_Y_PX + _keep_extra
	_result.position.y = RESULT_Y_PX + _keep_extra
	_panel.position = _panel_position()
	_keep_status.text = _keep.status_line()
	for index: int in _keep_entries.size():
		var entry := _keep_entries[index]
		var button := _keep_buttons[index]
		button.text = _keep_label(entry)
		button.set_pressed_no_signal(_keep.is_on(entry))
		if entry == DownedKeepRow.buy_entry():
			button.tooltip_text = RunSlots.PRICE_LINE % _keep.price()


## Rebuilt only when the entries change, like `_rebuild_sources`, and narrowed
## the same way, since the ledger is uncapped: the buy button keeps its width
## and the skill buttons share what is left.
func _rebuild_keep(entries: Array[Dictionary]) -> void:
	for child: Node in _keep_row.get_children():
		_keep_row.remove_child(child)
		child.queue_free()
	_keep_buttons.clear()
	_keep_entries = entries.duplicate(true)
	var buy := DownedKeepRow.buy_entry()
	var skills := entries.size() - (1 if entries.has(buy) else 0)
	var room := PANEL_SIZE.x - 36.0 - float(ROW_SEPARATION_PX * maxi(0, entries.size() - 1))
	if entries.has(buy):
		room -= BUY_BUTTON_WIDTH_PX
	var width := minf(KEEP_BUTTON_WIDTH_PX, room / float(maxi(1, skills)))
	for entry: Dictionary in entries:
		var button := Button.new()
		button.toggle_mode = true
		button.clip_text = entry != buy
		button.custom_minimum_size = Vector2(
			BUY_BUTTON_WIDTH_PX if entry == buy else width, KEEP_BUTTON_HEIGHT_PX
		)
		button.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
		button.add_theme_font_size_override("font_size", OPTION_BUTTON_FONT_SIZE_PX)
		button.pressed.connect(_toggle_keep.bind(entry))
		_keep_buttons.append(button)
		_keep_row.add_child(button)


func _toggle_keep(entry: Dictionary) -> void:
	_keep.sync_for(player)
	_keep.toggle(entry)
	refresh()


func _keep_label(entry: Dictionary) -> String:
	if entry == DownedKeepRow.buy_entry():
		return BUY_TOGGLE_LABEL % roundi(_keep.price())
	var order := _keep.order_of(entry)
	var skill_name := _keep.name_of(entry)
	return skill_name if order == 0 else KEEP_ORDER_LABEL % [order, skill_name]


func _select_entry(entry: Dictionary) -> void:
	_selected_source = DownedResolver.source_of_entry(entry)
	_selected_skill_id = DownedResolver.skill_id_of_entry(entry)


func _selected_entry() -> Dictionary:
	return DownedResolver.entry_for(_selected_source, _selected_skill_id)


func _cycle_source() -> void:
	if _source_entries.is_empty():
		return
	var index := _source_entries.find(_selected_entry())
	if index < 0:
		index = 0
	_select_entry(_source_entries[(index + 1) % _source_entries.size()])


func _choose(option: String) -> void:
	if player == null:
		return
	# The authority refuses an unacceptable keep silently; refusing it here too
	# keeps the number key from sending what the disabled button would not.
	_keep.sync_for(player)
	if option == DownedResolver.LET_GO and not _keep.can_let_go():
		return
	player.request_downed_action(
		option,
		_selected_source,
		_selected_skill_id,
		_keep.list_for(option, _selected_skill_id),
		_keep.bought_for(option)
	)


func _price_label(cost: float) -> String:
	if _selected_source == ContractLinkChecks.PAID_WITH_SCAR:
		return "scar"
	return "−%d" % roundi(cost)


## The odds `DownedResolver.chance_for` actually resolves this option against
## (#360), so the ratchet's lowered struggle chance is visible where the player
## chooses, not only in the roll. Call out never rolls (D-EMBER), so it shows
## "ember" instead of a percentage that would misrepresent it as one.
func _chance_label(option: String) -> String:
	if option == DownedResolver.CALL_OUT:
		return "ember"
	var ordinal := maxi(1, player.downing_ordinal)
	return (
		"%d%%"
		% roundi(DownedResolver.chance_for(option, player.downed_panel_params, ordinal) * 100.0)
	)


## The odds a downing's own will cost would resolve to if it ever emptied
## this body's will (D-RATCHET, #376), shown beside every paid option's own
## odds since the panel is the one place all of a downed body's odds live.
## Hijack's share comes straight off the tunable; death is whatever share of
## the roll is left.
func _break_odds_label(params: DownedPanelParams) -> String:
	var hijack_pct := roundi(DownedResolver.hijack_chance_for(params) * 100.0)
	return "will break: %d%% death / %d%% hijack" % [100 - hijack_pct, hijack_pct]


func _entry_label(entry: Dictionary) -> String:
	match DownedResolver.source_of_entry(entry):
		ContractLinkChecks.PAID_WITH_DEFAULT:
			return "Ceiling"
		ContractLinkChecks.PAID_WITH_SCAR:
			return "Scar"
	var skill_id := DownedResolver.skill_id_of_entry(entry)
	var owned := SkillLedger.skills_for(player.actor_id)
	var skill_name := DownedKeepRow.name_for(owned, skill_id)
	for skill: Dictionary in owned:
		if String(skill.get("id", "")) == skill_id:
			return "%s %d" % [skill_name, roundi(float(skill["proficiency"]))]
	return skill_id


static func _label_for(option: String) -> String:
	return option.replace("_", " ").capitalize()
