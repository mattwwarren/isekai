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
## Shared-floor arrivals get separate, two-tile-spaced positions so bodies do
## not start stacked and collision resolution cannot push one into the entry's
## stairs-up trigger. The north-west corner is that trigger's
## (`STAIRS_UP_OFFSET_PX`), so the west-centre slot stands in its
## place: eight slots either way, and the ninth player wraps as before.
const ENTRY_PLAYER_OFFSETS := [
	Vector2.ZERO,
	Vector2(Arena.TILE_PX * 2.0, 0.0),
	Vector2(0.0, Arena.TILE_PX * 2.0),
	Vector2(Arena.TILE_PX * 2.0, Arena.TILE_PX * 2.0),
	Vector2(0.0, -Arena.TILE_PX * 2.0),
	Vector2(Arena.TILE_PX * 2.0, -Arena.TILE_PX * 2.0),
	Vector2(-Arena.TILE_PX * 2.0, Arena.TILE_PX * 2.0),
	Vector2(-Arena.TILE_PX * 2.0, 0.0),
]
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

## What `FloorSpawner.spawn_actor_id` puts in front of every hostile id and
## nothing else — the boss (`FloorSpawner.BOSS_ACTOR_ID`) and any miniboss
## included, while every non-hostile body is `npc:`-prefixed. That split is the
## whole of what a floor's refill needs to tell a roster from the personas
## standing in it. Defined on `FloorSpawner`, which owns the minting; referenced
## here rather than redefined, so the two sides of the split cannot drift apart.
const HOSTILE_ID_PREFIX := FloorSpawner.HOSTILE_ID_PREFIX

## The root the current floor's geometry hangs off, or null between floors. Held
## rather than owned — see the class comment.
var floor_root: Node2D = null
## The document and embedding the current floor was built from, kept so entry
## placement and a pending respawn can read them after `build_floor` returns.
var floor_doc: Dictionary = {}
var room_centers: Dictionary = {}
## `FloorBuilder.PATHS_KEY` of the same build: the corridors actually drawn, so a
## walker routes over those and never over a loop edge the builder skipped.
var corridor_paths: Dictionary = {}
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
## Floor index -> the run-clock tick at which a floor the party has left refills
## (D-ASCENT, D-WALL). Compared against a deadline rather than awaited on a
## `Timer`: a comparison against `Arena.now_tick()` is already exact, and a suite
## tests it by moving the clock.
##
## Read lazily, at the moment the floor is built again, rather than polled every
## physics frame — a floor nobody is standing on has no bodies to stand up, and
## the whole of its refill is the bookkeeping below.
var _floor_left_deadline_tick: Dictionary = {}


## The turn of the descent the current floor was written at (RFC 0010), read off
## the live document so a `refresh` is covered. Absent reads as 0.
func rotation() -> int:
	return int(floor_doc.get("rotation", 0))


## The name the oracle gave the current floor, or empty. Not `name()`: that would
## shadow `Node.name`.
func floor_name() -> String:
	return String(floor_doc.get("name", ""))


## A floor label with its name, the one formatter for every surface that shows
## one (RFC 0010 B2): `"<label> — <name>"`, or `label` untouched when the name is
## empty or blank, so an unnamed floor reads exactly as it always has (rotation
## zero, a floor the previous run never reached, every offline floor). The label
## is the caller's, casing and all: the death overlay's `floor 3` stays lowercase.
static func with_name(label: String, floor_name: String) -> String:
	var trimmed := floor_name.strip_edges()
	return label if trimmed.is_empty() else "%s — %s" % [label, trimmed]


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


## Whether this checkpoint room has already been stood on, which is what makes a
## touch on it a recording rather than only an attempt to meditate.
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


## Where the floor's triggers stand, the one definition. `Arena._place_triggers`
## and `FloorTransitions.place_stairs_up` put the nodes here, and `FloorSpawner`
## keeps every spawn a tile clear of them, which it must do from the document
## because the spawns are dispatched before the trigger nodes are built. A room
## the document does not have reads as `Vector2.ZERO`, as it always did for the
## nodes.
func stairs_down_point() -> Vector2:
	return room_centers.get(String(floor_doc.get("stairs_room", "")), Vector2.ZERO)


func checkpoint_point() -> Vector2:
	return room_centers.get(String(floor_doc.get("checkpoint", "")), Vector2.ZERO)


func stairs_up_point() -> Vector2:
	return stairs_up_position(entry_room_center())


## All three, the stairs up included on floor zero, where no node is built: a
## spawn kept clear of a spot nothing stands on costs nothing.
func trigger_points() -> Array[Vector2]:
	return [stairs_down_point(), checkpoint_point(), stairs_up_point()]


