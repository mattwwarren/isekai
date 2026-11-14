class_name FloorBuilder
extends RefCounted

## Turns a floor document's room *graph* into a room *layout*. The graph is the
## oracle's — seeded, BFS-depth, loop edges and all (D-FLOOR) — and this file
## never second-guesses it: no RNG, no seed parameter, no derived room size.
## Every room's `w`/`h` is read straight from the document, so the embedding is
## a pure function of `rooms`/`edges`/`w`/`h` and two peers of one listen server
## walk the same floor without exchanging a byte of geometry.

## Corridors and the door gaps they cut are the same width, so a corridor never
## arrives at a wall the player cannot walk through.
const CORRIDOR_TILES := 3
## Clear tiles between two rooms joined by a tree edge — the corridor's length.
const CORRIDOR_LENGTH_TILES := 3
## Breathing room enforced between any two rooms, so a "free side" is genuinely
## free rather than flush against a neighbour.
const ROOM_PADDING_TILES := 1
## How far a room may be pushed out along a side when every side is blocked at
## the nominal corridor length. Bounded because a document that cannot be
## embedded at all should fail loudly rather than loop. A room is only accepted
## when its run is walkable (#459), which turns more candidates down than room
## clearance alone did, so the bound is wide enough that a 1000-floor sweep of
## the largest floors reaches the stacking fallback at most once; at 24 it
## reached it on 191 of them.
const MAX_PUSH_STEPS := 96

const SIDE_RIGHT := "right"
const SIDE_DOWN := "down"
const SIDE_LEFT := "left"
const SIDE_UP := "up"
const DOOR_SIDES_KEY := "door_sides"
## `build`'s `{corridor group name: PackedVector2Array}`: the centre line a body
## walks along each corridor the builder drew, room centre to room centre.
const PATHS_KEY := "corridor_paths"
## A body's box as a corridor walk is measured (#459): the width every walk check
## sweeps, here and in the suites that audit the builder.
const WALK_BOX_PX := 24.0
## The order a tree edge tries: the first side whose padded bounds are clear
## wins. Fixed rather than searched, because "deterministic" is the whole
## contract this file owes its two callers.
const SIDE_ORDER: Array[String] = [SIDE_RIGHT, SIDE_DOWN, SIDE_LEFT, SIDE_UP]

const ROOM_FILL_COLOR := Color(0.19, 0.2, 0.23, 1)
const CORRIDOR_FILL_COLOR := Color(0.16, 0.17, 0.2, 1)
const WALL_COLOR := Color(0.11, 0.11, 0.13, 1)

## The layer node `build` adds under the floor root for the collision along the
## sides of every corridor, a sibling of `Walls` so the room walls and the suites
## that read them by name are untouched (#1038).
const CORRIDOR_WALL_LAYER := "CorridorWalls"
## How thick the flank beside a corridor is: one tile, as a room's wall is.
const CORRIDOR_WALL_THICKNESS_PX := Arena.TILE_PX
## A flank piece thinner than this on either side is a rounding sliver, dropped.
const MIN_FLANK_PIECE_PX := 0.01


