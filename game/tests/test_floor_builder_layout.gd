extends GdUnitTestSuite

# The room graph is the oracle's (D-FLOOR); only its *embedding* into world
# space is Godot's. That embedding is a pure function of `rooms`/`edges`/`w`/`h`
# — no seed, no RNG — so the same document has to land the same rooms in the
# same places every time, or two peers of one listen server would be walking
# different floors.

# `05_miniboss_bravest.json`'s ninth edge is the loop edge `_loop_edges()`
# appends after the eight spanning-tree edges: both its endpoints are already
# placed by the ordered single-pass walk, so it routes as an elbow rather than
# a tree run. Its centres share y, so the elbow is a straight run through
# room:0 and room:4 on their tree doors, drawn as two segment nodes whose second
# leg has zero length. It is the stored loop edge a body can walk (#864);
# `02_deeper_floor.json`'s room:1 -> room:4 is not, and is no longer drawn.
const LOOP_FIXTURE := "05_miniboss_bravest.json"
const LOOP_EDGE_A := "room:1"
const LOOP_EDGE_B := "room:6"

# `FloorFixtures.make_square_of_rooms_doc()`'s own four rooms: the loop edge runs
# across the square's diagonal, from `DIAGONAL_A` to `DIAGONAL_B`, and turns
# inside `CORNER_ROOM`.
const CORNER_ROOM := "room:0"
const DIAGONAL_A := "room:1"
const DIAGONAL_B := "room:2"

## The walkability sweep builds floors one to this, for each of
## `FloorFixtures.SWEEP_SEEDS`.
const SWEEP_FLOORS := 10
## How many bundled `floors/local/floor_<n>.json` the sweep also walks.
const BUNDLED_FLOORS := 3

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


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_the_same_document_always_embeds_to_the_same_room_positions() -> void:
	for path: String in FloorFixtures.floor_fixture_paths():
		var doc := FloorFixtures.read_doc(path)
		var first := FloorFixtures.build_floor(self, doc)
		var second := FloorFixtures.build_floor(self, doc)
		(
			assert_dict(first["room_centers"])
			. override_failure_message("%s embedded differently on a second build" % path)
			. is_equal(second["room_centers"])
		)


func test_no_two_rooms_overlap() -> void:
	for path: String in FloorFixtures.floor_fixture_paths():
		var built := FloorFixtures.build_floor(self, FloorFixtures.read_doc(path))
		var rects: Dictionary = built["room_rects"]
		var ids: Array = rects.keys()
		for i in ids.size():
			for j in range(i + 1, ids.size()):
				var a: Rect2 = rects[ids[i]]
				var b: Rect2 = rects[ids[j]]
				(
					assert_bool(a.intersects(b))
					. override_failure_message("%s: %s and %s overlap" % [path, ids[i], ids[j]])
					. is_false()
				)


## One corridor group per routed edge: every tree edge always, and a loop edge
## only when a body can walk its preferred elbow (#864), so a fixture can have
## fewer groups than edges but never more.
func test_every_room_has_a_center_and_every_routed_edge_has_one_corridor_group() -> void:
	for path: String in FloorFixtures.floor_fixture_paths():
		var doc := FloorFixtures.read_doc(path)
		var built := FloorFixtures.build_floor(self, doc)
		var centers: Dictionary = built["room_centers"]
		for room: Dictionary in doc["rooms"]:
			(
				assert_bool(centers.has(room["id"]))
				. override_failure_message("%s: %s was never placed" % [path, room["id"]])
				. is_true()
			)
		var corridors: Node = (built["root"] as Node2D).get_node("Corridors")
		var paths: Dictionary = built[FloorBuilder.PATHS_KEY]
		var edges: Array = doc["edges"]
		(
			assert_int(corridors.get_child_count())
			. override_failure_message("%s: one corridor group per routed edge" % path)
			. is_equal(paths.size())
		)
		assert_int(paths.size()).is_less_equal(edges.size())
		for index in mini(edges.size(), (doc["rooms"] as Array).size() - 1):
			var group_name := FloorBuilder.corridor_group_name(edges[index][0], edges[index][1])
			(
				assert_bool(paths.has(group_name))
				. override_failure_message("%s: tree edge %s was not routed" % [path, group_name])
				. is_true()
			)


