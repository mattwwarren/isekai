class_name TouchVerbMarks
extends RefCounted

## The verb mark on a touch circle (RFC 0018 B1): drawn above the word, because beside it does
## not fit inside the circle's chord. Kept out of `TouchControls`, which is at its line ceiling,
## and shaped like `TouchInfusion` and `TouchHold`: it never reads `TouchControls`, so no load
## cycle forms. The word, and the infused tag under it, are still drawn by `TouchInfusion`.

const MARK_PX := 24
## How far above the circle's centre the mark's bottom edge sits. A label reaches about 15 px
## above the centre, so the mark clears it; its far corner is about 44 px from the centre, inside
## the 60 px circle. A compact cluster (#1166) shrinks the mark with its circle, to the sigil's
## smallest size and no further; the label clearance stays fixed.
const LABEL_CLEARANCE_PX := 18.0


## The mark to draw for `action`, or "" for none: only a verb or modifier with a mark of its own
## gets one, and only when the circle has its word, so a mark is never shown alone.
static func mark_key(action: String, label: String) -> String:
	if label.is_empty() or not VerbMark.can_draw(action):
		return ""
	return action


## The strokes to paint on `action`'s circle: its mark, or none when `mark_key` gives none.
static func mark_strokes(action: String, label: String) -> Array:
	var key := mark_key(action, label)
	return [] if key.is_empty() else MarkCatalog.strokes_for(key)


## The square the mark fills: centred on `center` horizontally, above the word.
static func mark_rect(center: Vector2, scale := 1.0) -> Rect2:
	var side := _side(scale)
	return Rect2(center + Vector2(-side * 0.5, -LABEL_CLEARANCE_PX - side), Vector2(side, side))


## Draws `action`'s mark when it has one, then the word and tag through `TouchInfusion.draw_label`.
## `canvas` is the control mid-`_draw`, `draw_line` the label callable `draw_label` takes.
static func draw_button(
	canvas: CanvasItem,
	font: Font,
	center: Vector2,
	action: String,
	label: String,
	armed_type: String,
	draw_line: Callable,
	scale := 1.0
) -> void:
	VerbMark.paint(
		canvas,
		mark_strokes(action, label),
		mark_rect(center, scale).position,
		_side(scale),
		UITokens.INK
	)
	TouchInfusion.draw_label(font, center, label, TouchInfusion.tag(armed_type, action), draw_line)


## The mark's side at `scale`: `MARK_PX` full size, never below `VerbMark.SMALLEST_PX`.
static func _side(scale: float) -> float:
	return maxf(float(VerbMark.SMALLEST_PX), float(MARK_PX) * scale)
