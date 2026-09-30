class_name BreakMarker
extends Node2D

## The badge on a body that has stopped fighting you: a small filled dot above a
## square that yielded or is following, in the colour of the verb that turned it.
##
## Unlike `SocialRing` and `EyeRing` beside it, which are fixed announcements
## on a local timer, this is a *status*: it asks the body every frame, through
## `Actor.is_standing_break_active()`, whether the break still stands. That reads
## the replicated `will_break_state` and `will_break_until_ms` against the run
## clock every peer shares (`Arena.now_tick_of()`), so the badge ends on the
## tick the break's own deadline names — and immediately when a break ends early
## (`EnemySquare._leave_break_state()`) — on every peer alike.
##
## Only yield and follow. Flee, extract and betray are bodies on their way
## somewhere else, and a standing badge on one would read as an affordance the
## player does not have.

const DRAW_LAYER := 1
## Above the body and the bars drawn over it, so the marker reads as a badge on
## the square rather than as part of it.
const CLEARANCE_PX := 12.0

## Set by `VerbTelegraphComponent` before `add_child()`.
var radius_px := 0.0
var color := Color.WHITE
## The body this marker belongs to, tracked live rather than captured: a
## follower walks, and the badge goes with it.
var owner_actor: Actor = null


func _ready() -> void:
	top_level = true
	z_index = DRAW_LAYER


func _process(_delta: float) -> void:
	if not is_still_marked():
		queue_free()
		return
	queue_redraw()


## The body's own standing break, on the run clock — no countdown of the
## badge's own.
func is_still_marked() -> bool:
	if owner_actor == null or not is_instance_valid(owner_actor):
		return false
	return owner_actor.is_standing_break_active()


func _draw() -> void:
	if owner_actor == null:
		return
	var above := Vector2(0.0, owner_actor.half_extent() + CLEARANCE_PX)
	draw_circle(owner_actor.global_position - above, radius_px, color)
