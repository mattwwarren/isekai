class_name TimelineClock
extends RefCounted

## D-CLOCK's queue: which hostile actions fall due before a tick, in clock order,
## with exact ties broken by a seeded key so a replay of the same run seed lands
## them in the same order. `TurnBasedCombat` owns one and the run-scoped
## `current_tick`; this class holds only what one fight needs.

## One action's interval at speed 1.0, converted once from the shipped 700 ms turn
## (RFC 0009, D-COOLDOWN's conversion).
const BASE_INTERVAL_TICKS := 700

## The longest one action may take. A tiny positive speed would otherwise divide
## into a float `roundi` cannot hold.
const MAX_INTERVAL_TICKS := 1 << 40

## actor_id -> seeded tie key, drawn the first time a body is ordered in a fight.
## Keyed by id rather than by body so a freed body never leaves a stale entry.
var _tie_keys: Dictionary = {}


## One action's length in ticks, never below 1: a body faster than 700 would
## otherwise round to a zero-tick interval and the due-action loop would never
## advance. A speed that bypassed `Actor.speed`'s guard reads as the base interval.
static func interval(body: Actor) -> int:
	if not is_finite(body.speed) or body.speed <= 0.0:
		return BASE_INTERVAL_TICKS
	var ticks := minf(float(BASE_INTERVAL_TICKS) / body.speed, float(MAX_INTERVAL_TICKS))
	return clampi(roundi(ticks), 1, MAX_INTERVAL_TICKS)


## Every action due in `[not_before, before_tick)`, ascending by due tick then
## tie key — a fast body appears once per action. A body whose `next_at` fell
## behind `not_before` is due at `not_before`: the beats it missed while it could
## not act are gone, not banked. Reads each body's schedule without moving it;
## `advance` commits an action once it actually lands.
func due_action_plan(
	hostiles: Array[EnemySquare], not_before: int, before_tick: int, tie_key_source: RunState
) -> Array[EnemySquare]:
	var plan: Array[EnemySquare] = []
	for entry: Array in _due_entries(hostiles, not_before, before_tick, tie_key_source):
		plan.append(entry[3])
	return plan


## The same due actions as `due_action_plan`, folded into horde entries
## (D-GROUP) for the turn strip. Never what resolution reads.
func due_action_grouped(
	hostiles: Array[EnemySquare], not_before: int, before_tick: int, tie_key_source: RunState
) -> Array[HordeGroupAction]:
	return HordeGrouping.fold(_due_entries(hostiles, not_before, before_tick, tie_key_source))


## Reschedules `body` one interval past the tick it acted at, and returns that
## tick. `not_before` floors a body that fell behind, as `due_action_plan` does.
## Also the one place a body's own turn count moves (`Actor.turns_taken`), so the
## one place its timed modifiers come due (`StatModifiers.expire_due`, RFC 0012
## B6): a modifier ends on the body's own turns, whatever anyone else did.
func advance(body: Actor, not_before: int = 0) -> int:
	var acted_at := maxi(body.next_at, not_before)
	body.next_at = acted_at + interval(body)
	body.turns_taken += 1
	if not body.stat_modifiers.is_empty():
		RegenTick.apply(body)
		StatModifiers.expire_due(body)
	return acted_at


func tie_key(body: Actor, tie_key_source: RunState) -> int:
	if not _tie_keys.has(body.actor_id):
		_tie_keys[body.actor_id] = tie_key_source.rng_for("clock:%s" % body.actor_id).randi()
	return int(_tie_keys[body.actor_id])


## Forgets the fight's tie keys. Never touches a body's `next_at` or the run's
## `current_tick`: the clock outlives every fight (D-CLOCK).
func reset() -> void:
	_tie_keys.clear()


## `[at, tie key, actor id, body]` for every due action, sorted into clock order.
func _due_entries(
	hostiles: Array[EnemySquare], not_before: int, before_tick: int, tie_key_source: RunState
) -> Array:
	var due: Array = []
	for hostile: EnemySquare in hostiles:
		var key := tie_key(hostile, tie_key_source)
		var at := maxi(hostile.next_at, not_before)
		while at < before_tick:
			due.append([at, key, hostile.actor_id, hostile])
			at += interval(hostile)
	due.sort_custom(_due_first)
	return due


func _due_first(left: Array, right: Array) -> bool:
	for index: int in 3:
		if left[index] != right[index]:
			return left[index] < right[index]
	return false
