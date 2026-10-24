class_name SocialRing
extends Node2D

## What a social verb looks like from the body it was aimed at: a ring in the
## verb's own colour, travelling from where the caster stood onto the target and
## closing as it arrives. Persuade, intimidate, deceive and soothe each spend
## real attention and, until this ticket, spent it invisibly — the ring is that
## spend given a shape, and its colour is what says which of the four it was.
##
## The dissipating branch is deliberately unreachable today:
## `SocialResolution.resolve()` cannot return anything but `"success"` against a
## non-null target, so nothing gets past the gate and then fails. It is kept
## wired for the will-break/resistance ticket that will make a post-gate social
## failure real — see
## `test_dissipate_branch_is_reachable_only_by_a_post_gate_fail_today`.

const DRAW_LAYER := 1
const RING_POINTS := 32
const RING_WIDTH_PX := 2.0
## Wide enough to clear a 24px body it closes onto, so the ring reads as
## arriving rather than as already there.
const START_RADIUS_PX := 28.0
## Where a refused ring ends up instead: outward and faded, the visual opposite
## of a collapse.
const DISSIPATE_RADIUS_PX := 44.0

## Set by `VerbTelegraphComponent` before `add_child()`.
var verb := ""
var color := Color.WHITE
var collapsing := false
var from := Vector2.ZERO
var duration_ms := 0
var until_ms := 0
var spawned_at_ms := 0
## The body this ring was drawn on, tracked live rather than captured: a square
## that walks during a 700ms soothe should still have the ring close onto it.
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


## 0 at the press, 1 at the verb's own ring span. A zero span reports a
## finished ring rather than dividing by it.
func progress() -> float:
	if duration_ms <= 0:
		return 1.0
	# wall-clock: presentation
	return clampf(float(Time.get_ticks_msec() - spawned_at_ms) / float(duration_ms), 0.0, 1.0)


func _draw() -> void:
	var elapsed := progress()
	if not collapsing:
		var faded := Color(color, color.a * (1.0 - elapsed))
		var spread := lerpf(START_RADIUS_PX, DISSIPATE_RADIUS_PX, elapsed)
		draw_arc(from, spread, 0.0, TAU, RING_POINTS, faded, RING_WIDTH_PX)
		return
	var center := from.lerp(_target_position(), elapsed)
	# Floored rather than allowed to reach zero: `draw_arc` at radius 0 is a
	# point, and a ring that ends as a dot reads as a bug rather than as an
	# arrival.
	var radius := maxf(lerpf(START_RADIUS_PX, 0.0, elapsed), 1.0)
	draw_arc(center, radius, 0.0, TAU, RING_POINTS, color, RING_WIDTH_PX)


func _target_position() -> Vector2:
	return from if owner_actor == null else owner_actor.global_position
