class_name WandererRoster
extends Node

## The wanderers of a run (RFC 0019 B2, D-WANDER): personas whose floor-document
## entry carries a `kind` (`adventurer` or `lost`, S1), laid over the immutable
## floor documents (D-FLOOR) as run state. A plain child node of `arena.tscn`,
## shaped like `FloorOverlay`: a node rather than a field because it carries its
## own `@rpc`, whose path, `/Arena/WandererRoster`, is the same on every peer.
##
## A persona without a `kind` is none of this node's business: `FloorSpawner`
## stands it where its document says, as it always did (D-NPC). A wanderer is
## stood only by this node, and never on a floor the party has not cleansed
## (D-CLEANSE): the roster holds floor integers, and a body exists only on the
## floor the party is standing on and only once it is cleansed. Nothing is
## simulated on a floor nobody is on.
##
## A wanderer is registered when its home floor's document is first built, or when
## the loader's `refresh_loaded` delivers one that names it. At every real floor
## transition (a floor was loaded and the floor changed) each living wanderer
## draws once from `RunState.rng_for` (D-WALL), in persona id order, through
## `WandererStep`. A wanderer registered by a transition does not step on it.
## Death is the floor state's, not the roster's: a wanderer is dead when
## `FloorState.is_spawn_dead` says its body fell on the floor it stood on, and a
## dead wanderer is never stepped, spawned or backfilled by this node. A run's end
## drops the roster (`end_run`), and `FloorState.end_run` its dead.
##
## The authority's to write (D-AUTH). Every registration, step, spawn and run end
## opens with the replica guard, so a client's own `build_floor` reaches this node
## and changes nothing. A client takes its mirror only through `apply_snapshot`,
## fed by the one reliable snapshot `Arena.sync_floor_to_peer` sends with the floor
## document (a join, a reconnect and every floor build, D-JOIN) and that this node
## sends itself when a floor flips cleansed and when the run ends. The cleansed
## set is `FloorState`'s, authority-only and never replicated on its own: the
## snapshot carries it, so a replica can answer `is_cleansed`.

## Where a wanderer stands on its floor: in the room its document names (it has
## not moved), in the entry room (it stepped down to a deeper floor) or in the
## stairs room (it stepped up).
const HOME_ARRIVAL := "home"
const ENTRY_ARRIVAL := "entry"
const STAIRS_ARRIVAL := "stairs"
## The snapshot's own keys. A row is `[persona_id, floor]`.
const WANDERERS_KEY := "wanderers"
const CLEANSED_KEY := "cleansed"
const ROW_SIZE := 2
## The seeded stream a step draws from: persona id, then the transition ordinal.
const STREAM_FORMAT := "wander:%s:%d"
## What `floor_of` answers for a persona the roster does not know.
const NO_FLOOR := -1

## Persona id -> `{persona, rumors, home_floor, floor, room, arrival}`. `persona`
## is a copy of the document's entry; `rumors` is the Dictionary id -> rumor
## `FloorSpawner._by_id` builds, holding the entries the persona names; `room` is
## the document room its spawn names, and is read only on a `HOME_ARRIVAL`.
## Authority only; never handed out.
var _wanderers: Dictionary = {}
## The ordinal of the next real floor transition, the second half of a stream key.
var _transitions := 0
## The greatest floor index the party has arrived at: a floor can only be
## cleansed after the party stood on it, so it bounds the probe `snapshot` makes.
var _deepest := 0
## What a replica was told: persona id -> floor, and the cleansed floors.
var _mirror_floors: Dictionary = {}
var _mirror_cleansed: Array = []


## Whether a floor-document persona is a wanderer: it carries a `kind` S1 knows.
static func is_wanderer(persona: Dictionary) -> bool:
	return ContractLoader.PERSONA_KINDS.has(str(persona.get("kind", "")))


func _ready() -> void:
	var arena := get_parent() as Arena
	if arena != null:
		arena.floor_clear.connect(_on_floor_clear)
	# By path: the arena's `@onready` vars are not set yet during a child's `_ready`.
	var loader := get_node_or_null("../FloorLoader") as FloorLoader
	if loader != null:
		loader.refresh_loaded.connect(_on_refresh_loaded)


## Registers every wanderer `doc` names through a non-hostile spawn and the roster
## does not know yet, on `doc`'s floor as its home. Authority only.
func register_floor(doc: Dictionary) -> void:
	if not _is_authority():
		return
	var spawner := _spawner()
	var personas := spawner._by_id(doc.get("personas", []))
	var pool := spawner._by_id(doc.get("rumors", []))
	for spawn: Dictionary in doc.get("spawns", []):
		var named: Variant = spawn.get("persona_id")
		if named == null or String(spawn["actor_kind"]) == FloorSpawner.HOSTILE_ACTOR_KIND:
			continue
		var persona_id := String(named)
		var persona: Dictionary = personas.get(persona_id, {})
		if _wanderers.has(persona_id) or not is_wanderer(persona):
			continue
		_wanderers[persona_id] = {
			"persona": persona.duplicate(true),
			"rumors": _rumors_held(persona, pool),
			"home_floor": int(doc["floor"]),
			"floor": int(doc["floor"]),
			"room": String(spawn["room"]),
			"arrival": HOME_ARRIVAL,
		}


