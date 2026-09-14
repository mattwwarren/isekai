class_name FloorState
extends Node

## The floor lifecycle's own bookkeeping, lifted off `Arena` so the arena is left
## with the simulation and the spawns. A plain child node of `arena.tscn` like
## `FloorLoader`, and like `FloorLoader` it never touches the scene tree: the
## floor root is held here as a reference, but `Arena` is the one that adds,
## slots and frees it, because `Floor` must stay `Arena`'s own direct child for
## the draw order `build_floor` sets up.
##
## Every field here is the authority's and in memory only: v0.1.0 has no save
## slots (D-SCOPE), and floor state a client decided for itself would be a floor
## the server never agreed to.

## The room a floor drops an arriving player into. A `room_kind` from
## common.json, matched against the floor document rather than assumed to be
## `rooms[0]` — the oracle names the entry, and index 0 only happens to be it.
const ENTRY_ROOM_KIND := "entry"

## The root the current floor's geometry hangs off, or null between floors. Held
## rather than owned — see the class comment.
var floor_root: Node2D = null
## The document and embedding the current floor was built from, kept so entry
## placement and a pending respawn can read them after `build_floor` returns.
var floor_doc: Dictionary = {}
var room_centers: Dictionary = {}
## The live geometry returned by `FloorBuilder`, keyed by room id. Camera
## framing reads these rects rather than the placeholder arena constants once a
## real floor is built (#69).
var room_rects: Dictionary = {}
## The union of the rooms and corridors in the current floor. It is used for
## containment and diagnostics; a small room's camera envelope may extend past
## the floor edge so the local body never disappears from the viewport.
var floor_rect := Rect2()
## Every checkpoint the player has actually stood on, keyed by
## `checkpoint_key(floor, room)` so two floors' checkpoint rooms cannot collide.
## In memory on the listen server only: a warp destination the server never
## watched the player reach is a warp to somewhere they have not been.
var visited_checkpoints: Dictionary = {}
## The checkpoint most recently stood on, which is where a death sends the player
## back to. One global rather than one per player, matching
## `visited_checkpoints`' own existing shape: v0.1.0 has no per-player progress
## at this layer (D-SCOPE).
var last_checkpoint_key := ""
## Floor index -> set of `actor_id` already killed there, so a floor rebuilt on
## the way back down does not stand its dead up again.
var _dead_spawn_ids: Dictionary = {}


static func checkpoint_key(floor: int, room_id: String) -> String:
	return "%d:%s" % [floor, room_id]


## Marks a checkpoint room as somewhere the player has actually stood, which is
## the only thing that makes it a warp destination.
func record_checkpoint(floor: int, room_id: String) -> void:
	if not is_multiplayer_authority():
		return
	var key := checkpoint_key(floor, room_id)
	visited_checkpoints[key] = true
	last_checkpoint_key = key


## Whether this checkpoint room has already been stood on, which is what
## separates a recording touch from a rest (#143).
func is_checkpoint_visited(floor: int, room_id: String) -> bool:
	return visited_checkpoints.has(checkpoint_key(floor, room_id))


## Where an arriving player stands: the centre of the room the document calls the
## entry. Public so a suite can assert against it rather than re-deriving the
## embedding, the same split every `FloorTrigger.touch` uses.
func entry_room_center() -> Vector2:
	for room: Dictionary in floor_doc.get("rooms", []):
		if String(room["kind"]) == ENTRY_ROOM_KIND:
			return room_centers.get(room["id"], Vector2.ZERO)
	return Vector2.ZERO


func place_at_entry(player: PlayerActor) -> bool:
	if player == null or floor_doc.is_empty():
		return false
	player.global_position = entry_room_center()
	return true


## Records that `actor_id` will not be standing here again. Keyed by floor rather
## than global: two floors' spawns are named independently, so one floor's dead
## must not silently thin another's roster.
func record_dead_spawn(floor: int, actor_id: String) -> void:
	if actor_id.is_empty():
		return
	var dead: Dictionary = _dead_spawn_ids.get(floor, {})
	dead[actor_id] = true
	_dead_spawn_ids[floor] = dead


func is_spawn_dead(floor: int, actor_id: String) -> bool:
	return (_dead_spawn_ids.get(floor, {}) as Dictionary).has(actor_id)


## Forgets that `actor_id` fell here, so a body a rest stood back up (#143) is
## not thinned out again by the next rebuild — `apply_refresh`, or the walk back
## down to a floor already visited.
func clear_dead_spawn(floor: int, actor_id: String) -> void:
	var dead: Dictionary = _dead_spawn_ids.get(floor, {})
	dead.erase(actor_id)
	_dead_spawn_ids[floor] = dead
