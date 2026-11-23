class_name TouchLabelFit
extends RefCounted

## Circle labels that fit their circle (#1196). A label is drawn at the largest size on the type
## scale, from `CEILING_SIZE` down to `FLOOR_SIZE`, whose width fits the circle's inner width;
## below that the text is clipped to a prefix plus an ellipsis (`TouchKeepLayout.fit`). Only the
## phone row mode (`TouchTopRow.applies`) bounds a label; everywhere else the limit is `INF` and
## the draw is the one it always was, at `CEILING_SIZE`.
##
## Static and RefCounted, like its siblings `touch_verb_marks.gd` and `touch_infusion.gd`, so
## `touch_controls.gd` stays under its line ceiling. References `TouchControls` only as a parameter
## type and inside bodies; its constants alias `UITokens` only.

const CEILING_SIZE := UITokens.FONT_LABEL
const FLOOR_SIZE := UITokens.FONT_CAPTION
## The ring (2 px) and the shadow reach (2 px) on each side, plus slack: one `SPACE_1` a side.
const MARGIN_PX := float(UITokens.SPACE_1)
const SHADOW_PX := 2.0


## The width a label may take inside a circle of `radius`.
static func inner_width(radius: float) -> float:
	return 2.0 * radius - 2.0 * MARGIN_PX


## The most a circle label may be wide: `INF` outside the phone row mode, else the inner width.
static func limit(controls: TouchControls, radius: float) -> float:
	if not TouchTopRow.applies(controls.size, controls.safe_insets()):
		return INF
	return inner_width(radius)


## The size and text a label is drawn with so that it is at most `max_px` wide:
## `{text, size, width}`. The type-scale sizes are tried largest first; if even the floor is too
## wide the text is ellipsized at the floor.
static func fitted(font: Font, text: String, max_px: float) -> Dictionary:
	for size: int in _steps():
		var width := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, size).x
		if width <= max_px:
			return {"text": text, "size": size, "width": width}
	var clipped := TouchKeepLayout.fit(font, text, FLOOR_SIZE, max_px)
	var clipped_width := 0.0
	if not clipped.is_empty():
		clipped_width = font.get_string_size(clipped, HORIZONTAL_ALIGNMENT_LEFT, -1.0, FLOOR_SIZE).x
	return {"text": clipped, "size": FLOOR_SIZE, "width": clipped_width}


## The type-scale sizes from `CEILING_SIZE` down to `FLOOR_SIZE`, largest first.
static func _steps() -> Array[int]:
	var out: Array[int] = []
	for entry: int in UITokens.TYPE_SCALE:
		if entry <= CEILING_SIZE and entry >= FLOOR_SIZE:
			out.append(entry)
	out.sort()
	out.reverse()
	return out


## Draws `label` centred on `center`, shadowed, at the fitted size. `max_px` is `INF` for no bound.
static func draw(
	canvas: CanvasItem, font: Font, center: Vector2, label: String, max_px: float
) -> void:
	var fit := fitted(font, label, max_px)
	var size := int(fit["size"])
	var text := String(fit["text"])
	var text_size := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, size)
	var at := center - Vector2(text_size.x * 0.5, -font.get_ascent(size) * 0.5)
	canvas.draw_string(
		font,
		at + Vector2(SHADOW_PX, SHADOW_PX),
		text,
		HORIZONTAL_ALIGNMENT_LEFT,
		-1.0,
		size,
		UITokens.TOUCH_TEXT_SHADOW
	)
	canvas.draw_string(font, at, text, HORIZONTAL_ALIGNMENT_LEFT, -1.0, size, UITokens.TOUCH_TEXT)
