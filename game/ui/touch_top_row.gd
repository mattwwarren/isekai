class_name TouchTopRow
extends RefCounted

## The phone top row (#1192): on a touch screen too narrow for the pool panel to sit beside the
## action grid, the four pools and the skill row run across the top as one row, the body-state
## strip takes the band under it, and the stick pad, the D-pad and the action grid take the room
## below. `applies` is the one predicate that picks this layout; wider or shorter-than-usable
## viewports keep the column layout node for node.
##
## Static and value-taking, like `TouchLayout`, `TouchKeepLayout` and `TouchCluster`, so the
## geometry is testable without a node. Insets are `Vector4(left, top, right, bottom)`.

const MARGIN_PX := float(UITokens.SPACE_2)
const ROW_HEIGHT_PX := 40.0
const BAND_GAP_PX := float(UITokens.SPACE_1)
const CLUSTER_GAP_PX := float(UITokens.SPACE_2)
## One pool cell at least this wide: the label (44) and the value (76), the existing widths.
const POOL_CELL_MIN_PX := UITokens.POOL_LABEL_WIDTH + UITokens.POOL_NUMBER_WIDTH
## Compact pool cells use the short labels and the shortest value width that still holds a
## value such as `100/100`. The saved width lets the skill group keep all four compact chips
## visible at the 576 px row floor.
const COMPACT_POOL_CELL_PX := (
	UITokens.SPACE_4 + UITokens.SPACE_1 + UITokens.POOL_NUMBER_WIDTH - UITokens.SPACE_5
)
const CELL_GAP_PX := float(UITokens.SPACE_1)
const SKILL_ARMED_W_PX := UITokens.SKILL_ROW_ARMED_WIDTH
const SKILL_GROUP_MAX_PX := 300.0
## The body-state slot: the column's width, so the strip's summary keeps the column's measure.
const STATE_SLOT_W_PX := UITokens.PANEL_POOLS.x
## The turn line's slot at the band's right end, wide enough for "×12 Husks" (59 px at the caption
## size, plus the panel's padding) and clipped with an ellipsis past it. It is as narrow as that so
## the status line keeps, at 844 px, the 495 px its INCOMING intent and first short reason need
## with the ellipsis the fit leaves after them (#1190).
## The status line gives up exactly this much (and a gap) while the turn line is up, so the two
## never share a pixel of the band.
const TURN_SLOT_W_PX := float(UITokens.SPACE_6 * 2 + UITokens.SPACE_1)
## The narrowest usable width the row fits: the two margins, four pool cells, the gaps between
## the five items, and the Armed entry. 576 at its defaults.
const MIN_USABLE_WIDTH_PX := (
	2.0 * MARGIN_PX + 4.0 * POOL_CELL_MIN_PX + 4.0 * CELL_GAP_PX + SKILL_ARMED_W_PX
)
## The smallest cluster scale: the smallest circle, the D-pad button, is still a touch target.
const MIN_SCALE := UITokens.BUTTON_HEIGHT_TOUCH / (2.0 * TouchControls.TURN_MOVE_BUTTON_RADIUS_PX)


## True where the row layout applies: the usable width reaches `MIN_USABLE_WIDTH_PX` and the
## full-size grid does not fit right of the pool column (the #1166 trigger, now the row floor).
static func applies(viewport: Vector2, insets: Vector4) -> bool:
	var usable := viewport.x - insets.x - insets.z
	return usable >= MIN_USABLE_WIDTH_PX and not TouchLayout.full_fits(viewport, insets)


## The row's rect: the top margin under the safe area, the usable width less both margins.
static func row_rect(viewport: Vector2, insets: Vector4) -> Rect2:
	var usable := viewport.x - insets.x - insets.z
	return Rect2(
		Vector2(insets.x + MARGIN_PX, insets.y + MARGIN_PX),
		Vector2(usable - 2.0 * MARGIN_PX, ROW_HEIGHT_PX)
	)


## The status band: the strip's row under the pool row, the strip's own height.
static func band_rect(viewport: Vector2, insets: Vector4) -> Rect2:
	var row := row_rect(viewport, insets)
	return Rect2(
		Vector2(row.position.x, row.end.y + BAND_GAP_PX),
		Vector2(row.size.x, TouchLayout.STATUS_HEIGHT_PX)
	)


## The band's left slot, where the body-state summary sits: the column's width at the row's left.
static func state_slot_rect(viewport: Vector2, insets: Vector4) -> Rect2:
	var band := band_rect(viewport, insets)
	return Rect2(band.position, Vector2(STATE_SLOT_W_PX, band.size.y))


## The y the cluster's top circle row starts at: the band's bottom plus the cluster gap.
static func cluster_top(viewport: Vector2, insets: Vector4) -> float:
	return band_rect(viewport, insets).end.y + CLUSTER_GAP_PX


## The band's free part, right of the state slot: where the status line may take its text, less the
## turn line's slot while `turn_shown`. Discs are dodged by `TouchLayout.status_rect_for`, not here.
static func status_limits(viewport: Vector2, insets: Vector4, turn_shown := false) -> Rect2:
	var band := band_rect(viewport, insets)
	var slot := state_slot_rect(viewport, insets)
	var left := slot.end.x + BAND_GAP_PX
	var right := (
		turn_slot_rect(viewport, insets).position.x - BAND_GAP_PX if turn_shown else band.end.x
	)
	return Rect2(Vector2(left, band.position.y), Vector2(right - left, band.size.y))


## The turn line's slot: the band's right end, the band's height.
static func turn_slot_rect(viewport: Vector2, insets: Vector4) -> Rect2:
	var band := band_rect(viewport, insets)
	return Rect2(
		Vector2(band.end.x - TURN_SLOT_W_PX, band.position.y), Vector2(TURN_SLOT_W_PX, band.size.y)
	)


## The pool cell width and the skill group width across a row `row_width` wide: the group takes
## what the four cells do not need, up to `SKILL_GROUP_MAX_PX`, and the cells share the rest.
## Returns `Vector2(cell_width, group_width)`.
static func split(row_width: float) -> Vector2:
	var group := clampf(
		row_width - 4.0 * COMPACT_POOL_CELL_PX - 4.0 * CELL_GAP_PX,
		SKILL_ARMED_W_PX + UITokens.SKILL_ROW_CHIP_WIDTH * UITokens.SKILL_ROW_MAX_SHOWN,
		SKILL_GROUP_MAX_PX
	)
	var cell := (row_width - group - 4.0 * CELL_GAP_PX) / 4.0
	return Vector2(cell, group)
