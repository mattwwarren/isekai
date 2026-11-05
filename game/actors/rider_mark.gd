class_name RiderMark
extends RefCounted

## The mark a rider leaves on a body's colour (RFC 0014 B4): a heated body pulls
## toward amber, a chilled one toward ice cyan. A rider is the `stat_modifiers`
## entry a landed typed blow or hazard tick attaches (`BlowRider`, B1 and B2),
## its skill `BlowRider.RIDER_SKILL_PREFIX` plus the type.
##
## The reading is the replicated list alone, walked in list order: an entry
## whose skill names a type in `MARKS` pulls the colour `STRENGTH` of the way
## toward that type's colour, each type once, at its first position, so with
## both riders the later one weighs more (the chained lerp of
## `ExhaustionComponent.tell_color`). The base alpha is kept. A rider has ended
## when its entry has left the list; `until_turn` and `turns_taken` are never
## read, so a client never compares turns. Everything else adds nothing: a fired
## skill's attribute debuff, `shock` (a delay, B3, with no entry), `dark`,
## `light`, an unknown type and a malformed entry.
##
## Static, like `StatModifiers`: `Actor` and `PlayerActor` are at gdlint's
## public-method ceiling. Holds no state, writes nothing (every list write stays
## the authority's, D-AUTH), emits no Event, logs nothing, and reads no clock or
## random stream (D-WALL): the tint is static, with no pulse. A pulse would take
## its time as an argument and carry the `wall-clock: presentation` marker.

const COLOR_HEAT := Color(1.0, 0.62, 0.12)
const COLOR_CHILL := Color(0.25, 0.85, 1.0)
## Rider type to the colour it pulls a body toward. Heat and chill only.
const MARKS := {"heat": COLOR_HEAT, "chill": COLOR_CHILL}
## How far one rider pulls the colour toward its mark, 0..1.
const STRENGTH := 0.6


## `base` with every marked rider on `actor` blended in, in list order, alpha
## kept. `base` itself when `actor` is null or holds no marked rider.
static func tint(actor: Actor, base: Color) -> Color:
	var result := base
	if actor == null:
		return result
	var seen := {}
	for entry: Variant in actor.stat_modifiers:
		var type := type_of(entry)
		if not MARKS.has(type) or seen.has(type):
			continue
		seen[type] = true
		result = result.lerp(MARKS[type], STRENGTH)
	result.a = base.a
	return result


## The rider type an entry's skill names (`heat` from `rider:heat`), or `""` for
## an entry that is not a rider or not a Dictionary with a String skill.
static func type_of(entry: Variant) -> String:
	if typeof(entry) != TYPE_DICTIONARY:
		return ""
	var skill: Variant = (entry as Dictionary).get(StatModifiers.ENTRY_SKILL_KEY, "")
	if typeof(skill) != TYPE_STRING:
		return ""
	var text: String = skill
	if not text.begins_with(BlowRider.RIDER_SKILL_PREFIX):
		return ""
	return text.substr(BlowRider.RIDER_SKILL_PREFIX.length())
