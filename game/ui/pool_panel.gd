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
## The status strip (RFC 0018 H2, #1085) is the panel's last row, under H3's skill row: one
## entry per state the body is in, hidden and adding no height when there is none. The
## strip takes the room left under the skill row, measured from the pools as drawn, and
## compacts when that is short (R-FIT), so the panel's scale never moves for it. A
## `StatusList` overlay, a child of this box, lists every entry when the strip opens it.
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
var _stack: VBoxContainer = null
var _strip: StatusStrip = null
var _list: StatusList = null
## The viewport the last `_fit_to` fitted, so the per-frame room uses it and not a test's 64x64.
var _fit_size := Vector2.ZERO
## pool id -> { "label": Label, "bar": ProgressBar, "number": Label, "red": Label,
## "column": Control, "line": Control }
var _rows: Dictionary = {}
## The skill row under the pool rows (RFC 0018 H3, #1087). Local body only, as the panel is.
var _skill_row: SkillRow = null
## The phone top-row mode (#1192): the same nodes, re-parented into `_row_panel` (the four pools
## and the skill row across the top) and `_state_panel` (the strip in the band). Entered while the
## touch controls need the top of the screen; see `TouchTopRow.applies`.
var _row_mode := false
var _row_panel: PanelContainer = null
var _row_box: HBoxContainer = null
var _state_panel: PanelContainer = null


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
			red.text = (
				PoolReadout.RED_SHORT
				if _row_mode
				else PoolReadout.red_line(entry["label"], deficit)
			)
		# In the top row a red pool's short word takes the bar's place, so the row never grows.
		(row["bar"] as ProgressBar).visible = not (_row_mode and red.visible)
		if red.visible != was_shown:
			_panel.reset_size()
	_refresh_flash()
	_strip.refresh(player, Time.get_ticks_msec())  # wall-clock: presentation
	_apply_room()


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
	_fit_size = viewport_size
	# The fit reserves the skill row's fixed design height, so the scale never moves as skills
	# come and go (RFC 0018 H3). The strip is not in it (R-FIT): it takes the room left.
	_ui_scale = _scale_for(viewport_size)
	_sync_mode()
	if _row_mode:
		_ui_scale = 1.0
	_apply_room()
	_place()


## Enters or leaves the top-row mode when the touch controls and the viewport say so. Runs at
## every fit and every frame, so a touch node that appears, goes or changes insets flips the mode
## on that frame, not only at the next fit.
func _sync_mode() -> void:
	if _panel == null:
		return
	var on := _row_mode_now()
	if on != _row_mode:
		_set_row_mode(on)


## True while the touch controls need the top row: they exist and `TouchTopRow.applies` at the
## viewport the panel last fitted, with the controls' own safe insets.
func _row_mode_now() -> bool:
	var touch := _touch_controls()
	return touch != null and TouchTopRow.applies(_fit_size, touch.safe_insets())


## Moves the pools, the skill row and the strip between the column and the top row. The scale
## follows the mode: the row is always 1.0, the column returns to its height fit.
func _set_row_mode(on: bool) -> void:
	if on:
		_ensure_row_nodes()
	_row_mode = on
	var pool_parent: Node = _row_box if on else _stack
	for id: StringName in PoolReadout.POOLS:
		var column := _rows[id]["column"] as Control
		column.reparent(pool_parent, false)
		column.size_flags_horizontal = Control.SIZE_EXPAND_FILL if on else Control.SIZE_FILL
		_arrange_cell(id, on)
	_skill_row.reparent(pool_parent, false)
	_skill_row.set_compact(on)
	_strip.reparent(_state_panel if on else _stack, false)
	_row_panel.visible = on
	_state_panel.visible = on
	_panel.visible = not on
	_ui_scale = 1.0 if on else _scale_for(_fit_size)
	_panel.reset_size()
	if not on:
		var turn := _turn_strip_node()
		if turn != null:
			turn.set_band(Rect2())
		_dispose_row_nodes()


