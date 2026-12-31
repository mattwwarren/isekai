class_name FloorFixtures
extends RefCounted

## The floor-document fixtures the floor suites share: one anonymous hostile
## spawn entry, the two-room floor built around it, the checkpoint and stairs up
## a built floor stands, the roster recorded dead, the bare room-graph documents
## the layout suites embed, a record of every floor a loader loads, every valid
## contract floor fixture's path, the sweep floors and the hub document. Not a
## test suite itself; `scripts/game-tests.sh` excludes it.
## Lives apart from `TestSupport` so that file stays under gdlint's
## `max-file-lines` (#813); `TestSupport.make_floor_doc` stays there.

## The generated floors the walkability sweeps build, by seed: a dozen in a row,
## then the seeds other suites pin (`test_floor_spawns`, `test_solo_run`,
## `test_full_run_bot`).
const SWEEP_SEEDS: Array[int] = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 4242, 12345, 991]
## The walkability sweep builds floors one to this, for each of `SWEEP_SEEDS`.
const SWEEP_FLOORS := 10
## How many bundled `floors/local/floor_<n>.json` the sweep also walks.
const BUNDLED_FLOORS := 3
## The world, and how many of its floors from zero up, the thousand-floor mirror
## sweeps build at `LocalFloorGenerator.seed_for_world(MIRROR_SWEEP_WORLD)`.
const MIRROR_SWEEP_WORLD := "sweep"
const MIRROR_SWEEP_FLOORS := 1000

## The floor-opening vectors (#864), a flat directory both sides read
## (`contract/README.md`, "Floor opening vectors").
const OPENINGS_DIR := "%s/fixtures/floor_openings"
const EDGE_AUDIT_FILE := "01_edge_audit.json"
const EMBEDDING_REGRESSIONS_FILE := "02_embedding_regressions.json"

## The hub room of world-1 floor 3 at seed 2 has six tree children, two more
## than it has sides (#459). The doc built from it is that hub and those six
## leaves, each `[id, w, h]` copied from `LocalFloorGenerator.build("world-1", 3,
## 2)`, so two of the six runs have to go through a room placed before them.
const HUB_ROOM := "room:0"
const HUB_SIZE := [6, 6]
const HUB_LEAVES := [
	["room:1", 9, 8],
	["room:2", 6, 5],
	["room:4", 7, 7],
	["room:5", 11, 6],
	["room:7", 5, 5],
	["room:9", 7, 7],
]

## The graph offender codes, the oracle's `tests/helpers/floor_edges.py` ones.
const EDGE_SELF_LOOP := "edge_self_loop"
const EDGE_UNKNOWN_ROOM := "edge_unknown_room"
const TREE_PREFIX_NOT_PARENT_FIRST := "tree_prefix_not_parent_first"
const EDGE_DUPLICATE := "edge_duplicate"
const ROOM_UNREACHABLE := "room_unreachable"

## The opening offender codes, game only: what a built floor's doors and
## corridors may not do.
const TREE_EDGE_UNROUTED := "tree_edge_unrouted"
const DOOR_GAP_MISSING := "door_gap_missing"
const DOOR_LEADS_NOWHERE := "door_leads_nowhere"
const PATH_HITS_WALL := "path_hits_wall"
const PATH_FLOATING := "path_floating"
const ENDPOINT_NOT_IN_ROOM := "endpoint_not_in_room"

## A loop edge's elbow classes (`classify_loop_edges`).
const ELBOW_PREFERRED := "preferred"
const ELBOW_OTHER_ONLY := "other_only"
const ELBOW_NEITHER := "neither"


## One floor-document `spawns` entry for an anonymous hostile body, the shape
## `FloorSpawner._dispatch_spawns` reads. `persona_id` is present and null rather than
## absent: the floor schema requires the key on every spawn and lets only its
## value be null, which is what an anonymous body is.
##
## The toughness defaults are `Actor`'s own, so a suite that does not care about
## D-FODDER reads as it always did. A suite asserting the document's toughness
## actually reaches the body must pass values that are *not* the defaults,
## or the assertion passes whether or not anything reads the spawn entry.
static func make_hostile_spawn(
	room_id: String = "room:0",
	telegraph_tier: int = 0,
	count: int = 1,
	hp_max: int = 100,
	strike_power: int = 12
) -> Dictionary:
	return {
		"room": room_id,
		"actor_kind": "hostile",
		"archetype": "husk",
		"telegraph_tier": telegraph_tier,
		"count": count,
		"persona_id": null,
		"hp_max": hp_max,
		"strike_power": strike_power,
	}


