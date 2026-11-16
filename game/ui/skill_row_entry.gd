class_name SkillRowEntry
extends RefCounted

## The touch surface's entry to the skill row (RFC 0018 H3, #1087). `TouchControls` consumes every
## touch before the panel sees it, so a tap on the row is routed here from `_begin_touch`. Kept out
## of `TouchControls`, which sits at its line ceiling, shaped like `TouchArmedEntry`. It never
## references `PoolPanel` or `TouchControls`, so no load cycle forms.


## True when the tap landed on the local body's visible skill row and the row took it. False for a
## null or row-less body, a hidden panel, or a point off the row, so the caller falls through to
## the aim pointer exactly as it did before the row existed.
static func tap(player: PlayerActor, at: Vector2) -> bool:
	if player == null or not is_instance_valid(player):
		return false
	var row := player.find_child(SkillRow.NODE_NAME, true, false) as SkillRow
	if row == null or not row.is_visible_in_tree():
		return false
	return row.activate_at(at, Time.get_ticks_msec())  # wall-clock: presentation
