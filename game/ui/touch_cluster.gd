class_name TouchCluster
extends RefCounted

## The touch controls as the circles they are drawn as (RFC 0018 H2, #1085, operator
## resolution R2′ and round 3): the stick and D-pad pad and every visible action button.
## The pool panel asks it how far down its column is clear, so the status strip ends above
## the cluster, and where the open list can sit without drawing over a control.
##
## Pure and static: it reads only `TouchControls`' public accessors and constants and writes
## nothing. A disc is tested as its circle, never its bounding box, so a button that clips
## the panel's column by a few pixels bounds only the rows its circle really covers.

## The radius the pad is drawn at, at full size. `TouchLayout.pad_radius` scales it (#1166), and
## `TouchControls` draws and the discs read the pad through that, so this is the one copy.
const PAD_DRAWN_RADIUS_PX := (
	TouchControls.TURN_MOVE_BUTTON_OFFSET_PX + TouchControls.TURN_MOVE_BUTTON_RADIUS_PX + 12.0
)


## Every control circle, `{"center": Vector2, "radius": float}`: the pad first, then one per
## visible button, then in the top-row mode the action pager target as a pseudo-disc while it
## shows (#1194). Empty for no controls or controls not shown.
static func discs(controls: TouchControls) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	if controls == null or not controls.is_inside_tree() or not controls.visible:
		return out
	out.append({"center": controls.turn_move_center(), "radius": TouchLayout.pad_radius(controls)})
	var radius := TouchLayout.button_radius(controls)
	for action: String in controls.visible_button_actions():
		out.append({"center": controls.button_center(action), "radius": radius})
	var insets := controls.safe_insets()
	if TouchTopRow.applies(controls.size, insets) and controls.row_pager.visible():
		out.append(TouchBottomRow.pager_disc(controls.size, insets, controls.safe_bottom_margin()))
	return out


## The distance from `y` down to the first control circle that meets the column
## `[left_px, right_px]` at or below `y`: 0 when one already spans `y`, `INF` when none does.
static func clear_below(
	controls: TouchControls, left_px: float, right_px: float, y: float
) -> float:
	var best := INF
	for disc: Dictionary in discs(controls):
		var chord := _chord(disc, left_px, right_px)
		if chord.x > chord.y:
			continue
		if chord.x <= y and y < chord.y:
			return 0.0
		if chord.x > y:
			best = minf(best, chord.x - y)
	return best


## The free middle between the left cluster and the action-button grid, `margin_px` in from
## each: `x` the pad's right edge, `y` the grid's left edge. `y < x` means there is none.
static func middle_span(controls: TouchControls, margin_px: float) -> Vector2:
	var all := discs(controls)
	if all.is_empty():
		return Vector2(-INF, INF)
	var pad: Dictionary = all[0]
	var left: float = (pad["center"] as Vector2).x + float(pad["radius"]) + margin_px
	var right := INF
	for index: int in range(1, all.size()):
		var disc: Dictionary = all[index]
		right = minf(right, (disc["center"] as Vector2).x - float(disc["radius"]))
	return Vector2(left, right - margin_px)


## The vertical intervals inside `[top_px, bottom_px]`, top to bottom, that no control circle
## grown by `margin_px` covers over the column `[left_px, right_px]`. A box in the column that
## stays inside one keeps `margin_px` from every control.
static func free_gaps(
	controls: TouchControls,
	left_px: float,
	right_px: float,
	top_px: float,
	bottom_px: float,
	margin_px: float
) -> Array[Vector2]:
	var chords: Array[Vector2] = []
	for disc: Dictionary in discs(controls):
		var chord := _chord(disc, left_px, right_px, margin_px)
		if chord.x < chord.y:
			chords.append(chord)
	chords.sort_custom(func(a: Vector2, b: Vector2) -> bool: return a.x < b.x)
	var gaps: Array[Vector2] = []
	var cursor := top_px
	for chord: Vector2 in chords:
		if chord.x > cursor:
			var end := minf(chord.x, bottom_px)
			if end > cursor:
				gaps.append(Vector2(cursor, end))
		cursor = maxf(cursor, chord.y)
	if bottom_px > cursor:
		gaps.append(Vector2(cursor, bottom_px))
	return gaps


## The rows a disc grown by `margin` covers over the column, half-open at the bottom, or
## `Vector2(INF, -INF)` when its circle never reaches the column.
static func _chord(disc: Dictionary, left_px: float, right_px: float, margin := 0.0) -> Vector2:
	var centre: Vector2 = disc["center"]
	var radius: float = float(disc["radius"]) + margin
	var dx := clampf(centre.x, left_px, right_px) - centre.x
	if absf(dx) >= radius:
		return Vector2(INF, -INF)
	var half := sqrt(radius * radius - dx * dx)
	return Vector2(centre.y - half, centre.y + half)