## Floor `floor`'s two-room document: an entry room and a chamber, one hostile
## in the chamber. The checkpoint stands in the entry room on purpose: on floor
## zero that is the hub (D-HUB), which is the only place a meditation lands
## before a floor has been cleared. The hostile stands a room away so it cannot
## put the player in combat by proximity alone.
static func make_two_room_floor_doc(floor: int) -> Dictionary:
	return {
		"id": "floor:test:%d" % floor,
		"world": "test",
		"floor": floor,
		"seed": 1,
		"rooms":
		[
			{"id": "room:0", "kind": "entry", "depth": 0, "w": 12, "h": 8},
			{"id": "room:1", "kind": "chamber", "depth": 1, "w": 12, "h": 8},
		],
		"edges": [["room:0", "room:1"]],
		"spawns": [make_hostile_spawn("room:1", 0, 1)],
		"personas": [],
		"rumors": [],
		"checkpoint": "room:0",
		"heal_on_kill": 1.0,
		"stairs_room": "room:1",
		"respawn_after_ticks": 300_000,
	}


## One floor-document `spawns` entry for a non-hostile body standing as persona
## `persona_id` in `room_id`, the shape `FloorSpawner._dispatch_spawns` reads.
static func make_persona_spawn(room_id: String, persona_id: String) -> Dictionary:
	return {
		"room": room_id,
		"actor_kind": "neutral",
		"archetype": "npc",
		"telegraph_tier": 0,
		"count": 1,
		"persona_id": persona_id,
		"hp_max": 100,
		"strike_power": 12,
	}


## A persona document whose `kind` makes it a wanderer (RFC 0019 S1): the shape
## `TestSupport.make_persona` builds, plus the one field a fixed NPC lacks.
static func wanderer_persona(persona_id: String, kind: String = "adventurer") -> Dictionary:
	var persona := TestSupport.make_persona(persona_id, persona_id)
	persona["kind"] = kind
	return persona


## Floor `floor`'s two-room document with each persona in `wanderers` (the
## documents `wanderer_persona` builds) named in `personas` and stood by a spawn
## in `room:1`, the room a roster places its home-floor wanderers in.
static func make_wanderer_floor_doc(floor: int, wanderers: Array = []) -> Dictionary:
	var doc := make_two_room_floor_doc(floor)
	for persona: Dictionary in wanderers:
		(doc["personas"] as Array).append(persona.duplicate(true))
		(doc["spawns"] as Array).append(make_persona_spawn("room:1", String(persona["id"])))
	return doc


## Kills every hostile body still standing in `arena` through `take_damage` (the
## real death path, so each killing blow records its dead spawn) and then asks
## the arena whether the floor is clear: what flips it cleansed. Returns that
## answer; asserts nothing, like every helper here. A persona `NPCSquare` is never
## an `EnemySquare`, so a wanderer or a fixed NPC is left alone.
static func cleanse(arena: Arena) -> bool:
	var killer := ""
	for child in arena.actors.get_children():
		if child is PlayerActor:
			killer = (child as PlayerActor).actor_id
			break
	for child in arena.actors.get_children():
		if child is EnemySquare and (child as EnemySquare).hp > 0.0:
			var enemy := child as EnemySquare
			enemy.take_damage(enemy.hp_max * 2.0, killer)
	return arena.evaluate_floor_clear()


## The checkpoint on the floor currently built into `arena`, or null. Three
## suites had each grown their own identical private copy of this lookup; a
## fourth belongs here rather than beside them.
static func find_checkpoint(arena: Arena) -> Checkpoint:
	return arena.find_child("Checkpoint", true, false) as Checkpoint


## The stairs up on the floor currently built into `arena`, or null on floor
## zero, which has none (D-ASCENT). Sibling of `find_checkpoint`, and named
## rather than matched: `"Stairs"` is the way down and a pattern that caught both
## would answer the wrong question.
static func find_stairs_up(arena: Arena) -> StairsUp:
	return arena.find_child("StairsUp", true, false) as StairsUp


## The stairs down on the floor currently built into `arena`, or null. Sibling
## of `find_stairs_up`. The type keeps it exact: a `StairsUp` is not a `Stairs`.
static func find_stairs(arena: Arena) -> Stairs:
	return arena.find_child("Stairs", true, false) as Stairs


## `floor`'s hostiles and any boss, fallen under `_dispatch_spawns`' ids, as `_load_local` reads it.
static func record_roster_dead(arena: Arena, floor: int) -> void:
	var loader := arena.floor_loader
	var doc := TestSupport.make_floor_doc(FloorLoader.LOCAL_FLOOR_PATH % floor)
	if doc.is_empty():
		assert(loader._local_seed != 0, "configure the loader's seed: 0 falls back to the world's")
		doc = LocalFloorGenerator.build(loader._world_id, floor, loader._local_seed)
	if doc.has("boss"):
		arena.floor_state.record_dead_spawn(floor, FloorSpawner.BOSS_ACTOR_ID)
	for entry: int in doc["spawns"].size():
		var spawn: Dictionary = doc["spawns"][entry]
		var hostile: bool = spawn["actor_kind"] == FloorSpawner.HOSTILE_ACTOR_KIND
		for index in int(spawn["count"]) if hostile else 0:
			var id := arena.floor_spawner.spawn_actor_id(spawn, spawn["room"], entry, index, true)
			arena.floor_state.record_dead_spawn(floor, id)


