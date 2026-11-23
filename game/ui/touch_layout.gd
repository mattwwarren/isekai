class_name TouchLayout
extends RefCounted

## Where the touch cluster goes on a touch screen (#1166, #1192). Where the full-size grid fits
## right of the pool column the layout is full size, node for node. Below that width the pools run
## across the top as one row (`TouchTopRow`, #1192), and the cluster is one row of action circles
## on a baseline the D-pad shares (`TouchBottomRow`, #1194), at one scale, never under
## `TouchTopRow.MIN_SCALE`.
##
## Static and value-taking, like `TouchKeepLayout`, so the geometry is testable without a node and
## `touch_controls.gd` stays under its line ceiling. The scale is a pure function of the viewport,
## the safe insets and the bottom margin, so a node, a static caller and a test all get the one
## number. `TouchControls`, `PoolPanel`, `TouchCluster` and `TouchBottomRow` are read by class name
## inside function bodies, never folded into a const here, so the classes never form a load cycle.
##
## Insets are `Vector4(left, top, right, bottom)`.

## The gap kept between the pool panel's right edge and the pad's left edge, and between the pad
## and the grid. Used by the column layout only.
const CLEAR_GAP_PX := float(UITokens.SPACE_4)
## The status strip (#1184): its top inset below the safe area, its height, and its horizontal
## text padding.
const STATUS_TOP_PX := 18.0
const STATUS_HEIGHT_PX := 34.0
const STATUS_PAD_PX := 16.0
## The gap kept between a control circle and the strip's edge, in both directions.
const STATUS_DISC_GAP_PX := float(UITokens.SPACE_2)
## The narrowest free span the strip will use; narrower, it keeps its natural rect.
const STATUS_MIN_WIDTH_PX := 120.0
const STATUS_ELLIPSIS := "…"


## The cluster scale for a viewport: 1.0 wherever `TouchTopRow` does not apply (the full-size grid
## fits right of the pool column, the usable width is under the row floor, or the floor pad cannot
## clear the band and guard), else the bottom row's one scale (`TouchBottomRow.scale_for`, #1194),
## kept at or above `TouchTopRow.MIN_SCALE` (`bottom_margin` is the gesture guard or bottom inset).
## Every circle's place is a function of this one number, so the pad, the D-pad, the action row and
## its pages cannot disagree about it.
static func scale_for(viewport: Vector2, insets: Vector4, bottom_margin := 0.0) -> float:
	if viewport.x <= 0.0 or not TouchTopRow.applies(viewport, insets):
		return 1.0
	return TouchBottomRow.scale_for(viewport, insets, bottom_margin)


## True when the full-size grid fits right of the pool column, or when the row cannot fit its floor
## pad between the status band and the gesture guard. The latter keeps `TouchTopRow.applies` from
## entering a physically impossible short-height row mode.
static func full_fits(viewport: Vector2, insets: Vector4) -> bool:
	if not _row_floor_fits(viewport, insets):
		return true
	return viewport.x - insets.z - _grid_span() >= clear_x_for(viewport, insets)


## The row mode keeps its 44 px touch target only where the floor pad can clear both vertical
## boundaries. Safe-area top and bottom insets are part of the available height.
static func _row_floor_fits(viewport: Vector2, insets: Vector4) -> bool:
	var bottom_margin := maxf(insets.w, TouchControls.GESTURE_GUARD_PX)
	var scale := TouchTopRow.MIN_SCALE
	var room := maxf(TouchBottomRow.PAD_FOOT_PX * scale - TouchBottomRow.PAD_GUARD_GAP_PX, 0.0)
	var required_height := (
		TouchTopRow.band_rect(viewport, insets).end.y
		+ bottom_margin
		+ TouchBottomRow.PAD_HEIGHT_PX * scale
		- room
	)
	return viewport.y >= required_height


## The scale for `controls`' live size and insets, so a test that sets either sees it at once.
static func scale_of(controls: TouchControls) -> float:
	return scale_for(controls.size, controls.safe_insets(), controls.safe_bottom_margin())


