class_name PoolReadout
extends RefCounted

## The arithmetic and copy behind the player's pool panel (RFC 0018 H1, #1082):
## which pools show, their integers, the deficit below empty, the named red line,
## and each pool's hue and track. Static and pure, so the suite pins it without a
## scene. The panel reads the actor each refresh and draws what this returns.
##
## Only mana and body can read below zero (D-RED; HP and will floor at 0), so
## only they get a red line. Colours come from `UITokens`; none is a literal here.

const POOLS: Array[StringName] = [&"hp", &"will", &"mana", &"body"]
const LABELS := {&"hp": "HP", &"will": "Will", &"mana": "Mana", &"body": "Body"}
const COMPACT_LABELS := {&"hp": "HP", &"will": "W", &"mana": "M", &"body": "B"}
## Plain words only (D-PLAIN). "red" is already on-screen vocabulary.
const RED_LINE := "%s is in the red: %d below empty. Verbs can fail."
## The short red word for a pool cell in the phone top row (#1192), in place of its bar.
const RED_SHORT := "in the red"


## One row per pool on the local body, read off the replicated fields.
static func entries(actor: Actor) -> Array[Dictionary]:
	var mana_max: float = actor.mana_component.mana_params.max_mana
	var body_max: float = actor.body_component.body_params.max_body
	var rows: Array[Dictionary] = []
	rows.append(_row(&"hp", actor.hp, actor.hp_max))
	rows.append(_row(&"will", actor.will, actor.will_max))
	rows.append(_row(&"mana", actor.mana_component.current, mana_max))
	rows.append(_row(&"body", actor.body_component.current, body_max))
	return rows


static func value_text(current: float, maximum: float) -> String:
	return "%d/%d" % [shown_current(current), roundi(maximum)]


## Integers that never lie: a living pool never shows 0, and a body just under
## zero never shows 0.
static func shown_current(current: float) -> int:
	if current == 0.0:
		return 0
	if current > 0.0:
		return maxi(1, floori(current))
	return floori(current)


static func deficit_of(current: float, maximum: float) -> int:
	if current >= 0.0:
		return 0
	return mini(ceili(-current), roundi(maximum))


static func red_line(label: String, deficit: int) -> String:
	if deficit <= 0:
		return ""
	return RED_LINE % [label, deficit]


static func is_red_pool(id: StringName) -> bool:
	return id == &"mana" or id == &"body"


static func hue(id: StringName) -> Color:
	match id:
		&"hp":
			return UITokens.POOL_HP
		&"will":
			return UITokens.POOL_WILL
		&"mana":
			return UITokens.POOL_MANA
		_:
			return UITokens.POOL_BODY


static func track(id: StringName) -> Color:
	match id:
		&"hp":
			return UITokens.POOL_HP_TRACK
		&"will":
			return UITokens.POOL_WILL_TRACK
		&"mana":
			return UITokens.POOL_MANA_TRACK
		_:
			return UITokens.POOL_BODY_TRACK


static func _row(id: StringName, current: float, maximum: float) -> Dictionary:
	return {
		"id": id,
		"label": LABELS[id],
		"current": current,
		"maximum": maximum,
		"deficit": deficit_of(current, maximum) if is_red_pool(id) else 0,
	}