## Every floor `arena`'s loader loads from here on, in order, as the `floor` of each
## document off `floor_loaded`. A test loop that samples `arena.floor_index` once per
## iteration can miss a floor that was entered and left inside one iteration: the
## engine runs up to `max_physics_steps_per_frame` physics ticks to catch up after a
## stalled frame, and the next load overwrites `floor_index`. A signal cannot miss
## one. Call it after `add_child(arena)`, so `Arena.build_floor`, connected first,
## has already run when an entry is appended; a refused load emits nothing and is
## not recorded.
static func record_floor_loads(arena: Arena) -> Array[int]:
	var loaded: Array[int] = []
	arena.floor_loader.floor_loaded.connect(
		func(doc: Dictionary) -> void: loaded.append(int(doc["floor"]))
	)
	return loaded


## Four rooms in a square: placed right, down, and right-of-down by the ordered
## walk, so `loop_edge` is a loop edge. The default is the square's diagonal;
## `["room:1", "room:3"]` is the vertical side, whose centres share an x.
static func make_square_of_rooms_doc(loop_edge: Array = ["room:1", "room:2"]) -> Dictionary:
	return {
		"rooms": _square_rooms(4),
		"edges":
		[
			["room:0", "room:1"],
			["room:0", "room:2"],
			["room:2", "room:3"],
			loop_edge,
		],
	}


## Three rooms in a row, placed by the ordered walk to the right of one another,
## so `loop_edge` (`["room:0", "room:2"]` for the aligned one) is a loop edge
## between two rooms whose centres share a y.
static func make_chain_of_rooms_doc(loop_edge: Array) -> Dictionary:
	return {
		"rooms": _square_rooms(3),
		"edges": [["room:0", "room:1"], ["room:1", "room:2"], loop_edge],
	}


## One hub room and `leaves` (each `[id, w, h]`), a tree edge from the hub to
## every leaf. The default is the hub of six (#459); a suite that wants fewer
## leaves, so every run lands on its own side, passes its own.
static func make_hub_doc(leaves: Array = HUB_LEAVES) -> Dictionary:
	var rooms: Array = [{"id": HUB_ROOM, "w": HUB_SIZE[0], "h": HUB_SIZE[1]}]
	var edges: Array = []
	for leaf: Array in leaves:
		rooms.append({"id": leaf[0], "w": leaf[1], "h": leaf[2]})
		edges.append([HUB_ROOM, leaf[0]])
	return {"rooms": rooms, "edges": edges}


## Every floor the walkability sweeps build, labelled for a failure message:
## `SWEEP_FLOORS` generated floors for each of `SWEEP_SEEDS`, then the
## `BUNDLED_FLOORS` bundled ones.
static func walkable_cases() -> Array[Dictionary]:
	var cases: Array[Dictionary] = []
	for run_seed: int in SWEEP_SEEDS:
		for floor: int in range(1, SWEEP_FLOORS + 1):
			(
				cases
				. append(
					{
						"label": "seed %d floor %d" % [run_seed, floor],
						"doc": LocalFloorGenerator.build("world-1", floor, run_seed),
					}
				)
			)
	for floor: int in BUNDLED_FLOORS:
		var path := FloorLoader.LOCAL_FLOOR_PATH % floor
		cases.append({"label": path, "doc": read_doc(path)})
	return cases


## The path of the one `contract/fixtures/floor/valid/` fixture `file_name`.
static func floor_fixture_path(file_name: String) -> String:
	return "%s/fixtures/floor/valid/%s" % [ContractLoader.contract_dir(), file_name]


## Every `contract/fixtures/floor/valid/*.json` path, sorted so a suite that
## iterates them reports failures in a stable order.
static func floor_fixture_paths() -> Array:
	var dir_path := "%s/fixtures/floor/valid" % ContractLoader.contract_dir()
	var dir := DirAccess.open(dir_path)
	if dir == null:
		return []
	var paths: Array = []
	for file_name in dir.get_files():
		if file_name.ends_with(".json"):
			paths.append("%s/%s" % [dir_path, file_name])
	paths.sort()
	return paths


## The floor document at `path`. Empty is never a document a floor suite meant
## to build, so it stops the run like `record_roster_dead`'s missing seed does.
static func read_doc(path: String) -> Dictionary:
	var doc := TestSupport.make_floor_doc(path)
	assert(not doc.is_empty(), "cannot read %s" % path)
	return doc


## The hostile entries of a floor document's `spawns`, in document order.
static func hostile_spawns(doc: Dictionary) -> Array:
	return doc["spawns"].filter(
		func(spawn: Dictionary) -> bool:
			return spawn["actor_kind"] == FloorSpawner.HOSTILE_ACTOR_KIND
	)


## The rooms a floor document's encounters may stand in: chambers no miniboss event
## claimed, in layout order.
static func eligible_rooms(doc: Dictionary) -> Array:
	var closed := {}
	for event: Dictionary in doc["events"]:
		if event["kind"] == ContractVocabulary.MINIBOSS_EVENT_KIND:
			closed[event["room"]] = true
	var rooms := []
	for room: Dictionary in doc["rooms"]:
		if room["kind"] == "chamber" and not closed.has(room["id"]):
			rooms.append(room["id"])
	return rooms


