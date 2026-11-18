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
