class_name TouchInfusion
extends RefCounted

## Touch-surface helpers for the infused type (RFC 0015 B3, #1012): the one "infuse"
## circle, the `+<type>` tag under each circle the armed type applies to, and the cycle
## feedback line. Kept out of `TouchControls`, which is at its line ceiling. It reads
## `Infusion` and `InfusionSelector` only, never `TouchControls`, so no load cycle forms.

const ACTION := "infuse"
const TAG_PREFIX := "+"
## Vertical offset of the two lines when a tag is drawn under a label, in pixels.
const TAG_OFFSET_PX := 5.0


## The type armed on `selector` for `player` now, or "" for plain.
static func armed(selector: InfusionSelector, player: PlayerActor) -> String:
	if selector == null or player == null:
		return ""
	return selector.armed(Infusion.held_types(player.actor_id))


## The tag a circle shows: the armed type on the infuse circle, the strike and each social
## verb (the only verbs an armed type reaches), and "" everywhere else or when nothing is armed.
static func tag(armed_type: String, action: String) -> String:
	if armed_type.is_empty():
		return ""
	if action == ACTION or action == VerbParams.STRIKE or Infusion.SOCIAL_VERBS.has(action):
		return TAG_PREFIX + armed_type
	return ""


## Steps the selector and returns the feedback text, or "" when nothing could cycle.
static func cycle(selector: InfusionSelector, player: PlayerActor) -> String:
	if selector == null or player == null:
		return ""
	if not selector.cycle(Infusion.held_types(player.actor_id)):
		return ""
	var armed_type := armed(selector, player)
	return "INFUSE: %s" % armed_type.to_upper() if not armed_type.is_empty() else "INFUSE: OFF"


## Draws `label` through `draw_line` (`TouchControls._draw_label`, a Callable taking
## font, center and text), with `tag_text` on a second line under it when there is one.
static func draw_label(
	font: Font, center: Vector2, label: String, tag_text: String, draw_line: Callable
) -> void:
	if tag_text.is_empty():
		draw_line.call(font, center, label)
		return
	draw_line.call(font, center + Vector2(0.0, -TAG_OFFSET_PX), label)
	draw_line.call(font, center + Vector2(0.0, TAG_OFFSET_PX), tag_text)