## Encounter id to the member ordinal each of its bodies is keyed on, in the order
## the bodies stand, for a floor `LocalFloorGenerator` built. A body's place in its
## group is not its ordinal once the ceilings have taken one out (#1330).
static func member_ordinals(doc: Dictionary) -> Dictionary:
	var floor := int(doc["floor"])
	var rooms: Array[String] = []
	rooms.assign(eligible_rooms(doc))
	var ranks := LocalEncounters._tentative(int(doc["seed"]), floor, rooms, false).map(
		func(group: Array) -> Array:
			return group.map(func(spawn: Dictionary) -> String: return spawn["rank"])
	)
	var members := LocalEncounters.capped_members(ranks, floor)
	var ordinals := {}
	for index: int in members.size():
		ordinals["encounter:%d:%d" % [floor, index]] = members[index]
	return ordinals


## The hostile bodies standing in `room_id` of `arena`'s built floor. A floor's
## spawns carry their room in their actor id, so a suite can ask for one room's
## bodies without re-deriving the embedding to find them by position.
static func enemies_in_room(arena: Arena, room_id: String) -> Array:
	var prefix := "enemy:%s:" % room_id
	var found: Array = []
	for child in arena.actors.get_children():
		if child is EnemySquare and String(child.actor_id).begins_with(prefix):
			found.append(child)
	return found


## One line per pair of bodies standing closer than a tile (the #153 rule), empty
## when every body stands apart. Read straight after a build, before any physics
## frame can have pushed a body.
static func bodies_within_a_tile(arena: Arena) -> Array[String]:
	var bodies: Array[Actor] = []
	for child in arena.actors.get_children():
		if child is Actor:
			bodies.append(child as Actor)
	var found: Array[String] = []
	for left_index in bodies.size():
		for right_index in range(left_index + 1, bodies.size()):
			var left := bodies[left_index]
			var right := bodies[right_index]
			var apart := left.global_position.distance_to(right.global_position)
			if apart < Arena.TILE_PX:
				found.append(
					(
						"%s and %s stand %s px apart at %s and %s"
						% [
							left.actor_id,
							right.actor_id,
							apart,
							left.global_position,
							right.global_position
						]
					)
				)
	return found


## `FloorBuilder.build(doc)`, its root freed when `suite`'s case ends. For the
## handful of floors a case builds; a sweep over hundreds builds directly and
## frees each root itself, or every tree stays alive until the case is over.
static func build_floor(suite: GdUnitTestSuite, doc: Dictionary) -> Dictionary:
	var built := FloorBuilder.build(doc)
	suite.auto_free(built["root"])
	return built


## The wall pieces a `FloorBuilder.WALK_BOX_PX` box walking `points` leg by leg
## meets on the built floor. A piece met by two legs is listed once per leg.
static func path_wall_hits(built: Dictionary, points: PackedVector2Array) -> Array[Rect2]:
	var hits: Array[Rect2] = []
	for index in maxi(0, points.size() - 1):
		hits.append_array(
			wall_rects_crossed(
				built["root"], points[index], points[index + 1], FloorBuilder.WALK_BOX_PX
			)
		)
	return hits


## Every wall piece of a built floor that a `body_px` box walking straight from
## `from` to `to` would hit, as world rects (#459). Walls are the `StaticBody2D`
## pieces under `Walls/<group>/Piece<n>` that `FloorBuilder._draw_walls` makes,
## each centred on its body's position with a `RectangleShape2D` the wall's size.
## A tree edge's run is axis-aligned, both rooms sitting on the anchor's centre
## line, so the box swept between the two centres is exactly the walk.
static func wall_rects_crossed(
	floor_root: Node2D, from: Vector2, to: Vector2, body_px: float
) -> Array[Rect2]:
	var swept := FloorBuilder.swept_box(from, to, body_px)
	var crossed: Array[Rect2] = []
	var by_group := wall_rects_by_group(floor_root)
	for group_name: String in by_group:
		for rect: Rect2 in by_group[group_name]:
			if rect.intersects(swept):
				crossed.append(rect)
	return crossed


## A built floor's wall pieces as world rects, keyed by wall group node name
## (`Wall:<room>:<side>` as the engine spells it, `wall_group_name`). Read off
## the `StaticBody2D` shapes rather than re-derived, so an audit has its own wall
## truth independent of the builder's arithmetic.
static func wall_rects_by_group(floor_root: Node2D) -> Dictionary:
	var by_group: Dictionary = {}
	var walls := floor_root.get_node_or_null("Walls")
	if walls == null:
		return by_group
	for group: Node in walls.get_children():
		var rects: Array[Rect2] = []
		_collect_solid(group, _offset_above(group, floor_root), rects)
		by_group[String(group.name)] = rects
	return by_group