## The roster's half of a floor build, called before `floor_index` moves, so state
## is settled before the snapshot that follows the document. Steps the living
## wanderers when a floor was loaded and the floor really changes, then notes the
## arrival and registers the arriving document's new wanderers, which therefore
## do not step on the transition that registers them. Authority only.
func on_transition(arriving: int, leaving: int, was_loaded: bool, doc: Dictionary) -> void:
	if not _is_authority():
		return
	if was_loaded and leaving != arriving:
		_step_all()
		_transitions += 1
	_deepest = maxi(_deepest, arriving)
	register_floor(doc)


## Stands the living wanderers whose floor is the one the arena is on, once that
## floor is cleansed and when no body of theirs stands already or fell there. Each
## is placed through `FloorSpawner._spawn_position_for_room`, so it never lands
## within a tile of a body or a trigger. Authority only.
func spawn_present() -> void:
	if not _is_authority():
		return
	var arena := _arena()
	var here := arena.floor_index
	if arena.floor_state.floor_doc.is_empty() or not is_cleansed(here):
		return
	var spawner := arena.floor_spawner
	for persona_id: String in wanderer_ids():
		var held: Dictionary = _wanderers[persona_id]
		var actor_id := spawner._npc_actor_id(persona_id)
		if int(held["floor"]) != here or arena.actor_for_id(actor_id) != null:
			continue
		if arena.floor_state.is_spawn_dead(here, actor_id):
			continue
		var room := _room_for(held, arena.floor_state.floor_doc)
		var center: Vector2 = arena.floor_state.room_centers.get(room, Vector2.ZERO)
		var at := spawner._spawn_position_for_room(room, center, actor_id, true)
		spawner._spawn_npc(at, held["persona"], actor_id, held["rumors"])


## Every registered wanderer's persona id, sorted, dead or alive. Empty on a
## replica, which registers nobody.
func wanderer_ids() -> Array[String]:
	var ids: Array[String] = []
	for persona_id: String in _wanderers:
		ids.append(persona_id)
	ids.sort()
	return ids


## The floor `persona_id` stands on: the roster's on the authority, the mirror's
## on a replica, `NO_FLOOR` for a persona neither knows.
func floor_of(persona_id: String) -> int:
	if _is_replica():
		return int(_mirror_floors.get(persona_id, NO_FLOOR))
	if not _wanderers.has(persona_id):
		return NO_FLOOR
	return int((_wanderers[persona_id] as Dictionary)["floor"])


## The floor whose document names `persona_id`: its home floor for a wanderer
## (the oracle reads a persona out of the document of the floor it is sent, R3),
## else `fallback`. The authority's to ask.
func document_floor(persona_id: String, fallback: int) -> int:
	if not _wanderers.has(persona_id):
		return fallback
	return int((_wanderers[persona_id] as Dictionary)["home_floor"])


## Whether `floor` is cleansed: `FloorState`'s answer on the authority, the
## mirror's on a replica.
func is_cleansed(floor: int) -> bool:
	if _is_replica():
		return _mirror_cleansed.has(floor)
	return _arena().floor_state.is_floor_cleansed(floor)


## `{"wanderers": [[persona_id, floor], ...], "cleansed": [floor, ...]}`, both
## sorted, in one shape on the authority and on a replica. The authority lists its
## living wanderers and every floor from zero to the deepest arrival it has
## cleansed (`FloorState` has no accessor that lists them); a replica lists its
## mirror. Read-only, and a copy.
func snapshot() -> Dictionary:
	var rows: Array = []
	var cleansed: Array = []
	if _is_replica():
		var ids := _mirror_floors.keys()
		ids.sort()
		for persona_id: String in ids:
			rows.append([persona_id, _mirror_floors[persona_id]])
		cleansed = _mirror_cleansed.duplicate()
	else:
		for persona_id in wanderer_ids():
			if not _is_dead(persona_id, _wanderers[persona_id]):
				rows.append([persona_id, floor_of(persona_id)])
		for floor in _deepest + 1:
			if is_cleansed(floor):
				cleansed.append(floor)
	return {WANDERERS_KEY: rows, CLEANSED_KEY: cleansed}


## The one place a replica takes the roster: replaces the mirror with `payload`'s,
## a `snapshot()` from the authority, dropping any row that is not a persona id
## and a floor and any cleansed entry that is not a floor index. Changes nothing
## and returns false on the authority of a networked game. Offline, where this
## node is its own authority, it applies, so a suite can drive it.
func apply_snapshot(payload: Dictionary) -> bool:
	if _is_networked() and is_multiplayer_authority():
		return false
	_mirror_floors = {}
	var rows: Variant = payload.get(WANDERERS_KEY, [])
	if rows is Array:
		for row: Variant in rows:
			if row is Array and (row as Array).size() == ROW_SIZE:
				var fields: Array = row
				if (
					fields[0] is String
					and not (fields[0] as String).is_empty()
					and fields[1] is int
				):
					_mirror_floors[fields[0]] = fields[1]
	var cleansed: Array = []
	var floors: Variant = payload.get(CLEANSED_KEY, [])
	if floors is Array:
		for floor: Variant in floors:
			if floor is int and int(floor) >= 0 and not cleansed.has(floor):
				cleansed.append(floor)
	cleansed.sort()
	_mirror_cleansed = cleansed
	return true