## `{"root": Node2D, "room_centers": {id: Vector2}, "room_rects": {id: Rect2},
## "door_gaps": {corridor group name: [room id]},
## "door_sides": {corridor group name: {room id: side}},
## "corridor_paths": {corridor group name: PackedVector2Array}}`.
##
## `room_centers` is returned rather than re-derived by the caller because
## `Arena` needs a room id -> world position lookup to place spawns, and this
## pass is the one place that position is known — a second embedding in
## `arena.gd` would be a second source of truth for the same geometry.
## `room_rects` and `door_gaps` fall out of the same pass and are what the
## layout suite asserts on, for the same reason. `door_sides` exists because
## `door_gaps` names the rooms a corridor opened a door on but not which wall.
## `corridor_paths` is the walk each drawn corridor stands for: a tree edge's
## `[centre_a, centre_b]` and a loop edge's `[centre_a, corner, centre_b]`, in
## the edge's own order, keyed by the group's final node name like `door_sides`.
## An edge has an entry exactly when its corridor group was drawn.
##
## `root` carries four layers under it: `Corridors` (fills only, no
## collision), `Rooms`, `Walls` (one tile of body around each room), and
## `CorridorWalls` (one tile of body along the sides of every corridor and
## elbow corner square, #1038). Together they bound every walkable rect.
static func build(floor_doc: Dictionary) -> Dictionary:
	var rooms: Array = floor_doc.get("rooms", [])
	var edges: Array = floor_doc.get("edges", [])
	var sizes := _room_sizes(rooms)

	var root := Node2D.new()
	root.name = "Floor"
	var corridors := Node2D.new()
	corridors.name = "Corridors"
	var room_layer := Node2D.new()
	room_layer.name = "Rooms"
	var wall_layer := Node2D.new()
	wall_layer.name = "Walls"
	var corridor_wall_layer := Node2D.new()
	corridor_wall_layer.name = CORRIDOR_WALL_LAYER
	# Corridors first so the room fills draw over them: where a corridor runs
	# through a third room it has no business in, the room wins.
	root.add_child(corridors)
	root.add_child(room_layer)
	root.add_child(wall_layer)
	root.add_child(corridor_wall_layer)

	var rects: Dictionary = {}
	var wall_openings: Dictionary = {}
	var door_gaps: Dictionary = {}
	var door_sides: Dictionary = {}
	var paths: Dictionary = {}
	if not rooms.is_empty():
		rects[rooms[0]["id"]] = _rect_at(Vector2.ZERO, sizes[rooms[0]["id"]])

	var loop_edges := _place_tree_edges(
		edges, sizes, rects, corridors, wall_openings, door_gaps, door_sides, paths
	)
	_route_loop_edges(loop_edges, rects, corridors, wall_openings, door_gaps, door_sides, paths)
	_draw_rooms(rooms, rects, room_layer)
	_draw_walls(rooms, rects, wall_openings, wall_layer)
	_draw_corridor_walls(corridors, rects, paths, corridor_wall_layer)

	var centers: Dictionary = {}
	for room_id: String in rects:
		centers[room_id] = (rects[room_id] as Rect2).get_center()
	return {
		"root": root,
		"room_centers": centers,
		"room_rects": rects,
		"floor_rect": _floor_rect(rects, corridors),
		"door_gaps": door_gaps,
		DOOR_SIDES_KEY: door_sides,
		PATHS_KEY: paths,
	}


## The collision along the sides of a corridor `segment`, as world rects: the one
## tile ring around it, minus the `segment` itself, minus every other `walkable`
## rect (another corridor or an elbow's corner square, which stay open) and every
## room rect (rooms win, as in `_trim`; a room's own wall ring stands there). The
## ring includes the two end caps. Where a cap meets a room's wall it overlaps it,
## which is harmless, and it is what seals the corridor's mouth against the door
## jamb. A segment with no length on either axis has no sides, so no flank. Pure
## geometry over its arguments (D-AUTH): host and client build the same pieces.
static func corridor_flank_pieces(
	segment: Rect2, walkable: Array[Rect2], rooms: Array[Rect2], thickness: float
) -> Array[Rect2]:
	var pieces: Array[Rect2] = []
	if segment.size.x <= 0.0 or segment.size.y <= 0.0:
		return pieces
	var wide := segment.grow(thickness)
	pieces.append(Rect2(wide.position.x, wide.position.y, wide.size.x, thickness))
	pieces.append(Rect2(wide.position.x, segment.end.y, wide.size.x, thickness))
	pieces.append(Rect2(wide.position.x, segment.position.y, thickness, segment.size.y))
	pieces.append(Rect2(segment.end.x, segment.position.y, thickness, segment.size.y))
	pieces = _cut_away(pieces, walkable)
	return _cut_away(pieces, rooms)


## The square a loop edge's elbow turns in, one per elbow in `paths` that has one.
## The two legs of an elbow stop at the corner's centre line, so the far quadrant
## of the corner square is covered by neither painted fill, yet it is where a body
## walking `[a, corner, b]` turns. It is not painted (a third segment node would
## change the per-group segment counts); it is walkable all the same, and its own
## sides need a flank. An aligned elbow has its corner on an end, a corner inside
## a room is the room's, and a two-point tree path has no corner: none of them
## have a pocket.
static func corner_pockets(paths: Dictionary, rects: Dictionary) -> Array[Rect2]:
	var pockets: Array[Rect2] = []
	var size := Vector2.ONE * CORRIDOR_TILES * Arena.TILE_PX
	for group_name: String in paths:
		var path: PackedVector2Array = paths[group_name]
		if path.size() != 3:
			continue
		var corner := path[1]
		if corner.is_equal_approx(path[0]) or corner.is_equal_approx(path[2]):
			continue
		var inside_room := false
		for room_id: String in rects:
			if (rects[room_id] as Rect2).has_point(corner):
				inside_room = true
				break
		if not inside_room:
			pockets.append(Rect2(corner - size * 0.5, size))
	return pockets