## Every `StaticBody2D` `RectangleShape2D` under `floor_root` as a world rect, on
## whatever collision layer, each centred on the sum of the `Node2D` positions
## from its body up to the root. Only the ones under `floor_root/<layer_name>`
## when `layer_name` is given. Sibling of `wall_rects_by_group`, which reads the
## room walls alone; this reads the shapes, never the builder's arithmetic.
static func solid_rects(floor_root: Node2D, layer_name: String = "") -> Array[Rect2]:
	var rects: Array[Rect2] = []
	var start: Node = floor_root
	if not layer_name.is_empty():
		start = floor_root.get_node_or_null(layer_name)
	if start != null:
		_collect_solid(start, _offset_above(start, floor_root), rects)
	return rects


## What a body may stand on in a built floor: the room rects, the painted
## corridor segment rects, and the elbow corner squares the builder leaves
## unpainted. The truth comes from the painted fills and the room rects.
static func walkable_rects(built: Dictionary) -> Array[Rect2]:
	var rects: Array[Rect2] = []
	for room_id: String in built["room_rects"]:
		rects.append(built["room_rects"][room_id])
	rects.append_array(_segment_rects((built["root"] as Node2D).get_node("Corridors")))
	rects.append_array(
		FloorBuilder.corner_pockets(built[FloorBuilder.PATHS_KEY], built["room_rects"])
	)
	return rects


## Whether `box`, sampled at its corners, edge midpoints and centre, lies inside
## the union of `rects`.
static func box_in_area(box: Rect2, rects: Array[Rect2]) -> bool:
	var half := box.size * 0.5
	var center := box.get_center()
	for dx: float in [-half.x, 0.0, half.x]:
		for dy: float in [-half.y, 0.0, half.y]:
			var point := center + Vector2(dx, dy)
			var inside := false
			for rect: Rect2 in rects:
				if _holds(rect, point):
					inside = true
					break
			if not inside:
				return false
	return true


## The node name `FloorBuilder._draw_walls` gives `room_id`'s `side` wall group,
## as the engine stores it (`:` is not a legal node-name character).
static func wall_group_name(room_id: String, side: String) -> String:
	return FloorBuilder.wall_group_name(room_id, side)


## One file of `contract/fixtures/floor_openings/`, parsed, `{}` when unreadable.
static func opening_vectors(file_name: String) -> Dictionary:
	var path := "%s/%s" % [OPENINGS_DIR % ContractLoader.contract_dir(), file_name]
	var parsed: Variant = ContractLoader.read_json(path)
	return parsed if parsed is Dictionary else {}


## Every way `edges` breaks the room-graph contract over `room_ids`, in document
## order: the oracle's `floor_edges.edge_offenders`, code for code and string for
## string, `code@a>b` for an edge and `code@room` for a room. Per edge: unknown
## room, self loop, tree prefix (the first `rooms - 1` edges), duplicate, and an
## edge flagged by one is not flagged again; `room_unreachable` comes last.
static func edge_offenders(room_ids: Array, edges: Array) -> Array[String]:
	var tree_edge_count := maxi(0, room_ids.size() - 1)
	var seen: Dictionary = {}
	var offenders: Array[String] = []
	for index in edges.size():
		var left := String(edges[index][0])
		var right := String(edges[index][1])
		var pair := _unordered_pair(left, right)
		var code := _edge_code(index, left, right, room_ids, tree_edge_count, seen.has(pair))
		seen[pair] = true
		if not code.is_empty():
			offenders.append("%s@%s>%s" % [code, left, right])
	if not room_ids.is_empty():
		var visited := _reachable(String(room_ids[0]), edges)
		for room_id: Variant in room_ids:
			if not visited.has(String(room_id)):
				offenders.append("%s@%s" % [ROOM_UNREACHABLE, room_id])
	return offenders


## The room ids of a floor document, in document order.
static func room_ids_of(doc: Dictionary) -> Array:
	var ids: Array = []
	for room: Dictionary in doc.get("rooms", []):
		ids.append(String(room["id"]))
	return ids


## Every generated floor at `floor` over `seeds` that rolls a miniboss event, as
## `{"seed": int, "doc": Dictionary, "rooms": Array}`, where `rooms` lists the
## miniboss events' room ids (#1043). Callers assert the result is non-empty, so
## a sweep that lands no miniboss fails instead of passing on nothing.
static func find_miniboss_builds(
	floor: int, seeds: Array = SWEEP_SEEDS, world: String = "world-1"
) -> Array[Dictionary]:
	var found: Array[Dictionary] = []
	for seed: int in seeds:
		var doc := LocalFloorGenerator.build(world, floor, seed)
		var rooms: Array = []
		for event: Dictionary in doc["events"]:
			if String(event["kind"]) == ContractVocabulary.MINIBOSS_EVENT_KIND:
				rooms.append(String(event["room"]))
		if not rooms.is_empty():
			found.append({"seed": seed, "doc": doc, "rooms": rooms})
	return found