## Lays one pool cell out for the mode: the bar moves to the cell's second line in the top row
## (label and value on the first), and the red word may take the cell's full width there.
func _arrange_cell(id: StringName, on: bool) -> void:
	var row: Dictionary = _rows[id]
	var bar := row["bar"] as ProgressBar
	var line := row["line"] as Control
	var column := row["column"] as Control
	if on:
		bar.reparent(column, false)
		column.move_child(bar, 1)
	else:
		bar.reparent(line, false)
		line.move_child(bar, 1)
	# The value line is label and number only in the top row: no separation, so a cell is 120 px.
	if on:
		line.add_theme_constant_override("separation", 0)
	else:
		line.remove_theme_constant_override("separation")
	(row["red"] as Label).custom_minimum_size.x = (
		0.0 if on else UITokens.PANEL_POOLS.x - UITokens.SPACE_2 * 2.0
	)
	var label := row["label"] as Label
	var number := row["number"] as Label
	if on:
		label.text = PoolReadout.COMPACT_LABELS[id]
		# A fixed column start for the value: two letters ("HP") clear it, so the value never
		# runs into the label.
		label.custom_minimum_size.x = UITokens.SPACE_4 + UITokens.SPACE_1
		number.custom_minimum_size.x = UITokens.POOL_NUMBER_WIDTH - UITokens.SPACE_5
	else:
		label.text = PoolReadout.LABELS[id]
		label.custom_minimum_size.x = UITokens.POOL_LABEL_WIDTH
		number.custom_minimum_size.x = UITokens.POOL_NUMBER_WIDTH


## The scale `_fit_to` gives `viewport_size`: H3's design fit, the pools and the skill row.
static func _scale_for(viewport_size: Vector2) -> float:
	var design := Vector2(UITokens.PANEL_POOLS.x, UITokens.PANEL_POOLS.y + SkillRow.design_height())
	return UIScale.fit_to_height(viewport_size, design, UIScale.factor_for_viewport(viewport_size))


## The pool rows as drawn, in panel units, with both `SPACE_2` content margins: the four
## columns' live minimum sizes (a red line grows one) and the three separators. The bottom
## margin sits after the whole stack, so the skill row's top is `lower_top` of this, not this.
## Container minimum sizes update deferred, so a red line shows here one frame late.
func pool_block_height() -> float:
	var total := UITokens.SPACE_2 * 2.0 + UITokens.SPACE_1 * (PoolReadout.POOLS.size() - 1)
	for id: StringName in PoolReadout.POOLS:
		total += (_rows[id]["column"] as Control).get_combined_minimum_size().y
	return total


## The panel-local y of the skill row's top edge: the top margin, the four columns and their
## separators (`pool_block - 2 * SPACE_2`), then one more separator.
static func lower_top(pool_block: float) -> float:
	return pool_block - UITokens.SPACE_2 + UITokens.SPACE_1


## The room the open list has, from the skill row's top to the lower of the viewport bottom
## (less the bottom safe inset) and the battle bar's top, in panel units.
static func list_room(
	viewport_size: Vector2, pool_block: float, inset := Vector4.ZERO, bar := INF
) -> float:
	var scale := _scale_for(viewport_size)
	var bottom := minf(viewport_size.y - maxf(0.0, inset.w), bar)
	var top := UITokens.SPACE_4 * scale + maxf(0.0, inset.y)
	return (bottom - top) / scale - lower_top(pool_block)


## The room the strip has under the skill row, in panel units: the list's room less the
## bottom margin (which stays below the strip) and the skill row's fixed design height.
static func strip_room(
	viewport_size: Vector2, pool_block: float, inset := Vector4.ZERO, bar := INF
) -> float:
	return (
		list_room(viewport_size, pool_block, inset, bar)
		- UITokens.SPACE_2
		- SkillRow.design_height()
	)


## Hands the strip and the list their room. Run every refresh; both no-op on an equal input.
func _apply_room() -> void:
	if _strip == null or _list == null or _fit_size.y <= 0.0:
		return
	if _row_mode:
		_apply_row_room()
		return
	var block := pool_block_height()
	var inset := _touch_safe_inset()
	var bar := _bar_top()
	var touch := _touch_controls()
	var scale_now := _scale_for(_fit_size)
	_strip.set_room(
		strip_room(_fit_size, block, inset, minf(bar, _strip_bound(block, inset, scale_now, touch)))
	)
	var slot := list_slot(_fit_size, block, inset, bar, touch)
	var kind: StringName = slot["kind"]
	var rect: Rect2 = slot["rect"]
	if kind == &"column":
		var top := lower_top(block)
		_list.set_extent(top, rect.size.y / scale_now, _panel.get_combined_minimum_size().y - top)
	elif kind == &"none":
		_list.set_extent(0.0, 0.0, 0.0)
	else:
		var origin := _origin(scale_now, inset)
		_list.set_extent(
			(rect.position.y - origin.y) / scale_now,
			rect.size.y / scale_now,
			0.0,
			(rect.position.x - origin.x) / scale_now
		)


