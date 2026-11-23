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
## On a phone (`TouchTopRow.applies`) the keep circles are pages of the one bottom row instead
## (#1197): `TouchPager.pages` puts them between the downed options and the payers, each page in
## the action row's own slots (`TouchLayout.button_center`) at its circle size, and nothing is
## drawn between the status band and the row. The status, price and last-result lines are one
## line in the status band (`band_line`, drawn by `TouchBottomRow.draw_band`).
##
## Insets are `Vector4(left, top, right, bottom)`. A left inset under `LEFT_PX`
## is absorbed by the band's own margin; a larger one pushes the band right. The
## top inset is not applied: the band's vertical budget against the stick has
## only a few pixels spare, and a landscape device reports about none. A right
## inset moves the grid left, so the band drops columns rather than ever coming
## within a hit margin of it. Guaranteed for `size >= 1152x648`, a bottom inset
## no larger than `TouchControls.GESTURE_GUARD_PX`, any top inset, and
## `max(LEFT_PX, left) + right <= 450`. In row mode `insets.w` is the bottom margin.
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


## The circles that fit. In row mode the bottom row pages every entry, so this is not read there.
static func capacity(size: Vector2, insets: Vector4) -> int:
	return columns(size, insets) * ROWS


## `insets` with `bottom_margin` as the bottom inset: the one number the row-mode layout reads
## from `insets.w`.
static func with_bottom_margin(insets: Vector4, bottom_margin: float) -> Vector4:
	return Vector4(insets.x, insets.y, insets.z, bottom_margin)


## A keep circle's radius: the action row's circles' on a phone, `RADIUS_PX` elsewhere.
static func circle_radius(size: Vector2, insets: Vector4) -> float:
	if TouchTopRow.applies(size, insets):
		return TouchControls.BUTTON_RADIUS_PX * TouchBottomRow.scale_for(size, insets, insets.w)
	return RADIUS_PX


## Item `index`'s centre; on a phone `index` is the page-local slot of the bottom row.
static func center(index: int, size: Vector2, insets: Vector4) -> Vector2:
	if TouchTopRow.applies(size, insets):
		return TouchLayout.button_center(index, size, insets, insets.w)
	var count := columns(size, insets)
	return Vector2(
		left_px(insets) + RADIUS_PX + float(index % count) * STEP_PX,
		TOP_PX + RADIUS_PX + float(index / count) * STEP_PX
	)


## The y under the circles the text lines start below.
static func band_bottom(_size: Vector2, _insets: Vector4) -> float:
	return BAND_BOTTOM_PX


## The x the text lines start at.
static func text_left(_size: Vector2, insets: Vector4) -> float:
	return left_px(insets)


## The entry whose circle is nearest `at` and within reach of it, or an empty dictionary. Off a
## phone the reach is the radius, no hit margin: the circles touch, so neighbours never share a
## hit zone. On a phone it is the radius plus a hit margin, as for the action circles beside it.
static func entry_at(
	at: Vector2, entries: Array[Dictionary], size: Vector2, insets: Vector4
) -> Dictionary:
	var reach := circle_radius(size, insets)
	if TouchTopRow.applies(size, insets):
		reach += TouchControls.BUTTON_HIT_MARGIN_PX
	var best: Dictionary = {}
	var best_distance := INF
	for index: int in entries.size():
		var distance := at.distance_to(center(index, size, insets))
		if distance <= reach and distance < best_distance:
			best = entries[index]
			best_distance = distance
	return best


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


## The phone's one status-band line while downed: the non-empty parts of the keep status, the
## price and the last `result`, joined by `TurnStatus.SEP`. On a keep page (`keep_page`) it leads
## with the keep status; elsewhere with the result.
static func band_line(row: DownedKeepRow, result: String, keep_page: bool) -> String:
	var keep_parts: Array[String] = [status_line(row), price_line(row)]
	var parts: Array[String] = [result]
	if keep_page:
		keep_parts.append(result)
		parts = keep_parts
	else:
		parts.append_array(keep_parts)
	var shown := PackedStringArray()
	for part: String in parts:
		if not part.is_empty():
			shown.append(part)
	return TurnStatus.SEP.join(shown)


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
## row is hidden, and on a phone, where the lines are in the status band.
static func text_blocks(
	font: Font, row: DownedKeepRow, size: Vector2, insets: Vector4
) -> Array[Dictionary]:
	var blocks: Array[Dictionary] = []
	if not row.shown() or TouchTopRow.applies(size, insets):
		return blocks
	var left := text_left(size, insets)
	var top := band_bottom(size, insets) + TEXT_GAP_PX
	for line: String in [status_line(row), price_line(row)]:
		if line.is_empty():
			continue
		var bottom := top + font.get_height(TEXT_FONT_SIZE)
		var text := fit(font, line, TEXT_FONT_SIZE, text_width(size, insets))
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
## still gets its status line, as the panel's label does. On a phone the circles are the bottom
## row's current keep page and there are no text lines here.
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
	var radius := circle_radius(canvas.size, insets)
	for index: int in entries.size():
		var entry := entries[index]
		var at := center(index, canvas.size, insets)
		var color := (
			TouchControls.BUTTON_ACTIVE_COLOR if row.is_on(entry) else TouchControls.BUTTON_COLOR
		)
		canvas.draw_circle(at, radius, color)
		canvas.draw_arc(at, radius, 0.0, TAU, 32, TouchControls.BUTTON_RING_COLOR, 2.0)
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
