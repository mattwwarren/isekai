class_name FloorSpawner
extends Node

## Turns a floor document's spawn entries into bodies, and mints the `actor_id`
## every one of them is known by.
##
## Every networked actor routes through the arena's `MultiplayerSpawner`, so a
## client's copy is built by the same replication path the authority used
## (D-JOIN). Only the authority spawns (D-AUTH); a client reaches the same node
## through replication, which is why each guarded entry point returns null
## there rather than building one.
##
## A plain child of `arena.tscn` reached as `arena.floor_spawner`, the same
## shape `FloorTransitions` and `FloorState` use. The arena still owns the floor
## load, the roster and the population; this owns only the act of standing a
## body up.

const PLAYER_SCENE := "res://scenes/player_actor.tscn"
const ENEMY_SCENE := "res://scenes/enemy_square.tscn"
const NPC_SCENE := "res://scenes/npc_square.tscn"
## The `kind` a spawn payload carries through `arena.spawner`: what `spawn_enemy`
## and `_spawn_npc` stamp and what `_spawn_networked_actor` matches. A local tag
## on this file's payload, not a contract vocabulary and not `HOSTILE_ACTOR_KIND`
## (the floor document's `actor_kind`). The value also becomes the node's name
## prefix, so it is not free to change.
const ENEMY_SPAWN_KIND := "enemy"
const NPC_SPAWN_KIND := "npc"
## A boss telegraphs one tier slower than its floor's hollows and stands half
## again as wide: the fight has to read as a different kind before it swings.
const BOSS_TIER_BONUS := 1
const BOSS_BODY_PX := 36.0
## The one `actor_kind` that becomes a fight. Spelled here rather than through
## `Actor.DISPOSITION_HOSTILE`: the two strings match today, but a spawn's kind
## and a body's disposition band are different contract vocabularies and one
## moving would not mean the other did.
const HOSTILE_ACTOR_KIND := "hostile"
## The one `actor_id` `_spawn_boss` ever uses. Spelled once so the dead-spawn
## record and the spawn that reads it cannot drift.
const BOSS_ACTOR_ID := "enemy:boss"
const MINIBOSS_ACTOR_PREFIX := "enemy:miniboss:"
## What `spawn_actor_id` puts in front of every hostile id and nothing else —
## the boss and any miniboss included, while every non-hostile body is
## `npc:`-prefixed. `FloorState` references this same constant rather than
## redefining it, so its roster-vs-persona split cannot drift from the id this
## mints. Built from `ENEMY_SPAWN_KIND` so the id's kind segment and the payload
## kind cannot drift.
const HOSTILE_ID_PREFIX := ENEMY_SPAWN_KIND + ":"
## The step candidates `Arena._first_clear_position` tries, in order, from any
## spawn origin when a body already stands there. The entry room keeps its
## neutral social spawns one tile off the arrival point so the player's first
## physics tick does not resolve an overlap and look like unsolicited movement.
## Beside-the-player candidates are tried first so a spawn stands where it is
## seen on arrival; the below-the-player candidates remain as fallback for when
## both sides are already taken (#153). Positions are decided on the authority
## and travel in the spawn payload.
const ENTRY_SPAWN_OFFSETS := [
	Vector2(-Arena.TILE_PX, 0.0),
	Vector2(Arena.TILE_PX, 0.0),
	Vector2(0.0, Arena.TILE_PX),
	Vector2(-Arena.TILE_PX, Arena.TILE_PX),
	Vector2(Arena.TILE_PX, Arena.TILE_PX),
	Vector2(0.0, Arena.TILE_PX * 2.0),
	Vector2(-Arena.TILE_PX * 2.0, Arena.TILE_PX),
	Vector2(Arena.TILE_PX * 2.0, Arena.TILE_PX),
	Vector2(-Arena.TILE_PX, Arena.TILE_PX * 2.0),
	Vector2(Arena.TILE_PX, Arena.TILE_PX * 2.0),
]


func _arena() -> Arena:
	return get_parent() as Arena


static func miniboss_actor_id(event_id: String) -> String:
	return "%s%s" % [MINIBOSS_ACTOR_PREFIX, event_id]