## Node names cannot carry `:`, and every room id does. The plan's
## `"Corridor:%s:%s"` shape survives with `-` in place of the separator, and
## both the builder and the suite that asserts on it spell it through here so
## the two cannot drift.
static func corridor_group_name(a_id: String, b_id: String) -> String:
	return ("Corridor:%s:%s" % [a_id, b_id]).replace(":", "-")


## The node name for `room_id`'s `side` wall; `:` is not legal in a node name.
static func wall_group_name(room_id: String, side: String) -> String:
	return ("Wall:%s:%s" % [room_id.replace(":", "-"), side]).validate_node_name()


## The box a `body_px` body sweeps walking straight from `from` to `to`: the
## one formula the builder's walk check and the suites that audit it share, so
## the two cannot disagree on what a walk touches. Callers test it with
## `Rect2.intersects`, which does not count a shared border.
static func swept_box(from: Vector2, to: Vector2, body_px: float = WALK_BOX_PX) -> Rect2:
	return Rect2(from, Vector2.ZERO).expand(to).grow(body_px * 0.5)


## Walks `edges` in array order, index 0 upward, exactly once — no queue, no
## adjacency list. The oracle builds `edges` as `tree_edges + loop_edges`, and
## each tree edge as `(already_placed_room, newly_introduced_room)`, so this
## single pass reproduces its spanning tree exactly: an edge with one placed
## endpoint introduces the other, and an edge with two placed endpoints can only
## be a loop edge. Returns the loop edges for the second pass.
static func _place_tree_edges(
	edges: Array,
	sizes: Dictionary,
	rects: Dictionary,
	corridors: Node2D,
	wall_openings: Dictionary,
	door_gaps: Dictionary,
	door_sides: Dictionary,
	paths: Dictionary
) -> Array:
	var loop_edges: Array = []
	var runs: Array[Rect2] = []
	for edge: Array in edges:
		var a := String(edge[0])
		var b := String(edge[1])
		if rects.has(a) and rects.has(b):
			loop_edges.append(edge)
			continue
		var anchor := a if rects.has(a) else b
		var fresh := b if rects.has(a) else a
		if not rects.has(anchor) or not sizes.has(fresh):
			continue
		var placement := _place_beside(anchor, rects[anchor], sizes[fresh], rects, runs)
		rects[fresh] = placement["rect"]
		runs.append(placement["corridor"])
		var side: String = placement["anchor_side"]
		var group := _new_group(corridors, corridor_group_name(a, b))
		_add_segment(group, placement["corridor"])
		paths[String(group.name)] = PackedVector2Array(
			[(rects[a] as Rect2).get_center(), (rects[b] as Rect2).get_center()]
		)
		_open_door(wall_openings, door_gaps, door_sides, group.name, anchor, side)
		_open_door(wall_openings, door_gaps, door_sides, group.name, fresh, _opposite(side))
		# A room the run goes through is walked in one wall and out the other.
		# `door_sides` keeps one wall per room and group, so a through room records
		# the far one; it is not an endpoint of this edge, and the endpoints' walls
		# are what `door_sides` answers for.
		for through: String in placement["through"]:
			_open_door(wall_openings, door_gaps, door_sides, group.name, through, _opposite(side))
			_open_door(wall_openings, door_gaps, door_sides, group.name, through, side)
	return loop_edges


## The first side of right/down/left/up whose padded bounds clear every placed
## room and every earlier run, and whose own run is walkable. When no side is
## free at the nominal corridor length the room is pushed one tile further out
## and the four sides are tried again, so a dense graph still embeds instead of
## stacking rooms on top of each other.
##
## A pushed room's run can reach past a room placed before it (a hub with more
## tree children than sides, #459). It may cross that third room only straight
## through it, on the room's own centre line, where `_place_tree_edges` cuts a
## door in both walls it faces; a run that would cross off-centre, or graze a
## wall, is rejected and the push goes on. `"through"` lists the rooms crossed.
static func _place_beside(
	anchor_id: String, anchor: Rect2, size: Vector2, rects: Dictionary, runs: Array[Rect2]
) -> Dictionary:
	var pad := ROOM_PADDING_TILES * Arena.TILE_PX
	for step in MAX_PUSH_STEPS:
		var gap_px := (CORRIDOR_LENGTH_TILES + step) * Arena.TILE_PX
		for side: String in SIDE_ORDER:
			var center := _center_beside(anchor, size, side, gap_px)
			var candidate := _rect_at(center, size)
			var padded := candidate.grow(pad)
			if not _is_clear(padded, rects) or _hits_any(padded, runs):
				continue
			var corridor := _straight_corridor(anchor, candidate, side)
			var crossing := _rooms_run_passes_through(corridor, side, anchor_id, rects, pad)
			if not crossing["ok"]:
				continue
			return {
				"rect": candidate,
				"anchor_side": side,
				"corridor": corridor,
				"through": crossing["through"],
			}
	# Every side blocked at every distance is a document no embedding satisfies;
	# stacking it far out beats dropping the room and silently losing its spawns.
	var fallback_center := _center_beside(
		anchor, size, SIDE_RIGHT, (CORRIDOR_LENGTH_TILES + MAX_PUSH_STEPS) * Arena.TILE_PX
	)
	var fallback := _rect_at(fallback_center, size)
	var through: Array[String] = []
	return {
		"rect": fallback,
		"anchor_side": SIDE_RIGHT,
		"corridor": _straight_corridor(anchor, fallback, SIDE_RIGHT),
		"through": through,
	}


