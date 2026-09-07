class_name CorpseLedger
extends Node

## What every death left behind (D-DEATH), kept off `Arena` so the arena is left
## with the simulation. A plain child node of `arena.tscn` like `FloorLoader`.
##
## The node a body is drawn as belongs to the floor it fell on and dies with it;
## the record here is what survives the descent and remounts the node when that
## floor is built again. Keyed by the `actor_id` of the player who died -- never
## a single shared slot (#17 cycle 3 MUST_FIX). Keying by `actor_id` is what
## stops one player's death from freeing (and its currency from crediting to) a
## different player's still-unrecovered body.

## `actor_id` -> `{currency, floor_index, position, node}`.
var _bodies: Dictionary = {}

## `actor_id` -> tick at which that player's most recent respawn placed them,
## so `Body.touch()` can refuse a contact that is really just the respawn's
## own teleport landing on the just-dropped corpse (#85) rather than a
## genuine walk back onto it. Absent (-1) until that player's first respawn.
var _respawned_at_tick: Dictionary = {}

## Ticks once per physics frame on the authority — advanced only by
## `Arena._physics_process()` calling `advance_tick()`, not by a
## `CorpseLedger._physics_process()` of its own, so the ordering between an
## advance and a same-tick `mark_respawned()` call can never depend on
## Godot's sibling-node processing order between `Arena` and this node
## (#85). Deterministic under gdUnit4's headless runner by construction,
## not `Engine.get_physics_frames()`.
var _tick: int = 0


## The corpse `actor_id` left behind, currently recoverable, or null -- either
## because that player has no pending body, or because someone else's touch
## already recovered it.
func recoverable_body(actor_id: String) -> Body:
	var node: Variant = (_bodies.get(actor_id, {}) as Dictionary).get("node")
	return node if node is Body and is_instance_valid(node) else null


## Walking back to what you dropped. The whole point of the corpse is that the
## walk is the risk, so recovery is unconditional once the player reaches it --
## but only the player it belongs to: `body` must be the one keyed to `player`'s
## own `actor_id`, or this is a no-op rather than a theft (#17 cycle 3 MUST_FIX).
func recover_body(player: PlayerActor, body: Body) -> bool:
	if not is_multiplayer_authority():
		return false
	if player == null or body == null or body != recoverable_body(player.actor_id):
		return false
	player.carried_currency += body.currency
	free_body(player.actor_id)
	return true


## A new death only ever replaces *that same player's* prior body -- another
## dying player must never free this one's still-unrecovered corpse.
func drop_body(
	actor_id: String, currency: int, floor_index: int, position: Vector2, floor_root: Node2D
) -> void:
	free_body(actor_id)
	_bodies[actor_id] = {
		"currency": currency,
		"floor_index": floor_index,
		"position": position,
		"node": null,
	}
	_mount_body(actor_id, floor_root, floor_index)


## Rebuilds every recoverable body's node on the floor it fell on. Called from
## `Arena.build_floor`, which is what makes each body survive the descent that
## tore its own floor down — the node is the floor's, the record is the ledger's.
func mount_all(floor_root: Node2D, floor_index: int) -> void:
	for actor_id: String in _bodies.keys():
		_mount_body(actor_id, floor_root, floor_index)


func free_body(actor_id: String) -> void:
	var entry: Dictionary = _bodies.get(actor_id, {})
	var node: Variant = entry.get("node")
	if node is Body and is_instance_valid(node):
		(node as Body).queue_free()
	_bodies.erase(actor_id)


func _mount_body(actor_id: String, floor_root: Node2D, floor_index: int) -> void:
	var entry: Dictionary = _bodies.get(actor_id, {})
	if entry.is_empty() or floor_root == null or int(entry["floor_index"]) != floor_index:
		return
	var body := Body.new()
	body.name = "Body:%s" % actor_id
	body.currency = int(entry["currency"])
	body.owner_actor_id = actor_id
	floor_root.add_child(body)
	body.global_position = entry["position"]
	entry["node"] = body
	_bodies[actor_id] = entry


## The tick every `Body.touch()` call compares its toucher's
## `respawned_at_tick()` against.
func tick() -> int:
	return _tick


## Called once per physics frame by `Arena._physics_process()`, ahead of its
## own death-delay check, so a respawn recorded in the same tick this
## advances always sees the post-increment value.
func advance_tick() -> void:
	_tick += 1


## The tick `actor_id` last respawned on, or -1 if it never has.
func respawned_at_tick(actor_id: String) -> int:
	return int(_respawned_at_tick.get(actor_id, -1))


## Called by `Arena.respawn_after_death()` the instant a player is placed
## back alive, so `Body.touch()`'s gate has a stamp: recovery is only safe
## once `tick() > respawned_at_tick(actor_id)` — at least one physics frame
## after this call's own tick.
func mark_respawned(actor_id: String) -> void:
	_respawned_at_tick[actor_id] = _tick
