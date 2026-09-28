class_name GuardedBody
extends CharacterBody2D

## The half of a body that answers "can this attack land right now": three
## deadlines and the block flag beside them. Deadlines rather than counters, so
## a window is read at the moment an attack resolves instead of being
## decremented every frame. Stagger is on the run clock (D-WALL); the parry and
## dodge windows are still on the wall clock until D-WINDOW moves them (B2).
##
## Split out from `Actor` because B2 gave that class a second, unrelated clock
## — the social one (observation windows, break states) — and one class holding
## both reads as a body that happens to own every timer in the game. Every
## caller still reaches these through `Actor`; the split changes no behaviour.

const COLLISION_SHAPE_NODE := "CollisionShape2D"

var block_press_time_ms := -1
var iframe_until_ms := 0
var stagger_until_tick := 0
var blocking := false
var _dodge_collision_mask_saved := 0
var _dodge_mask_dropped := false
var _dodge_roll_direction := Vector2.ZERO


## Movement calls this ahead of its move, allowing the frame a dodge closes on
## to restore actor collision and resolve any body overlap before sliding.
func pre_move_step() -> void:
	maybe_restore_dodge_collision()


func open_iframes(window_ms: int) -> void:
	# wall-clock: dodge i-frames, D-WINDOW/B2 scope
	iframe_until_ms = Time.get_ticks_msec() + window_ms
	_drop_dodge_collision()


func iframe_remaining_ms() -> int:
	# wall-clock: dodge i-frames, D-WINDOW/B2 scope
	return maxi(0, iframe_until_ms - Time.get_ticks_msec())


func is_iframe_active() -> bool:
	return iframe_remaining_ms() > 0


func maybe_restore_dodge_collision() -> void:
	if not _dodge_mask_dropped or is_iframe_active():
		return
	collision_mask = _dodge_collision_mask_saved
	_dodge_mask_dropped = false
	_resolve_dodge_overlap()


func is_overlapping_actors() -> bool:
	var shape_node := _collision_shape()
	if shape_node == null:
		return false
	return not DodgePushOut.actor_overlaps(self, shape_node).is_empty()


## Half the body's width, read off the collision shape rather than a literal, so
## a change to the square's size carries every range gate with it.
func half_extent() -> float:
	var rect := _collision_shape_rect()
	return 0.0 if rect == null else rect.size.x * 0.5


## `duration_ms` is a count of clock ticks — `parry_stagger_ms` is one action's
## worth, `TimelineClock.BASE_INTERVAL_TICKS` — named for the column it comes from.
func stagger(duration_ms: int) -> void:
	stagger_until_tick = Arena.now_tick_of(self) + duration_ms


## In clock ticks, despite the name it shares with the i-frame read above.
func stagger_remaining_ms() -> int:
	return maxi(0, stagger_until_tick - Arena.now_tick_of(self))


func is_staggered() -> bool:
	return stagger_remaining_ms() > 0


func is_blocking() -> bool:
	return blocking


func _drop_dodge_collision() -> void:
	if _dodge_mask_dropped:
		return
	_dodge_collision_mask_saved = collision_mask
	_dodge_roll_direction = velocity.normalized()
	collision_mask &= ~PhysicsLayers.ACTOR
	_dodge_mask_dropped = true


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
