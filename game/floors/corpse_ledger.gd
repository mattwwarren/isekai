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

## `actor_id` -> whether that player must leave and re-enter their own corpse's
## tile before `Body.touch()` will recover it, set by `mark_respawned` when a
## respawn lands overlapping the just-dropped body (#96) rather than a genuine
## walk back onto it. Cleared by `Body._on_body_exited` once the owner actually
## leaves. Absent (`false`) for an actor with no corpse to overlap, or one
## whose respawn landed clear of it.
var _must_leave_first: Dictionary = {}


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


## The next run starts with nothing left behind. The drawn bodies go with the floor
## they lie on.
func end_run() -> void:
	_bodies.clear()
	_must_leave_first.clear()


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


## Whether `actor_id` must leave and re-enter their own corpse's tile before
## `Body.touch()` will recover it. `false` (not gated) for an actor with no
## corpse pending, or whose last respawn landed clear of it.
func must_leave_first(actor_id: String) -> bool:
	return bool(_must_leave_first.get(actor_id, false))


## Called by `Body._on_body_exited` once the owner's own body actually leaves
## the corpse's tile, so the next walk back in is a genuine return rather than
## the respawn's own landing.
func clear_must_leave_first(actor_id: String) -> void:
	_must_leave_first[actor_id] = false


## Called by `GameOverFlow.respawn_after_death()` once a player is placed back alive,
## after `warp_to`/`place_at_entry` has already set their landing position —
## so this reads where they actually are, not where they died. Gates recovery
## only when the respawn itself lands overlapping the corpse this same player
## just dropped (#96): a distant checkpoint respawn never needs a leave/re-enter
## cycle, but a checkpoint-less death that respawns back onto the drop spot
## does, or the respawn's own teleport would recover the body for free.
func mark_respawned(player: PlayerActor) -> void:
	var entry: Dictionary = _bodies.get(player.actor_id, {})
	var overlapping := false
	if not entry.is_empty():
		var body_position: Vector2 = entry.get("position", Vector2.ZERO)
		var overlap_distance := (Arena.TILE_PX * 0.5) + player.half_extent()
		overlapping = player.global_position.distance_to(body_position) < overlap_distance
	_must_leave_first[player.actor_id] = overlapping
