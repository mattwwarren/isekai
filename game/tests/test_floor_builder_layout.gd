extends GdUnitTestSuite

# The room graph is the oracle's (D-FLOOR); only its *embedding* into world
# space is Godot's. That embedding is a pure function of `rooms`/`edges`/`w`/`h`
# — no seed, no RNG — so the same document has to land the same rooms in the
# same places every time, or two peers of one listen server would be walking
# different floors.

# `02_deeper_floor.json`'s sixth edge is the loop edge `_loop_edges()` appends
# after the five spanning-tree edges: both its endpoints are already placed by
# the ordered single-pass walk, so it routes as an L rather than a straight run.
const LOOP_FIXTURE := "02_deeper_floor.json"
const LOOP_EDGE_A := "room:1"
const LOOP_EDGE_B := "room:4"

# `_square_of_rooms()`'s own three rooms: the loop edge runs across the square's
# diagonal, from `DIAGONAL_A` to `DIAGONAL_B`, and turns inside `CORNER_ROOM`.
const CORNER_ROOM := "room:0"
const DIAGONAL_A := "room:1"
const DIAGONAL_B := "room:2"


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_the_same_document_always_embeds_to_the_same_room_positions() -> void:
	for path: String in FloorFixtures.floor_fixture_paths():
		var doc := _doc(path)
		var first := _build(doc)
		var second := _build(doc)
		(
			assert_dict(first["room_centers"])
			. override_failure_message("%s embedded differently on a second build" % path)
			. is_equal(second["room_centers"])
		)


func test_no_two_rooms_overlap() -> void:
	for path: String in FloorFixtures.floor_fixture_paths():
		var built := _build(_doc(path))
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


func test_every_room_has_a_center_and_every_edge_has_one_corridor_group() -> void:
	for path: String in FloorFixtures.floor_fixture_paths():
		var doc := _doc(path)
		var built := _build(doc)
		var centers: Dictionary = built["room_centers"]
		for room: Dictionary in doc["rooms"]:
			(
				assert_bool(centers.has(room["id"]))
				. override_failure_message("%s: %s was never placed" % [path, room["id"]])
				. is_true()
			)
		var corridors: Node = (built["root"] as Node2D).get_node("Corridors")
		(
			assert_int(corridors.get_child_count())
			. override_failure_message("%s: one corridor group per edge" % path)
			. is_equal((doc["edges"] as Array).size())
		)


## The A3 resolution's own worked example: an edge whose endpoints are both
## already placed cannot be a straight run, so it routes as two segments and
## opens a door on each endpoint room.
func test_a_loop_edge_routes_as_a_two_segment_group_with_a_door_on_each_end() -> void:
	var built := _build(_doc(_fixture_path(LOOP_FIXTURE)))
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
		. override_failure_message("a loop edge is an L: one horizontal run, one vertical")
		. is_equal(2)
	)
	var doors: Dictionary = built["door_gaps"]
	var opened: Array = doors.get(group_name, [])
	assert_array(opened).contains([LOOP_EDGE_A, LOOP_EDGE_B])


## Every tree edge is a straight run between two rooms placed adjacent to each
## other, so it stays a single segment — the counterpart to the loop edge above.
func test_tree_edges_stay_single_segment_runs() -> void:
	var doc := _doc(_fixture_path(LOOP_FIXTURE))
	var built := _build(doc)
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
## lands in a room it does not belong to, so this doc is built here rather than
## added to `contract/fixtures/`: four rooms in a square, and the loop edge
## across the diagonal turns at whichever corner of it is another room's centre.
## Both elbow orders cross a third room, so `_crossings` cannot dodge it and the
## trim is the only thing that can keep the corridor out.
func test_a_loop_edge_is_trimmed_out_of_a_third_room_it_turns_inside_of() -> void:
	var built := _build(_square_of_rooms())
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


## Rooms placed right, down, and right-of-down by the ordered walk, so the fourth
## edge is a loop edge across the square's diagonal.
func _square_of_rooms() -> Dictionary:
	var rooms: Array = []
	for index in 4:
		rooms.append({"id": "room:%d" % index, "w": 4, "h": 4})
	return {
		"rooms": rooms,
		"edges":
		[
			["room:0", "room:1"],
			["room:0", "room:2"],
			["room:2", "room:3"],
			["room:1", "room:2"],
		],
	}


func _fixture_path(file_name: String) -> String:
	return "%s/fixtures/floor/valid/%s" % [ContractLoader.contract_dir(), file_name]


func _doc(path: String) -> Dictionary:
	var doc := TestSupport.make_floor_doc(path)
	assert_bool(doc.is_empty()).override_failure_message("cannot read %s" % path).is_false()
	return doc


func _build(doc: Dictionary) -> Dictionary:
	var built := FloorBuilder.build(doc)
	auto_free(built["root"])
	return built
