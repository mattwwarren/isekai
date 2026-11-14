extends GdUnitTestSuite

# #1038: the player clipped through the walls of short hallways. A corridor was
# only ever a painted fill; the one tile of wall a room stands around itself
# covers the first and last tile of a corridor's length and nothing between, so a
# body in the lane along a corridor's side walked straight out into the rock.
# Every drawn corridor, whatever its length, needs collision along both long
# sides, without ever standing in a path a body walks.
#
# Walkable truth here is the painted fills and the room rects; wall truth is the
# `StaticBody2D` shapes the builder made. Neither is the builder's own arithmetic.

## The shortest corridor the generator makes: `CORRIDOR_LENGTH_TILES` tiles, a tree
## edge that needed no push.
const SHORTEST_PX := FloorBuilder.CORRIDOR_LENGTH_TILES * Arena.TILE_PX
## The player's collision box, `player_actor.tscn`.
const BODY_PX := 24.0
## One pixel inside a corridor's edge: the centre of a `BODY_PX` body's lane.
const LANE_PX := FloorBuilder.CORRIDOR_TILES * Arena.TILE_PX * 0.5 - BODY_PX * 0.5 - 1.0
## How far past a long side a sealing probe stands.
const PROBE_PX := 1.0
const PROBE_STEP_PX := 4.0
const FOUR_LEAVES := [["room:1", 6, 6], ["room:2", 6, 6], ["room:3", 6, 6], ["room:4", 6, 6]]


func after_test() -> void:
	TestSupport.assert_input_flag_clear(self)


# --- a. a body walking the shortest corridor, in all four orientations ---------


func test_a_body_cannot_leave_the_side_of_the_shortest_corridor_in_any_orientation() -> void:
	var built := FloorFixtures.build_floor(self, FloorFixtures.make_hub_doc(FOUR_LEAVES))
	var root: Node2D = built["root"]
	add_child(root)
	await get_tree().physics_frame
	await get_tree().physics_frame
	var walkable := FloorFixtures.walkable_rects(built)
	var body := _make_body()
	var directions: Dictionary = {}
	var offenders: Array[String] = []
	var paths: Dictionary = built[FloorBuilder.PATHS_KEY]
	for group_name: String in paths:
		var path: PackedVector2Array = paths[group_name]
		var delta := path[path.size() - 1] - path[0]
		var horizontal := absf(delta.x) > absf(delta.y)
		directions[_direction_of(delta, horizontal)] = true
		var segment := _segment_of(root, group_name)
		var along := segment.size.x if horizontal else segment.size.y
		if not is_equal_approx(along, SHORTEST_PX):
			offenders.append("%s is %s px long, not the shortest corridor" % [group_name, along])
		for side: float in [-1.0, 1.0]:
			offenders.append_array(
				_walk_side(body, walkable, group_name, segment, horizontal, side)
			)
	(
		assert_dict(directions)
		. override_failure_message(
			"the hub did not give all four orientations: %s" % [directions.keys()]
		)
		. has_size(4)
	)
	assert_array(offenders).override_failure_message("\n".join(offenders)).is_empty()


