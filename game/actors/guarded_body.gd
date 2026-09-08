class_name GuardedBody
extends CharacterBody2D

## The half of a body that answers "can this attack land right now": three
## wall-clock deadlines and the block flag beside them. Deadlines rather than
## counters, so a window is read at the moment an attack resolves instead of
## being decremented every frame.
##
## Split out from `Actor` because B2 gave that class a second, unrelated clock
## — the social one (observation windows, break states) — and one class holding
## both reads as a body that happens to own every timer in the game. Every
## caller still reaches these through `Actor`; the split changes no behaviour.
##
## The i-frame window also owns the *movement* half of a dodge, which is why the
## collision-mask work below lives here rather than beside either dodge call
## site: the authority and the owning client each open the window on their own
## copy of the body (D-AUTH), and both have to roll the same way.

## The child every actor scene names its shape, and what both the extent read
## and the overlap query resolve through.
const COLLISION_SHAPE_NODE := "CollisionShape2D"

var block_press_time_ms := -1
var iframe_until_ms := 0
var stagger_until_ms := 0
var blocking := false

## What the mask was before the roll dropped the actor bit out of it, and
## whether it is currently dropped. Saved rather than recomputed, so a body
## whose mask is later given more bits than `Actor._ready()` set still gets
## exactly its own mask back.
var _dodge_collision_mask_saved := 0
var _dodge_mask_dropped := false
## Which way the roll was actually going when the window opened. Captured then
## rather than read back at the restore, because by then the body has usually
## stopped and the direction it travelled is the only one the push-out can use.
var _dodge_roll_direction := Vector2.ZERO


## `MovementComponent`'s per-frame hook onto whatever the body underneath it
## needs done before a move -- named for what it does, not what calls it, so
## `MovementComponent` can reach it through `Node.has_method()` without ever
## naming `GuardedBody`. `Actor` and every class beneath it already override
## `_physics_process` for their own gameplay ticks without chaining back to a
## base one (D-AUTH's per-body authority gating means each writes its own
## guard), which rules out giving `GuardedBody` its own `_physics_process` --
## it would silently never run on any of them. This hook has no such problem:
## nothing below `GuardedBody` overrides it.
func pre_move_step() -> void:
	maybe_restore_dodge_collision()


## Opens the window *and* takes the body out of collision with other bodies for
## its length: a roll that stops dead against the square it rolled into reads as
## a stumble, not an evasion (#86).
func open_iframes(window_ms: int) -> void:
	iframe_until_ms = Time.get_ticks_msec() + window_ms
	_drop_dodge_collision()


func iframe_remaining_ms() -> int:
	return maxi(0, iframe_until_ms - Time.get_ticks_msec())


func is_iframe_active() -> bool:
	return iframe_remaining_ms() > 0


## Driven from `pre_move_step()`, which `MovementComponent` calls ahead of its
## own move for every body that answers to it, so the frame a window closes on
## is already solid again rather than one more frame of rolling through
## people. Nothing announces a closed window — it is a deadline, like every
## other clock on this class — so the restore has to be a poll rather than a
## callback.
func maybe_restore_dodge_collision() -> void:
	if not _dodge_mask_dropped or is_iframe_active():
		return
	collision_mask = _dodge_collision_mask_saved
	_dodge_mask_dropped = false
	_resolve_dodge_overlap()


## Whether this body is currently inside another body's shape. Public because a
## suite has to be able to ask the physics space the same question the push-out
## asks it — an overlap assertion written from the two bodies' extents would be
## a second, drifting opinion about what the solver counts as a collision.
func is_overlapping_actors() -> bool:
	var shape_node := _collision_shape()
	if shape_node == null:
		return false
	return not DodgePushOut.actor_overlaps(self, shape_node).is_empty()


## Half the body's width, read off the collision shape rather than a literal, so
## a change to the square's size carries every range gate with it. Lives on this
## class rather than on `Actor` because the push-out below needs it too, and a
## second copy of the shape lookup one class down would be exactly the drift the
## single read exists to prevent.
func half_extent() -> float:
	var rect := _collision_shape_rect()
	return 0.0 if rect == null else rect.size.x * 0.5


func stagger(duration_ms: int) -> void:
	stagger_until_ms = Time.get_ticks_msec() + duration_ms


func stagger_remaining_ms() -> int:
	return maxi(0, stagger_until_ms - Time.get_ticks_msec())


func is_staggered() -> bool:
	return stagger_remaining_ms() > 0


func is_blocking() -> bool:
	return blocking


## Guarded against a second call inside one window: a dodge is predicted on the
## owning client and resolved again on the authority, and the second of those
## must not save the already-dropped mask as the one to restore.
func _drop_dodge_collision() -> void:
	if _dodge_mask_dropped:
		return
	_dodge_collision_mask_saved = collision_mask
	_dodge_roll_direction = velocity.normalized()
	collision_mask &= ~PhysicsLayers.ACTOR
	_dodge_mask_dropped = true


## A window that closes while two squares are still inside one another leaves
## the solver to shove them apart on its own, along whichever axis happens to be
## shallowest — which can undo the roll by pushing the body back the way it came.
## The actual stepping, retrying and wall-checking is `DodgePushOut`'s (#86
## cycle 3) — this is just the one call site that has the state it needs
## (the body, its shape, and the direction it was rolling).
func _resolve_dodge_overlap() -> void:
	var shape_node := _collision_shape()
	if shape_node == null:
		return
	DodgePushOut.resolve(self, shape_node, _dodge_roll_direction, half_extent())


func _collision_shape() -> CollisionShape2D:
	return get_node_or_null(COLLISION_SHAPE_NODE) as CollisionShape2D


func _collision_shape_rect() -> RectangleShape2D:
	var shape_node := _collision_shape()
	return null if shape_node == null else shape_node.shape as RectangleShape2D
