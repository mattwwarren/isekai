extends RefCounted

## Finds a word somewhere to stand among bodies and panels (RFC 0021 B4). Geometry only, in
## world coordinates: `hud_cover.gd` says what the panels hide and `rank_look.gd` how large a
## body is drawn.

## How far apart the places tried are.
const STEP_PX := 8.0
## What a pixel off the usual place costs beside a pixel further from the body. Enough that a
## stack goes up over its body's own word sooner than off to its side.
const DRIFT_COST := 0.25
## How many places across and down a body a line may end, and a stack it may start.
const LINK_ENDS := 5


static func is_clear(rect: Rect2, view: Rect2, taken: Array[Rect2]) -> bool:
	if not view.encloses(rect):
		return false
	for other: Rect2 in taken:
		if rect.intersects(other):
			return false
	return true


## Where `home`, a word's usual rect, goes: its own place while that is clear, else the clear
## place in `view` nearest `body`, the rect the word is about. With no place clear of
## everything it only keeps out of `hidden`, where it could not be read at all; `crowd` is
## what it would merely print across.
static func nearest(
	home: Rect2, body: Rect2, view: Rect2, hidden: Array[Rect2], crowd: Array[Rect2]
) -> Rect2:
	if is_clear(home, view, hidden + crowd):
		return home
	var found := _scan(home, body, view, hidden + crowd)
	if not found.has_area():
		found = _scan(home, body, view, hidden)
	return found if found.has_area() else home


static func _scan(home: Rect2, body: Rect2, view: Rect2, taken: Array[Rect2]) -> Rect2:
	var best := Rect2()
	var best_cost := INF
	var first := ((view.position - home.position) / STEP_PX).ceil()
	var last := ((view.end - home.end) / STEP_PX).floor()
	for row: int in range(int(first.y), int(last.y) + 1):
		for column: int in range(int(first.x), int(last.x) + 1):
			var shift := Vector2(column, row) * STEP_PX
			var spot := Rect2(home.position + shift, home.size)
			var cost := _gap(spot, body) + shift.length() * DRIFT_COST
			if cost < best_cost and is_clear(spot, view, taken):
				best = spot
				best_cost = cost
	return best


static func _gap(a: Rect2, b: Rect2) -> float:
	return (a.position - b.end).max(b.position - a.end).max(Vector2.ZERO).length()


## The line that ties `stack` to `body` once it has left its usual place, ending in a dot of
## radius `dot` on the body: the shortest one whose line and dot miss `own`, the body's rank
## word, and that ends on no body of `others`. Of those, one that crosses none of `words`, the
## other rank words, is taken first. It may leave the stack from anywhere round its edge, to
## go round a word that stands between. Empty when there is none.
static func link(
	stack: Rect2, body: Rect2, dot: float, own: Rect2, words: Array[Rect2], others: Array[Rect2]
) -> PackedVector2Array:
	var best := PackedVector2Array()
	var best_cost := Vector2(INF, INF)
	var edge := _grid(stack).filter(
		func(point: Vector2) -> bool: return not stack.grow(-0.5).has_point(point)
	)
	for to: Vector2 in _grid(body.grow(-dot)):
		if others.any(func(other: Rect2) -> bool: return other.has_point(to)):
			continue
		for from: Vector2 in [to.clamp(stack.position, stack.end)] + edge:
			var length := from.distance_to(to)
			# No count of crossed words is under none, so a longer line can't better that.
			if best_cost.x == 0.0 and length >= best_cost.y:
				continue
			if own.has_area() and _meets(from, to, own.grow(dot)):
				continue
			var crossed := words.filter(
				func(word: Rect2) -> bool: return _meets(from, to, word.grow(dot))
			)
			var cost := Vector2(crossed.size(), length)
			if cost < best_cost:
				best = PackedVector2Array([from, to])
				best_cost = cost
	return best


## `LINK_ENDS` points across and down `rect`, its corners among them.
static func _grid(rect: Rect2) -> Array[Vector2]:
	var points: Array[Vector2] = []
	for row: int in LINK_ENDS:
		for column: int in LINK_ENDS:
			points.append(rect.position + rect.size * Vector2(column, row) / (LINK_ENDS - 1))
	return points


## Whether the segment from `from` to `to` has any point in `rect`.
static func _meets(from: Vector2, to: Vector2, rect: Rect2) -> bool:
	if rect.has_point(from) or rect.has_point(to):
		return true
	var corners: Array[Vector2] = [
		rect.position,
		Vector2(rect.end.x, rect.position.y),
		rect.end,
		Vector2(rect.position.x, rect.end.y),
	]
	for side: int in corners.size():
		var next := corners[(side + 1) % corners.size()]
		if Geometry2D.segment_intersects_segment(from, to, corners[side], next) != null:
			return true
	return false