## The drawn circles' radii and the D-pad's offset at `controls`' scale. Kept here, not on
## `TouchControls`, which is at gdlint's public-method ceiling.
static func button_radius(controls: TouchControls) -> float:
	return TouchControls.BUTTON_RADIUS_PX * scale_of(controls)


static func dpad_button_radius(controls: TouchControls) -> float:
	return TouchControls.TURN_MOVE_BUTTON_RADIUS_PX * scale_of(controls)


static func dpad_offset(controls: TouchControls) -> float:
	return TouchControls.TURN_MOVE_BUTTON_OFFSET_PX * scale_of(controls)


static func stick_radius(controls: TouchControls) -> float:
	return TouchControls.STICK_RADIUS_PX * scale_of(controls)


static func pad_radius(controls: TouchControls) -> float:
	return TouchCluster.PAD_DRAWN_RADIUS_PX * scale_of(controls)


## The x the pad must start at or right of: the pool panel's right edge plus the gap.
static func clear_x_for(viewport: Vector2, insets: Vector4) -> float:
	return PoolPanel.right_edge_for(viewport, insets) + CLEAR_GAP_PX


## The stick and D-pad centre: at the left safe inset and the bottom margin, at the cluster's scale
## (1.0 full size, so wide viewports are where they always were). In the top-row mode its bottom
## button sits on the action row's baseline (`TouchBottomRow.stick_center`).
static func stick_center(viewport: Vector2, insets: Vector4, bottom_margin: float) -> Vector2:
	if TouchTopRow.applies(viewport, insets):
		return TouchBottomRow.stick_center(viewport, insets, bottom_margin)
	var scale := scale_for(viewport, insets, bottom_margin)
	var edge := TouchControls.STICK_EDGE_MARGIN_PX + TouchControls.STICK_RADIUS_PX
	return Vector2(insets.x + edge * scale, viewport.y - bottom_margin - edge * scale)


## The shared x for the right-hand grid's columns.
static func grid_column_x(
	viewport: Vector2, insets: Vector4, column: int, bottom_margin: float
) -> float:
	var scale := scale_for(viewport, insets, bottom_margin)
	var radius := TouchControls.BUTTON_RADIUS_PX
	return (
		viewport.x
		- insets.z
		- (TouchControls.BUTTON_EDGE_MARGIN_PX + radius) * scale
		- float(TouchControls.BUTTON_COLUMNS - 1 - column) * _step() * scale
	)


## Button `index` of the grid, filled left to right then upward from the bottom row. In the
## top-row mode the grid is one row and `index` is the page-local slot (0 to 3).
static func button_center(
	index: int, viewport: Vector2, insets: Vector4, bottom_margin: float
) -> Vector2:
	var row := 0 if TouchTopRow.applies(viewport, insets) else index / TouchControls.BUTTON_COLUMNS
	return stacked_center(
		index % TouchControls.BUTTON_COLUMNS, row, viewport, insets, bottom_margin
	)


## Item `index` of a sub-menu laid out above `button_rows` rows of grid buttons: the social
## actions and a downed body's payer row. Same arithmetic as `button_center`, `button_rows` up. In
## the top-row mode there is no room above the one row, so it is the row's own slot `index % 4`:
## the sub-menu takes the row's place and the pager's page decides what shows (#1194).
static func above_grid_center(
	index: int, button_rows: int, viewport: Vector2, insets: Vector4, bottom_margin: float
) -> Vector2:
	if TouchTopRow.applies(viewport, insets):
		return button_center(index, viewport, insets, bottom_margin)
	return stacked_center(
		index % TouchControls.BUTTON_COLUMNS,
		button_rows + index / TouchControls.BUTTON_COLUMNS,
		viewport,
		insets,
		bottom_margin
	)


