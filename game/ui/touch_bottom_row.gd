class_name TouchBottomRow
extends RefCounted

## The phone bottom row (#1194). Where `TouchTopRow.applies`, the action grid is one row of up to
## four circles on the bottom margin, right of the D-pad, and today's grid rows are pages of it a
## swipe or a pager target moves between. This holds the row's geometry (one scale for pad, D-pad
## and circles), the pager target's rect, the typed hit test the controls' touch path asks, and
## the pager's drawing. A downed body's keep choices are pages of this one row, with no keep pager
## target of their own, and their status, price and result are one line in the status band
## (`band_block`, `draw_band`, #1197).
##
## Static and value-taking, like `TouchTopRow` and `TouchKeepLayout`, so the geometry is testable
## without a node and `touch_controls.gd` stays under its line ceiling. Constants alias other
## classes' constants only; `TouchControls`, `TouchLayout` and `TouchKeepLayout` never read this
## class's, and functions here read other classes by name inside their bodies. Insets are
## `Vector4(left, top, right, bottom)`; `bottom_margin` is the gesture guard or bottom inset.

const PAGER_W_PX := UITokens.BUTTON_HEIGHT_TOUCH
const PAGER_GAP_PX := float(UITokens.SPACE_2)
## A hostile one step right of the player stands this far above the row: half a 24 px body at the
## worst-case world zoom, and a gap.
const HOSTILE_REACH_PX := (
	12.0 * PlayerCameraRig.CAMERA_ZOOM_MULTIPLIER * PlayerCameraRig.CAMERA_MAX_ZOOM
	+ float(UITokens.SPACE_1)
)
const ROW_BOTTOM_PX := TouchControls.BUTTON_BOTTOM_MARGIN_PX
## The D-pad centre's rise above the bottom margin at full size: the lowest D-pad button's bottom
## is on the row's baseline.
const STICK_RISE_PX := (
	ROW_BOTTOM_PX
	+ TouchControls.TURN_MOVE_BUTTON_OFFSET_PX
	+ TouchControls.TURN_MOVE_BUTTON_RADIUS_PX
)
## The pad's full-size height above the bottom margin: its centre's rise and its drawn radius.
const PAD_HEIGHT_PX := STICK_RISE_PX + TouchCluster.PAD_DRAWN_RADIUS_PX
## The pad's foot below the lowest D-pad button at full size, leaving room for the guard gap.
const PAD_FOOT_PX := STICK_RISE_PX - TouchCluster.PAD_DRAWN_RADIUS_PX
const PAD_GUARD_GAP_PX := float(UITokens.SPACE_1)
## The row's full-size width from the right safe inset: the right margin, then four circles.
const ROW_SPAN_PX := (
	TouchControls.BUTTON_EDGE_MARGIN_PX
	+ TouchControls.BUTTON_RADIUS_PX * 2.0
	+ (
		float(TouchControls.BUTTON_COLUMNS - 1)
		* (TouchControls.BUTTON_RADIUS_PX * 2.0 + TouchControls.BUTTON_GAP_PX)
	)
)
## The circles' full-size height above the bottom margin.
const ROW_HEIGHT_PX := ROW_BOTTOM_PX + TouchControls.BUTTON_RADIUS_PX * 2.0
## The pad's right edge at full size from the left safe inset, and the room the pager target takes
## with its two gaps: what the width fit reserves besides the row.
const PAD_RIGHT_PX := (
	TouchControls.STICK_EDGE_MARGIN_PX
	+ TouchControls.STICK_RADIUS_PX
	+ TouchCluster.PAD_DRAWN_RADIUS_PX
)
const BACK_LABEL := "Back"
const NEXT_LABEL := "›"
const PAGE_LABEL := "%d/%d"


## The one scale for the pad, the D-pad and the circles: the largest at which the pad's top clears
## the band, the circles' tops clear a hostile one step right of the player, and the pad, the pager
## target and the row fit across, never under `TouchTopRow.MIN_SCALE` and never over 1.
static func scale_for(viewport: Vector2, insets: Vector4, bottom_margin: float) -> float:
	var fit_y := (
		(viewport.y - bottom_margin - TouchTopRow.cluster_top(viewport, insets)) / PAD_HEIGHT_PX
	)
	var fit_row := (viewport.y * 0.5 - bottom_margin - HOSTILE_REACH_PX) / ROW_HEIGHT_PX
	var fit_x := (
		(viewport.x - insets.x - insets.z - PAGER_W_PX - 2.0 * PAGER_GAP_PX)
		/ (PAD_RIGHT_PX + ROW_SPAN_PX)
	)
	return clampf(minf(fit_y, minf(fit_row, fit_x)), TouchTopRow.MIN_SCALE, 1.0)


