class_name TouchKeepLayout
extends RefCounted

## Where the touch surface draws a downed body's keep row (RFC 0011
## B1b), and what a tap on it hits. Static and value-taking, like
## `TouchControls.safe_area_insets`, so the geometry is testable without a node
## and `touch_controls.gd` stays under its line ceiling.
##
## The right-hand grid has no room left: the five downed options fill rows 0-1,
## the payer row starts at row 2, and row 3 is already clipped at a device's
## bottom margin. So the keep circles go in the free band above the D-pad,
## smaller than the grid's, six to a row and two rows deep, with the status and
## price lines under them and above the stick. The rules are `DownedKeepRow`'s;
## this only places and draws them (D-INPUT).
##
## Insets are `Vector4(left, top, right, bottom)`. A left inset under `LEFT_PX`
## is absorbed by the band's own margin; a larger one pushes the band right. The
## top inset is not applied: the band's vertical budget against the stick has
## only a few pixels spare, and a landscape device reports about none. A right
## inset moves the grid left, so the band drops columns rather than ever coming
## within a hit margin of it. Guaranteed for `size >= 1152x648`, a bottom inset
## no larger than `TouchControls.GESTURE_GUARD_PX`, any top inset, and
## `max(LEFT_PX, left) + right <= 450`.
##
## `TouchControls`' constants are read by class name inside function bodies,
## never preloaded or folded into a const here, so the two classes never form a
## load cycle.

const RADIUS_PX := 36.0
const STEP_PX := 72.0
## The widest row; a side inset can leave fewer (`columns`).
const COLUMNS := 6
const ROWS := 2
## The circles at full width: 11 skills and the buy, or 12 skills. Paging a
## longer ledger is a follow-up.
const CAPACITY := COLUMNS * ROWS
## On a phone (`TouchTopRow.applies`) the band is one row of these circles under the status band,
## and pages (`TouchPager`) where the options outnumber the circles it holds (#1194). The pager
## target at the row's right end is this wide, with this gap to the last circle.
const ROW_MODE_ROWS := 1
const PAGER_W_PX := UITokens.BUTTON_HEIGHT_TOUCH
const PAGER_GAP_PX := float(UITokens.SPACE_1)
const LEFT_PX := 56.0
const TOP_PX := 8.0
const BAND_BOTTOM_PX := TOP_PX + 2.0 * RADIUS_PX + STEP_PX * (ROWS - 1)
## The longest cut of a name that fits a circle at `TouchControls.LABEL_FONT_SIZE`,
## one fewer once its click order is in front of it. Measured, not estimated:
## `test_touch_keep_labels_fit_inside_their_circle` is the gate.
const NAME_CHARS := 5
const TEXT_FONT_SIZE := 12
const TEXT_GAP_PX := 4.0
## The widest a text line may run: the band's x 56-520.
const PRICE_WIDTH_PX := 464.0
const BUY_LABEL := "keep +1"
const ORDER_LABEL := "%d %s"
const ELLIPSIS := "…"


static func left_px(insets: Vector4) -> float:
	return maxf(LEFT_PX, insets.x)


## The centre x of the right-hand grid's first column (600 at 1152 wide, no
## insets), using the same shared geometry helper as `TouchControls`. It passes the bottom
## inset as the bottom margin, the only bottom information it holds, so it is exact wherever
## the gesture guard is off, and with the guard on wherever the width (not the height) sets the
## compact scale, 844x390 included. Where the height binds it can sit up to about 7 px right
## of the grid, only below the 1152x648 guarantee above, and `test_touch_compact.gd` pins it.
static func grid_left_x(size: Vector2, insets: Vector4) -> float:
	return TouchControls._grid_column_x(size, insets, 0, insets.w)


## As many columns as keep the last one's centre a full hit margin left of the
## grid's first column, whatever the vertical offset, from one to `COLUMNS`. On a phone it is the
## one row's circles between `_first_x` and `_edge_x`, less the pager target when `paged`.
static func columns(size: Vector2, insets: Vector4, paged := false) -> int:
	if TouchTopRow.applies(size, insets):
		var pager := PAGER_W_PX + PAGER_GAP_PX if paged else 0.0
		var span := _edge_x(size, insets) - pager - RADIUS_PX - _first_x(size, insets)
		return clampi(floori(span / STEP_PX) + 1, 1, CAPACITY)
	var clearance := TouchControls.BUTTON_RADIUS_PX + TouchControls.BUTTON_HIT_MARGIN_PX + RADIUS_PX
	var span := grid_left_x(size, insets) - clearance - left_px(insets) - RADIUS_PX
	return clampi(floori(span / STEP_PX) + 1, 1, COLUMNS)


## The circles that fit. On a phone, `total` options fit one row when they are no more than it
## holds, else a page holds what is left of the row after the pager target.
static func capacity(size: Vector2, insets: Vector4, total := 0) -> int:
	if TouchTopRow.applies(size, insets):
		var whole := columns(size, insets)
		return whole if total <= whole else columns(size, insets, true)
	return columns(size, insets) * ROWS