## Every way a built floor's doors and corridors fail a body, one line per
## offence, `edge=(a,b) rooms=(...) code=C` (the caller prefixes the floor). The
## first `rooms - 1` edges are the tree: one with no corridor is an offence. A
## loop edge with none was skipped by the builder, which is allowed (#864) and
## counted by `classify_loop_edges`, not here.
static func opening_offenders(built: Dictionary, doc: Dictionary) -> Array[String]:
	var offenders: Array[String] = []
	var rects: Dictionary = built["room_rects"]
	var paths: Dictionary = built[FloorBuilder.PATHS_KEY]
	var sides: Dictionary = built[FloorBuilder.DOOR_SIDES_KEY]
	var corridors: Node = (built["root"] as Node2D).get_node("Corridors")
	var walls := wall_rects_by_group(built["root"])
	var segments := _segment_rects(corridors)
	var edges: Array = doc.get("edges", [])
	var tree_edge_count := maxi(0, (doc.get("rooms", []) as Array).size() - 1)
	for index in edges.size():
		var a := String(edges[index][0])
		var b := String(edges[index][1])
		var label := "edge=(%s,%s)" % [a, b]
		var group_name := FloorBuilder.corridor_group_name(a, b)
		if not paths.has(group_name):
			if index < tree_edge_count:
				offenders.append("%s rooms=(%s,%s) code=%s" % [label, a, b, TREE_EDGE_UNROUTED])
			continue
		var path: PackedVector2Array = paths[group_name]
		for code: String in _path_codes(built, path, a, b, corridors.get_node(group_name)):
			offenders.append("%s rooms=(%s,%s) code=%s" % [label, a, b, code])
		var group_sides: Dictionary = sides.get(group_name, {})
		for room_id: String in group_sides:
			var code := _door_code(rects, room_id, group_sides[room_id], walls, segments)
			if not code.is_empty():
				offenders.append("%s rooms=(%s) code=%s" % [label, room_id, code])
	return offenders


## One entry per loop edge (index `rooms - 1` and up), in document order: which
## elbow `FloorBuilder` prefers, how many wall pieces a `WALK_BOX_PX` box meets
## along it and along the other elbow, the resulting class, and whether the
## builder routed it. Measurement only (#864): it calls the builder's own private
## rules (`_elbow`, `_crossings`, `_run_length`, `_side_facing`, `_wall_pieces`)
## rather than copying them, and reads every wall but the edge's own two off the
## built floor, so it works on whatever door set the builder under test cut.
static func classify_loop_edges(built: Dictionary, doc: Dictionary) -> Array[Dictionary]:
	var entries: Array[Dictionary] = []
	var rects: Dictionary = built["room_rects"]
	var paths: Dictionary = built[FloorBuilder.PATHS_KEY]
	var walls := wall_rects_by_group(built["root"])
	var edges: Array = doc.get("edges", [])
	var tree_edge_count := maxi(0, (doc.get("rooms", []) as Array).size() - 1)
	for index in range(tree_edge_count, edges.size()):
		var a := String(edges[index][0])
		var b := String(edges[index][1])
		var a_center := (rects[a] as Rect2).get_center()
		var b_center := (rects[b] as Rect2).get_center()
		var horizontal_first := FloorBuilder._elbow(a_center, b_center, true)
		var vertical_first := FloorBuilder._elbow(a_center, b_center, false)
		var preferred_horizontal := not (
			FloorBuilder._crossings(vertical_first, rects, a, b)
			< FloorBuilder._crossings(horizontal_first, rects, a, b)
		)
		var preferred_hits := _elbow_wall_hits(rects, walls, a, b, preferred_horizontal)
		var other_hits := _elbow_wall_hits(rects, walls, a, b, not preferred_horizontal)
		var elbow_class := ELBOW_NEITHER
		if preferred_hits == 0:
			elbow_class = ELBOW_PREFERRED
		elif other_hits == 0:
			elbow_class = ELBOW_OTHER_ONLY
		var routed := paths.has(FloorBuilder.corridor_group_name(a, b))
		(
			entries
			. append(
				{
					"edge_index": index,
					"a": a,
					"b": b,
					"aligned":
					(
						is_equal_approx(a_center.x, b_center.x)
						or is_equal_approx(a_center.y, b_center.y)
					),
					"preferred_horizontal_first": preferred_horizontal,
					"preferred_hits": preferred_hits,
					"other_hits": other_hits,
					"elbow_class": elbow_class,
					"routed": routed,
					"late_door": not routed and elbow_class == ELBOW_PREFERRED,
				}
			)
		)
	return entries


## `classify_loop_edges` entries summed by class, plus how many were routed and
## skipped and how many skipped ones a later edge's door made walkable.
static func tally_classes(entries: Array[Dictionary]) -> Dictionary:
	var tally := {
		ELBOW_PREFERRED: 0,
		ELBOW_OTHER_ONLY: 0,
		ELBOW_NEITHER: 0,
		"late_door": 0,
		"routed": 0,
		"skipped": 0,
	}
	for entry: Dictionary in entries:
		tally[entry["elbow_class"]] += 1
		tally["routed" if entry["routed"] else "skipped"] += 1
		if entry["late_door"]:
			tally["late_door"] += 1
	return tally


