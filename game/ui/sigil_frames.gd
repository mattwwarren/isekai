class_name SigilFrames
extends RefCounted

## The frame each effect form draws round a sigil (RFC 0018 B2). This file is the ONE place frame
## art lives: every outline is data here, and `paint` is the one function that draws it. A redraw
## after the operator judges the captures touches this file and its pinned tests, and nothing else.
##
## The outlines are drawn in pixel space with a fixed stroke, not as unit-box marks, so they do not
## go through `VerbMark`: its unit-box scaling is one square `px` and cannot place a frame. The op
## vocabulary is `VerbMark`'s (`OP_POLYLINE`, `OP_ARC`, `ARC_SEGMENTS`), so the data has the same
## shape as a mark's plan.
##
## Shapes: simple is P1's plain rectangle; chain points right; convert points at both ends; aura is
## a stadium (round at both ends); shape has its corners chamfered. A round end is only ever paired
## with a round end.

const WIDTH_PX := 1.0
const INK := UITokens.INK_MUTED
const END_FLAT := "flat"
const END_POINT := "point"
const END_ROUND := "round"
const END_CHAMFER := "chamfer"
const POINT_DEPTH_PX := 5.0
const CHAMFER_PX := 3.0
## The room a pointed or round end needs beside the marks, so the marks clear it.
const END_ROOM_PX := 4.0

## Each form's two ends, left then right.
const OUTLINES := {
	"simple": {"left": END_FLAT, "right": END_FLAT},
	"chain": {"left": END_FLAT, "right": END_POINT},
	"convert": {"left": END_POINT, "right": END_POINT},
	"aura": {"left": END_ROUND, "right": END_ROUND},
	"shape": {"left": END_CHAMFER, "right": END_CHAMFER},
}


## The extra horizontal pixels a frame needs as `Vector2(left, right)`, so the marks clear a
## pointed or round end. Flat and chamfered ends need none.
static func room(form: String) -> Vector2:
	var ends := _ends(form)
	return Vector2(_end_room(str(ends["left"])), _end_room(str(ends["right"])))


## The frame's ops inside `rect`, in the `VerbMark.plan` vocabulary. The geometry is inset by half
## the stroke so the stroke stays inside `rect`. An unknown form draws the simple frame.
static func outline(form: String, rect: Rect2) -> Array[Dictionary]:
	var ends := _ends(form)
	var inner := rect.grow(-WIDTH_PX / 2.0)
	if str(ends["left"]) == END_ROUND:
		return _stadium(inner)
	return [_polyline(_closed_points(inner, str(ends["left"]), str(ends["right"])))]


## Draws `form` in `rect` on `canvas`, which must be inside its own `_draw`. This is the only
## place a frame is drawn.
static func paint(canvas: CanvasItem, form: String, rect: Rect2, color: Color) -> void:
	for op: Dictionary in outline(form, rect):
		if op["op"] == VerbMark.OP_POLYLINE:
			canvas.draw_polyline(op["points"], color, op["width"], true)
		elif op["op"] == VerbMark.OP_ARC:
			canvas.draw_arc(
				op["center"],
				op["radius"],
				op["from"],
				op["to"],
				op["segments"],
				color,
				op["width"],
				true
			)


static func _ends(form: String) -> Dictionary:
	return OUTLINES.get(form, OUTLINES["simple"])


static func _end_room(end: String) -> float:
	return 0.0 if end == END_FLAT or end == END_CHAMFER else END_ROOM_PX


## One closed polyline: the top edge, the right end, the bottom edge, the left end, and the first
## point again. Each end is drawn from its own kind.
static func _closed_points(inner: Rect2, left: String, right: String) -> PackedVector2Array:
	var x0 := inner.position.x
	var y0 := inner.position.y
	var x1 := inner.end.x
	var y1 := inner.end.y
	var mid := (y0 + y1) / 2.0
	var points := PackedVector2Array()
	# Top edge, left to right, starting where the left end's top shoulder sits.
	var top_left := _top_left(x0, y0, left)
	points.append_array(top_left)
	points.append_array(_right_end(x1, y0, y1, mid, right))
	points.append_array(_bottom_edge(x0, y0, y1, mid, left))
	points.append(points[0])
	return points


static func _top_left(x0: float, y0: float, left: String) -> PackedVector2Array:
	match left:
		END_POINT:
			return PackedVector2Array([Vector2(x0 + POINT_DEPTH_PX, y0)])
		END_CHAMFER:
			return PackedVector2Array([Vector2(x0 + CHAMFER_PX, y0)])
	return PackedVector2Array([Vector2(x0, y0)])


## The right end of the top edge down to the bottom-right corner.
static func _right_end(
	x1: float, y0: float, y1: float, mid: float, right: String
) -> PackedVector2Array:
	match right:
		END_POINT:
			return PackedVector2Array(
				[
					Vector2(x1 - POINT_DEPTH_PX, y0),
					Vector2(x1, mid),
					Vector2(x1 - POINT_DEPTH_PX, y1)
				]
			)
		END_CHAMFER:
			return PackedVector2Array(
				[
					Vector2(x1 - CHAMFER_PX, y0),
					Vector2(x1, y0 + CHAMFER_PX),
					Vector2(x1, y1 - CHAMFER_PX),
					Vector2(x1 - CHAMFER_PX, y1),
				]
			)
	return PackedVector2Array([Vector2(x1, y0), Vector2(x1, y1)])


## The bottom edge from the right end back to the left end, ending where the left end starts.
static func _bottom_edge(
	x0: float, y0: float, y1: float, mid: float, left: String
) -> PackedVector2Array:
	var points := PackedVector2Array()
	match left:
		END_POINT:
			points.append(Vector2(x0 + POINT_DEPTH_PX, y1))
			points.append(Vector2(x0, mid))
			points.append(Vector2(x0 + POINT_DEPTH_PX, y0))
		END_CHAMFER:
			points.append(Vector2(x0 + CHAMFER_PX, y1))
			points.append(Vector2(x0, y1 - CHAMFER_PX))
			points.append(Vector2(x0, y0 + CHAMFER_PX))
		_:
			points.append(Vector2(x0, y1))
	return points


static func _polyline(points: PackedVector2Array) -> Dictionary:
	return {"op": VerbMark.OP_POLYLINE, "points": points, "width": WIDTH_PX}


## A stadium: a straight top and bottom, and a half-circle cap at each end.
static func _stadium(inner: Rect2) -> Array[Dictionary]:
	var radius := inner.size.y / 2.0
	var x0 := inner.position.x
	var y0 := inner.position.y
	var x1 := inner.end.x
	var y1 := inner.end.y
	var left_centre := Vector2(x0 + radius, y0 + radius)
	var right_centre := Vector2(x1 - radius, y0 + radius)
	return [
		_polyline(PackedVector2Array([Vector2(x0 + radius, y0), Vector2(x1 - radius, y0)])),
		_arc(right_centre, radius, -PI / 2.0, PI / 2.0),
		_polyline(PackedVector2Array([Vector2(x1 - radius, y1), Vector2(x0 + radius, y1)])),
		_arc(left_centre, radius, PI / 2.0, PI * 1.5),
	]


static func _arc(centre: Vector2, radius: float, from: float, to: float) -> Dictionary:
	return {
		"op": VerbMark.OP_ARC,
		"center": centre,
		"radius": radius,
		"from": from,
		"to": to,
		"segments": VerbMark.ARC_SEGMENTS,
		"width": WIDTH_PX,
	}