## The battle action bar's top in viewport pixels while that menu is up, else `INF`.
func _bar_top() -> float:
	if player != null and player.screens != null:
		var menu := player.screens.battle_action_menu()
		if menu != null and menu.visible:
			return menu.bar_top()
	return INF


## The top row's room (#1192): the strip takes one compact unit of the band, the skill chips take
## the group's width, and the open list takes the tallest control-free run under the band.
func _apply_row_room() -> void:
	var inset := _touch_safe_inset()
	var row := TouchTopRow.row_rect(_fit_size, inset)
	_skill_row.custom_minimum_size.x = TouchTopRow.split(row.size.x).y
	_strip.set_room(UITokens.STATUS_COMPACT_UNIT_PX)
	# An empty strip leaves no box in the band: the state slot's background goes with it.
	_state_panel.visible = _strip.visible
	# The turn strip's line takes the band's right end, which the status line gives up while it is
	# up; it never reaches the pool row or the state slot (#1192).
	var turn := _turn_strip_node()
	if turn != null:
		turn.set_band(TouchTopRow.turn_slot_rect(_fit_size, inset))
	var slot := list_slot(_fit_size, pool_block_height(), inset, _bar_top(), _touch_controls())
	var rect: Rect2 = slot["rect"]
	if slot["kind"] == &"none":
		_list.set_extent(0.0, 0.0, 0.0)
	else:
		_list.set_extent(rect.position.y, rect.size.y, 0.0, rect.position.x)


## Where the strip must end, in viewport pixels, so it stays above the touch controls on the
## panel's side (R2′): its start plus the clear run below it. `INF` with no touch controls.
func _strip_bound(block: float, inset: Vector4, scale_now: float, touch: TouchControls) -> float:
	var origin := _origin(scale_now, inset)
	var right := origin.x + UITokens.PANEL_POOLS.x * scale_now
	var start := origin.y + (lower_top(block) + SkillRow.design_height()) * scale_now
	return start + TouchCluster.clear_below(touch, origin.x, right, start)


## Where the open list goes (round 3), `{"kind", "rect"}` with `rect` in viewport pixels:
## `&"column"` in the panel's own column when it holds `STATUS_LIST_MIN_LINES` lines above the
## touch controls (always, with no touch controls); else `&"middle"`, centred in the free span
## between the stick cluster and the action-button grid; else `&"gap"`, the tallest
## control-free run of the column; else `&"none"`. No placement ever meets a control's circle.
static func list_slot(
	viewport_size: Vector2, pool_block: float, inset: Vector4, bar: float, controls: TouchControls
) -> Dictionary:
	if controls != null and TouchTopRow.applies(viewport_size, controls.safe_insets()):
		return _row_list_slot(viewport_size, inset, bar, controls)
	var scale_now := _scale_for(viewport_size)
	var origin := _origin(scale_now, inset)
	var width := UITokens.PANEL_POOLS.x * scale_now
	var bottom := minf(viewport_size.y - maxf(0.0, inset.w), bar)
	var y_list := origin.y + lower_top(pool_block) * scale_now
	var room := (
		minf(
			bottom, y_list + TouchCluster.clear_below(controls, origin.x, origin.x + width, y_list)
		)
		- y_list
	)
	var lines := UITokens.STATUS_LIST_MIN_LINES * UITokens.STATUS_COMPACT_UNIT_PX * scale_now
	if controls == null or room >= lines:
		return {"kind": &"column", "rect": Rect2(origin.x, y_list, width, room)}
	var safe_top := maxf(0.0, inset.y)
	var span := TouchCluster.middle_span(controls, UITokens.SPACE_3)
	if span.y - span.x >= width:
		var left := (span.x + span.y - width) / 2.0
		return {"kind": &"middle", "rect": Rect2(left, safe_top, width, bottom - safe_top)}
	var tallest := Vector2.ZERO
	for gap: Vector2 in TouchCluster.free_gaps(
		controls, origin.x, origin.x + width, safe_top, bottom, UITokens.SPACE_3
	):
		if gap.y - gap.x > tallest.y - tallest.x:
			tallest = gap
	if tallest.y - tallest.x >= UITokens.STATUS_COMPACT_UNIT_PX * scale_now:
		return {"kind": &"gap", "rect": Rect2(origin.x, tallest.x, width, tallest.y - tallest.x)}
	return {"kind": &"none", "rect": Rect2()}