## How far the stick and pad drop below the baseline so the pad clears the status band (#1196).
## Non-zero only in the phone row mode at the floor scale, where the pad cannot shrink further: it
## drops by the gap between the band and its top. 0.0 everywhere else. The action row remains
## clear because its circles are horizontally disjoint from the pad.
static func pad_drop(viewport: Vector2, insets: Vector4, bottom_margin: float) -> float:
	if not TouchTopRow.applies(viewport, insets):
		return 0.0
	var scale := scale_for(viewport, insets, bottom_margin)
	if not is_equal_approx(scale, TouchTopRow.MIN_SCALE):
		return 0.0
	var pad_top := viewport.y - bottom_margin - PAD_HEIGHT_PX * scale
	var need := TouchTopRow.cluster_top(viewport, insets) - pad_top
	var room := PAD_FOOT_PX * scale - PAD_GUARD_GAP_PX
	return clampf(need, 0.0, maxf(room, 0.0))


## The stick and D-pad centre: at the left safe inset, its bottom on the row's baseline, plus the
## floor-scale drop that clears the status band (`pad_drop`).
static func stick_center(viewport: Vector2, insets: Vector4, bottom_margin: float) -> Vector2:
	var scale := scale_for(viewport, insets, bottom_margin)
	var edge := TouchControls.STICK_EDGE_MARGIN_PX + TouchControls.STICK_RADIUS_PX
	var drop := pad_drop(viewport, insets, bottom_margin)
	return Vector2(
		insets.x + edge * scale, viewport.y - bottom_margin - STICK_RISE_PX * scale + drop
	)


## The y the circles' bottoms and the D-pad's lowest button bottom share.
static func baseline_y(viewport: Vector2, insets: Vector4, bottom_margin: float) -> float:
	return viewport.y - bottom_margin - ROW_BOTTOM_PX * scale_for(viewport, insets, bottom_margin)


## The y of the circles' tops, which is also the action pager target's top.
static func circle_top_y(viewport: Vector2, insets: Vector4, bottom_margin: float) -> float:
	return viewport.y - bottom_margin - ROW_HEIGHT_PX * scale_for(viewport, insets, bottom_margin)


## The action row's pager target: `PAGER_W_PX` wide and circle-diameter tall, left of the row with a
## gap. Reserved whether or not it is drawn, so the geometry is stable.
static func pager_rect(viewport: Vector2, insets: Vector4, bottom_margin: float) -> Rect2:
	var scale := scale_for(viewport, insets, bottom_margin)
	var left := viewport.x - insets.z - ROW_SPAN_PX * scale - PAGER_GAP_PX - PAGER_W_PX
	return Rect2(
		Vector2(left, circle_top_y(viewport, insets, bottom_margin)),
		Vector2(PAGER_W_PX, TouchControls.BUTTON_RADIUS_PX * 2.0 * scale)
	)


## Where a touch belongs to the action row: the circles plus a hit margin, and the pager target.
static func row_rect(viewport: Vector2, insets: Vector4, bottom_margin: float) -> Rect2:
	var scale := scale_for(viewport, insets, bottom_margin)
	var hit := TouchControls.BUTTON_HIT_MARGIN_PX
	var left := pager_rect(viewport, insets, bottom_margin).position.x
	var right := viewport.x - insets.z - TouchControls.BUTTON_EDGE_MARGIN_PX * scale + hit
	var top := circle_top_y(viewport, insets, bottom_margin) - hit
	var bottom := baseline_y(viewport, insets, bottom_margin) + hit
	return Rect2(Vector2(left, top), Vector2(minf(right, viewport.x) - left, bottom - top))


## The action pager target as a pseudo-disc (`{center, radius}`): half its diagonal, so the open
## list and the status strip keep clear of it.
static func pager_disc(viewport: Vector2, insets: Vector4, bottom_margin: float) -> Dictionary:
	var rect := pager_rect(viewport, insets, bottom_margin)
	return {"center": rect.get_center(), "radius": rect.size.length() * 0.5}


## The typed hit of a touch at `at` in row mode, or `{}` when it is none of the row's: the pager
## target; a social circle, a payer circle (`social` and `payer` are what the controls' own tests
## found at `at`), a keep circle on a keep page, or an action circle (`button`); then the swipe
## region when the row can page. A press in the swipe region on no circle is `KIND_NONE`, never
## an aim pointer.
static func hit_at(
	controls: TouchControls, at: Vector2, social: String, payer: Dictionary, button: String
) -> Dictionary:
	var size := controls.size
	var insets := controls.safe_insets()
	var bottom := controls.safe_bottom_margin()
	if not TouchTopRow.applies(size, insets):
		return {}
	var row := TouchPager.ROW_ACTION
	if controls.row_pager.visible() and pager_rect(size, insets, bottom).has_point(at):
		return TouchPager.make_hit(TouchPager.KIND_PAGER, null, row)
	if not social.is_empty():
		return TouchPager.make_hit(TouchPager.KIND_SOCIAL, social, row)
	if not payer.is_empty():
		return TouchPager.make_hit(TouchPager.KIND_PAYER, payer, row)
	var keep := TouchKeepLayout.entry_at(
		at, controls.downed_keep_actions(), size, TouchKeepLayout.with_bottom_margin(insets, bottom)
	)
	if not keep.is_empty():
		return TouchPager.make_hit(TouchPager.KIND_KEEP, keep, row)
	if not button.is_empty():
		return TouchPager.make_hit(TouchPager.KIND_ACTION, button, row)
	if controls.row_pager.count() > 1 and row_rect(size, insets, bottom).has_point(at):
		return TouchPager.make_hit(TouchPager.KIND_NONE, null, row)
	return {}


