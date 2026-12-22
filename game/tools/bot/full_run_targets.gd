class_name FullRunTargets
extends RefCounted

## The full-run bot's hostile queries over a live arena: the hostile standing in
## a room, the nearest one in strike range or anywhere, the one whose telegraph
## is about to land on the bot's body, and the ids of those in its fight reach
## (#1216). Stateless and static. Moved out
## of `FullRunBot` (#813), which sat near gdlint's `max-file-lines` ceiling;
## `arena` is the bot's arena and `actor` the body it drives.


static func hostile_in_room(arena: Arena, room_id: String) -> EnemySquare:
	var rect: Rect2 = arena.floor_state.room_rects.get(room_id, Rect2())
	for child in arena.actors.get_children():
		if not child is EnemySquare:
			continue
		var enemy := child as EnemySquare
		if enemy.is_targetable() and enemy.disposition_kind() == Actor.DISPOSITION_HOSTILE:
			if rect.has_point(enemy.global_position):
				return enemy
	return null


static func nearest_hostile_in_range(arena: Arena, actor: PlayerActor) -> EnemySquare:
	var nearest: EnemySquare = null
	var best := actor.verb_controller.verb_params.strike.range
	for child in arena.actors.get_children():
		if not child is EnemySquare:
			continue
		var enemy := child as EnemySquare
		if not enemy.is_targetable() or enemy.disposition_kind() != Actor.DISPOSITION_HOSTILE:
			continue
		var distance := actor.edge_distance_to(enemy)
		if distance <= best:
			best = distance
			nearest = enemy
	return nearest


static func nearest_hostile(arena: Arena, actor: PlayerActor) -> EnemySquare:
	var nearest: EnemySquare = null
	var best := INF
	for child in arena.actors.get_children():
		if not child is EnemySquare:
			continue
		var enemy := child as EnemySquare
		if not enemy.is_targetable() or enemy.disposition_kind() != Actor.DISPOSITION_HOSTILE:
			continue
		var distance := actor.global_position.distance_to(enemy.global_position)
		if distance < best:
			best = distance
			nearest = enemy
	return nearest


static func imminent_enemy(arena: Arena, actor: PlayerActor) -> EnemySquare:
	for child in arena.actors.get_children():
		if not child is EnemySquare:
			continue
		var enemy := child as EnemySquare
		if (
			enemy.is_targetable()
			and enemy.disposition_kind() == Actor.DISPOSITION_HOSTILE
			and enemy.is_telegraphing_at(actor)
			and enemy.telegraph_remaining_ms() <= FullRunBot.DODGE_LEAD_MS
		):
			return enemy
	return null


## Ids of the standing hostiles inside `actor`'s fight reach, the engine's own "in combat" test.
static func hostile_ids_in_reach(actor: Actor) -> Array[String]:
	var found: Array[String] = []
	var reach := TurnBasedCombat.reach_px(actor)
	for peer: Actor in actor.peers():
		if actor.is_opponent_of(peer) and actor.edge_distance_to(peer) <= reach:
			found.append(peer.actor_id)
	return found
