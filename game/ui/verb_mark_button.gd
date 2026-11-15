class_name VerbMarkButton
extends RefCounted

## Puts a verb mark beside a button's word (RFC 0018 B1). A Button cannot take a drawn icon and a
## mark is never an image, so the mark is a child `VerbMark` and the button's left content margin
## is widened to leave it room. The button's text is not touched: the rows that rewrite it
## (`BattleActionMenu._refresh_social_labels`, `BattleInfusionButtons.refresh_hints`) keep working.
## Colour overrides are not touched either; the infused row's affordability hint owns those.

const MARK_PX := VerbMark.SMALLEST_PX
const PAD_PX := 4.0
const GAP_PX := 4.0
## The room a mark takes from the left of a button: the pad, the mark and the gap to the word.
const RESERVE_PX := PAD_PX + MARK_PX + GAP_PX
## The styleboxes a button draws from, each widened on its left so the word clears the mark.
const STYLE_SLOTS := ["normal", "hover", "pressed", "disabled", "hover_pressed"]


## Adds `verb`'s mark to `button` and returns it, or returns null and adds nothing when:
## the button has no word (a mark is never shown alone), it is not in the tree yet (its theme
## styleboxes only resolve there, and a default would reserve the wrong margin), `verb` has no
## mark of its own, or the button already carries one.
static func attach(button: Button, verb: String) -> VerbMark:
	if button.text.is_empty() or not button.is_inside_tree() or not VerbMark.can_draw(verb):
		return null
	for child: Node in button.get_children():
		if child is VerbMark:
			return null
	var mark := VerbMark.new()
	mark.dim_with_parent = true
	mark.set_mark(verb, MARK_PX)
	mark.anchor_top = 0.5
	mark.anchor_bottom = 0.5
	mark.offset_left = PAD_PX
	mark.offset_right = PAD_PX + MARK_PX
	mark.offset_top = -MARK_PX * 0.5
	mark.offset_bottom = MARK_PX * 0.5
	button.add_child(mark)
	for slot: String in STYLE_SLOTS:
		var box := button.get_theme_stylebox(slot).duplicate() as StyleBox
		box.content_margin_left = box.get_margin(SIDE_LEFT) + RESERVE_PX
		button.add_theme_stylebox_override(slot, box)
	return mark


## Takes the mark off `button` and frees it at once, for a button its owner is about to
## queue-free. Left to the button's cascade, the mark stays a pending node until the frame ends,
## and a test that rebuilds the row reports it as an orphan.
static func release(button: Button) -> void:
	for child: Node in button.get_children():
		if child is VerbMark:
			button.remove_child(child)
			child.queue_free()