## Where the stairs up stand in an entry room centred on `entry_center`.
static func stairs_up_position(entry_center: Vector2) -> Vector2:
	return entry_center + STAIRS_UP_OFFSET_PX


func place_at_entry(player: PlayerActor) -> bool:
	if player == null or floor_doc.is_empty():
		return false
	player.global_position = entry_room_center() + _entry_player_offset(player)
	return true


## Players keep the same party slot across floor rebuilds and individual
## respawns. The authority owns actor order, so this remains stable for every
## server-side placement decision.
func _entry_player_offset(player: PlayerActor) -> Vector2:
	var parent := player.get_parent()
	if parent == null:
		return ENTRY_PLAYER_OFFSETS[0]
	var slot := 0
	for sibling in parent.get_children():
		if sibling == player:
			break
		if sibling is PlayerActor and not sibling.is_queued_for_deletion():
			slot += 1
	return ENTRY_PLAYER_OFFSETS[slot % ENTRY_PLAYER_OFFSETS.size()]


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


## Forgets that `actor_id` fell here, so a body a refilled floor stood back up
## (D-ASCENT) is not thinned out again by the next rebuild — `apply_refresh`, or
## the walk back down to a floor already visited.
func clear_dead_spawn(floor: int, actor_id: String) -> void:
	var dead: Dictionary = _dead_spawn_ids.get(floor, {})
	dead.erase(actor_id)
	_dead_spawn_ids[floor] = dead


## The floor bookkeeping one `build_floor` performs, in the order the two halves
## have to happen. Called while this object still describes the floor being left,
## because the refill clock is armed from *that* floor's document: a
## `respawn_after_ticks` read one line later would be the arriving floor's.
##
## The refill then runs before the arena dispatches spawns, so a floor left long
## enough stands its whole roster again — and is therefore a floor that has to be
## ended a second time, reversing #143's rule that a restood roster is not an
## un-cleared floor (D-ASCENT).
##
## First, the floor overlay (RFC 0012 B11) sets aside the cells of the floor
## being left, restores the arriving floor's and is re-seeded from `doc`, the
## arriving document, so the snapshot sent with that document already holds its
## cells and its baseline. A refill below touches only the roster, so it leaves
## those cells as they are. The overlay guards itself: on a replica, whose own
## `build_floor` also lands here, the call changes nothing. Reached by path
## rather than through `Arena`, so an arena without the node builds exactly as
## one with it.
func enter_floor(
	arriving_floor: int, leaving_floor: int, was_loaded: bool, doc: Dictionary
) -> void:
	var overlay := get_node_or_null("../FloorOverlay") as FloorOverlay
	if overlay != null:
		overlay.switch_floor(leaving_floor, arriving_floor, was_loaded, doc)
	if was_loaded and arriving_floor != leaving_floor:
		_mark_floor_left(leaving_floor)
	if not is_respawn_due(arriving_floor):
		return
	_restand_hostile_roster(arriving_floor)
	_floor_left_deadline_tick.erase(arriving_floor)


## Whether `floor` has been left for its document's `respawn_after_ticks`. Public
## so a suite can read the timer it drives rather than inferring it from the
## roster it is about to assert on.
func is_respawn_due(floor: int) -> bool:
	if not _floor_left_deadline_tick.has(floor):
		return false
	return Arena.now_tick_of(self) >= int(_floor_left_deadline_tick[floor])


## Each departure restarts the clock rather than stacking a second one: only the
## most recent time the party left is what "left for `respawn_after_ticks`" can
## mean.
func _mark_floor_left(floor: int) -> void:
	if not is_multiplayer_authority():
		return
	var raw: Variant = floor_doc.get(ContractLoader.FLOOR_RESPAWN_AFTER_TICKS)
	if raw == null:
		# Absent: no left-floor timer (RFC 0019 S1). A present field still arms it until B1.
		return
	var wait_ticks := maxi(0, int(raw))
	_floor_left_deadline_tick[floor] = Arena.now_tick_of(self) + wait_ticks


## Forgets which of `floor`'s hostiles fell, so the next build stands them up
## again from the document. No scene-tree work: this runs on a floor nobody is
## on, and a roster's liveness is entirely the dead-spawn record.
##
## The whole hostile roster, boss and miniboss included. #143's rest carved those
## out because it was repeatable on the spot and would have made a floor's ending
## unreachable; a floor that refills only after being left for five minutes has
## the opposite problem, where an ending already beaten would make the refill a
## lie. Persona-backed NPCs are `npc:`-prefixed and stay dead: a persona that
## fell is the oracle's to replace (C4).
func _restand_hostile_roster(floor: int) -> void:
	var dead: Dictionary = _dead_spawn_ids.get(floor, {})
	for actor_id: String in dead.keys():
		if actor_id.begins_with(HOSTILE_ID_PREFIX):
			dead.erase(actor_id)
