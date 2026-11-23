class_name TouchDownedResult
extends RefCounted

## The downed body's last result, drawn on the touch surface (#992): one line
## under the keep row's text, in the top-left band, or on a phone (`TouchTopRow.applies`) part of
## the one line in the status band (#1197, `TouchBottomRow.draw_band`). The line is
## `DownedPanel`'s own text (`DownedResult.line`), so the desktop panel and the touch surface say
## the same thing. Drawn only while the body is downed, since the line is empty
## otherwise. Kept out of `TouchControls` for its line ceiling; it reads
## `TouchKeepLayout` and never `TouchControls`' geometry directly, so no cycle
## forms.

const FONT_SIZE := TouchKeepLayout.TEXT_FONT_SIZE


## The line for `player`, or "" when it is not downed or has no result yet.
static func line(player: PlayerActor) -> String:
	if player == null or not is_instance_valid(player) or not player.is_downed:
		return ""
	return DownedResult.line(DownedResultComponent.current(player))


## The one text block for `text`, placed under the keep row's text, or under the
## band when the keep row is hidden. Clipped to the same width the keep text may
## run, never wrapped. Empty for no text, when not even an ellipsis fits, or on a phone, where
## the status band carries the line. Shaped as `TouchKeepLayout.text_blocks`' blocks.
static func block(
	font: Font, text: String, size: Vector2, insets: Vector4, keep_row: DownedKeepRow
) -> Dictionary:
	if text.is_empty() or TouchTopRow.applies(size, insets):
		return {}
	var top := TouchKeepLayout.band_bottom(size, insets)
	var keep_blocks := TouchKeepLayout.text_blocks(font, keep_row, size, insets)
	if not keep_blocks.is_empty():
		top = float(keep_blocks.back()["bottom"])
	top += TouchKeepLayout.TEXT_GAP_PX
	var fitted := TouchKeepLayout.fit(
		font, text, FONT_SIZE, TouchKeepLayout.text_width(size, insets)
	)
	if fitted.is_empty():
		return {}
	var left := TouchKeepLayout.text_left(size, insets)
	var width := font.get_string_size(fitted, HORIZONTAL_ALIGNMENT_LEFT, -1.0, FONT_SIZE).x
	return {
		"text": fitted,
		"position": Vector2(left, top + font.get_ascent(FONT_SIZE)),
		"top": top,
		"bottom": top + font.get_height(FONT_SIZE),
		"left": left,
		"right": left + width,
	}


## Draws the downed body's result line with a shadow, as the keep text is drawn. On a phone it
## is drawn in the status band with the keep lines, labelled through `draw_label`.
static func draw(
	canvas: Control,
	font: Font,
	player: PlayerActor,
	insets: Vector4,
	keep_row: DownedKeepRow,
	draw_label := Callable()
) -> void:
	if TouchTopRow.applies(canvas.size, insets):
		TouchBottomRow.draw_band(canvas as TouchControls, font, keep_row, line(player), draw_label)
		return
	var block_at := block(font, line(player), canvas.size, insets, keep_row)
	if block_at.is_empty():
		return
	var at: Vector2 = block_at["position"]
	var text := String(block_at["text"])
	canvas.draw_string(
		font,
		at + Vector2(2.0, 2.0),
		text,
		HORIZONTAL_ALIGNMENT_LEFT,
		-1.0,
		FONT_SIZE,
		TouchControls.BUTTON_TEXT_SHADOW_COLOR
	)
	canvas.draw_string(
		font, at, text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, FONT_SIZE, TouchControls.BUTTON_TEXT_COLOR
	)
