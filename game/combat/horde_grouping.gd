class_name HordeGrouping
extends RefCounted

## D-GROUP's fold: hostiles of one archetype in one speed band, due at the same
## tick, read as one entry. Blind to strike range and to resolution — it answers
## only "who shares this clock entry", which `TimelineClock` already decided.

## Speeds within the same quarter share a band. A body is at 1.0 unless its spawn
## supplies a speed (D-SPEED), so this only parts bodies on a floor that does.
const SPEED_BAND_WIDTH := 0.25


static func group_key(hostile: EnemySquare) -> String:
	return "%s:%d" % [hostile.archetype, roundi(hostile.speed / SPEED_BAND_WIDTH)]


## Folds `TimelineClock`'s ordered `[at, tie key, actor id, body]` tuples into
## groups, in order of each group's first appearance. The same key due at a
## second tick is a second group: a fast horde's repeats stay separate actions.
static func fold(due_entries: Array) -> Array[HordeGroupAction]:
	var groups: Array[HordeGroupAction] = []
	var by_slot: Dictionary = {}
	for entry: Array in due_entries:
		var hostile: EnemySquare = entry[3]
		var slot := "%d|%s" % [int(entry[0]), group_key(hostile)]
		var group: HordeGroupAction = by_slot.get(slot)
		if group == null:
			group = HordeGroupAction.new()
			group.archetype = hostile.archetype
			by_slot[slot] = group
			groups.append(group)
		group.members.append(hostile)
	return groups