## `insets` with `bottom_margin` as the bottom inset: the one number the row-mode layout reads
## from `insets.w`.
static func with_bottom_margin(insets: Vector4, bottom_margin: float) -> Vector4:
	return Vector4(insets.x, insets.y, insets.z, bottom_margin)


## Item `index`'s centre; on a phone `index` is the page-local slot.
static func center(index: int, size: Vector2, insets: Vector4) -> Vector2:
	var count := columns(size, insets)
	if TouchTopRow.applies(size, insets):
		return Vector2(
			_first_x(size, insets) + float(index % count) * STEP_PX, _top(size, insets) + RADIUS_PX
		)
	return Vector2(
		left_px(insets) + RADIUS_PX + float(index % count) * STEP_PX,
		TOP_PX + RADIUS_PX + float(index / count) * STEP_PX
	)


## The keep row's pager target on a phone: at the row's right end, circle height. Empty elsewhere.
static func pager_rect(size: Vector2, insets: Vector4) -> Rect2:
	if not TouchTopRow.applies(size, insets):
		return Rect2()
	return Rect2(
		Vector2(_edge_x(size, insets) - PAGER_W_PX, _top(size, insets)),
		Vector2(PAGER_W_PX, 2.0 * RADIUS_PX)
	)


## The y under the circles the text lines start below.
static func band_bottom(size: Vector2, insets: Vector4) -> float:
	if TouchTopRow.applies(size, insets):
		return _top(size, insets) + ROW_MODE_ROWS * 2.0 * RADIUS_PX
	return BAND_BOTTOM_PX


## The x the text lines start at: on a phone, right of the stick zone.
static func text_left(size: Vector2, insets: Vector4) -> float:
	if not TouchTopRow.applies(size, insets):
		return left_px(insets)
	var stick := TouchLayout.stick_center(size, insets, insets.w)
	var reach := TouchControls.STICK_RADIUS_PX * TouchLayout.scale_for(size, insets, insets.w)
	return maxf(
		_first_x(size, insets) - RADIUS_PX, stick.x + reach + TouchControls.BUTTON_HIT_MARGIN_PX
	)


## The circles' top: the band's top on a desktop, a hit margin under the status band on a phone.
static func _top(size: Vector2, insets: Vector4) -> float:
	if not TouchTopRow.applies(size, insets):
		return TOP_PX
	return TouchTopRow.band_rect(size, insets).end.y + TouchControls.BUTTON_HIT_MARGIN_PX


## The first circle's centre x on a phone: right of the left margin and of the stick zone (every
## D-pad button is inside it) at the circles' height.
static func _first_x(size: Vector2, insets: Vector4) -> float:
	var x := left_px(insets) + RADIUS_PX
	if not TouchTopRow.applies(size, insets):
		return x
	var stick := TouchLayout.stick_center(size, insets, insets.w)
	var scale := TouchLayout.scale_for(size, insets, insets.w)
	var hit := TouchControls.BUTTON_HIT_MARGIN_PX
	var clear := TouchControls.STICK_RADIUS_PX * scale + hit + RADIUS_PX
	var dy := _top(size, insets) + RADIUS_PX - stick.y
	if absf(dy) < clear:
		x = maxf(x, stick.x + sqrt(clear * clear - dy * dy))
	return x


## True when the phone's keep band is clear of the action row's circle tops and its pager, so only
## the screen edge limits it.
static func _vertically_clear(size: Vector2, insets: Vector4) -> bool:
	var bottom := _top(size, insets) + 2.0 * RADIUS_PX + TouchControls.BUTTON_HIT_MARGIN_PX
	return bottom <= TouchBottomRow.circle_top_y(size, insets, insets.w)


## The right limit of the phone's keep row: the screen edge when it is vertically clear of the
## action row, else the action pager target's left edge less a hit margin.
static func _edge_x(size: Vector2, insets: Vector4) -> float:
	if _vertically_clear(size, insets):
		return size.x - insets.z
	var pager := TouchBottomRow.pager_rect(size, insets, insets.w)
	return pager.position.x - TouchControls.BUTTON_HIT_MARGIN_PX


## The entry whose circle contains `at`, or an empty dictionary. No hit margin:
## the circles touch, so neighbours never share a hit zone.
static func entry_at(
	at: Vector2, entries: Array[Dictionary], size: Vector2, insets: Vector4
) -> Dictionary:
	for index: int in entries.size():
		if at.distance_to(center(index, size, insets)) <= RADIUS_PX:
			return entries[index]
	return {}


## Inert stub for #1197.
static func circle_radius(size: Vector2, insets: Vector4) -> float:
	assert(size.x >= 0.0 or insets.x >= 0.0)
	return RADIUS_PX


## Inert stub for #1197.
static func band_line(row: DownedKeepRow, result: String, keep_page: bool) -> String:
	assert(row != null or result.is_empty() or keep_page)
	return ""


static func label(entry: Dictionary, row: DownedKeepRow) -> String:
	if entry == DownedKeepRow.buy_entry():
		return BUY_LABEL
	var skill_name := row.name_of(entry)
	var order := row.order_of(entry)
	if order > 0:
		return ORDER_LABEL % [order, skill_name.left(NAME_CHARS - 1)]
	return skill_name.left(NAME_CHARS)


