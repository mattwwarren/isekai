class_name StrikeArc
extends Node2D

## Where a swing reached, drawn on the body that swung for exactly as long as
## the swing had. Red when it landed, untinted when it whiffed — a miss is the
## reading worth learning from, so it draws too rather than leaving the player
## to guess whether the input registered at all.
##
## Frozen at the position the swing resolved from rather than tracking the
## attacker: over strike's 120ms window the body barely moves, and the arc is a
## report of a moment, not of where that body has since walked to.

const DRAW_LAYER := 1
## Enough segments that a 90 degree arc reads as a curve rather than a fan —
## the same count `WindupPreview` draws its own arc with.
const ARC_POINTS := 24
const ARC_WIDTH_PX := 2.0

## Set by `VerbTelegraphComponent` before `add_child()`; `_ready()` turns
## `duration_ms` into the deadline this node frees itself on.
var center := Vector2.ZERO
var direction := Vector2.RIGHT
var radius_px := 0.0
var degrees := 0.0
var color := Color.WHITE
var duration_ms := 0
var until_ms := 0


func _ready() -> void:
	top_level = true
	z_index = DRAW_LAYER
	until_ms = Time.get_ticks_msec() + duration_ms  # wall-clock: presentation


## A deadline rather than a `Timer` child, matching every other window in this
## codebase: the arc is read at the moment somebody looks, not decremented every
## frame by something that has to be remembered to stop.
func _process(_delta: float) -> void:
	if Time.get_ticks_msec() >= until_ms:  # wall-clock: presentation
		queue_free()
		return
	queue_redraw()


## The same `draw_arc()` call shape `WindupPreview._draw()` uses, so the
## incoming tell and the outgoing report read as one visual vocabulary. Drawn in
## world coordinates: `top_level` leaves this node's transform at identity, so
## local and global agree.
func _draw() -> void:
	var half_span := deg_to_rad(degrees) * 0.5
	var mid := direction.angle()
	draw_arc(center, radius_px, mid - half_span, mid + half_span, ARC_POINTS, color, ARC_WIDTH_PX)
