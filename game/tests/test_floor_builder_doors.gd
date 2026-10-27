extends GdUnitTestSuite

# A corridor's door has to sit on the wall that faces the room at the other end
# of its edge. A loop edge between rooms whose centres share an axis is a
# straight run with a zero-length elbow leg; handing that leg to a room names no
# wall at all, and the door used to fall on the room's right wall whatever
# direction the other room lay in (#830). These cases measure which wall each
# door of an edge landed on, through `FloorBuilder.build`'s `door_sides`.

const DIRECTIONS := {
	FloorBuilder.SIDE_RIGHT: Vector2(1, 0),
	FloorBuilder.SIDE_DOWN: Vector2(0, 1),
	FloorBuilder.SIDE_LEFT: Vector2(-1, 0),
	FloorBuilder.SIDE_UP: Vector2(0, -1),
}


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


## Each case is a loop edge between two rooms whose centres share an axis, with
## the walls its doors belong on. Both the literal side and the facing predicate
## are asserted, so a typo in this table cannot hide a bug in the builder.
func test_an_aligned_loop_edge_opens_each_door_on_the_wall_facing_the_other_room() -> void:
	var left := FloorBuilder.SIDE_LEFT
	var right := FloorBuilder.SIDE_RIGHT
	var up := FloorBuilder.SIDE_UP
	var down := FloorBuilder.SIDE_DOWN
	var cases: Array[Dictionary] = [
		{
			"name": "chain room:0 -> room:2",
			"doc": FloorFixtures.make_chain_of_rooms_doc(["room:0", "room:2"]),
			"a": "room:0",
			"b": "room:2",
			"a_side": right,
			"b_side": left,
		},
		{
			"name": "chain room:2 -> room:0",
			"doc": FloorFixtures.make_chain_of_rooms_doc(["room:2", "room:0"]),
			"a": "room:2",
			"b": "room:0",
			"a_side": left,
			"b_side": right,
		},
		{
			"name": "square room:1 -> room:3",
			"doc": FloorFixtures.make_square_of_rooms_doc(["room:1", "room:3"]),
			"a": "room:1",
			"b": "room:3",
			"a_side": down,
			"b_side": up,
		},
		{
			"name": "square room:3 -> room:1",
			"doc": FloorFixtures.make_square_of_rooms_doc(["room:3", "room:1"]),
			"a": "room:3",
			"b": "room:1",
			"a_side": up,
			"b_side": down,
		},
		{
			"name": "05_miniboss_bravest room:1 -> room:6",
			"doc":
			FloorFixtures.read_doc(FloorFixtures.floor_fixture_path("05_miniboss_bravest.json")),
			"a": "room:1",
			"b": "room:6",
			"a_side": left,
			"b_side": right,
		},
	]
	for case: Dictionary in cases:
		var built := FloorFixtures.build_floor(self, case["doc"])
		_assert_door_sides(
			built, case["a"], case["b"], case["a_side"], case["b_side"], case["name"]
		)


## A loop edge whose preferred elbow a body cannot walk opens no door at all
## (#864). `02_deeper_floor`'s room:1 -> room:4 used to be pinned here with a
## door down on room:1 and right on room:4: its vertical-first elbow, which runs
## into room:5's doorless up wall, so the test pinned a dead end. Non-aligned
## loop edges a body can walk were right before #830 and must stay right; the
## square diagonal's values are what the builder cut, recorded rather than
## predicted, so a change to which wall a diagonal edge takes is a change this
## suite has to be told about.
func test_a_blocked_loop_edge_opens_no_door_and_an_unaligned_one_keeps_its_doors() -> void:
	var fixture := FloorFixtures.build_floor(
		self, FloorFixtures.read_doc(FloorFixtures.floor_fixture_path("02_deeper_floor.json"))
	)
	var blocked := FloorBuilder.corridor_group_name("room:1", "room:4")
	(
		assert_bool((fixture[FloorBuilder.DOOR_SIDES_KEY] as Dictionary).has(blocked))
		. override_failure_message("02_deeper_floor room:1 -> room:4 still names door sides")
		. is_false()
	)
	(
		assert_bool((fixture["door_gaps"] as Dictionary).has(blocked))
		. override_failure_message("02_deeper_floor room:1 -> room:4 still cuts door gaps")
		. is_false()
	)
	var square := FloorFixtures.build_floor(self, FloorFixtures.make_square_of_rooms_doc())
	_assert_door_sides(
		square,
		"room:1",
		"room:2",
		FloorBuilder.SIDE_LEFT,
		FloorBuilder.SIDE_UP,
		"square diagonal room:1 -> room:2"
	)