## Which placed rooms `corridor`, a straight run leaving `anchor_id` on `side`,
## goes through, and whether every one of them can take it. A room counts once
## its wall ring (its rect grown by `pad`) touches the run. It can take the run
## only when its centre is on the run's centre line, which is the anchor's, so
## its centred doors line up with the corridor, and the run spans it wall to
## wall. Anything else, a graze or an off-centre crossing, is `"ok": false`.
static func _rooms_run_passes_through(
	corridor: Rect2, side: String, anchor_id: String, rects: Dictionary, pad: float
) -> Dictionary:
	var horizontal := side == SIDE_RIGHT or side == SIDE_LEFT
	var line := corridor.get_center()
	var through: Array[String] = []
	for room_id: String in rects:
		if room_id == anchor_id:
			continue
		var room: Rect2 = rects[room_id]
		if not room.grow(pad).intersects(corridor):
			continue
		var center := room.get_center()
		var on_line := (
			is_equal_approx(center.y, line.y) if horizontal else is_equal_approx(center.x, line.x)
		)
		var spans := (
			corridor.position.x <= room.position.x and room.end.x <= corridor.end.x
			if horizontal
			else corridor.position.y <= room.position.y and room.end.y <= corridor.end.y
		)
		if not on_line or not spans:
			through.clear()
			return {"ok": false, "through": through}
		through.append(room_id)
	return {"ok": true, "through": through}


## An edge whose endpoints are both already placed cannot be a straight run, so
## it routes as an L: one horizontal segment and one vertical. Both elbow orders
## are built and the one crossing fewer third-party rooms wins; a tie goes
## horizontal-first, so the choice is a function of the graph alone.
##
## That one elbow is the only candidate. When a body could not walk it, with its
## two doors cut and every door already cut, the corridor is skipped (#864): no
## group, no door, no path, and the edge stays in the document unrouted. The other
## elbow is never tried, even where it would walk, so no door lands where a stored
## floor never had one. A loop edge is an extra connection beyond the tree, so a
## skip strands nobody. Doors only ever open, so a corridor drawn here stays
## walkable as later edges are processed; a skipped one withholds its doors from
## them, in array order, still a function of the graph alone.
static func _route_loop_edges(
	loop_edges: Array,
	rects: Dictionary,
	corridors: Node2D,
	wall_openings: Dictionary,
	door_gaps: Dictionary,
	door_sides: Dictionary,
	paths: Dictionary
) -> void:
	for edge: Array in loop_edges:
		var a := String(edge[0])
		var b := String(edge[1])
		var a_rect: Rect2 = rects[a]
		var b_rect: Rect2 = rects[b]
		var horizontal_first := _elbow(a_rect.get_center(), b_rect.get_center(), true)
		var vertical_first := _elbow(a_rect.get_center(), b_rect.get_center(), false)
		var chosen := horizontal_first
		var first_is_horizontal := true
		if _crossings(vertical_first, rects, a, b) < _crossings(horizontal_first, rects, a, b):
			chosen = vertical_first
			first_is_horizontal = false

		# Rooms whose centres share an axis leave one leg of the elbow with no run:
		# it sits on a room's centre, so `_side_facing` has no direction to read off
		# it and answers right. That room names its wall from the long leg instead,
		# which spans the whole way to the other room. Both legs have a run when the
		# centres differ on both axes, so those edges are unchanged.
		var a_leg: Rect2 = (
			chosen[0] if _run_length(chosen[0], first_is_horizontal) > 0.0 else chosen[1]
		)
		var b_leg: Rect2 = (
			chosen[1] if _run_length(chosen[1], not first_is_horizontal) > 0.0 else chosen[0]
		)
		var a_side := _side_facing(a_rect, a_leg)
		var b_side := _side_facing(b_rect, b_leg)
		var path := _elbow_path(a_rect.get_center(), b_rect.get_center(), first_is_horizontal)
		var tentative := wall_openings.duplicate()
		tentative[_wall_opening_key(a, a_side)] = true
		tentative[_wall_opening_key(b, b_side)] = true
		if not _walk_clear(path, rects, tentative):
			continue

		# Every placed room, not just this edge's own two: the elbow that crosses
		# fewest third-party rooms can still arrive inside one — its corner sits at
		# a room centre whenever the graph is dense enough — and rooms win there
		# for exactly the reason they win at the endpoints.
		var blockers := _placed_rects(rects)
		var group := _new_group(corridors, corridor_group_name(a, b))
		_add_segment(group, _trim(chosen[0], blockers, first_is_horizontal))
		_add_segment(group, _trim(chosen[1], blockers, not first_is_horizontal))
		paths[String(group.name)] = path
		_open_door(wall_openings, door_gaps, door_sides, group.name, a, a_side)
		_open_door(wall_openings, door_gaps, door_sides, group.name, b, b_side)


