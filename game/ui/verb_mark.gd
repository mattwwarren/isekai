class_name VerbMark
extends Control

## The one control that draws a verb mark (RFC 0018 B1, proposal D-MARKS, not yet in
## ARCHITECTURE.md). A mark is stroke data in a unit box, read from `MarkCatalog`; this control
## scales it to a pixel size and paints it in the ink token. It holds no per-verb code: the only
## branch is on the closed set of stroke kinds, so a verb added to the contract draws with no
## change here. A key that has no mark of its own draws the catalog's fallback.
##
## The numbers are the ones the accepted P1 proof drew with: a stroke of `size / 16 * 1.1` pixels
## and never under one, antialiased and not snapped to the pixel grid, a dot never under 1.2 px
## in radius, arcs in 24 segments, and the draw origin rounded to a whole pixel.
##
## `plan` is the geometry as data, with no canvas, so a headless test can check what would be
## drawn. `paint` turns a plan into draw calls on whichever canvas item is mid-`_draw`, which is
## how the touch surface draws a mark on `TouchControls` without a node per circle.
##
## A mark is never shown alone: `VerbMarkButton` only attaches one to a button that has its word.

const REFERENCE_PX := 16.0
const STROKE_PX_AT_REFERENCE := 1.1
const MIN_STROKE_PX := 1.0
const MIN_DOT_RADIUS_PX := 1.2
const ARC_SEGMENTS := 24
## The smallest size a mark is drawn at, and the one the battle bar uses.
const SMALLEST_PX := 16
## The primitive a stroke becomes. A line is a polyline; an arc and a dot keep their kind.
const OP_POLYLINE := "polyline"
const OP_ARC := ContractMarksChecks.KIND_ARC
const OP_DOT := ContractMarksChecks.KIND_DOT

var mark_key := ""
var mark_px := SMALLEST_PX
var ink := UITokens.INK
## When set and the parent is a button, the ink follows the button: dimmed while it is disabled.
var dim_with_parent := false


func _init() -> void:
	mouse_filter = Control.MOUSE_FILTER_IGNORE


func _ready() -> void:
	set_process(dim_with_parent and get_parent() is BaseButton)
	_follow_parent()


func _process(_delta: float) -> void:
	_follow_parent()


## Shows `key` at `px` pixels square. Returns whether anything changed, so a caller (and a
## test) can tell a repeat call that asked for no new draw.
func set_mark(key: String, px: int) -> bool:
	if key == mark_key and px == mark_px:
		return false
	mark_key = key
	mark_px = px
	custom_minimum_size = Vector2(px, px)
	queue_redraw()
	return true


func _draw() -> void:
	paint(self, MarkCatalog.strokes_for(mark_key), Vector2.ZERO, float(mark_px), ink)


func _follow_parent() -> void:
	var button := get_parent() as BaseButton
	if not dim_with_parent or button == null:
		return
	var wanted := UITokens.INK_DISABLED if button.disabled else UITokens.INK
	if wanted != ink:
		ink = wanted
		queue_redraw()


## Whether `key` has a mark of its own to draw (a verb or a modifier), as opposed to the fallback.
static func can_draw(key: String) -> bool:
	return MarkCatalog.has_mark(key)


## The stroke width at `px`: `px / 16 * 1.1`, never under one pixel.
static func stroke_width(px: float) -> float:
	return maxf(MIN_STROKE_PX, px / REFERENCE_PX * STROKE_PX_AT_REFERENCE)


## One primitive per stroke, in the stroke order, with every number a draw call takes.
## `origin` is rounded to a whole pixel and unit coordinates are scaled by `px`.
static func plan(strokes: Array, origin: Vector2, px: float) -> Array[Dictionary]:
	var width := stroke_width(px)
	var at := origin.round()
	var ops: Array[Dictionary] = []
	for stroke: Dictionary in strokes:
		match stroke["kind"]:
			ContractMarksChecks.KIND_LINE:
				var points := PackedVector2Array()
				for pair: Array in stroke["points"]:
					points.append(at + _unit(pair) * px)
				ops.append({"op": OP_POLYLINE, "points": points, "width": width})
			ContractMarksChecks.KIND_ARC:
				(
					ops
					. append(
						{
							"op": OP_ARC,
							"center": at + _unit(stroke["center"]) * px,
							"radius": float(stroke["radius"]) * px,
							"from": deg_to_rad(float(stroke["from"])),
							"to": deg_to_rad(float(stroke["to"])),
							"segments": ARC_SEGMENTS,
							"width": width,
						}
					)
				)
			ContractMarksChecks.KIND_DOT:
				(
					ops
					. append(
						{
							"op": OP_DOT,
							"center": at + _unit(stroke["center"]) * px,
							"radius": maxf(MIN_DOT_RADIUS_PX, float(stroke["radius"]) * px),
						}
					)
				)
	return ops


## Draws `strokes` on `canvas`, which must be inside its own `_draw`.
static func paint(
	canvas: CanvasItem, strokes: Array, origin: Vector2, px: float, color: Color
) -> void:
	for op: Dictionary in plan(strokes, origin, px):
		match op["op"]:
			OP_POLYLINE:
				canvas.draw_polyline(op["points"], color, op["width"], true)
			OP_ARC:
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
			OP_DOT:
				canvas.draw_circle(op["center"], op["radius"], color, true, -1.0, true)


static func _unit(pair: Array) -> Vector2:
	return Vector2(float(pair[0]), float(pair[1]))
