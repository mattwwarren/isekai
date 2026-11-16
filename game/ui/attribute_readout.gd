class_name AttributeReadout
extends RefCounted

## The build screen's attribute rows as pure copy and arithmetic (RFC 0017 B2,
## #1067), static like `PoolReadout` and `SkillReadout` so a suite pins it without
## a scene. A row reads one attribute's total (what a refresh's `attributes` says,
## rounded), the points placed on it (the oracle's layer) and the rest, which is
## what play earned. Names come from `EffectsSummary.name_for`, the code table the
## glossary's Names table is compared with, so no second table exists and no name
## is abbreviated.

## The section heading, with the body's unspent points.
const HEADER_TEXT := "Attribute points to place: %d"
## Appended to the build screen's header line when there are points to place.
const HEADER_COUNT_TEXT := "%d attribute point(s)"
const HEADER_SEPARATOR := "   •   "
## A row's name line, then its caption.
const NAME_TEXT := "%s: %d"
const PARTS_TEXT := "from play %d, placed %d"
const PLACE_TEXT := "Place"
const LIMIT_BUTTON_TEXT := "At limit"
const WAITING_TEXT := "Placing a point. Waiting for the game server."
const NOT_PLACED_TEXT := "The point was not placed."
## The status recorded for a stage that timed out. The host shows it only once the
## hold has ended: while the hold lasts, the unacked line reads instead.
const NO_REPLY_TEXT := "No answer yet. The numbers update if the point lands."

## The glossary's order, which is not `ActorAttributes.ATTRIBUTE_KEYS`'s.
const ORDER := [
	ActorAttributes.STR,
	ActorAttributes.DEX,
	ActorAttributes.WIS,
	ActorAttributes.CHA,
	ActorAttributes.CON,
	ActorAttributes.LCK,
]


static func keys() -> Array:
	return ORDER.duplicate()


static func name_of(key: String) -> String:
	return EffectsSummary.name_for("attr." + key)


## One attribute's row: `total` is the refresh's value rounded, `placed` the layer's,
## and `from_play` the rest, floored at 0 because on a remote client the two can
## disagree for a frame. At the oracle's 100 cap it is a lower bound.
static func row(key: String, attributes: Dictionary, layer: Dictionary) -> Dictionary:
	var total := roundi(ActorAttributes.value(attributes, key))
	var placed := maxi(0, int(layer.get(key, 0)))
	var from_play := maxi(0, total - placed)
	return {
		"key": key,
		"total": total,
		"placed": placed,
		"from_play": from_play,
		"name_line": NAME_TEXT % [name_of(key), total],
		"caption": PARTS_TEXT % [from_play, placed],
	}


static func heading(unspent: int) -> String:
	return HEADER_TEXT % unspent


## What the build screen's header line gains: empty with no points, so the line is
## byte-identical to what it was before this section existed.
static func header_suffix(unspent: int) -> String:
	if unspent <= 0:
		return ""
	return HEADER_SEPARATOR + HEADER_COUNT_TEXT % unspent