## An edge whose endpoints are both already placed routes as an elbow: two
## segment nodes, one per leg, and a door on each endpoint room. This one is
## aligned, so its second leg has zero length; the square diagonal below is the
## L-shaped case.
func test_a_loop_edge_routes_as_a_two_segment_group_with_a_door_on_each_end() -> void:
	var built := FloorFixtures.build_floor(
		self, FloorFixtures.read_doc(FloorFixtures.floor_fixture_path(LOOP_FIXTURE))
	)
	var group_name := FloorBuilder.corridor_group_name(LOOP_EDGE_A, LOOP_EDGE_B)
	var corridors: Node = (built["root"] as Node2D).get_node("Corridors")
	var group: Node = corridors.get_node_or_null(group_name)
	(
		assert_bool(group != null)
		. override_failure_message("no corridor group %s" % group_name)
		. is_true()
	)
	if group == null:
		return
	(
		assert_int(group.get_child_count())
		. override_failure_message(
			"two segment nodes; an aligned edge's second leg has zero length"
		)
		. is_equal(2)
	)
	var doors: Dictionary = built["door_gaps"]
	var opened: Array = doors.get(group_name, [])
	assert_array(opened).contains([LOOP_EDGE_A, LOOP_EDGE_B])


## Every tree edge is a straight run between two rooms placed adjacent to each
## other, so it stays a single segment — the counterpart to the loop edge above.
func test_tree_edges_stay_single_segment_runs() -> void:
	var doc := FloorFixtures.read_doc(FloorFixtures.floor_fixture_path(LOOP_FIXTURE))
	var built := FloorFixtures.build_floor(self, doc)
	var loop_name := FloorBuilder.corridor_group_name(LOOP_EDGE_A, LOOP_EDGE_B)
	var corridors: Node = (built["root"] as Node2D).get_node("Corridors")
	for group in corridors.get_children():
		if String(group.name) == loop_name:
			continue
		(
			assert_int(group.get_child_count())
			. override_failure_message("%s is a tree edge and must be one run" % group.name)
			. is_equal(1)
		)


## The fixtures' graphs are sparse enough that a loop edge's chosen elbow never
## lands in a room it does not belong to, so this doc comes from `FloorFixtures`
## rather than `contract/fixtures/`: four rooms in a square, and the loop edge
## across the diagonal turns at whichever corner of it is another room's centre.
## Both elbow orders cross a third room, so `_crossings` cannot dodge it and the
## trim is the only thing that can keep the corridor out.
func test_a_loop_edge_is_trimmed_out_of_a_third_room_it_turns_inside_of() -> void:
	var built := FloorFixtures.build_floor(self, FloorFixtures.make_square_of_rooms_doc())
	var corner_rect: Rect2 = (built["room_rects"] as Dictionary)[CORNER_ROOM]
	var group_name := FloorBuilder.corridor_group_name(DIAGONAL_A, DIAGONAL_B)
	var corridors: Node = (built["root"] as Node2D).get_node("Corridors")
	var group: Node = corridors.get_node_or_null(group_name)
	(
		assert_bool(group != null)
		. override_failure_message("no corridor group %s" % group_name)
		. is_true()
	)
	if group == null:
		return
	for segment in group.get_children():
		var rect := Rect2((segment as Control).position, (segment as Control).size)
		(
			assert_bool(corner_rect.intersects(rect))
			. override_failure_message("%s runs under %s at %s" % [segment.name, CORNER_ROOM, rect])
			. is_false()
		)


## #459: a tree edge is a straight run from one room's centre to the other's, and
## the bot (or a player) walks exactly that line. Seed 2's floor 3 pushed
## `room:7` past `room:5` and ran its corridor into `room:5`'s doorless up wall,
## which cut off the checkpoint and the stairs. Nothing a run crosses may be a
## wall, on any floor the game builds.
func test_every_tree_edge_can_be_walked_centre_to_centre() -> void:
	var blocked: Array[String] = []
	for case: Dictionary in _walkable_cases():
		blocked.append_array(_blocked_tree_edges(String(case["label"]), case["doc"]))
	(
		assert_array(blocked)
		. override_failure_message("tree edges a body cannot walk:\n%s" % "\n".join(blocked))
		. is_empty()
	)