## Whether a `WALK_BOX_PX` box walking `points` leg by leg meets no wall, the
## walls being every placed room's as `_draw_walls` would cut them from
## `wall_openings`: the same pieces, the same `swept_box`, and `Rect2.intersects`
## (a shared border does not count), so the builder and the suites that audit it
## agree on what a body can walk.
static func _walk_clear(
	points: PackedVector2Array, rects: Dictionary, wall_openings: Dictionary
) -> bool:
	var thickness := Arena.TILE_PX
	var door := CORRIDOR_TILES * Arena.TILE_PX
	var pieces: Array[Rect2] = []
	for room_id: String in rects:
		for side: String in SIDE_ORDER:
			var has_door: bool = wall_openings.has(_wall_opening_key(room_id, side))
			pieces.append_array(
				_wall_pieces(rects[room_id], side, thickness, door if has_door else 0.0)
			)
	for index in points.size() - 1:
		var swept := swept_box(points[index], points[index + 1])
		for piece: Rect2 in pieces:
			if piece.intersects(swept):
				return false
	return true


## How far `segment` runs along its own axis: the width for a horizontal leg, the
## height for a vertical one. Zero for the leg an aligned elbow does not need.
static func _run_length(segment: Rect2, horizontal: bool) -> float:
	return segment.size.x if horizontal else segment.size.y


## Two axis-aligned runs meeting at a corner. Horizontal-first turns at
## `(b.x, a.y)`; vertical-first turns at `(a.x, b.y)`.
static func _elbow(a: Vector2, b: Vector2, horizontal_first: bool) -> Array[Rect2]:
	var width := CORRIDOR_TILES * Arena.TILE_PX
	var half := width * 0.5
	if horizontal_first:
		return [
			Rect2(minf(a.x, b.x), a.y - half, absf(b.x - a.x), width),
			Rect2(b.x - half, minf(a.y, b.y), width, absf(b.y - a.y)),
		]
	return [
		Rect2(a.x - half, minf(a.y, b.y), width, absf(b.y - a.y)),
		Rect2(minf(a.x, b.x), b.y - half, absf(b.x - a.x), width),
	]


## The centre line `_elbow` draws around, as a walk: `a`, the corner, `b`. The
## corner is `(b.x, a.y)` horizontal-first and `(a.x, b.y)` vertical-first; an
## aligned edge's corner sits on one of its ends, so its second leg is empty.
static func _elbow_path(a: Vector2, b: Vector2, horizontal_first: bool) -> PackedVector2Array:
	var corner := Vector2(b.x, a.y) if horizontal_first else Vector2(a.x, b.y)
	return PackedVector2Array([a, corner, b])


static func _crossings(segments: Array[Rect2], rects: Dictionary, a: String, b: String) -> int:
	var count := 0
	for room_id: String in rects:
		if room_id == a or room_id == b:
			continue
		for segment: Rect2 in segments:
			if (rects[room_id] as Rect2).intersects(segment):
				count += 1
				break
	return count


## Shortens a run at whichever end sits inside a room — rooms win, and a corridor
## drawn under a room fill it never leaves is just a smear. Never splits a run in
## two: an L is two segments by construction, and a suite counting them is
## counting edges, not obstacles.
static func _trim(segment: Rect2, rooms: Array[Rect2], horizontal: bool) -> Rect2:
	var trimmed := segment
	for room: Rect2 in rooms:
		if not room.intersects(trimmed):
			continue
		trimmed = _trim_axis(trimmed, room.intersection(trimmed), horizontal)
	return trimmed


