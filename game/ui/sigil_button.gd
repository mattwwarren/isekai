class_name SigilButton
extends RefCounted

## Puts a skill's sigil beside a button's word (RFC 0018 B2), the way `VerbMarkButton` puts a
## verb mark beside one. A sigil is variable width, so the reserve is computed per sigil, but the
## pad, gap and style slots are `VerbMarkButton`'s, not copies. A button's text is not touched.


## Adds the sigil of `skill` to `button` and returns its `SigilView`, or returns null and adds
## nothing when: the button has no word (a sigil is never shown alone), it is not in the tree yet
## (its theme styleboxes only resolve there), `skill` is not a skill document, or the button already
## carries a sigil.
static func attach(button: Button, skill: Dictionary) -> SigilView:
	if button.text.is_empty() or not button.is_inside_tree() or not SkillSigil.is_skill(skill):
		return null
	for child: Node in button.get_children():
		if child is SigilView:
			return null
	var view := SigilView.new()
	view.dim_with_parent = true
	view.set_sigil(SkillSigil.compose(skill))
	var width := view.custom_minimum_size.x
	view.anchor_top = 0.5
	view.anchor_bottom = 0.5
	view.offset_left = VerbMarkButton.PAD_PX
	view.offset_right = VerbMarkButton.PAD_PX + width
	view.offset_top = -view.custom_minimum_size.y * 0.5
	view.offset_bottom = view.custom_minimum_size.y * 0.5
	button.add_child(view)
	var reserve := VerbMarkButton.PAD_PX + width + VerbMarkButton.GAP_PX
	for slot: String in VerbMarkButton.STYLE_SLOTS:
		var box := button.get_theme_stylebox(slot).duplicate() as StyleBox
		box.content_margin_left = box.get_margin(SIDE_LEFT) + reserve
		button.add_theme_stylebox_override(slot, box)
	return view


## Takes every sigil off `button` and frees it at once, for a button its owner is about to
## queue-free. Left to the button's cascade, a sigil stays a pending node until the frame ends.
static func release(button: Button) -> void:
	for child: Node in button.get_children():
		if child is SigilView:
			button.remove_child(child)
			child.queue_free()
