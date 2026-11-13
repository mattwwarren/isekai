class_name FloorTransitions
extends Node

## Where a player lands when the floor changes under them, and the way back up.
##
## Two queues of the same shape, because a cross-floor move cannot finish until
## the floor it names has actually been built: `warp_to` puts a player on the
## checkpoint they chose (D-DEATH), and `ascend` puts one at the stairs down of
## the floor above (D-ASCENT). Both are arrays rather than one slot each — two
## players can be in flight at once (see `GameOverFlow._dying_players`), and the
## second entry must not overwrite the first's.
##
## A plain child of `arena.tscn` reached as `arena.floor_transitions`, the same
## shape `FloorState` and `Meditation` use. The arena still owns the floor load
## itself; this owns only what happens to a body on the far side of it.

## The one floor with a hub on it (D-HUB). Not a synonym for "the first floor":
## floor zero is an ordinary combat floor under D-CADENCE, and only its entry
## room is the hub.
const HUB_FLOOR := 0
const ASCENT_STAGE_TOUCH := "touch"
const ASCENT_STAGE_ASCEND := "ascend"
const ASCENT_STAGE_REFUSED := "refused"
## How far beside the stairs down a body is put down rather than on top of it.
## The stairs down fire on overlap, so an ascent landing on them would fall
## straight back through, and the landing is therefore beside them. Two tiles
## rather than one, because a driver walking back to the trigger stops within
## `FullRunBot.TRIGGER_EPSILON_PX` of it — from one tile out it is already inside
## that window and never moves at all. Used for the stairs down only: the stairs
## up sit at `STAIRS_UP_OFFSET_PX` (#772).
const TRIGGER_STANDOFF_PX := Vector2(-Arena.TILE_PX * 2.0, 0.0)
## Where the stairs up stand in the entry room, from its centre: the north-west
## corner. Every door the oracle's layout can cut into the room is centred on a
## wall, so a door's path is a cross three tiles wide (half-width 48 px) through
## the centre, and the 32 px trigger (half 16 px) must clear it: the offset has
## to exceed 64 px on both axes, and stay under 80 px (the room's 96 px inner
## half-extent less the trigger's half) to remain inside the room. 72 px leaves 8
## px either side. A fixed corner covers every door combination without having to
## know which sides carry one (#772: the old spot, two tiles west of centre,
## blocked the west door).
const STAIRS_UP_OFFSET_PX := Vector2(-Arena.TILE_PX * 2.25, -Arena.TILE_PX * 2.25)

var _pending_respawn: Array[Dictionary] = []
var _pending_ascent: Array[Dictionary] = []


func _arena() -> Arena:
	return get_parent() as Arena


## The hub half of `Arena.is_neutral_ground` (D-HUB): floor zero's entry room,
## and only that room. The RFC's own first husk stands in floor zero's second
## room, so "the hub" cannot mean the whole floor.
func is_in_the_hub(player: PlayerActor) -> bool:
	var arena := _arena()
	if arena == null or player == null or arena.floor_index != HUB_FLOOR:
		return false
	var entry_room_id := arena.floor_spawner._entry_room_id(arena.floor_state.floor_doc)
	var entry_rect: Rect2 = arena.floor_state.room_rects.get(entry_room_id, Rect2())
	return entry_rect.has_point(player.global_position)


## "Every floor past the first" gets stairs up in its entry room (D-ASCENT).
## Floor zero is the first, and there is nowhere above it to land.
func place_stairs_up(doc: Dictionary, centers: Dictionary) -> void:
	var arena := _arena()
	if arena == null or int(doc["floor"]) <= HUB_FLOOR:
		return
	var stairs_up := StairsUp.new()
	stairs_up.name = "StairsUp"
	var entry_center: Vector2 = centers.get(arena.floor_spawner._entry_room_id(doc), Vector2.ZERO)
	stairs_up.position = stairs_up_position(entry_center)
	arena.floor_state.floor_root.add_child(stairs_up)


## Where the stairs up stand in an entry room centred on `entry_center`.
static func stairs_up_position(entry_center: Vector2) -> Vector2:
	return entry_center + STAIRS_UP_OFFSET_PX


## The floor an ascent from `from_floor` lands on. One definition of the rule for
## `StairsUp.touch`'s log line and `ascend` alike.
static func ascent_target(from_floor: int) -> int:
	return from_floor - 1


## One line per step of an ascent (`touch`, `ascend`, or `refused`), so a
## playtest that finds itself on the floor above can say which step sent it there.
static func ascent_log_line(
	stage: String, floor_index: int, target_floor: int, body: String
) -> String:
	return (
		"floors: ascent stage=%s floor_index=%d target_floor=%d body=%s"
		% [stage, floor_index, target_floor, body]
	)


