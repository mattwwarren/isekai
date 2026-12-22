class_name OpeningComponent
extends Node

## The openings a body holds on the attackers it has answered (RFC 0020 B3;
## D-OPENING is that RFC's proposal, not yet in `ARCHITECTURE.md`). A chosen dodge
## that avoids a blow, or a chosen block that parries one, opens that attacker:
## this body's next strike to reach it cannot be reacted to, and spends the
## opening. `Clash` is the one caller that records and spends.
##
## One opening per attacker. A second answer refreshes it and never stacks. It
## lapses in this body's own turns, by the `until_turn` convention of
## `StatModifiers`: the turn a dodge or block spends is counted before the blow it
## answers lands, so the next `OPENING_TURNS` decisions can use it.
##
## Keyed by instance id, not `actor_id`: an id such as `enemy:boss` repeats across
## floors. An entry counts only while its attacker is standing in the world.
##
## Authority only (D-AUTH), like `VerbMomentumComponent`: no RPC and no
## synchronizer property. The owning peer reads its openings from `StatusFeed`.
## No clock and no rng (D-WALL).

## Tunable; D-OPENING's starting value.
const OPENING_TURNS := 2

## attacker instance id -> the `turns_taken` of this body at which it lapses.
var _open: Dictionary = {}


## This body answered a blow of `attacker`'s by decision.
func record(attacker: Actor) -> void:
	if not _may_write():
		return
	for id: int in _open.keys():
		if _turns_left(id) < 1:
			_open.erase(id)
	_open[attacker.get_instance_id()] = _body().turns_taken + OPENING_TURNS


## Spends the opening on `attacker`. True only if there was a live one.
func spend(attacker: Actor) -> bool:
	if not _may_write():
		return false
	var id := attacker.get_instance_id()
	var was_open := _turns_left(id) > 0
	_open.erase(id)
	return was_open


## `{actor_id, turns_left}` for every live opening, oldest attacker first. A pure
## read.
func open_rows() -> Array:
	var rows: Array = []
	for id: int in _open:
		var left := _turns_left(id)
		if left > 0:
			rows.append({"actor_id": (instance_from_id(id) as Actor).actor_id, "turns_left": left})
	return rows


func reset() -> void:
	if _may_write():
		_open.clear()


func _body() -> Actor:
	return get_parent() as Actor


## Asked of the arena, not this node: a player body's children carry the owning
## peer's authority, as `VerbMomentumComponent.note_damage` notes. A body in no
## arena is a bare fixture and writes.
func _may_write() -> bool:
	var arena := Arena.containing(self)
	return arena == null or arena.is_multiplayer_authority()


## How many more of this body's turns the opening on `id` lasts; live only
## above 0. It is 0 when there is none or the attacker is dead or gone. A retired
## floor's bodies are queued for deletion while still alive.
func _turns_left(id: int) -> int:
	if not _open.has(id) or not is_instance_id_valid(id):
		return 0
	var attacker := instance_from_id(id) as Actor
	if attacker.is_queued_for_deletion() or not attacker.is_targetable():
		return 0
	return int(_open[id]) - _body().turns_taken
