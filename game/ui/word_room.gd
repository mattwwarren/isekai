extends RefCounted

## Finds a word somewhere to stand among bodies and panels (RFC 0021 B4). Geometry only, in
## world coordinates: `hud_cover.gd` says what the panels hide and `rank_look.gd` how large a
## body is drawn.

## How far apart the places tried are.
const STEP_PX := 8.0
## What a pixel off the usual place costs beside a pixel further from the body. Enough that a
## stack goes up over its body's own word sooner than off to its side.
const DRIFT_COST := 0.25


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


## The line that ties `word` to `body` once it has left its usual place: from its nearest
## point to the nearest of the body, short of whatever is written across the body's middle.
static func link(word: Rect2, body: Rect2) -> PackedVector2Array:
	var from := body.get_center().clamp(word.position, word.end)
	return PackedVector2Array([from, from.clamp(body.position, body.end)])
