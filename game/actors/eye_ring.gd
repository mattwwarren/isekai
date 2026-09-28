class_name EyeRing
extends Node2D

## Observe's acknowledgement, on the body that was marked. A 300ms pulse and
## nothing else: what the mark actually bought is the 20s reveal
## `AttentionLine` draws, and the two run on independent clocks on purpose. A
## ring that lasted as long as the reveal would quietly become a second, wrong
## account of how much of that window is left.

const DRAW_LAYER := 1
const RING_POINTS := 24
const RING_WIDTH_PX := 1.5
## The pulse's floor and ceiling as fractions of `radius_px`, so the ring swells
## and settles rather than appearing at one fixed size.
const MIN_PULSE_SCALE := 0.6
const PULSE_RANGE := 0.4

## Set by `VerbTelegraphComponent` before `add_child()`.
var radius_px := 0.0
var color := Color.WHITE
var duration_ms := 0
var until_ms := 0
var spawned_at_ms := 0
var owner_actor: Actor = null


func _ready() -> void:
	top_level = true
	z_index = DRAW_LAYER
	spawned_at_ms = Time.get_ticks_msec()  # wall-clock: presentation
	until_ms = spawned_at_ms + duration_ms


func _process(_delta: float) -> void:
	if Time.get_ticks_msec() >= until_ms:  # wall-clock: presentation
		queue_free()
		return
	queue_redraw()


func progress() -> float:
	if duration_ms <= 0:
		return 1.0
	# wall-clock: presentation
	return clampf(float(Time.get_ticks_msec() - spawned_at_ms) / float(duration_ms), 0.0, 1.0)


func _draw() -> void:
	if owner_actor == null:
		return
	# A half sine over the window: out from the body and back, so the pulse ends
	# where it started instead of being cut off mid-swell when the ring frees.
	var pulse := radius_px * (MIN_PULSE_SCALE + PULSE_RANGE * sin(progress() * PI))
	draw_arc(owner_actor.global_position, pulse, 0.0, TAU, RING_POINTS, color, RING_WIDTH_PX)
