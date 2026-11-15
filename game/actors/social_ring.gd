class_name SocialRing
extends Node2D

## What a social verb looks like from the body it was aimed at: a ring in the will hue (RFC 0018
## H4), travelling from where the caster stood onto the target and closing as it arrives.
## Persuade, intimidate, deceive and soothe each spend real attention and, until this ticket,
## spent it invisibly — the ring is that spend given a shape, and the verb's own mark drawn
## inside it is what says which of the four it was.
##
## The mark rides the ring while the ring can hold it. A collapsing ring closes to 1 px at full
## alpha, so its mark is drawn at full alpha while the radius is at least `MARK_FIT_RADIUS_PX`
## and hidden once the ring is smaller; it is not faded, because the ring is not either. A
## dissipating ring never drops below `START_RADIUS_PX`, so its mark is drawn throughout, in the
## same faded colour as the arc.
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
## The mark drawn inside the ring, at the smallest size a mark is drawn.
const MARK_PX := VerbMark.SMALLEST_PX
## The smallest radius that still holds the mark: the 16 px mark's far corner is 11.3 px from
## its centre.
const MARK_FIT_RADIUS_PX := 12.0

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
	var state := ring_state()
	var center: Vector2 = state["center"]
	var radius: float = state["radius"]
	var ring_color: Color = state["color"]
	draw_arc(center, radius, 0.0, TAU, RING_POINTS, ring_color, RING_WIDTH_PX)
	if not mark_ops().is_empty():
		VerbMark.paint(
			self,
			MarkCatalog.strokes_for(verb),
			center - Vector2.ONE * float(MARK_PX) * 0.5,
			float(MARK_PX),
			ring_color
		)


## Where the ring is, how big, and in what colour right now. A dissipating ring stays on `from`,
## widens and fades; a collapsing one closes onto the target at full alpha.
func ring_state() -> Dictionary:
	var elapsed := progress()
	if not collapsing:
		return {
			"center": from,
			"radius": lerpf(START_RADIUS_PX, DISSIPATE_RADIUS_PX, elapsed),
			"color": Color(color, color.a * (1.0 - elapsed)),
		}
	return {
		"center": from.lerp(_target_position(), elapsed),
		# Floored rather than allowed to reach zero: `draw_arc` at radius 0 is a
		# point, and a ring that ends as a dot reads as a bug rather than as an
		# arrival.
		"radius": maxf(lerpf(START_RADIUS_PX, 0.0, elapsed), 1.0),
		"color": color,
	}


## The strokes of the verb's mark, planned at the ring's centre: empty while the ring is too
## small to hold it, and for a verb with no mark of its own.
func mark_ops() -> Array[Dictionary]:
	var state := ring_state()
	var empty: Array[Dictionary] = []
	if float(state["radius"]) < MARK_FIT_RADIUS_PX or not VerbMark.can_draw(verb):
		return empty
	var origin: Vector2 = state["center"] - Vector2.ONE * float(MARK_PX) * 0.5
	return VerbMark.plan(MarkCatalog.strokes_for(verb), origin, float(MARK_PX))


func _target_position() -> Vector2:
	return from if owner_actor == null else owner_actor.global_position