## A persona-backed body is named after its persona, and an anonymous one after
## where it stands. That is what lets the oracle map a death back to the persona
## it has to replace (C4) — nothing else on the wire carries the link. An
## anonymous body keeps the room/entry/index scheme, because it has no persona
## to be named after.
##
## Public because the dead-spawn record is keyed by these ids and a suite has to
## be able to name a body the build has not stood up yet — asking for the id
## rather than restating the composite's shape beside it.
func spawn_actor_id(
	spawn: Dictionary, room_id: String, entry: int, index: int, hostile: bool
) -> String:
	var arena := _arena()
	var persona_id: Variant = spawn.get("persona_id")
	if not hostile and persona_id != null and not String(persona_id).is_empty():
		return arena._npc_actor_id(String(persona_id))
	var kind := ENEMY_SPAWN_KIND if hostile else NPC_SPAWN_KIND
	return "%s:%s:%d:%d" % [kind, room_id, entry, index]


## Only the authority spawns. A client reaches the same node through
## replication, which is why this returns null there rather than building one.
func spawn_player(peer_id: int) -> Actor:
	var arena := _arena()
	if not arena.is_multiplayer_authority():
		return null
	var existing := arena.actor_for_peer(peer_id)
	if existing != null:
		return existing
	var player := arena.spawner.spawn(peer_id) as PlayerActor
	# The authority decides whether this body is owed its own starting skill before
	# the deferred run snapshot is sent. That makes a joining client render the
	# prompt from authoritative state rather than guessing from its launch mode.
	arena.run_state._arm_origin_for(player)
	# A peer can ask the server to spawn its body in the same frame the ENet
	# connection reports ready. Defer the optional build snapshot until the peer
	# has entered SceneMultiplayer's peer table; an RPC to that not-yet-known id
	# is rejected by Godot even though the spawn itself is valid.
	arena.call_deferred("_sync_run_state_to", player)
	return player


## `MultiplayerSpawner.spawn_function` receives either a peer id or a floor
## body payload on every peer, and the returned node is added under
## `spawn_path` by the spawner itself. Player payloads use the authority split
## below; floor bodies remain server-authoritative.
func _spawn_networked_actor(payload: Variant) -> Node:
	if payload is int:
		return _spawn_player_node(int(payload))
	if not payload is Dictionary:
		return null
	var spec := payload as Dictionary
	var kind := String(spec.get("kind", ""))
	var actor_id := String(spec.get("actor_id", ""))
	var actor: Actor = null
	match kind:
		ENEMY_SPAWN_KIND:
			var enemy := load(ENEMY_SCENE).instantiate() as EnemySquare
			enemy.actor_id = actor_id
			enemy.disposition = -1.0
			enemy.tier = int(spec.get("tier", 0))
			enemy.archetype = String(spec.get("archetype", ""))
			actor = enemy
		NPC_SPAWN_KIND:
			var npc := load(NPC_SCENE).instantiate() as NPCSquare
			npc.actor_id = actor_id
			var persona: Variant = spec.get("persona", {})
			var rumor_pool: Variant = spec.get("rumors", {})
			if persona is Dictionary and rumor_pool is Dictionary:
				npc.apply_persona(persona as Dictionary, rumor_pool as Dictionary)
			actor = npc
		_:
			return null
	actor.name = _network_actor_name(kind, actor_id)
	var position: Variant = spec.get("position", Vector2.ZERO)
	if position is Vector2:
		actor.position = position
	return actor


func _network_actor_name(kind: String, actor_id: String) -> String:
	var readable := actor_id.replace(":", "_").replace("/", "_")
	return "%s_%s" % [kind.capitalize(), readable] if not readable.is_empty() else kind.capitalize()