## Walks a body along one side of `segment`, a pixel inside its edge, one pixel at a
## time, probing outward at each step: a push that is not stopped is a lane out,
## and a real `move_and_collide` nudge outward must leave the box on walkable floor.
func _walk_side(
	body: CharacterBody2D,
	walkable: Array[Rect2],
	group_name: String,
	segment: Rect2,
	horizontal: bool,
	side: float
) -> Array[String]:
	var offenders: Array[String] = []
	var center := segment.get_center()
	var start := (segment.position.x if horizontal else segment.position.y) + BODY_PX * 0.5
	var stop := (segment.end.x if horizontal else segment.end.y) - BODY_PX * 0.5
	var outward := Vector2(0.0, side) if horizontal else Vector2(side, 0.0)
	var t := start
	while t <= stop:
		var lane := (
			Vector2(t, center.y + side * LANE_PX)
			if horizontal
			else Vector2(center.x + side * LANE_PX, t)
		)
		body.global_position = lane
		var box := Rect2(lane - Vector2.ONE * BODY_PX * 0.5, Vector2.ONE * BODY_PX)
		if not FloorFixtures.box_in_area(box, walkable):
			offenders.append("%s: lane at %s is not walkable floor" % [group_name, lane])
		elif not body.test_move(body.global_transform, outward * 16.0):
			offenders.append("%s: open to the outside at %s, side %s" % [group_name, lane, side])
		else:
			body.move_and_collide(outward * 2.0)
			var pushed := Rect2(
				body.global_position - Vector2.ONE * BODY_PX * 0.5, Vector2.ONE * BODY_PX
			)
			if not FloorFixtures.box_in_area(pushed, walkable):
				offenders.append("%s: body left the floor at %s" % [group_name, lane])
		t += 1.0
	return offenders


# --- b. every drawn corridor is sealed, on every floor we build -----------------


func test_every_corridor_side_is_sealed_on_every_floor_the_sweep_builds() -> void:
	var offenders: Array[String] = []
	var census := {"corridors": 0, "shortest": 0, "layers": 0, "pieces": 0, "pockets": 0}
	var cases := FloorFixtures.walkable_cases()
	cases.append({"label": "hub of six", "doc": FloorFixtures.make_hub_doc()})
	cases.append({"label": "square of rooms", "doc": FloorFixtures.make_square_of_rooms_doc()})
	for entry: Dictionary in cases:
		var built := FloorBuilder.build(entry["doc"])
		var root: Node2D = built["root"]
		offenders.append_array(_seal_offenders(String(entry["label"]), built, census))
		root.free()
	(
		assert_int(census["shortest"])
		. override_failure_message(
			"no 3-tile tree corridor was swept, so the sweep proves nothing about the shortest"
		)
		. is_greater(0)
	)
	(
		assert_int(census["layers"])
		. override_failure_message("no floor drew a %s layer" % FloorBuilder.CORRIDOR_WALL_LAYER)
		. is_greater(0)
	)
	(
		assert_int(census["pieces"])
		. override_failure_message("no corridor flank piece was drawn")
		. is_greater(0)
	)
	(
		assert_int(census["pockets"])
		. override_failure_message("no elbow with a corner pocket was swept")
		. is_greater(0)
	)
	(
		assert_array(offenders)
		. override_failure_message(
			"%d unsealed probes:\n%s" % [offenders.size(), "\n".join(offenders.slice(0, 40))]
		)
		. is_empty()
	)


## Every offence on one built floor: an open corridor side or elbow pocket edge, or
## a flank standing in a path a body walks.
func _seal_offenders(label: String, built: Dictionary, census: Dictionary) -> Array[String]:
	var offenders: Array[String] = []
	var root: Node2D = built["root"]
	var walkable := FloorFixtures.walkable_rects(built)
	var solid := FloorFixtures.solid_rects(root)
	var corridors := root.get_node("Corridors")
	for group: Node in corridors.get_children():
		for segment_node: Node in group.get_children():
			var segment := _rect_of(group as Node2D, segment_node as Control)
			if segment.size.x <= 0.0 or segment.size.y <= 0.0:
				continue
			census["corridors"] += 1
			var along := maxf(segment.size.x, segment.size.y)
			if group.get_child_count() == 1 and is_equal_approx(along, SHORTEST_PX):
				census["shortest"] += 1
			offenders.append_array(_leaks(label, String(group.name), segment, walkable, solid))
	var pockets := FloorBuilder.corner_pockets(built[FloorBuilder.PATHS_KEY], built["room_rects"])
	census["pockets"] += pockets.size()
	for pocket: Rect2 in pockets:
		offenders.append_array(_leaks(label, "pocket", pocket, walkable, solid))
	var layer := root.get_node_or_null(FloorBuilder.CORRIDOR_WALL_LAYER)
	if layer != null:
		census["layers"] += 1
		census["pieces"] += FloorFixtures.solid_rects(root, FloorBuilder.CORRIDOR_WALL_LAYER).size()
	offenders.append_array(_flanks_in_paths(label, built))
	return offenders