## Six rooms whose one loop edge, room:3 -> room:5, is aligned (both centres at
## y 256) and runs straight through room:2, whose left wall has no door: its
## doors are up to room:0 and right to room:3. The aligned shortcut a bot would
## take is therefore a wall. The only walkable route between the two is
## room:5, room:4, room:0, room:2, room:3.
static func make_blocked_aligned_loop_doc() -> Dictionary:
	var rooms: Array = []
	for spec: Array in [
		["room:0", 5, 5],
		["room:1", 5, 5],
		["room:2", 6, 5],
		["room:3", 6, 4],
		["room:4", 4, 5],
		["room:5", 4, 5],
	]:
		rooms.append({"id": spec[0], "w": spec[1], "h": spec[2]})
	return {
		"rooms": rooms,
		"edges":
		[
			["room:0", "room:1"],
			["room:0", "room:2"],
			["room:2", "room:3"],
			["room:0", "room:4"],
			["room:4", "room:5"],
			["room:3", "room:5"],
		],
	}


static func _edge_code(
	index: int, left: String, right: String, room_ids: Array, tree_edge_count: int, repeated: bool
) -> String:
	if not room_ids.has(left) or not room_ids.has(right):
		return EDGE_UNKNOWN_ROOM
	if left == right:
		return EDGE_SELF_LOOP
	if (
		index < tree_edge_count
		and (right != String(room_ids[index + 1]) or not room_ids.slice(0, index + 1).has(left))
	):
		return TREE_PREFIX_NOT_PARENT_FIRST
	if repeated:
		return EDGE_DUPLICATE
	return ""


static func _unordered_pair(left: String, right: String) -> String:
	return "%s|%s" % ([left, right] if left < right else [right, left])


static func _reachable(entry: String, edges: Array) -> Dictionary:
	var adjacency: Dictionary = {}
	for edge: Array in edges:
		var left := String(edge[0])
		var right := String(edge[1])
		if not adjacency.has(left):
			adjacency[left] = []
		if not adjacency.has(right):
			adjacency[right] = []
		(adjacency[left] as Array).append(right)
		(adjacency[right] as Array).append(left)
	var seen := {entry: true}
	var queue: Array[String] = [entry]
	var head := 0
	while head < queue.size():
		for neighbour: String in adjacency.get(queue[head], []):
			if not seen.has(neighbour):
				seen[neighbour] = true
				queue.append(neighbour)
		head += 1
	return seen


## The path codes of one drawn corridor: its ends in the wrong rooms, a wall in
## its walk, or a stretch of it over neither a room nor its own segments.
static func _path_codes(
	built: Dictionary, path: PackedVector2Array, a: String, b: String, group: Node
) -> Array[String]:
	var codes: Array[String] = []
	var rects: Dictionary = built["room_rects"]
	if (
		a == b
		or path.size() < 2
		or not (rects[a] as Rect2).has_point(path[0])
		or not (rects[b] as Rect2).has_point(path[path.size() - 1])
	):
		codes.append(ENDPOINT_NOT_IN_ROOM)
	if not path_wall_hits(built, path).is_empty():
		codes.append(PATH_HITS_WALL)
	var own: Array[Rect2] = []
	for segment: Node in group.get_children():
		own.append(Rect2((segment as Control).position, (segment as Control).size))
	if _floats(path, rects, own):
		codes.append(PATH_FLOATING)
	return codes


## Whether a sample every half tile along `path` lies on neither a room nor one
## of `own`, the corridor's own segments.
static func _floats(path: PackedVector2Array, rects: Dictionary, own: Array[Rect2]) -> bool:
	var step := Arena.TILE_PX * 0.5
	for index in maxi(0, path.size() - 1):
		var from := path[index]
		var to := path[index + 1]
		var samples := maxi(1, ceili(from.distance_to(to) / step))
		for sample in samples + 1:
			var point := from.lerp(to, float(sample) / samples)
			if not _covered(point, rects.values(), own):
				return true
	return false


## Borders count: an elbow's two legs meet at the corner on the end edge of
## each, which `Rect2.has_point` leaves out.
static func _covered(point: Vector2, rooms: Array, own: Array[Rect2]) -> bool:
	for rect: Rect2 in rooms:
		if _holds(rect, point):
			return true
	for rect: Rect2 in own:
		if _holds(rect, point):
			return true
	return false


static func _holds(rect: Rect2, point: Vector2) -> bool:
	return (
		point.x >= rect.position.x
		and point.x <= rect.end.x
		and point.y >= rect.position.y
		and point.y <= rect.end.y
	)


## `door_gap_missing` when the wall `door_sides` names is one unbroken piece,
## `door_leads_nowhere` when no corridor segment of any group touches the strip
## just outside its gap, else empty. A room placed one wall thickness behind the
## door, its own facing wall doored, also takes it: a run through a third room can
## stop flush against the room it was placed for, the two walls one, and no
## corridor is left between them to touch the strip.
static func _door_code(
	rects: Dictionary, room_id: String, side: String, walls: Dictionary, segments: Array[Rect2]
) -> String:
	if (walls.get(wall_group_name(room_id, side), []) as Array).size() < 2:
		return DOOR_GAP_MISSING
	var strip := _outside_strip(rects[room_id], side)
	for segment: Rect2 in segments:
		if segment.intersects(strip):
			return ""
	var facing := FloorBuilder._opposite(side)
	for other_id: String in rects:
		if (
			other_id != room_id
			and (rects[other_id] as Rect2).intersects(strip)
			and (walls.get(wall_group_name(other_id, facing), []) as Array).size() >= 2
		):
			return ""
	return DOOR_LEADS_NOWHERE


