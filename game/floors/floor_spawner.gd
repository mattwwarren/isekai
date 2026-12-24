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
## load and the triggers; this owns standing a floor's roster up: dispatching a
## document's spawns, placing each body clear of the others, and standing up the
## personas a refreshed document has gained.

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
## Where an enemy's payload holds the `ContractFloorChecks.POINT_KEYS` its spawn had.
const POINT_FIELDS_KEY := "point_fields"
const NPC_ID_PREFIX := NPC_SPAWN_KIND + ":"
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
## What `_spawn_player_node` puts in front of a peer id. Mirrors the oracle's
## `social.PLAYER_ACTOR_PREFIX`; `EffectInterpreter.may_apply_skills` reads it, so
## the id this mints and the id the skill gate accepts cannot drift (#922).
const PLAYER_ACTOR_PREFIX := LocalRecord._PLAYER_PREFIX
const MINIBOSS_ACTOR_PREFIX := "enemy:miniboss:"
## What `spawn_actor_id` puts in front of every hostile id and nothing else —
## the boss and any miniboss included, while every non-hostile body is
## `npc:`-prefixed. `FloorState` references this same constant rather than
## redefining it, so its roster-vs-persona split cannot drift from the id this
## mints. Built from `ENEMY_SPAWN_KIND` so the id's kind segment and the payload
## kind cannot drift.
const HOSTILE_ID_PREFIX := ENEMY_SPAWN_KIND + ":"
## The step candidates `FloorSpawner._first_clear_position` tries, in order, from any
## spawn or landing origin when a body already stands there (`landing_position`
## uses the same table for warps, respawns and ascents). The entry room keeps its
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
	var persona_id: Variant = spawn.get("persona_id")
	if not hostile and persona_id != null and not String(persona_id).is_empty():
		return _npc_actor_id(String(persona_id))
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
	# Its hand is formed here and only here (RFC 0016 B1): from what it carries
	# into the run, so a body without one is never a spawned player.
	arena.run_state._seed_armed_for(player)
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
			_apply_point_fields(enemy, spec.get(POINT_FIELDS_KEY, {}))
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


## A spawn's rank and the rest, as written (RFC 0021 B1): `spends` raises nothing, and
## `speed` stands without a rank (D-SPEED). An absent field leaves the body's default.
func _apply_point_fields(enemy: EnemySquare, fields: Dictionary) -> void:
	enemy.rank = String(fields.get("rank", ""))
	enemy.encounter = String(fields.get("encounter", ""))
	enemy.spends.assign(fields.get("spends", []))
	enemy.unique_name = String(fields.get("name", ""))
	enemy.persona_name = enemy.unique_name
	if fields.has("speed"):
		enemy.speed = float(fields["speed"])


func _network_actor_name(kind: String, actor_id: String) -> String:
	var readable := actor_id.replace(":", "_").replace("/", "_")
	return "%s_%s" % [kind.capitalize(), readable] if not readable.is_empty() else kind.capitalize()


