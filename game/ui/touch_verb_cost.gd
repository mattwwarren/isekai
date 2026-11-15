class_name TouchVerbCost
extends RefCounted

## The cost chips on a touch circle (RFC 0018 H4, #1086), the touch twin of `VerbCostChip`. Drawn
## below the circle's word in two rows: the body chip, plus the mana chip when an armed type
## reaches the verb, then the cooldown chip while the verb is cooling down. Kept out of
## `TouchControls`, which is at its line ceiling, and shaped like `TouchVerbMarks`: it never
## reads `TouchControls`, so no load cycle forms. What it says is `VerbCostReadout`'s, so the two
## surfaces cannot disagree.
##
## Chips draw only in turn-based combat: out of it nothing is charged, and the circles exist out
## of combat too.

## How far below the circle's centre the first and second rows are centred. The label and tag
## text end near +13, above the first row's top at +15.5; the 60 px circle's chord at the second
## row's bottom edge is about 64.8 px, wider than the widest chip.
const FIRST_ROW_Y_PX := 24.0
const SECOND_ROW_Y_PX := 42.0
const BORDER_PX := 1.0


## The readout for `action`'s circle, or `{}` when nothing draws: out of combat, or for a circle
## that is no verb (social_menu, infuse, hold, the downed options). `armed` is the armed infused
## type, "" for plain; it adds the mana amount to a verb it can reach.
static func entries(player: Actor, action: String, combat: bool, armed: String) -> Dictionary:
	if not combat or player == null:
		return {}
	return VerbCostReadout.read(player, action, not armed.is_empty())


## Draws `action`'s chips under its word. `canvas` is the control mid-`_draw`.
static func draw(
	canvas: CanvasItem,
	font: Font,
	center: Vector2,
	player: Actor,
	action: String,
	combat: bool,
	armed: String
) -> void:
	var entry := entries(player, action, combat, armed)
	if entry.is_empty():
		return
	var first: Array[Dictionary] = []
	if int(entry["amount"]) > 0:
		first.append(_chip(VerbCostChip.body_text(entry), PoolReadout.hue(&"body")))
	if int(entry["infusion_mana"]) > 0:
		first.append(_chip(VerbCostChip.mana_text(entry), PoolReadout.hue(&"mana")))
	_draw_row(canvas, font, center + Vector2(0.0, FIRST_ROW_Y_PX), first)
	if int(entry["cooldown"]) > 0:
		var second: Array[Dictionary] = [
			_chip(VerbCostChip.cooldown_text(entry), UITokens.BORDER, UITokens.INK_MUTED)
		]
		_draw_row(canvas, font, center + Vector2(0.0, SECOND_ROW_Y_PX), second)


static func _chip(text: String, border: Color, ink: Color = border) -> Dictionary:
	return {"text": text, "border": border, "ink": ink}


## One row of chips, side by side and centred on `middle`.
static func _draw_row(
	canvas: CanvasItem, font: Font, middle: Vector2, chips: Array[Dictionary]
) -> void:
	var size := UITokens.FONT_CAPTION
	var pad := float(UITokens.SPACE_1) + BORDER_PX
	var widths: Array[float] = []
	var total := 0.0
	for chip: Dictionary in chips:
		var width := font.get_string_size(chip["text"], HORIZONTAL_ALIGNMENT_LEFT, -1.0, size).x
		widths.append(width + pad * 2.0)
		total += widths[-1]
	total += VerbCostChip.GAP_PX * float(maxi(0, chips.size() - 1))
	var x := middle.x - total * 0.5
	var top := middle.y - VerbCostChip.CHIP_HEIGHT_PX * 0.5
	for index in chips.size():
		var chip: Dictionary = chips[index]
		var rect := Rect2(Vector2(x, top), Vector2(widths[index], VerbCostChip.CHIP_HEIGHT_PX))
		canvas.draw_rect(rect, UITokens.GROUND_DEEP, true)
		canvas.draw_rect(rect, chip["border"], false, BORDER_PX)
		var baseline := top + (rect.size.y + font.get_ascent(size) - font.get_descent(size)) * 0.5
		canvas.draw_string(
			font,
			Vector2(x + pad, baseline),
			chip["text"],
			HORIZONTAL_ALIGNMENT_LEFT,
			-1.0,
			size,
			chip["ink"]
		)
		x += widths[index] + VerbCostChip.GAP_PX