## Probes a pixel outside each of `rect`'s four sides, every few pixels from one
## past each end. A probe in no solid rect, room, corridor or pocket is a way out.
func _leaks(
	label: String, what: String, rect: Rect2, walkable: Array[Rect2], solid: Array[Rect2]
) -> Array[String]:
	var near: Array[Rect2] = []
	for candidate: Rect2 in walkable:
		if candidate.intersects(rect.grow(PROBE_PX * 4.0)):
			near.append(candidate)
	for candidate: Rect2 in solid:
		if candidate.intersects(rect.grow(PROBE_PX * 4.0)):
			near.append(candidate)
	var offenders: Array[String] = []
	for horizontal: bool in [true, false]:
		var span_start := (rect.position.x if horizontal else rect.position.y) - PROBE_PX
		var span_end := (rect.end.x if horizontal else rect.end.y) + PROBE_PX
		for side: float in [-1.0, 1.0]:
			var fixed := _side_coordinate(rect, horizontal, side)
			var t := span_start
			while true:
				var probe := Vector2(t, fixed) if horizontal else Vector2(fixed, t)
				if not _covered(probe, near):
					offenders.append("%s %s %s: open at %s" % [label, what, rect, probe])
					break
				if t >= span_end:
					break
				t = minf(t + PROBE_STEP_PX, span_end)
	return offenders


static func _side_coordinate(rect: Rect2, horizontal: bool, side: float) -> float:
	if horizontal:
		return rect.position.y - PROBE_PX if side < 0.0 else rect.end.y + PROBE_PX
	return rect.position.x - PROBE_PX if side < 0.0 else rect.end.x + PROBE_PX


## A flank never stands in a path: each drawn path's swept body box clears every
## `CorridorWalls` piece. `FloorFixtures.path_wall_hits` reads only `Walls`, so it
## cannot see a flank and cannot stand in for this.
func _flanks_in_paths(label: String, built: Dictionary) -> Array[String]:
	var offenders: Array[String] = []
	var flanks := FloorFixtures.solid_rects(built["root"], FloorBuilder.CORRIDOR_WALL_LAYER)
	var paths: Dictionary = built[FloorBuilder.PATHS_KEY]
	for group_name: String in paths:
		var points: PackedVector2Array = paths[group_name]
		for index in points.size() - 1:
			var swept := FloorBuilder.swept_box(points[index], points[index + 1])
			for flank: Rect2 in flanks:
				if flank.intersects(swept):
					offenders.append(
						"%s %s: a flank %s stands in the path" % [label, group_name, flank]
					)
	return offenders


# --- d. the pure helpers ---------------------------------------------------------


func test_a_zero_length_segment_has_no_flank() -> void:
	for segment: Rect2 in [Rect2(100.0, 200.0, 0.0, 96.0), Rect2(100.0, 200.0, 96.0, 0.0)]:
		var pieces := FloorBuilder.corridor_flank_pieces(
			segment, [], [], FloorBuilder.CORRIDOR_WALL_THICKNESS_PX
		)
		assert_array(pieces).override_failure_message("a flank for %s" % segment).is_empty()


