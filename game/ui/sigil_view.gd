class_name SigilView
extends Control

## Draws one skill's sigil (RFC 0018 B2): its frame, its verb marks in order and its modifier mark
## (`SkillSigil.compose`). The view owns no `draw_*` call. Marks are drawn through `VerbMark.paint`
## and the frame through `SigilFrames.paint`, so each piece has one drawing path.
##
## A sigil never stands alone: it appears beside the skill's name (D-TRUTH), via `SigilButton` or a
## build row. Its mouse filter is ignore, so a click reaches the button it sits on.
##
## Layout is P1's, plus the frame's room at each end: a 3 px pad, marks at `px` with a 2 px gap, and
## the modifier at 70% of `px`, bottom-aligned after one more gap.

const PAD_PX := 3.0
const GAP_PX := 2.0
const MODIFIER_SCALE := 0.7

var sigil: Dictionary = {}
var px := VerbMark.SMALLEST_PX
var ink := UITokens.INK
var frame_ink := SigilFrames.INK
## When set and the parent is a button, both inks follow it: dimmed while it is disabled.
var dim_with_parent := false


func _init() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE


func _ready() -> void:
	set_process(dim_with_parent and get_parent() is BaseButton)
	_follow_parent()


func _process(_delta: float) -> void:
	_follow_parent()


## Shows `value` at `size_px` pixels per mark. The control's minimum size is its layout size.
func set_sigil(value: Dictionary, size_px: int = VerbMark.SMALLEST_PX) -> void:
	sigil = value
	px = size_px
	custom_minimum_size = layout(sigil, px)["size"]
	queue_redraw()


func _draw() -> void:
	if sigil.is_empty():
		return
	var geometry := layout(sigil, px)
	SigilFrames.paint(
		self,
		str(sigil.get("frame", SkillSigil.SIMPLE)),
		Rect2(Vector2.ZERO, geometry["size"]),
		frame_ink
	)
	for mark: Dictionary in geometry["marks"]:
		VerbMark.paint(
			self, MarkCatalog.strokes_for(str(mark["key"])), mark["origin"], float(mark["px"]), ink
		)
	var modifier: Dictionary = geometry["modifier"]
	if not modifier.is_empty():
		VerbMark.paint(
			self,
			MarkCatalog.strokes_for(str(modifier["key"])),
			modifier["origin"],
			float(modifier["px"]),
			ink
		)


## The sigil's geometry as data, with no canvas: `{size, marks, modifier}`. Each mark is
## `{key, origin, px}`; `modifier` is the same shape, or `{}` when the sigil has none.
static func layout(value: Dictionary, size_px: int) -> Dictionary:
	var keys: Array = value.get("marks", [])
	var frame := str(value.get("frame", SkillSigil.SIMPLE))
	var room := SigilFrames.room(frame)
	var has_modifier := not str(value.get("modifier", "")).is_empty()
	var modifier_px := roundi(size_px * MODIFIER_SCALE)
	var marks: Array[Dictionary] = []
	var x := PAD_PX + room.x
	for key: Variant in keys:
		marks.append({"key": str(key), "origin": Vector2(x, PAD_PX).round(), "px": size_px})
		x += size_px + GAP_PX
	var modifier: Dictionary = {}
	var width := 2.0 * PAD_PX + room.x + room.y + keys.size() * size_px
	width += maxf(0.0, keys.size() - 1) * GAP_PX
	if has_modifier:
		# `x` already sits one gap past the last mark, so the modifier starts there.
		var mod_y := PAD_PX + size_px - modifier_px
		modifier = {
			"key": str(value["modifier"]),
			"origin": Vector2(x, mod_y).round(),
			"px": modifier_px,
		}
		width += GAP_PX + modifier_px
	return {
		"size": Vector2(width, size_px + 2.0 * PAD_PX),
		"marks": marks,
		"modifier": modifier,
	}


## The width of `value` at `size_px`, as `layout` gives it.
static func width_for(value: Dictionary, size_px: int) -> float:
	return layout(value, size_px)["size"].x


func _follow_parent() -> void:
	var button := get_parent() as BaseButton
	if not dim_with_parent or button == null:
		return
	var disabled := button.disabled
	var wanted_ink := UITokens.INK_DISABLED if disabled else UITokens.INK
	var wanted_frame := UITokens.INK_DISABLED if disabled else SigilFrames.INK
	if wanted_ink != ink or wanted_frame != frame_ink:
		ink = wanted_ink
		frame_ink = wanted_frame
		queue_redraw()