## The open list in the top-row mode (#1192): `&"middle"` where the free span between the pad and
## the action row is wide enough, else `&"beside_pad"` right of the pad and above the row (#1194),
## else the state slot's column, under the band, in the tallest run no control's touch reach comes
## within `BUTTON_HIT_MARGIN_PX` of: `&"gap"`, or `&"none"` when no run is a compact unit tall.
static func _row_list_slot(
	viewport_size: Vector2, inset: Vector4, bar: float, controls: TouchControls
) -> Dictionary:
	# The list opens directly under the band, never lower. First choice: the free span between the
	# stick pad and the action grid, down to the gesture guard. `middle_span` bounds every circle's
	# column, so the list meets no control at any height there.
	var top := TouchTopRow.band_rect(viewport_size, inset).end.y
	var bottom := minf(viewport_size.y - controls.safe_bottom_margin(), bar)
	var width := UITokens.PANEL_POOLS.x
	if bottom - top < UITokens.STATUS_COMPACT_UNIT_PX:
		return {"kind": &"none", "rect": Rect2()}
	var span := TouchCluster.middle_span(controls, UITokens.SPACE_3)
	if span.y - span.x >= width:
		var left := (span.x + span.y - width) / 2.0
		return {"kind": &"middle", "rect": Rect2(left, top, width, bottom - top)}
	# No free middle: right of the pad, above the action row's circle tops (#1194). The extra
	# `SPACE_1` keeps every circle's centre strictly farther than its reach from the rect.
	var row_top := TouchBottomRow.circle_top_y(
		viewport_size, controls.safe_insets(), controls.safe_bottom_margin()
	)
	var beside_bottom := minf(
		bottom, row_top - (TouchControls.BUTTON_HIT_MARGIN_PX + float(UITokens.SPACE_1))
	)
	if (
		span.x + width <= viewport_size.x - inset.z
		and beside_bottom - top >= UITokens.STATUS_COMPACT_UNIT_PX
	):
		return {"kind": &"beside_pad", "rect": Rect2(span.x, top, width, beside_bottom - top)}
	# No room beside the pad (a narrow phone): the list stays in the state column and scrolls in the
	# run
	# the pad leaves right under the band. A run that starts lower is not a placement here.
	var x := TouchTopRow.row_rect(viewport_size, inset).position.x
	for gap: Vector2 in TouchCluster.free_gaps(
		controls, x, x + width, top, bottom, TouchControls.BUTTON_HIT_MARGIN_PX
	):
		if absf(gap.x - top) < 0.5 and gap.y - gap.x >= UITokens.STATUS_COMPACT_UNIT_PX:
			return {"kind": &"gap", "rect": Rect2(x, top, width, gap.y - top)}
	return {"kind": &"none", "rect": Rect2()}


## The turn strip node under the local body, or null on a bare fixture.
func _turn_strip_node() -> TurnStrip:
	if player == null:
		return null
	return player.get_node_or_null(PlayerLocalSurfaces.TURN_STRIP_LAYER + "/TurnStrip") as TurnStrip


## The box's top-left in viewport pixels, as `_place` puts it.
static func _origin(scale_now: float, inset: Vector4) -> Vector2:
	return (
		Vector2(UITokens.SPACE_4, UITokens.SPACE_4) * scale_now
		+ Vector2(maxf(0.0, inset.x), maxf(0.0, inset.y))
	)


## The right edge of the panel's box at `viewport_size`, in viewport pixels, with `inset` the
## touch safe area the box clears. The build screen shifts right of it (#1165).
static func right_edge_for(viewport_size: Vector2, inset := Vector4.ZERO) -> float:
	var scale_now := _scale_for(viewport_size)
	return _origin(scale_now, inset).x + UITokens.PANEL_POOLS.x * scale_now


