class_name MistDissolve
extends Node2D

## An overkilled body breaking into mist (RFC 0013 B3, D-OVERKILL): a handful of
## pale square motes leave the body, drift up and outward, and shrink to nothing
## while the body itself fades. Spawned by `HitFeedbackComponent` on the edge of
## the authority's replicated verdict, `Actor.dissolves_to_mist`, so every peer
## that draws plays it; nothing here decides whether a body mists.
##
## The sibling idiom of `StrikeArc` and `BreakMarker` (a small `_draw` node with
## its fields set before `add_child()`), with one difference: progress is the
## body's own frame-delta fade accumulator, `Actor.death_fade_elapsed_ms`, not a
## wall-clock deadline, so a `--fixed-fps` capture and real time agree (D-WALL).
## A child of the body, it is freed with the body when the fade sweep frees it.
## Drawn, never a card or a line of text (D-CARD).

const DRAW_LAYER := 1
const MOTE_COUNT := 10
## The side of a mote at the start, as a share of the body's half extent.
const MOTE_SHARE := 0.45
## How far a mote travels over the whole dissolve, as a multiple of the body's
## half extent, and how strongly that travel leans upward.
const DRIFT_SHARE := 2.2
const LIFT := Vector2(0.0, -1.0)
## The golden angle, so the motes' start points spread evenly over the body
## without a random draw: the same body dissolves the same way on every peer.
const GOLDEN_ANGLE := 2.39996
## How far the mist's colour leans from the body's toward white.
const PALENESS := 0.55

## Set by `HitFeedbackComponent` before `add_child()`.
var owner_actor: Actor = null
var half_extent_px := 0.0
var color := Color.WHITE


func _ready() -> void:
	z_index = DRAW_LAYER


func _process(_delta: float) -> void:
	if owner_actor == null or not is_instance_valid(owner_actor):
		queue_free()
		return
	queue_redraw()


## How far through the dissolve the body is, 0 at the killing blow and 1 when its
## fade has run: the body's own fade clock over its own span.
func progress() -> float:
	if owner_actor == null or not is_instance_valid(owner_actor):
		return 1.0
	var span := owner_actor.death_fade_ms()
	if span <= 0.0:
		return 1.0
	return clampf(owner_actor.death_fade_elapsed_ms / span, 0.0, 1.0)


## Local coordinates: this node sits at the body's origin, the centre of its
## square, and inherits the body's fading alpha.
func _draw() -> void:
	var t := progress()
	if t >= 1.0:
		return
	var eased := 1.0 - (1.0 - t) * (1.0 - t)
	var side := half_extent_px * MOTE_SHARE * (1.0 - t)
	for index in MOTE_COUNT:
		var start := _mote_start(index)
		var outward := start.normalized() if not start.is_zero_approx() else LIFT
		var heading := (outward + LIFT).normalized()
		var at := start + heading * half_extent_px * DRIFT_SHARE * eased
		draw_rect(Rect2(at - Vector2(side, side) * 0.5, Vector2(side, side)), color)


## Where mote `index` leaves from, spread over the body's square.
func _mote_start(index: int) -> Vector2:
	var radius := half_extent_px * sqrt((index + 0.5) / float(MOTE_COUNT))
	return Vector2.RIGHT.rotated(index * GOLDEN_ANGLE) * radius


## The mist's colour for `body`: its own fill, paled toward white.
static func color_for(body: Actor) -> Color:
	return body.body_color().lerp(Color.WHITE, PALENESS)