func _spawn_player_node(peer_id: int) -> PlayerActor:
	var player: PlayerActor = load(PLAYER_SCENE).instantiate()
	player.name = "Player%d" % peer_id
	player.actor_id = PLAYER_ACTOR_PREFIX + str(peer_id)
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
## empty falls back to the break banner's own "NPC" default. `point_fields` holds
## whichever `ContractFloorChecks.POINT_KEYS` the spawn carries; a boss and a miniboss
## have none.
func spawn_enemy(
	at: Vector2,
	tier: int = 0,
	actor_id: String = "",
	archetype: String = "",
	point_fields: Dictionary = {}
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
					POINT_FIELDS_KEY: point_fields.duplicate(true),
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


## Hostiles become `EnemySquare`s and everything else an `NPCSquare`; `count` is
## per entry, not per floor, so a document that asks for two bodies gets two.
## Non-entry bodies stand in a row centred on their room a tile apart, and step
## to the first clear spot when another body already stands there (#611). Entry
## bodies use the safe candidate row so they cannot overlap the arriving player.
## Positions are decided here, on the authority, from the document, the
## dead-spawn record and the bodies already placed, and travel in the spawn
## payload, which is how peers agree.
##
## Placement itself is `spawn_position_for`'s. A re-entered floor rebuilds
## through this same path; a dead spawn stays down (D-CLEANSE), so nothing is
## stood back up beside it.
func _dispatch_spawns(doc: Dictionary) -> void:
	var arena := _arena()
	var personas := _by_id(doc["personas"])
	var rumor_pool := _by_id(doc.get("rumors", []))
	var spawns: Array = doc["spawns"]
	var entry_room_id := _entry_room_id(doc)
	for entry in spawns.size():
		var spawn: Dictionary = spawns[entry]
		var room_id := String(spawn["room"])
		for index in int(spawn["count"]):
			var hostile := String(spawn["actor_kind"]) == FloorSpawner.HOSTILE_ACTOR_KIND
			var full_id := spawn_actor_id(spawn, room_id, entry, index, hostile)
			# What was killed here stays killed. The floor document is the same
			# on every descent, so without this the walk back down would be the
			# same fight again.
			if arena.floor_state.is_spawn_dead(arena.floor_index, full_id):
				continue
			# A wanderer is stood by `WandererRoster` alone, and only on a cleansed
			# floor (RFC 0019 B2).
			if not hostile and WandererRoster.is_wanderer(personas.get(spawn["persona_id"], {})):
				continue
			var at := _spawn_position_for(spawn, index, entry_room_id, full_id)
			if hostile:
				var enemy := spawn_enemy(
					at,
					int(spawn["telegraph_tier"]),
					full_id,
					String(spawn["archetype"]),
					_point_fields_of(spawn)
				)
				arena._apply_spawn_toughness(enemy, spawn)
				continue
			_spawn_npc(at, personas.get(spawn["persona_id"], {}), full_id, rumor_pool)


func _point_fields_of(spawn: Dictionary) -> Dictionary:
	var fields := {}
	for key: String in ContractFloorChecks.POINT_KEYS:
		if spawn.has(key):
			fields[key] = spawn[key]
	return fields


func _spawn_miniboss(at: Vector2, event: Dictionary) -> Actor:
	var arena := _arena()
	var event_id := String(event.get("id", ""))
	var actor_id := FloorSpawner.miniboss_actor_id(event_id)
	if arena.floor_state.is_spawn_dead(arena.floor_index, actor_id):
		return null
	var room_id := String(event.get("room", ""))
	var enemy := spawn_enemy(
		_first_clear_position(at + Vector2(52.0, 0.0), room_id, true, actor_id),
		mini(arena.floor_index / 3 + 1, 6),
		actor_id,
		ContractVocabulary.BRAVEST_ARCHETYPE
	)
	if enemy == null:
		return null
	enemy.persona_name = String(event.get("name", ""))
	enemy.hp_max = 80.0 + arena.floor_index * 20.0
	enemy.hp = enemy.hp_max
	enemy.will_max = float(event.get("will_max", 60.0 + arena.floor_index * 10.0))
	enemy.will = enemy.will_max
	(enemy as EnemySquare).resize_body(30.0)
	return enemy


## The floor's personas or its rumor pool, keyed for the id -> object resolution
## `NPCSquare` does when a persona is applied (R4). One function for both,
## because both are a list of objects with an `id` and nothing about the keying
## differs.
func _by_id(entries: Array) -> Dictionary:
	var by_id: Dictionary = {}
	for entry: Dictionary in entries:
		by_id[entry["id"]] = entry
	return by_id


## The one place that mints a persona-backed NPC's `actor_id`, so a change to
## the composite's shape cannot land in `FloorSpawner.spawn_actor_id` without
## also landing in `apply_refresh` — both key off this exact string when
## matching against `_dispatch_spawns`-minted bodies and the oracle's own
## death/teaching lookups.
func _npc_actor_id(persona_id: String) -> String:
	return "%s%s" % [NPC_ID_PREFIX, persona_id]


## Stands up the personas a refreshed document has gained, and nothing else.
##
## Deliberately not a rebuild: `build_floor` tears down every body on the floor,
## which mid-fight would be far worse than a stale roster. A persona already
## spawned is skipped, and one already killed stays dead — the same
## `FloorState` dead-spawn record that survives a descent.
func apply_refresh(doc: Dictionary) -> void:
	var arena := _arena()
	if not arena.is_multiplayer_authority() or int(doc["floor"]) != arena.floor_index:
		return
	var personas := _by_id(doc["personas"])
	var rumor_pool := _by_id(doc.get("rumors", []))
	var standing := _spawned_npc_ids()
	var spawns: Array = doc["spawns"]
	for entry in spawns.size():
		var spawn: Dictionary = spawns[entry]
		var persona_id: Variant = spawn.get("persona_id")
		if persona_id == null or String(spawn["actor_kind"]) == FloorSpawner.HOSTILE_ACTOR_KIND:
			continue
		var full_id := _npc_actor_id(String(persona_id))
		if standing.has(full_id) or arena.floor_state.is_spawn_dead(arena.floor_index, full_id):
			continue
		# The roster registers a refreshed wanderer and stands it when its floor is
		# cleansed (RFC 0019 B2); a refresh never stands one up here.
		if WandererRoster.is_wanderer(personas.get(persona_id, {})):
			continue
		var center: Vector2 = arena.floor_state.room_centers.get(
			String(spawn["room"]), Vector2.ZERO
		)
		var room_id := String(spawn["room"])
		_spawn_npc(
			_spawn_position_for_room(room_id, center, full_id, true),
			personas.get(persona_id, {}),
			full_id,
			rumor_pool
		)


func _entry_room_id(doc: Dictionary) -> String:
	for room: Dictionary in doc.get("rooms", []):
		if String(room.get("kind", "")) == FloorState.ENTRY_ROOM_KIND:
			return String(room["id"])
	return ""


## Where one body of a spawn entry stands. `entry_room_id` is a caller-hoisted
## argument rather than a re-derive-per-call: `_dispatch_spawns` calls this once
## per body in a loop, and `_entry_room_id` is an O(rooms) scan over the floor
## document.
func _spawn_position_for(
	spawn: Dictionary, index: int, entry_room_id: String, actor_id: String
) -> Vector2:
	var arena := _arena()
	var room_id := String(spawn["room"])
	var center: Vector2 = arena.floor_state.room_centers.get(room_id, Vector2.ZERO)
	if room_id == entry_room_id:
		return _spawn_position_for_room(room_id, center, actor_id)
	var count := int(spawn["count"])
	var row_position := center + Vector2((index - (count - 1) / 2.0) * Arena.TILE_PX, 0.0)
	return _first_clear_position(row_position, room_id, true, actor_id)


## A room's stand-point for a body that has no row of its own. The entry room is
## a safe-room concern rather than the generic centred row: the player arrives at
## the centre, and CharacterBody2D collision resolution moves an overlapping
## player even when its input and velocity are both zero, so entry candidates
## stay tile-spaced from the player and from one another. Elsewhere the centre is
## the answer, unless `avoid_standing_bodies` asks for the first clear spot from
## it. The boss leaves it false: it stands at its room's centre by design.
func _spawn_position_for_room(
	room_id: String, center: Vector2, actor_id := "", avoid_standing_bodies := false
) -> Vector2:
	var arena := _arena()
	var entry_room_id := _entry_room_id(arena.floor_state.floor_doc)
	if room_id == entry_room_id:
		return _first_clear_position(center, room_id, false, actor_id)
	if avoid_standing_bodies:
		return _first_clear_position(center, room_id, true, actor_id)
	return center


## The #153 rule, as a predicate: no body stands within a tile of `spot`, and
## neither does a floor trigger. A body generated onto the stairs down stands on
## the way out of the floor, and one generated onto the checkpoint is where a
## warp or a respawn puts a player, which leaves the two merged.
func _is_spot_clear(spot: Vector2) -> bool:
	return _is_free_of_bodies(spot) and _is_free_of_triggers(spot)


## No body but `ignore` stands within a tile of `spot`. `ignore` is the body
## being put down, which a landing must not count as standing in its own way.
func _is_free_of_bodies(spot: Vector2, ignore: Actor = null) -> bool:
	var arena := _arena()
	for child in arena.actors.get_children():
		if child == ignore or not child is Actor:
			continue
		if (child as Actor).global_position.distance_to(spot) < Arena.TILE_PX:
			return false
	return true


## No floor trigger stands within a tile of `spot`, read off
## `FloorState.trigger_points`, the same definition the trigger nodes are placed
## from.
func _is_free_of_triggers(spot: Vector2) -> bool:
	for point: Vector2 in _arena().floor_state.trigger_points():
		if point.distance_to(spot) < Arena.TILE_PX:
			return false
	return true


## Where `body` is put down when it lands at `origin` (a warp or respawn on the
## checkpoint, an ascent beside the stairs down). It is `origin` itself unless
## another body stands within a tile of it, and then the first clear candidate
## around it. Triggers are not avoided here: a warp is meant to land on its
## checkpoint. Only other bodies are, because two bodies put down on one point
## cannot step apart: `MovementComponent.turn_step` is a single
## `move_and_collide`, and from a coincident overlap every step moves nothing.
func landing_position(origin: Vector2, room_id: String, body: Actor) -> Vector2:
	return _first_clear_position(
		origin, room_id, true, body.actor_id, _is_free_of_bodies.bind(body)
	)


## The first candidate from `origin` that no body stands within a tile of, tried
## in `FloorSpawner.ENTRY_SPAWN_OFFSETS` order. `include_origin` is the mode: true
## tries `origin` itself first and keeps every candidate inside its room (any
## room); false is the entry room's rule, where `origin` is the arrival point and
## is never a candidate. A bounded search whose candidates are all taken then scans
## the whole room (`_nearest_clear_spot`). The warning names a spot that ran out;
## the body is still placed, never dropped. `clear` is the spot test,
## `_is_spot_clear` unless a caller names another (`landing_position`).
func _first_clear_position(
	origin: Vector2,
	room_id: String,
	include_origin: bool,
	actor_id: String,
	clear: Callable = Callable()
) -> Vector2:
	var arena := _arena()
	if not clear.is_valid():
		clear = _is_spot_clear
	if include_origin and clear.call(origin):
		return origin
	var rect: Rect2 = arena.floor_state.room_rects.get(room_id, Rect2())
	var bounded := include_origin and rect.has_area()
	var bounds := rect.grow(-Arena.TILE_PX * 0.5)
	for offset: Vector2 in FloorSpawner.ENTRY_SPAWN_OFFSETS:
		var candidate := origin + offset
		if bounded and not bounds.has_point(candidate):
			continue
		if clear.call(candidate):
			return candidate
	if bounded:
		var scanned := _nearest_clear_spot(origin, rect, clear)
		if scanned != Vector2.INF:
			return scanned
	push_warning("arena: no clear spot in %s for %s" % [room_id, actor_id])
	if include_origin:
		return origin
	return origin + FloorSpawner.ENTRY_SPAWN_OFFSETS[0]


## The clear spot nearest `origin` on a half-tile lattice anchored at `rect`'s
## centre, or `Vector2.INF` when none is clear. Ties go to the upper row, then
## the left column.
func _nearest_clear_spot(origin: Vector2, rect: Rect2, clear: Callable) -> Vector2:
	var step := Arena.TILE_PX * 0.5
	var half := rect.size * 0.5 - Vector2.ONE * step
	var columns := floori(half.x / step)
	var rows := floori(half.y / step)
	var best := Vector2.INF
	var best_distance := INF
	for row in range(-rows, rows + 1):
		for column in range(-columns, columns + 1):
			var spot := rect.get_center() + Vector2(column, row) * step
			var distance := origin.distance_squared_to(spot)
			if distance < best_distance and clear.call(spot):
				best = spot
				best_distance = distance
	return best


## Which NPC bodies are on the floor right now, read off the tree rather than
## tracked in a field: the tree is the thing that would have to be wrong for a
## duplicate to appear, so asking it directly cannot go stale.
func _spawned_npc_ids() -> Dictionary:
	var arena := _arena()
	var ids: Dictionary = {}
	for child in arena.actors.get_children():
		if child is NPCSquare:
			ids[(child as NPCSquare).actor_id] = true
	return ids