func _spawn_player_node(peer_id: int) -> PlayerActor:
	var player: PlayerActor = load(PLAYER_SCENE).instantiate()
	player.name = "Player%d" % peer_id
	player.actor_id = "player:%d" % peer_id
	player.owner_peer_id = peer_id
	# Two constraints hold this block's shape, and neither is visible from the
	# lines themselves:
	#
	# 1. `get_node(...)` by name, not `Actor`'s typed `verb_controller` /
	#    `@onready` accessors — the node has not entered the tree yet, so
	#    `_ready` has not run and every `@onready` var here is still null.
	#    "Simplifying" these to `player.verb_controller` null-crashes at spawn.
	# 2. The recursive `set_multiplayer_authority(peer_id)` must come *before*
	#    the per-node overrides below. It walks the whole subtree, so running it
	#    after would stomp both of them back to the owning peer.
	#
	# The synchronizer override is the same D-AUTH split as VerbController's: a
	# MultiplayerSynchronizer only pushes from whoever holds its own authority,
	# so the server-owned half of the body (hp, will, disposition,
	# height_layer, ManaComponent:current) needs a synchronizer that is
	# still the server's, or those fields silently stop replicating
	# server -> client.
	player.set_multiplayer_authority(peer_id)
	player.get_node("VerbController").set_multiplayer_authority(1)
	player.get_node("ServerStateSynchronizer").set_multiplayer_authority(1)
	return player


## What stands on a floor is the floor document's call now that B3 wires real
## ones; a bare arena still stays bare. `actor_id` is optional so a floor can
## name a body after the room it stands in — which is how a suite asks for one
## room's spawns without re-deriving the embedding to find them by position.
## `archetype` is optional too — a miniboss event carries none — and left
## empty falls back to the break banner's own "NPC" default.
func spawn_enemy(
	at: Vector2, tier: int = 0, actor_id: String = "", archetype: String = ""
) -> Actor:
	var arena := _arena()
	if not arena.is_multiplayer_authority():
		return null
	return (
		(
			arena
			. spawner
			. spawn(
				{
					"kind": ENEMY_SPAWN_KIND,
					"actor_id": _resolve_actor_id("enemy:hollow", actor_id),
					"position": at,
					"tier": tier,
					"archetype": archetype,
				}
			)
		)
		as Actor
	)


## A body that is not a fight. An empty persona is legal — the schema lets
## `actor_kind` and `persona_id` vary independently — and leaves `Actor`'s own
## defaults in place rather than dropping the spawn, which would silently
## under-populate a floor the document legitimately described.
func _spawn_npc(
	at: Vector2, persona: Dictionary = {}, actor_id: String = "", rumor_pool: Dictionary = {}
) -> Actor:
	var arena := _arena()
	if not arena.is_multiplayer_authority():
		return null
	return (
		(
			arena
			. spawner
			. spawn(
				{
					"kind": NPC_SPAWN_KIND,
					"actor_id": _resolve_actor_id("npc:anonymous", actor_id),
					"position": at,
					"persona": persona.duplicate(true),
					"rumors": rumor_pool.duplicate(true),
				}
			)
		)
		as Actor
	)


## A caller's own id, or one numbered off the arena's current population. The
## count is read at spawn time and never re-derived, so two bodies of a kind
## added back to back cannot land on the same name.
func _resolve_actor_id(default_prefix: String, actor_id: String) -> String:
	var arena := _arena()
	if not actor_id.is_empty():
		return actor_id
	return "%s-%d" % [default_prefix, arena.actors.get_child_count()]


## The floor's own ending: an `EnemySquare` a tier above the hollows around it,
## carrying the document's own pools rather than the scene's defaults, on a
## body half again as wide.
func _spawn_boss(at: Vector2, boss: Dictionary) -> Actor:
	var arena := _arena()
	# The same rule the hollows get: a boss already put down does not stand back
	# up because the player walked past on the way somewhere else.
	if arena.floor_state.is_spawn_dead(arena.floor_index, BOSS_ACTOR_ID):
		return null
	var enemy := spawn_enemy(
		at, int(boss["telegraph_tier"]) + BOSS_TIER_BONUS, BOSS_ACTOR_ID, String(boss["archetype"])
	)
	if enemy == null:
		return null
	enemy.hp_max = float(boss["hp_max"])
	enemy.hp = enemy.hp_max
	enemy.will_max = float(boss["will_max"])
	enemy.will = enemy.will_max
	# Its own stat block, the hostile's rule (RFC 0012 B3).
	ActorAttributes.apply_spawn_block(enemy, boss)
	(enemy as EnemySquare).resize_body(BOSS_BODY_PX)
	return enemy
