class_name DownedPanel
extends Control

## The downed body's four answers, on screen (D-DOWNED): struggle, aggress,
## escape and call out, each labelled with what it takes off the ceiling.
##
## Shaped like `BattleActionMenu` and for the same reason: the authority owns the
## decision and `PlayerActor.request_downed_action` owns the request, so this
## class only presents the choice and forwards a click or a number key to that
## one path (D-INPUT). It carries no rule of its own — an option the ceiling
## cannot cover is drawn disabled so the player can see why, but the authority is
## what refuses it.
##
## Gated on `is_downed`, not on combat: a body can be downed outside a fight, and
## a downed body is never "in combat" anyway, since it is not targetable.

const PANEL_SIZE := Vector2(560.0, 104.0)
const PANEL_MARGIN_PX := 20.0
const PANEL_COLOR := Color(0.1, 0.04, 0.05, 0.94)
const STATUS_COLOR := Color(0.92, 0.72, 0.72, 1.0)
const BUTTON_WIDTH_PX := 126.0
const BUTTON_HEIGHT_PX := 38.0

var player: PlayerActor = null
## Touch mode draws its own four downed buttons, so this panel must not also
## resolve a click or a key.
var touch_controls_active := false

var _status: Label = null
var _panel: ColorRect = null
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
	if (
		touch_controls_active
		or player == null
		or not player.is_downed
		or player.is_dead
		or player.is_game_over
	):
		visible = false
		return
	visible = true
	refresh()


func is_open() -> bool:
	return visible


func button_for(option: String) -> Button:
	return _buttons.get(option) as Button


func refresh() -> void:
	if _status == null or player == null:
		return
	var params := player.downed_panel_params
	_status.text = "DOWNED  •  ceiling %d  •  every answer spends it" % roundi(player.hp_max)
	for index: int in DownedResolver.OPTIONS.size():
		var option: String = DownedResolver.OPTIONS[index]
		var button := button_for(option)
		var cost := DownedResolver.cost_for(option, params)
		button.text = "%s [%d] −%d" % [_label_for(option), index + 1, roundi(cost)]
		button.disabled = not DownedResolver.can_afford(option, player.hp_max, params)


func _unhandled_input(input: InputEvent) -> void:
	if not visible or not input is InputEventKey:
		return
	var key := input as InputEventKey
	if not key.pressed or key.echo:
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
		maxf(PANEL_MARGIN_PX, size.y - PANEL_SIZE.y - PANEL_MARGIN_PX)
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

	var row := HBoxContainer.new()
	row.name = "Options"
	row.position = Vector2(18.0, 46.0)
	row.size = Vector2(PANEL_SIZE.x - 36.0, BUTTON_HEIGHT_PX)
	row.add_theme_constant_override("separation", 8)
	_panel.add_child(row)
	for option: String in DownedResolver.OPTIONS:
		var button := Button.new()
		button.text = _label_for(option)
		button.custom_minimum_size = Vector2(BUTTON_WIDTH_PX, BUTTON_HEIGHT_PX)
		button.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
		button.pressed.connect(_choose.bind(option))
		_buttons[option] = button
		row.add_child(button)


func _choose(option: String) -> void:
	if player == null:
		return
	player.request_downed_action(option)


static func _label_for(option: String) -> String:
	return option.replace("_", " ").capitalize()