func test_a_bare_segment_is_ringed_on_all_four_sides_at_every_length() -> void:
	var thickness := FloorBuilder.CORRIDOR_WALL_THICKNESS_PX
	var lengths: Array[float] = [16.0]
	for tiles: int in [1, 2, 3, 4, 5, 12, 99]:
		lengths.append(tiles * Arena.TILE_PX)
	for length: float in lengths:
		for horizontal: bool in [true, false]:
			var width := FloorBuilder.CORRIDOR_TILES * Arena.TILE_PX
			var segment := (
				Rect2(100.0, 200.0, length, width)
				if horizontal
				else Rect2(100.0, 200.0, width, length)
			)
			var pieces := FloorBuilder.corridor_flank_pieces(segment, [], [], thickness)
			var label := "%s px, horizontal %s" % [length, horizontal]
			for piece: Rect2 in pieces:
				assert_bool(piece.size.x > 0.0 and piece.size.y > 0.0).is_true()
				(
					assert_bool(piece.intersects(segment))
					. override_failure_message("%s: %s stands on the segment" % [label, piece])
					. is_false()
				)
			var ring := segment.grow(thickness)
			(
				assert_float(_area_of(pieces))
				. override_failure_message(
					"%s: the pieces are not the ring's area, once each" % label
				)
				. is_equal_approx(ring.get_area() - segment.get_area(), 0.01)
			)
			for strip: Rect2 in _ring_strips(segment, thickness):
				(
					assert_bool(_strip_covered(strip, pieces))
					. override_failure_message("%s: %s is not covered" % [label, strip])
					. is_true()
				)


func test_a_room_over_the_end_of_a_segment_removes_only_the_overlap() -> void:
	var thickness := FloorBuilder.CORRIDOR_WALL_THICKNESS_PX
	var width := FloorBuilder.CORRIDOR_TILES * Arena.TILE_PX
	for tiles: int in [3, 4, 12]:
		var segment := Rect2(100.0, 200.0, tiles * Arena.TILE_PX, width)
		var room := Rect2(segment.position.x - 400.0, segment.position.y - 300.0, 400.0, 700.0)
		var rooms: Array[Rect2] = [room]
		var pieces := FloorBuilder.corridor_flank_pieces(segment, [], rooms, thickness)
		var ring_area := segment.grow(thickness).get_area() - segment.get_area()
		var cut := segment.grow(thickness).intersection(room).get_area()
		(
			assert_float(_area_of(pieces))
			. override_failure_message(
				"%d tiles: a room over one end removes only its overlap" % tiles
			)
			. is_equal_approx(ring_area - cut, 0.01)
		)
		for piece: Rect2 in pieces:
			assert_bool(piece.size.x > 0.0 and piece.size.y > 0.0).is_true()
			assert_bool(piece.intersects(room)).is_false()


func test_another_walkable_over_a_side_opens_it() -> void:
	var thickness := FloorBuilder.CORRIDOR_WALL_THICKNESS_PX
	var width := FloorBuilder.CORRIDOR_TILES * Arena.TILE_PX
	var segment := Rect2(100.0, 200.0, 8.0 * Arena.TILE_PX, width)
	var crossing := Rect2(200.0, 100.0, width, 400.0)
	var walkable: Array[Rect2] = [crossing]
	var pieces := FloorBuilder.corridor_flank_pieces(segment, walkable, [], thickness)
	for piece: Rect2 in pieces:
		assert_bool(piece.intersects(crossing)).is_false()
	var bare := FloorBuilder.corridor_flank_pieces(segment, [], [], thickness)
	assert_float(_area_of(pieces)).is_less(_area_of(bare))


func test_a_loop_elbow_leaves_a_corner_square_centred_on_its_corner() -> void:
	var rects := {
		"room:0": Rect2(-96.0, -96.0, 192.0, 192.0),
		"room:1": Rect2(204.0, 104.0, 192.0, 192.0),
	}
	var corner := Vector2(300.0, 0.0)
	var paths := {"g": PackedVector2Array([Vector2.ZERO, corner, Vector2(300.0, 200.0)])}
	var pockets := FloorBuilder.corner_pockets(paths, rects)
	var size := Vector2.ONE * FloorBuilder.CORRIDOR_TILES * Arena.TILE_PX
	assert_array(pockets).has_size(1)
	if pockets.size() == 1:
		assert_bool(pockets[0].is_equal_approx(Rect2(corner - size * 0.5, size))).is_true()


