class_name TouchLayout
extends RefCounted

## Where the touch cluster goes when the screen is too narrow for it to sit beside the pool panel
## (#1166). At 844x390 the right-hand action grid reaches back over the pool panel and the stick
## pad covers its numbers, so below the width where the grid fits right of the panel the whole
## cluster scales down and the pad starts right of the panel instead. Wide viewports keep today's
## layout exactly (scale 1.0, the full-size margins), node for node.
##
## Static and value-taking, like `TouchKeepLayout`, so the geometry is testable without a node and
## `touch_controls.gd` stays under its line ceiling. The scale is a pure function of the viewport,
## the safe insets and the bottom margin, so a node, a static caller and a test all get the one
## number. `TouchControls`, `PoolPanel` and `TouchCluster` are read by class name inside function
## bodies, never folded into a const here, so the classes never form a load cycle.
##
## Insets are `Vector4(left, top, right, bottom)`. Below `MIN_SCALE` nothing changes (the layout
## stays full size), so a pinned tiny or headless viewport keeps the geometry it always had.

## The smallest scale: the action button then has a 60 px diameter and the D-pad button 54, both
## above `UITokens.BUTTON_HEIGHT_TOUCH`.
const MIN_SCALE := 0.5
## The gap kept between the pool panel's right edge and the pad's left edge, and between the pad
## and the grid.
const CLEAR_GAP_PX := float(UITokens.SPACE_4)
## The grid's design height: its bottom margin and three rows of circles, so the third row stays
## on screen.
const GRID_ROWS := 3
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


## The cluster scale for a viewport: 1.0 where the full-size grid fits right of the pool panel and
## where even `MIN_SCALE` would not clear it, else the largest scale at which the pad, the grid and
## their gap fit between the pool panel and the right edge, kept under what the height allows
## (`bottom_margin` is the gesture guard or bottom inset).
static func scale_for(viewport: Vector2, insets: Vector4, bottom_margin := 0.0) -> float:
	if viewport.x <= 0.0:
		return 1.0
	var clear_x := clear_x_for(viewport, insets)
	var grid_span := _grid_span()
	if viewport.x - insets.z - grid_span >= clear_x:
		return 1.0
	var pad_diameter := TouchCluster.PAD_DRAWN_RADIUS_PX * 2.0
	var fit_x := (viewport.x - insets.z - clear_x - CLEAR_GAP_PX) / (pad_diameter + grid_span)
	if fit_x < MIN_SCALE:
		return 1.0
	var fit_y := (viewport.y - bottom_margin - insets.y) / _grid_height()
	return clampf(minf(fit_x, fit_y), MIN_SCALE, 1.0)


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


## The stick and D-pad centre. Full size it is where it always was; compact, it sits so the pad's
## left edge is `clear_x_for` and its bottom at the grid's bottom row, never left of the safe
## inset.
static func stick_center(viewport: Vector2, insets: Vector4, bottom_margin: float) -> Vector2:
	var scale := scale_for(viewport, insets, bottom_margin)
	var edge := TouchControls.STICK_EDGE_MARGIN_PX + TouchControls.STICK_RADIUS_PX
	var x := insets.x + edge
	if scale < 1.0:
		x = maxf(
			insets.x + edge * scale,
			clear_x_for(viewport, insets) + TouchCluster.PAD_DRAWN_RADIUS_PX * scale
		)
	return Vector2(x, viewport.y - bottom_margin - edge * scale)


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


## Button `index` of the grid, filled left to right then upward from the bottom row.
static func button_center(
	index: int, viewport: Vector2, insets: Vector4, bottom_margin: float
) -> Vector2:
	return stacked_center(
		index % TouchControls.BUTTON_COLUMNS,
		index / TouchControls.BUTTON_COLUMNS,
		viewport,
		insets,
		bottom_margin
	)


## Item `index` of a sub-menu laid out above `button_rows` rows of grid buttons: the social
## actions and a downed body's payer row. Same arithmetic as `button_center`, `button_rows` up.
static func above_grid_center(
	index: int, button_rows: int, viewport: Vector2, insets: Vector4, bottom_margin: float
) -> Vector2:
	var row := button_rows + index / TouchControls.BUTTON_COLUMNS
	return stacked_center(
		index % TouchControls.BUTTON_COLUMNS, row, viewport, insets, bottom_margin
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


## The grid's full-size height: its bottom margin, then `GRID_ROWS` rows of circles.
static func _grid_height() -> float:
	return (
		TouchControls.BUTTON_BOTTOM_MARGIN_PX
		+ TouchControls.BUTTON_RADIUS_PX * 2.0
		+ float(GRID_ROWS - 1) * _step()
	)


# --- The touch status strip (#1184) -----------------------------------------------
# The turn status line sits at the top of the touch screen. At 844x390 its natural rect (centred
# on the viewport) runs under the pool panel and the stick pad, so the strip takes the widest
# free span of the top band instead: the span between the panel's clear line and the right edge,
# less every control disc that meets the band. Wide viewports keep the natural rect byte for byte.


## The strip's rect for a line `text_width` wide, given the viewport, the safe insets and the
## control discs (`{center, radius}` dictionaries). Pure, so a table test can drive it directly.
static func status_rect_for(
	viewport: Vector2, insets: Vector4, text_width: float, discs: Array[Dictionary]
) -> Rect2:
	var top := insets.y + STATUS_TOP_PX
	var width := text_width + STATUS_PAD_PX * 2.0
	var natural := Rect2(
		Vector2(viewport.x * 0.5 - text_width * 0.5 - STATUS_PAD_PX, top),
		Vector2(width, STATUS_HEIGHT_PX)
	)
	var left_limit := clear_x_for(viewport, insets)
	var right_limit := viewport.x - insets.z - CLEAR_GAP_PX
	if (
		natural.position.x >= left_limit
		and natural.end.x <= right_limit
		and not _any_disc_meets_band(discs, top, top + STATUS_HEIGHT_PX)
	):
		return natural
	var span := _widest_free_span(discs, top, top + STATUS_HEIGHT_PX, left_limit, right_limit)
	if span.y - span.x < STATUS_MIN_WIDTH_PX:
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
	return status_rect_for(controls.size, controls.safe_insets(), text_width, discs)


## #1190: the most text the strip can show, given the viewport, insets and discs: the widest
## strip's width less its padding, never more than the viewport (a span under the minimum keeps
## the natural rect, which a huge text would make huge). Pure, for a table test.
static func status_avail_for(viewport: Vector2, insets: Vector4, discs: Array[Dictionary]) -> float:
	return _avail_in(status_rect_for(viewport, insets, 1.0e6, discs), viewport)


## `status_avail_for` for `controls`' live size, insets and discs, as `status_rect` reads them.
static func status_avail(controls: TouchControls, social_open := false) -> float:
	return _avail_in(status_rect(controls, 1.0e6, social_open), controls.size)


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