## The circle at `column` of grid row `row` (row 0 is the bottom one).
static func stacked_center(
	column: int, row: int, viewport: Vector2, insets: Vector4, bottom_margin: float
) -> Vector2:
	var scale := scale_for(viewport, insets, bottom_margin)
	return Vector2(
		grid_column_x(viewport, insets, column, bottom_margin),
		(
			viewport.y
			- bottom_margin
			- (TouchControls.BUTTON_BOTTOM_MARGIN_PX + TouchControls.BUTTON_RADIUS_PX) * scale
			- float(row) * _step() * scale
		)
	)


## The distance between two neighbouring grid circles' centres at full size.
static func _step() -> float:
	return TouchControls.BUTTON_RADIUS_PX * 2.0 + TouchControls.BUTTON_GAP_PX


## The grid's full-size width plus its right margin: 612.
static func _grid_span() -> float:
	var columns := float(TouchControls.BUTTON_COLUMNS - 1)
	return (
		TouchControls.BUTTON_EDGE_MARGIN_PX
		+ TouchControls.BUTTON_RADIUS_PX * 2.0
		+ columns * _step()
	)


# --- The touch status strip (#1184) -----------------------------------------------
# The turn status line sits at the top of the touch screen. At 844x390 its natural rect (centred
# on the viewport) runs under the pool panel and the stick pad, so the strip takes the widest
# free span of the top band instead: the span between the panel's clear line and the right edge,
# less every control disc that meets the band. Wide viewports keep the natural rect byte for byte.


## The strip's rect for a line `text_width` wide, given the viewport, the safe insets and the
## control discs (`{center, radius}` dictionaries). Pure, so a table test can drive it directly.
## In the top row `turn_shown` gives the band's right end to the turn line (#1192): the status
## line keeps the rest and never reaches into the turn line's slot.
static func status_rect_for(
	viewport: Vector2,
	insets: Vector4,
	text_width: float,
	discs: Array[Dictionary],
	turn_shown := false
) -> Rect2:
	var top := insets.y + STATUS_TOP_PX
	var left_limit := clear_x_for(viewport, insets)
	var right_limit := viewport.x - insets.z - CLEAR_GAP_PX
	var centre_x := viewport.x * 0.5
	if TouchTopRow.applies(viewport, insets):
		# The row layout: the strip lives in the band under the pool row, right of the state slot.
		var limits := TouchTopRow.status_limits(viewport, insets, turn_shown)
		top = limits.position.y
		left_limit = limits.position.x
		right_limit = limits.end.x
		centre_x = limits.get_center().x
	var width := text_width + STATUS_PAD_PX * 2.0
	var natural := Rect2(
		Vector2(centre_x - text_width * 0.5 - STATUS_PAD_PX, top), Vector2(width, STATUS_HEIGHT_PX)
	)
	if (
		natural.position.x >= left_limit
		and natural.end.x <= right_limit
		and not _any_disc_meets_band(discs, top, top + STATUS_HEIGHT_PX)
	):
		return natural
	var span := _widest_free_span(discs, top, top + STATUS_HEIGHT_PX, left_limit, right_limit)
	if span.y - span.x < STATUS_MIN_WIDTH_PX:
		if TouchTopRow.applies(viewport, insets):
			# No span is wide enough: the natural rect, but never past the band's free part, so it
			# cannot reach the state slot or the turn line.
			var free := Rect2(left_limit, top, right_limit - left_limit, STATUS_HEIGHT_PX)
			return natural.intersection(free)
		return natural
	var span_width := span.y - span.x
	if width <= span_width:
		return Rect2(
			Vector2(span.x + (span_width - width) * 0.5, top), Vector2(width, STATUS_HEIGHT_PX)
		)
	return Rect2(Vector2(span.x, top), Vector2(span_width, STATUS_HEIGHT_PX))