static func _trim_axis(segment: Rect2, overlap: Rect2, horizontal: bool) -> Rect2:
	var start := segment.position.x if horizontal else segment.position.y
	var end := segment.end.x if horizontal else segment.end.y
	var cut_start := overlap.position.x if horizontal else overlap.position.y
	var cut_end := overlap.end.x if horizontal else overlap.end.y
	# Only the ends are trimmed; an overlap strictly inside the run is left
	# alone, since removing it would split one segment into two.
	if cut_start <= start and cut_end < end:
		start = cut_end
	elif cut_end >= end and cut_start > start:
		end = cut_start
	elif cut_start <= start and cut_end >= end:
		return Rect2(segment.position, Vector2.ZERO)
	if horizontal:
		return Rect2(start, segment.position.y, maxf(0.0, end - start), segment.size.y)
	return Rect2(segment.position.x, start, segment.size.x, maxf(0.0, end - start))


## Which of a room's four walls a run arrives at. Read off the run's own
## midpoint against the room's centre, so a segment that starts inside the room
## and one that stops short of it name the same wall.
static func _side_facing(room: Rect2, segment: Rect2) -> String:
	var offset := segment.get_center() - room.get_center()
	if absf(offset.x) >= absf(offset.y):
		return SIDE_RIGHT if offset.x >= 0.0 else SIDE_LEFT
	return SIDE_DOWN if offset.y >= 0.0 else SIDE_UP


static func _center_beside(anchor: Rect2, size: Vector2, side: String, gap_px: float) -> Vector2:
	var center := anchor.get_center()
	match side:
		SIDE_RIGHT:
			return Vector2(anchor.end.x + gap_px + size.x * 0.5, center.y)
		SIDE_LEFT:
			return Vector2(anchor.position.x - gap_px - size.x * 0.5, center.y)
		SIDE_DOWN:
			return Vector2(center.x, anchor.end.y + gap_px + size.y * 0.5)
		_:
			return Vector2(center.x, anchor.position.y - gap_px - size.y * 0.5)


static func _straight_corridor(anchor: Rect2, fresh: Rect2, side: String) -> Rect2:
	var width := CORRIDOR_TILES * Arena.TILE_PX
	var half := width * 0.5
	var center := anchor.get_center()
	match side:
		SIDE_RIGHT:
			return Rect2(anchor.end.x, center.y - half, fresh.position.x - anchor.end.x, width)
		SIDE_LEFT:
			return Rect2(fresh.end.x, center.y - half, anchor.position.x - fresh.end.x, width)
		SIDE_DOWN:
			return Rect2(center.x - half, anchor.end.y, width, fresh.position.y - anchor.end.y)
		_:
			return Rect2(center.x - half, fresh.end.y, width, anchor.position.y - fresh.end.y)


static func _opposite(side: String) -> String:
	match side:
		SIDE_RIGHT:
			return SIDE_LEFT
		SIDE_LEFT:
			return SIDE_RIGHT
		SIDE_DOWN:
			return SIDE_UP
		_:
			return SIDE_DOWN


## Insertion order, which is the ordered edge walk's own order — so what a run
## gets trimmed against is a function of the graph, like everything else here.
static func _placed_rects(rects: Dictionary) -> Array[Rect2]:
	var placed: Array[Rect2] = []
	for room_id: String in rects:
		placed.append(rects[room_id])
	return placed


static func _is_clear(candidate: Rect2, rects: Dictionary) -> bool:
	for room_id: String in rects:
		if (rects[room_id] as Rect2).intersects(candidate):
			return false
	return true


## Whether `candidate` overlaps any earlier tree run: a room placed across one
## would stand a wall in a corridor already walked.
static func _hits_any(candidate: Rect2, runs: Array[Rect2]) -> bool:
	for run: Rect2 in runs:
		if run.intersects(candidate):
			return true
	return false


static func _rect_at(center: Vector2, size: Vector2) -> Rect2:
	return Rect2(center - size * 0.5, size)


static func _room_sizes(rooms: Array) -> Dictionary:
	var sizes: Dictionary = {}
	for room: Dictionary in rooms:
		sizes[room["id"]] = Vector2(
			float(room["w"]) * Arena.TILE_PX, float(room["h"]) * Arena.TILE_PX
		)
	return sizes


static func _new_group(corridors: Node2D, group_name: String) -> Node2D:
	var group := Node2D.new()
	group.name = group_name
	corridors.add_child(group)
	return group


static func _add_segment(group: Node2D, rect: Rect2) -> void:
	group.add_child(_fill(rect, CORRIDOR_FILL_COLOR, "Segment%d" % group.get_child_count()))


