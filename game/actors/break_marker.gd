class_name BreakMarker
extends Node2D

## The badge on a body that has stopped fighting you: a small filled dot above a
## square that yielded or is following, in the colour of the verb that turned it.
##
## Deliberately a different shape of visual from `SocialRing` and `EyeRing`
## beside it. Those two are announcements and free themselves on a duration they
## were handed — a ring lasts exactly its verb's `window_ms` whatever happens
## afterwards. This one is a *status*: a yield runs 30 seconds and a follow 60,
## both already data-driven by `SocialParams`, and what the marker has to say is
## "still true", not "just happened". So it polls the condition each frame rather
## than counting down to a deadline of its own, which is the one thing that would
## have had to be forked out of a sibling to reuse it.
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


## Read off the break itself rather than off a clock this node owns. Note that
## `Actor.will_break_until_ms` is meaningful only on the process that wrote it,
## so this reads true on the authority and on a single-process run; a remote
## mirror shows no marker rather than a wrong one.
func is_still_marked() -> bool:
	if owner_actor == null or not is_instance_valid(owner_actor):
		return false
	if not owner_actor.is_will_broken():
		return false
	return owner_actor.will_break_state in [SocialParams.YIELD_STATE, SocialParams.FOLLOW_STATE]


func _draw() -> void:
	if owner_actor == null:
		return
	var above := Vector2(0.0, owner_actor.half_extent() + CLEARANCE_PX)
	draw_circle(owner_actor.global_position - above, radius_px, color)
