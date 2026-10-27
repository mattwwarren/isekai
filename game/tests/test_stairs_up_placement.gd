extends GdUnitTestSuite

# The stairs up (D-ASCENT) fire on overlap, and they stand in the entry room that
# every door of the floor's spanning tree can open onto. A trigger on a door's
# axis is a trigger a player walking out of the room cannot avoid, and an
# accidental ascent sends them back to the floor they just fought through (#772).
# These cases build only the geometry, with no Arena, and measure the stair
# against every way the entry room's doors can fall.

const ENTRY_ID := "room:0"
## The door a neighbour opens: `_place_beside` tries right, down, left, up, so
## the Nth chamber the entry room is joined to lands on the Nth side.


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


func test_a_one_to_four_neighbour_entry_room_opens_exactly_that_many_doors() -> void:
	for count in range(1, 5):
		var built := FloorFixtures.build_floor(self, _entry_doc(count))
		var sides := _door_sides(built)
		sides.sort()
		var expected: Array[String] = []
		expected.assign(FloorBuilder.SIDE_ORDER.slice(0, count))
		expected.sort()
		(
			assert_array(sides)
			. override_failure_message("%d neighbours opened doors %s" % [count, sides])
			. is_equal(expected)
		)


func test_the_four_neighbour_entry_room_has_a_door_on_every_side() -> void:
	var sides := _door_sides(FloorFixtures.build_floor(self, _entry_doc(4)))
	for side in FloorBuilder.SIDE_ORDER:
		(
			assert_bool(side in sides)
			. override_failure_message("no door on the %s side: %s" % [side, sides])
			. is_true()
		)


func test_the_floor_two_shape_is_a_three_door_entry_room_with_a_west_door() -> void:
	var sides := _door_sides(FloorFixtures.build_floor(self, _floor_2_shape_doc()))
	(
		assert_int(sides.size())
		. override_failure_message("expected a three-door entry room, got %s" % [sides])
		. is_equal(3)
	)
	(
		assert_bool(FloorBuilder.SIDE_LEFT in sides)
		. override_failure_message("no west door: %s" % [sides])
		. is_true()
	)


func test_a_loop_edge_door_is_detected_like_a_tree_door() -> void:
	var sides := _door_sides(FloorFixtures.build_floor(self, _loop_edge_doc()))
	sides.sort()
	assert_array(sides).is_equal([FloorBuilder.SIDE_DOWN, FloorBuilder.SIDE_RIGHT])


func test_the_stairs_up_trigger_blocks_no_door_path_in_any_entry_room_shape() -> void:
	for shape in _shapes():
		var built := FloorFixtures.build_floor(self, shape["doc"])
		var entry_rect: Rect2 = (built["room_rects"] as Dictionary)[ENTRY_ID]
		var trigger := _trigger_rect(FloorTransitions.stairs_up_position(entry_rect.get_center()))
		for side in _door_sides(built):
			var path := _path_rect(entry_rect, side)
			(
				assert_bool(trigger.intersects(path))
				. override_failure_message(
					(
						"%s: the stairs up %s sit on the %s door path %s"
						% [shape["name"], trigger, side, path]
					)
				)
				. is_false()
			)


func test_the_stairs_up_trigger_blocks_no_door_even_when_all_four_are_open() -> void:
	var built := FloorFixtures.build_floor(self, _entry_doc(4))
	var entry_rect: Rect2 = (built["room_rects"] as Dictionary)[ENTRY_ID]
	var trigger := _trigger_rect(FloorTransitions.stairs_up_position(entry_rect.get_center()))
	for side in FloorBuilder.SIDE_ORDER:
		(
			assert_bool(trigger.intersects(_path_rect(entry_rect, side)))
			. override_failure_message("the stairs up sit on the %s door path" % side)
			. is_false()
		)


func test_the_stairs_up_trigger_stays_inside_the_entry_room() -> void:
	for shape in _shapes():
		var built := FloorFixtures.build_floor(self, shape["doc"])
		var entry_rect: Rect2 = (built["room_rects"] as Dictionary)[ENTRY_ID]
		var trigger := _trigger_rect(FloorTransitions.stairs_up_position(entry_rect.get_center()))
		(
			assert_bool(entry_rect.encloses(trigger))
			. override_failure_message(
				(
					"%s: the stairs up %s leave the entry room %s"
					% [shape["name"], trigger, entry_rect]
				)
			)
			. is_true()
		)


func test_every_arrival_slot_is_clear_of_the_stairs_up() -> void:
	var stair_at := FloorTransitions.stairs_up_position(Vector2.ZERO)
	assert_int(FloorState.ENTRY_PLAYER_OFFSETS.size()).is_equal(8)
	for offset: Vector2 in FloorState.ENTRY_PLAYER_OFFSETS:
		(
			assert_float(offset.distance_to(stair_at))
			. override_failure_message(
				"arrival slot %s lands on the stairs up at %s" % [offset, stair_at]
			)
			. is_greater(Arena.TILE_PX)
		)


func test_the_stairs_up_take_over_a_corner_not_an_axis() -> void:
	var stair_at := FloorTransitions.stairs_up_position(Vector2(100.0, 50.0)) - Vector2(100.0, 50.0)
	assert_float(absf(stair_at.x)).is_greater(0.0)
	assert_float(absf(stair_at.y)).is_greater(0.0)


func test_the_ascent_target_is_the_floor_above() -> void:
	assert_int(FloorTransitions.ascent_target(2)).is_equal(1)
	assert_int(FloorTransitions.ascent_target(1)).is_equal(0)