static func _floor_rect(rects: Dictionary, corridors: Node2D) -> Rect2:
	var bounds := Rect2()
	var has_bounds := false
	for room_id: String in rects:
		var room: Rect2 = rects[room_id]
		bounds = room if not has_bounds else bounds.merge(room)
		has_bounds = true
	for group in corridors.get_children():
		for segment in group.get_children():
			if not segment is ColorRect:
				continue
			var corridor := Rect2(group.position + segment.position, segment.size)
			bounds = corridor if not has_bounds else bounds.merge(corridor)
			has_bounds = true
	return bounds


## `wall_openings` composite key for `room_id`'s `side` wall — the one place
## both `_open_door` and `_draw_walls` build it, so the two sides of the
## dictionary contract can't drift apart.
static func _wall_opening_key(room_id: String, side: String) -> String:
	return "%s:%s" % [room_id, side]


## Records that `room_id`'s `side` wall carries a door, and which corridor group
## cut it — the layout suite asserts the loop edge opened one on both of its
## endpoint rooms, and `_draw_walls` reads the same record to leave the hole.
## `door_sides` keeps the wall too, per group and room, since the composite
## `wall_openings` key cannot be split back apart: room ids contain `:`.
static func _open_door(
	wall_openings: Dictionary,
	door_gaps: Dictionary,
	door_sides: Dictionary,
	group_name: String,
	room_id: String,
	side: String
) -> void:
	var key := _wall_opening_key(room_id, side)
	if not wall_openings.has(key):
		wall_openings[key] = true
	if not door_gaps.has(group_name):
		door_gaps[group_name] = []
	var opened: Array = door_gaps[group_name]
	if not opened.has(room_id):
		opened.append(room_id)
	if not door_sides.has(group_name):
		door_sides[group_name] = {}
	var group_sides: Dictionary = door_sides[group_name]
	group_sides[room_id] = side


static func _draw_rooms(rooms: Array, rects: Dictionary, room_layer: Node2D) -> void:
	for room: Dictionary in rooms:
		var room_id := String(room["id"])
		if not rects.has(room_id):
			continue
		room_layer.add_child(
			_fill(rects[room_id], ROOM_FILL_COLOR, "Room:%s" % room_id.replace(":", "-"))
		)


## One tile of `StaticBody2D` around each room (the corridors' own sides are
## `_draw_corridor_walls`'), split around whatever doors the
## two corridor passes cut. A corridor arrives at the middle of a wall, so a
## door leaves two pieces — which is also how a suite tells a walled side from a
## doored one without re-deriving the geometry.
static func _draw_walls(
	rooms: Array, rects: Dictionary, wall_openings: Dictionary, wall_layer: Node2D
) -> void:
	var thickness := Arena.TILE_PX
	var door := CORRIDOR_TILES * Arena.TILE_PX
	for room: Dictionary in rooms:
		var room_id := String(room["id"])
		if not rects.has(room_id):
			continue
		var rect: Rect2 = rects[room_id]
		for side: String in SIDE_ORDER:
			var group := Node2D.new()
			group.name = wall_group_name(room_id, side)
			wall_layer.add_child(group)
			var has_door: bool = wall_openings.has(_wall_opening_key(room_id, side))
			for piece: Rect2 in _wall_pieces(rect, side, thickness, door if has_door else 0.0):
				group.add_child(_wall_body(piece, "Piece%d" % group.get_child_count()))


## One tile of `StaticBody2D` along the sides of every drawn corridor (#1038). A
## corridor is only a painted fill, and a room's wall ring covers just the first
## and last tile of its length, so without this a body in the lane beside a
## corridor walks out into the rock. One `Wall-<group>` node per corridor group,
## and one `Wall-Pockets` for the elbows' corner squares, each piece cut so every
## other corridor, pocket and room stays open. Separate from `Walls`, whose groups
## the suites match by name.
static func _draw_corridor_walls(
	corridors: Node2D, rects: Dictionary, paths: Dictionary, layer: Node2D
) -> void:
	var thickness := CORRIDOR_WALL_THICKNESS_PX
	var rooms := _placed_rects(rects)
	var walkable: Array[Rect2] = []
	var owners: Array[String] = []
	# A zero-length leg is kept as a cutter: it has no area to cut with, and
	# `corridor_flank_pieces` gives it no flank.
	for group: Node in corridors.get_children():
		for segment: Node in group.get_children():
			var fill := segment as ColorRect
			walkable.append(Rect2((group as Node2D).position + fill.position, fill.size))
			owners.append(String(group.name))
	var pockets := corner_pockets(paths, rects)
	walkable.append_array(pockets)
	for _pocket in pockets:
		owners.append("Pockets")
	var by_owner: Dictionary = {}
	for index in walkable.size():
		var others: Array[Rect2] = []
		var reach := walkable[index].grow(thickness)
		for other in walkable.size():
			if walkable[other].intersects(reach):
				others.append(walkable[other])
		var group_pieces: Array = by_owner.get(owners[index], [])
		group_pieces.append_array(corridor_flank_pieces(walkable[index], others, rooms, thickness))
		by_owner[owners[index]] = group_pieces
	for owner: String in by_owner:
		var group := Node2D.new()
		group.name = "Wall-%s" % owner
		layer.add_child(group)
		for piece: Rect2 in by_owner[owner]:
			group.add_child(_wall_body(piece, "Piece%d" % group.get_child_count()))