## Takes one player up a floor, landing them beside the floor above's stairs
## down. Mirrors `Arena.warp_to`'s optimistic return — true means the move was
## set in motion, not that the body has already arrived.
##
## Ungated on the floor's clear flag on purpose. The stairs down are the ending
## and have to be earned; the stairs up are the way out for a player who cannot
## earn it, which is what makes neutral ground reachable at all.
func ascend(player: PlayerActor) -> bool:
	var arena := _arena()
	if arena == null or not arena.is_multiplayer_authority() or player == null:
		return false
	var target_floor := ascent_target(arena.floor_index)
	if arena.floor_index <= HUB_FLOOR:
		print(
			ascent_log_line(ASCENT_STAGE_REFUSED, arena.floor_index, target_floor, player.actor_id)
		)
		return false
	print(ascent_log_line(ASCENT_STAGE_ASCEND, arena.floor_index, target_floor, player.actor_id))
	_replace_entry(_pending_ascent, player)
	_pending_ascent.append({"floor": target_floor, "player": player})
	arena.floor_loader.load_floor(target_floor)
	return true


## Remembers where a cross-floor warp is headed until that floor exists to land
## on. The mover is named rather than swept for, exactly as `Arena.warp_to`'s is
## and for the same reason: this runs on the authority, where every connected
## body is in reach.
func queue_respawn(target_floor: int, key: String, player: PlayerActor) -> void:
	_replace_entry(_pending_respawn, player)
	_pending_respawn.append({"floor": target_floor, "key": key, "player": player})


## Both queues, drained for the floor that has just finished building. Called
## once the triggers exist for a body to land on, and after the arena's own
## entry-room placement — which is what a landing that finds no trigger falls
## back to, rather than leaving the player nowhere.
func apply_pending(floor: int) -> void:
	var arena := _arena()
	if arena == null:
		return
	for entry in _take(_pending_respawn, floor):
		var player: PlayerActor = entry["player"]
		if not place_at_checkpoint(player, String(entry["key"])):
			arena.floor_state.place_at_entry(player)
		# A dead body stays frozen while a cross-floor checkpoint loads. Release it
		# only after its destination and spawn position exist on this floor.
		player.is_dead = false
	for entry in _take(_pending_ascent, floor):
		_place_at_stairs_down(entry["player"])


func place_at_checkpoint(player: PlayerActor, key: String) -> bool:
	var arena := _arena()
	if arena == null or arena.floor_state.floor_root == null:
		return false
	var checkpoint := arena.floor_state.floor_root.get_node_or_null("Checkpoint") as Checkpoint
	if checkpoint == null:
		return false
	if FloorState.checkpoint_key(arena.floor_index, checkpoint.room_id) != key:
		return false
	player.global_position = arena.floor_spawner.landing_position(
		checkpoint.global_position, checkpoint.room_id, player
	)
	return true


func _place_at_stairs_down(player: PlayerActor) -> bool:
	var arena := _arena()
	if arena == null or arena.floor_state.floor_root == null:
		return false
	var stairs := arena.floor_state.floor_root.get_node_or_null("Stairs") as Stairs
	if stairs == null:
		return false
	player.global_position = arena.floor_spawner.landing_position(
		stairs.global_position + TRIGGER_STANDOFF_PX,
		String(arena.floor_state.floor_doc.get("stairs_room", "")),
		player
	)
	return true


## A second move for the same player, before the first ever resolves, replaces
## the stale entry rather than piling up beside it — an oracle outage or a player
## mashing retry is exactly when that would show. Rewritten in place rather than
## returned: the caller holds the field, and a reassignment here would not reach
## it.
func _replace_entry(queue: Array[Dictionary], player: PlayerActor) -> void:
	queue.assign(queue.filter(func(entry: Dictionary) -> bool: return entry["player"] != player))


## Splits `queue` on `floor`: the entries that land here are returned, and the
## queue is left holding the ones still in flight to somewhere else. A player who
## has gone since the move was queued is dropped from both.
func _take(queue: Array[Dictionary], floor: int) -> Array[Dictionary]:
	var landing: Array[Dictionary] = []
	var remaining: Array[Dictionary] = []
	for entry in queue:
		var player: PlayerActor = entry["player"]
		if int(entry["floor"]) != floor:
			remaining.append(entry)
		elif player != null and is_instance_valid(player):
			landing.append(entry)
	queue.assign(remaining)
	return landing