## `right_edge_for` with the live touch safe-area inset, as `_place` puts the box.
func right_edge(viewport_size: Vector2) -> float:
	return right_edge_for(viewport_size, _touch_safe_inset())


## The scaled box at SPACE_4 from the top-left, clear of the touch safe area.
func _place() -> void:
	_sync_mode()
	if _row_mode:
		_place_row()
		return
	scale = Vector2.ONE * _ui_scale
	var inset := _touch_safe_inset()
	# A safe-area inset is never negative; a negative one would push the box off screen.
	position = (
		Vector2(UITokens.SPACE_4, UITokens.SPACE_4) * _ui_scale
		+ Vector2(maxf(0.0, inset.x), maxf(0.0, inset.y))
	)


## The top row's placement (#1192): the box is the whole viewport at scale 1, and the row and the
## state slot sit inside it at their rects.
func _place_row() -> void:
	scale = Vector2.ONE
	position = Vector2.ZERO
	var inset := _touch_safe_inset()
	var row := TouchTopRow.row_rect(_fit_size, inset)
	_row_panel.position = row.position
	_row_panel.size = row.size
	var slot := TouchTopRow.state_slot_rect(_fit_size, inset)
	_state_panel.position = slot.position
	_state_panel.size = slot.size


func _touch_safe_inset() -> Vector4:
	var touch := _touch_controls()
	return Vector4.ZERO if touch == null else touch.safe_insets()


## The local body's touch controls, or null when it has none (a desktop, a bare fixture).
func _touch_controls() -> TouchControls:
	if player == null:
		return null
	return player.get_node_or_null("TouchControlsLayer/TouchControls") as TouchControls


## The panel's rect in viewport coordinates, the way `TurnStrip.panel_bottom_px`
## reports its own.
func panel_rect() -> Rect2:
	if _row_mode:
		return TouchTopRow.row_rect(_fit_size, _touch_safe_inset())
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

	_stack = VBoxContainer.new()
	_stack.add_theme_constant_override("separation", UITokens.SPACE_1)
	_stack.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_panel.add_child(_stack)

	for id: StringName in PoolReadout.POOLS:
		_stack.add_child(_build_row(id))
	_skill_row = SkillRow.new()
	_skill_row.name = SkillRow.NODE_NAME
	_stack.add_child(_skill_row)
	_strip = StatusStrip.new()
	_strip.name = "StatusStrip"
	_strip.layout_changed.connect(_panel.reset_size)
	_stack.add_child(_strip)
	_panel.reset_size()
	# The open list overlays the panel, so it sits beside the box and never in its stack.
	_list = StatusList.new()
	_list.name = "StatusList"
	add_child(_list)
	_strip.attach_list(_list)


## Build the alternate containers only when a phone actually enters row mode. A desktop panel's
## child tree therefore remains the original column, not a column plus hidden phone scaffolding.
func _ensure_row_nodes() -> void:
	if _row_panel != null:
		return
	_row_box = HBoxContainer.new()
	_row_box.add_theme_constant_override("separation", UITokens.SPACE_1)
	_row_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_row_panel = _ground_panel("TopRow")
	_row_panel.add_child(_row_box)
	add_child(_row_panel)
	_state_panel = _ground_panel("StatePanel")
	add_child(_state_panel)


## Drop the alternate containers again after returning to the column form. This keeps a later
## desktop fit as node-for-node as the initial desktop fit.
func _dispose_row_nodes() -> void:
	if _row_panel == null:
		return
	_row_panel.free()
	_state_panel.free()
	_row_panel = null
	_row_box = null
	_state_panel = null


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

	_rows[id] = {
		"label": label, "bar": bar, "number": number, "red": red, "column": column, "line": line
	}
	return column


## A hidden ground panel for the top row's two boxes, with the column's ground and no inner margin.
func _ground_panel(panel_name: String) -> PanelContainer:
	var panel := PanelContainer.new()
	panel.name = panel_name
	panel.visible = false
	panel.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var ground := StyleBoxFlat.new()
	ground.bg_color = UITokens.GROUND_PANEL
	# No inner margin: the 576 px floor's four cells fill the row exactly (`TouchTopRow`), and a red
	# pool's value line and caption (35 px) fit the 40 px row without one.
	ground.set_content_margin_all(0.0)
	panel.add_theme_stylebox_override("panel", ground)
	return panel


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