## A run that has to go past a room placed before it goes through it, never
## beside it: the room must sit on the run's centre line, and both walls it
## faces get a door, listed under the run's group. A run that only grazes a
## room's wall ring would leave a corridor a body cannot fit down.
func test_a_run_through_a_third_room_opens_a_door_on_both_of_its_facing_walls() -> void:
	var doc := _hub_of_six()
	var built := FloorFixtures.build_floor(self, doc)
	var rects: Dictionary = built["room_rects"]
	var doors: Dictionary = built["door_gaps"]
	var corridors: Node = (built["root"] as Node2D).get_node("Corridors")
	var problems: Array[String] = []
	var through_rooms := 0
	for group: Node in corridors.get_children():
		var opened: Array = doors.get(String(group.name), [])
		through_rooms += maxi(0, opened.size() - 2)
		for segment: Node in group.get_children():
			var rect := Rect2((segment as Control).position, (segment as Control).size)
			for room_id: String in rects:
				var ring := (rects[room_id] as Rect2).grow(Arena.TILE_PX)
				if ring.intersects(rect) and not opened.has(room_id):
					problems.append("%s crosses %s with no door listed" % [group.name, room_id])
	problems.append_array(_blocked_tree_edges("hub of six", doc))
	(
		assert_int(through_rooms)
		. override_failure_message("no run went through a third room, so the case proves nothing")
		. is_greater(0)
	)
	assert_array(problems).override_failure_message("\n".join(problems)).is_empty()


## The other side of the push fix: a floor whose every room fit at the nominal
## corridor length, with no run past another room, embeds where it always did.
## Pinned rather than compared build to build, which the determinism case does.
func test_floors_that_never_needed_a_push_keep_their_embedding() -> void:
	var pinned := {
		"01_basic.json":
		{
			"room:0": Vector2(0.0, 0.0),
			"room:1": Vector2(320.0, 0.0),
			"room:2": Vector2(0.0, 272.0),
			"room:3": Vector2(736.0, 0.0),
		},
		"02_deeper_floor.json":
		{
			"room:0": Vector2(0.0, 0.0),
			"room:1": Vector2(336.0, 0.0),
			"room:2": Vector2(0.0, 272.0),
			"room:3": Vector2(656.0, 0.0),
			"room:4": Vector2(0.0, 592.0),
			"room:5": Vector2(384.0, 592.0),
		},
	}
	for file_name: String in pinned:
		var built := FloorFixtures.build_floor(
			self, FloorFixtures.read_doc(FloorFixtures.floor_fixture_path(file_name))
		)
		(
			assert_dict(built["room_centers"])
			. override_failure_message("%s moved: %s" % [file_name, built["room_centers"]])
			. is_equal(pinned[file_name])
		)


## Every floor the walkability case builds, labelled for its failure message.
func _walkable_cases() -> Array[Dictionary]:
	var cases: Array[Dictionary] = []
	for run_seed: int in FloorFixtures.SWEEP_SEEDS:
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
		cases.append({"label": path, "doc": FloorFixtures.read_doc(path)})
	return cases


## The tree edges of `doc` (its first `rooms - 1` edges, `_place_tree_edges`'
## spanning tree) whose centre-to-centre walk hits a wall, one line each.
func _blocked_tree_edges(label: String, doc: Dictionary) -> Array[String]:
	var built := FloorFixtures.build_floor(self, doc)
	var centers: Dictionary = built["room_centers"]
	var edges: Array = doc["edges"]
	var blocked: Array[String] = []
	for index in mini(edges.size(), (doc["rooms"] as Array).size() - 1):
		var a := String(edges[index][0])
		var b := String(edges[index][1])
		var walls := FloorFixtures.path_wall_hits(
			built, PackedVector2Array([centers[a], centers[b]])
		)
		if not walls.is_empty():
			blocked.append("%s: %s -> %s hits %s" % [label, a, b, walls])
	return blocked


func _hub_of_six() -> Dictionary:
	var rooms: Array = [{"id": HUB_ROOM, "w": HUB_SIZE[0], "h": HUB_SIZE[1]}]
	var edges: Array = []
	for leaf: Array in HUB_LEAVES:
		rooms.append({"id": leaf[0], "w": leaf[1], "h": leaf[2]})
		edges.append([HUB_ROOM, leaf[0]])
	return {"rooms": rooms, "edges": edges}