## The keep row's entries for one frame. Outside row mode: as many as `TouchKeepLayout` has room
## for. In row mode: the current page's slice when the one bottom row is on a keep page (#1197),
## synced through `visible_button_actions` so every reader sees the same page.
static func keep_entries(controls: TouchControls, row: DownedKeepRow) -> Array[Dictionary]:
	var size := controls.size
	var insets := controls.safe_insets()
	if not TouchTopRow.applies(size, insets):
		var keep_insets := TouchKeepLayout.with_bottom_margin(insets, controls.safe_bottom_margin())
		return row.entries(TouchKeepLayout.capacity(size, keep_insets))
	controls.visible_button_actions()
	return controls.row_pager.entries_shown(TouchPager.KIND_KEEP, row.entries())


## The downed body's status-band line in row mode, `{text, rect}`, or `{}` off a phone or when
## there is nothing to say: `TouchKeepLayout.band_line` fitted by the #1190/#1192 ladder
## (`TouchLayout.status_avail`, `status_text`, `status_rect`, then `status_text` against the
## rect), clipped with an ellipsis and never wrapped.
static func band_block(
	controls: TouchControls, font: Font, row: DownedKeepRow, result: String
) -> Dictionary:
	if not TouchTopRow.applies(controls.size, controls.safe_insets()):
		return {}
	controls.visible_button_actions()
	var keep_page := String(controls.row_pager.current().get("kind", "")) == TouchPager.KIND_KEEP
	var text := TouchKeepLayout.band_line(row, result, keep_page)
	if text.is_empty():
		return {}
	var measure := func(line: String) -> float:
		return (
			font
			. get_string_size(line, HORIZONTAL_ALIGNMENT_LEFT, -1.0, TouchControls.LABEL_FONT_SIZE)
			. x
		)
	text = TouchLayout.status_text(text, TouchLayout.status_avail(controls), measure)
	var rect := TouchLayout.status_rect(controls, float(measure.call(text)))
	text = TouchLayout.status_text(text, rect.size.x - TouchLayout.STATUS_PAD_PX * 2.0, measure)
	return {"text": text, "rect": rect}


## Draws `band_block` as the turn status line is drawn: the ground overlay, the ring, and the
## label through `draw_label`.
static func draw_band(
	controls: TouchControls, font: Font, row: DownedKeepRow, result: String, draw_label: Callable
) -> void:
	var block := band_block(controls, font, row, result)
	if block.is_empty():
		return
	var rect: Rect2 = block["rect"]
	controls.draw_rect(rect, UITokens.GROUND_OVERLAY, true)
	controls.draw_rect(rect, TouchControls.BUTTON_RING_COLOR, false, 2.0)
	draw_label.call(font, rect.position + rect.size * 0.5, String(block["text"]))


## True when `at` is on a pager target the controls draw, so the tap node leaves it alone.
static func claims(controls: TouchControls, at: Vector2) -> bool:
	for target: Dictionary in pager_targets(controls):
		if (target["rect"] as Rect2).has_point(at):
			return true
	return false


## A pager target: a box with a chevron over the `page + 1` of `count` numerals, or `Back` while
## the social overlay is up.
static func draw_pager(
	canvas: Control,
	font: Font,
	rect: Rect2,
	page: int,
	count: int,
	back: bool,
	draw_label: Callable
) -> void:
	canvas.draw_rect(rect, TouchControls.BUTTON_COLOR, true)
	canvas.draw_rect(rect, TouchControls.BUTTON_RING_COLOR, false, 2.0)
	var middle := rect.get_center()
	if back:
		draw_label.call(font, middle, BACK_LABEL)
		return
	draw_label.call(font, middle - Vector2(0.0, rect.size.y * 0.2), NEXT_LABEL)
	draw_label.call(font, middle + Vector2(0.0, rect.size.y * 0.2), PAGE_LABEL % [page + 1, count])


## The pager targets on show, `{rect, page, count, back}`: the one row's, while it shows. A
## downed body's keep pages are pages of that row, so there is no second target (#1197).
static func pager_targets(controls: TouchControls) -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	var size := controls.size
	var insets := controls.safe_insets()
	if not TouchTopRow.applies(size, insets):
		return out
	var action := controls.row_pager
	if action.visible():
		out.append(
			{
				"rect": pager_rect(size, insets, controls.safe_bottom_margin()),
				"page": action.page(),
				"count": action.count(),
				"back": action.overlay()
			}
		)
	return out


## Draws every pager target on show.
static func draw_pagers(controls: TouchControls, font: Font, draw_label: Callable) -> void:
	for target: Dictionary in pager_targets(controls):
		var rect: Rect2 = target["rect"]
		var count: int = target["count"]
		draw_pager(controls, font, rect, target["page"], count, target["back"], draw_label)
