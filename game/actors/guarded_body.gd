class_name GuardedBody
extends CharacterBody2D

## The half of a body that answers "can this attack land right now": the
## two stagger deadlines, the shock deadline, the block flag, and two turn-scoped
## flags beside them. `stagger` and the shock are on the run clock and `stumble` on
## the body's own turns, moved to the run clock if the body stops taking them; D-WALL
## allows both, and `is_staggered` reads the two stagger deadlines. A shock stops a
## body reacting, never deciding (`Clash`). A dodge and a
## fresh block press have no window at all (D-WINDOW): each answers every attack that
## lands before the body's own next decision, which `VerbController._resolve` closes.
##
## Split out from `Actor` because B2 gave that class a second, unrelated clock
## — the social one (observation windows, break states) — and one class holding
## both reads as a body that happens to own every timer in the game. Every
## caller still reaches these through `Actor`; the split changes no behaviour.

const COLLISION_SHAPE_NODE := "CollisionShape2D"

## Block was the body's latest decision, so an attack landing now is parried.
var block_press_is_fresh := false
var dodging := false
var stagger_until_tick := 0
## The `turns_taken` this body stumbles until (RFC 0020 B2). Authority-only and not
## replicated, like `stagger_until_tick`.
var stumbled_until_turn := 0
## The `stumbled_until_turn` this body's big blow set (RFC 0021 B2). While `turns_taken`
## is below it the clock commits the body's due turn even out of strike reach, which no
## other stumble gets. Apart from the blow's spent state, so a new fight keeps the debt.
var owed_blow_until_turn := 0
## The tick a landed shock's delayed action is due at (`BlowRider`, RFC 0020 B5).
## Authority-only and not replicated, like `stagger_until_tick`.
var shocked_until_tick := 0
var blocking := false
## The `turn_count` this body last reacted to a strike at (`Clash.react`), or -1
## before it ever has. A body reacts once between two of its own decisions, and
## its next decision moves `turn_count` past this, so nothing has to reset it.
## Authority-only: only the authority draws a reaction, so it is not replicated.
var reacted_at_turn := -1
var _dodge_collision_mask_saved := 0
var _dodge_mask_dropped := false
var _dodge_roll_direction := Vector2.ZERO


## Movement calls this ahead of its move, allowing the frame a dodge closes on
## to restore actor collision and resolve any body overlap before sliding.
func pre_move_step() -> void:
	maybe_restore_dodge_collision()


func open_iframes() -> void:
	dodging = true
	_drop_dodge_collision()


func close_iframes() -> void:
	dodging = false


func is_iframe_active() -> bool:
	return dodging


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


## Costs this body exactly its next turn after the one it is resolving now, which
## is where a countered strike calls it: that strike's own commit is the first of
## the two turns counted here, the lost one the second. Counted on the body's own
## turns rather than on the run clock, which another body's beat can move past a
## tick deadline before this body decides again.
func stumble() -> void:
	stumbled_until_turn = _turns_elapsed() + 2


## A stumble still owed by a body the turn clock no longer commits (D-LADDER): the
## one lost action becomes `interval_ticks` of the run clock. A longer stagger
## stands. A no-op once nothing is owed, so asking again renews nothing.
func move_stumble_to_run_clock(interval_ticks: int) -> void:
	if _turns_elapsed() >= stumbled_until_turn:
		return
	stumbled_until_turn = 0
	owed_blow_until_turn = 0
	stagger_until_tick = maxi(stagger_until_tick, Arena.now_tick_of(self) + interval_ticks)


## In clock ticks, despite the `_ms` name. Reads the stagger deadline alone: a stumble
## counted in turns is not measured in ticks, so this stays 0 through one until
## `move_stumble_to_run_clock` converts it.
func stagger_remaining_ms() -> int:
	return maxi(0, stagger_until_tick - Arena.now_tick_of(self))


func is_staggered() -> bool:
	return stagger_remaining_ms() > 0 or _turns_elapsed() < stumbled_until_turn


## Whether a shock's delay is still running. It ends as the clock reaches the action
## it pushed back.
func is_shocked() -> bool:
	return Arena.now_tick_of(self) < shocked_until_tick


func is_blocking() -> bool:
	return blocking


## The turns this body has committed on the timeline clock. `Actor` holds the count.
func _turns_elapsed() -> int:
	return 0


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
