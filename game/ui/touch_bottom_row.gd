class_name TouchBottomRow
extends RefCounted

## The phone bottom row (#1194). Where `TouchTopRow.applies`, the action grid is one row of up to
## four circles on the bottom margin, right of the D-pad, and today's grid rows are pages of it a
## swipe or a pager target moves between. This holds the row's geometry (one scale for pad, D-pad
## and circles), the pager targets' rects, the typed hit test the controls' touch path asks, and
## the pagers' drawing, for the action row and for the downed keep row.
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
## The pad's foot below its centre at full size: the pad's drawn bottom sits this far under the
## D-pad's lowest button bottom, so the room under the pad is this much less the guard gap.
const PAD_FOOT_PX := STICK_RISE_PX - TouchCluster.PAD_DRAWN_RADIUS_PX
## The gap the pad keeps above the gesture guard when it drops (#1196).
const PAD_GUARD_GAP_PX := float(UITokens.SPACE_1)
const BACK_LABEL := "Back"
const NEXT_LABEL := "›"
const PAGE_LABEL := "%d/%d"
## The gesture guard the row-mode height floor is derived at: the bottom margin the ticket's
## acceptance viewports are pinned with (84 px).
const CLEAR_GUARD_PX := 84.0
## The status band's bottom edge at zero insets: the row's top margin, the pool row, the band gap
## and the strip's height. Insets move it down by their top inset only.
const CLEAR_BAND_BOTTOM_PX := (
	TouchTopRow.MARGIN_PX
	+ TouchTopRow.ROW_HEIGHT_PX
	+ TouchTopRow.BAND_GAP_PX
	+ TouchLayout.STATUS_HEIGHT_PX
)
## The smallest row-mode viewport height at which the 44 px floor pad, dropped by `pad_drop`,
## clears the status band above the gesture guard: pad top at the floor (`viewport.y - guard -
## PAD_HEIGHT_PX * MIN_SCALE`) plus the drop room (`PAD_FOOT_PX * MIN_SCALE - PAD_GUARD_GAP_PX`)
## reaches the band's bottom edge. About 294.6 px; pin whole viewports at `ceilf` of it. Below this
## height `scale_for` still keeps the 44 px floor, and the pad may meet the band there. That is the
## accepted limit: no real landscape phone is that short (568x320 is the
## smallest common one, 320 tall), and the ticket's pinned viewports (800x300, 844x340, 844x344)
## are all above it.
const MIN_CLEAR_HEIGHT_PX := (
	CLEAR_BAND_BOTTOM_PX
	+ CLEAR_GUARD_PX
	+ PAD_HEIGHT_PX * TouchTopRow.MIN_SCALE
	- (PAD_FOOT_PX * TouchTopRow.MIN_SCALE - PAD_GUARD_GAP_PX)
)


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
## drops by the gap between the band and its top, capped by the room under it, which is the
## pad's foot at the scale less the guard gap. 0.0 everywhere else.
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


## Where a touch belongs to the keep row: from its first circle's left edge to its pager target's
## right edge, circle height. `insets` carry the bottom margin in `w`, as `TouchKeepLayout` reads.
static func keep_row_rect(size: Vector2, insets: Vector4) -> Rect2:
	var left := TouchKeepLayout.center(0, size, insets).x - TouchKeepLayout.RADIUS_PX
	var pager := TouchKeepLayout.pager_rect(size, insets)
	return Rect2(
		Vector2(left, pager.position.y),
		Vector2(pager.end.x - left, 2.0 * TouchKeepLayout.RADIUS_PX)
	)


