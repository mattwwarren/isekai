class_name PoolPanel
extends Control

## The local player's pool panel (RFC 0018 H1, #1082): HP, will, mana and body as
## labelled bars in their hues, with current and maximum as integers. A mana or
## body pool past empty shows its deficit and a named red line under its row.
##
## Local body only (D-SELF): attached by `PlayerLocalSurfaces` and never to a
## replicated copy, so one player's numbers never reach another screen. It only
## reads the already-replicated pool fields (D-AUTH) and never writes one.
##
## Polled every frame, the repo convention for pools (no pool emits a signal).
## Tree order runs this `_process` before the actor's, so a pool that changed in
## a physics tick or by replication shows on that same frame.
##
## The status strip (RFC 0018 H2, #1085) is the panel's last row: one entry per
## state the body is in, hidden and adding no height when there is none. The fit
## height counts the strip at its tallest, so the box never leaves the screen.
##
## This Control is the positioned and scaled box itself. Its `scale` is the
## `UIScale` factor and its `position` clears the touch safe area. Built in code,
## copies the shape of `BreakStatus` and `TurnStrip`.

## Over-body bars on the local body, hidden at attach so the same number is not
## shown twice (acceptance 5). Nodes stay alive and keep updating.
const OWN_BODY_BARS: Array[String] = ["BodyBar", "HpBarGhost", "HpBar", "WillBar", "ManaBar"]

var player: PlayerActor = null

var _ui_scale := 1.0
var _panel: PanelContainer = null
var _strip: StatusStrip = null
## pool id -> { "label": Label, "bar": ProgressBar, "number": Label, "red": Label }
var _rows: Dictionary = {}
## The skill row under the pool rows (RFC 0018 H3, #1087). Local body only, as the panel is.
var _skill_row: SkillRow = null


func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_build()
	_fit_viewport()
	var viewport := get_viewport()
	if viewport != null:
		viewport.size_changed.connect(_fit_viewport)
	refresh()


func _process(_delta: float) -> void:
	_place()
	refresh()


## Hides the five over-body bars of `actor`. Called once at attach, local only.
static func hide_own_bars(actor: Actor) -> void:
	for bar_name: String in OWN_BODY_BARS:
		var bar := actor.get_node_or_null(bar_name) as Control
		if bar != null:
			bar.visible = false


## Reads each pool off the body and writes the rows. Cheap, so it runs every frame.
func refresh() -> void:
	if player == null or _panel == null:
		return
	if _skill_row != null:
		_skill_row.player = player
		_skill_row.refresh()
	var by_id := {}
	for entry: Dictionary in PoolReadout.entries(player):
		by_id[entry["id"]] = entry
	for id: StringName in PoolReadout.POOLS:
		var entry: Dictionary = by_id[id]
		var row: Dictionary = _rows[id]
		var current: float = entry["current"]
		var maximum: float = entry["maximum"]
		var deficit: int = entry["deficit"]
		(row["number"] as Label).text = PoolReadout.value_text(current, maximum)
		(row["number"] as Label).add_theme_color_override(
			"font_color", UITokens.ALARM if deficit > 0 else UITokens.INK
		)
		(row["bar"] as ProgressBar).value = (
			clampf(current / maximum, 0.0, 1.0) if maximum > 0.0 else 0.0
		)
		var red := row["red"] as Label
		var was_shown := red.visible
		red.visible = PoolReadout.is_red_pool(id) and deficit > 0
		if red.visible:
			red.text = PoolReadout.red_line(entry["label"], deficit)
		if red.visible != was_shown:
			_panel.reset_size()
	_refresh_flash()
	_strip.refresh(player, Time.get_ticks_msec())  # wall-clock: presentation


## The refusal flash on the local body (RFC 0018 H4): its over-body bars are hidden, so the row
## of the pool that was short lights its track in that pool's hue instead. The deadline is the
## one `HitFeedbackComponent` keeps for the bars, so there is no second timer; hp and will never
## flash. Written only on a change, so the theme is not re-notified every frame.
func _refresh_flash() -> void:
	var component := player.hit_feedback_component
	for id: StringName in PoolReadout.POOLS:
		var box := (
			(_rows[id]["bar"] as ProgressBar).get_theme_stylebox("background") as StyleBoxFlat
		)
		var wanted := (
			PoolReadout.hue(id) if component.is_pool_flashing(String(id)) else PoolReadout.track(id)
		)
		if box.bg_color != wanted:
			box.bg_color = wanted


## Fits the panel to the viewport. Sets `_ui_scale` and places the box.
func _fit_viewport() -> void:
	_fit_to(get_viewport_rect().size)


## The fit, with the viewport size as an argument so a test can pin it: a
## headless viewport is 64x64.
func _fit_to(viewport_size: Vector2) -> void:
	size = viewport_size
	# The fit reserves the skill row's fixed design height, so the scale never moves as skills
	# come and go (RFC 0018 H3).
	var design := Vector2(UITokens.PANEL_POOLS.x, UITokens.PANEL_POOLS.y + SkillRow.design_height())
	_ui_scale = UIScale.fit_to_height(
		viewport_size, design, UIScale.factor_for_viewport(viewport_size)
	)
	_place()


