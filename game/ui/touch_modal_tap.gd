class_name TouchModalTap
extends RefCounted

## What a tap does while a modal surface is up. The touch layer is above the normal CanvasLayers in
## the input pipeline, so `TouchControls` routes a tap to the control that already owns the decision
## and then consumes the backdrop, so a tap cannot leak through a pause screen into movement or
## combat. Kept out of `TouchControls`, which is at its line ceiling; it never reads `TouchControls`,
## so no load cycle forms.


## Routes a tap at `at` on `surface`: an account screen dismisses, a button presses, a line edit
## takes focus. True when the tap did something.
static func handle(surface: Control, at: Vector2) -> bool:
	# A tap anywhere closes the account screen, as any press does (RFC 0010 B2).
	if surface is AccountScreen:
		return (surface as AccountScreen).choose(AccountScreen.DISMISS)
	var hit := target(surface, at)
	if hit is Button:
		var button := hit as Button
		if button.disabled:
			return false
		button.emit_signal("pressed")
		return true
	if hit is LineEdit:
		(hit as LineEdit).grab_focus()
		return true
	return false


## The topmost visible button or line edit under `at`, searched through `node`'s children.
static func target(node: Node, at: Vector2) -> Control:
	var children := node.get_children()
	children.reverse()
	for child: Node in children:
		if not child is Control:
			continue
		var control := child as Control
		if not control.visible or control.mouse_filter == Control.MOUSE_FILTER_IGNORE:
			continue
		if not control.get_global_rect().has_point(at):
			continue
		var nested := target(control, at)
		if nested != null:
			return nested
		if control is Button or control is LineEdit:
			return control
	return null
