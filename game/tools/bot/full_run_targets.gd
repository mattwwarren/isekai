class_name FullRunTargets
extends RefCounted

## The full-run bot's hostile queries over a live arena: the hostile standing in
## a room, the nearest one in strike range or anywhere, the one whose telegraph
## is about to land on the bot's body, the ids of those in its fight reach
## (#1216), and what its opt-in defence reads (#1282). Stateless and static. Moved out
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


## Whether a hostile's tell lands on `actor` right after its next decision (D-TURN). Not
## `imminent_enemy`: the turn clock holds a hostile's wind-up still, so its remaining
## milliseconds never run down and only the pending attack says a blow is coming.
static func pending_tell(arena: Arena, actor: PlayerActor) -> bool:
	for child in arena.actors.get_children():
		if not child is EnemySquare:
			continue
		var enemy := child as EnemySquare
		if (
			enemy.is_targetable()
			and enemy.disposition_kind() == Actor.DISPOSITION_HOSTILE
			and enemy.has_pending_turn_attack()
			and enemy.is_telegraphing_at(actor)
		):
			return true
	return false


## The hostile in strike range `actor` has held an opening on longest, or null.
## `open_rows` has already left out the dead and the gone.
static func open_hostile_in_reach(arena: Arena, actor: PlayerActor) -> EnemySquare:
	var reach := actor.verb_controller.verb_params.strike.range
	for row: Dictionary in actor.opening_component.open_rows():
		var enemy := arena.actor_for_id(row["actor_id"]) as EnemySquare
		if (
			enemy != null
			and enemy.disposition_kind() == Actor.DISPOSITION_HOSTILE
			and actor.edge_distance_to(enemy) <= reach
		):
			return enemy
	return null


## Whether `verb` would do its job for `actor` now: off cooldown, on its feet, and paid
## for. A block has to afford the parry it turns into, and a strike on an opening is taken
## whatever the pool holds, as the bot's other strikes are.
static func can_answer(actor: PlayerActor, verb: String) -> bool:
	var controller := actor.verb_controller
	if controller.cooldown_remaining_turns(verb) > 0 or actor.is_staggered():
		return false
	match verb:
		VerbParams.DODGE:
			return actor.body_component.can_spend(controller.modified_spec(verb).cost)
		VerbParams.BLOCK:
			return controller.can_afford_parry()
	return true


## Ids of the standing hostiles inside `actor`'s fight reach, the engine's own "in combat" test.
static func hostile_ids_in_reach(actor: Actor) -> Array[String]:
	var found: Array[String] = []
	var reach := TurnBasedCombat.reach_px(actor)
	for peer: Actor in actor.peers():
		if actor.is_opponent_of(peer) and actor.edge_distance_to(peer) <= reach:
			found.append(peer.actor_id)
	return found