## Sends `peer_id` the whole roster, even when it is empty, so a floor change
## clears a client's stale mirror. The authority's to send; called from
## `Arena.sync_floor_to_peer` right after the overlay.
func sync_to_peer(peer_id: int) -> void:
	if not _is_networked() or not is_multiplayer_authority():
		return
	if peer_id <= 0 or peer_id == multiplayer.get_unique_id():
		return
	if RunRestart.withholds(self, peer_id):
		return
	_receive_snapshot.rpc_id(peer_id, peer_id, snapshot())


## Sends every connected peer the whole roster, one `sync_to_peer` each. The
## authority's to send; offline and on a replica it sends nothing.
func sync_to_all_peers() -> void:
	if not _is_networked() or not is_multiplayer_authority():
		return
	for peer_id in multiplayer.get_peers():
		sync_to_peer(int(peer_id))


## The run is over: forgets every wanderer and sends the empty roster to each
## connected client, so a mirror empties without a transition. Called by
## `GameOverFlow.end_game` after `FloorState.end_run`, so the snapshot it sends
## carries an empty cleansed set too. A restart also reloads the scene, but this
## does not rest on that alone.
func end_run() -> void:
	if _is_replica():
		return
	_wanderers.clear()
	_transitions = 0
	_deepest = 0
	sync_to_all_peers()


@rpc("authority", "call_remote", "reliable")
func _receive_snapshot(target_peer_id: int, payload: Dictionary) -> void:
	if is_multiplayer_authority() or target_peer_id != multiplayer.get_unique_id():
		return
	apply_snapshot(payload)


## `floor_clear` fires after the floor is marked cleansed: stand the wanderers who
## were waiting on it and tell the clients the set changed.
func _on_floor_clear() -> void:
	if not _is_authority():
		return
	spawn_present()
	sync_to_all_peers()


## A refreshed document may name a wanderer the build did not (R2).
func _on_refresh_loaded(doc: Dictionary) -> void:
	if not _is_authority():
		return
	register_floor(doc)
	if int(doc["floor"]) == _arena().floor_index:
		spawn_present()
	sync_to_all_peers()


## One draw per living wanderer, in persona id order, from the run's seeded stream.
func _step_all() -> void:
	var arena := _arena()
	var cleansed := arena.floor_state.is_floor_cleansed
	for persona_id in wanderer_ids():
		var held: Dictionary = _wanderers[persona_id]
		if _is_dead(persona_id, held):
			continue
		var rng := arena.run_state.rng_for(STREAM_FORMAT % [persona_id, _transitions])
		var from := int(held["floor"])
		var to := WandererStep.next_floor(from, cleansed, rng)
		if to == from:
			continue
		held["floor"] = to
		held["arrival"] = ENTRY_ARRIVAL if to > from else STAIRS_ARRIVAL


## Whether the wanderer's body fell where it stood: the floor state's dead-spawn
## record, the one a rebuild and a refresh already honour.
func _is_dead(persona_id: String, held: Dictionary) -> bool:
	var actor_id := _spawner()._npc_actor_id(persona_id)
	return _arena().floor_state.is_spawn_dead(int(held["floor"]), actor_id)


## The room a wanderer arrives in on the floor `doc` describes: where its document
## puts it, the entry room after a step down, the stairs room after a step up.
func _room_for(held: Dictionary, doc: Dictionary) -> String:
	match String(held["arrival"]):
		ENTRY_ARRIVAL:
			return _spawner()._entry_room_id(doc)
		STAIRS_ARRIVAL:
			return String(doc.get("stairs_room", ""))
		_:
			return String(held["room"])


## The pool entries `persona` names, keyed by rumor id as `NPCSquare` resolves them.
func _rumors_held(persona: Dictionary, pool: Dictionary) -> Dictionary:
	var held: Dictionary = {}
	for rumor_id: String in persona.get("rumors", []):
		if pool.has(rumor_id):
			held[rumor_id] = (pool[rumor_id] as Dictionary).duplicate(true)
	return held


func _arena() -> Arena:
	return Arena.containing(self)


func _spawner() -> FloorSpawner:
	return _arena().floor_spawner


## Whether a real peer is set. Not `has_multiplayer_peer()` alone: with no
## network a scene's API still holds an `OfflineMultiplayerPeer`, and that answers
## true.
func _is_networked() -> bool:
	return (
		multiplayer.has_multiplayer_peer()
		and not multiplayer.multiplayer_peer is OfflineMultiplayerPeer
	)


## A peer that is not this node's authority. Offline, a node is its own authority.
func _is_replica() -> bool:
	return multiplayer.has_multiplayer_peer() and not is_multiplayer_authority()


func _is_authority() -> bool:
	return not _is_replica()