static func status_line(row: DownedKeepRow) -> String:
	return row.status_line() if row.shown() else ""


static func price_line(row: DownedKeepRow) -> String:
	if not row.entries().has(DownedKeepRow.buy_entry()):
		return ""
	return RunSlots.PRICE_LINE % row.price()


## How wide a text line may run: to x 520 at most, and never into the hit
## region of the grid's first column, which a right inset moves left. On a phone it runs from
## `text_left`, and a line whose bottom (`block_bottom`) plus a hit margin is below the action
## row's tops also stops short of the action pager target.
static func text_width(size: Vector2, insets: Vector4, block_bottom := 0.0) -> float:
	if TouchTopRow.applies(size, insets):
		var left := text_left(size, insets)
		var right := minf(left + PRICE_WIDTH_PX, size.x - insets.z)
		var hit := TouchControls.BUTTON_HIT_MARGIN_PX
		if block_bottom + hit > TouchBottomRow.circle_top_y(size, insets, insets.w):
			right = minf(right, TouchBottomRow.pager_rect(size, insets, insets.w).position.x - hit)
		return maxf(0.0, right - left)
	var grid_hit_edge := (
		grid_left_x(size, insets)
		- (TouchControls.BUTTON_RADIUS_PX + TouchControls.BUTTON_HIT_MARGIN_PX)
	)
	return minf(LEFT_PX + PRICE_WIDTH_PX, grid_hit_edge) - left_px(insets)


## `text` as it fits `max_px`: unchanged when it does, else the longest start of
## it with `ELLIPSIS` after, or empty when not even that fits. Clipped, never
## wrapped, so a line never grows into the one below it.
static func fit(font: Font, text: String, font_size: int, max_px: float) -> String:
	if _width(font, text, font_size) <= max_px:
		return text
	for count: int in range(text.length() - 1, 0, -1):
		var clipped := text.left(count) + ELLIPSIS
		if _width(font, clipped, font_size) <= max_px:
			return clipped
	return ELLIPSIS if _width(font, ELLIPSIS, font_size) <= max_px else ""


## The status line, then the price line while the buy is on offer, each one
## line under the band, placed from the font's own metrics. Each block is
## `{text, position (baseline-left), top, bottom, left, right}`. Empty while the
## row is hidden.
static func text_blocks(
	font: Font, row: DownedKeepRow, size: Vector2, insets: Vector4
) -> Array[Dictionary]:
	var blocks: Array[Dictionary] = []
	if not row.shown():
		return blocks
	var left := text_left(size, insets)
	var top := band_bottom(size, insets) + TEXT_GAP_PX
	for line: String in [status_line(row), price_line(row)]:
		if line.is_empty():
			continue
		var bottom := top + font.get_height(TEXT_FONT_SIZE)
		var text := fit(font, line, TEXT_FONT_SIZE, text_width(size, insets, bottom))
		(
			blocks
			. append(
				{
					"text": text,
					"position": Vector2(left, top + font.get_ascent(TEXT_FONT_SIZE)),
					"top": top,
					"bottom": bottom,
					"left": left,
					"right": left + _width(font, text, TEXT_FONT_SIZE),
				}
			)
		)
		top = bottom + TEXT_GAP_PX
	return blocks


## Draws the circles, their labels through `draw_label` (the canvas's own label
## helper), and each text line with its own call. A shown row with no circles
## still gets its status line, as the panel's label does.
static func draw(
	canvas: Control,
	font: Font,
	entries: Array[Dictionary],
	row: DownedKeepRow,
	insets: Vector4,
	draw_label: Callable
) -> void:
	if not row.shown():
		return
	for index: int in entries.size():
		var entry := entries[index]
		var at := center(index, canvas.size, insets)
		var color := (
			TouchControls.BUTTON_ACTIVE_COLOR if row.is_on(entry) else TouchControls.BUTTON_COLOR
		)
		canvas.draw_circle(at, RADIUS_PX, color)
		canvas.draw_arc(at, RADIUS_PX, 0.0, TAU, 32, TouchControls.BUTTON_RING_COLOR, 2.0)
		draw_label.call(font, at, label(entry, row))
	for block: Dictionary in text_blocks(font, row, canvas.size, insets):
		var at: Vector2 = block["position"]
		var text := String(block["text"])
		canvas.draw_string(
			font,
			at + Vector2(2.0, 2.0),
			text,
			HORIZONTAL_ALIGNMENT_LEFT,
			-1.0,
			TEXT_FONT_SIZE,
			TouchControls.BUTTON_TEXT_SHADOW_COLOR
		)
		canvas.draw_string(
			font,
			at,
			text,
			HORIZONTAL_ALIGNMENT_LEFT,
			-1.0,
			TEXT_FONT_SIZE,
			TouchControls.BUTTON_TEXT_COLOR
		)


static func _width(font: Font, text: String, font_size: int) -> float:
	return font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, font_size).x