## The strip a body steps into leaving `rect` through the door on `side`: the
## gap's width along the wall, one wall thickness deep beyond its outer face.
static func _outside_strip(rect: Rect2, side: String) -> Rect2:
	var thickness := Arena.TILE_PX
	var door := FloorBuilder.CORRIDOR_TILES * Arena.TILE_PX
	var center := rect.get_center()
	match side:
		FloorBuilder.SIDE_RIGHT:
			return Rect2(rect.end.x + thickness, center.y - door * 0.5, thickness, door)
		FloorBuilder.SIDE_LEFT:
			return Rect2(rect.position.x - thickness * 2.0, center.y - door * 0.5, thickness, door)
		FloorBuilder.SIDE_DOWN:
			return Rect2(center.x - door * 0.5, rect.end.y + thickness, door, thickness)
		_:
			return Rect2(center.x - door * 0.5, rect.position.y - thickness * 2.0, door, thickness)


## Recursively collect rectangle collision shapes as world rects. Both the
## broad solid-shape audit and the grouped wall audit use this traversal.
static func _collect_solid(node: Node, offset: Vector2, into: Array[Rect2]) -> void:
	var here := offset
	if node is Node2D:
		here += (node as Node2D).position
	var body := node as StaticBody2D
	if body != null:
		for child: Node in body.get_children():
			var shape := child as CollisionShape2D
			if shape != null and shape.shape is RectangleShape2D:
				var size := (shape.shape as RectangleShape2D).size
				into.append(Rect2(here + shape.position - size * 0.5, size))
		return
	for child: Node in node.get_children():
		_collect_solid(child, here, into)


## The summed `Node2D` positions from `floor_root` down to, not including, `node`.
static func _offset_above(node: Node, floor_root: Node) -> Vector2:
	var offset := Vector2.ZERO
	var current := node.get_parent()
	while current != null and current != floor_root.get_parent():
		if current is Node2D:
			offset += (current as Node2D).position
		current = current.get_parent()
	return offset


static func _segment_rects(corridors: Node) -> Array[Rect2]:
	var segments: Array[Rect2] = []
	for group: Node in corridors.get_children():
		for segment: Node in group.get_children():
			var control := segment as Control
			if control != null:
				segments.append(Rect2((group as Node2D).position + control.position, control.size))
	return segments


## How many wall pieces a `WALK_BOX_PX` box meets walking the `a` -> `b` elbow
## turned `horizontal_first` or not, leg by leg. Every wall is the built floor's,
## except the two the elbow would open, which are re-derived open with the
## builder's own `_wall_pieces` and the doors its `_side_facing` rule names.
static func _elbow_wall_hits(
	rects: Dictionary, walls: Dictionary, a: String, b: String, horizontal_first: bool
) -> int:
	var a_rect: Rect2 = rects[a]
	var b_rect: Rect2 = rects[b]
	var legs := FloorBuilder._elbow(a_rect.get_center(), b_rect.get_center(), horizontal_first)
	var a_leg: Rect2 = (
		legs[0] if FloorBuilder._run_length(legs[0], horizontal_first) > 0.0 else legs[1]
	)
	var b_leg: Rect2 = (
		legs[1] if FloorBuilder._run_length(legs[1], not horizontal_first) > 0.0 else legs[0]
	)
	var a_side := FloorBuilder._side_facing(a_rect, a_leg)
	var b_side := FloorBuilder._side_facing(b_rect, b_leg)
	var opened := {wall_group_name(a, a_side): true, wall_group_name(b, b_side): true}
	var pieces: Array[Rect2] = []
	for group_name: String in walls:
		if not opened.has(group_name):
			pieces.append_array(walls[group_name])
	var door := FloorBuilder.CORRIDOR_TILES * Arena.TILE_PX
	pieces.append_array(FloorBuilder._wall_pieces(a_rect, a_side, Arena.TILE_PX, door))
	pieces.append_array(FloorBuilder._wall_pieces(b_rect, b_side, Arena.TILE_PX, door))
	var path := FloorBuilder._elbow_path(a_rect.get_center(), b_rect.get_center(), horizontal_first)
	var hits := 0
	for index in path.size() - 1:
		var swept := FloorBuilder.swept_box(path[index], path[index + 1])
		for piece: Rect2 in pieces:
			if piece.intersects(swept):
				hits += 1
	return hits


## `count` 4x4 rooms, ids `room:0` upward.
static func _square_rooms(count: int) -> Array:
	var rooms: Array = []
	for index in count:
		rooms.append({"id": "room:%d" % index, "w": 4, "h": 4})
	return rooms
