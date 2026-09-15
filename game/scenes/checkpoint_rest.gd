class_name CheckpointRest
extends Node

## What resting at a checkpoint costs and gives back (#143): the resting player
## comes back whole, and the floor's hostile roster is rebuilt from the document
## that described it.
##
## A plain child of `arena.tscn` reached as `arena.checkpoint_rest`, the same
## shape `GameOverFlow` and `FloorState` use. `Checkpoint.touch` decides *when* —
## only a second touch on a room already recorded is a rest — and this decides
## *what*.


func _arena() -> Arena:
	return get_parent() as Arena


## A rest at a checkpoint already recorded. The player is named rather than
## swept for, exactly as `Arena.warp_to`'s mover is and for the same reason:
## this runs on the authority, where every connected body is in reach, so one
## player's rest must not heal the session.
##
## The floor's clear flag, the run state and carried currency are deliberately
## untouched: a rest is not a floor ending, and a roster standing again is not a
## floor un-cleared.
func rest(player: PlayerActor) -> void:
	var arena := _arena()
	if arena == null or not arena.is_multiplayer_authority() or player == null:
		return
	player.hp = player.hp_max
	player.stamina_component.reset()
	player.last_rest_at_ms = Time.get_ticks_msec()
	_respawn_floor_hostiles(arena)
	(
		EventSink
		. submit_meditate(
			{
				"actor": player.actor_id,
				"floor": arena.floor_index,
				"t_ms": Time.get_ticks_msec(),
			}
		)
	)


## The floor's hostile roster, rebuilt from the document rather than repaired in
## place. Rebuilding is what makes a rest cost something: a hollow that fled
## half-dead into a corridor is a fresh full-strength hollow afterwards, not the
## same one topped up where it stood.
##
## Scoped to `doc["spawns"]` alone. The boss (`doc["boss"]`) and any miniboss
## (`doc["events"]`) are separate document fields, and a boss that stood back up
## every rest would make the floor's ending unreachable rather than harder.
func _respawn_floor_hostiles(arena: Arena) -> void:
	var doc := arena.floor_state.floor_doc
	if doc.is_empty():
		return
	var spawns: Array = doc.get("spawns", [])
	var entry_room_id := arena._entry_room_id(doc)
	var wanted: Array[Dictionary] = []
	var wanted_ids: Dictionary = {}
	for entry in spawns.size():
		var spawn: Dictionary = spawns[entry]
		if String(spawn["actor_kind"]) != Arena.HOSTILE_ACTOR_KIND:
			continue
		var room_id := String(spawn["room"])
		for index in int(spawn["count"]):
			var full_id := arena.spawn_actor_id(spawn, room_id, entry, index, true)
			wanted_ids[full_id] = true
			wanted.append({"spawn": spawn, "index": index, "actor_id": full_id})
	# Cleared before the new bodies stand, so a spawn id the rebuild is about to
	# reuse does not read as dead to `_dispatch_spawns` on the next descent.
	for id: String in wanted_ids.keys():
		arena.floor_state.clear_dead_spawn(arena.floor_index, id)
	_clear_standing(arena, wanted_ids)
	for body: Dictionary in wanted:
		var spawn: Dictionary = body["spawn"]
		var at := arena.spawn_position_for(spawn, int(body["index"]), entry_room_id)
		var enemy := arena.spawn_enemy(
			at, int(spawn["telegraph_tier"]), String(body["actor_id"]), String(spawn["archetype"])
		)
		arena._apply_spawn_toughness(enemy, spawn)


## Torn down before anything is placed, so the entry room's clear-candidate
## search is not steered around the very bodies being replaced. `queue_free`
## rather than `free`: a rest is driven from a physics callback, and freeing a
## body while the physics server is flushing queries is the error that idiom
## exists to avoid.
func _clear_standing(arena: Arena, wanted_ids: Dictionary) -> void:
	for child in arena.actors.get_children():
		if child is not EnemySquare:
			continue
		var actor := child as EnemySquare
		if not wanted_ids.has(actor.actor_id):
			continue
		actor.queue_free()
		arena.actors.remove_child(actor)