## The typed hit of a touch at `at` in row mode, or `{}` when it is none of a row's: the action
## pager target; a social circle, a payer circle or an action circle (`social`, `payer` and
## `button` are what the controls' own tests found at `at`); then the swipe region when the row can
## page. Then the keep circle, the keep pager target and the keep swipe region while the keep row
## pages. A press in a swipe region on no circle is `KIND_NONE`, never an aim pointer.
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
	if not button.is_empty():
		return TouchPager.make_hit(TouchPager.KIND_ACTION, button, row)
	if controls.row_pager.count() > 1 and row_rect(size, insets, bottom).has_point(at):
		return TouchPager.make_hit(TouchPager.KIND_NONE, null, row)
	return _keep_hit(controls, at)


## The keep row's hit, `{}` while it does not page.
static func _keep_hit(controls: TouchControls, at: Vector2) -> Dictionary:
	var entries := controls.downed_keep_actions()
	if entries.is_empty() or controls.keep_pager.count() <= 1:
		return {}
	var size := controls.size
	var insets := TouchKeepLayout.with_bottom_margin(
		controls.safe_insets(), controls.safe_bottom_margin()
	)
	var row := TouchPager.ROW_KEEP
	if TouchKeepLayout.pager_rect(size, insets).has_point(at):
		return TouchPager.make_hit(TouchPager.KIND_PAGER, null, row)
	var entry := TouchKeepLayout.entry_at(at, entries, size, insets)
	if not entry.is_empty():
		return TouchPager.make_hit(TouchPager.KIND_KEEP, entry, row)
	if keep_row_rect(size, insets).has_point(at):
		return TouchPager.make_hit(TouchPager.KIND_NONE, null, row)
	return {}


## The keep row's entries for one frame. Outside row mode: as many as `TouchKeepLayout` has room
## for. In row mode: every entry, paged into `pager` by the capacity that fits that many, and the
## current page's slice.
static func keep_entries(
	pager: TouchPager, row: DownedKeepRow, size: Vector2, insets: Vector4
) -> Array[Dictionary]:
	if not TouchTopRow.applies(size, insets):
		return row.entries(TouchKeepLayout.capacity(size, insets))
	var all := row.entries()
	var per_page := TouchKeepLayout.capacity(size, insets, all.size())
	pager.sync(TouchPager.chunks(TouchPager.KIND_KEEP, all.size(), per_page), "keep")
	var out: Array[Dictionary] = []
	var page := pager.current()
	if page.is_empty():
		return out
	var first: int = page["first"]
	for index: int in range(first, first + int(page["count"])):
		out.append(all[index])
	return out


## True when `at` is on a pager target the controls draw, so the tap node leaves it alone.
static func claims(controls: TouchControls, at: Vector2) -> bool:
	for target: Dictionary in pager_targets(controls):
		if (target["rect"] as Rect2).has_point(at):
			return true
	return false


## True in row mode while the pool panel's open list is up: the keep row yields to it.
static func list_open(controls: TouchControls) -> bool:
	if controls.player == null or not is_instance_valid(controls.player):
		return false
	if not TouchTopRow.applies(controls.size, controls.safe_insets()):
		return false
	var panel := controls.player.get_node_or_null(PlayerLocalSurfaces.POOL_PANEL_PATH) as PoolPanel
	return panel != null and panel.status_strip().list().is_open()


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


## The pager targets on show, `{rect, page, count, back}`: the action row's while it shows, then the
## keep row's while that pages.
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
	var keep := controls.keep_pager
	if not controls.downed_keep_actions().is_empty() and keep.count() > 1:
		var keep_insets := TouchKeepLayout.with_bottom_margin(insets, controls.safe_bottom_margin())
		out.append(
			{
				"rect": TouchKeepLayout.pager_rect(size, keep_insets),
				"page": keep.page(),
				"count": keep.count(),
				"back": false
			}
		)
	return out


## Draws every pager target on show.
static func draw_pagers(controls: TouchControls, font: Font, draw_label: Callable) -> void:
	for target: Dictionary in pager_targets(controls):
		var rect: Rect2 = target["rect"]
		var count: int = target["count"]
		draw_pager(controls, font, rect, target["page"], count, target["back"], draw_label)