func test_the_ascent_log_line_names_the_stage_the_floors_and_the_body() -> void:
	(
		assert_str(
			FloorTransitions.ascent_log_line(
				FloorTransitions.ASCENT_STAGE_TOUCH, 2, 1, "player:ada"
			)
		)
		. is_equal(
			(
				"floors: ascent stage=%s floor_index=2 target_floor=1 body=player:ada"
				% FloorTransitions.ASCENT_STAGE_TOUCH
			)
		)
	)
	(
		assert_str(
			FloorTransitions.ascent_log_line(
				FloorTransitions.ASCENT_STAGE_REFUSED, 0, -1, "player:ada"
			)
		)
		. is_equal(
			(
				"floors: ascent stage=%s floor_index=0 target_floor=-1 body=player:ada"
				% FloorTransitions.ASCENT_STAGE_REFUSED
			)
		)
	)


## Shapes the entry room's doors can take: one to four tree neighbours, the
## floor-2 playtest topology, and a loop edge.
func _shapes() -> Array[Dictionary]:
	var shapes: Array[Dictionary] = []
	for count in range(1, 5):
		shapes.append({"name": "%d neighbours" % count, "doc": _entry_doc(count)})
	shapes.append({"name": "floor-2 shape", "doc": _floor_2_shape_doc()})
	shapes.append({"name": "loop edge", "doc": _loop_edge_doc()})
	return shapes


## An entry room (6x6, as the oracle fixes it) joined to `neighbour_count` 6x6
## chambers. The ordered walk puts the first on the right, then down, left, up.
func _entry_doc(neighbour_count: int) -> Dictionary:
	var rooms: Array = [_room(ENTRY_ID, 6)]
	var edges: Array = []
	for index in range(1, neighbour_count + 1):
		rooms.append(_room("room:%d" % index, 6))
		edges.append([ENTRY_ID, "room:%d" % index])
	return {"rooms": rooms, "edges": edges}


## The topology of the playtested floor 2 (#772): the entry room joined to
## room:1, room:2 and room:4 — right, down, left — with the rest of the tree
## hung off them. Tree edges only, so the entry room has exactly three doors.
func _floor_2_shape_doc() -> Dictionary:
	var rooms: Array = [_room(ENTRY_ID, 6)]
	for index in range(1, 10):
		rooms.append(_room("room:%d" % index, 6))
	return {
		"rooms": rooms,
		"edges":
		[
			[ENTRY_ID, "room:1"],
			[ENTRY_ID, "room:2"],
			[ENTRY_ID, "room:4"],
			["room:4", "room:5"],
			["room:1", "room:6"],
			["room:6", "room:9"],
			["room:2", "room:3"],
			["room:5", "room:7"],
			["room:9", "room:8"],
		],
	}


## Two tree neighbours (right, down) and a loop edge from the entry room to a
## room already placed on the right, so a door is cut by `_route_loop_edges`.
func _loop_edge_doc() -> Dictionary:
	var rooms: Array = [_room(ENTRY_ID, 6)]
	for index in range(1, 4):
		rooms.append(_room("room:%d" % index, 6))
	return {
		"rooms": rooms,
		"edges":
		[
			[ENTRY_ID, "room:1"],
			[ENTRY_ID, "room:2"],
			["room:1", "room:3"],
			[ENTRY_ID, "room:3"],
		],
	}


func _room(id: String, size: int) -> Dictionary:
	return {"id": id, "kind": "entry" if id == ENTRY_ID else "chamber", "w": size, "h": size}


## The entry room's walled sides that carry a door. A door leaves two wall
## pieces and a plain wall one, which is how a suite tells them apart without
## re-deriving the geometry. Matched by `contains` / `ends_with` rather than an
## exact name, so how the engine spells `:` in a node name does not matter.
func _door_sides(built: Dictionary) -> Array[String]:
	var sides: Array[String] = []
	var walls: Node = (built["root"] as Node2D).get_node("Walls")
	var entry_tag := ENTRY_ID.replace(":", "-")
	for group in walls.get_children():
		var group_name := String(group.name)
		if not group_name.contains(entry_tag):
			continue
		for side in FloorBuilder.SIDE_ORDER:
			if group_name.ends_with(side) and group.get_child_count() == 2:
				sides.append(side)
	return sides


## The strip a player walks to leave through `side`: from the room centre to the
## wall's inner face, a door wide.
func _path_rect(entry_rect: Rect2, side: String) -> Rect2:
	var width := FloorBuilder.CORRIDOR_TILES * Arena.TILE_PX
	var half := width * 0.5
	var center := entry_rect.get_center()
	match side:
		FloorBuilder.SIDE_RIGHT:
			return Rect2(center.x, center.y - half, entry_rect.size.x * 0.5, width)
		FloorBuilder.SIDE_LEFT:
			return Rect2(entry_rect.position.x, center.y - half, entry_rect.size.x * 0.5, width)
		FloorBuilder.SIDE_DOWN:
			return Rect2(center.x - half, center.y, width, entry_rect.size.y * 0.5)
		_:
			return Rect2(center.x - half, entry_rect.position.y, width, entry_rect.size.y * 0.5)


## The stairs up's collision box at `position`, read off a real instance so a
## change to the trigger's size flows through to this suite.
func _trigger_rect(position: Vector2) -> Rect2:
	var stairs: StairsUp = auto_free(StairsUp.new())
	add_child(stairs)
	var size := Vector2.ZERO
	for child in stairs.get_children():
		if child is CollisionShape2D:
			size = ((child as CollisionShape2D).shape as RectangleShape2D).size
	assert_float(size.x).override_failure_message("the stairs up have no collision box").is_greater(
		0.0
	)
	return Rect2(position - size * 0.5, size)
