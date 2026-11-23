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
## grid's first column, whatever the vertical offset, from one to `COLUMNS`.
static func columns(size: Vector2, insets: Vector4) -> int:
	var clearance := TouchControls.BUTTON_RADIUS_PX + TouchControls.BUTTON_HIT_MARGIN_PX + RADIUS_PX
	var span := grid_left_x(size, insets) - clearance - left_px(insets) - RADIUS_PX
	return clampi(floori(span / STEP_PX) + 1, 1, COLUMNS)


static func capacity(size: Vector2, insets: Vector4, _total := 0) -> int:
	return columns(size, insets) * ROWS


## `insets` with `bottom_margin` as the bottom inset: the one number the row-mode layout reads
## from `insets.w`.
static func with_bottom_margin(insets: Vector4, bottom_margin: float) -> Vector4:
	return Vector4(insets.x, insets.y, insets.z, bottom_margin)


static func band_bottom(_size: Vector2, _insets: Vector4) -> float:
	return BAND_BOTTOM_PX


static func text_left(_size: Vector2, insets: Vector4) -> float:
	return left_px(insets)


static func pager_rect(_size: Vector2, _insets: Vector4) -> Rect2:
	return Rect2()


static func center(index: int, size: Vector2, insets: Vector4) -> Vector2:
	var count := columns(size, insets)
	return Vector2(
		left_px(insets) + RADIUS_PX + float(index % count) * STEP_PX,
		TOP_PX + RADIUS_PX + float(index / count) * STEP_PX
	)


## The entry whose circle contains `at`, or an empty dictionary. No hit margin:
## the circles touch, so neighbours never share a hit zone.
static func entry_at(
	at: Vector2, entries: Array[Dictionary], size: Vector2, insets: Vector4
) -> Dictionary:
	for index: int in entries.size():
		if at.distance_to(center(index, size, insets)) <= RADIUS_PX:
			return entries[index]
	return {}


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
## region of the grid's first column, which a right inset moves left.
static func text_width(size: Vector2, insets: Vector4) -> float:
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
	var left := left_px(insets)
	var width := text_width(size, insets)
	var top := BAND_BOTTOM_PX + TEXT_GAP_PX
	for line: String in [status_line(row), price_line(row)]:
		if line.is_empty():
			continue
		var text := fit(font, line, TEXT_FONT_SIZE, width)
		var bottom := top + font.get_height(TEXT_FONT_SIZE)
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