## The scaled box at SPACE_4 from the top-left, clear of the touch safe area.
func _place() -> void:
	scale = Vector2.ONE * _ui_scale
	var inset := _touch_safe_inset()
	# A safe-area inset is never negative; a negative one would push the box off screen.
	position = (
		Vector2(UITokens.SPACE_4, UITokens.SPACE_4) * _ui_scale
		+ Vector2(maxf(0.0, inset.x), maxf(0.0, inset.y))
	)


func _touch_safe_inset() -> Vector4:
	if player == null:
		return Vector4.ZERO
	var touch := player.get_node_or_null("TouchControlsLayer/TouchControls") as TouchControls
	return Vector4.ZERO if touch == null else touch.safe_insets()


## The panel's rect in viewport coordinates, the way `TurnStrip.panel_bottom_px`
## reports its own.
func panel_rect() -> Rect2:
	return Rect2(position, _panel.get_combined_minimum_size() * scale.x)


func status_strip() -> StatusStrip:
	return _strip


func row_label(id: StringName) -> String:
	return (_rows[id]["label"] as Label).text


func row_text(id: StringName) -> String:
	return (_rows[id]["number"] as Label).text


func bar_value(id: StringName) -> float:
	return (_rows[id]["bar"] as ProgressBar).value


func bar_fill_color(id: StringName) -> Color:
	return ((_rows[id]["bar"] as ProgressBar).get_theme_stylebox("fill") as StyleBoxFlat).bg_color


func bar_track_color(id: StringName) -> Color:
	return (
		((_rows[id]["bar"] as ProgressBar).get_theme_stylebox("background") as StyleBoxFlat)
		. bg_color
	)


func red_line_text(id: StringName) -> String:
	return (_rows[id]["red"] as Label).text


func red_line_visible(id: StringName) -> bool:
	return (_rows[id]["red"] as Label).visible


func _build() -> void:
	_panel = PanelContainer.new()
	_panel.name = "Panel"
	# Width pinned so the bars never collapse; height follows the rows and a red line.
	_panel.custom_minimum_size = Vector2(UITokens.PANEL_POOLS.x, 0.0)
	_panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var ground := StyleBoxFlat.new()
	ground.bg_color = UITokens.GROUND_PANEL
	ground.set_content_margin_all(UITokens.SPACE_2)
	_panel.add_theme_stylebox_override("panel", ground)
	add_child(_panel)

	var stack := VBoxContainer.new()
	stack.add_theme_constant_override("separation", UITokens.SPACE_1)
	stack.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_panel.add_child(stack)

	for id: StringName in PoolReadout.POOLS:
		stack.add_child(_build_row(id))
	_skill_row = SkillRow.new()
	_skill_row.name = SkillRow.NODE_NAME
	stack.add_child(_skill_row)
	_strip = StatusStrip.new()
	_strip.name = "StatusStrip"
	_strip.layout_changed.connect(_panel.reset_size)
	stack.add_child(_strip)
	_panel.reset_size()


## The skill row (RFC 0018 H3), or null before the panel is built.
func skill_row() -> SkillRow:
	return _skill_row


func _build_row(id: StringName) -> Control:
	var column := VBoxContainer.new()
	column.add_theme_constant_override("separation", 0)
	column.mouse_filter = Control.MOUSE_FILTER_IGNORE

	var line := HBoxContainer.new()
	line.mouse_filter = Control.MOUSE_FILTER_IGNORE
	column.add_child(line)

	var label := _text_label(PoolReadout.LABELS[id], UITokens.FONT_BODY, UITokens.INK)
	label.custom_minimum_size.x = UITokens.POOL_LABEL_WIDTH
	line.add_child(label)

	var bar := ProgressBar.new()
	bar.show_percentage = false
	bar.step = 0.0
	bar.min_value = 0.0
	bar.max_value = 1.0
	bar.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	bar.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	bar.custom_minimum_size.y = UITokens.POOL_BAR_HEIGHT
	bar.mouse_filter = Control.MOUSE_FILTER_IGNORE
	bar.add_theme_stylebox_override("fill", _flat(PoolReadout.hue(id)))
	bar.add_theme_stylebox_override("background", _flat(PoolReadout.track(id)))
	line.add_child(bar)

	var number := _text_label("", UITokens.FONT_BODY, UITokens.INK)
	number.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	number.custom_minimum_size.x = UITokens.POOL_NUMBER_WIDTH
	line.add_child(number)

	var red := _text_label("", UITokens.FONT_CAPTION, UITokens.ALARM)
	red.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	red.custom_minimum_size.x = UITokens.PANEL_POOLS.x - UITokens.SPACE_2 * 2.0
	red.visible = false
	column.add_child(red)

	_rows[id] = {"label": label, "bar": bar, "number": number, "red": red}
	return column


func _text_label(text: String, size: int, color: Color) -> Label:
	var label := Label.new()
	label.text = text
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	label.add_theme_font_size_override("font_size", size)
	label.add_theme_color_override("font_color", color)
	return label


func _flat(color: Color) -> StyleBoxFlat:
	var box := StyleBoxFlat.new()
	box.bg_color = color
	return box
