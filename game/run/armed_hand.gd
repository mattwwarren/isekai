class_name ArmedHand
extends RefCounted

## Which of a body's held skills are armed, and in what order (RFC 0016 B1,
## proposal D-ARMED and D-ARMCAP, not yet in ARCHITECTURE.md). Only an armed
## skill fires; the order decides who is paid first when mana is short. The
## authority stores each body's list on `RunState.armed_hands`
## (`actor_id -> Array` of skill ids in armed order), which owns the run snapshot,
## so a joining peer reads every hand from the same sync as every other per-body
## run dictionary (D-JOIN, D-BODY). This holds only the rules, like `RunSlots`,
## and is static: every entry point takes the dictionary it reads or writes.
##
## How many may be armed is `ArmedCap.for_level`, a curve on run level. That
## count is never called a slot: the word stays D-KEEP's.
##
## Absent means no hand: the body fires every skill it holds, in ledger order, as
## before B1. Only `FloorSpawner.spawn_player` forms a hand (R2), so the boss and
## bare test fixtures keep firing everything. A hand is an Array, possibly empty.

## Refusal codes for a whole-list request (RFC 0016 B2). Machine codes; the
## player-facing text is `RunArmed.refusal_text`.
const REFUSE_NO_HAND := "no_hand"
const REFUSE_OVER_CAP := "over_cap"
const REFUSE_NOT_HELD := "not_held"
const REFUSE_DUPLICATE := "duplicate"


static func has_hand(by_actor: Dictionary, actor_id: String) -> bool:
	return by_actor.get(actor_id) is Array


## `actor_id`'s armed ids in armed order, as a copy, so a reader can never write
## the stored list. Empty when the body has no hand.
static func ids_for(by_actor: Dictionary, actor_id: String) -> Array:
	if not has_hand(by_actor, actor_id):
		return []
	return (by_actor[actor_id] as Array).duplicate()


static func is_armed(by_actor: Dictionary, actor_id: String, skill_id: String) -> bool:
	return has_hand(by_actor, actor_id) and (by_actor[actor_id] as Array).has(skill_id)


## Forms `actor_id`'s hand once, from the skills it already holds (R3): the first
## `ArmedCap.for_level(level)` in ledger order are armed and the rest are held
## unarmed. A body holding nothing gets an empty hand. Returns false, changing
## nothing, when the body already has one.
static func seed_carried(by_actor: Dictionary, actor_id: String, held: Array, level: int) -> bool:
	if has_hand(by_actor, actor_id):
		return false
	by_actor[actor_id] = _held_ids(held).slice(0, ArmedCap.for_level(level))
	return true


## Why `requested` cannot be `actor_id`'s whole armed list, or "" when it can. In
## order: a body with no hand; more ids than `ArmedCap.for_level(level)`; a
## non-String or an id the body does not hold; a repeated id. Changes nothing.
static func refusal(
	by_actor: Dictionary, actor_id: String, held: Array, level: int, requested: Array
) -> String:
	if not has_hand(by_actor, actor_id):
		return REFUSE_NO_HAND
	if requested.size() > ArmedCap.for_level(level):
		return REFUSE_OVER_CAP
	var held_ids := _held_ids(held)
	var seen: Array = []
	for skill_id: Variant in requested:
		if not skill_id is String or not held_ids.has(skill_id):
			return REFUSE_NOT_HELD
		if seen.has(skill_id):
			return REFUSE_DUPLICATE
		seen.append(skill_id)
	return ""


## Stores `requested` as `actor_id`'s armed list, in the order given, when
## `refusal` passes. Returns the refusal code otherwise, changing nothing. The
## stored list is a copy, so the caller's array is never aliased.
static func replace(
	by_actor: Dictionary, actor_id: String, held: Array, level: int, requested: Array
) -> String:
	var reason := refusal(by_actor, actor_id, held, level, requested)
	if reason.is_empty():
		by_actor[actor_id] = requested.duplicate()
	return reason


## A new grant of `skill_id`, with `held` the body's ledger after it. In order:
## a body with no hand stays without one; ids no longer held are pruned; an id
## already armed keeps its place; otherwise the id is appended while the hand is
## under the cap, and held unarmed at it. Pruning comes first, so an id the ledger
## dropped with no signal never holds room a new grant needs. Returns whether the
## list changed.
static func arm_on_grant(
	by_actor: Dictionary, actor_id: String, held: Array, skill_id: String, level: int
) -> bool:
	if not has_hand(by_actor, actor_id):
		return false
	var changed := prune(by_actor, actor_id, held)
	var armed: Array = by_actor[actor_id]
	if armed.has(skill_id):
		return changed
	if armed.size() >= ArmedCap.for_level(level):
		return changed
	armed.append(skill_id)
	return true


## Drops every armed id `held` no longer carries, keeping the rest in order.
## Creates nothing for a body with no hand. Returns whether the list changed.
static func prune(by_actor: Dictionary, actor_id: String, held: Array) -> bool:
	if not has_hand(by_actor, actor_id):
		return false
	var held_ids := _held_ids(held)
	var armed: Array = by_actor[actor_id]
	var kept := armed.filter(func(skill_id: Variant) -> bool: return held_ids.has(skill_id))
	if kept.size() == armed.size():
		return false
	by_actor[actor_id] = kept
	return true


static func forget(by_actor: Dictionary, actor_id: String) -> void:
	by_actor.erase(actor_id)


## `held`'s entries in `armed_ids` order, dropping any held skill outside it and
## any armed id no longer held. A null `armed_ids` is a body with no hand, so
## `held` comes back unchanged.
static func ordered(held: Array, armed_ids: Variant) -> Array:
	if armed_ids == null:
		return held
	var out: Array = []
	for skill_id: Variant in armed_ids as Array:
		for skill: Dictionary in held:
			if str(skill["id"]) == str(skill_id):
				out.append(skill)
				break
	return out


## `actor`'s armed ids, read from its arena's run, or null when it has none: no
## arena, no run, or no hand for the body. Null-guarded the way
## `VerbController._red_rng` reaches the run.
static func armed_ids_for(actor: Actor) -> Variant:
	var arena := Arena.containing(actor)
	if arena == null or arena.run_state == null:
		return null
	if not has_hand(arena.run_state.armed_hands, actor.actor_id):
		return null
	return ids_for(arena.run_state.armed_hands, actor.actor_id)


## The held skills that may fire for `actor`, in the order they are tried:
## armed ones in armed order, or every one in ledger order for a body with no
## hand. An empty `held` skips the arena walk.
static func fireable(actor: Actor, held: Array) -> Array:
	if held.is_empty():
		return held
	return ordered(held, armed_ids_for(actor))


static func _held_ids(held: Array) -> Array:
	var ids: Array = []
	for skill: Dictionary in held:
		ids.append(str(skill["id"]))
	return ids