func test_an_elbow_with_no_corner_of_its_own_leaves_no_pocket() -> void:
	var rects := {"room:0": Rect2(-96.0, -96.0, 192.0, 192.0)}
	var on_end := {"g": PackedVector2Array([Vector2.ZERO, Vector2.ZERO, Vector2(300.0, 0.0)])}
	var on_other := {
		"g": PackedVector2Array([Vector2.ZERO, Vector2(300.0, 0.0), Vector2(300.0, 0.0)])
	}
	var in_room := {
		"g": PackedVector2Array([Vector2(-300.0, 0.0), Vector2(20.0, 0.0), Vector2(20.0, 300.0)])
	}
	var straight := {"g": PackedVector2Array([Vector2(300.0, 0.0), Vector2(600.0, 0.0)])}
	for paths: Dictionary in [on_end, on_other, in_room, straight]:
		assert_array(FloorBuilder.corner_pockets(paths, rects)).is_empty()


# --- helpers -----------------------------------------------------------------------


func _make_body() -> CharacterBody2D:
	var body := CharacterBody2D.new()
	var shape := CollisionShape2D.new()
	var box := RectangleShape2D.new()
	box.size = Vector2.ONE * BODY_PX
	shape.shape = box
	body.add_child(shape)
	body.collision_layer = PhysicsLayers.ACTOR
	body.collision_mask = PhysicsLayers.WALL
	auto_free(body)
	add_child(body)
	return body


static func _rect_of(group: Node2D, segment: Control) -> Rect2:
	return Rect2(group.position + segment.position, segment.size)


static func _segment_of(root: Node2D, group_name: String) -> Rect2:
	var group := root.get_node("Corridors/%s" % group_name) as Node2D
	return _rect_of(group, group.get_child(0) as Control)


static func _direction_of(delta: Vector2, horizontal: bool) -> String:
	if horizontal:
		return FloorBuilder.SIDE_RIGHT if delta.x > 0.0 else FloorBuilder.SIDE_LEFT
	return FloorBuilder.SIDE_DOWN if delta.y > 0.0 else FloorBuilder.SIDE_UP


static func _covered(point: Vector2, rects: Array[Rect2]) -> bool:
	for rect: Rect2 in rects:
		if (
			point.x >= rect.position.x
			and point.x <= rect.end.x
			and point.y >= rect.position.y
			and point.y <= rect.end.y
		):
			return true
	return false


static func _area_of(rects: Array[Rect2]) -> float:
	var total := 0.0
	for rect: Rect2 in rects:
		total += rect.get_area()
	return total


## The four strips of the ring around `segment`: both sides along its length, both
## end caps across its width. Corners are covered by the sides.
static func _ring_strips(segment: Rect2, thickness: float) -> Array[Rect2]:
	var wide := segment.grow(thickness)
	return [
		Rect2(wide.position.x, wide.position.y, wide.size.x, thickness),
		Rect2(wide.position.x, segment.end.y, wide.size.x, thickness),
		Rect2(wide.position.x, segment.position.y, thickness, segment.size.y),
		Rect2(segment.end.x, segment.position.y, thickness, segment.size.y),
	]


## Whether every probe on a four pixel grid over `strip`, ends included, lies in
## some piece.
static func _strip_covered(strip: Rect2, pieces: Array[Rect2]) -> bool:
	var columns := ceili(strip.size.x / PROBE_STEP_PX)
	var rows := ceili(strip.size.y / PROBE_STEP_PX)
	for column in columns + 1:
		for row in rows + 1:
			var point := (
				strip.position
				+ Vector2(
					strip.size.x * column / maxf(columns, 1), strip.size.y * row / maxf(rows, 1)
				)
			)
			if not _covered(point, pieces):
				return false
	return true