## The strip's rect for `controls`' live size, insets and discs. The social circles join the
## discs while the social menu is open, since their row meets the band at 844x390.
static func status_rect(controls: TouchControls, text_width: float, social_open := false) -> Rect2:
	var discs: Array[Dictionary] = TouchCluster.discs(controls)
	if social_open:
		var radius := button_radius(controls)
		for action: String in TouchControls.SOCIAL_ACTIONS:
			discs.append({"center": controls.social_button_center(action), "radius": radius})
	return status_rect_for(
		controls.size, controls.safe_insets(), text_width, discs, _turn_line_shown(controls)
	)


## #1190: the most text the strip can show, given the viewport, insets and discs: the widest
## strip's width less its padding, never more than the viewport (a span under the minimum keeps
## the natural rect, which a huge text would make huge). Pure, for a table test.
static func status_avail_for(
	viewport: Vector2, insets: Vector4, discs: Array[Dictionary], turn_shown := false
) -> float:
	return _avail_in(status_rect_for(viewport, insets, 1.0e6, discs, turn_shown), viewport)


## `status_avail_for` for `controls`' live size, insets and discs, as `status_rect` reads them.
static func status_avail(controls: TouchControls, social_open := false) -> float:
	return _avail_in(status_rect(controls, 1.0e6, social_open), controls.size)


## True while the turn strip's line is up in the top row's band: the status line gives it room.
static func _turn_line_shown(controls: TouchControls) -> bool:
	var player := controls.player
	if player == null or not TouchTopRow.applies(controls.size, controls.safe_insets()):
		return false
	return TurnStrip.is_active(Arena.containing(player), player)


static func _avail_in(widest: Rect2, viewport: Vector2) -> float:
	return clampf(widest.size.x - STATUS_PAD_PX * 2.0, 0.0, viewport.x)


## `text` clipped with an ellipsis so it measures no wider than `avail`: the longest prefix that
## fits, trailing spaces dropped before the ellipsis. `measure` maps a string to its width.
static func status_text(text: String, avail: float, measure: Callable) -> String:
	if float(measure.call(text)) <= avail:
		return text
	var lo := 0
	var hi := text.length()
	while lo < hi:
		var mid := (lo + hi + 1) / 2
		var candidate := text.left(mid).rstrip(" ") + STATUS_ELLIPSIS
		if float(measure.call(candidate)) <= avail:
			lo = mid
		else:
			hi = mid - 1
	return text.left(lo).rstrip(" ") + STATUS_ELLIPSIS


static func _any_disc_meets_band(
	discs: Array[Dictionary], band_top: float, band_bottom: float
) -> bool:
	for disc: Dictionary in discs:
		var grown := float(disc["radius"]) + STATUS_DISC_GAP_PX
		var centre: Vector2 = disc["center"]
		if absf(clampf(centre.y, band_top, band_bottom) - centre.y) < grown:
			return true
	return false


## The widest x-span `[left, right]` of `[left_limit, right_limit]` that no grown disc blocks
## within the band, leftmost on a tie. A zero span when every x is blocked.
static func _widest_free_span(
	discs: Array[Dictionary],
	band_top: float,
	band_bottom: float,
	left_limit: float,
	right_limit: float
) -> Vector2:
	var blocked: Array[Vector2] = []
	for disc: Dictionary in discs:
		var centre: Vector2 = disc["center"]
		var grown := float(disc["radius"]) + STATUS_DISC_GAP_PX
		var dy := clampf(centre.y, band_top, band_bottom) - centre.y
		if absf(dy) >= grown:
			continue
		var half := sqrt(grown * grown - dy * dy)
		blocked.append(Vector2(centre.x - half, centre.x + half))
	blocked.sort_custom(func(a: Vector2, b: Vector2) -> bool: return a.x < b.x)
	var best := Vector2.ZERO
	var cursor := left_limit
	for gap: Vector2 in blocked:
		if gap.x > cursor and minf(gap.x, right_limit) - cursor > best.y - best.x:
			best = Vector2(cursor, minf(gap.x, right_limit))
		cursor = maxf(cursor, gap.y)
	if right_limit - cursor > best.y - best.x:
		best = Vector2(cursor, right_limit)
	return best