## The ticket's acceptance criterion: across a thousand generated floors, no
## door of any edge, tree or loop, is on a wall that does not face its edge's
## other room. The counts ride in the failure message so a regression reads as
## a size, not just a red; an aligned edge is a loop edge, since the oracle lists
## the `rooms - 1` tree edges first and every tree edge is aligned by construction.
## Only a loop edge may have no door at all, skipped because a body cannot walk
## its preferred elbow (#864); a tree edge with none is still a violation.
func test_no_door_in_a_thousand_floors_is_on_a_wall_that_does_not_face_its_edge() -> void:
	var seed := LocalFloorGenerator.seed_for_world(FloorFixtures.MIRROR_SWEEP_WORLD)
	var violations: Array[String] = []
	var aligned_edges := 0
	var aligned_floors := 0
	var skipped_edges := 0
	for floor_index in FloorFixtures.MIRROR_SWEEP_FLOORS:
		var doc := LocalFloorGenerator.build(FloorFixtures.MIRROR_SWEEP_WORLD, floor_index, seed)
		var built := FloorBuilder.build(doc)
		var rects: Dictionary = built["room_rects"]
		var sides: Dictionary = built[FloorBuilder.DOOR_SIDES_KEY]
		var floor_aligned := false
		var tree_edge_count: int = (doc["rooms"] as Array).size() - 1
		for edge_index in (doc["edges"] as Array).size():
			var edge: Array = doc["edges"][edge_index]
			var a := String(edge[0])
			var b := String(edge[1])
			var a_rect: Rect2 = rects[a]
			var b_rect: Rect2 = rects[b]
			var centers_offset := b_rect.get_center() - a_rect.get_center()
			if (
				edge_index >= tree_edge_count
				and (centers_offset.x == 0.0 or centers_offset.y == 0.0)
			):
				aligned_edges += 1
				floor_aligned = true
			var group_sides: Dictionary = sides.get(FloorBuilder.corridor_group_name(a, b), {})
			if edge_index >= tree_edge_count and group_sides.is_empty():
				skipped_edges += 1
				continue
			if not _faces(group_sides.get(a, ""), a_rect, b_rect):
				violations.append("floor %d %s->%s: door on %s" % [floor_index, a, b, a])
			if not _faces(group_sides.get(b, ""), b_rect, a_rect):
				violations.append("floor %d %s->%s: door on %s" % [floor_index, a, b, b])
		if floor_aligned:
			aligned_floors += 1
		(built["root"] as Node).free()
	(
		assert_int(violations.size())
		. override_failure_message(
			(
				(
					"%d doors on a wall not facing their edge (%d aligned edges on %d floors, "
					+ "%d loop edges skipped); first: %s"
				)
				% [
					violations.size(),
					aligned_edges,
					aligned_floors,
					skipped_edges,
					violations.slice(0, 5),
				]
			)
		)
		. is_equal(0)
	)


## Whether a door on `side` of `own` opens toward `other`: the wall's outward
## direction has a positive component along the line between the two centres.
func _faces(side: String, own: Rect2, other: Rect2) -> bool:
	if not DIRECTIONS.has(side):
		return false
	var direction: Vector2 = DIRECTIONS[side]
	return direction.dot(other.get_center() - own.get_center()) > 0.0


## Both doors of the edge `a` -> `b` against the literal sides expected and the
## facing predicate.
func _assert_door_sides(
	built: Dictionary, a: String, b: String, a_side: String, b_side: String, label: String
) -> void:
	var group_name := FloorBuilder.corridor_group_name(a, b)
	var sides: Dictionary = (built[FloorBuilder.DOOR_SIDES_KEY] as Dictionary).get(group_name, {})
	var rects: Dictionary = built["room_rects"]
	assert_str(sides.get(a, "")).override_failure_message("%s: door on %s" % [label, a]).is_equal(
		a_side
	)
	assert_str(sides.get(b, "")).override_failure_message("%s: door on %s" % [label, b]).is_equal(
		b_side
	)
	(
		assert_bool(_faces(sides.get(a, ""), rects[a], rects[b]))
		. override_failure_message("%s: door on %s does not face %s" % [label, a, b])
		. is_true()
	)
	(
		assert_bool(_faces(sides.get(b, ""), rects[b], rects[a]))
		. override_failure_message("%s: door on %s does not face %s" % [label, b, a])
		. is_true()
	)