## `pieces` with every `cutters` rect carved out of each of them.
static func _cut_away(pieces: Array[Rect2], cutters: Array[Rect2]) -> Array[Rect2]:
	var remaining := pieces
	for cutter: Rect2 in cutters:
		var next: Array[Rect2] = []
		for piece: Rect2 in remaining:
			next.append_array(_subtract(piece, cutter))
		remaining = next
	return remaining


## `rect` less `cutter`: up to four axis-aligned pieces, none thinner than
## `MIN_FLANK_PIECE_PX` on a side. `rect` itself when they only touch.
static func _subtract(rect: Rect2, cutter: Rect2) -> Array[Rect2]:
	var kept: Array[Rect2] = []
	if not rect.intersects(cutter):
		kept.append(rect)
		return kept
	var hole := rect.intersection(cutter)
	var candidates: Array[Rect2] = [
		Rect2(rect.position.x, rect.position.y, hole.position.x - rect.position.x, rect.size.y),
		Rect2(hole.end.x, rect.position.y, rect.end.x - hole.end.x, rect.size.y),
		Rect2(hole.position.x, rect.position.y, hole.size.x, hole.position.y - rect.position.y),
		Rect2(hole.position.x, hole.end.y, hole.size.x, rect.end.y - hole.end.y),
	]
	for candidate: Rect2 in candidates:
		if candidate.size.x > MIN_FLANK_PIECE_PX and candidate.size.y > MIN_FLANK_PIECE_PX:
			kept.append(candidate)
	return kept


## A wall side as up to two rectangles: the full span when there is no door, and
## the two halves either side of a centred gap when there is.
static func _wall_pieces(rect: Rect2, side: String, thickness: float, door: float) -> Array[Rect2]:
	var horizontal := side == SIDE_UP or side == SIDE_DOWN
	var span_start := rect.position.x - thickness if horizontal else rect.position.y
	var span_end := rect.end.x + thickness if horizontal else rect.end.y
	var fixed := 0.0
	match side:
		SIDE_UP:
			fixed = rect.position.y - thickness
		SIDE_DOWN:
			fixed = rect.end.y
		SIDE_LEFT:
			fixed = rect.position.x - thickness
		_:
			fixed = rect.end.x
	var pieces: Array[Rect2] = []
	if door <= 0.0:
		pieces.append(_wall_rect(span_start, span_end, fixed, thickness, horizontal))
		return pieces
	var middle := (span_start + span_end) * 0.5
	var gap_start := middle - door * 0.5
	var gap_end := middle + door * 0.5
	if gap_start > span_start:
		pieces.append(_wall_rect(span_start, gap_start, fixed, thickness, horizontal))
	if gap_end < span_end:
		pieces.append(_wall_rect(gap_end, span_end, fixed, thickness, horizontal))
	return pieces


static func _wall_rect(
	span_start: float, span_end: float, fixed: float, thickness: float, horizontal: bool
) -> Rect2:
	if horizontal:
		return Rect2(span_start, fixed, span_end - span_start, thickness)
	return Rect2(fixed, span_start, thickness, span_end - span_start)


static func _wall_body(rect: Rect2, node_name: String) -> StaticBody2D:
	var body := StaticBody2D.new()
	body.name = node_name
	body.position = rect.get_center()
	var shape := CollisionShape2D.new()
	var box := RectangleShape2D.new()
	box.size = rect.size
	shape.shape = box
	body.add_child(shape)
	var fill := _fill(Rect2(-rect.size * 0.5, rect.size), WALL_COLOR, "Fill")
	body.add_child(fill)
	return body


static func _fill(rect: Rect2, color: Color, node_name: String) -> ColorRect:
	var node := ColorRect.new()
	node.name = node_name
	node.position = rect.position
	node.size = rect.size
	node.color = color
	node.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return node
