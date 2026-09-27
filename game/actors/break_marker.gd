class_name BreakMarker
extends Node2D

## The badge on a body that has stopped fighting you: a small filled dot above a
## square that yielded or is following, in the colour of the verb that turned it.
##
## Shares its timing shape with `SocialRing` and `EyeRing` beside it — a
## `duration_ms` handed in before `add_child()`, timestamped into a local
## `until_ms` in `_ready()` — for the same reason theirs is local: only the
## authority advances the run clock the break's own deadline is on (see
## `Actor.is_will_broken()`), so this process keeps a countdown of its own for
## drawing. Unlike them it is still a *status*, not a fixed announcement, so it
## also re-checks the body every frame through `Actor.is_standing_break_active()`
## — the replicated `will_break_state` and its tick deadline — so a break that
## ends early (`EnemySquare._leave_break_state()`) frees the badge immediately
## rather than waiting out its own timer.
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
## The break's own standing duration, looked up via
## `SocialParams.standing_break_duration_ms()` — see `is_still_marked()`.
var duration_ms := 0
var until_ms := 0
## The body this marker belongs to, tracked live rather than captured: a
## follower walks, and the badge goes with it.
var owner_actor: Actor = null


func _ready() -> void:
	top_level = true
	z_index = DRAW_LAYER
	until_ms = Time.get_ticks_msec() + duration_ms  # wall-clock: presentation


func _process(_delta: float) -> void:
	if not is_still_marked():
		queue_free()
		return
	queue_redraw()


## Two independent checks: the body's own break, on the run clock, and this
## badge's own local countdown (see `_ready()`), which is what bounds it on a
## process that never advances the clock.
func is_still_marked() -> bool:
	if owner_actor == null or not is_instance_valid(owner_actor):
		return false
	# wall-clock: presentation
	return owner_actor.is_standing_break_active() and Time.get_ticks_msec() < until_ms


func _draw() -> void:
	if owner_actor == null:
		return
	var above := Vector2(0.0, owner_actor.half_extent() + CLEARANCE_PX)
	draw_circle(owner_actor.global_position - above, radius_px, color)
