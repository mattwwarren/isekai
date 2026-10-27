class_name FloorFixtures
extends RefCounted

## The floor-document fixtures the floor suites share: one anonymous hostile
## spawn entry, the two-room floor built around it, the checkpoint and stairs up
## a built floor stands, the roster recorded dead, the bare room-graph documents
## the layout suites embed, and every valid contract floor fixture's path. Not a
## test suite itself; `scripts/game-tests.sh` excludes it.
## Lives apart from `TestSupport` so that file stays under gdlint's
## `max-file-lines` (#813); `TestSupport.make_floor_doc` stays there.

## The generated floors the walkability sweeps build, by seed: a dozen in a row,
## then the seeds other suites pin (`test_floor_spawns`, `test_solo_run`,
## `test_full_run_bot`).
const SWEEP_SEEDS: Array[int] = [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 4242, 12345, 991]
## The world, and how many of its floors from zero up, the thousand-floor mirror
## sweeps build at `LocalFloorGenerator.seed_for_world(MIRROR_SWEEP_WORLD)`.
const MIRROR_SWEEP_WORLD := "sweep"
const MIRROR_SWEEP_FLOORS := 1000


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
	var walls := floor_root.get_node_or_null("Walls")
	if walls == null:
		return crossed
	for group: Node in walls.get_children():
		for piece: Node in group.get_children():
			var body := piece as StaticBody2D
			if body == null:
				continue
			for child: Node in body.get_children():
				var shape := child as CollisionShape2D
				if shape == null or not shape.shape is RectangleShape2D:
					continue
				var size := (shape.shape as RectangleShape2D).size
				var center := (group as Node2D).position + body.position
				var rect := Rect2(center - size * 0.5, size)
				if rect.intersects(swept):
					crossed.append(rect)
	return crossed


## `count` 4x4 rooms, ids `room:0` upward.
static func _square_rooms(count: int) -> Array:
	var rooms: Array = []
	for index in count:
		rooms.append({"id": "room:%d" % index, "w": 4, "h": 4})
	return rooms
